#!/usr/bin/env bash
# CI-Prüfung des Opus-Kerns unter Linux (Spec 049, in Pocket Concierge: Workflow pdx-build.yml, Job opus-linux).
#   ci-check.sh <Arbeitsordner> <python mit numpy>
# Erwartet: <kern>/c/test/build/opusrec_test, espeak-ng, libopus0. Schreibt den Bericht nach
# $GITHUB_STEP_SUMMARY (ohne CI nach stdout). Exit 1, wenn eine Grenze verletzt ist.
set -euo pipefail
work="$1"
py="$2"
here="$(cd "$(dirname "$0")" && pwd)"
bin="$here/build/opusrec_test"
out="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
mkdir -p "$work"

# Etwa 25 s deutscher Text: Zahlen, Zischlaute, Umlaute
text="Guten Morgen. Bitte erinnere mich heute um fünfzehn Uhr an den Zahnarzttermin. \
Außerdem brauche ich für das Wochenende noch Milch, Brot, Käse und frisches Gemüse. \
Schreib dem Hausmeister, dass die Heizung im Flur seit Dienstag nicht mehr richtig warm wird. \
Zum Schluss: Wie wird das Wetter morgen früh zwischen sechs und neun Uhr?"
espeak-ng -v de -s 150 -w "$work/probe.wav" "$text"

{
  echo "### Opus-Kern unter Linux (Spec 049)"
  echo ""
  echo "Sprachprobe: espeak-ng, deutsch, 22,05 kHz, im Prüfstand auf 44,1 kHz gebracht (wie das Mikrofon),"
  echo "dann derselbe Weg wie auf dem Gerät (Ring, Tiefpass, 16 kHz, Opus). Dekodiert mit server/opusdec.py."
  echo ""
} >> "$out"

status=0
# Bitrate, Schmalband, Komplexität
for cfg in "12000 0 1" "12000 0 0" "12000 0 2" "8000 1 1"; do
  read -r rate nb cx <<< "$cfg"
  name="wb-${rate}-c${cx}"
  band=7000
  if [ "$nb" = 1 ]; then name="nb-${rate}-c${cx}"; band=3400; fi
  "$bin" "$work/probe.wav" "$work/$name.pdop" "$rate" "$nb" "$cx" > "$work/$name.json"
  {
    echo "#### $name"
    echo ""
    echo "| Messung | Wert |"
    echo "|---|---|"
  } >> "$out"
  "$py" "$here/quality.py" "$work/probe.wav" "$work/$name.pdop" "$work/$name.json" --max-hz "$band" >> "$out" || status=1
  "$py" "$here/stats_report.py" "$work/$name.json" >> "$out" || status=1
  echo "" >> "$out"
done
# AGC (Nachtrag): leise (Spitze -30 dBFS), laut (Spitze -0,1 dBFS), Stille (Rauschen -70 dBFS RMS)
{
  echo "#### AGC (Ziel -20 dBFS RMS, höchstens +24 dB, Rauschsperre, weicher Limiter)"
  echo ""
  echo "| Messung | Wert |"
  echo "|---|---|"
} >> "$out"
for lvl in -30 -0.1; do
  "$py" "$here/agc_check.py" scale "$work/probe.wav" "$work/agc$lvl.wav" "$lvl"
  "$bin" "$work/agc$lvl.wav" "$work/agc$lvl.pdop" 12000 0 1 "$work/agc$lvl.raw" > "$work/agc$lvl.json"
  "$py" "$here/agc_check.py" check "$work/agc$lvl.raw" --name "Spitze $lvl dBFS" >> "$out" || status=1
done
"$py" "$here/agc_check.py" noise "$work/stille.wav" 5 -70
"$bin" "$work/stille.wav" "$work/stille.pdop" 12000 0 1 "$work/stille.raw" > "$work/stille.json"
"$py" "$here/agc_check.py" silent "$work/stille.raw" --max -58 >> "$out" || status=1
echo "" >> "$out"
# Bericht auch ins Log (die Zusammenfassung ist über die API nicht lesbar)
[ "$out" = /dev/stdout ] || cat "$out"
exit "$status"
