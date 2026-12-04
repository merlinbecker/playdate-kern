# 7. Verteilungssicht

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

Der Kern wird nicht für sich verteilt, sondern im `.pdx` jeder App, die ihn einbindet.

```plantuml
@startuml
!include C4_Deployment.puml
!include stil.puml
Deployment_Node(repo, "Repo der App") {
  Container(src, "source/", "Lua", "App, Link kern -> ../kern/lua")
  Container(sub, "kern/", "Git-Submodul", "dieses Repo, fester Commit")
}
Deployment_Node(ci, "CI der App") {
  Container(b, "make, pdc", "SDK 3.1.2, libopus 1.5.2", "")
}
Deployment_Node(dev, "Playdate") {
  Container(pdx, "App.pdx", "", "main.pdz mit Kern, pdex.bin mit C-Teil")
}
Rel_D(sub, b, "")
Rel_D(src, b, "")
Rel_D(b, pdx, "Sideload")
@enduml
```

Das Bild zeigt, wo der Stand des Kerns festgelegt wird: im Commit, auf den das Submodul der App zeigt. Ein neuer Stand des Kerns wirkt erst, wenn die App ihn anhebt und neu baut.

Im `.pdx` landen die Lua-Module in `main.pdz` (pdc folgt dem Link; übrig bleibt ein leerer Ordner `kern/`) und der C-Teil als `pdex.bin`.
