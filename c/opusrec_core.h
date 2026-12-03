/*
 * Opus-Aufnahme, plattformunabhängiger Kern (Spec 049).
 *
 * Derselbe Code läuft auf dem Playdate (main.c, Mikrofon-Callback und Lua-Funktionen) und unter
 * Linux (test/opusrec_test.c, CI). Ablauf:
 *   1. orc_push(): Audio-Thread, kopiert nur Samples (44,1 kHz, int16 mono) in einen Ringpuffer.
 *   2. orc_pump(): Hauptschleife (playdate.update), liest den Ring, FIR-Tiefpass + lineare
 *      Interpolation auf 16 kHz, automatische Pegelanpassung (AGC: Ziel -20 dBFS RMS, höchstens
 *      +24 dB, Rauschsperre, weicher Limiter), kodiert 20-ms-Rahmen (320 Samples) mit libopus
 *      (SILK, VOIP) und schreibt Pakete gepuffert über eine Senke (Datei).
 *   3. orc_finish(): Rest mit Stille auffüllen, Puffer schreiben.
 *
 * Dateiformat PDOP v1 (alle Zahlen big-endian):
 *   "PDOP" | u8 Version (1) | u8 Rahmenlänge in ms (20) | u32 Abtastrate (16000) | u16 reserviert (0)
 *   danach je Paket: u16 Länge + Daten.
 *     Länge ohne Bit 15: Opus-Paket.
 *     Länge mit Bit 15 (0x8000 | n): Rückfall-Paket mit n Bytes PCM, signed 8 Bit, halbe Abtastrate
 *     (8 kHz), wenn der Encoder während der Aufnahme scheitert (Spec 049, Grund „lauf“).
 *   Ein abgeschnittenes letztes Paket (Absturz) ignoriert der Decoder.
 */
#ifndef OPUSREC_CORE_H
#define OPUSREC_CORE_H

#include <stdint.h>
#include <stddef.h>

#define ORC_IN_RATE 44100
#define ORC_OUT_RATE 16000
#define ORC_FRAME_MS 20
#define ORC_FRAME (ORC_OUT_RATE * ORC_FRAME_MS / 1000)  /* 320 Samples */
#define ORC_RING (1 << 16)                               /* 65536 Samples = 1,49 s bei 44,1 kHz */
#define ORC_HIST 64                                      /* Verzögerungsleitung des FIR (>= Taps) */
#define ORC_OUTBUF 4096                                  /* Schreibpuffer für die Datei */
#define ORC_MAXPACKET 400                                /* SILK WB 12 kbit/s: ~30 Bytes je Rahmen */
#define ORC_HEADER 12

/* AGC (Verstärkung in Q12, 4096 = 1,0) */
#define ORC_AGC_TARGET 3277      /* Ziel-RMS -20 dBFS */
#define ORC_AGC_GATE 58          /* Rauschsperre: unter -55 dBFS RMS Verstärkung halten */
#define ORC_AGC_MAX 65535        /* +24 dB */
#define ORC_AGC_MIN 1024         /* -12 dB */
#define ORC_AGC_START 8192       /* +6 dB zum Start */
#define ORC_AGC_KNEE 20000       /* Limiter-Knie, -4,3 dBFS */

/* Fehler (orc.error) */
enum {
	ORC_OK = 0,
	ORC_ERR_ALLOC = 1,    /* Speicher */
	ORC_ERR_INIT = 2,     /* opus_encoder_create bzw. ctl */
	ORC_ERR_WRITE = 3,    /* Datei schreiben */
	ORC_ERR_ENCODE = 4    /* opus_encode < 0 (Rückfall auf PCM-Pakete für den Rest) */
};

typedef int (*orc_write_fn)(void *ud, const void *buf, int len); /* liefert len oder < 0 */
typedef void *(*orc_alloc_fn)(size_t size);
typedef void (*orc_free_fn)(void *p);
typedef uint32_t (*orc_clock_fn)(void);  /* Mikrosekunden, nur für die Messung (darf NULL sein) */

typedef struct orc {
	/* Ring: Audio-Thread schreibt head, Hauptschleife tail */
	int16_t *ring;
	volatile uint32_t head;
	volatile uint32_t tail;
	volatile uint32_t dropped;   /* Samples, die nicht mehr in den Ring passten */

	/* Herunterrechnen 44,1 → 16 kHz */
	int16_t hist[2 * ORC_HIST];
	int hpos;
	int32_t yprev;
	int rel;                     /* Position der nächsten Ausgabe relativ zum vorigen Eingang, in 1/160 */

	/* Rahmen und Encoder */
	int16_t frame[ORC_FRAME];
	int fill;

	/* AGC */
	int agc;                     /* 1 = an (Standard) */
	int32_t agc_gain;            /* Q12 */
	uint64_t agc_env;            /* geglättete Leistung (x²) */
	void (*tap)(void *ud, const int16_t *pcm, int n);  /* Prüfstand: 16-kHz-Rahmen nach der AGC */
	void *tap_ud;
	void *enc;                   /* OpusEncoder* */
	int pcm_mode;                /* 1: Encoder ist gescheitert, Rest als PCM-Pakete */

	/* Ausgabe */
	uint8_t out[ORC_OUTBUF];
	int outlen;
	orc_write_fn write;
	void *ud;

	/* Zahlen für status() */
	uint32_t frames;
	uint32_t pcm_frames;
	uint32_t bytes;              /* geschriebene Bytes inkl. Kopf */
	uint32_t in_samples;
	int error;
	int peak;                    /* höchster Betrag seit dem letzten orc_level() */
	float level;
	orc_clock_fn clock;
	uint32_t enc_us_total;
	uint32_t enc_us_max;
} orc;

/* Encoder anlegen und Kopf schreiben. ring: Puffer für ORC_RING Samples, gehört dem Aufrufer und
 * bleibt über das Ende der Aufnahme hinaus gültig (der Audio-Thread kann noch einmal hineinschreiben).
 * bitrate z. B. 12000, narrowband 0/1, complexity 0..10.
 * Liefert ORC_OK oder einen Fehler; bei Fehler ist nichts mehr zu tun als orc_free(). */
int orc_init(orc *s, int16_t *ring, int bitrate, int narrowband, int complexity, orc_write_fn write, void *ud);

/* Audio-Thread: nur kopieren. Liefert die Zahl verworfener Samples (Ring voll). */
int orc_push(orc *s, const int16_t *in, int n);

/* Hauptschleife: höchstens max_frames Rahmen kodieren. Liefert die Zahl kodierter Rahmen,
 * < 0 bei einem Schreibfehler (dann ist die Aufnahme zu beenden). */
int orc_pump(orc *s, int max_frames);

/* Rest des Rings verarbeiten, letzten Rahmen mit Stille auffüllen, Puffer schreiben. */
int orc_finish(orc *s);

/* Pegel 0..1 (Spitze seit dem letzten Aufruf, mit Abklingen) */
float orc_level(orc *s);

/* Encoder freigeben (der Ring gehört dem Aufrufer) */
void orc_free(orc *s);

/* Größe des Encoder-Zustands (opus_encoder_get_size) */
int orc_encoder_size(void);

/* Höchststand des Pseudo-Stacks von libopus (Bytes), siehe opusrec_alloc.h */
size_t orc_scratch_peak(void);
size_t orc_scratch_size(void);

/* Kopf des Formats in buf (ORC_HEADER Bytes) */
void orc_header(uint8_t *buf, uint32_t rate);

#endif
