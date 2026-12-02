-- Minimaler HTTP-Wrapper: genau eine Anfrage gleichzeitig, Antwort per Callback.
-- API nach Inside Playdate (SDK 3.x, playdate.network): http.new fragt beim ersten Zugriff je
-- Server nach der Erlaubnis (das Spiel pausiert dabei); abgelehnt → nil und Fehlertext.
-- Adresse und Schlüssel aus Config (settings.lua, Spec 037).

Net = { busy = false, enabled = false, lastError = nil, unauthorized = false }

local REASON <const> = "Karten abholen, Sprachaufträge senden und das Gerät koppeln"

function Net.init()
  playdate.network.setEnabled(true, function(err)
    Net.enabled = (err == nil)
    Net.lastError = err
  end)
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

-- cb(ok, status, body, headers); status 0 = keine Verbindung (lastError sagt warum).
-- extra: zusätzliche Kopfzeilen, z. B. {["X-PDC-Format"] = "tiles-1"} (Spec 042)
function Net.request(method, path, body, cb, extra)
  if Net.busy then return false end
  if not Config.server then
    Net.lastError = "keine Serveradresse"
    cb(false, 0, nil)
    return true
  end
  local conn, err = playdate.network.http.new(Config.server, Config.port, Config.ssl, REASON)
  if not conn then
    Net.lastError = err or "Netzwerk nicht erlaubt"
    cb(false, 0, nil)
    return true
  end
  Net.busy = true
  if conn.setConnectTimeout then conn:setConnectTimeout(10) end
  local headers = {}
  if Config.token then headers["X-Token"] = Config.token end
  for k, v in pairs(extra or {}) do headers[k] = v end
  local done = false
  local function finish(ok)
    if done then return end
    done = true
    local status = conn:getResponseStatus() or 0
    local n = conn:getBytesAvailable() or 0
    local data = n > 0 and conn:read(n) or ""
    local rh = conn.getResponseHeaders and conn:getResponseHeaders() or nil
    if status == 0 then Net.lastError = conn:getError() or "keine Verbindung" end
    conn:close()
    Net.busy = false
    if status == 401 and Config.token then Net.unauthorized = true end
    if status >= 200 and status < 300 then Net.unauthorized = false end
    cb(ok and status >= 200 and status < 300, status, data, rh)
  end
  conn:setRequestCompleteCallback(function() finish(true) end)
  conn:setConnectionClosedCallback(function() finish(false) end)
  local ok, e
  if method == "GET" then
    ok, e = conn:get(path, headers)
  elseif method == "POST" then
    ok, e = conn:post(path, headers, body or "")
  else
    ok, e = conn:query(method, path, headers, body or "")
  end
  if not ok then
    Net.lastError = e
    done = true
    conn:close()
    Net.busy = false
    cb(false, 0, nil)
  end
  return true
end
