# Tasks: Kern als eigenes Repo

**Input**: `specs/001-kern-auslagerung/` (spec.md, plan.md)

**Tests**: ja (Verfassung IV): Lua headless mit lupa, Linux-Prüfstand, pdc in der CI.

## Phase 1: Geschichte (US2)

- [x] T001 Frischer Klon, `git filter-repo` mit `--path`/`--path-rename`; Baum am Ende gleich `playdate/kern/` in Pocket Concierge
- [x] T002 Verlauf nach Namen, Tokens, IP-Adressen und E-Mail-Adressen durchsucht; Import auf `main`

## Phase 2: Für sich allein (US1, US3)

- [x] T003 Spec Kit (`specify init --here --integration claude`), Verfassung, `CLAUDE.md`
- [x] T004 `tests/umgebung.py`, `tests/test_netz.py`, `test_puffer.py`, `test_opus.py`, `test_kern.py`, `test_beispiel.py`
- [x] T005 `c/test/opusdec.py`, `quality.py` ohne Suche nach dem Repo der App
- [x] T006 `example/` (Beispiel-App, Link auf `lua/`)
- [x] T007 `.github/workflows/ci.yml` (Lua, Opus unter Linux, pdc), `docs.yml`, `tools/plantuml/`
- [x] T008 `docs/arc42/`, `docs/third-party/libopus.md`, `README.md` (Submodul, Tests, Prüfstand)

## Phase 3: Abnahme

- [x] T009 CI auf `main` grün
- [x] T010 Pocket Concierge bindet den Stand als Submodul ein (dort Spec 053)
