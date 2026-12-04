# 2. Randbedingungen

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

- **Gerät:** Playdate mit SDK 3.x, Lua 5.4, ARM Cortex-M7 mit wenig Speicher; Netzwerk-API und Mikrofon-API des SDK. Netz und Mikrofon verhalten sich im Simulator anders als auf dem Gerät.
- **Build:** `pdc` kompiliert nur den Ordner `source/` der App; `import` löst relativ zu `source/` auf. Der C-Teil baut mit `arm-none-eabi-gcc` und `C_API/buildsupport/common.mk` des SDK.
- **SDK-Lizenz:** Nutzen zum Bau erlaubt, Weitergabe nicht. Die CI lädt das SDK je Lauf mit SHA-256 und cacht es nicht.
- **libopus 1.5.2** (BSD-3-Clause) wird je Build geladen, nicht eingecheckt.
- **Öffentlich:** keine persönlichen Daten, keine Namen von Apps, Doku auf Deutsch, Code auf Englisch.
- **Server:** spricht die Geräte-API von Pocket Concierge (Upload in Chunks, Diagnose, Kopplung); Pfade sind konfigurierbar.
