-- Einstellungen des Geräts (Spec 037): Serveradresse und Geräteschlüssel liegen nur im
-- Spielspeicher (playdate.datastore Kern.config.settingsStore, Vorgabe "settings"), nie im Build. Eine optionale config.pdz
-- (aus config.lua, nur für Entwickler) überschreibt die Werte; fehlt sie, bricht nichts.

-- Vorgaben; Adresse und Schlüssel kommen erst am Gerät dazu.
Config = {
  server = nil, port = nil, ssl = true, token = nil, device = nil, name = nil,
  pollSeconds = 5,         -- Abstand der Inbox-Abfragen
  maxRecordSeconds = 30,   -- PCM-Rückfall (Puffer ganz im Speicher)
  opusMaxSeconds = 120,    -- Spec 049: Opus-Aufnahme bis 2 Minuten, Ton nach jeder Minute
  opusBitrate = 12000,     -- Wideband 16 kHz, 12 kbit/s
  opusNarrowband = false,  -- true: Narrowband mit opusBitrateNarrow (Schalter nur über config.lua)
  opusBitrateNarrow = 8000,
  opusComplexity = 1,      -- 0..2 auf dem Gerät messen (opusrec.status: µs je Rahmen)
  step = 5,                -- Downsampling: je 5 Samples gemittelt (44,1 kHz -> 8,8 kHz, Spec 047)
  signed = false,          -- true, falls das WAV des Playdate signed 8 Bit liefert
  uploadTcp = false,       -- Spec 048: Aufnahme über die TCP-API senden (echter Fortschritt), Standard HTTP
}

Settings = { overlay = false, overlayError = nil }

local stored = {}
local overlay = nil   -- Werte aus config.pdz, gehen immer vor

local function save() playdate.datastore.write(stored, Kern.config.settingsStore) end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- "[http://|https://]host[:port]" → {host, port, ssl} oder nil, Fehlertext.
-- Standard https auf 443; http:// nur für den POC im LAN (Standardport 80). Kein Pfad.
function Settings.parseAddress(text)
  local s = trim(tostring(text or ""))
  local ssl = true
  local lower = s:lower()
  if lower:sub(1, 7) == "http://" then
    ssl, s = false, s:sub(8)
  elseif lower:sub(1, 8) == "https://" then
    s = s:sub(9)
  end
  s = s:gsub("/+$", "")
  if s == "" then return nil, "Adresse fehlt" end
  if s:find("/", 1, true) then return nil, "Bitte ohne Pfad eingeben" end
  local host, port = s:match("^([%w%.%-]+):(%d+)$")
  if not host then host = s:match("^([%w%.%-]+)$") end
  if not host then return nil, "Nur Buchstaben, Ziffern, Punkt, Minus und :Port" end
  if host:find("^[%.%-]") or host:find("[%.%-]$") or host:find("..", 1, true) then
    return nil, "Hostname ungültig"
  end
  local p = port and tonumber(port) or (ssl and 443 or 80)
  if p < 1 or p > 65535 then return nil, "Port muss 1 bis 65535 sein" end
  return { host = host:lower(), port = math.floor(p), ssl = ssl }
end

-- Anzeige ohne Standardport, z. B. "https://example.invalid:8443"
function Settings.formatAddress()
  if not Config.server then return "" end
  local scheme = Config.ssl and "https://" or "http://"
  local default = Config.ssl and 443 or 80
  local port = (Config.port and Config.port ~= default) and (":" .. Config.port) or ""
  return scheme .. Config.server .. port
end

-- Entwickler-Overlay: config.pdz in eigener Umgebung ausführen, damit sie das globale
-- Config nicht ersetzt; Fehler landen nur in der Konsole.
local function loadOverlay()
  if not playdate.file.exists("config.pdz") then return nil end
  local env = setmetatable({}, { __index = _G })
  local ok, err = pcall(playdate.file.run, "config.pdz", env)
  if not ok then
    Settings.overlayError = tostring(err)
    print("config.pdz: " .. Settings.overlayError)
    return nil
  end
  local c = rawget(env, "Config")
  return type(c) == "table" and c or nil
end

local function apply()
  Config.server = stored.host
  Config.port = stored.port and math.floor(stored.port) or nil
  Config.ssl = stored.ssl ~= false
  Config.token, Config.device, Config.name = stored.token, stored.geraet, stored.name
  Config.uploadTcp = stored.uploadTcp == true
  if overlay then
    for k, v in pairs(overlay) do Config[k] = v end
  end
  if Config.server and not Config.port then Config.port = Config.ssl and 443 or 80 end
end

function Settings.load()
  stored = playdate.datastore.read(Kern.config.settingsStore) or {}
  overlay = loadOverlay()
  Settings.overlay = overlay ~= nil
  apply()
end

function Settings.hasServer() return type(Config.server) == "string" and Config.server ~= "" end

function Settings.paired() return Settings.hasServer() and type(Config.token) == "string" and Config.token ~= "" end

function Settings.setServer(addr)
  -- neuer Server: alter Schlüssel gilt nicht; der Upload-Weg (Spec 048) bleibt
  stored = { host = addr.host, port = addr.port, ssl = addr.ssl, uploadTcp = stored.uploadTcp }
  save()
  apply()
end

function Settings.setKey(key, device, name)
  stored.token, stored.geraet, stored.name = key, device, name
  save()
  apply()
end

-- Spec 048: Upload über TCP (true) oder HTTP (false), im Spielspeicher
function Settings.setUploadTcp(on)
  stored.uploadTcp = on and true or nil
  save()
  apply()
end

-- „Neu koppeln“: Schlüssel weg, Adresse bleibt
function Settings.forgetKey()
  stored.token, stored.geraet, stored.name = nil, nil, nil
  save()
  apply()
end

-- „Server ändern“: alles weg
function Settings.forgetServer()
  stored = {}
  playdate.datastore.delete(Kern.config.settingsStore)
  apply()
end
