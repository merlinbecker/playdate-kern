-- Spec 049: Opus-Aufnahme über den C-Teil (kern/c, globale Tabelle opusrec), Absturzmarke,
-- Diagnose an /rec/diag und der C-Netztest.
-- Spec 053: Datastore (opusStore), Pfade (probePath, diagPath) und Version (Kern.version) aus kern.lua.
--
-- Opus ist der Standardweg. Rückfall auf die alte PCM-Aufnahme (recorder.lua) nur bei einem echten
-- Fehler, nie still: Jede Aufnahme meldet im client von done codec = "opus" | "pcm", bei pcm dazu grund:
--   kein_c  C-Teil fehlt (opusrec nicht geladen)
--   init    Encoder bzw. Mikrofon ließ sich nicht starten
--   lauf    Encoder scheiterte während der Aufnahme (Rest als PCM-Pakete in derselben Datei bzw. Ende
--           der Aufnahme bei Schreibfehler)
--   crash   Absturzmarke: Der letzte Lauf endete während einer Opus-Aufnahme. Der C-Encoder bleibt aus,
--           bis sich die App-Version ändert; einmal geht /rec/diag {why = "crash", stage = "opus"} raus.
--
-- Den Absturzbericht des Systems (crashlog.txt) kann ein Spiel laut SDK nicht lesen: Dateizugriff gibt
-- es nur im eigenen Datenordner und im .pdx. Die Marke ist deshalb der einzige Hinweis am Gerät.

Opus = { reports = nil }

-- datastore Kern.config.opusStore (Vorgabe "opusrec"): {active = id, disabled = Version, reports = {…}}
local state = {}
local retryAt = 0
local nettest = nil               -- laufender C-Netztest {bytes, cb}

local function now() return playdate.getCurrentTimeMilliseconds() end
local function save() playdate.datastore.write(state, Kern.config.opusStore) end

-- Version der App (pdxinfo), daran hängt das Abschalten nach einem Absturz
function Opus.version() return Kern.version() end

local function report(r)
  state.reports = state.reports or {}
  if #state.reports < 8 then state.reports[#state.reports + 1] = r end
  save()
end

-- Beim Start (vor Recorder.recover): Absturzmarke auswerten
function Opus.load()
  state = playdate.datastore.read(Kern.config.opusStore) or {}
  local v = Opus.version()
  if state.active then
    local m = playdate.metadata or {}
    Opus.crashedId = state.active
    state.active = nil
    state.disabled = v
    report({ why = "crash", stage = "opus", v = tostring(m.version or "?"), b = tonumber(m.buildNumber) or 0 })
  elseif state.disabled and state.disabled ~= v then
    state.disabled = nil   -- neue Version: C-Encoder wieder versuchen
    save()
  end
end

-- Kann die nächste Aufnahme Opus nutzen? true oder false, Grund (kein_c, crash)
function Opus.usable()
  if type(opusrec) ~= "table" or type(opusrec.start) ~= "function" then return false, "kein_c" end
  if state.disabled then return false, "crash" end
  return true
end

function Opus.disabled() return state.disabled ~= nil end

-- Marke vor dem Start des Encoders setzen, nach sauberem Ende löschen (datastore überlebt Abstürze)
function Opus.mark(id)
  state.active = id
  save()
end

function Opus.unmark()
  if state.active then
    state.active = nil
    save()
  end
end

-- C-Netztest (Nettest-Menü, Spec 048): PUT von bytes an /rec/probe über die C-API (TCP), Aufbau und
-- Übertragung getrennt gemessen; Ergebnis als /rec/diag {why = "netztest_c", …}. cb(result) optional.
function Opus.netTest(bytes, cb)
  if type(opusrec) ~= "table" or not opusrec.nettest or nettest then return false, "kein_c" end
  local ok, err = opusrec.nettest(Config.server, Config.port, Config.ssl, Kern.config.probePath, Config.token or "", bytes)
  if not ok then return false, err end
  nettest = { bytes = bytes, cb = cb }
  return true
end

function Opus.pollNetTest()   -- auch aus Netztest.update (dort läuft Opus.update nicht)
  if not nettest then return end
  local st, conn, send, resp, status, err, code = opusrec.nettestResult()
  if st == "run" then return end
  local n = nettest
  nettest = nil
  local r = { why = "netztest_c", c_bytes = n.bytes, c_conn = conn, c_send = send, c_resp = resp, c_status = status }
  if st == "done" and send and send > 0 then
    r.c_kbps = math.floor(n.bytes * 8 / send + 0.5)    -- Bytes·8 / ms = kbit/s
  else
    r.c_err = tostring(err or st) .. (code and code ~= 0 and tostring(-code) or "")
  end
  report(r)
  if n.cb then n.cb(r) end
end

-- Aus playdate.update (nicht während der Aufnahme): Netztest pumpen, Berichte senden
function Opus.update()
  Opus.pollNetTest()
  local list = state.reports
  if not list or #list == 0 or Net.busy or now() < retryAt then return end
  if not (Settings and Settings.paired and Settings.paired()) then return end
  local r = list[1]
  Net.request("POST", Kern.config.diagPath, json.encode(r), function(ok, status)
    local final = status and status >= 400 and status < 500 and status ~= 408 and status ~= 429
    if ok or final then
      table.remove(state.reports, 1)
      save()
    else
      retryAt = now() + 30000   -- offline: später noch einmal
    end
  end)
end

function Opus.pending() return state.reports and #state.reports or 0 end
