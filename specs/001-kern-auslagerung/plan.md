# Implementation Plan: Kern als eigenes Repo

**Branch**: `001-kern-auslagerung` | **Date**: 2026-12-04 | **Spec**: [spec.md](spec.md)

## Summary

Geschichte mit `git filter-repo` aus einem frischen Klon von Pocket Concierge (nie im Arbeitsrepo), Baum gleich `playdate/kern/` am Stand von Spec 053. Darauf: Spec Kit (`specify init --here --integration claude`), Verfassung, CLAUDE.md, arc42, Hinweis zu libopus, eigene Lua-Tests, Decoder für den Prüfstand, Beispiel-App, Workflows `ci.yml` und `docs.yml`.

## Technical Context

Lua 5.4 (Playdate SDK 3.1.2), C mit `arm-none-eabi-gcc` und `C_API/buildsupport/common.mk`, Linux-Prüfstand mit gcc, espeak-ng und numpy, Tests mit lupa 2.8 und pytest. PlantUML 1.2026.10 (MIT) mit C4-PlantUML 2.14.0.

## Constitution Check

- I Öffentlich: Verlauf und Baum vor dem Push nach Namen, Tokens, IP-Adressen und E-Mail-Adressen durchsucht; nur `noreply`-Adressen. ✔
- II Konfiguration: Code des Kerns unverändert, Beispiel-App nutzt nur `Kern.setup`. ✔
- III Robust: unverändert. ✔
- IV Testbar: Lua-Tests, Prüfstand, pdc in der CI. ✔
- V arc42 und Diagramme: erste Fassung, Doku-Prüfung in der CI. ✔
- VI Drittsoftware: libopus und SDK gepinnt, kein Cache. ✔

## Struktur

```text
lua/            Module des Kerns (kern, settings, net, nettcp, netztest, pairing, opus, recorder, outbox)
c/              C-Teil (opusrec), Makefile, opus.mk, test/ (Linux-Prüfstand, opusdec.py)
example/        kleinste App (source/main.lua, pdxinfo, Link source/kern → ../../lua)
tests/          Lua-Tests (lupa) mit Attrappe der Playdate-API
docs/arc42/     Architektur, ein Kapitel je Datei
docs/third-party/libopus.md
tools/plantuml/ Prüfung der Diagramme
```

## Entscheidungen

1. `--path-rename playdate/c/main.c:c/opusrec_pd.c`, damit die Geschichte von `opusrec_pd.c` vor dem Umzug unter dem heutigen Namen erscheint.
2. Tests als Kopie, nicht als Umzug: Die Tests der App bleiben dort und prüfen die App mit ihrer Konfiguration; die Tests hier prüfen den Kern mit den Vorgaben.
3. Lizenz: keine Datei, wie in Pocket Concierge (Entscheidung des Eigentümers).
