# Implementation Plan: Teilabruf großer Dateien

`lua/net.lua`: `Net.request` ruft eine interne `start(…, fetch)` ohne Belegt-Prüfung; `Net.fetch` hält den Zustand (`fetching`), sendet Teile über `start`, setzt nach jedem 206 `next` und reserviert `Net.busy`; `Net.update` startet den nächsten Teil. `Net.info` summiert über `req.fetch`. `connection()` setzt `setReadBufferSize`. Tests in `tests/test_netz.py` mit einem kleinen Range-Server in der Attrappe (`umgebung.py` merkt sich jetzt die Kopfzeilen jeder Anfrage).
