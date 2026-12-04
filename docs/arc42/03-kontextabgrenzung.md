# 3. Kontextabgrenzung

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

Der Kern sitzt zwischen der App auf dem Gerät und dem Server. Die App zeichnet und bedient; der Kern nimmt auf, puffert und spricht mit dem Server.

```plantuml
@startuml
!include C4_Context.puml
!include stil.puml
Person(n, "Nutzer", "drückt B, spricht")
System_Boundary(g, "Playdate") {
  System(app, "App", "Darstellung, Tasten, Kern.setup")
  System(k, "Playdate-Kern", "Aufnahme, Puffer, Netz, Kopplung")
}
System_Ext(s, "Server", "Geräte-API: Upload, Diagnose, Kopplung")
Rel_D(n, app, "bedient")
Rel_D(app, k, "Lua-Aufrufe")
Rel_D(k, s, "HTTPS bzw. TCP")
@enduml
```

Das Bild zeigt die eine Grenze, auf die es ankommt: Was die App zeigt, gehört nicht in den Kern. Der Kern liefert für Kopplung und Netztest nur Daten (`drawScreen(spec)`, `Netztest.window()`); die App entscheidet, wie sie aussehen.

| Nachbar | Schnittstelle |
| --- | --- |
| App | `Kern.setup{…}`, Modul-Funktionen, Aufrufe je Frame (README) |
| Server | `GET/PUT/POST {recPath}/…`, `{probePath}`, `{diagPath}`, `{interactionPath}`, `{pairPath}`; Kopf `X-Token` |
| Playdate SDK | `playdate.network`, `playdate.sound.micinput`, `playdate.datastore`, `playdate.file` |
