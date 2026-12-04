# Feature Specification: Teilabruf großer Dateien

**Feature Branch**: `003-teilabruf`

**Created**: 2026-12-04

**Status**: umgesetzt (Hardware-Probe offen)

**Input**: Befund vom Gerät mit Spec 002 (04.12., 18:57): Diagnose `phase body, st 200, got 10818, want 12608, ms 70578, Zeitüberschreitung`, kein `early`. Der Server sendet die Datei ganz; am Gerät fehlen immer die letzten ~1,8 KB. Bisher kam nie eine Antwort über ~10,8 KB ganz an. Wunsch: (a) je Frame lesen (seit Spec 002 so), Lesepuffer größer; (b) unabhängig vom SDK große Dateien in Teilen über Range-Anfragen (Teile ≤ 8 KB) über die gehaltene Verbindung laden, zusammensetzen, Länge prüfen.

Betroffene arc42-Kapitel: 6, 8, 11.

## Entscheidungen

1. **`Net.fetch(path, cb, extra)`**: GET in Teilen zu `Net.PART_SIZE` (8192) mit `Range: bytes=a-b`. Erster Teil mit den Kopfzeilen der App (z. B. `If-None-Match`, 304 wird durchgereicht), ab dem zweiten `If-Range: <ETag>`. Jeder Teil muss als 206 mit passendem `Content-Range` (Start, Länge, gleiche Gesamtgröße) kommen; am Ende muss die Länge der zusammengesetzten Datei der Gesamtgröße entsprechen. Ergebnis wie `Net.request`: `cb(true, 200, body, {ETag, Content-Length})`.
2. **Rückfälle**: 200 auf den ersten Teil (Server ohne Ranges) oder auf einen späteren (Datei geändert, `If-Range` passt nicht) → die ganze Antwort gilt. Status 0 bei einem Teil → bis zu `PART_TRIES` (3) Versuche je Teil, die Verbindung baut der Kern dabei neu auf. Andere Status gehen an die App.
3. **Ein Platz**: `Net.busy` bleibt über alle Teile gesetzt; der nächste Teil startet aus `Net.update`, nie aus einem Callback (Erlaubnisdialog des SDK).
4. **Anzeige**: `Net.info()` zählt über alle Teile (`got`, `want` = Gesamtgröße, `ms` ab dem ersten Teil, `part`); auch zwischen zwei Teilen.
5. **Lesepuffer**: `setReadBufferSize(32768)`, wenn das SDK es anbietet (Lua-API nicht sicher dokumentiert, daher per `pcall`).

## Annahmen

- 8 KB je Teil liegt sicher unter der Grenze, an der der Empfang abriss (Antworten bis 9,7 KB kamen immer an). Kosten: eine Anfrage je 8 KB auf derselben Verbindung.
- Der Server unterstützt einen Bereich je Anfrage mit starkem ETag (Pocket Concierge Spec 055).

## Acceptance

1. 20 000 Bytes in drei Teilen über eine Verbindung, Ergebnis gleich der Datei, ETag und Länge in den Kopfzeilen.
2. Server ohne Ranges → 200 mit ganzer Datei; 304 durchgereicht.
3. Teil scheitert dreimal → Fehler mit Summen in `Net.last` (8192/12608); beim nächsten Abruf durch.
4. Datei mittendrin geändert → ganze neue Datei.
