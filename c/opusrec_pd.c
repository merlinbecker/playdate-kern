/*
 * Kern der Playdate-Apps, C-Teil (Spec 049, seit Spec 053 im Kern): Opus-Aufnahme und C-Netztest.
 *
 * Gemischtes Projekt: main.lua der App bleibt das Spiel, dieser Teil erweitert nur die Lua-Laufzeit
 * (kEventInitLua, vor dem Laden von main.lua) um die Tabelle `opusrec`:
 *
 *   opusrec.available()                          → true, Version von libopus
 *   opusrec.start(path, bitrate, narrowband, complexity)
 *                                                → true, Quelle (1 intern, 2 Headset) | false, Fehler
 *   opusrec.update()                             → kodierte Rahmen | nil, Fehler (aus playdate.update)
 *   opusrec.stop()                               → true, Rahmen, Bytes, PCM-Rahmen | false, Fehler
 *   opusrec.level()                              → Pegel 0..1
 *   opusrec.status()                             → Rahmen, Bytes, verworfene Samples, Fehlercode,
 *                                                  µs je Rahmen (Mittel), µs (Spitze), Pseudo-Stack-
 *                                                  Höchststand, PCM-Rahmen
 *   opusrec.info()                               → Encoder-Zustand, Ring, Kern-Struktur, Pseudo-Stack (Bytes)
 *   opusrec.nettest(host, port, ssl, path, token, bytes) → true | false, Fehler
 *   opusrec.nettestResult()                      → Zustand ("idle"|"run"|"done"|"error"), Aufbau ms,
 *                                                  Senden ms, Antwort ms, HTTP-Status, Fehler, Fehlercode
 *                                                  (pumpt den Test; aus playdate.update aufrufen)
 *
 * Mikrofon (Inside Playdate with C, SDK 3.1.2): playdate->sound->setMicCallback(cb, ctx, source);
 * cb(ctx, int16_t* data, int len) bekommt Mono-Samples mit der Rate des Audiosystems (44,1 kHz)
 * „every audio cycle“, also im Audio-Thread; Rückgabe 1 = weiter, 0 = Ende. Der Callback kopiert
 * nur in den Ring (orc_push). Kodiert wird in opusrec.update() aus playdate.update(), nie im
 * Audio-Thread. Erlaubnis: In C gibt es keinen pausierenden Dialog; die Lua-Seite ruft vorher
 * playdate.sound.micinput.requestAccess() im update-Kontext, hier prüft requestMicAccess nur noch.
 *
 * Einstieg (Spec 053): kern_opusrec_event() erledigt alles, was der Kern beim Start und beim Beenden
 * braucht. Ohne eigenen C-Code nutzt eine App den eventHandler unten. Hat sie eigenen C-Code, baut sie mit
 * -DKERN_APP_EVENTHANDLER und ruft kern_opusrec_event() aus ihrem eigenen eventHandler auf.
 */
#include <stdlib.h>
#include <string.h>

#include "pd_api.h"
#include "opus.h"
#include "opusrec_core.h"
#include "opusrec_pd.h"

#define PUMP_BUDGET 8          /* Rahmen (je 20 ms) höchstens je update */

static PlaydateAPI *pd;

/* ---------- Aufnahme ---------- */

static orc rec;
static int16_t *ring;          /* einmal angelegt, bleibt (der Audio-Thread kann noch hineinschreiben) */
static SDFile *file;
static volatile int active;    /* liest der Audio-Thread */

static int file_write(void *ud, const void *buf, int len)
{
	return pd->file->write((SDFile *)ud, buf, (unsigned int)len);
}

static uint32_t clock_us(void)
{
	return (uint32_t)(pd->system->getElapsedTime() * 1000000.0f);
}

static int mic_cb(void *ctx, int16_t *data, int len)
{
	(void)ctx;
	if (!active)
		return 0;
	orc_push(&rec, data, len);
	return 1;
}

static const char *err_name(int e)
{
	switch (e) {
	case ORC_ERR_ALLOC: return "alloc";
	case ORC_ERR_INIT: return "init";
	case ORC_ERR_WRITE: return "write";
	case ORC_ERR_ENCODE: return "encode";
	default: return "ok";
	}
}

static void close_file(void)
{
	if (file) {
		pd->file->close(file);
		file = NULL;
	}
}

static int l_available(lua_State *L)
{
	(void)L;
	pd->lua->pushBool(1);
	pd->lua->pushString((char *)opus_get_version_string());
	return 2;
}

static int fail(const char *why)
{
	pd->lua->pushBool(0);
	pd->lua->pushString((char *)why);
	return 2;
}

static void mic_access(bool allowed, void *ud)
{
	(void)allowed;
	(void)ud;   /* Ergebnis zählt erst beim nächsten Start (Lua fragt vorher selbst) */
}

static int l_start(lua_State *L)
{
	(void)L;
	if (active)
		return fail("busy");
	const char *path = pd->lua->getArgString(1);
	int bitrate = pd->lua->argIsNil(2) ? 12000 : pd->lua->getArgInt(2);
	int narrowband = pd->lua->argIsNil(3) ? 0 : pd->lua->getArgBool(3);
	int complexity = pd->lua->argIsNil(4) ? 1 : pd->lua->getArgInt(4);
	if (!path)
		return fail("path");
	if (pd->sound->requestMicAccess("Sprachaufträge aufnehmen", mic_access, NULL) != kAccessAllow)
		return fail("access");
	if (!ring) {
		ring = pd->system->realloc(NULL, sizeof(int16_t) * ORC_RING);
		if (!ring)
			return fail("alloc");
	}
	file = pd->file->open(path, kFileWrite);
	if (!file)
		return fail("file");
	if (orc_init(&rec, ring, bitrate, narrowband, complexity, file_write, file) != ORC_OK) {
		int e = rec.error;
		orc_free(&rec);
		close_file();
		return fail(err_name(e == ORC_ERR_WRITE ? ORC_ERR_WRITE : ORC_ERR_INIT));
	}
	rec.clock = clock_us;
	active = 1;
	int source = pd->sound->setMicCallback(mic_cb, NULL, kMicInputAutodetect);
	if (source == 0) {
		active = 0;
		orc_free(&rec);
		close_file();
		return fail("mic");
	}
	pd->lua->pushBool(1);
	pd->lua->pushInt(source);
	return 2;
}

static int l_update(lua_State *L)
{
	(void)L;
	if (!file) {
		pd->lua->pushInt(0);
		return 1;
	}
	pd->system->resetElapsedTime();   /* Zeitbasis für die Messung je Rahmen */
	int n = orc_pump(&rec, PUMP_BUDGET);
	if (n < 0) {
		active = 0;
		orc_free(&rec);
		close_file();
		pd->lua->pushNil();
		pd->lua->pushString((char *)err_name(rec.error));
		return 2;
	}
	pd->lua->pushInt(n);
	return 1;
}

static int l_stop(lua_State *L)
{
	(void)L;
	active = 0;                       /* Callback liefert ab jetzt 0 und endet */
	if (!file)
		return fail("idle");
	pd->system->resetElapsedTime();
	int r = orc_finish(&rec);
	orc_free(&rec);
	close_file();
	if (r < 0)
		return fail(err_name(rec.error));
	pd->lua->pushBool(1);
	pd->lua->pushInt((int)rec.frames);
	pd->lua->pushInt((int)rec.bytes);
	pd->lua->pushInt((int)rec.pcm_frames);
	return 4;
}

static int l_level(lua_State *L)
{
	(void)L;
	pd->lua->pushFloat(file ? orc_level(&rec) : 0.0f);
	return 1;
}

static int l_status(lua_State *L)
{
	(void)L;
	pd->lua->pushInt((int)rec.frames);
	pd->lua->pushInt((int)(rec.bytes + (uint32_t)rec.outlen));
	pd->lua->pushInt((int)rec.dropped);
	pd->lua->pushInt(rec.error);
	pd->lua->pushInt(rec.frames ? (int)(rec.enc_us_total / rec.frames) : 0);
	pd->lua->pushInt((int)rec.enc_us_max);
	pd->lua->pushInt((int)orc_scratch_peak());
	pd->lua->pushInt((int)rec.pcm_frames);
	return 8;
}

static int l_info(lua_State *L)
{
	(void)L;
	pd->lua->pushInt(orc_encoder_size());
	pd->lua->pushInt((int)(sizeof(int16_t) * ORC_RING));
	pd->lua->pushInt((int)sizeof(orc));
	pd->lua->pushInt((int)orc_scratch_size());
	return 4;
}

/* ---------- C-Netztest: PUT von N Bytes über TCP, Aufbau und Übertragung getrennt gemessen ---------- */

enum { NT_IDLE, NT_ACCESS, NT_OPEN, NT_SEND, NT_WAIT, NT_DONE, NT_ERROR };
#define NT_TIMEOUT_MS 60000
#define NT_CHUNK 4096

static struct {
	int state;
	TCPConnection *conn;
	char host[128];
	int port;
	int ssl;
	char head[512];
	int headlen;
	int headsent;
	int body;
	int bodysent;
	unsigned int t0, t_open, t_sent, t_resp;
	int status;
	const char *err;
	int code;
	char resp[64];
	int resplen;
} nt;

static char nt_zero[NT_CHUNK];

/* Ohne stdio (newlib-printf zieht viel Code und Systemaufrufe nach): kleine Helfer */
static int put_str(char *dst, int cap, int len, const char *s)
{
	while (*s && len < cap - 1)
		dst[len++] = *s++;
	dst[len] = 0;
	return len;
}

static int put_int(char *dst, int cap, int len, int v)
{
	char b[12];
	int n = 0;
	unsigned u = v < 0 ? (unsigned)-v : (unsigned)v;
	do {
		b[n++] = (char)('0' + u % 10);
		u /= 10;
	} while (u && n < 11);
	if (v < 0 && len < cap - 1)
		dst[len++] = '-';
	while (n > 0 && len < cap - 1)
		dst[len++] = b[--n];
	dst[len] = 0;
	return len;
}

static void nt_fail(const char *why, int code)
{
	nt.err = why;
	nt.code = code;
	nt.state = NT_ERROR;
	if (nt.conn) {
		pd->network->tcp->close(nt.conn);
		pd->network->tcp->release(nt.conn);
		nt.conn = NULL;
	}
}

static void nt_opened(TCPConnection *conn, PDNetErr err, void *ud)
{
	(void)conn;
	(void)ud;
	if (nt.state != NT_OPEN)
		return;
	if (err != NET_OK) {
		nt_fail("open", (int)err);
		return;
	}
	nt.t_open = pd->system->getCurrentTimeMilliseconds();
	nt.state = NT_SEND;
}

static void nt_connect(void)
{
	const struct playdate_tcp *tcp = pd->network->tcp;
	nt.conn = tcp->newConnection(nt.host, nt.port, nt.ssl);
	if (!nt.conn) {
		nt_fail("new", 0);
		return;
	}
	tcp->setConnectTimeout(nt.conn, 15000);
	tcp->setReadTimeout(nt.conn, 1);
	nt.t0 = pd->system->getCurrentTimeMilliseconds();
	nt.state = NT_OPEN;
	PDNetErr e = tcp->open(nt.conn, nt_opened, NULL);
	if (e != NET_OK)
		nt_fail("open", (int)e);
}

static void nt_access(bool allowed, void *ud)
{
	(void)ud;
	if (nt.state != NT_ACCESS)
		return;
	if (allowed)
		nt_connect();
	else
		nt_fail("access", 0);
}

/* aus opusrec.nettestResult() (also aus playdate.update): schreiben, Antwort lesen, Zeitlimit */
static void nt_pump(void)
{
	const struct playdate_tcp *tcp = pd->network->tcp;
	unsigned int now = pd->system->getCurrentTimeMilliseconds();
	if ((nt.state == NT_OPEN || nt.state == NT_SEND || nt.state == NT_WAIT) && now - nt.t0 > NT_TIMEOUT_MS) {
		nt_fail("timeout", 0);
		return;
	}
	if (nt.state == NT_SEND) {
		for (int i = 0; i < 16; i++) {
			const char *p;
			int len;
			if (nt.headsent < nt.headlen) {
				p = nt.head + nt.headsent;
				len = nt.headlen - nt.headsent;
			} else if (nt.bodysent < nt.body) {
				p = nt_zero;
				len = nt.body - nt.bodysent < NT_CHUNK ? nt.body - nt.bodysent : NT_CHUNK;
			} else {
				break;
			}
			int w = tcp->write(nt.conn, p, (size_t)len);
			if (w == NET_WRITE_BUSY || w == 0)
				break;
			if (w < 0) {
				nt_fail("write", w);
				return;
			}
			if (nt.headsent < nt.headlen)
				nt.headsent += w;
			else
				nt.bodysent += w;
		}
		if (nt.headsent >= nt.headlen && nt.bodysent >= nt.body && tcp->getSentBytesPending(nt.conn) == 0) {
			nt.t_sent = pd->system->getCurrentTimeMilliseconds();
			nt.state = NT_WAIT;
		}
	}
	if (nt.state == NT_WAIT) {
		size_t avail = tcp->getBytesAvailable(nt.conn);
		while (avail > 0 && nt.resplen < (int)sizeof(nt.resp) - 1) {
			int want = (int)sizeof(nt.resp) - 1 - nt.resplen;
			int r = tcp->read(nt.conn, nt.resp + nt.resplen, (size_t)(avail < (size_t)want ? avail : (size_t)want));
			if (r <= 0)
				break;
			nt.resplen += r;
			nt.resp[nt.resplen] = 0;
			avail = tcp->getBytesAvailable(nt.conn);
		}
		char *eol = strstr(nt.resp, "\r\n");
		if (eol || nt.resplen >= (int)sizeof(nt.resp) - 1) {
			nt.t_resp = pd->system->getCurrentTimeMilliseconds();
			/* "HTTP/1.1 200 OK": Ziffern nach dem ersten Leerzeichen */
			int st = 0;
			const char *sp = strchr(nt.resp, ' ');
			for (const char *c = sp ? sp + 1 : ""; *c >= '0' && *c <= '9'; c++)
				st = st * 10 + (*c - '0');
			nt.status = st;
			tcp->close(nt.conn);
			tcp->release(nt.conn);
			nt.conn = NULL;
			nt.state = NT_DONE;
		}
	}
}

static int l_nettest(lua_State *L)
{
	(void)L;
	if (nt.state == NT_ACCESS || nt.state == NT_OPEN || nt.state == NT_SEND || nt.state == NT_WAIT)
		return fail("busy");
	const char *host = pd->lua->getArgString(1);
	int port = pd->lua->getArgInt(2);
	int ssl = pd->lua->getArgBool(3);
	const char *path = pd->lua->getArgString(4);
	const char *token = pd->lua->getArgString(5);
	int bytes = pd->lua->getArgInt(6);
	if (!host || !path || !token || strlen(host) >= sizeof(nt.host) || bytes < 0 || bytes > 512 * 1024)
		return fail("args");
	memset(&nt, 0, sizeof(nt));
	nt.err = "";
	put_str(nt.host, sizeof(nt.host), 0, host);
	nt.port = port;
	nt.ssl = ssl;
	nt.body = bytes;
	int cap = (int)sizeof(nt.head), n = 0;
	n = put_str(nt.head, cap, n, "PUT ");
	n = put_str(nt.head, cap, n, path);
	n = put_str(nt.head, cap, n, " HTTP/1.1\r\nHost: ");
	n = put_str(nt.head, cap, n, host);
	if (!((ssl && port == 443) || (!ssl && port == 80))) {
		n = put_str(nt.head, cap, n, ":");
		n = put_int(nt.head, cap, n, port);
	}
	n = put_str(nt.head, cap, n, "\r\nX-Token: ");
	n = put_str(nt.head, cap, n, token);
	n = put_str(nt.head, cap, n, "\r\nContent-Type: application/octet-stream\r\nContent-Length: ");
	n = put_int(nt.head, cap, n, bytes);
	n = put_str(nt.head, cap, n, "\r\nConnection: close\r\n\r\n");
	if (n >= cap - 1)
		return fail("args");
	nt.headlen = n;
	nt.state = NT_ACCESS;
	enum accessReply a = pd->network->tcp->requestAccess(nt.host, port, ssl, "Netztest", nt_access, NULL);
	if (a == kAccessAllow)
		nt_connect();
	else if (a == kAccessDeny)
		nt_fail("access", 0);
	/* kAccessAsk: Dialog läuft, nt_access setzt fort */
	pd->lua->pushBool(nt.state != NT_ERROR);
	if (nt.state == NT_ERROR) {
		pd->lua->pushString((char *)nt.err);
		return 2;
	}
	return 1;
}

static int l_nettest_result(lua_State *L)
{
	(void)L;
	nt_pump();
	const char *st = nt.state == NT_DONE ? "done" : nt.state == NT_ERROR ? "error" : nt.state == NT_IDLE ? "idle" : "run";
	pd->lua->pushString((char *)st);
	pd->lua->pushInt(nt.t_open ? (int)(nt.t_open - nt.t0) : -1);
	pd->lua->pushInt(nt.t_sent ? (int)(nt.t_sent - nt.t_open) : -1);
	pd->lua->pushInt(nt.t_resp ? (int)(nt.t_resp - nt.t_sent) : -1);
	pd->lua->pushInt(nt.status);
	pd->lua->pushString((char *)(nt.err ? nt.err : ""));
	pd->lua->pushInt(nt.code);
	return 7;
}

/* ---------- Einstieg ---------- */

static const lua_reg functions[] = {
	{ "available", l_available },
	{ "start", l_start },
	{ "update", l_update },
	{ "stop", l_stop },
	{ "level", l_level },
	{ "status", l_status },
	{ "info", l_info },
	{ "nettest", l_nettest },
	{ "nettestResult", l_nettest_result },
	{ NULL, NULL }
};

int kern_opusrec_event(PlaydateAPI *playdate, PDSystemEvent event, uint32_t arg)
{
	(void)arg;
	if (event == kEventInitLua) {
		pd = playdate;
		const char *err = NULL;
		if (!pd->lua->registerClass("opusrec", functions, NULL, 1, &err))
			pd->system->logToConsole("opusrec: %s", err ? err : "registerClass");
	} else if (event == kEventTerminate && file) {
		/* Beenden mitten in der Aufnahme: Datei sauber abschließen (Lua: gameWillTerminate) */
		active = 0;
		orc_finish(&rec);
		orc_free(&rec);
		close_file();
	}
	return 0;
}

#ifndef KERN_APP_EVENTHANDLER
#ifdef _WINDLL
__declspec(dllexport)
#endif
int eventHandler(PlaydateAPI *playdate, PDSystemEvent event, uint32_t arg)
{
	return kern_opusrec_event(playdate, event, arg);
}
#endif
