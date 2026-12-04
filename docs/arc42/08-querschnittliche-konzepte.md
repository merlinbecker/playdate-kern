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

`Net.info()` beschreibt die laufende Anfrage, `Net.last` die letzte: Pfad, Phase (`verbinden`, `kopf`, `body`, `fertig`, `fehler`, dazu `at`: wo sie endete), Bytes empfangen und erwartet, Status, Dauer, Fehler. Apps zeigen das an und schicken es bei Bedarf selbst an `diagPath` (Spec 002).

## Empfang

Der Kern verlässt sich nicht allein auf die Callbacks des SDK (Spec 002): `Net.update` liest jeden Frame, was ankommt; ist die angekündigte Länge ganz da, endet die Anfrage nach 1 s auch ohne Abschluss-Callback (die Verbindung wird dann neu aufgebaut, damit ein verspäteter Callback keine fremde Anfrage beendet). Der Wächter zählt ab dem letzten empfangenen Stück. So scheitern große Antworten nicht an einem fehlenden Callback oder an einer festen Gesamtzeit.

Am Gerät riss der Empfang trotzdem nach ~10,8 KB ab (Spec 003). Große Dateien holt `Net.fetch` deshalb in Teilen zu 8 KB mit `Range` über die gehaltene Verbindung, setzt sie zusammen und prüft die Länge gegen `Content-Range`. Ab dem zweiten Teil sichert `If-Range` mit dem ETag ab, dass alle Teile aus derselben Fassung stammen; kennt der Server keine Ranges, gilt die ganze Antwort.

## Einbinden

Submodul unter `<app>/kern`, symbolischer Link `source/kern → ../kern/lua`, `import "kern/…"`. Hat die App eigenen C-Code, setzt sie `KERN_APP_EVENTHANDLER` und ruft `kern_opusrec_event` aus ihrem `eventHandler`.
