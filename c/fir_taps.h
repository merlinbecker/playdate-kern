/*
 * Tiefpass vor dem Herunterrechnen 44,1 → 16 kHz (Spec 049).
 * 47 Taps, gefensterter Sinus cardinalis (Kaiser, beta 7), Grenzfrequenz 7,4 kHz, Q15, Summe 32768.
 * Dämpfung: 7 kHz -3 dB, 8 kHz -13 dB, 9 kHz -36 dB, ab 10 kHz < -75 dB.
 * Erzeugt mit numpy: h = sinc(2*fc/fs*n) * kaiser(47, 7); h /= sum(h); round(h * 32768).
 */
#ifndef ORC_FIR_TAPS_H
#define ORC_FIR_TAPS_H
#define ORC_FIR_TAPS 47
static const int16_t orc_fir_taps[ORC_FIR_TAPS] = {
	-2, -6, -2, 17, 32, 7, -61, -99, -16, 161, 237, 29, -357, -494, -44, 728,
	976, 59, -1515, -2079, -70, 4370, 9014, 10998, 9014, 4370, -70, -2079, -1515, 59, 976, 728,
	-44, -494, -357, 29, 237, 161, -16, -99, -61, 7, 32, 17, -2, -6, -2
};
#endif
