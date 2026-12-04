# Feature Specification: Empfang großer Antworten

**Feature Branch**: `fix/empfang-grosser-antworten`

**Created**: 2026-12-04

**Status**: umgesetzt (Hardware-Probe offen)

**Input**: Befund vom Gerät (04.12.) mit einer zweiten Playdate-App: Die Kopplung klappt, danach steht immer „offline / Zeitüberschreitung“. Der Server beantwortet die erste Datei (12,6 KB) jedes Mal mit 200 und sendet sie ganz; die App fragt die nächste Datei nie an. Wiederholung etwa einmal je Minute. Im Protokoll der Frontdoor war bis dahin keine Antwort an eine Playdate größer als ~10 KB. Wünsche: Zeitüberschreitung deutlich länger bzw. je empfangenem Stück zurückgesetzt, Diagnose (Datei, Bytes empfangen/erwartet, Phase, letzter Fehler), eine gehaltene Verbindung für mehrere Dateien.

Betroffene arc42-Kapitel: 6 (Laufzeit: Anfrage), 8 (Netz), 11 (Risiken).

## Befund

`Net.request` wartete allein auf den Abschluss-Callback des SDK (`setRequestCompleteCallback`). Kommt er nicht, beendet der Wächter die Anfrage nach 60 s **ab dem Start** mit „Zeitüberschreitung“, die App zeigt „offline“, verwirft die Verbindung und versucht es später erneut: genau das Bild am Gerät. Warum der Callback bei 12,6 KB ausbleibt (Lesepuffer des SDK, Keep-alive ohne Ende der Antwort, Callback nur bei vollem Puffer), sagt die Doku nicht; das klärt die Diagnose auf dem Gerät.

## Entscheidungen

1. **Lesen je Frame.** `Net.update` holt jeden Frame ab, was `getBytesAvailable` meldet, nicht nur im Request-Callback.
2. **Ende über die Länge.** Ist die Länge bekannt (`Content-Length`, sonst `getProgress`) und ganz empfangen, gilt die Anfrage nach `FINISH_GRACE_MS` (1 s) auch ohne Abschluss-Callback als fertig. `Net.early` zählt das. Die Verbindung wird danach verworfen, weil ein verspäteter Callback des SDK sonst die nächste Anfrage auf derselben Verbindung leer beenden würde. Kommt der Callback (Normalfall), bleibt die Verbindung offen (Keep-alive wie bisher).
3. **Wächter ab letztem Stück.** `WATCHDOG_MS` (60 s) zählt ab dem letzten empfangenen Byte (vor dem ersten: ab Start). Große Antworten dürfen dauern, solange Daten fließen. Obergrenze je Anfrage `MAX_MS` (10 min). Die Lesezeit des SDK bleibt 30 s.
4. **`Net.info()`.** Laufende bzw. letzte Anfrage als Tabelle: `path, method, phase, at, got, want, status, ms, err, early` (`at`: Phase, in der eine abgeschlossene Anfrage endete); Phasen `verbinden`, `kopf`, `body`, `fertig`, `fehler`. `Net.last` hält die letzte abgeschlossene. Die App zeigt das an und schickt es als Diagnose an den Server.

## Annahmen

- Uploads (PUT ohne Antwortkörper) bekommen während des Sendens keine Bytes; für sie gilt der Wächter wie bisher ab Start (60 s), denn vor dem ersten Byte zählt der Start.
- `getResponseHeaders` liefert die Kopfzeilen, sobald der Status da ist (SDK 3.x). Fehlt `Content-Length`, greift nur der Callback oder der Wächter.

## Acceptance

1. Antwort mit `Content-Length` kommt in Stücken ohne Abschluss-Callback → nach 1 s fertig, Körper vollständig, `Net.early = 1`.
2. Daten tröpfeln 250 s lang → kein Abbruch; danach 60 s nichts → „Zeitüberschreitung“, `Net.last` mit Bytes und Status.
3. Bestehende Tests (Keep-alive, Wächter, Lesezeit) unverändert grün.
