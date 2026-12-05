# 11. Risiken und technische Schulden

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-05.

| Risiko | Folge | Umgang |
| --- | --- | --- |
| Netz und Mikrofon nur mit Attrappen getestet | Verhalten auf dem Gerät weicht ab | Jede Änderung daran vor einem Release auf echter Hardware prüfen. |
| Tests doppelt (hier und in Pocket Concierge) | Änderungen am Kern müssen ggf. in beiden Repos nachgezogen werden | Tests der App prüfen die App-Konfiguration; beim Anheben des Submoduls laufen sie mit. |
| Apps hängen an den Vorgaben | Eine geänderte Vorgabe ändert stumm das Verhalten einer App | Vorgaben nur mit Spec ändern (Verfassung II). |
| Checkout ohne symbolische Links | `import "kern/…"` findet nichts | README: `lua/` nach `source/kern/` kopieren. |
| Abschluss-Callback des SDK bleibt bei großen Antworten aus (Ursache unbekannt) | Anfrage hängt bis zum Wächter | Ende über `Content-Length`, Wächter ab letztem Stück, `Net.info`/`Net.early` als Diagnose; Ursache mit der Hardware-Probe klären (Spec 002). |
| Empfang reißt am Gerät nach ~10,8 KB ab (Ursache im SDK unbekannt) | Große Dateien kommen nie an | `Net.fetch` in Teilen zu 8 KB mit Range; je Teil eine Anfrage mehr (Spec 003). |
| Auch Teile von 8 KB bleiben ~1,5 KB vor dem Ende stehen; Vermutung: Rest hängt im SDK bzw. Funkmodul, bis die Verbindung endet (nicht gesichert) | Jeder Teil wartete 60 s auf den Wächter, Wiederholung hing genauso | Stillstand nach 4 s beendet den Teil, Fortsetzung ab dem Stand, danach je Teil eine Verbindung mit `Connection: close` (je Teil ein TLS-Aufbau mehr); `stalls`/`close` in der Diagnose zeigen, ob es wirkt (Spec 004). Hardware-Probe offen. |
