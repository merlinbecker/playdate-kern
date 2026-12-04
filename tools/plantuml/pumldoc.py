#!/usr/bin/env python3
"""PlantUML-Diagramme in Markdown prüfen und lokal rendern (Spec 019, Verfassung Prinzip VIII).

Diagramme stehen nur als ```plantuml-Blöcke im Markdown. Dieses Werkzeug findet sie, prüft sie und rendert
sie mit einer lokalen plantuml.jar (MIT-Variante, tools/plantuml/plantuml.lock), Java und Graphviz.
Übernommen aus Pocket Concierge (Spec 019); dort nutzt auch der Generator der Architektur-Seite diese Funktionen.

    pumldoc.py check [pfad …] [--jar JAR] [--require-render]   Mermaid, Syntax, Includes, Größe (A4 hochkant)
    pumldoc.py render <datei.md> … --out <ordner> [--jar JAR]   SVGs zur Vorschau

Ohne Pfad prüft `check` alle Markdown-Dateien, die git im aktuellen Repo kennt. Ohne Jar (Option oder
PLANTUML_JAR) prüft es nur Mermaid, Rahmen und Includes; mit --require-render ist das ein Fehler (CI).
Includes nur über Namen der lokalen Kopie (z. B. `!include C4_Container.puml`, `!include stil.puml`).
Nur Python-Standardbibliothek.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

TOOL_DIR = Path(__file__).resolve().parent
C4_DIR = TOOL_DIR / "c4"
MAX_WIDTH, MAX_HEIGHT = 800, 1200          # DIN A4 hochkant
ALLOWED_INCLUDES = {"C4_Context.puml", "C4_Container.puml", "C4_Component.puml", "C4_Deployment.puml",
                    "C4_Dynamic.puml", "C4_Sequence.puml", "stil.puml"}
FORBIDDEN_DIRECTIVES = ("!includeurl", "!includesub", "!includedef", "!import", "!pragma graphviz_dot")
FORBIDDEN_FUNCTIONS = ("%load_json", "%getenv", "%get_variable_value", "%file_exists", "%dirpath", "%filename")
DIAGRAM_INFO = {"plantuml", "puml"}
VERSION = "1"

_FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
_INCLUDE = re.compile(r"^\s*!include(?:_many|_once)?\s+(.+?)\s*$", re.IGNORECASE)
_SVG_DIM = re.compile(r'<svg\b[^>]*?\bwidth="([\d.]+)(?:px)?"[^>]*?\bheight="([\d.]+)(?:px)?"', re.S)
_SVG_VIEWBOX = re.compile(r'<svg\b[^>]*?\bviewBox="[\d.\-]+ [\d.\-]+ ([\d.]+) ([\d.]+)"', re.S)


@dataclass
class Block:
    """Ein Code-Block aus einer Markdown-Datei."""
    info: str            # erstes Wort der Info-Zeile, klein geschrieben
    line: int            # Zeile der öffnenden Fence (1-basiert)
    source: str          # Inhalt ohne Fences

    @property
    def is_diagram(self) -> bool:
        return self.info in DIAGRAM_INFO

    @property
    def is_mermaid(self) -> bool:
        return self.info == "mermaid"


def find_blocks(text: str) -> list[Block]:
    """Fenced Code Blocks nach CommonMark (Backticks oder Tilden, schließende Fence mindestens gleich lang)."""
    blocks: list[Block] = []
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        m = _FENCE.match(lines[i])
        if not m or (m.group(1)[0] == "`" and "`" in m.group(2)):
            i += 1
            continue
        fence, info = m.group(1), m.group(2).strip()
        start, body = i, []
        i += 1
        while i < len(lines):
            c = _FENCE.match(lines[i])
            if c and c.group(1)[0] == fence[0] and len(c.group(1)) >= len(fence) and not c.group(2).strip():
                break
            body.append(lines[i])
            i += 1
        word = info.split()[0].lower() if info else ""
        blocks.append(Block(word, start + 1, "\n".join(body)))
        i += 1
    return blocks


def lint(source: str) -> list[str]:
    """Fehler im Rahmen und in den Includes, ohne Java. Leere Liste = in Ordnung."""
    errors = []
    stripped = [ln.strip() for ln in source.split("\n")]
    content = [ln for ln in stripped if ln and not ln.startswith("'")]
    if not content or not content[0].lower().startswith("@startuml"):
        errors.append("Block beginnt nicht mit @startuml")
    if not content or not content[-1].lower().startswith("@enduml"):
        errors.append("Block endet nicht mit @enduml")
    if sum(1 for ln in content if ln.lower().startswith("@startuml")) > 1:
        errors.append("nur ein Diagramm je Block (@startuml … @enduml)")
    for n, ln in enumerate(stripped, 1):
        low = ln.lower()
        if low.startswith(FORBIDDEN_DIRECTIVES):
            errors.append(f"Zeile {n}: {ln.split()[0]} ist nicht erlaubt")
            continue
        if any(f in low for f in FORBIDDEN_FUNCTIONS):
            errors.append(f"Zeile {n}: Zugriff auf Dateien oder Umgebung ist nicht erlaubt")
        m = _INCLUDE.match(ln)
        if m:
            target = m.group(1)
            if target not in ALLOWED_INCLUDES:
                errors.append(f"Zeile {n}: !include {target} nicht erlaubt (nur {', '.join(sorted(ALLOWED_INCLUDES))})")
        elif low.startswith("!theme") and " from " in low:
            errors.append(f"Zeile {n}: !theme … from ist nicht erlaubt")
        if ln.startswith("!") and re.search(r"(?i)\b(https?|ftp|file):", ln):
            errors.append(f"Zeile {n}: URLs in Direktiven sind nicht erlaubt")
    return errors


def svg_size(svg: str) -> tuple[float, float] | None:
    m = _SVG_DIM.search(svg) or _SVG_VIEWBOX.search(svg)
    return (float(m.group(1)), float(m.group(2))) if m else None


def size_error(svg: str) -> str | None:
    size = svg_size(svg)
    if size is None:
        return "Größe des SVG nicht lesbar"
    w, h = size
    if w > MAX_WIDTH or h > MAX_HEIGHT:
        return f"{w:.0f} × {h:.0f} px, erlaubt höchstens {MAX_WIDTH} × {MAX_HEIGHT} (DIN A4 hochkant)"
    return None


def toolchain_key(jar: str | None) -> str:
    """Prüfsumme über alles, was das Bild beeinflusst (Stil, C4-Kopie, Jar-Version, dieses Werkzeug)."""
    h = hashlib.sha256(VERSION.encode())
    for p in [TOOL_DIR / "stil.puml", C4_DIR / "VERSION", TOOL_DIR / "plantuml.lock"]:
        try:
            h.update(p.read_bytes())
        except OSError:
            pass
    h.update(os.path.basename(jar or "").encode())
    return h.hexdigest()


def source_hash(source: str, key: str) -> str:
    return hashlib.sha256((key + "\0" + source).encode()).hexdigest()


@dataclass
class Result:
    svg: str | None = None
    error: str | None = None
    warnings: list[str] = field(default_factory=list)


def find_jar(explicit: str | None = None) -> str | None:
    jar = explicit or os.environ.get("PLANTUML_JAR", "")
    return jar if jar and os.path.isfile(jar) else None


def java_command(jar: str, out_dir: str, files: list[str]) -> list[str]:
    java = os.environ.get("PUMLDOC_JAVA", "java")
    heap = os.environ.get("PUMLDOC_JAVA_HEAP", "512m")
    allow = f"{TOOL_DIR}"
    return [java, f"-Xmx{heap}", "-Djava.awt.headless=true",
            "-DPLANTUML_SECURITY_PROFILE=ALLOWLIST", f"-Dplantuml.allowlist.path={allow}",
            f"-Dplantuml.include.path={C4_DIR}{os.pathsep}{TOOL_DIR}",
            "-jar", jar, "-tsvg", "-nometadata", "-charset", "UTF-8", "-DRELATIVE_INCLUDE=.",
            "-o", out_dir, *files]


_ERR_LINE = re.compile(r"Error line (\d+) in file: (.+)$")


def render_sources(sources: list[str], jar: str, cache_dir: str | None = None, timeout: int = 300) -> dict[str, Result]:
    """Rendert Quelltexte (Schlüssel: der Quelltext selbst). Ein JVM-Aufruf für alle, die nicht im Cache sind."""
    key = toolchain_key(jar)
    results: dict[str, Result] = {}
    todo: dict[str, str] = {}
    for src in dict.fromkeys(sources):
        errs = lint(src)
        if errs:
            results[src] = Result(error="; ".join(errs))
            continue
        h = source_hash(src, key)
        cached = _cache_get(cache_dir, h)
        if cached is not None:
            results[src] = cached
        else:
            todo[h] = src
    if not todo:
        return results
    with tempfile.TemporaryDirectory(prefix="pumldoc-") as tmp:
        files = []
        for h, src in todo.items():
            p = os.path.join(tmp, f"{h}.puml")
            with open(p, "w", encoding="utf-8") as f:
                f.write(src if src.endswith("\n") else src + "\n")
            files.append(p)
        out = os.path.join(tmp, "out")
        os.mkdir(out)
        failed: dict[str, str] = {}
        try:
            proc = subprocess.run(java_command(jar, out, files), capture_output=True, text=True, timeout=timeout,
                                  stdin=subprocess.DEVNULL)
            for ln in (proc.stdout + "\n" + proc.stderr).splitlines():
                m = _ERR_LINE.search(ln.strip())
                if m:
                    failed[Path(m.group(2).strip()).stem] = f"Syntaxfehler in Zeile {m.group(1)}"
            general = None if proc.returncode in (0, 200) else f"PlantUML endete mit {proc.returncode}: {proc.stderr.strip()[-300:]}"
        except (OSError, subprocess.TimeoutExpired) as e:
            general = f"PlantUML nicht ausführbar: {e}"
        for h, src in todo.items():
            svg_path = os.path.join(out, f"{h}.svg")
            if h in failed:
                res = Result(error=failed[h])
            elif os.path.isfile(svg_path):
                with open(svg_path, encoding="utf-8") as f:
                    svg = f.read()
                res = Result(svg=svg)
                err = size_error(svg)
                if err:
                    res.error = err
            else:
                res = Result(error=general or "kein SVG entstanden")
            if general is None or h in failed or res.svg:
                _cache_put(cache_dir, h, res)
            results[src] = res
    return results


def _cache_get(cache_dir: str | None, h: str) -> Result | None:
    if not cache_dir:
        return None
    svg_p, err_p = os.path.join(cache_dir, f"{h}.svg"), os.path.join(cache_dir, f"{h}.err")
    try:
        if os.path.isfile(err_p):
            with open(err_p, encoding="utf-8") as f:
                err = f.read()
            svg = None
            if os.path.isfile(svg_p):
                with open(svg_p, encoding="utf-8") as f:
                    svg = f.read()
            return Result(svg=svg, error=err)
        if os.path.isfile(svg_p):
            with open(svg_p, encoding="utf-8") as f:
                return Result(svg=f.read())
    except OSError:
        return None
    return None


def _cache_put(cache_dir: str | None, h: str, res: Result) -> None:
    if not cache_dir:
        return
    os.makedirs(cache_dir, exist_ok=True)
    for name, data in ((f"{h}.svg", res.svg), (f"{h}.err", res.error)):
        if data is None:
            continue
        tmp = os.path.join(cache_dir, f".{name}.tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(data)
        os.replace(tmp, os.path.join(cache_dir, name))


# ---------- CLI ----------

def markdown_files(paths: list[str]) -> list[str]:
    if not paths:
        try:
            out = subprocess.run(["git", "ls-files", "-z", "--", "*.md"], capture_output=True, check=True).stdout
            return sorted(p for p in out.decode().split("\0") if p)
        except (OSError, subprocess.CalledProcessError):
            paths = ["."]
    files = []
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, names in os.walk(p):
                dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "node_modules")
                files += [os.path.join(root, n) for n in sorted(names) if n.endswith(".md")]
        else:
            files.append(p)
    return files


def cmd_check(a) -> int:
    jar = find_jar(a.jar)
    if a.require_render and not jar:
        print("pumldoc: keine plantuml.jar (--jar oder PLANTUML_JAR), Rendern ist Pflicht", file=sys.stderr)
        return 2
    problems = 0
    diagrams: list[tuple[str, Block]] = []
    files = markdown_files(a.paths)
    for path in files:
        try:
            text = Path(path).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as e:
            print(f"{path}: nicht lesbar: {e}")
            problems += 1
            continue
        for b in find_blocks(text):
            if b.is_mermaid:
                print(f"{path}:{b.line}: Mermaid ist nicht erlaubt, bitte als PlantUML (Verfassung Prinzip VIII)")
                problems += 1
            elif b.is_diagram:
                diagrams.append((path, b))
    if jar:
        results = render_sources([b.source for _, b in diagrams], jar, a.cache)
    else:
        results = {b.source: Result(error="; ".join(lint(b.source)) or None) for _, b in diagrams}
    for path, b in diagrams:
        res = results[b.source]
        if res.error:
            print(f"{path}:{b.line}: {res.error}")
            problems += 1
        elif res.svg:
            size = svg_size(res.svg)
            if size and size[0] > size[1] * 1.2:
                print(f"{path}:{b.line}: Hinweis: Querformat ({size[0]:.0f} × {size[1]:.0f}), lieber vertikal anordnen")
    how = "gerendert" if jar else "ohne Rendern (keine plantuml.jar)"
    print(f"pumldoc: {len(files)} Dateien, {len(diagrams)} Diagramme {how}, {problems} Fehler")
    return 1 if problems else 0


def cmd_render(a) -> int:
    jar = find_jar(a.jar)
    if not jar:
        print("pumldoc: keine plantuml.jar (--jar oder PLANTUML_JAR)", file=sys.stderr)
        return 2
    os.makedirs(a.out, exist_ok=True)
    items = []
    for path in a.files:
        for n, b in enumerate([b for b in find_blocks(Path(path).read_text(encoding="utf-8")) if b.is_diagram], 1):
            items.append((path, n, b))
    results = render_sources([b.source for _, _, b in items], jar, a.cache)
    rc = 0
    for path, n, b in items:
        res = results[b.source]
        name = f"{Path(path).stem}-{n}.svg"
        if res.svg:
            Path(a.out, name).write_text(res.svg, encoding="utf-8")
        size = svg_size(res.svg) if res.svg else None
        dims = f"{size[0]:.0f}×{size[1]:.0f}" if size else "-"
        print(f"{path}:{b.line}: {name} {dims} {res.error or 'ok'}")
        rc |= 1 if res.error else 0
    return rc


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("check")
    c.add_argument("paths", nargs="*")
    c.add_argument("--jar")
    c.add_argument("--cache")
    c.add_argument("--require-render", action="store_true")
    r = sub.add_parser("render")
    r.add_argument("files", nargs="+")
    r.add_argument("--out", required=True)
    r.add_argument("--jar")
    r.add_argument("--cache")
    a = p.parse_args(argv)
    return cmd_check(a) if a.cmd == "check" else cmd_render(a)


if __name__ == "__main__":
    sys.exit(main())
