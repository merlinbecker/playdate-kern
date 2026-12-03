"""Zahlen des Prüfstands (opusrec_test, JSON) als Markdown-Zeilen; Exit 1 bei verletzter Grenze.

Grenzen: Pseudo-Stack höchstens 50 % genutzt, keine verworfenen Samples, kein PCM-Rückfall.
"""
import json
import sys

s = json.load(open(sys.argv[1]))
sec = s["frames"] * 0.02
heap = s["encoder_size"] + s["ring_bytes"] + s["state_bytes"] + s["scratch_size"]
print(f"| Rechenzeit je 20-ms-Rahmen (x86 der CI, grob) | {s['enc_us_avg']:.0f} µs, Spitze {s['enc_us_max']} µs |")
print(f"| 25 s / 2 min hochgerechnet | {s['bytes'] / sec * 25 / 1024:.0f} KB / {s['bytes'] / sec * 120 / 1024:.0f} KB |")
print(f"| Heap: Encoder + Ring + Kern + Pseudo-Stack | {s['encoder_size']} + {s['ring_bytes']} + {s['state_bytes']}"
      f" + {s['scratch_size']} = {heap} Bytes |")
print(f"| Pseudo-Stack genutzt | {s['scratch_peak']} von {s['scratch_size']} Bytes |")
print(f"| Verworfene Samples / größter Rückstand im Ring | {s['dropped']} / {s['max_lag']} |")
bad = s["scratch_peak"] * 2 > s["scratch_size"] or s["dropped"] or s["pcm_frames"]
if bad:
    print("\n**Fehler: Pseudo-Stack über 50 %, verworfene Samples oder PCM-Rückfall**")
sys.exit(1 if bad else 0)
