/*
 * Linux-Prüfstand für den Opus-Kern (Spec 049, CI). Ersetzt die Playdate-API durch Dateien:
 * liest ein WAV (16 Bit mono, beliebige Rate; ungleich 44,1 kHz wird linear auf 44,1 kHz
 * hochgerechnet, wie es das Mikrofon liefern würde), schiebt es in Blöcken wie ein Audio-Callback
 * in den Ring (orc_push), pumpt wie playdate.update (orc_pump mit Budget) und schreibt PDOP.
 *
 *   opusrec_test in.wav out.pdop [bitrate=12000] [narrowband=0] [complexity=1] [agc.raw]
 *
 * agc.raw (optional): die 16-kHz-Rahmen nach der AGC als s16le (Prüfung des Pegels).
 *
 * Ausgabe auf stdout: eine Zeile JSON mit Zahlen für den Job-Bericht.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "opusrec_core.h"

#define BLOCK 256          /* Samples je „Audio-Zyklus“ */
#define BLOCKS_PER_UPDATE 6 /* ~35 ms Audio je update bei 30 fps */
#define BUDGET 8           /* Rahmen je update wie auf dem Gerät */

static int write_file(void *ud, const void *buf, int len)
{
	return fwrite(buf, 1, (size_t)len, (FILE *)ud) == (size_t)len ? len : -1;
}

static void tap_file(void *ud, const int16_t *pcm, int n)
{
	fwrite(pcm, sizeof(int16_t), (size_t)n, (FILE *)ud);
}

static uint32_t clock_us(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint32_t)(ts.tv_sec * 1000000u + ts.tv_nsec / 1000u);
}

static uint32_t le32(const unsigned char *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static unsigned le16(const unsigned char *p) { return p[0] | p[1] << 8; }

static int16_t *read_wav(const char *path, uint32_t *rate, size_t *n)
{
	FILE *f = fopen(path, "rb");
	if (!f)
		return NULL;
	fseek(f, 0, SEEK_END);
	long size = ftell(f);
	fseek(f, 0, SEEK_SET);
	unsigned char *buf = malloc((size_t)size);
	if (!buf || fread(buf, 1, (size_t)size, f) != (size_t)size) {
		fclose(f);
		return NULL;
	}
	fclose(f);
	if (size < 12 || memcmp(buf, "RIFF", 4) || memcmp(buf + 8, "WAVE", 4))
		return NULL;
	long pos = 12;
	unsigned ch = 0, bits = 0;
	while (pos + 8 <= size) {
		uint32_t len = le32(buf + pos + 4);
		if (!memcmp(buf + pos, "fmt ", 4)) {
			ch = le16(buf + pos + 10);
			*rate = le32(buf + pos + 12);
			bits = le16(buf + pos + 22);
		} else if (!memcmp(buf + pos, "data", 4)) {
			if (ch != 1 || bits != 16)
				return NULL;
			if (len > (uint32_t)(size - pos - 8))   /* espeak-ng über eine Pipe: Länge 0x7fffffff */
				len = (uint32_t)(size - pos - 8);
			*n = len / 2;
			int16_t *out = malloc(*n * sizeof(int16_t));
			for (size_t i = 0; i < *n; i++)
				out[i] = (int16_t)le16(buf + pos + 8 + 2 * i);
			free(buf);
			return out;
		}
		pos += 8 + len + (len & 1);
	}
	return NULL;
}

int main(int argc, char **argv)
{
	if (argc < 3) {
		fprintf(stderr, "Aufruf: %s in.wav out.pdop [bitrate] [narrowband] [complexity]\n", argv[0]);
		return 2;
	}
	int bitrate = argc > 3 ? atoi(argv[3]) : 12000;
	int nb = argc > 4 ? atoi(argv[4]) : 0;
	int complexity = argc > 5 ? atoi(argv[5]) : 1;
	uint32_t rate = 0;
	size_t n = 0;
	int16_t *in = read_wav(argv[1], &rate, &n);
	if (!in || rate == 0) {
		fprintf(stderr, "WAV nicht lesbar (16 Bit mono): %s\n", argv[1]);
		return 1;
	}
	/* auf 44,1 kHz bringen (wie das Mikrofon des Playdate) */
	size_t m = (size_t)((double)n * ORC_IN_RATE / rate);
	int16_t *mic = malloc(m * sizeof(int16_t));
	for (size_t i = 0; i < m; i++) {
		double t = (double)i * rate / ORC_IN_RATE;
		size_t k = (size_t)t;
		double fr = t - (double)k;
		int a = in[k < n ? k : n - 1], b = in[k + 1 < n ? k + 1 : n - 1];
		mic[i] = (int16_t)(a + (b - a) * fr);
	}
	FILE *out = fopen(argv[2], "wb");
	if (!out)
		return 1;
	static orc s;
	int16_t *ring = malloc(sizeof(int16_t) * ORC_RING);
	if (orc_init(&s, ring, bitrate, nb, complexity, write_file, out) != ORC_OK) {
		fprintf(stderr, "orc_init: Fehler %d\n", s.error);
		return 1;
	}
	s.clock = clock_us;
	FILE *tap = NULL;
	if (argc > 6) {
		tap = fopen(argv[6], "wb");
		if (!tap)
			return 1;
		s.tap = tap_file;
		s.tap_ud = tap;
	}
	size_t pos = 0;
	int updates = 0, maxlag = 0;
	while (pos < m) {
		for (int b = 0; b < BLOCKS_PER_UPDATE && pos < m; b++) {
			int len = m - pos < BLOCK ? (int)(m - pos) : BLOCK;
			orc_push(&s, mic + pos, len);
			pos += (size_t)len;
		}
		if (orc_pump(&s, BUDGET) < 0) {
			fprintf(stderr, "orc_pump: Fehler %d\n", s.error);
			return 1;
		}
		int lag = (int)(s.head - s.tail);
		if (lag > maxlag)
			maxlag = lag;
		updates++;
		if (updates % 30 == 0)
			orc_level(&s);
	}
	if (orc_finish(&s) < 0)
		return 1;
	fclose(out);
	if (tap)
		fclose(tap);
	printf("{\"in_rate\": %u, \"in_samples\": %zu, \"mic_samples\": %zu, \"frames\": %u, \"pcm_frames\": %u, "
	       "\"bytes\": %u, \"dropped\": %u, \"max_lag\": %d, \"enc_us_avg\": %.1f, \"enc_us_max\": %u, "
	       "\"encoder_size\": %d, \"ring_bytes\": %d, \"state_bytes\": %zu, \"scratch_peak\": %zu, "
	       "\"scratch_size\": %zu, \"bitrate\": %d, \"narrowband\": %d, \"complexity\": %d, \"agc_gain_q12\": %d}\n",
	       rate, n, m, s.frames, s.pcm_frames, s.bytes, s.dropped, maxlag,
	       s.frames ? (double)s.enc_us_total / s.frames : 0.0, s.enc_us_max,
	       orc_encoder_size(), (int)(ORC_RING * sizeof(int16_t)), sizeof(orc), orc_scratch_peak(),
	       orc_scratch_size(), bitrate, nb, complexity, (int)s.agc_gain);
	orc_free(&s);
	free(ring);
	free(mic);
	free(in);
	return 0;
}
