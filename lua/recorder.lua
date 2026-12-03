-- Aufnahme und Downsampling. Ergebnis: rec/<id>.raw (8 Bit mono, ca. 8,8 kHz)
-- Spec 047: Downsampling mittelt je step aufeinanderfolgende Samples (Kastenfilter als einfacher
-- Tiefpass gegen Aliasing) statt nur jedes step-te zu nehmen. Format der Ausgabe bleibt gleich:
-- 8 Bit wie im WAV (unsigned nach WAV-Spezifikation, signed nur mit Config.signed).
-- Pegel für die Anzeige über micinput.getLevel (startListening während der Aufnahme).
-- Spec 049: Standard ist Opus über den C-Teil (opusrec, opus.lua): rec/<id>.raw enthält dann PDOP
-- (16 kHz, Opus), bis 2 Minuten, Töne bei Start, nach 1 Minute und am Ende. Der PCM-Weg unten bleibt
-- als Rückfall bei einem echten Fehler (30 s wie bisher, sein Puffer liegt ganz im Speicher).
local snd <const> = playdate.sound
local byte <const> = string.byte

Recorder = { recording = false, processing = nil, startedAt = 0, stopAt = nil, opus = nil,
             codec = nil, why = nil, lastCodec = nil, toned = 0 }
local STOP_GRACE_MS <const> = 2000   -- kommt der Callback nach stopRecording nicht, selbst abschließen
local OPUS_RATE <const> = 16000
local PDOP_HEADER <const> = 12
local pcmWhy = {}                    -- Aufnahme-ID → Grund des PCM-Rückfalls (bis sie im Puffer steht)

local buffer = nil
local function newId()
  return string.format("%x%04x", playdate.getSecondsSinceEpoch(), math.random(0, 0xffff))
end

-- Töne (Spec 049, unterscheidbar: Start hoch, Ende tief): start = B startet, minute = nach jeder vollen
-- Minute, stop = B beendet, end = Schluss bei der Höchstdauer (tiefer und länger)
Recorder.TONES = { start = { 880, 0.1 }, minute = { 660, 0.15 }, stop = { 440, 0.2 }, ["end"] = { 330, 0.5 } }
function Recorder.tone(kind)
  local ok, s = pcall(snd.synth.new, snd.kWaveSine)
  if not ok or not s then return end
  local t = Recorder.TONES[kind] or Recorder.TONES.start
  s:playNote(t[1], 0.3, t[2])
end

-- Höchstdauer der laufenden (bzw. nächsten) Aufnahme in Sekunden
function Recorder.maxSeconds()
  if Recorder.opus or (not Recorder.recording and Opus and Opus.usable()) then return Config.opusMaxSeconds end
  return Config.maxRecordSeconds
end

local function startOpus()
  -- Erlaubnis vorher hier im update-Kontext: In C gibt es keinen pausierenden Dialog (Inside Playdate with C)
  if snd.micinput.requestAccess then pcall(snd.micinput.requestAccess, "Sprachaufträge aufnehmen") end
  local id = newId()
  playdate.file.mkdir("rec")
  Opus.mark(id)   -- Absturzmarke vor dem Start des Encoders
  local narrow = Config.opusNarrowband == true
  local ok, started, err = pcall(opusrec.start, "rec/" .. id .. ".raw",
    narrow and Config.opusBitrateNarrow or Config.opusBitrate, narrow, Config.opusComplexity)
  if ok and started then
    Recorder.opus = id
    Recorder.recording = true
    Recorder.stopAt = nil
    Recorder.startedAt = playdate.getCurrentTimeMilliseconds()
    Recorder.codec, Recorder.why, Recorder.toned = "opus", nil, 0
    return true
  end
  Opus.unmark()
  playdate.file.delete("rec/" .. id .. ".raw")
  print("opusrec.start: " .. tostring(ok and err or started))
  return false
end

function Recorder.start()
  if Recorder.recording or Recorder.processing then return end
  local usable, why = false, "kein_c"
  if Opus then usable, why = Opus.usable() end
  if usable then
    if startOpus() then Recorder.tone("start"); return end
    why = "init"
  end
  -- Rückfall PCM (nie still: codec/grund gehen im done mit, Fenster zeigt „ohne Opus gesendet“)
  Recorder.codec, Recorder.why, Recorder.toned = "pcm", why, 0
  buffer = snd.sample.new(Config.maxRecordSeconds, snd.kFormat8bitMono)
  Recorder.recording = true
  Recorder.stopAt = nil
  Recorder.startedAt = playdate.getCurrentTimeMilliseconds()
  snd.micinput.recordToSample(buffer, function(sample)
    Recorder.finish(sample)
  end)
  -- Pegel überwachen (SDK: startListening); ohne Erfolg bleibt die Anzeige bei 0
  if snd.micinput.startListening then pcall(snd.micinput.startListening) end
  Recorder.tone("start")
end

-- Pegel 0..1 während der Aufnahme
function Recorder.level()
  if Recorder.recording and Recorder.opus then
    local ok, v = pcall(opusrec.level)
    return (ok and type(v) == "number") and math.max(0, math.min(1, v)) or 0
  end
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

-- PCM-Rückfall (Nachtrag Spec 049): Verstärkung für die Normalisierung. Spitze der Rohdaten ab first
-- auf etwa -3 dBFS (90 von 127), höchstens x8, nie leiser. yield nach je 20 Blöcken (Coroutine).
local NORM_PEAK <const>, NORM_MAX <const> = 90, 8
function Recorder.normGain(data, first, signed, yield)
  local peak, n, blocks = 0, #data, 0
  for i = first, n, 2000 do
    local vals = { byte(data, i, math.min(i + 1999, n)) }
    for k = 1, #vals do
      local b = vals[k]
      local a = signed and (b > 127 and 256 - b or b) or (b >= 128 and b - 128 or 128 - b)
      if a > peak then peak = a end
    end
    blocks = blocks + 1
    if yield and blocks % 20 == 0 then yield() end
  end
  if peak == 0 then return 1 end
  return math.max(1, math.min(NORM_MAX, NORM_PEAK / peak))
end

local function amplify(v, gain, signed)
  if signed then
    local s = v > 127 and v - 256 or v
    s = math.max(-128, math.min(127, math.floor(s * gain + 0.5)))
    return s & 0xFF
  end
  return math.max(0, math.min(255, 128 + math.floor((v - 128) * gain + 0.5)))
end

-- Rohdaten eines WAV ab Stelle first auf jedes step-te Sample herunterrechnen (gemittelt).
-- emit(Liste von Bytes) bekommt Stapel zu höchstens 1000; nach jedem 2. Stapel yield (Coroutine).
-- gain (optional, Spec 049): Verstärkung aus Recorder.normGain, nach dem Mitteln angewandt.
function Recorder.downsample(data, first, step, signed, emit, yield, gain)
  local batch, count = {}, 0
  local amp = gain and gain ~= 1
  for i = first, #data - step + 1, step do
    local v = average(data, i, step, signed)
    batch[#batch + 1] = amp and amplify(v, gain, signed) or v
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

-- Opus-Aufnahme abschließen und in den Puffer stellen. failed: Encoder bzw. Schreiben scheiterte
-- während der Aufnahme (Grund „lauf“); was bis dahin in der Datei steht, geht trotzdem hoch.
local function finishOpus(failed)
  local id = Recorder.opus
  Recorder.opus = nil
  Recorder.recording = false
  Recorder.stopAt = nil
  local ok, stopped, _, _, pcmFrames = pcall(opusrec.stop)   -- true, Rahmen, Bytes, PCM-Rahmen
  Opus.unmark()
  local path = "rec/" .. id .. ".raw"
  local size = playdate.file.getSize(path) or 0
  local clean = ok and stopped == true
  if not clean then failed = true end
  if clean and (pcmFrames or 0) > 0 then failed = true end   -- Encoder fiel aus, Rest als PCM-Pakete
  Recorder.lastId = id
  if size <= PDOP_HEADER then
    playdate.file.delete(path)
    Recorder.lastCodec = nil
    return
  end
  Recorder.codec, Recorder.why = failed and "pcm" or "opus", failed and "lauf" or nil
  Recorder.lastCodec = Recorder.codec
  Recorder.endedAt = playdate.getCurrentTimeMilliseconds()   -- Spec 048: post_ms ab hier
  Outbox.addRecording(id, size, OPUS_RATE, Recorder.endedAt, { format = "opus", codec = Recorder.codec, grund = Recorder.why })
end

-- auto: Ende durch die Höchstdauer (Schlusston), sonst B bzw. Menü (Ton „stop“)
function Recorder.stop(auto)
  if Recorder.recording and Recorder.opus then
    finishOpus(false)
    Recorder.tone(auto and "end" or "stop")
    return
  end
  if Recorder.recording then
    if not Recorder.stopAt then Recorder.tone(auto and "end" or "stop") end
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
  Recorder.lastCodec = "pcm"
  pcmWhy[id] = Recorder.why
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
    local gain = Recorder.normGain(data, 45, Config.signed, coroutine.yield)   -- Spec 049: leise Aufnahmen anheben
    local count = Recorder.downsample(data, 45, step, Config.signed,
      function(batch) out:write(string.char(table.unpack(batch))) end, coroutine.yield, gain)
    out:close()
    Outbox.addRecording(id, count, math.floor(44100 / step), endedAt, { codec = "pcm", grund = pcmWhy[id] })
    pcmWhy[id] = nil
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
        if bytes > PDOP_HEADER and Recorder.isOpusFile("rec/" .. id .. ".raw") then
          -- Spec 049: Opus-Aufnahme, die beim Absturz offen war; der Decoder überspringt ein halbes Paket
          Outbox.addRecording(id, bytes, OPUS_RATE, nil, { format = "opus", codec = "opus",
                                                     grund = (Opus and Opus.crashedId == id) and "crash" or nil })
          n = n + 1
        elseif bytes > 0 and not Recorder.isOpusFile("rec/" .. id .. ".raw") then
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

-- Beginnt die Datei mit dem Kopf von PDOP (Opus, Spec 049)?
function Recorder.isOpusFile(path)
  local f = playdate.file.open(path, playdate.file.kFileRead)
  if not f then return false end
  local head = f:read(4)
  f:close()
  return head == "PDOP"
end

local function updateOpus()
  local ok, n, err = pcall(opusrec.update)
  if not ok or n == nil then
    print("opusrec.update: " .. tostring(ok and err or n))
    finishOpus(true)              -- Schreibfehler: Aufnahme bis hierher behalten (Grund „lauf“)
    return
  end
  local elapsed = playdate.getCurrentTimeMilliseconds() - Recorder.startedAt
  local minute = elapsed // 60000
  if minute > Recorder.toned and elapsed < Config.opusMaxSeconds * 1000 then
    Recorder.toned = minute
    Recorder.tone("minute")
  end
  if elapsed >= Config.opusMaxSeconds * 1000 then Recorder.stop(true) end
end

function Recorder.update()
  if Recorder.recording and Recorder.opus then
    updateOpus()
    return
  end
  -- Rückfall: Zeitlimit überschritten oder Callback bleibt nach dem Stoppen aus → selbst abschließen
  if Recorder.recording then
    local now = playdate.getCurrentTimeMilliseconds()
    if not Recorder.stopAt and now - Recorder.startedAt > (Config.maxRecordSeconds + 2) * 1000 then
      Recorder.stop(true)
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
