"""Qualitätsprüfung des Opus-Wegs (Spec 049, CI): Referenz-WAV gegen dekodiertes PDOP.

    python quality.py ref.wav aufnahme.pdop stats.json [--min-spec 0.80] [--max-lsd 12] [--tol-ms 40]

- Referenz: das Original-WAV mit FFT-Resampling auf 16 kHz (unabhängig vom Resampler im Kern).
- Dekodiert wird mit dem Decoder des Servers (server/opusdec.py, ctypes gegen libopus). Der Ordner mit
  opusdec.py kommt aus OPUSDEC_DIR; ohne die Variable sucht das Skript oberhalb des Kerns nach
  server/opusdec.py (Spec 053: der Kern kennt das Repo der App nicht).
- Dauer: dekodiert gegen Referenz, höchstens --tol-ms Abweichung (Rahmen auf 20 ms aufgefüllt).
- Ausrichtung per Kreuzkorrelation (Verzögerung von Tiefpass und Codec, höchstens 60 ms).
- Maße: Korrelation der Wellenform (nur Bericht; SILK erhält die Wellenform nicht genau),
  Korrelation der Log-Spektren in 100 Hz .. --max-hz (Standard 7 kHz; geprüft, --min-spec) und
  Log-Spektral-Distanz in dB nach Ausgleich des mittleren Pegelunterschieds (die AGC verstärkt
  absichtlich; geprüft, --max-lsd), jeweils nur über Rahmen mit Sprache.
Ausgabe: Markdown-Zeilen für den Job-Bericht; Exit 1, wenn eine Grenze verletzt ist.
"""
import argparse
import json
import os
import sys
import wave
from pathlib import Path

import numpy as np



def opusdec_dir():
    env = os.environ.get("OPUSDEC_DIR")
    if env:
        return Path(env)
    for up in Path(__file__).resolve().parents:
        if (up / "server" / "opusdec.py").is_file():
            return up / "server"
    sys.exit("opusdec.py nicht gefunden: OPUSDEC_DIR setzen")


sys.path.insert(0, str(opusdec_dir()))
import opusdec  # noqa: E402

RATE = 16000


def read_wav(path):
    with wave.open(str(path), "rb") as w:
        assert w.getnchannels() == 1 and w.getsampwidth() == 2
        rate = w.getframerate()
        data = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64)
    return data, rate


def resample(x, src, dst):
    n = int(round(len(x) * dst / src))
    spec = np.fft.rfft(x)
    keep = n // 2 + 1
    out = np.zeros(keep, dtype=complex)
    m = min(keep, len(spec))
    out[:m] = spec[:m]
    return np.fft.irfft(out, n) * n / len(x)


def logspec(x, max_hz, nfft=512, hop=160):
    win = np.hanning(nfft)
    frames = [x[i:i + nfft] * win for i in range(0, len(x) - nfft, hop)]
    mag = np.abs(np.fft.rfft(np.array(frames), axis=1))
    freqs = np.fft.rfftfreq(nfft, 1 / RATE)
    band = (freqs >= 100) & (freqs <= max_hz)
    return 20 * np.log10(mag[:, band] + 1e-3)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ref")
    ap.add_argument("pdop")
    ap.add_argument("stats")
    ap.add_argument("--min-spec", type=float, default=0.80)
    ap.add_argument("--max-lsd", type=float, default=12.0)
    ap.add_argument("--tol-ms", type=float, default=40.0)
    ap.add_argument("--max-hz", type=float, default=7000.0, help="obere Bandgrenze (Schmalband: 3400)")
    a = ap.parse_args()

    raw, rate = read_wav(a.ref)
    ref = resample(raw, rate, RATE)
    pcm, drate = opusdec.decode(Path(a.pdop).read_bytes())
    assert drate == RATE
    dec = np.frombuffer(pcm, dtype="<i2").astype(np.float64)

    dur_ref, dur_dec = len(ref) / RATE * 1000, len(dec) / RATE * 1000
    # Der Kern füllt den letzten Rahmen auf: höchstens ein Rahmen (20 ms) mehr ist Absicht
    dur_diff = dur_dec - dur_ref

    # Verzögerung suchen (0 .. 60 ms)
    n = min(len(ref), len(dec))
    best, lag = -2.0, 0
    for d in range(0, int(0.06 * RATE)):
        r = ref[: n - d]
        s = dec[d:n]
        c = float(np.dot(r, s) / (np.linalg.norm(r) * np.linalg.norm(s) + 1e-9))
        if c > best:
            best, lag = c, d
    r = ref[: n - lag]
    s = dec[lag:n]

    lr, ls = logspec(r, a.max_hz), logspec(s, a.max_hz)
    k = min(len(lr), len(ls))
    lr, ls = lr[:k], ls[:k]
    energy = lr.max(axis=1)
    speech = energy > energy.max() - 40           # Rahmen mit Sprache (bis 40 dB unter dem Maximum)
    spec_corr = float(np.corrcoef(lr[speech].ravel(), ls[speech].ravel())[0, 1])
    # Pegel ausgleichen: die AGC verstärkt absichtlich; gemessen wird nur die Form des Spektrums
    gain_db = float(np.mean(ls[speech] - lr[speech]))
    lsd = float(np.mean(np.sqrt(np.mean((lr[speech] - ls[speech] + gain_db) ** 2, axis=1))))

    stats = json.loads(Path(a.stats).read_text())
    kbps = stats["bytes"] * 8 / (dur_dec / 1000) / 1000
    ok_dur = -a.tol_ms <= dur_diff <= a.tol_ms
    ok_spec = spec_corr >= a.min_spec
    ok_lsd = lsd <= a.max_lsd
    print(f"| Dauer Referenz / dekodiert | {dur_ref:.0f} ms / {dur_dec:.0f} ms (Abweichung {dur_diff:+.0f} ms, "
          f"Grenze ±{a.tol_ms:.0f}) {'✔' if ok_dur else '✘'} |")
    print(f"| Verzögerung, Pegelunterschied (AGC) | {lag / RATE * 1000:.1f} ms, {gain_db:+.1f} dB |")
    print(f"| Korrelation Wellenform | {best:.3f} (nur Bericht) |")
    print(f"| Korrelation Log-Spektrum 0,1–{a.max_hz / 1000:.1f} kHz | {spec_corr:.3f} (Grenze ≥ {a.min_spec}) {'✔' if ok_spec else '✘'} |")
    print(f"| Log-Spektral-Distanz | {lsd:.1f} dB (Grenze ≤ {a.max_lsd}) {'✔' if ok_lsd else '✘'} |")
    print(f"| Größe | {stats['bytes']} Bytes, {kbps:.1f} kbit/s mit Kopf und Längen |")
    return 0 if ok_dur and ok_spec and ok_lsd else 1


if __name__ == "__main__":
    sys.exit(main())
