-- Spec 048: HTTP/1.1 über die TCP-API des SDK (playdate.network.tcp), nur für den Upload einer Aufnahme
-- und den Netztest. Vorteil gegenüber playdate.network.http: echter Fortschritt beim Senden. Die App
-- schreibt den Körper in Blöcken zu BLOCK Bytes und sieht mit getSentBytesPending(), wie viel davon
-- das WLAN-Modul noch nicht verschickt hat; gesendet = geschrieben − ausstehend.
--
-- Ablauf (eine Anfrage gleichzeitig, teilt sich Net.busy mit net.lua):
--   tcp.new(server, port, usessl, reason) → open(cb) → Kopf schreiben → Körper in Blöcken (nur wenn
--   höchstens AHEAD Bytes ausstehen) → warten, bis nichts mehr aussteht → Antwort lesen (Statuszeile,
--   Kopfzeilen, Content-Length bzw. bis der Server schließt; „Connection: close“) → close.
--   Ergebnis wie Net.request: cb(ok, status, body, headers, info) mit info = {stage, conn_ms, send_ms}.
--   stage = "open" heißt: Verbindung oder TLS kam nicht zustande (dann nimmt die Outbox HTTP).
--
-- Unsicher (Hardware-Probe mit dem Netztest): TLS über die TCP-API beschreibt Inside Playdate nur mit dem
-- Parameter usessl von tcp.new; ob Zertifikatsprüfung und SNI wie bei http laufen, ob write() blockiert
-- und ob getSentBytesPending wirklich den Funkpuffer meint, ist nicht dokumentiert.
-- Gelesen wird nur, was getBytesAvailable meldet (read wartet sonst bis zur Lesezeit).

NetTcp = { lastError = nil }

local BLOCK <const> = 4096          -- so viel je write()
local AHEAD <const> = 8192          -- höchstens so viel geschrieben, aber noch nicht gesendet
local RESPONSE_MS <const> = 30000   -- so lange auf die Antwort warten, nachdem alles gesendet ist
local WATCHDOG_MS <const> = 120000  -- Anfrage insgesamt
local READ_MAX <const> = 65536      -- tcp:read liefert höchstens 64 KB je Aufruf

local cur = nil

local function now() return playdate.getCurrentTimeMilliseconds() end

-- Anfragekopf als Text (auch für Tests)
function NetTcp.head(method, path, n)
  local default = Config.ssl and 443 or 80
  local host = Config.server .. ((Config.port and Config.port ~= default) and (":" .. Config.port) or "")
  local lines = {
    method .. " " .. path .. " HTTP/1.1",
    "Host: " .. host,
    "User-Agent: " .. Kern.config.userAgent,
    "Content-Type: application/octet-stream",
    "Content-Length: " .. n,
    "Connection: close",
  }
  if Config.token then table.insert(lines, 3, "X-Token: " .. Config.token) end
  return table.concat(lines, "\r\n") .. "\r\n\r\n"
end

-- Antwort zerlegen: status, headers (Kleinbuchstaben), body, vollständig?
function NetTcp.parse(raw, closed)
  local sep = raw:find("\r\n\r\n", 1, true)
  if not sep then return nil end
  local head, body = raw:sub(1, sep - 1), raw:sub(sep + 4)
  local status = tonumber(head:match("^HTTP/%d%.%d (%d%d%d)")) or 0
  local headers = {}
  for line in head:gmatch("[^\r\n]+") do
    local k, v = line:match("^([^:]+):%s*(.-)%s*$")
    if k then headers[k:lower()] = v end
  end
  local len = tonumber(headers["content-length"] or "")
  local complete = closed or (len ~= nil and #body >= len)
  if len and #body > len then body = body:sub(1, len) end
  return status, headers, body, complete
end

local function finish(r, ok, status, body, headers)
  if cur ~= r then return end
  cur = nil
  pcall(r.conn.close, r.conn)
  Net.busy = false
  local info = { stage = r.stage, conn_ms = r.openedAt and (r.openedAt - r.started) or nil,
                 send_ms = r.sentAt and r.openedAt and (r.sentAt - r.openedAt) or nil }
  if not ok then NetTcp.lastError = r.err end
  if status == 401 and Config.token then Net.unauthorized = true end
  if status >= 200 and status < 300 then Net.unauthorized = false end
  r.cb(ok and status >= 200 and status < 300, status, body, headers, info)
end

local function fail(r, err)
  r.err = err or r.err or "tcp"
  finish(r, false, 0, nil, nil)
end

-- Anfrage starten; false, wenn schon eine läuft (wie Net.request)
function NetTcp.request(method, path, body, cb)
  if Net.busy then return false end
  body = body or ""
  local r = { cb = cb, started = now(), stage = "open", body = body, head = NetTcp.head(method, path, #body),
              written = 0, raw = {} }
  local tcp = playdate.network.tcp
  local conn, err = nil, nil
  if Config.server and tcp and tcp.new then conn, err = tcp.new(Config.server, Config.port, Config.ssl, Net.reason()) end
  if not conn then
    NetTcp.lastError = err or "tcp nicht verfügbar"
    cb(false, 0, nil, nil, { stage = "open" })
    return true
  end
  r.conn = conn
  cur = r
  Net.busy = true
  if conn.setConnectTimeout then conn:setConnectTimeout(10) end
  conn:setConnectionClosedCallback(function()
    if cur ~= r then return end
    r.closed = true
    if r.stage ~= "wait" then fail(r, "Verbindung zu") end
  end)
  conn:open(function(ok, e)
    if cur ~= r then return end
    if not ok then return fail(r, e or "open") end
    r.openedAt = now()
    r.stage = "send"
    local wok, werr = conn:write(r.head)
    if not wok then return fail(r, werr or "write") end
  end)
  return true
end

-- Gesendete Bytes des Körpers (geschrieben minus ausstehend, ohne den Kopf)
local function sentBody(r)
  local pending = (r.conn.getSentBytesPending and r.conn:getSentBytesPending()) or 0
  return math.max(0, math.min(#r.body, r.written - pending))
end

-- Fortschritt 0..1 der laufenden Anfrage beim Senden, gesendete und gesamte Bytes; sonst nil
function NetTcp.progress()
  local r = cur
  if not r or r.stage == "open" then return nil end
  if #r.body == 0 then return 1, 0, 0 end
  if r.stage == "wait" then return 1, #r.body, #r.body end
  local s = sentBody(r)
  return s / #r.body, s, #r.body
end

function NetTcp.active() return cur ~= nil end

-- Jeden Frame: Körper nachschieben, Antwort lesen, Zeiten prüfen
function NetTcp.update()
  local r = cur
  if not r then return end
  local t = now()
  if t - r.started > WATCHDOG_MS then return fail(r, "Zeitüberschreitung") end
  local c = r.conn
  if r.stage == "send" then
    local pending = (c.getSentBytesPending and c:getSentBytesPending()) or 0
    while r.written < #r.body and pending <= AHEAD do
      local piece = r.body:sub(r.written + 1, r.written + BLOCK)
      local ok, e = c:write(piece)
      if not ok then return fail(r, e or "write") end
      r.written = r.written + #piece
      pending = pending + #piece
      if c.getSentBytesPending then pending = c:getSentBytesPending() end
    end
    if r.written >= #r.body and pending == 0 then
      r.stage, r.sentAt = "wait", t
    end
    return
  end
  if r.stage == "wait" then
    local n, rounds = c:getBytesAvailable() or 0, 0
    while n > 0 and rounds < 64 do
      local d = c:read(math.min(n, READ_MAX))
      if not d or #d == 0 then break end
      r.raw[#r.raw + 1] = d
      r.lastRead = t
      n, rounds = c:getBytesAvailable() or 0, rounds + 1
    end
    local status, headers, body, complete = NetTcp.parse(table.concat(r.raw), r.closed)
    if status and complete then return finish(r, true, status, body, headers) end
    if r.closed then return fail(r, "Antwort unvollständig") end
    if t - (r.lastRead or r.sentAt) > RESPONSE_MS then return fail(r, "keine Antwort") end
  end
end
