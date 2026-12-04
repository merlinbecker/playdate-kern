# 10. Qualitätsszenarien

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

| Szenario | Erwartung | Geprüft durch |
| --- | --- | --- |
| Netz bricht mitten im Upload ab | Datei bleibt, neuer Versuch mit Pause bis 20 s, Fortsetzung ab dem letzten bestätigten Chunk | `tests/test_puffer.py`, `tests/test_netz.py` |
| App stürzt während einer Opus-Aufnahme ab | Aufnahme kommt beim Start in den Puffer, Opus aus bis zur nächsten Version, Bericht an `diagPath` | `tests/test_opus.py` |
| Zweite App mit eigenen Pfaden und Datastore-Namen | Keine Anfrage und keine Datei mit den Vorgaben | `tests/test_kern.py` |
| 25 s deutsche Sprache | Dauer ± 40 ms, Spektrum ähnlich, Rechenzeit und Speicher in den Grenzen | Prüfstand (`c/test/ci-check.sh`) |
| Gerätebau | `pdex.bin` im `.pdx` der Beispiel-App | CI, Job `pdc` |
