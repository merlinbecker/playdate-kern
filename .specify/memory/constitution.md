<!--
Sync Impact Report (– → 1.0.0, 2026-12-04, Spec 001)
- Erste Fassung beim Auslagern des Kerns aus Pocket Concierge (dort Spec 053); Regeln aus dessen Verfassung übernommen,
  soweit sie für eine Bibliothek gelten
- Angeglichen: CLAUDE.md
- Vorlagen von Spec Kit: unverändert
-->
# Playdate-Kern Constitution

Grundsätze für alle Specs, Pläne und Umsetzungen in diesem Repo. Sie fassen die Regeln aus `CLAUDE.md` zusammen; bei Widerspruch gilt diese Verfassung und `CLAUDE.md` wird angeglichen.

## Kernprinzipien

### I. Öffentlich und generisch (nicht verhandelbar)
Das Repo ist öffentlich. Keine persönlichen Daten, Namen, Hostnamen, IP-Adressen außer Beispielen aus privaten Bereichen, Tokens oder Inhalte aus Postfächern. Keine Namen der Apps, die den Kern nutzen, in Code oder Doku; eine App, die hier nicht beschrieben ist, heißt „eine App“ bzw. „eine zweite Playdate-App“. Einzige Ausnahme: der Hinweis auf die Herkunft aus Pocket Concierge.

### II. Konfiguration über `Kern.setup`
Alles, was eine App von einer anderen unterscheidet (Texte, Endpunkte, Datastore-Namen, Art des Geräts, Version, Haken in die Darstellung), kommt über `Kern.setup{…}`. Die Vorgaben bleiben stabil: Eine neue Vorgabe oder ein geänderter Standardwert ist eine Änderung der Schnittstelle und steht im README und in der Spec. Unbekannte Schlüssel sind ein Fehler. Der Kern zeichnet nichts selbst; er liefert Daten (`drawScreen(spec)`, `Netztest.window()`).

### III. Robust und sparsam auf dem Gerät
Store-and-forward: Jede Aufnahme hat eine ID, liegt bis zur Bestätigung des Servers im Speicher und wird idempotent und fortsetzbar hochgeladen. Rückfälle (PCM statt Opus, HTTP statt TCP) passieren nur bei echtem Fehler und nie still. Eine Anfrage gleichzeitig; keine Anfragen, die der Server nicht braucht.

### IV. Testbar ohne Gerät
Jede Änderung ist ohne Playdate prüfbar: Lua-Module headless mit lupa und Attrappen der Playdate-API (`tests/`), der C-Kern im Linux-Prüfstand (`c/test/`), der Gerätebau mit `pdc` in der CI über die Beispiel-App (`example/`). Netz und Mikrofon gelten erst nach einem Test auf echter Hardware als bestätigt.

### V. Spec Kit, arc42 und Diagramme
Features entstehen mit Spec Kit unter `specs/NNN-name/`. Die Architektur steht als arc42 unter `docs/arc42/`, ein Kapitel je Datei, und wird im selben Commit wie der Code nachgezogen. Grafiken nur als PlantUML mit C4-PlantUML aus der lokalen Kopie (`tools/plantuml/`), direkt als ```` ```plantuml ````-Block im Markdown, passend auf DIN A4 hochkant; keine Bilder, kein Mermaid.

### VI. Drittsoftware nachvollziehbar
Abhängigkeiten werden mit Version und SHA-256 gepinnt und je Lauf geladen, nicht eingecheckt (libopus, Playdate SDK, plantuml.jar). Das Playdate SDK wird nie weitergegeben oder gecacht. Lizenzhinweise stehen unter `docs/third-party/`.

## Sprache und Doku

Doku, Kommentare, Specs und Commit-Messages auf Deutsch, Bezeichner im Code auf Englisch. Jede Änderung der Schnittstelle aktualisiert `README.md`.

## Arbeitsablauf

1. Mit Spec Kit: `/speckit-specify` → `/speckit-plan` → `/speckit-tasks` → `/speckit-implement`. Kein Code ohne Spec und Plan.
2. Kleine Schritte: ändern, Tests, committen, pushen; die CI muss grün sein.
3. Merges, Tags und Releases macht der Eigentümer des Repos.
4. Apps binden den Kern als Submodul ein und heben den Stand bewusst an; eine Änderung, die eine App brechen würde, nennt die Spec ausdrücklich.

## Governance

Diese Verfassung steht über einzelnen Specs und Plänen. Änderungen per Commit mit kurzer Begründung; Version nach SemVer (MAJOR: Prinzip entfällt oder ändert sich grundlegend, MINOR: neues Prinzip, PATCH: Klarstellung).

**Version**: 1.0.0 | **Ratified**: 2026-12-04 | **Last Amended**: 2026-12-04
