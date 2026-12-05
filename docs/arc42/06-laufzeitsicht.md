# 6. Laufzeitsicht

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-05.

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

## Eine große Antwort

```plantuml
@startuml
!include stil.puml
autonumber
participant App
participant Net
participant "SDK http" as SDK
participant Server
App -> Net : request(GET, Datei)
Net -> SDK : get(Pfad)
SDK -> Server : Anfrage
Server --> SDK : 200, Content-Length, Körper in Stücken
loop je Frame
  App -> Net : update()
  Net -> SDK : getBytesAvailable / read
  Net -> Net : got, want, lastData
end
alt Abschluss-Callback kommt
  SDK -> Net : complete
  Net --> App : cb(ok, 200, Körper), Verbindung bleibt
else alles da, kein Callback
  Net --> App : nach 1 s cb(ok, 200, Körper), Verbindung neu
else 60 s nichts mehr
  Net --> App : cb(false, 0), Net.last mit Phase und Bytes
end
@enduml
```

Warum so: Am Gerät blieb bei 12,6 KB der Abschluss-Callback aus, und der Wächter brach nach 60 s ab Start ab. Die Bytes zu zählen und die Länge zu kennen macht den Kern davon unabhängig, und die Diagnose zeigt, wo es hängt (Spec 002).

## Eine große Datei in Teilen

```plantuml
@startuml
!include stil.puml
autonumber
participant App
participant Net
participant Server
App -> Net : fetch(Pfad, If-None-Match)
Net -> Server : GET Range bytes=0-8191
Server --> Net : 206, Content-Range 0-8191/12608, ETag
loop bis alles da
  Net -> Server : GET Range nächster Teil, If-Range ETag
  Server --> Net : 206 (oder 200: Datei geändert)
end
Net -> Net : zusammensetzen, Länge prüfen
Net --> App : cb(ok, 200, Datei, ETag)
@enduml
```

Warum so: Keine Antwort über ~10,8 KB kam am Gerät ganz an. Teile zu 8 KB bleiben sicher darunter, und die Längenprüfung macht einen Abriss sichtbar statt still (Spec 003).

## Ein Teil bleibt stehen

```plantuml
@startuml
!include stil.puml
autonumber
participant App
participant Net
participant "SDK http" as SDK
participant Server
App -> Net : fetch(Pfad)
Net -> SDK : GET Range bytes=0-8191 (Keep-alive)
Server --> SDK : 206, 8192 Bytes
SDK --> Net : Kopf und 6656 Bytes, dann nichts
Net -> Net : 4 s ohne Byte: Teil endet mit 6656 Bytes
Net -> SDK : Verbindung verwerfen
note over Net : Schluss-Modus, stalls = 1
Net -> SDK : neue Verbindung, Keep-alive aus
Net -> Server : GET Range bytes=6656-14847, Connection: close
Server --> Net : 206, Teil, Verbindung zu
Net -> Net : Schließen = Ende des Teils
Net -> Net : weiter bis alles da, Länge prüfen
Net --> App : cb(ok, 200, Datei)
@enduml
```

Warum so: Am Gerät kam ein Teil von 8192 Bytes nur bis 6656 Bytes an, danach 60 s nichts, und die Wiederholung hing genauso. Die fehlenden Bytes sitzen offenbar im SDK oder Funkmodul fest, solange die Verbindung offen bleibt. Statt 60 s auf den Wächter zu warten, nimmt der Kern nach 4 s das Empfangene als Anfang und holt den Rest mit einem neuen Range; ein Verbindungsende je Teil soll den Puffer leeren. Ob das die Ursache trifft, zeigen `stalls` und `close` in der Diagnose (Spec 004).

## Kopplung

Die App ruft `Pairing.begin()`. Der Kern fragt einen Code an (`POST {pairPath}`), zeigt ihn über `drawScreen(spec)` und fragt alle paar Sekunden nach (`{pairPollPath}`). Bestätigt der Nutzer den Code auf dem Server, kommt der Geräteschlüssel zurück und landet im Datastore.
