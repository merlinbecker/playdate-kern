-- Spec 048: „Netztest“ aus dem Systemmenü. Frage des Nutzers: „Das WLAN ist nicht langsam, warum braucht
-- die Playdate so lange?“ Deshalb trennt der Test Aufbau (WLAN, TCP, TLS) von der reinen Übertragung:
--   0. WLAN:        playdate.network.setEnabled(true, cb), Zeit bis cb (0, wenn das Funkmodul schon an ist)
--   1. HTTP Aufbau: alte Verbindung verwerfen, GET /rec/probe?n=0 auf frischer Verbindung (TCP + TLS + eine
--                   Runde; die HTTP-API meldet kein eigenes Connect-Ereignis)
--   2–4. HTTP hoch: PUT 8, 32, 128 KB an PUT /rec/probe auf derselben Keep-alive-Verbindung
--   5. HTTP herunter: GET /rec/probe?n=65536
--   6–7. TCP-API (nettcp.lua, je eine neue Verbindung mit TLS): PUT 32 und 128 KB; Aufbau = Zeit bis zum
--        open-Callback, Übertragung = open bis getSentBytesPending() == 0
--   8. C-Teil (Spec 049, opusrec.nettest über Opus.netTest): PUT 128 KB über die TCP-API des C-SDK; Aufbau
--      und Übertragung getrennt. Fehlt der C-Teil, steht „ohne C“ im Fenster. Diagnose als eigene Zeile
--      {why = "netztest_c", c_conn, c_send, c_resp, c_kbps (kbit/s), c_bytes, c_status} über Opus.
-- Abgeleitet: HTTP netto = (128 KB − 8 KB) / (ms128 − ms8), also ohne den festen Aufwand je Anfrage;
-- fester Aufwand http_fix = ms8 − 8 KB / netto. TCP netto = 128 KB / Sendezeit.
-- Am Ende zwei Zeilen an POST /rec/diag (je höchstens 8 Schlüssel, KB/s × 10 bzw. ms, −1 = gescheitert):
--   {why = "netztest",  http_conn, http_kbps, http128, down_kbps, tcp_conn, tcp_kbps, tcp128}
--   {why = "netztest2", wlan_ms, http8, http32, http_fix, tcp32, weg}
-- Entscheidungsregel (Spec 048): Ist netto niedrig (etwa 1–2 KB/s) auch bei 128 KB, ist die Übertragung der
-- Engpass → Codec. Dominieren Aufbau und fester Aufwand je Anfrage, hilft kein Codec.
-- Das Systemmenü erlaubt höchstens drei eigene Einträge (Neu koppeln, Server ändern, Netztest); deshalb
-- schaltet A im Ergebnis den Upload über TCP an und aus (Settings.setUploadTcp), B schließt.
-- Spec 053: Pfade aus kern.lua (probePath, diagPath); die Namen oben sind die Vorgaben.

Netztest = { active = false, running = false, results = {}, step = 0 }

local KB <const> = 1024
local WLAN_MAX_MS <const> = 20000
local STEPS <const> = {
  { key = "wlan_ms",   kind = "wlan" },
  { key = "http_conn", kind = "get", n = 0, fresh = true },
  { key = "http8",     kind = "put", n = 8 * KB },
  { key = "http32",    kind = "put", n = 32 * KB },
  { key = "http128",   kind = "put", n = 128 * KB },
  { key = "down64",    kind = "get", n = 64 * KB },
  { key = "tcp32",     kind = "tcp", n = 32 * KB },
  { key = "tcp128",    kind = "tcp", n = 128 * KB },
  { key = "c128",      kind = "c",   n = 128 * KB },   -- Spec 049
}
Netztest.STEPS = STEPS

local waiting = false
local run = 0          -- Lauf-Nummer: Callbacks eines abgebrochenen Laufs laufen ins Leere
local diagQueue = {}
local bodies = {}
local wlan = nil       -- {started, done}

local function now() return playdate.getCurrentTimeMilliseconds() end

local function body(n)
  if not bodies[n] then bodies[n] = string.rep("\0", n) end
  return bodies[n]
end

-- KB/s × 10 als ganze Zahl
function Netztest.rate(bytes, ms)
  return (bytes * 10000) // (KB * math.max(ms, 1))
end

-- Starten (aus dem Systemmenü: hier nur Zustand setzen, Anfragen starten erst in update)
function Netztest.start()
  if not (Settings and Settings.paired and Settings.paired()) then return false end
  run = run + 1
  Netztest.active, Netztest.running, Netztest.results, Netztest.step = true, true, {}, 1
  Netztest.summary = nil
  waiting, diagQueue, wlan = false, {}, nil
  return true
end

-- B: schließen; ein laufender Test bricht ab (ohne Diagnose)
function Netztest.close()
  Netztest.active, Netztest.running = false, false
  run = run + 1
end

-- A im Ergebnis: Upload über TCP an bzw. aus
function Netztest.onA()
  if Netztest.running then return end
  Settings.setUploadTcp(not Config.uploadTcp)
end

local function result(key)
  for i, s in ipairs(STEPS) do
    if s.key == key then return Netztest.results[i] end
  end
end

-- Abgeleitete Werte aus den Schritten (auch für Tests)
function Netztest.derive()
  local function ok(k) local r = result(k); return r and r.ok and r or nil end
  local d = {}
  local w = ok("wlan_ms")
  d.wlan_ms = w and w.ms or -1
  local c = ok("http_conn")
  d.http_conn = c and c.ms or -1
  for _, k in ipairs({ "http8", "http32", "http128", "tcp32", "tcp128" }) do
    local r = ok(k)
    d[k] = r and Netztest.rate(r.bytes, r.ms) or -1
  end
  local a, b = ok("http8"), ok("http128")
  d.http_kbps, d.http_fix = -1, -1
  if a and b and b.ms > a.ms then
    d.http_kbps = Netztest.rate(b.bytes - a.bytes, b.ms - a.ms)
    d.http_fix = math.max(0, a.ms - (a.bytes * (b.ms - a.ms)) // (b.bytes - a.bytes))
  end
  local down = ok("down64")
  d.down_kbps = down and Netztest.rate(down.bytes, down.ms) or -1
  local t = ok("tcp128")
  d.tcp_conn = (t and t.info and t.info.conn_ms) or -1
  d.tcp_kbps = (t and t.info and t.info.send_ms) and Netztest.rate(t.bytes, t.info.send_ms) or -1
  -- Spec 049: C-Netztest (−2 = kein C-Teil)
  local cr = result("c128")
  d.c_conn = (cr and cr.ok and cr.info.conn_ms) or (cr and cr.info and cr.info.none and -2) or -1
  d.c128 = (cr and cr.ok and Netztest.rate(cr.bytes, math.max(cr.info.send_ms, 1)))
           or (cr and cr.info and cr.info.none and -2) or -1
  d.weg = Config.uploadTcp and "tcp" or "http"
  return d
end

local function finishRun()
  Netztest.running = false
  local d = Netztest.derive()
  Netztest.summary = d
  diagQueue = {
    json.encode({ why = "netztest", http_conn = d.http_conn, http_kbps = d.http_kbps, http128 = d.http128,
                  down_kbps = d.down_kbps, tcp_conn = d.tcp_conn, tcp_kbps = d.tcp_kbps, tcp128 = d.tcp128 }),
    json.encode({ why = "netztest2", wlan_ms = d.wlan_ms, http8 = d.http8, http32 = d.http32,
                  http_fix = d.http_fix, tcp32 = d.tcp32, weg = d.weg }),
  }
end

local function record(i, ok, ms, status, bytes, info)
  Netztest.results[i] = { ok = ok, ms = ms, status = status or 0, bytes = bytes or 0, info = info }
  Netztest.step = i + 1
  waiting = false
  if Netztest.step > #STEPS then finishRun() end
end

local function launch(i)
  local s, myRun, t0 = STEPS[i], run, now()
  if s.kind == "wlan" then
    waiting = true
    wlan = { started = t0 }
    playdate.network.setEnabled(true, function(err)
      if myRun ~= run or not wlan or wlan.done then return end
      wlan.done = true
      Net.enabled = err == nil
      record(i, err == nil, now() - t0, 0, 0)
    end)
    return
  end
  local function done(ok, status, data, _, info)
    if myRun ~= run then return end
    local ms = now() - t0
    local bytes = s.kind == "get" and #(data or "") or s.n
    if ok and s.kind == "get" and bytes < s.n then ok = false end
    record(i, ok, ms, status, bytes, info)
  end
  if s.kind == "c" then   -- Spec 049: über den C-Teil; Opus.pollNetTest liefert das Ergebnis
    local ok, err = Opus.netTest(s.n, function(r)
      if myRun ~= run then return end
      local good = r.c_kbps ~= nil
      record(i, good, (r.c_conn or 0) + (r.c_send or 0), r.c_status, s.n,
             { conn_ms = r.c_conn, send_ms = r.c_send })
    end)
    if ok then waiting = true else record(i, false, 0, 0, 0, { none = err == "kein_c" }) end
    return
  end
  if s.fresh then Net.drop() end
  local started
  if s.kind == "put" then
    started = Net.request("PUT", Kern.config.probePath, body(s.n), done)
  elseif s.kind == "get" then
    started = Net.request("GET", Kern.config.probePath .. "?n=" .. s.n, nil, done)
  else
    started = NetTcp.request("PUT", Kern.config.probePath, body(s.n), done)
  end
  if started then waiting = Netztest.step == i and Netztest.results[i] == nil end
end

-- Jeden Frame (aus playdate.update)
function Netztest.update()
  if not Netztest.active and #diagQueue == 0 then return end
  if Netztest.running and wlan and not wlan.done and now() - wlan.started > WLAN_MAX_MS then
    wlan.done = true
    record(1, false, now() - wlan.started, 0, 0)
  end
  if Netztest.running and Opus then Opus.pollNetTest() end   -- Spec 049: C-Netztest läuft ohne Net
  if Net.busy then return end
  if Netztest.running then
    if not waiting and Netztest.step <= #STEPS then launch(Netztest.step) end
    return
  end
  if #diagQueue > 0 then
    Net.request("POST", Kern.config.diagPath, table.remove(diagQueue, 1), function() end)
  end
end

-- Bezeichnung links, Wert rechts in WIDTH Zeichen (UTF-8: Zeichen zählen, nicht Bytes)
local WIDTH <const> = 26
local function chars(s)
  local _, n = s:gsub("[^\128-\191]", "")   -- UTF-8: Folgebytes nicht zählen
  return n
end
local function row(label, v)
  local gap = WIDTH - chars(label) - chars(v)
  return label .. string.rep(" ", math.max(1, gap)) .. v
end

local function kbps(v) return v < 0 and "Fehler" or string.format("%d.%d KB/s", v // 10, v % 10) end
local function ms(v) return v == -2 and "ohne C" or v < 0 and "Fehler" or string.format("%d ms", v) end
local function ckbps(v) return v == -2 and "ohne C" or kbps(v) end

-- Zeilen des Fensters: je Zeile {Bezeichnung, Schlüssel der Ableitung, Format, Schritt, der sie liefert}
local ROWS <const> = {
  { "WLAN an",        "wlan_ms",   ms,   1 },
  { "HTTP Aufbau",    "http_conn", ms,   2 },
  { "HTTP ↑ 8 KB",    "http8",     kbps, 3 },
  { "HTTP ↑ 128 KB",  "http128",   kbps, 5 },
  { "HTTP netto",     "http_kbps", kbps, 5 },
  { "HTTP ↓ 64 KB",   "down_kbps", kbps, 6 },
  { "TCP+TLS Aufbau", "tcp_conn",  ms,   8 },
  { "TCP ↑ 128 KB",   "tcp128",    kbps, 8 },
  { "TCP netto",      "tcp_kbps",  kbps, 8 },
  { "C ↑ 128 KB",     "c128",      ckbps, 9 },   -- Spec 049: TCP über den C-Teil
}

-- Inhalt des Fensters (View.recRaster mit lines)
function Netztest.window()
  if not Netztest.active then return nil end
  local d = Netztest.derive()
  local lines = {}
  for _, r in ipairs(ROWS) do
    local v
    if Netztest.step <= r[4] then
      v = (Netztest.running and Netztest.step == r[4]) and "läuft …" or "…"
    else
      v = r[3](d[r[2]])
    end
    lines[#lines + 1] = row(r[1], v)
  end
  local n = math.min(Netztest.step - 1, #STEPS)
  if Netztest.running then
    lines[#lines + 1] = "B: abbrechen"
  else
    lines[#lines + 1] = Config.uploadTcp and "Weg TCP · A: HTTP · B: zu" or "Weg HTTP · A: TCP · B: zu"
  end
  return { title = "Netztest", info = string.format("%d/%d", n, #STEPS), fill = n / #STEPS, lines = lines }
end
