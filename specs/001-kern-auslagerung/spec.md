# Feature Specification: Kern als eigenes Repo

**Feature Branch**: `001-kern-auslagerung`

**Created**: 2026-12-04

**Status**: umgesetzt

**Input**: Entscheidung des Nutzers (04.12.): Der gemeinsame Playdate-Kern, den Pocket Concierge mit Spec 053 unter `playdate/kern/` gebündelt hat, zieht in dieses öffentliche Repo. Die Geschichte der Dateien bleibt erhalten. Pocket Concierge bindet den Kern danach als Git-Submodul unter `playdate/kern` ein, ohne dass sich sein Verhalten ändert; eine zweite Playdate-App nutzt denselben Kern. Das Repo bekommt eigene CI (Build und Tests), Spec Kit und arc42.

Betroffene arc42-Kapitel: alle (erste Fassung).

## Entscheidungen

1. **Geschichte.** Mit `git filter-repo` aus Pocket Concierge: die Pfade `playdate/kern/`, `playdate/c/` (vor Spec 053) und die acht Lua-Module unter `playdate/source/` (vor Spec 053), umbenannt auf `c/`, `lua/` und die Wurzel; `main.c` heißt durchgehend `c/opusrec_pd.c`. Der letzte importierte Commit hat genau den Baum von `playdate/kern/` in Pocket Concierge. PR-Nummern in Commit-Texten zeigen auf `merlinbecker/pocket-concierge#…`. Die Tests der App kommen ohne ihre Geschichte (sie hängen an der Darstellung der App).
2. **Inhalt unverändert.** `lua/` und der C-Kern bleiben Byte für Byte wie in Pocket Concierge 0.7.0; neu ist nur, was das Repo für sich allein braucht.
3. **Tests.** `tests/` mit eigener Attrappe der Playdate-API (`umgebung.py`, aus den Fixtures der App ohne Darstellung). Übernommen sind die Tests, die nur den Kern prüfen (Netz, Puffer, TCP, Opus, Konfiguration); die Opus-Tests steuern die Aufnahme direkt über `Recorder` statt über Tasten der App. Pocket Concierge behält seine eigenen Tests unverändert.
4. **Prüfstand.** Der Decoder für den Prüfstand liegt als kleinste Kopie in `c/test/opusdec.py` (PDOP lesen, dekodieren). `quality.py` nimmt `OPUSDEC_DIR`, sonst diese Kopie; Pocket Concierge zeigt in seiner CI weiter auf den Decoder seines Servers.
5. **Beispiel-App.** `example/` ist die kleinste App mit dem Kern (Kopplung, B nimmt auf und beendet, Netztest im Menü). Die CI baut mit ihr den C-Teil für das Gerät und ein `.pdx`. Sie bindet den Kern wie eine echte App über einen symbolischen Link `example/source/kern → ../../lua` ein.
6. **Doku-Prüfung.** `tools/plantuml/` (pumldoc, C4-Kopie, Stil, Lock-Datei) aus Pocket Concierge; die CI rendert alle Diagramme lokal.
7. **Lizenz.** Pocket Concierge hat keine Lizenzdatei; dieses Repo übernimmt das. Eine Lizenz wählt der Eigentümer. Der Hinweis zu libopus liegt in `docs/third-party/libopus.md`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 – Kern für sich baubar und geprüft (Priority: P1)

Wer das Repo klont, kann den Kern ohne Pocket Concierge testen und bauen.

**Acceptance**: CI grün: Lua-Tests, Opus-Prüfstand unter Linux, Gerätebau mit `pdc` (Beispiel-App mit `pdex.bin`), Diagramme.

### User Story 2 – Pocket Concierge unverändert (Priority: P1)

Pocket Concierge bindet das Repo als Submodul unter `playdate/kern` ein; das `.pdx` hat dieselbe Dateiliste wie vorher.

**Acceptance**: Der Baum von `lua/` und `c/` ist der von `playdate/kern/` in Pocket Concierge; die CI von Pocket Concierge ist mit dem Submodul grün.

### User Story 3 – Eine zweite Playdate-App (Priority: P2)

Eine zweite Playdate-App bindet den Kern als Submodul ein und richtet ihn mit `Kern.setup{…}` ein.

**Acceptance**: `tests/test_kern.py` (eigene Endpunkte, Datastore-Namen, Art, Texte) und `tests/test_beispiel.py` (Beispiel-App) grün.

### Edge Cases

- Checkout ohne symbolische Links (Windows ohne `core.symlinks`): `lua/` nach `source/kern/` kopieren (README).
- Klon ohne `--recursive` in einer App: `git submodule update --init` (README).

## Requirements *(mandatory)*

- **FR-001**: Im Repo nichts, was nur zu einer App gehört; keine Namen von Apps außer dem Hinweis auf die Herkunft.
- **FR-002**: Geschichte der Kern-Dateien vor dem Umzug ist erhalten (`git log --follow`).
- **FR-003**: CI für Lua, Prüfstand, Gerätebau und Doku; libopus und SDK mit SHA-256 gepinnt.
- **FR-004**: README beschreibt Einbindung als Submodul, Anheben des Stands, Build und Tests.

## Success Criteria *(mandatory)*

- **SC-001**: `python -m pytest -q tests` grün.
- **SC-002**: Workflows „CI“ und „Docs“ auf `main` grün.
- **SC-003**: Pocket Concierge mit Submodul: CI grün, Dateiliste des `.pdx` gleich.

## Annahmen

- Das Repo ist öffentlich; das Submodul braucht beim Klonen kein Token.
- Die Spec-Nummern in Kommentaren des Codes (037, 047, 048, 049, 053) beziehen sich auf Pocket Concierge.
