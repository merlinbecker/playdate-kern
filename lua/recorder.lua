-- Aufnahme und Downsampling. Ergebnis: rec/<id>.raw (8 Bit mono, ca. 8,8 kHz)
-- Spec 047: Downsampling mittelt je step aufeinanderfolgende Samples (Kastenfilter als einfacher
-- Tiefpass gegen Aliasing) statt nur jedes step-te zu nehmen. Format der Ausgabe bleibt gleich:
-- 8 Bit wie im WAV (unsigned nach WAV-Spezifikation, signed nur mit Config.signed).
-- Pegel für die Anzeige über micinput.getLevel (startListening während der Aufnahme).
local snd <const> = playdate.sound
local byte <const> = string.byte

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
  -- Pegel überwachen (SDK: startListening); ohne Erfolg bleibt die Anzeige bei 0
  if snd.micinput.startListening then pcall(snd.micinput.startListening) end
end

-- Pegel 0..1 während der Aufnahme
function Recorder.level()
  if not Recorder.recording or not snd.micinput.getLevel then return 0 end
  local ok, v = pcall(snd.micinput.getLevel)
  if not ok or type(v) ~= "number" then return 0 end
  return math.max(0, math.min(1, v))
end

-- step Bytes ab Stelle i mitteln (Bytes im Format des WAV). Unsigned: Mittel der Bytes direkt
-- (linear, gleiche Mitte 128). Signed: Zweierkomplement auswerten, mitteln, wieder als Byte.
-- Gerundet wird zur nächsten ganzen Zahl (Hälfte nach oben).
local function average(data, i, step, signed)
  local sum = 0
  if signed then
    for k = i, i + step - 1 do
      local b = byte(data, k)
      sum = sum + (b > 127 and b - 256 or b)
    end
    return ((sum * 2 + step) // (2 * step)) & 0xFF
  end
  if step == 5 then
    local a, b, c, d, e = byte(data, i, i + 4)
    return (a + b + c + d + e + 2) // 5
  end
  for k = i, i + step - 1 do sum = sum + byte(data, k) end
  return (sum * 2 + step) // (2 * step)
end

-- Rohdaten eines WAV ab Stelle first auf jedes step-te Sample herunterrechnen (gemittelt).
-- emit(Liste von Bytes) bekommt Stapel zu höchstens 1000; nach jedem 2. Stapel yield (Coroutine).
function Recorder.downsample(data, first, step, signed, emit, yield)
  local batch, count = {}, 0
  for i = first, #data - step + 1, step do
    batch[#batch + 1] = average(data, i, step, signed)
    if #batch == 1000 then
      emit(batch)
      count = count + #batch
      batch = {}
      if yield and count % 2000 == 0 then yield() end
    end
  end
  if #batch > 0 then
    emit(batch)
    count = count + #batch
  end
  return count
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
  if snd.micinput.stopListening then pcall(snd.micinput.stopListening) end
  local id = newId()
  Recorder.lastId = id
  Recorder.endedAt = playdate.getCurrentTimeMilliseconds()   -- Spec 048: post_ms ab hier
  playdate.file.mkdir("rec")
  sample:save("rec/" .. id .. ".wav")
  Recorder.process(id, Recorder.endedAt)
end

-- WAV rec/<id>.wav → rec/<id>.raw, dann in den Puffer. Erst danach fällt das WAV weg; bricht die App
-- vorher ab, findet Recorder.recover() das WAV beim nächsten Start wieder.
function Recorder.process(id, endedAt)
  local wavPath = "rec/" .. id .. ".wav"
  Recorder.processing = coroutine.create(function()
    local f = playdate.file.open(wavPath, playdate.file.kFileRead)
    local size = playdate.file.getSize(wavPath)
    local data = f:read(size)
    f:close()
    local out = playdate.file.open("rec/" .. id .. ".raw", playdate.file.kFileWrite)
    local step = Config.step
    -- Annahme: Standard-WAV-Header mit 44 Byte. Auf Hardware prüfen!
    local count = Recorder.downsample(data, 45, step, Config.signed,
      function(batch) out:write(string.char(table.unpack(batch))) end, coroutine.yield)
    out:close()
    Outbox.addRecording(id, count, math.floor(44100 / step), endedAt)
    playdate.file.delete(wavPath)
  end)
end

-- Spec 047: Nach einem Absturz liegengebliebene Aufnahmen retten. Beim Start aufrufen (nach Outbox.load):
-- ein WAV ohne Puffer-Eintrag wird neu verarbeitet, ein fertiges RAW ohne Eintrag in den Puffer gestellt.
-- Rückgabe: Zahl der geretteten Aufnahmen.
function Recorder.recover()
  if not playdate.file.listFiles then return 0 end
  local files = playdate.file.listFiles("rec") or {}
  local present, n = {}, 0
  for _, name in ipairs(files) do present[name] = true end
  for _, name in ipairs(files) do
    local id, ext = name:match("^([%w]+)%.(%a+)$")
    if id and ext == "wav" and Outbox.has(id) then
      playdate.file.delete("rec/" .. name)               -- RAW ist schon im Puffer, WAV nur übrig
    elseif id and not Outbox.has(id) then
      if ext == "wav" and not Recorder.processing then
        playdate.file.delete("rec/" .. id .. ".raw")   -- halb geschrieben: neu erzeugen
        Recorder.process(id)
        n = n + 1
      elseif ext == "raw" and not present[id .. ".wav"] then
        local bytes = playdate.file.getSize("rec/" .. id .. ".raw") or 0
        if bytes > 0 then
          Outbox.addRecording(id, bytes, math.floor(44100 / Config.step))
          n = n + 1
        else
          playdate.file.delete("rec/" .. id .. ".raw")
        end
      end
    end
  end
  return n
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
