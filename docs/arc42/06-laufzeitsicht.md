# 6. Laufzeitsicht

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

## Eine Aufnahme vom Tastendruck bis zur Bestätigung

```plantuml
@startuml
!include stil.puml
autonumber
participant App
participant Recorder
participant "opusrec (C)" as C
participant Outbox
participant Net
participant Server
App -> Recorder : start()
Recorder -> C : start(Datei, Bitrate)
App -> Net : keepWarm() je Frame
Net -> Server : GET probe?n=0
App -> Recorder : stop()
Recorder -> Outbox : addRecording(id)
Outbox -> Net : GET rec/id
Net -> Server : welche Chunks fehlen?
Outbox -> Net : PUT rec/id/chunk/0
Net -> Server : ganze Datei
Outbox -> Net : POST rec/id/done
Server --> Outbox : 2xx
Outbox -> Outbox : Datei und Eintrag löschen
@enduml
```

Der Ablauf zeigt, warum nichts verloren geht: Bis Schritt 12 liegen Datei und Eintrag im Speicher. Scheitert ein Schritt, wartet der Puffer mit wachsender Pause (höchstens 20 s), weckt das WLAN und fragt beim nächsten Versuch zuerst, was der Server schon hat.

## Kopplung

Die App ruft `Pairing.begin()`. Der Kern fragt einen Code an (`POST {pairPath}`), zeigt ihn über `drawScreen(spec)` und fragt alle paar Sekunden nach (`{pairPollPath}`). Bestätigt der Nutzer den Code auf dem Server, kommt der Geräteschlüssel zurück und landet im Datastore.
