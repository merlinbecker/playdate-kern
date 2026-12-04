# 11. Risiken und technische Schulden

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

| Risiko | Folge | Umgang |
| --- | --- | --- |
| Netz und Mikrofon nur mit Attrappen getestet | Verhalten auf dem Gerät weicht ab | Jede Änderung daran vor einem Release auf echter Hardware prüfen. |
| Tests doppelt (hier und in Pocket Concierge) | Änderungen am Kern müssen ggf. in beiden Repos nachgezogen werden | Tests der App prüfen die App-Konfiguration; beim Anheben des Submoduls laufen sie mit. |
| Apps hängen an den Vorgaben | Eine geänderte Vorgabe ändert stumm das Verhalten einer App | Vorgaben nur mit Spec ändern (Verfassung II). |
| Keine Lizenzdatei | Nutzung durch Dritte rechtlich unklar | Entscheidung des Eigentümers. |
| Checkout ohne symbolische Links | `import "kern/…"` findet nichts | README: `lua/` nach `source/kern/` kopieren. |
