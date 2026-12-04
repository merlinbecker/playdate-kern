# 5. Bausteinsicht

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

```plantuml
@startuml
!include C4_Component.puml
!include stil.puml
Container_Boundary(k, "Playdate-Kern") {
  Component(pair, "pairing, settings", "Lua", "Gerätecode, Schlüssel")
  Component(rec, "recorder, opus", "Lua", "Aufnahme, Rückfall, Absturzmarke")
  Component(c, "opusrec", "C", "Mikrofon, 16 kHz, Opus")
  Component(out, "outbox", "Lua", "Puffer bis zur Bestätigung")
  Component(net, "net, nettcp", "Lua", "HTTP gehalten, TCP mit Fortschritt")
}
Rel_D(rec, c, "")
Rel_D(rec, out, "Datei, Eintrag")
Rel_D(out, net, "Anfragen")
Rel_D(pair, net, "")
@enduml
```

Das Bild zeigt den Weg der Daten von oben nach unten: Die Aufnahme schreibt eine Datei und einen Eintrag in den Puffer, der Puffer sendet über das Netz. Nicht im Bild: `kern` (jedes Modul liest `Kern.config`) und `netztest` (nutzt `net`, `nettcp` und den C-Netztest).

| Baustein | Ort | Verantwortung |
| --- | --- | --- |
| Lua-Module | `lua/` | siehe Tabelle im README |
| C-Teil | `c/opusrec_pd.c`, `c/opusrec_core.*` | Lua-Tabelle `opusrec`, Ring, Tiefpass, AGC, Opus SILK, Format PDOP, C-Netztest |
| Prüfstand | `c/test/` | derselbe C-Kern unter Linux mit gcc, Qualität und Rechenzeit |
| Beispiel-App | `example/` | kleinste App; Gerätebau in der CI |
