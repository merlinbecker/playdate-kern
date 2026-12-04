# 12. Glossar

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

| Begriff | Bedeutung |
| --- | --- |
| Kern | dieses Repo: alles einer Playdate-App ohne Darstellung |
| App | eine Playdate-App, die den Kern als Submodul einbindet |
| PDOP | Dateiformat einer Opus-Aufnahme: Kopf mit Rate und Rahmenlänge, dann Pakete mit Länge |
| Puffer (Outbox) | Liste der Aufnahmen und Interaktionen, die noch nicht bestätigt sind |
| Absturzmarke | Eintrag im Datastore während einer Opus-Aufnahme |
| Vorwärmen | Verbindung während der Aufnahme aufbauen und halten |
| Kopplung | Gerätecode auf dem Gerät, Bestätigung auf dem Server, Schlüssel zurück |
| Prüfstand | Linux-Programm, das den C-Kern mit einer Sprachprobe prüft |
