-- Store-and-forward: Aufnahmen und Interaktionen werden gespeichert und
-- bei Verbindung schrittweise hochgeladen. Überlebt App-Neustarts (datastore).
-- Ohne Netz bleibt alles im Puffer; jeder erfolglose Versuch verlängert die Pause (2 s bis 60 s).
-- Gesendet wird im Hintergrund, höchstens eine Anfrage gleichzeitig, nie während der Aufnahme.
-- Doppelte Uploads erkennt der Server an der Aufnahme-ID (GET /rec/{id}, done idempotent).

Outbox = { items = {}, retryAt = 0, backoff = 2, info = "" }

local CHUNK <const> = 8 * 1024

local function save() playdate.datastore.write(Outbox.items, "outbox") end

function Outbox.load()
  Outbox.items = playdate.datastore.read("outbox") or {}
end

function Outbox.addRecording(id, bytes, rate)
  local chunks = math.max(1, math.ceil(bytes / CHUNK))
  table.insert(Outbox.items, { kind = "rec", id = id, chunks = chunks, rate = rate, next = nil, bytes = bytes })
  save()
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
  local total = it.bytes or it.chunks * CHUNK
  return math.min(total, (it.next or 0) * CHUNK), total
end

local function fail()
  Outbox.sending = false
  Outbox.retryAt = playdate.getCurrentTimeMilliseconds() + Outbox.backoff * 1000
  Outbox.backoff = math.min(Outbox.backoff * 2, 60)
  Outbox.info = "offline, neuer Versuch …"
end

local function success()
  Outbox.backoff = 2
  Outbox.info = ""
end

local function readChunk(id, n)
  local f = playdate.file.open("rec/" .. id .. ".raw", playdate.file.kFileRead)
  if not f then return nil end
  f:seek(n * CHUNK)
  local d = f:read(CHUNK)
  f:close()
  return d
end

local function stepRecording(item)
  if item.next == nil then
    -- Server fragen, welche Chunks er schon hat (Wiederaufnahme)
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
    Outbox.sending = true
    Net.request("PUT", "/rec/" .. item.id .. "/chunk/" .. n, readChunk(item.id, n), function(ok)
      if not ok then return fail() end
      success()
      item.next = n + 1
      save()
    end)
  else
    local meta = json.encode({ rate = item.rate, chunks = item.chunks, signed = Config.signed })
    Net.request("POST", "/rec/" .. item.id .. "/done", meta, function(ok, status)
      if not ok and status ~= 409 then return fail() end
      success()
      if status == 409 then item.next = nil else -- Server fehlt etwas: neu abgleichen
        playdate.file.delete("rec/" .. item.id .. ".raw")
        table.remove(Outbox.items, 1)
        Outbox.sending = false
        Outbox.info = "gesendet"
      end
      save()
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
