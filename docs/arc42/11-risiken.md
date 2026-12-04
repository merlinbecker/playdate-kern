# 11. Risiken und technische Schulden

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

| Risiko | Folge | Umgang |
| --- | --- | --- |
| Netz und Mikrofon nur mit Attrappen getestet | Verhalten auf dem Gerät weicht ab | Jede Änderung daran vor einem Release auf echter Hardware prüfen. |
| Tests doppelt (hier und in Pocket Concierge) | Änderungen am Kern müssen ggf. in beiden Repos nachgezogen werden | Tests der App prüfen die App-Konfiguration; beim Anheben des Submoduls laufen sie mit. |
| Apps hängen an den Vorgaben | Eine geänderte Vorgabe ändert stumm das Verhalten einer App | Vorgaben nur mit Spec ändern (Verfassung II). |
| Checkout ohne symbolische Links | `import "kern/…"` findet nichts | README: `lua/` nach `source/kern/` kopieren. |
| Abschluss-Callback des SDK bleibt bei großen Antworten aus (Ursache unbekannt) | Anfrage hängt bis zum Wächter | Ende über `Content-Length`, Wächter ab letztem Stück, `Net.info`/`Net.early` als Diagnose; Ursache mit der Hardware-Probe klären (Spec 002). |
| Empfang reißt am Gerät nach ~10,8 KB ab (Ursache im SDK unbekannt) | Große Dateien kommen nie an | `Net.fetch` in Teilen zu 8 KB mit Range; je Teil eine Anfrage mehr (Spec 003). |
