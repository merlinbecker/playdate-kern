"""Pegelprüfung der AGC im Prüfstand (Nachtrag Spec 049).

    python agc_check.py scale in.wav out.wav -30     # Spitze der Probe auf -30 dBFS setzen
    python agc_check.py check agc.raw [--target -20] [--tol 6] [--name leise]
    python agc_check.py noise out.wav 5 -70           # Rauschen mit -70 dBFS RMS, 22,05 kHz
    python agc_check.py silent agc.raw --max -58      # Rauschsperre: Stille bleibt leise

check liest die 16-kHz-Rahmen nach der AGC (s16le, opusrec_test mit 6. Argument) und prüft:
- Sprach-RMS (20-ms-Rahmen mit Sprache, ab der zweiten Sekunde) liegt in target ± tol dBFS,
- kein Clipping: höchster Betrag < 32700.
Ausgabe: Markdown-Zeilen; Exit 1, wenn eine Grenze verletzt ist.
"""
import argparse
import sys
import wave

import numpy as np


def db(x):
    return 20 * np.log10(max(x, 1e-9) / 32768)


def scale(a):
    with wave.open(a.src, "rb") as w:
        params = w.getparams()
        x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64)
    peak = np.abs(x).max()
    y = x * (32767 * 10 ** (a.peak_db / 20)) / peak
    with wave.open(a.dst, "wb") as w:
        w.setparams(params)
        w.writeframes(np.clip(np.round(y), -32768, 32767).astype("<i2").tobytes())


def noise(a):
    rng = np.random.default_rng(7)
    x = rng.standard_normal(int(22050 * a.seconds)) * 32768 * 10 ** (a.level_db / 20)
    with wave.open(a.dst, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(22050)
        w.writeframes(np.clip(np.round(x), -32768, 32767).astype("<i2").tobytes())


def silent(a):
    y = np.fromfile(a.raw, dtype="<i2").astype(np.float64)
    level = db(np.sqrt((y ** 2).mean()))
    ok = level <= a.max
    print(f"| AGC Stille (Rauschsperre): RMS | {level:.1f} dBFS (Grenze ≤ {a.max}) {'✔' if ok else '✘'} |")
    return 0 if ok else 1


def check(a):
    y = np.fromfile(a.raw, dtype="<i2").astype(np.float64)
    frames = y[: len(y) // 320 * 320].reshape(-1, 320)
    rms = np.sqrt((frames ** 2).mean(axis=1))
    level = 20 * np.log10(np.maximum(rms, 1e-9) / 32768)
    active = (level > level.max() - 30) & (level > -60)
    active[:50] = False                                # erste Sekunde: AGC schwingt ein
    speech = 10 * np.log10(np.mean(10 ** (level[active] / 10))) if active.any() else -99.0
    peak = np.abs(y).max()
    ok_level = abs(speech - a.target) <= a.tol
    ok_peak = peak < 32700
    print(f"| AGC {a.name}: Sprach-RMS | {speech:.1f} dBFS (Ziel {a.target} ± {a.tol}) {'✔' if ok_level else '✘'} |")
    print(f"| AGC {a.name}: Spitze | {db(peak):.1f} dBFS ({int(peak)}, Grenze < 32700) {'✔' if ok_peak else '✘'} |")
    return 0 if ok_level and ok_peak else 1


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("scale")
    s.add_argument("src")
    s.add_argument("dst")
    s.add_argument("peak_db", type=float)
    c = sub.add_parser("check")
    c.add_argument("raw")
    c.add_argument("--target", type=float, default=-20.0)
    c.add_argument("--tol", type=float, default=6.0)
    c.add_argument("--name", default="")
    n = sub.add_parser("noise")
    n.add_argument("dst")
    n.add_argument("seconds", type=float)
    n.add_argument("level_db", type=float)
    q = sub.add_parser("silent")
    q.add_argument("raw")
    q.add_argument("--max", type=float, default=-58.0)
    a = ap.parse_args()
    if a.cmd == "scale":
        scale(a)
        return 0
    if a.cmd == "noise":
        noise(a)
        return 0
    if a.cmd == "silent":
        return silent(a)
    return check(a)


if __name__ == "__main__":
    sys.exit(main())
