# Implementation Plan: Stillstand im Teilabruf

**Branch**: `004-stillstand` | **Date**: 2026-12-05 | **Spec**: [spec.md](spec.md)

## Summary

Ein Teil von `Net.fetch` endet bei Stillstand nach dem Kopf (4 s) mit dem Empfangenen; `Net.fetch` setzt ab dem tatsächlichen Stand fort und schaltet in den Schluss-Modus (frische Verbindung je Teil, `Connection: close`). Schließen des Servers ist beim Teilabruf das Ende eines Teils. `stalls` und `close` machen das in der Diagnose sichtbar.

## Technical Context

**Language/Version**: Lua 5.4 (Playdate SDK 3.x) · **Testing**: pytest mit lupa, Attrappe in `tests/umgebung.py` · **Target**: Playdate (WLAN-Modul) · **Abhängigkeiten**: keine neuen.

## Constitution Check

- I. Öffentlich und generisch: keine Namen von Apps, keine Hostnamen. ✓
- II. `Kern.setup`: keine neue Vorgabe; neue Werte nur in `Net` (README). ✓
- III. Robust und sparsam: eine Anfrage gleichzeitig bleibt; Schluss-Modus kostet TLS-Aufbauten, nur nach einem Stillstand. ✓
- IV. Testbar ohne Gerät: alles in der Attrappe; Hardware-Probe offen. ✓
- V. arc42 6, 8, 11 im selben Commit; Diagramm als PlantUML. ✓

## Umsetzung (`lua/net.lua`)

- `drain`: Ankunft des Kopfs setzt `lastData` (Frist zählt ab dem Kopf).
- `start(…, fetch)`: Ist `fetch.close` gesetzt, wird die gemerkte Verbindung verworfen, die neue mit `setKeepAlive(false)` geöffnet und `Connection: close` gesendet; `req.close` verhindert das Halten nach Erfolg.
- `finish(ok, early)`: `early` ist `true` (Länge ganz da, zählt in `Net.early`) oder `"stall"`/`"closed"` (Teilabruf, zählt nicht); `req.early` bleibt boolesch.
- Closed-Callback: bei `fetch` `finish(true, "closed")`, sonst wie bisher `finish(false)`.
- `Net.update`: nach der Prüfung „Länge ganz da“ beim Teilabruf `Status > 0` und `now - lastData > Net.STALL_MS` → `finish(true, "stall")`; danach Wächter und Obergrenze wie bisher.
- `Net.fetch`: 206 mit kürzerem Körper wird angenommen (`stalls`, Schluss-Modus, `Net.closeParts`), leerer Körper zählt als Versuch (`"Stillstand"`); 200 kürzer als `Content-Length` ebenso; `done` schreibt `stalls`/`close` in `Net.last`. `If-Range` ab Stand > 0.
- `Net.info`: `stalls`, `close` bei Teilabrufen.

## Project Structure

```text
lua/net.lua                       # Verhalten
tests/test_netz.py                # 5 neue Tests (Attrappe unverändert ausreichend)
README.md                         # Schnittstelle Net
docs/arc42/06, 08, 11             # Laufzeit, Empfang, Risiko
specs/004-stillstand-im-teilabruf # diese Spec
```

## Complexity Tracking

Keine Abweichung von der Verfassung.
