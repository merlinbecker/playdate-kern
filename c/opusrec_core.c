/*
 * Opus-Aufnahme, plattformunabhängiger Kern (Spec 049). Beschreibung in opusrec_core.h.
 */
#include <string.h>
#include <stdlib.h>

#include "opus.h"
#include "opusrec_core.h"
#include "opusrec_alloc.h"
#include "fir_taps.h"

/* Nicht öffentlich in opus.h (src/opus_private.h): SILK-Modus erzwingen */
#define ORC_SET_FORCE_MODE_REQUEST 11002
#define ORC_MODE_SILK_ONLY 1000

/* Schrittweite der Ausgabe in 1/160 Eingangssamples: 44100/16000 = 441/160 */
#define ORC_NUM 441
#define ORC_DEN 160

/* ---------- Pseudo-Stack von libopus (opusrec_alloc.h) ---------- */

#ifndef GLOBAL_STACK_SIZE
#define GLOBAL_STACK_SIZE 120000
#endif
#define ORC_SCRATCH_FILL 0xA5

static unsigned char *scratch;

void *opus_alloc_scratch(size_t size)
{
	/* libopus ruft das genau einmal (globaler Zeiger bleibt bis Programmende) */
	scratch = (unsigned char *)malloc(size);
	if (scratch)
		memset(scratch, ORC_SCRATCH_FILL, size);
	return scratch;
}

size_t orc_scratch_size(void) { return scratch ? (size_t)GLOBAL_STACK_SIZE : 0; }

size_t orc_scratch_peak(void)
{
	/* Der Pseudo-Stack wächst nach oben: höchstes nicht mehr gefülltes Byte suchen */
	size_t n = GLOBAL_STACK_SIZE;
	if (!scratch)
		return 0;
	while (n > 0 && scratch[n - 1] == ORC_SCRATCH_FILL)
		n--;
	return n;
}

int orc_encoder_size(void) { return opus_encoder_get_size(1); }

/* ---------- Datei ---------- */

static void put_u16(uint8_t *p, unsigned v) { p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)v; }

void orc_header(uint8_t *buf, uint32_t rate)
{
	memcpy(buf, "PDOP", 4);
	buf[4] = 1;               /* Version */
	buf[5] = ORC_FRAME_MS;
	buf[6] = (uint8_t)(rate >> 24);
	buf[7] = (uint8_t)(rate >> 16);
	buf[8] = (uint8_t)(rate >> 8);
	buf[9] = (uint8_t)rate;
	buf[10] = 0;
	buf[11] = 0;
}

static int flush_out(orc *s)
{
	if (s->outlen == 0)
		return 0;
	if (s->write(s->ud, s->out, s->outlen) != s->outlen) {
		s->error = ORC_ERR_WRITE;
		return -1;
	}
	s->bytes += (uint32_t)s->outlen;
	s->outlen = 0;
	return 0;
}

static int emit(orc *s, unsigned lenfield, const uint8_t *data, int len)
{
	if (s->outlen + 2 + len > ORC_OUTBUF && flush_out(s) < 0)
		return -1;
	put_u16(s->out + s->outlen, lenfield);
	memcpy(s->out + s->outlen + 2, data, (size_t)len);
	s->outlen += 2 + len;
	return 0;
}

/* ---------- Encoder ---------- */

int orc_init(orc *s, int16_t *ring, int bitrate, int narrowband, int complexity, orc_write_fn write, void *ud)
{
	int err = 0;
	memset(s, 0, sizeof(*s));
	s->write = write;
	s->ud = ud;
	s->rel = ORC_DEN;          /* erste Ausgabe liegt genau auf dem ersten Eingang */
	s->agc = 1;
	s->agc_gain = ORC_AGC_START;
	s->ring = ring;
	if (!s->ring) {
		s->error = ORC_ERR_ALLOC;
		return s->error;
	}
	OpusEncoder *enc = opus_encoder_create(ORC_OUT_RATE, 1, OPUS_APPLICATION_VOIP, &err);
	if (err != OPUS_OK || !enc) {
		s->error = ORC_ERR_INIT;
		return s->error;
	}
	s->enc = enc;
	int bw = narrowband ? OPUS_BANDWIDTH_NARROWBAND : OPUS_BANDWIDTH_WIDEBAND;
	if (opus_encoder_ctl(enc, OPUS_SET_BITRATE(bitrate)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_BANDWIDTH(bw)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_MAX_BANDWIDTH(bw)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(complexity)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_VBR(1)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_DTX(0)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_INBAND_FEC(0)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_PACKET_LOSS_PERC(0)) != OPUS_OK
	    || opus_encoder_ctl(enc, OPUS_SET_LSB_DEPTH(16)) != OPUS_OK
	    || opus_encoder_ctl(enc, ORC_SET_FORCE_MODE_REQUEST, ORC_MODE_SILK_ONLY) != OPUS_OK) {
		s->error = ORC_ERR_INIT;
		return s->error;
	}
	uint8_t head[ORC_HEADER];
	orc_header(head, ORC_OUT_RATE);
	memcpy(s->out, head, ORC_HEADER);
	s->outlen = ORC_HEADER;
	if (flush_out(s) < 0)
		return s->error;
	return ORC_OK;
}

void orc_free(orc *s)
{
	if (s->enc)
		opus_encoder_destroy((OpusEncoder *)s->enc);
	s->enc = NULL;
}

/* ---------- Audio-Thread ---------- */

int orc_push(orc *s, const int16_t *in, int n)
{
	uint32_t head = s->head;
	uint32_t tail = __atomic_load_n(&s->tail, __ATOMIC_ACQUIRE);
	uint32_t room = ORC_RING - (head - tail);
	int take = (uint32_t)n > room ? (int)room : n;
	for (int i = 0; i < take; i++)
		s->ring[(head + (uint32_t)i) & (ORC_RING - 1)] = in[i];
	__atomic_store_n(&s->head, head + (uint32_t)take, __ATOMIC_RELEASE);
	if (take < n)
		s->dropped += (uint32_t)(n - take);
	return n - take;
}

/* ---------- Automatische Pegelanpassung (AGC, Nachtrag Spec 049) ---------- */

static uint32_t isqrt64(uint64_t v)
{
	uint64_t r = 0, bit = (uint64_t)1 << 62;
	while (bit > v)
		bit >>= 2;
	while (bit) {
		if (v >= r + bit) {
			v -= r + bit;
			r = (r >> 1) + bit;
		} else {
			r >>= 1;
		}
		bit >>= 2;
	}
	return (uint32_t)r;
}

/* Weicher Limiter: unter dem Knie linear, darüber rational gegen Vollaussteuerung (nie erreicht) */
static int16_t soft_limit(int32_t y)
{
	int32_t a = y < 0 ? -y : y;
	if (a > ORC_AGC_KNEE) {
		int64_t over = a - ORC_AGC_KNEE;
		int64_t room = 32767 - ORC_AGC_KNEE;
		a = ORC_AGC_KNEE + (int32_t)(over * room / (over + room));
	}
	return (int16_t)(y < 0 ? -a : a);
}

/* Einen Rahmen (16 kHz) in place. Leistung des Rahmens (vor der Verstärkung) glätten: steigt sie,
 * zur Hälfte je Rahmen (Attack ~40 ms), fällt sie, zu 1/16 (Release ~300 ms). Verstärkung auf Ziel-RMS,
 * nach unten sofort, nach oben zu 1/8 je Rahmen; unter der Rauschsperre gehalten (Stille wird nicht
 * hochgezogen). Innerhalb des Rahmens linear übergeblendet, danach weicher Limiter. */
static void agc_frame(orc *s)
{
	uint64_t sum = 0;
	for (int i = 0; i < ORC_FRAME; i++)
		sum += (uint64_t)((int32_t)s->frame[i] * s->frame[i]);
	int64_t fp = (int64_t)(sum / ORC_FRAME);
	int64_t e = (int64_t)s->agc_env;
	e += (fp - e) >> (fp > e ? 1 : 4);
	s->agc_env = (uint64_t)e;
	uint32_t rms = isqrt64(s->agc_env);
	int32_t g0 = s->agc_gain, want = g0;
	if (rms >= ORC_AGC_GATE) {
		int64_t w = ((int64_t)ORC_AGC_TARGET << 12) / rms;
		if (w > ORC_AGC_MAX) w = ORC_AGC_MAX;
		if (w < ORC_AGC_MIN) w = ORC_AGC_MIN;
		want = (int32_t)w;
	}
	int32_t g1 = want < g0 ? want : g0 + ((want - g0) >> 3);
	int peak = 0;
	for (int i = 0; i < ORC_FRAME; i++) {
		int32_t g = g0 + ((g1 - g0) * i) / ORC_FRAME;
		int16_t y = soft_limit((int32_t)(((int64_t)s->frame[i] * g) >> 12));
		s->frame[i] = y;
		int a = y < 0 ? -y : y;
		if (a > peak)
			peak = a;
	}
	s->agc_gain = g1;
	if (peak > s->peak)
		s->peak = peak;            /* Pegelbalken zeigt den Pegel nach der AGC */
	if (s->tap)
		s->tap(s->tap_ud, s->frame, ORC_FRAME);
}

/* ---------- Hauptschleife ---------- */

static int encode_frame(orc *s)
{
	uint8_t pkt[ORC_MAXPACKET];
	int len = -1;
	if (s->agc)
		agc_frame(s);
	else if (s->tap)
		s->tap(s->tap_ud, s->frame, ORC_FRAME);
	uint32_t t0 = s->clock ? s->clock() : 0;
	if (!s->pcm_mode) {
		len = opus_encode((OpusEncoder *)s->enc, s->frame, ORC_FRAME, pkt, ORC_MAXPACKET);
		if (len < 0) {
			/* Encoder scheitert mitten in der Aufnahme: Rest als PCM, Aufnahme bleibt erhalten */
			s->pcm_mode = 1;
			s->error = ORC_ERR_ENCODE;
		}
	}
	if (s->clock && !s->pcm_mode) {
		uint32_t dt = s->clock() - t0;
		s->enc_us_total += dt;
		if (dt > s->enc_us_max)
			s->enc_us_max = dt;
	}
	if (s->pcm_mode) {
		/* 8 kHz, signed 8 Bit: Mittel aus zwei Samples */
		for (int i = 0; i < ORC_FRAME / 2; i++) {
			int v = (s->frame[2 * i] + s->frame[2 * i + 1]) / 2;
			pkt[i] = (uint8_t)(int8_t)(v >> 8);
		}
		s->pcm_frames++;
		return emit(s, 0x8000u | (ORC_FRAME / 2), pkt, ORC_FRAME / 2);
	}
	s->frames++;
	return emit(s, (unsigned)len, pkt, len);
}

/* Ein Eingangssample (44,1 kHz) durch FIR und Interpolation; volle Rahmen kodieren.
 * Liefert die Zahl kodierter Rahmen (0/1) oder < 0 */
static int feed(orc *s, int16_t x)
{
	int done = 0;
	s->hist[s->hpos] = x;
	s->hist[s->hpos + ORC_HIST] = x;
	s->hpos = (s->hpos + 1) & (ORC_HIST - 1);
	/* hist[hpos .. hpos+HIST-1] ist die Leitung von alt nach neu */
	const int16_t *h = s->hist + s->hpos + ORC_HIST - ORC_FIR_TAPS;
	int32_t acc = 0;
	for (int k = 0; k < ORC_FIR_TAPS; k++)
		acc += (int32_t)orc_fir_taps[k] * h[k];
	int32_t y = acc >> 15;
	while (s->rel <= ORC_DEN) {
		int32_t v = s->yprev + (((y - s->yprev) * s->rel) / ORC_DEN);
		if (v > 32767) v = 32767;
		if (v < -32768) v = -32768;
		s->frame[s->fill++] = (int16_t)v;
		s->rel += ORC_NUM;
		if (s->fill == ORC_FRAME) {
			s->fill = 0;
			if (encode_frame(s) < 0)
				return -1;
			done++;
		}
	}
	s->rel -= ORC_DEN;
	s->yprev = y;
	s->in_samples++;
	return done;
}

int orc_pump(orc *s, int max_frames)
{
	int frames = 0;
	if (s->error == ORC_ERR_WRITE)
		return -1;
	uint32_t head = __atomic_load_n(&s->head, __ATOMIC_ACQUIRE);
	uint32_t tail = s->tail;
	while (tail != head && frames < max_frames) {
		int r = feed(s, s->ring[tail & (ORC_RING - 1)]);
		tail++;
		if (r < 0) {
			__atomic_store_n(&s->tail, tail, __ATOMIC_RELEASE);
			return -1;
		}
		frames += r;
	}
	__atomic_store_n(&s->tail, tail, __ATOMIC_RELEASE);
	return frames;
}

int orc_finish(orc *s)
{
	if (s->error == ORC_ERR_WRITE)
		return -1;
	while (s->tail != s->head)
		if (orc_pump(s, 1 << 20) < 0)
			return -1;
	if (s->fill > 0) {
		while (s->fill < ORC_FRAME)
			s->frame[s->fill++] = 0;
		s->fill = 0;
		if (encode_frame(s) < 0)
			return -1;
	}
	return flush_out(s);
}

float orc_level(orc *s)
{
	float p = (float)s->peak / 32768.0f;
	s->peak = 0;
	s->level = p > s->level ? p : s->level * 0.7f;
	return s->level;
}
