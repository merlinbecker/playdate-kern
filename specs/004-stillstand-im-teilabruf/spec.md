# Feature Specification: Stillstand im Teilabruf

**Feature Branch**: `004-stillstand`

**Created**: 2026-12-05

**Status**: umgesetzt (Hardware-Probe offen)

**Input**: Befund vom Gerät mit Spec 003: `Net.fetch` holt Teile zu 8192 Bytes über die gehaltene Keep-alive-Verbindung. Teil 1 (der Server liefert nachweislich 206 mit vollen 8192 Bytes) kam nur bis 6656 Bytes an, danach 60 s nichts; Wächter → Wiederholung → wieder hängen. Vorher (ohne Teile) kamen von 12 608 Bytes 10 818 an. Es fehlen also jeweils ~1,5–1,8 KB am Ende der Antwort. Vermutung: SDK bzw. Funkmodul reichen die letzten Bytes erst bei Verbindungsende oder neuen Daten durch; die gehaltene Verbindung hält den Rest fest. Die Ursache ist nicht gesichert, deshalb robust bauen und messbar machen.

Betroffene arc42-Kapitel: 6, 8, 11. Schnittstelle: `README.md` (Net).

## User Scenarios & Testing

### User Story 1 – Teil bleibt stehen, Datei kommt trotzdem an (Priority: P1)

Eine App (z. B. eine zweite Playdate-App) lädt mit `Net.fetch` eine Datei über 8 KB. Ein Teil bleibt vor dem Ende stehen. Statt 60 s auf den Wächter zu warten und denselben Teil erneut hängen zu sehen, nimmt der Kern nach 4 s das Empfangene und holt den Rest ab dem tatsächlichen Stand.

**Independent Test**: Attrappe liefert Kopf und 6656 von 8192 Bytes, dann nichts.

**Acceptance Scenarios**:

1. **Given** Teil 1 bleibt bei 6656/8192 stehen, **When** `Net.STALL_MS` ohne Byte vergeht, **Then** endet der Teil, der nächste Range beginnt bei 6656, ab dann mit `Connection: close` und `setKeepAlive(false)`, die Datei ist am Ende vollständig und gleich, `stalls = 1`, `close = true`.
2. **Given** Schluss-Modus, **When** der Server nach einem vollständigen Teil die Verbindung schließt, **Then** gilt der Teil als fertig (kein Fehler).
3. **Given** ein Teil kommt ohne ein Byte Körper, **When** das `PART_TRIES`-mal passiert, **Then** Fehler `"Stillstand"`, `Net.last` mit `stalls`.

### User Story 2 – Gewöhnliche Anfragen bleiben, wie sie sind (Priority: P1)

`Net.request` (Upload, Kopplung, kleine Abfragen) darf lange Pausen haben (der Server rechnet); dort gilt nur der Wächter (60 s), und ein Schließen mitten in der Antwort bleibt ein Fehler.

**Acceptance Scenarios**:

1. **Given** `Net.request` mit Kopf und halbem Körper, **When** 12 s nichts kommt, **Then** läuft die Anfrage weiter; erst nach `WATCHDOG_MS` Fehler „Zeitüberschreitung“.
2. **Given** `Net.request`, **When** der Server die Verbindung schließt, **Then** Fehler wie bisher.

### User Story 3 – Messbar (Priority: P2)

Die App zeigt in ihrer Diagnose, ob der Stillstand vorkam und ob der Schluss-Modus aktiv war, damit die Hardware-Probe die Vermutung bestätigen oder verwerfen kann.

**Acceptance Scenarios**:

1. **Given** ein Abruf mit Stillstand, **When** er endet (Erfolg oder Fehler), **Then** stehen `stalls` und `close` in `Net.last`; während des Abrufs in `Net.info()`.
2. **Given** ein Abruf ging in den Schluss-Modus, **When** die App später erneut `Net.fetch` aufruft, **Then** startet der Abruf gleich mit `Connection: close` (`Net.closeParts`).

### Edge Cases

- Kopf kommt erst spät: Die Frist zählt ab dem Kopf (der Kopf gilt als Lebenszeichen), nicht ab dem Start.
- Vor dem Kopf gilt weiter der Wächter (60 s), auch beim Teilabruf.
- Teil länger als angekündigt oder Start passt nicht → „Teil passt nicht“ (wie bisher).
- Server ohne Ranges (200) bleibt stehen: Antwort kürzer als `Content-Length` wird nicht als Datei weitergereicht, sondern zählt als Stillstand und Versuch.
- Schließen vor dem Kopf (Status 0) beim Teilabruf: Fehler des Teils, Wiederholung wie bisher.

## Requirements

### Functional Requirements

- **FR-001**: Für Anfragen eines Teilabrufs gilt `Net.STALL_MS = 4000`: Ist der Kopf da (Status > 0) und kommt seit dem letzten Byte (bzw. dem Kopf) so lange nichts, obwohl weniger als die erwartete Länge da ist, endet die Anfrage mit dem Empfangenen (Status aus dem Kopf). Die Verbindung wird verworfen wie beim frühen Abschluss. `Net.early` zählt das nicht.
- **FR-002**: `Net.fetch` nimmt einen 206-Teil an, wenn der Start von `Content-Range` dem Stand entspricht, die Gesamtlänge gleich bleibt und der Körper nicht länger als angekündigt ist. Ist er kürzer: `stalls + 1`, nächster Range ab dem tatsächlichen Stand. Fortschritt setzt die Versuche zurück. Ein Teil ohne Körper zählt als Versuch; nach `PART_TRIES` Fehler `"Stillstand"`. Am Ende wird die Länge geprüft.
- **FR-003**: Nach dem ersten unvollständigen Teil gilt der Schluss-Modus (`close = true`, `Net.closeParts = true` für die Sitzung): jeder weitere Teil auf frischer Verbindung mit `setKeepAlive(false)` und `Connection: close`; die Verbindung wird danach nicht gehalten.
- **FR-004**: Schließt der Server die Verbindung einer Anfrage eines Teilabrufs, endet sie mit dem Empfangenen (Status aus dem Kopf; ohne Kopf Status 0 wie bisher). Bei `Net.request` bleibt das Schließen ein Fehler.
- **FR-005**: `Net.info()` liefert bei Teilabrufen zusätzlich `stalls` und `close`; nach dem Ende eines Abrufs stehen beide in `Net.last` (Erfolg und Fehler).
- **FR-006**: Kopfkommentar von `net.lua` und `README.md` beschreiben Verhalten und Schnittstelle.

### Key Entities

- **Teilabruf** (`fetching`): zusätzlich `stalls` (Zahl unvollständiger Teile) und `close` (Schluss-Modus).
- **`Net.closeParts`**: Schluss-Modus für alle weiteren Abrufe der Sitzung; die App darf ihn setzen oder zurücksetzen.

## Success Criteria

- **SC-001**: In der Attrappe kommt eine Datei von 20 000 Bytes mit einem bei 6656 stehenden ersten Teil vollständig und gleich an, ohne den Wächter (60 s) zu erreichen.
- **SC-002**: Alle bisherigen Tests bleiben grün; `Net.request` verhält sich unverändert.
- **SC-003**: Auf dem Gerät zeigt die Diagnose `stalls` und `close`; mit dem Schluss-Modus kommt eine Datei über 10,8 KB an (Hardware-Probe).

## Annahmen

- Die Ursache liegt im SDK bzw. Funkmodul und betrifft das Ende einer Antwort auf einer gehaltenen Verbindung; ein Verbindungsende drückt den Rest heraus. Nicht gesichert; deshalb sind `stalls` und `close` messbar, und die Fortsetzung ab dem Stand hilft auch, wenn die Vermutung falsch ist.
- 4 s ohne Byte nach dem Kopf ist bei einem Teil von 8 KB kein normaler Zustand (der Server liefert Dateien sofort). Für gewöhnliche Anfragen gilt das nicht, deshalb nur beim Teilabruf.
- Das SDK sendet die Kopfzeile `Connection: close` mit und erlaubt `setKeepAlive(false)` je Verbindung; nach dem Schließen liefern `getBytesAvailable`/`read` noch den Rest und `getResponseStatus` den Status (sonst gilt der Status aus dem Kopf).
- Der Server versteht Ranges mit offenem Start (`bytes=6656-14847`) und beantwortet `Connection: close` mit Schließen nach der Antwort (übliches HTTP/1.1).
- Kosten des Schluss-Modus: je Teil ein neuer TCP-/TLS-Aufbau. Hingenommen, bis die Hardware-Probe zeigt, ob er nötig ist; `Net.closeParts` lässt sich von der App zurücksetzen.
- Keine geänderte Vorgabe von `Kern.setup`; neue Felder in `Net.info`/`Net.last` und neue Werte `Net.STALL_MS`, `Net.closeParts` sind Ergänzungen, keine App bricht.
