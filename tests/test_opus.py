"""Opus über den C-Teil (Attrappe für opusrec): Opus ist Standard, Rückfall auf PCM nur bei echtem Fehler
und nie still (codec/grund im done), Töne und 2 Minuten, Absturzmarke mit Bericht an diagPath, C-Netztest,
Normalisierung im PCM-Rückfall. Die Aufnahme steuern die Tests direkt über Recorder (ohne App).
Ohne lupa übersprungen."""
import json

import pytest

from umgebung import drive, run

FAKE_OPUS = r"""
playdate.metadata = { version = "0.7.0", buildNumber = 10 }
NOTES = {}
playdate.sound.synth.new = function() return { playNote = function(_, f) NOTES[#NOTES + 1] = f end } end
OPUS = { frames = 0, pcm = 0, lvl = 0.25 }
opusrec = {
  available = function() return true, "libopus fake" end,
  start = function(path, br, nb, cx)
    if OPUS.failStart then return false, OPUS.failStart end
    OPUS.path, OPUS.br, OPUS.nb, OPUS.cx, OPUS.frames = path, br, nb, cx, 0
    FILES[path] = "PDOP" .. string.rep("\0", 8)
    return true, 1
  end,
  update = function()
    if not OPUS.path then return 0 end
    if OPUS.failUpdate then OPUS.path = nil; return nil, OPUS.failUpdate end   -- C schließt die Datei
    FILES[OPUS.path] = FILES[OPUS.path] .. "\0\3abc"
    OPUS.frames = OPUS.frames + 1
    return 1
  end,
  stop = function()
    if not OPUS.path then return false, "idle" end
    local p = OPUS.path
    OPUS.path = nil
    return true, OPUS.frames, #FILES[p], OPUS.pcm
  end,
  level = function() return OPUS.lvl end,
  nettest = function(host, port, ssl, path, token, bytes)
    OPUS.nt = { host = host, port = port, ssl = ssl, path = path, token = token, bytes = bytes, polls = 0 }
    return true
  end,
  nettestResult = function()
    OPUS.nt.polls = OPUS.nt.polls + 1
    if OPUS.nt.polls < 3 then return "run", 300, -1, -1, 0, "", 0 end
    return "done", 300, 2000, 150, 200, "", 0
  end,
}
"""


@pytest.fixture()
def g(env):
    env.rt.execute(FAKE_OPUS)
    g = env.globals()
    g.Opus.load()
    return g


def record(g, start=0, stop_after=500, process=True):
    """Aufnahme starten, einen Rahmen später beenden, Nachbearbeitung (PCM) abwarten."""
    g.NOW = start
    g.Recorder.start()
    assert g.Recorder.recording is True
    g.NOW = start + stop_after
    g.Recorder.update()
    g.Recorder.stop()
    while process and g.Recorder.processing:
        g.Recorder.update()


def test_opus_ist_standard(env, g):
    g.NOW = 0
    g.Recorder.start()
    assert g.Recorder.recording is True and g.Recorder.opus is not None
    assert g.OPUS.br == 12000 and g.OPUS.nb is False and g.OPUS.cx == 1
    assert g.playdate.datastore.read("opusrec").active == g.Recorder.opus     # Absturzmarke gesetzt
    assert g.Recorder.level() == 0.25 and g.Recorder.maxSeconds() == 120
    assert len(g.NOTES) == 1                                                   # Startton
    for t in (100, 200, 300):
        g.NOW = t
        g.Recorder.update()
    g.Recorder.stop()
    assert g.Recorder.recording is False and g.playdate.datastore.read("opusrec").active is None
    assert [g.NOTES[i] for i in (1, 2)] == [880, 440]                         # Start hoch, Ende tief
    item = g.Outbox["items"][1]
    assert item.format == "opus" and item.rate == 16000 and item.codec == "opus" and item.grund is None
    assert g.FILES["rec/" + item.id + ".raw"].startswith("PDOP")
    sizes, meta = drive(env)
    assert meta["format"] == "opus" and meta["rate"] == 16000 and meta["chunks"] == 1
    c = meta["client"]
    assert c["codec"] == "opus" and "grund" not in c and len(c) <= 8
    assert g.Outbox.info == "gesendet"


def test_zwei_minuten_mit_toenen(g):
    g.NOW = 0
    g.Recorder.start()
    for t in (30000, 60600, 61000, 90000):
        g.NOW = t
        g.Recorder.update()
    assert g.Recorder.recording is True and len(g.NOTES) == 2                 # Start, 1 Minute
    g.NOW = 120600
    g.Recorder.update()
    assert g.Recorder.recording is False and len(g.NOTES) == 3                # Schlusston, Ende
    assert [g.NOTES[i] for i in (1, 2, 3)] == [880, 660, 330]                 # Start, Minute, Schluss
    assert g.Outbox.hasRecording() is True and g.Outbox["items"][1].codec == "opus"


def test_rueckfall_ohne_c_teil_meldet_kein_c(env, g):
    run(env, "opusrec = nil")
    record(g)
    item = g.Outbox["items"][1]
    assert item.codec == "pcm" and item.grund == "kein_c" and item.format is None and item.rate == 8820
    g.FILES["rec/" + item.id + ".raw"] = "x" * 100   # lesbar für die Python-Seite (drive misst len(body))
    _, meta = drive(env)
    assert meta["client"]["codec"] == "pcm" and meta["client"]["grund"] == "kein_c" and len(meta["client"]) <= 8
    assert "format" not in meta
    assert g.Outbox.info == "ohne Opus gesendet"


def test_rueckfall_init(env, g):
    g.OPUS.failStart = "init"
    record(g)
    item = g.Outbox["items"][1]
    assert item.codec == "pcm" and item.grund == "init"
    assert g.playdate.datastore.read("opusrec").active is None
    assert env.rt.eval("""(function()
      for p, d in pairs(FILES) do if d:sub(1, 4) == "PDOP" then return false end end
      return true end)()""") is True       # keine halbe Opus-Datei bleibt liegen


def test_encoder_scheitert_waehrend_der_aufnahme(g):
    """Schreibfehler: Aufnahme endet, was in der Datei steht, geht als grund „lauf“ hoch."""
    g.NOW = 0
    g.Recorder.start()
    g.NOW = 100
    g.Recorder.update()
    g.OPUS.failUpdate = "write"
    g.NOW = 200
    g.Recorder.update()
    assert g.Recorder.recording is False
    item = g.Outbox["items"][1]
    assert item.format == "opus" and item.codec == "pcm" and item.grund == "lauf"
    assert g.playdate.datastore.read("opusrec").active is None


def test_encoder_faellt_aus_rest_als_pcm_pakete(env, g):
    """opus_encode < 0: der C-Kern schreibt den Rest als PCM-Pakete in dieselbe Datei (grund „lauf“)."""
    g.OPUS.pcm = 5
    record(g)
    item = g.Outbox["items"][1]
    assert item.format == "opus" and item.codec == "pcm" and item.grund == "lauf"
    _, meta = drive(env)
    assert meta["client"]["grund"] == "lauf" and meta["format"] == "opus"
    assert g.Outbox.info == "ohne Opus gesendet"


def test_absturzmarke_schaltet_aus_bis_neue_version(env, g):
    # Lauf davor endete mitten in einer Opus-Aufnahme: Marke steht, Datei halb geschrieben
    run(env, 'playdate.datastore.write({ active = "abc1" }, "opusrec")')
    g.FILES["rec/abc1.raw"] = "PDOP" + "\0" * 8 + "\0\3ab"
    g.Opus.load()
    assert g.Recorder.recover() == 1
    rec = g.Outbox["items"][1]
    assert rec.id == "abc1" and rec.format == "opus" and rec.grund == "crash"
    assert g.Opus.usable() == (False, "crash")
    # Bericht an diagPath, einmal
    run(env, """
      CALLS = {}
      Net.request = function(method, path, body, cb)
        if Net.busy then return false end
        CALLS[#CALLS + 1] = {method = method, path = path, body = body, cb = cb}; return true
      end
    """)
    g.NOW = 100000
    g.Opus.update()
    call = g.CALLS[1]
    assert call.path == "/rec/diag"
    body = json.loads(call.body)
    assert body["why"] == "crash" and body["stage"] == "opus" and body["v"] == "0.7.0" and body["b"] == 10
    call.cb(False, 0, None)                  # offline: bleibt, neuer Versuch nach 30 s
    g.NOW = 110000
    g.Opus.update()
    assert len(g.CALLS) == 1
    g.NOW = 131000
    g.Opus.update()
    g.CALLS[2].cb(True, 200, "{}")
    assert g.Opus.pending() == 0
    # nächste Aufnahme: PCM mit grund crash
    g.Outbox["items"] = env.table_from([])
    record(g, start=200000)
    assert g.Outbox["items"][1].codec == "pcm" and g.Outbox["items"][1].grund == "crash"
    # neue App-Version: Opus wieder an
    g.playdate.metadata.buildNumber = 11
    g.Opus.load()
    assert g.Opus.usable() is True


def test_c_netztest_meldet_zeiten(env, g):
    assert g.Opus.netTest(65536) is True
    nt = g.OPUS.nt
    assert nt.path == "/rec/probe" and nt.bytes == 65536 and nt.token == "pkd_test" and nt.ssl is True
    run(env, """
      CALLS = {}
      Net.request = function(method, path, body, cb)
        if Net.busy then return false end
        CALLS[#CALLS + 1] = {method = method, path = path, body = body, cb = cb}; return true
      end
    """)
    for _ in range(4):
        g.Opus.update()
    body = json.loads(g.CALLS[1].body)
    assert body == {"why": "netztest_c", "c_bytes": 65536, "c_conn": 300, "c_send": 2000, "c_resp": 150,
                    "c_status": 200, "c_kbps": 262}
    assert len(body) <= 8


def test_pcm_rueckfall_normalisiert(env):
    """Nachtrag: Spitze auf etwa -3 dBFS (90 von 127), Verstärkung höchstens x8, nie leiser."""
    g = env.globals()
    norm = env.rt.eval("function(s, signed) return Recorder.normGain(s, 1, signed) end")
    assert norm(bytes([128 + 30, 128 - 45, 128]), False) == 2        # Spitze 45 → x2
    assert norm(bytes([129, 127, 128]), False) == 8                 # sehr leise: höchstens x8
    assert norm(bytes([255, 0]), False) == 1                        # laut: nicht leiser
    assert norm(bytes([0xF6, 0x05]), True) == 8                     # signed: Spitze 10 → x9, begrenzt auf x8
    run(env, """
      OUT = {}
      Recorder.downsample(string.char(138, 138, 118, 118), 1, 2, false,
        function(b) for _, v in ipairs(b) do OUT[#OUT + 1] = v end end, nil, 3)
      OUTS = {}
      Recorder.downsample(string.char(0xF6, 0xF6, 0x7F, 0x7F), 1, 2, true,
        function(b) for _, v in ipairs(b) do OUTS[#OUTS + 1] = v end end, nil, 4)
    """)
    assert [g.OUT[1], g.OUT[2]] == [158, 98]                        # 128 ± 10·3
    assert [g.OUTS[1], g.OUTS[2]] == [0xD8, 0x7F]                   # -10·4 = -40; 127·4 begrenzt
