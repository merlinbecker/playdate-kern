"""Konfiguration des Kerns: Vorgaben und eine App mit eigener Konfiguration.

Die Module unter lua/ lesen Endpunkte, Datastore-Namen, Art und Texte aus Kern.config.
Hier richtet eine zweite App den Kern mit anderen Werten ein; Puffer, Kopplung, Opus und Einstellungen
dürfen dann nur noch diese Werte nutzen.
"""
import json

import pytest

from umgebung import KERN, capture, run

SECOND = """
Kern.reset()
Kern.setup({
  appName = "Zweite App",
  userAgent = "Zweite-Playdate",
  settingsStore = "zweite_settings",
  outboxStore = "zweite_outbox",
  opusStore = "zweite_opus",
  recPath = "/z/rec",
  probePath = "/z/rec/probe",
  diagPath = "/z/rec/diag",
  interactionPath = "/z/antwort",
  pairPath = "/z/kopplung",
  pairPollPath = "/z/kopplung/abholen",
  pairArt = "zweite",
  pairName = "Playdate Zwei",
  version = "9.9",
  drawScreen = function(spec) SCREENS[#SCREENS + 1] = spec end,
  onInteractionGone = function(card) GONE[#GONE + 1] = card end,
})
SCREENS, GONE = {}, {}
"""


@pytest.fixture()
def second(env):
    run(env, SECOND)
    return env


def finish_outbox(g):
    """Outbox leeren, alle Anfragen mit 200 beantworten; liefert (Methode Pfad)-Liste."""
    order = []
    for _ in range(20):
        n = len(g.CALLS)
        g.Outbox.retryAt = 0
        g.Outbox.update()
        if len(g.CALLS) == n:
            break
        c = g.CALLS[len(g.CALLS)]
        order.append(c.method + " " + c.path)
        if c.method == "GET":
            c.cb(True, 200, json.dumps({"have": [], "status": "uploading"}))
        else:
            c.cb(True, 200, "{}")
    return order


def test_defaults_are_todays_values(env):
    env.rt.execute("Kern.reset()")
    c = env.globals().Kern.config
    assert (c.settingsStore, c.outboxStore, c.opusStore) == ("settings", "outbox", "opusrec")
    assert (c.recPath, c.probePath, c.diagPath, c.interactionPath) == ("/rec", "/rec/probe", "/rec/diag", "/interaction")
    assert (c.pairPath, c.pairPollPath, c.pairArt) == ("/geraet/v1/kopplung", "/geraet/v1/kopplung/abholen", "playdate")


def test_unknown_key_is_an_error(env):
    with pytest.raises(Exception, match="unbekannter Schlüssel"):
        env.rt.execute('Kern.setup({ outboxPrefix = "x" })')


def test_outbox_uses_own_store_and_paths(second):
    g = capture(second)
    g.FILES["rec/r1.raw"] = "x" * 300
    g.Outbox.addRecording("r1", 300, 16000)
    g.Outbox.addChoice(7, "ja")
    assert g.playdate.datastore.read("zweite_outbox") is not None
    assert g.playdate.datastore.read("outbox") is None
    assert finish_outbox(g) == ["POST /z/antwort", "GET /z/rec/r1", "PUT /z/rec/r1/chunk/0", "POST /z/rec/r1/done"]
    g.Outbox.load()
    assert g.Outbox.pending() == 0


def test_interaction_gone_calls_app_hook(second):
    g = capture(second)
    g.Outbox.addChoice(42, "ja")
    g.Outbox.update()
    g.CALLS[1].cb(False, 410, "")
    assert g.GONE[1] == 42 and g.Outbox.pending() == 0


def test_pairing_uses_own_paths_art_and_texts(second):
    g = second.globals()
    run(second, "playdate.keyboard = { isVisible = function() return false end, left = function() return 200 end }")
    g.Settings.load()
    g.Settings.setServer(second.rt.table_from({"host": "example.invalid", "port": 443, "ssl": True}))
    assert g.playdate.datastore.read("zweite_settings").host == "example.invalid"
    assert g.playdate.datastore.read("settings") is None
    capture(second)
    g.Pairing.begin(False)
    g.Pairing.update()
    c = g.CALLS[1]
    assert (c.method, c.path) == ("POST", "/z/kopplung")
    assert json.loads(c.body) == {"art": "zweite", "name": "Playdate Zwei"}
    c.cb(True, 200, json.dumps({"kopplung": "geheim", "code": "ABCD2345", "ablauf": 600, "intervall": 2}))
    g.Pairing.draw()
    assert g.SCREENS[1].title == "Zweite App koppeln"
    g.NOW = g.NOW + 3000
    g.Pairing.update()
    p = g.CALLS[2]
    assert p.path == "/z/kopplung/abholen" and json.loads(p.body) == {"kopplung": "geheim"}
    p.cb(True, 200, json.dumps({"schluessel": "pkd_test2", "geraet": "g2", "name": "Zwei"}))
    assert g.Settings.paired() is True
    assert g.playdate.datastore.read("zweite_settings").token == "pkd_test2"


def test_opus_marker_uses_own_store_version_and_diag_path(second):
    g = capture(second)
    run(second, 'playdate.datastore.write({ active = "abc1" }, "zweite_opus")')
    run(second, 'Settings = { paired = function() return true end }')
    g.Opus.load()
    st = g.playdate.datastore.read("zweite_opus")
    assert st.disabled == "9.9" and st.active is None
    g.Opus.update()
    assert g.CALLS[1].path == "/z/rec/diag"
    assert json.loads(g.CALLS[1].body)["why"] == "crash"


def test_tcp_head_uses_own_user_agent(second):
    head = second.globals().NetTcp.head("PUT", "/z/rec/r1/chunk/0", 3)
    assert "User-Agent: Zweite-Playdate" in head
    assert head.startswith("PUT /z/rec/r1/chunk/0 HTTP/1.1")


def test_kern_has_no_app_names():
    """FR-001: im Kern kein Name der App und keine Haken in deren Darstellung (außer in Kommentaren)."""
    hits = []
    for f in sorted(KERN.glob("*.lua")):
        for n, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
            code = line.split("--", 1)[0]
            for word in ("Pocket", "Tiles", "Renderer", "View", "Inbox", "/karten/", "Kartenverteiler"):
                if word in code:
                    hits.append(f"{f.name}:{n}: {line.strip()}")
    assert hits == []
