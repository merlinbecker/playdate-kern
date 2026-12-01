-- Aufnahme und Downsampling. Ergebnis: rec/<id>.raw (8 Bit mono, ca. 8,8 kHz)
local snd <const> = playdate.sound

Recorder = { recording = false, processing = nil, startedAt = 0, stopAt = nil }
local STOP_GRACE_MS <const> = 2000   -- kommt der Callback nach stopRecording nicht, selbst abschließen

local buffer = nil
local function newId()
  return string.format("%x%04x", playdate.getSecondsSinceEpoch(), math.random(0, 0xffff))
end

function Recorder.start()
  if Recorder.recording or Recorder.processing then return end
  buffer = snd.sample.new(Config.maxRecordSeconds, snd.kFormat8bitMono)
  Recorder.recording = true
  Recorder.stopAt = nil
  Recorder.startedAt = playdate.getCurrentTimeMilliseconds()
  snd.micinput.recordToSample(buffer, function(sample)
    Recorder.finish(sample)
  end)
end

function Recorder.stop()
  if Recorder.recording then
    Recorder.stopAt = Recorder.stopAt or playdate.getCurrentTimeMilliseconds()
    snd.micinput.stopRecording() -- löst den Callback aus
  end
end

-- Läuft als Coroutine über mehrere Frames, damit die UI nicht einfriert.
function Recorder.finish(sample)
  if not Recorder.recording then return end   -- schon vom Wächter abgeschlossen
  Recorder.recording = false
  Recorder.stopAt = nil
  local id = newId()
  playdate.file.mkdir("rec")
  local wavPath = "rec/" .. id .. ".wav"
  sample:save(wavPath)
  Recorder.processing = coroutine.create(function()
    local f = playdate.file.open(wavPath, playdate.file.kFileRead)
    local size = playdate.file.getSize(wavPath)
    local data = f:read(size)
    f:close()
    local out = playdate.file.open("rec/" .. id .. ".raw", playdate.file.kFileWrite)
    local step, batch, count = Config.step, {}, 0
    -- Annahme: Standard-WAV-Header mit 44 Byte. Auf Hardware prüfen!
    for i = 45, #data, step do
      batch[#batch + 1] = string.byte(data, i)
      if #batch == 1000 then
        out:write(string.char(table.unpack(batch)))
        count = count + #batch
        batch = {}
        if count % 8000 == 0 then coroutine.yield() end
      end
    end
    if #batch > 0 then
      out:write(string.char(table.unpack(batch)))
      count = count + #batch
    end
    out:close()
    playdate.file.delete(wavPath)
    Outbox.addRecording(id, count, math.floor(44100 / step))
  end)
end

function Recorder.update()
  -- Rückfall: Zeitlimit überschritten oder Callback bleibt nach dem Stoppen aus → selbst abschließen
  if Recorder.recording then
    local now = playdate.getCurrentTimeMilliseconds()
    if not Recorder.stopAt and now - Recorder.startedAt > (Config.maxRecordSeconds + 2) * 1000 then
      Recorder.stop()
    elseif Recorder.stopAt and now - Recorder.stopAt > STOP_GRACE_MS and buffer then
      Recorder.finish(buffer)
    end
  end
  if Recorder.processing then
    local ok, err = coroutine.resume(Recorder.processing)
    if not ok then print("Recorder-Fehler: " .. tostring(err)) end
    if coroutine.status(Recorder.processing) == "dead" then Recorder.processing = nil end
  end
end

function Recorder.seconds()
  if not Recorder.recording then return 0 end
  return (playdate.getCurrentTimeMilliseconds() - Recorder.startedAt) / 1000
end
