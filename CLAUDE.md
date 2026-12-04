# CLAUDE.md

## Projekt
Gemeinsamer Kern für Playdate-Apps, die mit einem Server über die Geräte-API von Pocket Concierge sprechen: Sprachaufnahme mit Opus im C-Teil (Rückfall PCM), Sendepuffer bis zur Bestätigung, gehaltene Verbindung, Upload über die TCP-API, Netztest, Kopplung per Gerätecode. Schnittstelle und Einbindung: `README.md`. Architektur: `docs/arc42/` (ein Dokument pro Kapitel). Entstanden in Pocket Concierge (dort Spec 053); Apps binden das Repo als Git-Submodul ein.

## Arbeitsweise
Spec-Driven Development mit [GitHub Spec Kit](https://github.com/github/spec-kit): Grundsätze in `.specify/memory/constitution.md`, Features unter `specs/`. Ablauf: `/speckit-specify` → `/speckit-plan` → `/speckit-tasks` → `/speckit-implement`. Kein Code ohne Spec und Plan. Merges, Tags und Releases macht der Eigentümer.

## Sprache
Doku, Kommentare und Commit-Messages auf Deutsch. Bezeichner im Code auf Englisch.

## Regeln
- Öffentliches Repo: keine persönlichen Daten, Hostnamen, Tokens; keine Namen der Apps, die den Kern nutzen (eine App heißt „eine zweite Playdate-App“).
- Alles App-Spezifische über `Kern.setup{…}` (`lua/kern.lua`); Vorgaben nur mit Spec ändern, sie sind Teil der Schnittstelle.
- Der Kern zeichnet nicht: Kopplung über `drawScreen(spec)`, Netztest über `Netztest.window()`.
- Drittsoftware gepinnt mit SHA-256 und je Lauf geladen (libopus 1.5.2, Playdate SDK 3.1.2, plantuml.jar); das SDK nie cachen oder weitergeben.

## Diagramme
Alle Grafiken als PlantUML mit C4-PlantUML direkt im Markdown (```` ```plantuml ````-Blöcke), keine Bilder, kein Mermaid. Includes nur über Namen der lokalen Kopie: `!include C4_Container.puml` (bzw. `C4_Context`, `C4_Component`, `C4_Deployment`, `C4_Sequence`) und als letzte Include-Zeile `!include stil.puml`. Prüfen: `PLANTUML_JAR=… python tools/plantuml/pumldoc.py check --require-render`.

## Bauen und Testen
- Lua: `python -m pytest -q tests` (lupa 2.8, pytest). Die Attrappe der Playdate-API steht in `tests/umgebung.py`.
- C, Prüfstand unter Linux: libopus 1.5.2 nach `c/third_party/`, dann `make -C c/test OPUS_DIR=../third_party/opus-1.5.2 CC=gcc` und `bash c/test/ci-check.sh <ordner> <python mit numpy>` (espeak-ng, libopus0). Dekodiert wird mit `c/test/opusdec.py`.
- C für das Gerät: `make -C c device-elf PLAYDATE_SDK_PATH=<sdk> OPUS_DIR=third_party/opus-1.5.2`, dann `cp c/build/pdex.elf example/source/` und `pdc example/source Kern-Beispiel.pdx`.
- CI: `.github/workflows/ci.yml` (Lua, Opus unter Linux, pdc), `docs.yml` (Diagramme).
- SDK 3.x: Netzwerk- und Mikrofon-API gegen die aktuelle SDK-Doku prüfen; auf echter Hardware testen.
