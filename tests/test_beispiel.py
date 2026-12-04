"""Beispiel-App (example/source/main.lua): lädt mit dem Kern, koppelt, nimmt mit B auf und sendet.
Prüft, dass die Schnittstelle aus dem README für eine App ausreicht. Ohne lupa übersprungen."""
import json

from umgebung import ROOT, run

STUBS = r"""
import = function() end
DRAWN = {}
playdate.graphics.clear = function() end
playdate.graphics.drawText = function(s) DRAWN[#DRAWN + 1] = s end
playdate.graphics.drawTextInRect = function(s) DRAWN[#DRAWN + 1] = s end
MENU = {}
playdate.getSystemMenu = function() return {
  addMenuItem = function(_, title, cb) MENU[#MENU + 1] = { title = title, cb = cb } end,
} end
"""


def load_example(env, paired):
    run(env, STUBS)
    if paired:
        run(env, 'playdate.datastore.write({ host = "example.invalid", port = 443, ssl = true, token = "pkd_test" }, "settings")')
    env.rt.execute((ROOT / "example" / "source" / "main.lua").read_text(encoding="utf-8"))
    return env.globals()


def test_example_pairs_with_own_app_name(env):
    g = load_example(env, paired=False)
    assert g.Pairing.active is True and [g.MENU[i].title for i in (1, 2)] == ["Neu koppeln", "Netztest"]
    assert g.Kern.config.appName == "Kern-Beispiel"
    g.Pairing.update()
    g.playdate.update()
    assert "*Kern-Beispiel koppeln*" in [g.DRAWN[i] for i in range(1, len(g.DRAWN) + 1)]


def test_example_records_with_b_and_sends(env):
    g = load_example(env, paired=True)
    assert g.Pairing.active is False and g.Settings.paired() is True
    run(env, """
      CALLS = {}
      Net.request = function(method, path, body, cb)
        if Net.busy then return false end
        CALLS[#CALLS + 1] = {method = method, path = path, body = body, cb = cb}; return true
      end
    """)
    g.NOW = 0
    g.playdate.BButtonDown()
    assert g.Recorder.recording is True
    g.NOW = 500
    g.playdate.update()
    assert g.CALLS[1].path == "/rec/probe?n=0"                   # Vorwärmen während der Aufnahme
    g.CALLS[1].cb(True, 200, "{}")
    g.playdate.BButtonDown()
    assert g.Recorder.recording is False
    seen = []
    for _ in range(50):
        n = len(g.CALLS)
        g.playdate.update()
        if len(g.CALLS) == n:
            continue
        c = g.CALLS[len(g.CALLS)]
        seen.append((c.method, c.path))
        if c.method == "PUT":
            break
        c.cb(True, 200, json.dumps({"have": [], "status": "uploading"}) if c.method == "GET" else "{}")
    assert seen[0][0] == "GET" and seen[-1][0] == "PUT" and g.CALLS[len(g.CALLS)].path.endswith("/chunk/0")
