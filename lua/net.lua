-- Minimaler HTTP-Wrapper: genau eine Anfrage gleichzeitig, Antwort per Callback.
-- API nach Inside Playdate (SDK 3.x, playdate.network): http.new fragt beim ersten Zugriff je
-- Server nach der Erlaubnis (das Spiel pausiert dabei, deshalb nur aus playdate.update, nie aus
-- einem Callback); abgelehnt → nil und Fehlertext. Adresse und Schlüssel aus Config (settings.lua, Spec 037).
-- Spec 053: Grund der Erlaubnis (Kern.config.netReason) und Pfad des Vorwärmens (probePath) aus kern.lua.
--
-- Spec 047: Keep-alive. Eine Verbindung je Server wird für aufeinanderfolgende Anfragen
-- wiederverwendet (setKeepAlive(true), kein close() nach Erfolg), damit nicht jede Anfrage einen
-- neuen TCP- und TLS-Aufbau braucht. Verworfen (close, nächste Anfrage baut neu auf) wird sie
-- bei jedem Fehler, wenn der Server sie schließt, bei anderer Adresse (Neu koppeln, Server ändern)
-- und nach IDLE_MS ohne Anfrage.
--
-- Spec 048: Lesezeit. Laut Inside Playdate wartet http:read() höchstens die Lesezeit auf Daten
-- (setReadTimeout, in der Lua-API in Sekunden, Vorgabe EINE Sekunde), und der Abschluss-Callback kommt,
-- „when all data has arrived or the request times out“. Braucht der Server nach dem Körper länger als
-- 1 s für die Antwort (Upload von 265 KB über das WLAN-Modul), endete die Anfrage mit Status 0: „offline“,
-- Verbindung weg, neuer TLS-Aufbau, Chunk noch einmal. Deshalb setzt die App READ_TIMEOUT_S = 30 s.
-- Ob die Lesezeit genau diesen Abbruch steuert, sagt die Doku nicht ausdrücklich: Hardware-Probe.
-- Gelesen wird nur, was getBytesAvailable meldet (read wartet dann nicht); ein setRequestCallback
-- sammelt Daten schon während der Antwort, damit große Antworten (Netztest 64 KB) nicht am
-- Lesepuffer hängen.
-- Funkmodul: Nach 30 s ohne Verkehr schaltet das SDK das WLAN ab, der neue Aufbau kann über 10 s dauern
-- (playdate.network.setEnabled). Net.wake() schaltet es vor einem neuen Versuch wieder an.
-- Gehaltene Verbindung (Nachtrag): Alle offenen Aufnahmen gehen nacheinander über dieselbe Verbindung.
-- Nach dem Leeren des Puffers bleibt sie bis zu HOLD_MS (60 s) offen (Net.hold), sonst IDLE_MS (20 s);
-- danach schließt Net.update sie aktiv (Akku). Vorwärmen: Während der Aufnahme (und dem Herunterrechnen)
-- baut Net.keepWarm() die Verbindung mit GET <probePath>?n=0 auf und wiederholt das alle WARM_MS (20 s),
-- damit das WLAN nicht nach 30 s abschaltet und die Frontdoor (keepalive_timeout 90 s für /rec) sie hält.
-- Nie während eines Uploads: Net hat einen Platz, und gepingt wird nur, wenn er frei ist.
--
-- Spec 002 (Empfang großer Antworten): Am Gerät kam bei einer Antwort von 12,6 KB (Server: 200, ganz gesendet)
-- nie der Abschluss-Callback; nach 60 s brach der Wächter ab („Zeitüberschreitung“). Bis dahin war keine
-- Antwort über ~10 KB je am Gerät angekommen. Deshalb verlässt sich Net nicht mehr allein auf die Callbacks:
--   * Net.update liest jeden Frame, was getBytesAvailable meldet (nicht nur im Request-Callback).
--   * Ist die Länge bekannt (Content-Length bzw. getProgress) und ganz da, gilt die Anfrage nach FINISH_GRACE_MS
--     ohne Abschluss-Callback als fertig (Net.early zählt das, die Diagnose zeigt es). Die Verbindung wird
--     dann verworfen: Ein verspäteter Callback des SDK träfe sonst die nächste Anfrage auf derselben Verbindung.
--   * Der Wächter zählt ab dem letzten empfangenen Stück (STALL_MS), nicht ab dem Start: Große Antworten
--     dürfen dauern, solange Daten fließen. Obergrenze je Anfrage MAX_MS.
--   * Net.info() beschreibt die laufende bzw. letzte Anfrage (Pfad, Phase, Bytes empfangen/erwartet, Status,
--     Dauer, Fehler) für Anzeige und Diagnose. Phasen: verbinden, kopf, body, fertig, fehler; at: die Phase,
--     in der eine abgeschlossene Anfrage endete (wo sie hing).

Net = { busy = false, enabled = false, lastError = nil, unauthorized = false, opened = 0 }

local IDLE_MS <const> = 20000      -- länger unbenutzt: lieber neu aufbauen als auf eine tote Verbindung senden
local WATCHDOG_MS <const> = 60000  -- so lange ohne neues Byte (und ohne Callback): gescheitert (Spec 002: ab letztem Stück)
local MAX_MS <const> = 600000      -- Obergrenze je Anfrage, auch wenn noch tröpfelnd Daten kommen
local FINISH_GRACE_MS <const> = 1000  -- alles da, aber kein Abschluss-Callback: so lange warten, dann selbst abschließen
local READ_TIMEOUT_S <const> = 30  -- Lua-API: Sekunden (C-API: ms); SDK-Vorgabe 1 s
local WAKE_MS <const> = 5000       -- setEnabled(true) höchstens so oft
local HOLD_MS <const> = 60000      -- nach dem Leeren des Puffers so lange offen halten
local WARM_MS <const> = 20000      -- beim Vorwärmen so oft eine kleine Anfrage
Net.IDLE_MS, Net.HOLD_MS, Net.WARM_MS = IDLE_MS, HOLD_MS, WARM_MS
Net.WATCHDOG_MS, Net.MAX_MS, Net.FINISH_GRACE_MS = WATCHDOG_MS, MAX_MS, FINISH_GRACE_MS
Net.early = 0         -- Anfragen, die ohne Abschluss-Callback über die Länge abgeschlossen wurden
Net.last = nil        -- Zustand der letzten abgeschlossenen Anfrage (siehe Net.info)
Net.holdUntil = 0
Net.READ_TIMEOUT_S = READ_TIMEOUT_S

-- Grund bei der Netzwerk-Erlaubnis (auch für nettcp.lua)
function Net.reason() return Kern.config.netReason end

local cached = nil    -- { conn, key, lastUsed }
local current = nil   -- laufende Anfrage { finish, started }

local function now() return playdate.getCurrentTimeMilliseconds() end

local function serverKey()
  return tostring(Config.server) .. "|" .. tostring(Config.port) .. "|" .. tostring(Config.ssl)
end

function Net.init()
  Net.wokeAt = now()
  playdate.network.setEnabled(true, function(err)
    Net.enabled = (err == nil)
    Net.lastError = err
  end)
end

-- Spec 048: WLAN vor einem neuen Versuch wieder einschalten (nach 30 s Leerlauf schaltet das SDK es ab).
-- Höchstens alle WAKE_MS; true, wenn setEnabled aufgerufen wurde.
function Net.wake()
  if not (playdate.network and playdate.network.setEnabled) then return false end
  local t = now()
  if Net.wokeAt and t - Net.wokeAt < WAKE_MS then return false end
  Net.wokeAt = t
  playdate.network.setEnabled(true, function(err)
    Net.enabled = (err == nil)
    if err then Net.lastError = err end
  end)
  return true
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
  if cached and (cached.key ~= key or Net.stale(t)) then Net.drop() end
  if cached then return cached.conn end
  local conn, err = playdate.network.http.new(Config.server, Config.port, Config.ssl, Net.reason())
  if not conn then return nil, err end
  Net.opened = Net.opened + 1
  if conn.setConnectTimeout then conn:setConnectTimeout(10) end
  if conn.setReadTimeout then conn:setReadTimeout(READ_TIMEOUT_S) end   -- Spec 048: statt 1 s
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
  local req = { started = now(), conn = conn, parts = {}, path = path, method = method, got = 0,
                lastData = now(), phase = "verbinden", status = 0, want = nil, fullAt = nil, err = nil }
  current = req
  -- Erwartete Länge: Content-Length, sonst getProgress (gesamt), sonst nil
  local function expected()
    if req.want then return req.want end
    local rh = conn.getResponseHeaders and conn:getResponseHeaders() or nil
    local cl = tonumber(Net.header(rh, "Content-Length") or "")
    if not cl and conn.getProgress then
      local ok, _, total = pcall(conn.getProgress, conn)
      if ok and tonumber(total) and total > 0 then cl = total end
    end
    req.want = cl
    return cl
  end
  -- Alles lesen, was schon da ist (read wartet nur, wenn weniger da ist als verlangt)
  local function drain()
    local n, rounds = conn:getBytesAvailable() or 0, 0
    while n > 0 and rounds < 64 do   -- Grenze gegen eine Zählung, die nicht sinkt
      local d = conn:read(n)
      if not d or #d == 0 then break end
      req.parts[#req.parts + 1] = d
      req.got = req.got + #d
      req.lastData = now()
      n, rounds = conn:getBytesAvailable() or 0, rounds + 1
    end
    local st = conn:getResponseStatus() or 0
    if st > 0 then
      req.status = st
      if req.phase == "verbinden" then req.phase = "kopf" end
      if req.got > 0 then req.phase = "body" end
      expected()
    end
  end
  req.drain = drain
  local function snapshot(phase, err)
    req.at = req.phase                   -- Phase, in der die Anfrage endete (verbinden, kopf, body)
    req.phase, req.err = phase, err
    req.ms = now() - req.started
    Net.last = Net.info(req)
  end
  local function finish(ok, early)
    if current ~= req then return end   -- schon abgeschlossen (z. B. Wächter) oder Callback einer älteren Anfrage
    current = nil
    drain()
    local status = conn:getResponseStatus() or 0
    if status == 0 and early then status = req.status end
    local data = table.concat(req.parts)
    req.parts = nil
    local rh = conn.getResponseHeaders and conn:getResponseHeaders() or nil
    if status == 0 then Net.lastError = conn:getError() or "keine Verbindung" end
    if early then Net.early = Net.early + 1 end
    req.early = early
    snapshot((ok and status > 0) and "fertig" or "fehler", status == 0 and Net.lastError or nil)
    if ok and status > 0 and not early and cached and cached.conn == conn then
      cached.lastUsed = now()            -- Verbindung bleibt offen für die nächste Anfrage
    elseif cached and cached.conn == conn then
      Net.drop()
    end
    Net.busy = false
    if status == 401 and Config.token then Net.unauthorized = true end
    if status >= 200 and status < 300 then Net.unauthorized = false end
    cb(ok and status >= 200 and status < 300, status, data, rh)
  end
  req.finish = finish
  req.fail = function(msg)
    if current ~= req then return end
    current = nil
    Net.lastError = msg
    snapshot("fehler", msg)
    req.parts = nil
    if cached and cached.conn == conn then Net.drop() end
    Net.busy = false
    cb(false, 0, nil)
  end
  conn:setRequestCompleteCallback(function() finish(true) end)
  if conn.setRequestCallback then
    conn:setRequestCallback(function() if current == req then drain() end end)
  end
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

-- Jeden Frame: Daten abholen (Spec 002: nicht nur im Callback), fertige Antworten ohne Abschluss-Callback
-- abschließen, und eine Anfrage, bei der WATCHDOG_MS lang nichts mehr ankam, als gescheitert beenden.
function Net.update()
  local req = current
  if req then
    local t = now()
    if req.drain then req.drain() end
    if current == req then
      local want = req.want
      if req.status > 0 and want and req.got >= want then
        req.fullAt = req.fullAt or t
        if t - req.fullAt >= FINISH_GRACE_MS then req.finish(true, true) end
      elseif t - (req.lastData or req.started) > WATCHDOG_MS then
        req.fail("Zeitüberschreitung")
      elseif t - req.started > MAX_MS then
        req.fail("Zeitüberschreitung (gesamt)")
      end
    end
  end
  -- Leerlauf: gemerkte Verbindung aktiv schließen (Akku), nicht erst bei der nächsten Anfrage
  if not current and cached and Net.stale(now()) then Net.drop() end
end

-- Zustand einer Anfrage für Anzeige und Diagnose (ohne Argument: die laufende, sonst die letzte):
-- { path, method, phase, at, got, want, status, ms, err, early }; at: Phase beim Ende (nur abgeschlossene)
function Net.info(req)
  req = req or current
  if not req then return Net.last end
  return { path = req.path, method = req.method, phase = req.phase, at = req.at, got = req.got, want = req.want,
           status = req.status, ms = req.ms or (now() - req.started), err = req.err, early = req.early or false }
end

-- Ist die gemerkte Verbindung zu lange unbenutzt? (IDLE_MS, nach Net.hold bis HOLD_MS)
function Net.stale(t)
  if not cached then return false end
  local idle = t - cached.lastUsed
  if t < Net.holdUntil then return idle > HOLD_MS end
  return idle > IDLE_MS
end

-- Verbindung nach dem Leeren des Puffers länger halten (bis HOLD_MS Leerlauf)
function Net.hold()
  Net.holdUntil = now() + HOLD_MS
  if cached then cached.lastUsed = now() end
end

function Net.connected() return cached ~= nil end

-- Vorwärmen (aus playdate.update, während der Aufnahme): Verbindung aufbauen bzw. alle WARM_MS mit einer
-- leeren Anfrage warm halten. true, wenn eine Anfrage gestartet wurde.
function Net.keepWarm()
  if Net.busy or not Config.server or not Config.token then return false end
  local t = now()
  if cached and cached.key == serverKey() and t - cached.lastUsed < WARM_MS then return false end
  if Net.warmAt and t - Net.warmAt < WARM_MS then return false end   -- auch gescheiterte nicht öfter
  Net.warmAt = t
  return Net.request("GET", Kern.config.probePath .. "?n=0", nil, function() end)
end
