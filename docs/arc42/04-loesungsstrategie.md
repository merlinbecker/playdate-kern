# 4. Lösungsstrategie

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

- **Rechnen in C, Abläufe in Lua.** Herunterrechnen, AGC und Opus laufen im Mikrofon-Callback in C (`opusrec`); Puffer, Netz und Kopplung bleiben in Lua, wo sie mit Attrappen testbar sind.
- **Erst speichern, dann senden.** Jede Aufnahme landet als Datei `rec/<id>.raw` und als Eintrag im Datastore, bevor ein Byte gesendet wird. Gelöscht wird erst nach `done` mit 2xx.
- **Eine Verbindung, gehalten.** Eine Anfrage gleichzeitig über eine gemerkte Verbindung; während der Aufnahme wird sie vorgewärmt, damit das Senden sofort beginnt.
- **Konfiguration statt Verzweigung.** Alles, was Apps unterscheidet, steht in `Kern.config`; die Module lesen es erst beim Aufruf.
- **Einbinden als Submodul.** Apps holen den Kern als Git-Submodul und zeigen mit einem symbolischen Link `source/kern` auf `lua/`.
