# Implementation Plan: Empfang großer Antworten

Nur `lua/net.lua` und `tests/test_netz.py`. In `Net.request` bekommt jede Anfrage Zähler (`got`, `want`, `lastData`, `phase`, `status`); `drain` aktualisiert sie und ist über `req.drain` für `Net.update` erreichbar, `finish(ok, early)` und `fail` halten `Net.last` fest. `Net.update` liest, schließt bei vollständiger Länge nach der Gnadenfrist ab und misst den Wächter ab dem letzten Stück. Keine neue Abhängigkeit, keine geänderte Vorgabe der Konfiguration.
