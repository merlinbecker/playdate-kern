-- Kopplung am Gerät (Spec 037, Ablauf aus Spec 023):
--   1. Serveradresse per Bildschirmtastatur ([http://]host[:port], Standard https)
--   2. POST /geraet/v1/kopplung {art, name} → {kopplung, code, ablauf, intervall}
--   3. Code groß zeigen; der Nutzer bestätigt ihn auf /karten/ („Gerät anmelden → Gerät zeigt einen Code“)
--   4. POST /geraet/v1/kopplung/abholen {kopplung} alle intervall Sekunden:
--      202 offen, 200 {schluessel, geraet, name}, 410 abgelaufen → neuer Code
-- Das Geheimnis der Kopplung bleibt nur im Speicher; nach einem Neustart gibt es einen neuen Code.
local gfx <const> = playdate.graphics

Pairing = { active = false, onDone = nil }

local W <const>, H <const>, PAD <const>, HEADER <const> = 400, 240, 10, 24
local NAME <const> = "Playdate"

local p = { state = "idle" }   -- address | keyboard | start | wait | code | error
local bigCache = { text = nil, img = nil, scale = 1 }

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
  if status == 503 then return "Kartenverteiler nicht erreichbar (503)." end
  return "Fehler " .. tostring(status)
end

function Pairing.begin(askAddress)
  Pairing.active = true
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
  Net.request("POST", "/geraet/v1/kopplung", json.encode({ art = "playdate", name = NAME }), function(ok, status, body)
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
  Net.request("POST", "/geraet/v1/kopplung/abholen", json.encode({ kopplung = p.secret }), function(ok, status, body)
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

-- Systemschrift fett, als Bild skaliert (keine eigene Schrift nötig)
local function drawBig(text, cy)
  if bigCache.text ~= text then
    local font = gfx.getSystemFont(gfx.font.kVariantBold)
    local w, h = font:getTextWidth(text), font:getHeight()
    local img = gfx.image.new(w, h)
    gfx.pushContext(img)
    font:drawText(text, 0, 0)
    gfx.popContext()
    bigCache = { text = text, img = img, scale = math.max(1, math.min(3, math.floor((W - 2 * PAD) / w))) }
  end
  local img, s = bigCache.img, bigCache.scale
  local w, h = img:getSize()
  img:drawScaled(math.floor((W - w * s) / 2), math.floor(cy - h * s / 2), s)
end

local function lines(y, width, ...)
  for _, t in ipairs({ ... }) do
    if t and t ~= "" then
      local _, h = gfx.drawTextInRect(t, PAD, y, width, 80)
      y = y + math.max(h, 18) + 4
    end
  end
  return y
end

function Pairing.draw()
  gfx.clear(gfx.kColorWhite)
  gfx.fillRect(0, 0, W, HEADER)
  gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
  gfx.drawText("*Pocket Concierge koppeln*", PAD, 4)
  gfx.setImageDrawMode(gfx.kDrawModeCopy)
  local width = W - 2 * PAD
  local y = HEADER + 10
  if p.state == "keyboard" then
    width = playdate.keyboard.left() - 2 * PAD
    lines(y, width, "*Serveradresse*", playdate.keyboard.text,
      "host oder host:port (https). Im LAN: http://192.168.1.20:8000")
  elseif p.state == "address" then
    lines(y, width, "*Serveradresse eingeben*", p.message and ("_" .. p.message .. "_"),
      "Adresse deines Pocket Concierge, z. B. host:8443 (https) oder im LAN http://192.168.1.20:8000.",
      "*A*: eingeben")
  elseif p.state == "start" or p.state == "wait" then
    lines(y, width, "Verbinde mit " .. Settings.formatAddress() .. " …")
  elseif p.state == "code" then
    lines(y, width, "Auf /karten/: *Gerät anmelden > Gerät zeigt einen Code*")
    local c = p.code
    if #c == 8 then c = c:sub(1, 4) .. "-" .. c:sub(5) end
    drawBig(c, 118)
    local left = math.max(0, math.floor((p.expiresAt - now()) / 1000))
    lines(170, width, string.format("gültig noch %d:%02d · %s", left // 60, left % 60, Settings.formatAddress()),
      p.message)
  elseif p.state == "error" then
    lines(y, width, "*Kopplung fehlgeschlagen*", p.message,
      "*A*: erneut versuchen · Menü: Server ändern")
  end
end
