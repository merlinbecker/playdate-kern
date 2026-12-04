-- Kleinste App mit dem Playdate-Kern (Spec 001): baut in der CI ein .pdx mit dem C-Teil und zeigt,
-- wie eine App den Kern einbindet. Kopplung per Gerätecode, B nimmt auf bzw. beendet, Systemmenü
-- „Neu koppeln“ und „Netztest“. Gezeichnet wird nur Text; eine echte App hat ihre eigene Darstellung.

import "CoreLibs/graphics"
import "CoreLibs/keyboard"

import "kern/kern"

local gfx <const> = playdate.graphics

-- Bildschirm der Kopplung und des Netztests: Titel und Textzeilen
local function drawLines(title, lines)
  gfx.clear(gfx.kColorWhite)
  gfx.drawText("*" .. title .. "*", 10, 8)
  local y = 34
  for _, s in ipairs(lines) do
    gfx.drawTextInRect(s, 10, y, 380, 40)
    y = y + 22
  end
end

Kern.setup({
  appName = "Kern-Beispiel",
  netReason = "Mit dem eigenen Server verbinden",
  micReason = "Sprache aufnehmen",
  userAgent = "Playdate-Kern-Beispiel",
  drawScreen = function(spec)
    local lines = {}
    for _, b in ipairs(spec.blocks) do lines[#lines + 1] = b.big or b.s end
    drawLines(spec.title or "", lines)
  end,
})

import "kern/settings"
import "kern/net"
import "kern/nettcp"
import "kern/netztest"
import "kern/pairing"
import "kern/opus"
import "kern/recorder"
import "kern/outbox"

function playdate.AButtonUp()
  if Pairing.active then Pairing.onA() elseif Netztest.active then Netztest.onA() end
end

function playdate.BButtonDown()
  if Pairing.active then return end
  if Netztest.active then Netztest.close(); return end
  if Recorder.recording then Recorder.stop() else Recorder.start() end
end

function playdate.gameWillTerminate() if Recorder.recording then Recorder.stop() end end

local function status()
  if Recorder.recording then return string.format("Aufnahme %d / %d s (B: senden)", math.floor(Recorder.seconds()), Recorder.maxSeconds()) end
  if Recorder.processing then return "verarbeite Aufnahme …" end
  if Net.unauthorized then return "Schlüssel ungültig: Menü > Neu koppeln" end
  if Outbox.pending() > 0 then return string.format("%d ausstehend %s", Outbox.pending(), Outbox.info or "") end
  return "B: aufnehmen"
end

local function init()
  math.randomseed(playdate.getSecondsSinceEpoch())
  Settings.load()
  Outbox.load()
  Opus.load()
  Recorder.recover()
  local menu = playdate.getSystemMenu()
  menu:addMenuItem("Neu koppeln", function()
    if Recorder.recording then Recorder.stop() end
    Net.drop()
    Settings.forgetKey()
    Net.unauthorized = false
    Pairing.begin(false)
  end)
  menu:addMenuItem("Netztest", function() if not Recorder.recording then Netztest.start() end end)
  Pairing.onDone = function() Pairing.invalidate() end
  Net.init()
  if not Settings.paired() then Pairing.begin(false) end
end

local last
function playdate.update()
  Net.update()
  NetTcp.update()
  Recorder.update()
  if Pairing.active then
    Pairing.update()
    Pairing.draw()
    return
  end
  Netztest.update()
  if (Recorder.recording or Recorder.processing) and not Netztest.running and Settings.paired() then Net.keepWarm() end
  if not Recorder.recording and not Netztest.running then
    Outbox.update()
    Opus.update()
  end
  local w = Netztest.window()
  local key = w and table.concat(w.lines, "\n") or status()
  if key ~= last then
    last = key
    if w then drawLines(w.title .. " " .. w.info, w.lines) else drawLines("Kern-Beispiel", { status() }) end
  end
end

init()
