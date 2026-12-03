-- Minimaler HTTP-Wrapper: genau eine Anfrage gleichzeitig, Antwort per Callback.
-- API nach Inside Playdate (SDK 3.x, playdate.network): http.new fragt beim ersten Zugriff je
-- Server nach der Erlaubnis (das Spiel pausiert dabei, deshalb nur aus playdate.update, nie aus
-- einem Callback); abgelehnt → nil und Fehlertext. Adresse und Schlüssel aus Config (settings.lua, Spec 037).
--
-- Spec 047: Keep-alive. Eine Verbindung je Server wird für aufeinanderfolgende Anfragen
-- wiederverwendet (setKeepAlive(true), kein close() nach Erfolg), damit nicht jede Anfrage einen
-- neuen TCP- und TLS-Aufbau braucht. Verworfen (close, nächste Anfrage baut neu auf) wird sie
-- bei jedem Fehler, wenn der Server sie schließt, bei anderer Adresse (Neu koppeln, Server ändern)
-- und nach IDLE_MS ohne Anfrage.

Net = { busy = false, enabled = false, lastError = nil, unauthorized = false, opened = 0 }

local REASON <const> = "Karten abholen, Sprachaufträge senden und das Gerät koppeln"
local IDLE_MS <const> = 20000      -- länger unbenutzt: lieber neu aufbauen als auf eine tote Verbindung senden
local WATCHDOG_MS <const> = 60000  -- kommt gar kein Callback, Anfrage als gescheitert abschließen

local cached = nil    -- { conn, key, lastUsed }
local current = nil   -- laufende Anfrage { finish, started }

local function now() return playdate.getCurrentTimeMilliseconds() end

local function serverKey()
  return tostring(Config.server) .. "|" .. tostring(Config.port) .. "|" .. tostring(Config.ssl)
end

function Net.init()
  playdate.network.setEnabled(true, function(err)
    Net.enabled = (err == nil)
    Net.lastError = err
  end)
end

-- Gemerkte Verbindung schließen; die nächste Anfrage baut eine neue auf
function Net.drop()
  local c = cached
  cached = nil
  if c then pcall(c.conn.close, c.conn) end
end

-- Antwortkopf ohne Rücksicht auf Groß- und Kleinschreibung (getResponseHeaders, SDK 3.x)
function Net.header(headers, name)
  if type(headers) ~= "table" then return nil end
  local want = name:lower()
  for k, v in pairs(headers) do
    if type(k) == "string" and k:lower() == want then return v end
  end
  return nil
end

-- Verbindung für Config.server: gemerkte wiederverwenden, sonst neu (nil, Fehler)
local function connection()
  local key, t = serverKey(), now()
  if cached and (cached.key ~= key or t - cached.lastUsed > IDLE_MS) then Net.drop() end
  if cached then return cached.conn end
  local conn, err = playdate.network.http.new(Config.server, Config.port, Config.ssl, REASON)
  if not conn then return nil, err end
  Net.opened = Net.opened + 1
  if conn.setConnectTimeout then conn:setConnectTimeout(10) end
  if conn.setKeepAlive then conn:setKeepAlive(true) end
  cached = { conn = conn, key = key, lastUsed = t }
  -- Schließt der Server die Verbindung zwischen zwei Anfragen, nur vergessen
  conn:setConnectionClosedCallback(function()
    if cached and cached.conn == conn then cached = nil end
  end)
  return conn
end

-- cb(ok, status, body, headers); status 0 = keine Verbindung (lastError sagt warum).
-- extra: zusätzliche Kopfzeilen, z. B. {["X-PDC-Format"] = "tiles-1"} (Spec 042)
function Net.request(method, path, body, cb, extra)
  if Net.busy then return false end
  if not Config.server then
    Net.lastError = "keine Serveradresse"
    cb(false, 0, nil)
    return true
  end
  local conn, err = connection()
  if not conn then
    Net.lastError = err or "Netzwerk nicht erlaubt"
    cb(false, 0, nil)
    return true
  end
  Net.busy = true
  local headers = {}
  if Config.token then headers["X-Token"] = Config.token end
  for k, v in pairs(extra or {}) do headers[k] = v end
  local req = { started = now(), conn = conn }
  current = req
  local function finish(ok)
    if current ~= req then return end   -- schon abgeschlossen (z. B. Wächter) oder Callback einer älteren Anfrage
    current = nil
    local status = conn:getResponseStatus() or 0
    local n = conn:getBytesAvailable() or 0
    local data = n > 0 and conn:read(n) or ""
    local rh = conn.getResponseHeaders and conn:getResponseHeaders() or nil
    if status == 0 then Net.lastError = conn:getError() or "keine Verbindung" end
    if ok and status > 0 and cached and cached.conn == conn then
      cached.lastUsed = now()            -- Verbindung bleibt offen für die nächste Anfrage
    elseif cached and cached.conn == conn then
      Net.drop()
    end
    Net.busy = false
    if status == 401 and Config.token then Net.unauthorized = true end
    if status >= 200 and status < 300 then Net.unauthorized = false end
    cb(ok and status >= 200 and status < 300, status, data, rh)
  end
  req.fail = function(msg)
    if current ~= req then return end
    current = nil
    Net.lastError = msg
    if cached and cached.conn == conn then Net.drop() end
    Net.busy = false
    cb(false, 0, nil)
  end
  conn:setRequestCompleteCallback(function() finish(true) end)
  conn:setConnectionClosedCallback(function()
    if cached and cached.conn == conn then cached = nil end
    finish(false)
  end)
  local ok, e
  if method == "GET" then
    ok, e = conn:get(path, headers)
  elseif method == "POST" then
    ok, e = conn:post(path, headers, body or "")
  else
    ok, e = conn:query(method, path, headers, body or "")
  end
  if not ok then req.fail(e) end
  return true
end

-- Fortschritt der laufenden Anfrage aus http:getProgress (gelesen, gesamt) und der Status.
-- Laut SDK-Doku zählt getProgress nur die Antwort des Servers („bytes already read … total bytes the
-- server plans to send“); ob es während des Sendens etwas über den Upload sagt, prüft erst die Hardware.
function Net.progress()
  local c = current and current.conn
  if not c or not c.getProgress then return nil end
  local ok, read, total = pcall(c.getProgress, c)
  if not ok then return nil end
  return read, total, c:getResponseStatus()
end

-- Jeden Frame: bleibt eine Anfrage ohne jeden Callback hängen, gilt sie als gescheitert
function Net.update()
  if current and now() - current.started > WATCHDOG_MS then current.fail("Zeitüberschreitung") end
end
