-- Kopplung am Gerät (Spec 037, Ablauf aus Spec 023):
--   1. Serveradresse per Bildschirmtastatur ([http://]host[:port], Standard https)
--   2. POST /geraet/v1/kopplung {art, name} → {kopplung, code, ablauf, intervall}
--   3. Code groß zeigen; der Nutzer bestätigt ihn auf /karten/ („Gerät anmelden → Gerät zeigt einen Code“)
--   4. POST /geraet/v1/kopplung/abholen {kopplung} alle intervall Sekunden:
--      202 offen, 200 {schluessel, geraet, name}, 410 abgelaufen → neuer Code
-- Das Geheimnis der Kopplung bleibt nur im Speicher; nach einem Neustart gibt es einen neuen Code.
-- Spec 053: Pfade (pairPath, pairPollPath), Art und Name des Geräts, Texte und das Zeichnen
-- (drawScreen) kommen aus kern.lua; die Pfade oben sind die Vorgaben.
Pairing = { active = false, onDone = nil }

local p = { state = "idle" }   -- address | keyboard | start | wait | code | error

local function now() return playdate.getCurrentTimeMilliseconds() end

local function decode(body)
  local ok, res = pcall(json.decode, body or "")
  return ok and type(res) == "table" and res or nil
end

local function fail(msg)
  p.state, p.message, p.secret, p.code = "error", msg, nil, nil
end

-- Fehlertext je Status; 404 heißt meist: Kopplung von außen nicht freigeschaltet (Schalter am Server)
local function reason(status)
  if status == 0 then return "Keine Verbindung: " .. tostring(Net.lastError or "unbekannt") end
  if status == 404 then return "Server kennt die Kopplung nicht (404). Von außen: Geräte-API freischalten." end
  if status == 429 then return "Zu viele Kopplungen (429). Später erneut versuchen." end
  if status == 503 then return Kern.config.pairUnavailableHint end
  return "Fehler " .. tostring(status)
end

function Pairing.begin(askAddress)
  Pairing.active = true
  Pairing.invalidate()
  if playdate.keyboard.isVisible() then playdate.keyboard.hide() end
  p = { state = (askAddress or not Settings.hasServer()) and "address" or "start" }
end

local function openKeyboard()
  p.state = "keyboard"
  local mine = p
  playdate.keyboard.keyboardWillHideCallback = function(ok)
    if p ~= mine then return end
    if not ok then p.state = "address"; return end
    local addr, err = Settings.parseAddress(playdate.keyboard.text)
    if not addr then
      p.state, p.message, p.lastText = "address", err, playdate.keyboard.text
      return
    end
    Settings.setServer(addr)
    p.state, p.message = "start", nil
  end
  playdate.keyboard.show(p.lastText or Settings.formatAddress())
end

-- A: Adresse eingeben bzw. nach einem Fehler erneut versuchen
function Pairing.onA()
  if p.state == "address" then
    openKeyboard()
  elseif p.state == "error" then
    p.state = Settings.hasServer() and "start" or "address"
    p.message = nil
  end
end

local function startPairing()
  p.state = "wait"
  local mine = p
  local c = Kern.config
  Net.request("POST", c.pairPath, json.encode({ art = c.pairArt, name = c.pairName }), function(ok, status, body)
    if p ~= mine then return end                  -- inzwischen neu begonnen (Menü)
    local res = ok and decode(body) or nil
    if not res or type(res.kopplung) ~= "string" or type(res.code) ~= "string" then
      return fail(ok and "Antwort des Servers unverständlich" or reason(status))
    end
    p.secret, p.code = res.kopplung, res.code
    p.interval = math.max(2, tonumber(res.intervall) or 5)
    p.expiresAt = now() + (tonumber(res.ablauf) or 600) * 1000
    p.nextPoll = now() + p.interval * 1000
    p.message = nil
    p.state = "code"
  end)
end

local function poll()
  p.nextPoll = now() + p.interval * 1000
  p.polling = true
  local mine = p
  Net.request("POST", Kern.config.pairPollPath, json.encode({ kopplung = p.secret }), function(ok, status, body)
    mine.polling = false
    if p ~= mine or p.state ~= "code" then return end   -- inzwischen neu begonnen (Menü)
    if status == 202 then p.message = nil; return end
    if status == 410 then p.state = "start"; return end
    if ok and status == 200 then
      local res = decode(body)
      if res and type(res.schluessel) == "string" and res.schluessel ~= "" then
        Settings.setKey(res.schluessel, res.geraet, res.name)
        p = { state = "idle" }
        Pairing.active = false
        if Pairing.onDone then Pairing.onDone() end
        return
      end
      return fail("Antwort des Servers unverständlich")
    end
    p.message = reason(status) .. " · neuer Versuch …"   -- Code bleibt gültig, weiter abfragen
  end)
end

function Pairing.update()
  if Net.busy then return end
  if p.state == "start" then
    startPairing()
  elseif p.state == "code" and not p.polling then
    if now() >= p.expiresAt then p.state = "start"
    elseif now() >= p.nextPoll then poll() end
  end
end

-- Bildschirm als Textblöcke {title, cols, blocks = {{s, bold} | {big}}}; gezeichnet von der App über
-- Kern.config.drawScreen(spec) (in Pocket Concierge: Tiles.screen, ohne Tilemap der alte Renderer).
-- Neu gezeichnet wird nur, wenn sich etwas ändert.
local lastKey = nil

local function spec()
  local c = Kern.config
  local blocks, cols = {}, nil
  local function add(s, bold) if s and s ~= "" then blocks[#blocks + 1] = { s = s, bold = bold } end end
  if p.state == "keyboard" then
    cols = math.floor(playdate.keyboard.left() / 8) - 2
    add("Serveradresse", true)
    add(playdate.keyboard.text)
    add(c.pairKeyboardHint)
  elseif p.state == "address" then
    add("Serveradresse eingeben", true)
    add(p.message)
    add(c.pairAddressHint or ("Adresse des Servers für " .. c.appName .. ", z. B. host:8443 (https) oder im LAN http://192.168.1.20:8000."))
    add("A: eingeben", true)
  elseif p.state == "start" or p.state == "wait" then
    add("Verbinde mit " .. Settings.formatAddress() .. " …")
  elseif p.state == "code" then
    add(c.pairConfirmHint, true)
    local code = p.code
    if #code == 8 then code = code:sub(1, 4) .. "-" .. code:sub(5) end
    blocks[#blocks + 1] = { big = code }
    local left = math.max(0, math.floor((p.expiresAt - now()) / 1000))
    add(string.format("gültig noch %d:%02d · %s", left // 60, left % 60, Settings.formatAddress()))
    add(p.message)
  elseif p.state == "error" then
    add("Kopplung fehlgeschlagen", true)
    add(p.message)
    add("A: erneut versuchen · Menü: Server ändern")
  end
  return { title = c.pairTitle or (c.appName .. " koppeln"), cols = cols, blocks = blocks }
end

function Pairing.spec() return spec() end

function Pairing.draw()
  local sp = spec()
  local parts = { sp.cols or "" }
  for _, b in ipairs(sp.blocks) do parts[#parts + 1] = (b.big and "!" or (b.bold and "*" or "")) .. (b.big or b.s) end
  local key = table.concat(parts, "\n")
  if key == lastKey and not playdate.keyboard.isVisible() then return end
  lastKey = key
  if Kern.config.drawScreen then Kern.config.drawScreen(sp) end
end

-- Nach dem Verlassen der Kopplung beim nächsten Mal sicher neu zeichnen
function Pairing.invalidate() lastKey = nil end
