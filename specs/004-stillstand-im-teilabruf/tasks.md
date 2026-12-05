# Tasks: Stillstand im Teilabruf

**Input**: [spec.md](spec.md), [plan.md](plan.md)

## Phase 1: User Story 1 – Teil bleibt stehen (P1)

- [x] T001 [US1] Stillstand nach dem Kopf beim Teilabruf beenden (`Net.STALL_MS`, `finish(true, "stall")`, Kopf als Lebenszeichen) in `lua/net.lua`
- [x] T002 [US1] `Net.fetch`: kürzere 206-Teile annehmen, Fortsetzung ab Stand, leerer Teil als Versuch, `"Stillstand"`; kurze 200 nicht weiterreichen
- [x] T003 [US1] Schluss-Modus: frische Verbindung, `setKeepAlive(false)`, `Connection: close`, `Net.closeParts`; Schließen beim Teilabruf als Ende des Teils
- [x] T004 [P] [US1] Tests: Stillstand bei 6656/8192, Schließen nach vollem Teil, leerer Teil bis Fehler, kurze 200

## Phase 2: User Story 2 – gewöhnliche Anfragen unverändert (P1)

- [x] T005 [US2] Test: `Net.request` übersteht 12 s Stillstand, Wächter nach 60 s, Schließen bleibt Fehler

## Phase 3: User Story 3 – messbar (P2)

- [x] T006 [US3] `stalls`, `close` in `Net.info` und `Net.last` (Erfolg und Fehler); Test für `Net.closeParts` beim zweiten Abruf

## Phase 4: Doku

- [x] T007 Kopfkommentar `net.lua`, README (Net), arc42 6, 8, 11; PlantUML-Prüfung lokal
- [ ] T008 Hardware-Probe mit der App, die den Abriss zeigte (`stalls`, `close` in der Diagnose)
