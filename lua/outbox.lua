-- Store-and-forward: Aufnahmen und Interaktionen werden gespeichert und
-- bei Verbindung schrittweise hochgeladen. Überlebt App-Neustarts (datastore).
-- Ohne Netz bleibt alles im Puffer; jeder erfolglose Versuch verlängert die Pause (2 s bis 60 s).
-- Gesendet wird im Hintergrund, höchstens eine Anfrage gleichzeitig, nie während der Aufnahme.
-- Doppelte Uploads erkennt der Server an der Aufnahme-ID (GET /rec/{id}, done idempotent).
-- Spec 047: Eine Aufnahme geht am Stück als Chunk 0 (bis SINGLE_MAX, Server CHUNK_MAX 512 KB), dann done
-- mit chunks = 1. Die Chunkgröße steht je Eintrag in size; Einträge aus älteren Versionen (8 KB ohne
-- size, 32 KB) laden unverändert weiter. Antwortet ein alter Server bzw. eine alte Frontdoor mit 413,
-- teilt die App den Eintrag in 32-KB-Chunks und gleicht neu ab. Dauer, Zahl der Chunks und Größe gehen
-- als Diagnose client im done mit (wie beim R1, server/main.py client_diag).
-- Gelöscht werden rec/<id>.raw und der Eintrag erst nach einem done mit 2xx. Fehlschläge wiederholt
-- update() mit wachsender Pause; der Eintrag steht im datastore und überlebt einen Neustart.
-- Für das Fenster „Senden“ meldet Outbox.status(id) die Phase der Aufnahme (connect, send, confirm,
-- done, later, queued).

Outbox = { items = {}, retryAt = 0, backoff = 2, info = "" }

local SINGLE_MAX <const> = 512 * 1024
local FALLBACK_CHUNK <const> = 32 * 1024
local LEGACY_CHUNK <const> = 8 * 1024

local upload = {}   -- Aufnahme-ID → {started, fails} (nur im Speicher, für die Diagnose)
local phases = {}   -- Aufnahme-ID → {state, at, bytes} (nur im Speicher, für das Fenster)

local function now() return playdate.getCurrentTimeMilliseconds() end

local function phase(id, state, bytes)
  phases[id] = { state = state, at = now(), bytes = bytes }
end

local function chunkSize(item) return item.size or LEGACY_CHUNK end

local function save() playdate.datastore.write(Outbox.items, "outbox") end

-- Nach dem Start: Stand beim Server immer neu abfragen (next = nil), er kann sich geändert haben
function Outbox.load()
  Outbox.items = playdate.datastore.read("outbox") or {}
  for _, it in ipairs(Outbox.items) do
    if it.kind == "rec" then it.next = nil end
  end
end

function Outbox.addRecording(id, bytes, rate)
  local size = math.min(math.max(bytes, 1), SINGLE_MAX)
  local chunks = math.max(1, math.ceil(bytes / size))
  table.insert(Outbox.items, { kind = "rec", id = id, chunks = chunks, rate = rate, next = nil, bytes = bytes, size = size })
  phase(id, "queued", bytes)
  save()
end

-- Steht diese Aufnahme schon im Puffer? (Wiederherstellung nach einem Absturz, recorder.lua)
function Outbox.has(id)
  for _, it in ipairs(Outbox.items) do
    if it.kind == "rec" and it.id == id then return true end
  end
  return false
end

-- Phase einer Aufnahme für das Fenster: {state, at, bytes} oder nil
function Outbox.status(id)
  return id and phases[id] or nil
end

function Outbox.addChoice(cardId, value)
  local id = string.format("i%x%04x", playdate.getSecondsSinceEpoch(), math.random(0, 0xffff))
  table.insert(Outbox.items, { kind = "choice", id = id, card = cardId, value = value })
  save()
end

-- Abhaken bzw. wieder öffnen eines Checklistenpunkts (Spec 006/012): action = "check"|"uncheck"
function Outbox.addCheck(cardId, itemId, action)
  local id = string.format("i%x%04x", playdate.getSecondsSinceEpoch(), math.random(0, 0xffff))
  table.insert(Outbox.items, { kind = "choice", id = id, card = cardId, action = action, item = itemId })
  save()
end

-- Interaktion aus einem Fokusziel des Rasters (Spec 042): a geht unverändert an POST /interaction,
-- ergänzt um eine neue id und die Fassung der Karte (Vertrag § 2, Regel 3)
function Outbox.addInteraction(cardId, a)
  local id = string.format("i%x%04x", playdate.getSecondsSinceEpoch(), math.random(0, 0xffff))
  local copy = {}
  for k, v in pairs(a or {}) do copy[k] = v end
  table.insert(Outbox.items, { kind = "choice", id = id, card = cardId, a = copy })
  save()
end

function Outbox.pending() return #Outbox.items end

-- Wartet eine Aufnahme im Puffer? (Spec 047: dann fragt die Inbox seltener)
function Outbox.hasRecording()
  for _, it in ipairs(Outbox.items) do
    if it.kind == "rec" then return true end
  end
  return false
end

-- Wartende Aufnahmen im Puffer (ohne die gerade laufende)
function Outbox.waiting()
  local n = 0
  for i, it in ipairs(Outbox.items) do
    if it.kind == "rec" and not (i == 1 and Outbox.sending) then n = n + 1 end
  end
  return n
end

-- Fortschritt der laufenden Aufnahme: gesendete und gesamte Bytes, sonst nil
function Outbox.progress()
  local it = Outbox.items[1]
  if not Outbox.sending or not it or it.kind ~= "rec" then return nil end
  local size = chunkSize(it)
  local total = it.bytes or it.chunks * size
  return math.min(total, (it.next or 0) * size), total
end

local function fail()
  local it = Outbox.items[1]
  if it and upload[it.id] then upload[it.id].fails = upload[it.id].fails + 1 end
  if it and it.kind == "rec" then phase(it.id, "later", it.bytes) end
  Outbox.sending = false
  Outbox.retryAt = playdate.getCurrentTimeMilliseconds() + Outbox.backoff * 1000
  Outbox.backoff = math.min(Outbox.backoff * 2, 60)
  Outbox.info = "offline, neuer Versuch …"
end

local function success()
  Outbox.backoff = 2
  Outbox.info = ""
end

local function readChunk(id, n, size)
  local f = playdate.file.open("rec/" .. id .. ".raw", playdate.file.kFileRead)
  if not f then return nil end
  f:seek(n * size)
  local d = f:read(size)
  f:close()
  return d
end

-- Diagnose für done: Dauer seit dem ersten Schritt in diesem Lauf, Chunks, KB, Chunkgröße, Fehlversuche
local function diag(item)
  local u = upload[item.id]
  local d = { chunks = item.chunks, kb = math.ceil((item.bytes or 0) / 1024), chunk_kb = chunkSize(item) // 1024 }
  if u then
    d.up_ms = playdate.getCurrentTimeMilliseconds() - u.started
    d.fails = u.fails
  end
  return d
end

-- Aufnahme ist fertig beim Server: Datei und Eintrag weg
local function confirmed(item)
  playdate.file.delete("rec/" .. item.id .. ".raw")
  upload[item.id] = nil
  phase(item.id, "done", item.bytes)
  table.remove(Outbox.items, 1)
  Outbox.sending = false
  Outbox.info = "gesendet"
  save()
end

local function stepRecording(item)
  if not upload[item.id] then upload[item.id] = { started = playdate.getCurrentTimeMilliseconds(), fails = 0 } end
  if not playdate.file.exists("rec/" .. item.id .. ".raw") then
    -- Datei fehlt (gelöscht oder nie fertig geschrieben): nichts mehr zu senden, Puffer nicht blockieren
    table.remove(Outbox.items, 1)
    phases[item.id], upload[item.id] = nil, nil
    Outbox.sending = false
    Outbox.info = "Aufnahme fehlt"
    save()
    return
  end
  if item.next == nil then
    -- Server fragen, welche Chunks er schon hat (Wiederaufnahme)
    phase(item.id, "connect", item.bytes)
    Net.request("GET", "/rec/" .. item.id, nil, function(ok, _, body)
      if not ok then return fail() end
      success()
      local res = json.decode(body) or {}
      if res.status and res.status ~= "uploading" then
        item.next = item.chunks -- schon fertig verarbeitet
      else
        local have = {}
        for _, n in ipairs(res.have or {}) do have[n] = true end
        item.next = 0
        while have[item.next] do item.next = item.next + 1 end
      end
      save()
    end)
  elseif item.next < item.chunks then
    local n = item.next
    local data = readChunk(item.id, n, chunkSize(item)) or ""
    Outbox.sending = true
    phase(item.id, "send", item.bytes)
    phases[item.id].body = #data
    Net.request("PUT", "/rec/" .. item.id .. "/chunk/" .. n, data, function(ok, status)
      if status == 413 and chunkSize(item) > FALLBACK_CHUNK then
        -- alter Server bzw. alte Frontdoor (64 KB): in kleinere Chunks teilen und neu abgleichen
        item.size = FALLBACK_CHUNK
        item.chunks = math.max(1, math.ceil((item.bytes or 0) / FALLBACK_CHUNK))
        item.next = nil
        Outbox.sending = false
        save()
        return
      end
      if not ok then return fail() end
      success()
      item.next = n + 1
      save()
    end)
  else
    local meta = json.encode({ rate = item.rate, chunks = item.chunks, signed = Config.signed, client = diag(item) })
    phase(item.id, "confirm", item.bytes)
    Net.request("POST", "/rec/" .. item.id .. "/done", meta, function(ok, status)
      if ok then success(); return confirmed(item) end
      if status == 409 then   -- Server fehlt etwas: neu abgleichen, Datei bleibt
        success()
        item.next = nil
        save()
        return
      end
      fail()                  -- alles andere: Datei und Eintrag bleiben, später neu versuchen
    end)
  end
end

local function stepChoice(item)
  local body
  if item.a then
    local msg = {}
    for k, v in pairs(item.a) do msg[k] = v end
    msg.id, msg.card = item.id, item.card
    body = json.encode(msg)
  elseif item.action then
    body = json.encode({ id = item.id, card = item.card, action = item.action, item = item.item })
  else
    body = json.encode({ id = item.id, card = item.card, value = item.value })
  end
  Net.request("POST", "/interaction", body, function(ok, status)
    -- Spec 044: 410 = Karte gibt es nicht mehr: verwerfen, nicht wiederholen. Andere 4xx (außer 408/429)
    -- ändern sich durch Wiederholen nicht und blockierten sonst den ganzen Puffer.
    local final = status and status >= 400 and status < 500 and status ~= 408 and status ~= 429
    if not ok and not final then return fail() end
    success()
    table.remove(Outbox.items, 1)
    if status == 410 then
      Outbox.info = "Karte nicht mehr aktuell"
      if Inbox and Inbox.forget then Inbox.forget(item.card) end
    elseif not ok then
      Outbox.info = "nicht gesendet (" .. tostring(status) .. ")"
    end
    save()
  end)
end

-- Wird jeden Frame aufgerufen; startet höchstens eine Anfrage.
function Outbox.update()
  if Net.busy or #Outbox.items == 0 then return end
  if playdate.getCurrentTimeMilliseconds() < Outbox.retryAt then return end
  local item = Outbox.items[1]
  if item.kind == "rec" then stepRecording(item) else stepChoice(item) end
end
