-- Kern der Playdate-Apps (Spec 053): Konfiguration für alle Module unter kern/.
--
-- Die App lädt diese Datei zuerst (import "kern/kern") und ruft einmal Kern.setup{…} mit ihren Werten.
-- Die Module lesen Kern.config erst beim Aufruf, die Reihenfolge der Imports spielt keine Rolle.
-- Vorgaben: Endpunkte und Datastore-Namen des Servers von Pocket Concierge (Geräte-API), Texte neutral.
-- Unbekannte Schlüssel in Kern.setup sind ein Fehler, damit Tippfehler auffallen.

Kern = Kern or {}

local DEFAULTS <const> = {
  -- Texte für den Nutzer
  appName = "Playdate-App",                 -- Name in Hinweisen der Kopplung
  netReason = "Mit dem Server verbinden",   -- Grund bei der Netzwerk-Erlaubnis (http.new, tcp.new)
  micReason = "Sprache aufnehmen",          -- Grund bei der Mikrofon-Erlaubnis
  pairTitle = nil,                          -- Titel der Kopplung; nil: "<appName> koppeln"
  pairAddressHint = nil,                    -- Hinweis bei der Adresseingabe; nil: neutraler Text mit appName
  pairKeyboardHint = "host oder host:port (https). Im LAN: http://192.168.1.20:8000",
  pairConfirmHint = "Code auf dem Server bestätigen",
  pairUnavailableHint = "Dienst für die Kopplung nicht erreichbar (503).",
  userAgent = "Playdate-Kern",              -- User-Agent beim Upload über TCP
  -- Version für die Absturzmarke (Text oder Funktion); nil: version+buildNumber aus pdxinfo
  version = nil,
  -- Datastore (Dateien im Spielspeicher)
  settingsStore = "settings",
  outboxStore = "outbox",
  opusStore = "opusrec",
  -- Endpunkte
  recPath = "/rec",                         -- GET {recPath}/{id}, PUT …/chunk/{n}, POST …/done
  probePath = "/rec/probe",                 -- Vorwärmen und Netztest
  diagPath = "/rec/diag",                   -- Diagnose
  interactionPath = "/interaction",         -- Interaktionen aus dem Puffer
  pairPath = "/geraet/v1/kopplung",
  pairPollPath = "/geraet/v1/kopplung/abholen",
  pairArt = "playdate",                     -- Art des Geräts bei der Kopplung
  pairName = "Playdate",                    -- Name des Geräts bei der Kopplung
  -- Haken in die App
  drawScreen = nil,                         -- function(spec): Bildschirm der Kopplung zeichnen
  onInteractionGone = nil,                  -- function(cardId): Server meldet 410 für eine Interaktion
}

-- Schlüssel ohne Vorgabe (nil in DEFAULTS)
local OPTIONAL <const> = { pairTitle = true, pairAddressHint = true, version = true, drawScreen = true,
                           onInteractionGone = true }

function Kern.reset()
  local c = {}
  for k, v in pairs(DEFAULTS) do c[k] = v end
  Kern.config = c
end

function Kern.setup(opts)
  if not Kern.config then Kern.reset() end
  for k, v in pairs(opts or {}) do
    if DEFAULTS[k] == nil and not OPTIONAL[k] then
      error("Kern.setup: unbekannter Schlüssel " .. tostring(k), 2)
    end
    Kern.config[k] = v
  end
  return Kern.config
end

-- Version für die Absturzmarke
function Kern.version()
  local v = Kern.config.version
  if type(v) == "function" then return tostring(v()) end
  if v ~= nil then return tostring(v) end
  local m = playdate.metadata or {}
  return tostring(m.version or "?") .. "+" .. tostring(m.buildNumber or "?")
end

if not Kern.config then Kern.reset() end
