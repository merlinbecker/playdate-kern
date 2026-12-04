"""Tests für pumldoc.py (Spec 019). Ohne Java über eine Attrappe; mit PLANTUML_JAR zusätzlich echt.

    python -m pytest -q tools/plantuml
"""
import os
import stat
import sys
import textwrap
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pumldoc  # noqa: E402

OK = "@startuml\n!include C4_Container.puml\n!include stil.puml\nPerson(u, \"Nutzer\")\n@enduml"


def md(*blocks):
    return "\n\n".join(f"```{info}\n{src}\n```" for info, src in blocks) + "\n"


def test_find_blocks_fences_and_info():
    text = "# T\n\n```plantuml\n@startuml\nA->B\n@enduml\n```\n\n~~~~ mermaid\ngraph TD\n~~~~\n\n```python\nx\n```\n"
    blocks = pumldoc.find_blocks(text)
    assert [(b.info, b.line) for b in blocks] == [("plantuml", 3), ("mermaid", 9), ("python", 13)]
    assert blocks[0].is_diagram and blocks[1].is_mermaid
    assert blocks[0].source == "@startuml\nA->B\n@enduml"


def test_inline_mention_is_not_a_block():
    assert pumldoc.find_blocks("Ein ```` ```mermaid ````-Block im Satz.\n") == []


def test_longer_fence_contains_shorter():
    text = "````markdown\n```mermaid\ngraph\n```\n````\n"
    assert [b.info for b in pumldoc.find_blocks(text)] == ["markdown"]


@pytest.mark.parametrize("line", [
    "!include https://example.org/x.puml",
    "!includeurl https://example.org/x.puml",
    "!include /etc/passwd",
    "!include ../../geheim.puml",
    "!include <C4/C4_Container>",
    "!import x",
    "!includesub foo.puml!A",
    "!theme cerulean from https://example.org",
    "!$x = %getenv(\"HOME\")",
    "!$x = %load_json(\"a.json\")",
])
def test_lint_rejects_dangerous(line):
    assert pumldoc.lint(f"@startuml\n{line}\nA -> B\n@enduml")


def test_lint_accepts_local_includes_and_requires_frame():
    assert pumldoc.lint(OK) == []
    assert pumldoc.lint("A -> B") == ["Block beginnt nicht mit @startuml", "Block endet nicht mit @enduml"]
    assert pumldoc.lint("@startuml\nA->B\n@enduml\n@startuml\nC->D\n@enduml")


def test_size_rules():
    assert pumldoc.size_error('<svg width="800px" height="1200px" viewBox="0 0 800 1200">') is None
    assert "801 × 10" in pumldoc.size_error('<svg width="801px" height="10px">')
    assert pumldoc.size_error('<svg viewBox="0 0 100 1300">')
    assert pumldoc.size_error("<svg>") == "Größe des SVG nicht lesbar"


@pytest.fixture
def fake_java(tmp_path, monkeypatch):
    """Attrappe für java: schreibt je Datei ein SVG; Größe und Fehler steuert der Inhalt."""
    script = tmp_path / "java"
    script.write_text(textwrap.dedent(f"""\
        #!{sys.executable}
        import os, sys
        args = sys.argv[1:]
        open({str(tmp_path / 'calls')!r}, 'a').write(' '.join(args) + '\\n')
        out = args[args.index('-o') + 1]
        files = [a for a in args if a.endswith('.puml')]
        rc = 0
        for f in files:
            src = open(f).read()
            name = os.path.splitext(os.path.basename(f))[0]
            if 'KAPUTT' in src:
                print('Error line 2 in file: ' + f)
                rc = 200
            w, h = (2000, 100) if 'BREIT' in src else (300, 400)
            open(os.path.join(out, name + '.svg'), 'w').write(f'<svg width="{{w}}px" height="{{h}}px"></svg>')
        sys.exit(rc)
        """))
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    jar = tmp_path / "plantuml.jar"
    jar.write_bytes(b"")
    monkeypatch.setenv("PUMLDOC_JAVA", str(script))
    return tmp_path, str(jar)


def test_render_with_fake_java_and_cache(fake_java):
    tmp, jar = fake_java
    good = "@startuml\nA -> B\n@enduml"
    broken = "@startuml\nKAPUTT\n@enduml"
    wide = "@startuml\nBREIT\n@enduml"
    bad_include = "@startuml\n!include https://x/y.puml\n@enduml"
    cache = str(tmp / "cache")
    res = pumldoc.render_sources([good, broken, wide, bad_include, good], jar, cache)
    assert res[good].svg and res[good].error is None
    assert res[broken].error == "Syntaxfehler in Zeile 2"
    assert "DIN A4" in res[wide].error
    assert "nicht erlaubt" in res[bad_include].error
    calls = (tmp / "calls").read_text().splitlines()
    assert len(calls) == 1, "ein JVM-Aufruf für alle"
    assert "-DPLANTUML_SECURITY_PROFILE=ALLOWLIST" in calls[0] and "-DRELATIVE_INCLUDE=." in calls[0]
    assert calls[0].count(".puml") == 3, "unerlaubte Includes gehen nicht an Java"
    # zweiter Lauf: alles aus dem Cache
    again = pumldoc.render_sources([good, broken, wide], jar, cache)
    assert len((tmp / "calls").read_text().splitlines()) == 1
    assert again[good].svg == res[good].svg and again[broken].error == res[broken].error


def test_check_cli(tmp_path, fake_java, capsys):
    _, jar = fake_java
    f = tmp_path / "a.md"
    f.write_text(md(("plantuml", "@startuml\nA -> B\n@enduml"), ("mermaid", "graph TD")))
    assert pumldoc.main(["check", str(f), "--jar", jar]) == 1
    out = capsys.readouterr().out
    assert "a.md:7: Mermaid ist nicht erlaubt" in out and "1 Fehler" in out
    f.write_text(md(("plantuml", "@startuml\nA -> B\n@enduml")))
    assert pumldoc.main(["check", str(f), "--jar", jar]) == 0


def test_check_without_jar(tmp_path, monkeypatch, capsys):
    monkeypatch.delenv("PLANTUML_JAR", raising=False)
    f = tmp_path / "a.md"
    f.write_text(md(("plantuml", "@startuml\nA -> B\n@enduml")))
    assert pumldoc.main(["check", str(f)]) == 0
    assert "ohne Rendern" in capsys.readouterr().out
    assert pumldoc.main(["check", str(f), "--require-render"]) == 2


@pytest.mark.skipif(not os.environ.get("PLANTUML_JAR"), reason="PLANTUML_JAR nicht gesetzt")
def test_real_plantuml(tmp_path, monkeypatch):
    monkeypatch.delenv("PUMLDOC_JAVA", raising=False)
    jar = os.environ["PLANTUML_JAR"]
    seq = "@startuml\n!include stil.puml\nA -> B : hallo\n@enduml"
    broken = "@startuml\n!include stil.puml\nA -> B : (\nfoo bar baz (\n@enduml"
    res = pumldoc.render_sources([OK, seq, broken], jar)
    assert res[OK].error is None and "<svg" in res[OK].svg
    assert res[seq].error is None
    assert res[broken].error and "Syntaxfehler" in res[broken].error
