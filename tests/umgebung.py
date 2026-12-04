"""Lua-Umgebung für die Tests des Kerns (lupa, Lua 5.4): Attrappe der Playdate-API.

Lädt die Module aus lua/ wie eine App (kern zuerst, dann settings, net, nettcp, outbox, opus, recorder,
netztest, pairing) mit den Vorgaben des Kerns, ohne Kern.setup. Attrappen: datastore, Uhr (NOW),
playdate.network.http und .tcp, playdate.file (FILES), Mikrofon (MIC), json über Python.
Übernommen aus den Tests der App, in der der Kern entstanden ist (dort test_tiles.py, test_aufnahme.py).
Ohne lupa werden die Lua-Tests übersprungen (pip install lupa).
"""
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
KERN = ROOT / "lua"
MODULES = ("kern", "settings", "net", "nettcp", "outbox", "opus", "recorder", "netztest", "pairing")

BASE = r"""
local store = {}
playdate = {
  graphics = { kColorWhite = 1, kColorBlack = 0 },
  datastore = {
    read = function(k) return store[k] end,
    write = function(v, k) store[k] = v end,
    delete = function(k) store[k] = nil end,
  },
  getSecondsSinceEpoch = function() return 1000 end,
  getCurrentTimeMilliseconds = function() return 0 end,
  keyboard = { isVisible = function() return false end, left = function() return 200 end },
}
"""

EXTRA = r"""
NOW = 0
playdate.getCurrentTimeMilliseconds = function() return NOW end

-- HTTP-Attrappe: jede Verbindung merkt sich Anfragen; respond/closed lösen die Callbacks aus
HTTP = { conns = {} }
local function newConn(server, port, ssl)
  local c = { server = server, port = port, ssl = ssl, keepAlive = false, closed = 0, requests = {},
              status = nil, body = "", headers = nil, readTimeout = nil }
  function c:setConnectTimeout() end
  function c:setReadTimeout(s) self.readTimeout = s end
  function c:setRequestCallback(f) self.onData = f end
  function c:setKeepAlive(f) self.keepAlive = f end
  function c:setRequestCompleteCallback(f) self.complete = f end
  function c:setConnectionClosedCallback(f) self.onClosed = f end
  local function send(self, method, path, body, h)
    self.requests[#self.requests + 1] = { method = method, path = path, body = body, headers = h }
    self.status, self.body = nil, ""
    return true
  end
  function c:get(path, h) return send(self, "GET", path, nil, h) end
  function c:post(path, h, body) return send(self, "POST", path, body, h) end
  function c:query(method, path, h, body) return send(self, method, path, body, h) end
  function c:getResponseStatus() return self.status end
  function c:getBytesAvailable() return #self.body end
  function c:read(n) local d = self.body:sub(1, n); self.body = self.body:sub(n + 1); return d end
  function c:getResponseHeaders() return self.headers end
  function c:getError() return self.status == nil and "weg" or nil end
  function c:close() self.closed = self.closed + 1 end
  function c:respond(status, body) self.status, self.body = status, body or ""; self.complete() end
  function c:serverClose() self.onClosed() end
  return c
end
-- TCP-Attrappe: open/write/getSentBytesPending/read; SENT_STEP Bytes gehen je Frame „über die Luft“
TCP = { conns = {}, openOk = true, openErr = nil }
SENT_STEP = 4096
local function newTcp(server, port, ssl)
  local c = { server = server, port = port, ssl = ssl, out = {}, written = 0, pending = 0, inbuf = "", closed = 0 }
  function c:setConnectTimeout() end
  function c:setConnectionClosedCallback(f) self.onClosed = f end
  function c:open(cb) self.openCb = cb; return true end
  function c:write(d) self.out[#self.out + 1] = d; self.written = self.written + #d; self.pending = self.pending + #d; return true end
  function c:getSentBytesPending() return self.pending end
  function c:getBytesAvailable() return #self.inbuf end
  function c:read(n) local d = self.inbuf:sub(1, n); self.inbuf = self.inbuf:sub(n + 1); return d, #d end
  function c:close() self.closed = self.closed + 1 end
  function c:data() return table.concat(self.out) end
  function c:tick() self.pending = math.max(0, self.pending - SENT_STEP) end
  function c:reply(s) self.inbuf = self.inbuf .. s end
  return c
end
SETENABLED = 0
playdate.network = {
  setEnabled = function(_, cb) SETENABLED = SETENABLED + 1; if cb then cb(nil) end end,
  http = { new = function(server, port, ssl) local c = newConn(server, port, ssl); HTTP.conns[#HTTP.conns + 1] = c; return c end },
  tcp = { new = function(server, port, ssl)
    if TCP.newFails then return nil, "nein" end
    local c = newTcp(server, port, ssl); TCP.conns[#TCP.conns + 1] = c; return c end },
}

-- Dateien im Speicher
FILES = {}
playdate.file = {
  kFileRead = 1, kFileWrite = 2,
  exists = function(p) return FILES[p] ~= nil end,
  mkdir = function() end,
  delete = function(p) FILES[p] = nil end,
  listFiles = function(dir)
    local out = {}
    for p in pairs(FILES) do
      local name = p:match("^" .. dir .. "/(.+)$")
      if name then out[#out + 1] = name end
    end
    table.sort(out)
    return out
  end,
  getSize = function(p) return #(FILES[p] or "") end,
  open = function(p, mode)
    if mode == 1 and not FILES[p] then return nil end
    if mode == 2 then FILES[p] = "" end
    local f = { pos = 0 }
    function f:seek(n) self.pos = n end
    function f:read(n) local d = FILES[p]:sub(self.pos + 1, self.pos + n); self.pos = self.pos + #d; return d end
    function f:write(s) FILES[p] = FILES[p] .. s end
    function f:close() end
    return f
  end,
}

-- Mikrofon
MIC = { level = 0, listening = false, cb = nil }
playdate.sound = {
  kFormat8bitMono = 0, kWaveSine = 0,
  sample = { new = function(sec) return { save = function(self, path)
    FILES[path] = string.rep("H", 44) .. string.rep(string.char(130), 500) end } end },
  synth = { new = function() return { playNote = function() end } end },
  micinput = {
    recordToSample = function(buf, cb) MIC.cb = function() cb(buf) end; return true end,
    stopRecording = function() if MIC.cb then local f = MIC.cb; MIC.cb = nil; f() end end,
    startListening = function() MIC.listening = true; return true, "device" end,
    stopListening = function() MIC.listening = false end,
    getLevel = function() return MIC.level end,
  },
}
Config.server, Config.port, Config.ssl, Config.token = "example.invalid", 443, true, "pkd_test"
Config.maxRecordSeconds, Config.step, Config.signed = 30, 5, false
"""


def lua_file(name):
    return KERN / f"{name}.lua"


class Env:
    """LuaRuntime plus Umwandlung Lua-Tabelle → Python."""

    def __init__(self, rt, from_lua):
        self.rt, self.from_lua = rt, from_lua

    def globals(self):
        return self.rt.globals()

    def table_from(self, *a, **k):
        return self.rt.table_from(*a, **k)


@pytest.fixture()
def env():
    lupa = pytest.importorskip("lupa.lua54")
    rt = lupa.LuaRuntime(unpack_returned_tuples=True)
    g = rt.globals()

    def to_lua(obj):
        return rt.table_from(obj, recursive=True) if isinstance(obj, (dict, list)) else obj

    def from_lua(v):
        if lupa.lua_type(v) == "table":
            keys = list(v.keys())
            if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
                return [from_lua(v[k]) for k in sorted(keys)]
            return {str(k): from_lua(v[k]) for k in keys}
        return v

    rt.execute(BASE)
    g.json = rt.table_from({
        "decode": lambda s: to_lua(json.loads(s)),
        "encode": lambda t: json.dumps(from_lua(t)),
    })
    for i, name in enumerate(MODULES):
        rt.execute(lua_file(name).read_text(encoding="utf-8"))
        if name == "settings":
            rt.execute(EXTRA)          # Attrappen nach den Vorgaben von Config, vor den Netz-Modulen
    return Env(rt, from_lua)


def run(env, code):
    return env.rt.execute(code)


def capture(env):
    """Net.request durch eine Attrappe ersetzen: Anfragen landen in CALLS, Antwort über call.cb(…)."""
    run(env, """
      CALLS = {}
      Net.request = function(method, path, body, cb) CALLS[#CALLS + 1] = {method = method, path = path, body = body, cb = cb}; return true end
    """)
    return env.globals()


def drive(env, have="[]", put_status=(), done_status=()):
    """Outbox bis zum Ende fahren; liefert (Chunk-Längen, done-Meta). put_status/done_status: Antworten
    der ersten PUTs bzw. dones (danach 200); die Pause nach Fehlern wird übersprungen."""
    g = capture(env)
    puts, dones = list(put_status), list(done_status)
    sizes, meta = [], None
    for _ in range(40):
        n = len(g.CALLS)
        g.Outbox.retryAt = 0
        g.Outbox.update()
        if len(g.CALLS) == n:
            break
        call = g.CALLS[len(g.CALLS)]
        if call.path == "/rec/diag":
            call.cb(True, 200, "{}")
        elif call.method == "GET":
            call.cb(True, 200, json.dumps({"have": json.loads(have), "status": "uploading"}))
        elif call.method == "PUT":
            st = puts.pop(0) if puts else 200
            if st == 200:
                sizes.append(len(call.body))
            g.NOW = g.NOW + 1000
            call.cb(st == 200, st, "{}")
        else:
            meta = json.loads(call.body)
            st = dones.pop(0) if dones else 200
            call.cb(st == 200, st, "{}")
    return sizes, meta
