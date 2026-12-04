# 8. Querschnittliche Konzepte

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

## Konfiguration

`Kern.setup{…}` übernimmt bekannte Schlüssel in `Kern.config`; unbekannte sind ein Fehler. Die Vorgaben sind die Werte, mit denen der Kern entstanden ist (Endpunkte `/rec…`, Datastore `settings`, `outbox`, `opusrec`, Art `playdate`), Texte sind neutral. Die Module lesen die Werte erst beim Aufruf, die Reihenfolge der Imports spielt keine Rolle.

## Absturzmarke

Vor einer Opus-Aufnahme schreibt der Kern eine Marke in den Datastore (`opusStore`) und löscht sie nach dem Ende. Steht sie beim Start noch da, war der C-Teil beteiligt: Opus bleibt aus, bis sich die Version (`Kern.version()`) ändert, und ein Bericht geht an `diagPath`.

## Rückfälle

Ohne C-Teil, bei Fehler beim Start oder während der Aufnahme nimmt der Kern PCM auf (8 Bit, gemittelt, normalisiert). Ohne TCP-API oder bei TLS-Fehler sendet er über HTTP. Jeder Rückfall steht mit Grund im `done` (`codec`, `grund`, `weg`).

## Diagnose

Kurze Berichte (höchstens 8 Schlüssel) an `diagPath`: Upload-Fehler höchstens einmal je Minute, Absturz, Netztest. Kein Inhalt der Aufnahme.

## Einbinden

Submodul unter `<app>/kern`, symbolischer Link `source/kern → ../kern/lua`, `import "kern/…"`. Hat die App eigenen C-Code, setzt sie `KERN_APP_EVENTHANDLER` und ruft `kern_opusrec_event` aus ihrem `eventHandler`.
