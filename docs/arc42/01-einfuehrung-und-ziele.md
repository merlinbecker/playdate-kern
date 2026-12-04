# 1. Einführung und Ziele

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

Der Playdate-Kern ist der Teil einer Playdate-App, der nichts mit ihrer Darstellung zu tun hat: Sprache aufnehmen, sicher an einen Server bringen und das Gerät mit dem Server koppeln. Er ist in Pocket Concierge entstanden und liegt jetzt in einem eigenen Repo, damit eine zweite Playdate-App denselben Kern nutzen kann, ohne Code zu kopieren.

## Aufgaben

- Aufnahme mit Opus im C-Teil (16 kHz, 12 kbit/s, bis 2 Minuten), Rückfall auf PCM nur bei echtem Fehler.
- Sendepuffer: Jede Aufnahme und jede Interaktion bleibt im Speicher, bis der Server sie bestätigt.
- Netz: eine gehaltene Verbindung, Vorwärmen während der Aufnahme, Upload über die TCP-API mit echtem Fortschritt.
- Kopplung per Gerätecode und Netztest, beide ohne eigene Darstellung.

## Qualitätsziele

| Ziel | Bedeutung |
| --- | --- |
| Keine Aufnahme geht verloren | Absturz, Funkloch oder Neustart kosten höchstens Zeit, nie Daten. |
| Wiederverwendbar | Eine App richtet den Kern mit einem Aufruf `Kern.setup{…}` ein, ohne den Kern zu ändern. |
| Prüfbar ohne Gerät | Lua-Tests, Linux-Prüfstand und Gerätebau laufen in der CI. |
