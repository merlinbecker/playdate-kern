-- Store-and-forward: Aufnahmen und Interaktionen werden gespeichert und
-- bei Verbindung schrittweise hochgeladen. Überlebt App-Neustarts (datastore).
-- Ohne Netz bleibt alles im Puffer; jeder erfolglose Versuch verlängert die Pause (2 s bis 20 s, Spec 048).
-- Gesendet wird im Hintergrund, höchstens eine Anfrage gleichzeitig, nie während der Aufnahme.
-- Doppelte Uploads erkennt der Server an der Aufnahme-ID (GET /rec/{id}, done idempotent).
-- Spec 047: Eine Aufnahme geht am Stück als Chunk 0 (bis SINGLE_MAX, Server CHUNK_MAX 512 KB), dann done
-- mit chunks = 1. Die Chunkgröße steht je Eintrag in size. Antwortet ein alter Server bzw. eine alte
-- Frontdoor mit 413, teilt die App den Rest in 32-KB-Chunks und gleicht neu ab.
-- Gelöscht werden rec/<id>.raw und der Eintrag erst nach einem done mit 2xx. Fehlschläge wiederholt
-- update() mit wachsender Pause; der Eintrag steht im datastore und überlebt einen Neustart.
-- Für das Fenster „Senden“ meldet Outbox.status(id) die Phase der Aufnahme (connect, send, confirm,
-- done, later, queued).
--
-- Spec 048:
-- * Alte Einträge (Chunks kleiner als die Datei, z. B. 8 KB aus 0.5): Der ganze Rest ab dem ersten
--   fehlenden Chunk geht als EIN Chunk mit dem nächsten Index (über 512 KB in Stücken zu 512 KB). Der
--   Server setzt die Chunks nach Index sortiert zusammen und zählt sie im done; done meldet chunks = next + 1.
--   Die Lage jedes Chunks steht dann als plan = {{versatz, länge}, …} im Eintrag.
-- * Reihenfolge: Interaktionen zuerst (untereinander FIFO), dann Aufnahmen, die neueste zuerst; ältere
--   (auch angefangene) danach. Angefangene setzen nach dem Abgleich mit dem Server fort.
-- * Pause höchstens 20 s, vor jedem neuen Versuch Net.wake() (WLAN nach 30 s Leerlauf aus).
-- * Messung je Anfrage (Bytes, ms, Status, Fehler); je Aufnahme im client des done: up_ms, req, codec
--   (Spec 049: opus|pcm, bei pcm dazu grund; dafür entfallen kb und fails, siehe diag), kbps (KB/s × 10), conn_ms (erste Anfrage dieses Laufs, bei TCP die Zeit bis open), weg und post_ms
--   (Ende der Aufnahme bis bestätigt, nur im selben App-Lauf). chunks steht schon im done selbst.
-- * Alle offenen Aufnahmen gehen über dieselbe gehaltene Verbindung; ist keine mehr übrig, hält
--   Net.hold() sie noch 60 s. Solange eine Aufnahme senden will (keine Pause), fragt die Inbox nicht
--   (Outbox.uploading), damit der Abruf den Upload nicht verzögert.
--   Bei Fehlschlägen höchstens einmal je Minute POST /rec/diag {why = "upload_fail", …}.
-- * Mit Config.uploadTcp geht der Chunk über NetTcp (echter Fortschritt); klappt open/TLS nicht, nimmt
--   die App für diesen Eintrag wieder HTTP (weg = "tcp_http").
--
-- Spec 053: Datastore (outboxStore), Pfade (recPath, diagPath, interactionPath) und der Haken
-- onInteractionGone (Server meldet 410) aus kern.lua; die Namen oben sind die Vorgaben.

Outbox = { items = {}, retryAt = 0, backoff = 2, info = "", sending = false, active = nil }

local SINGLE_MAX <const> = 512 * 1024
local FALLBACK_CHUNK <const> = 32 * 1024
local LEGACY_CHUNK <const> = 8 * 1024
local BACKOFF_MAX <const> = 20        -- s; Spec 048 (vorher 60 s, länger als der Leerlauf des WLAN)
local DIAG_GAP_MS <const> = 60000     -- Fehler-Diagnose höchstens so oft

Outbox.BACKOFF_MAX = BACKOFF_MAX

local upload = {}   -- Aufnahme-ID → Messung (nur im Speicher, für die Diagnose)
local phases = {}   -- Aufnahme-ID → {state, at, bytes, body, tcp} (nur im Speicher, für das Fenster)
local ended = {}    -- Aufnahme-ID → Ende der Aufnahme (ms, nur in diesem App-Lauf) für post_ms
local lastDiagAt = nil

local function now() return playdate.getCurrentTimeMilliseconds() end

local function phase(id, state, bytes)
  phases[id] = { state = state, at = now(), bytes = bytes }
end

local function chunkSize(item) return item.size or LEGACY_CHUNK end
local function rawPath(id) return "rec/" .. id .. ".raw" end

local function save() playdate.datastore.write(Outbox.items, Kern.config.outboxStore) end

-- Nach dem Start: Stand beim Server immer neu abfragen (next = nil), er kann sich geändert haben
function Outbox.load()
  Outbox.items = playdate.datastore.read(Kern.config.outboxStore) or {}
  for _, it in ipairs(Outbox.items) do
    if it.kind == "rec" then it.next, it.noTcp, it.beyond = nil, nil, nil end
  end
end

-- extra (Spec 049): format ("opus" für PDOP), codec und grund für die Diagnose im done
function Outbox.addRecording(id, bytes, rate, endedAt, extra)
  ended[id] = endedAt
  local size = math.min(math.max(bytes, 1), SINGLE_MAX)
  local chunks = math.max(1, math.ceil(bytes / size))
  local item = { kind = "rec", id = id, chunks = chunks, rate = rate, next = nil, bytes = bytes, size = size }
  for k, v in pairs(extra or {}) do item[k] = v end
  table.insert(Outbox.items, item)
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

-- Phase einer Aufnahme für das Fenster: {state, at, bytes, body, tcp} oder nil
function Outbox.status(id)
  return id and phases[id] or nil
end

local function newId() return string.format("i%x%04x", playdate.getSecondsSinceEpoch(), math.random(0, 0xffff)) end

function Outbox.addChoice(cardId, value)
  table.insert(Outbox.items, { kind = "choice", id = newId(), card = cardId, value = value })
  save()
end

-- Abhaken bzw. wieder öffnen eines Checklistenpunkts (Spec 006/012): action = "check"|"uncheck"
function Outbox.addCheck(cardId, itemId, action)
  table.insert(Outbox.items, { kind = "choice", id = newId(), card = cardId, action = action, item = itemId })
  save()
end

-- Interaktion aus einem Fokusziel des Rasters (Spec 042): a geht unverändert an POST /interaction,
-- ergänzt um eine neue id und die Fassung der Karte (Vertrag § 2, Regel 3)
function Outbox.addInteraction(cardId, a)
  local copy = {}
  for k, v in pairs(a or {}) do copy[k] = v end
  table.insert(Outbox.items, { kind = "choice", id = newId(), card = cardId, a = copy })
  save()
end

function Outbox.pending() return #Outbox.items end

-- Will eine Aufnahme jetzt senden (keine Pause nach einem Fehler)? Dann wartet die Inbox.
function Outbox.uploading()
  if now() < Outbox.retryAt then return false end
  return Outbox.hasRecording()
end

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
  for _, it in ipairs(Outbox.items) do
    if it.kind == "rec" and not (Outbox.sending and it == Outbox.active) then n = n + 1 end
  end
  return n
end

-- Gesamtgröße einer Aufnahme (alte Einträge ohne bytes: Dateigröße)
local function totalBytes(item)
  if item.bytes then return item.bytes end
  return (playdate.file.getSize and playdate.file.getSize(rawPath(item.id))) or item.chunks * chunkSize(item)
end

-- Lage von Chunk n (ab 0): Versatz und Länge
local function span(item, n)
  local p = item.plan and item.plan[n + 1]
  if p then return p[1], p[2] end
  local size = chunkSize(item)
  return n * size, size
end

-- Chunks 0..keep-1 bleiben, wie sie sind; der Rest in Stücken zu höchstens piece Bytes
local function replan(item, keep, piece)
  local total = totalBytes(item)
  local plan, off = {}, 0
  for n = 0, keep - 1 do
    local o, l = span(item, n)
    plan[#plan + 1] = { o, l }
    off = o + l
  end
  while off < total do
    local l = math.min(piece, total - off)
    plan[#plan + 1] = { off, l }
    off = off + l
  end
  if #plan == 0 then plan[1] = { 0, 0 } end
  item.plan, item.chunks = plan, #plan
end

-- Alter Eintrag mit kleinen Chunks: Rest ab next in einem Chunk (Spec 048). Nicht nach einem 413
-- (small), nicht wenn der Server schon Chunks hinter der Lücke hat (beyond), nicht bei nur einem Rest.
local function mergeLegacy(item)
  if item.small or item.beyond or item.merged then return false end
  if item.chunks - item.next <= 1 then return false end
  replan(item, item.next, SINGLE_MAX)
  item.merged = true
  return true
end

-- Fortschritt der laufenden Aufnahme: gesendete und gesamte Bytes, sonst nil
function Outbox.progress()
  local it = Outbox.active
  if not Outbox.sending or not it or it.kind ~= "rec" then return nil end
  local total = totalBytes(it)
  local done = 0
  if it.next and it.next > 0 then
    local o, l = span(it, it.next - 1)
    done = o + l
  end
  return math.min(total, done), total
end

local function measure(item)
  local u = upload[item.id]
  if not u then
    u = { started = now(), fails = 0, req = 0, upBytes = 0, upMs = 0, connMs = nil, weg = nil }
    upload[item.id] = u
  end
  return u
end

local function clean(s) return (tostring(s or ""):gsub("[^A-Za-z0-9 ._-]", ""):sub(1, 16)) end

-- Fehler-Diagnose (höchstens einmal je Minute, geht vor dem nächsten Versuch raus)
local function queueDiag(item, status, ms, bytes)
  local t = now()
  if lastDiagAt and t - lastDiagAt < DIAG_GAP_MS then return end
  lastDiagAt = t
  local u = upload[item.id] or {}
  local err = Net.lastError
  if u.weg == "tcp" and NetTcp then err = NetTcp.lastError end
  Outbox.diag = json.encode({ why = "upload_fail", status = status or 0, err = clean(err), ms = ms or 0,
    kb = math.ceil((bytes or 0) / 1024), try = u.fails or 0, weg = u.weg or "http" })
end

local function fail(item, status, ms, bytes)
  local u = item and upload[item.id]
  if u then u.fails = u.fails + 1 end
  if item and item.kind == "rec" then
    phase(item.id, "later", item.bytes)
    queueDiag(item, status, ms, bytes)
  end
  Outbox.sending, Outbox.active = false, nil
  Outbox.retryAt = now() + Outbox.backoff * 1000
  Outbox.backoff = math.min(Outbox.backoff * 2, BACKOFF_MAX)
  Outbox.retrying = true
  Outbox.info = "offline, neuer Versuch …"
end

local function success()
  Outbox.backoff = 2
  Outbox.info = ""
end

local function removeItem(item)
  for i, it in ipairs(Outbox.items) do
    if it == item then table.remove(Outbox.items, i); return end
  end
end

local function readSpan(id, off, len)
  local f = playdate.file.open(rawPath(id), playdate.file.kFileRead)
  if not f then return nil end
  f:seek(off)
  local d = f:read(len)
  f:close()
  return d
end

-- Diagnose für done (client, höchstens 8 Schlüssel, nur Zahlen und kurze Texte)
local function diag(item)
  local u = upload[item.id]
  -- Spec 049: codec (und bei pcm grund) statt kb und fails, damit es höchstens 8 Schlüssel bleiben. Die Größe
  -- kennt der Server, jeder Fehlversuch geht schon als eigene /rec/diag-Zeile (upload_fail) hinaus.
  local d = { codec = item.codec, grund = item.grund }
  if ended[item.id] then d.post_ms = now() - ended[item.id] end
  if u then
    d.up_ms = now() - u.started
    d.req = u.req
    if u.upMs > 0 then d.kbps = (u.upBytes * 10000) // (1024 * u.upMs) end
    d.conn_ms = u.connMs
    d.weg = u.weg or "http"
  end
  return d
end
Outbox.diagOf = diag

-- Aufnahme ist fertig beim Server: Datei und Eintrag weg
local function confirmed(item)
  playdate.file.delete(rawPath(item.id))
  upload[item.id], ended[item.id] = nil, nil
  phase(item.id, "done", item.bytes)
  removeItem(item)
  if not Outbox.hasRecording() and Net.hold then Net.hold() end   -- Puffer leer: Verbindung noch 60 s halten
  Outbox.sending, Outbox.active = false, nil
  Outbox.info = item.codec == "pcm" and "ohne Opus gesendet" or "gesendet"   -- Spec 049: Rückfall sichtbar
  save()
end

local function sendChunk(item, n)
  local u = measure(item)
  local off, len = span(item, n)
  local data = readSpan(item.id, off, len) or ""
  Outbox.sending = true
  phase(item.id, "send", item.bytes)
  local tcp = Config.uploadTcp and not item.noTcp and NetTcp ~= nil
  phases[item.id].body, phases[item.id].tcp = #data, tcp
  if tcp then u.weg = "tcp" elseif u.weg ~= "tcp_http" then u.weg = "http" end
  local t0 = now()
  local path = Kern.config.recPath .. "/" .. item.id .. "/chunk/" .. n
  local function done(ok, status, _, _, info)
    local ms = now() - t0
    u.req = u.req + 1
    if tcp and not ok and info and info.stage == "open" then
      -- TCP bzw. TLS kam nicht zustande: dieser Eintrag geht über HTTP, gleich noch einmal
      item.noTcp, u.weg = true, "tcp_http"
      Outbox.sending, Outbox.active = false, nil
      return
    end
    if tcp and info and info.conn_ms then u.connMs = info.conn_ms end
    if status == 413 and len > FALLBACK_CHUNK then
      -- alter Server bzw. alte Frontdoor (64 KB): Rest in kleinere Chunks teilen und neu abgleichen
      replan(item, n, FALLBACK_CHUNK)
      item.small, item.next = true, nil
      Outbox.sending, Outbox.active = false, nil
      save()
      return
    end
    if not ok then return fail(item, status, ms, #data) end
    success()
    u.upBytes, u.upMs = u.upBytes + #data, u.upMs + ms
    item.next = n + 1
    save()
  end
  if tcp then
    NetTcp.request("PUT", path, data, done)
  else
    Net.request("PUT", path, data, done)
  end
end

local function stepRecording(item)
  local u = measure(item)
  if not playdate.file.exists(rawPath(item.id)) then
    -- Datei fehlt (gelöscht oder nie fertig geschrieben): nichts mehr zu senden, Puffer nicht blockieren
    removeItem(item)
    phases[item.id], upload[item.id] = nil, nil
    Outbox.sending, Outbox.active = false, nil
    Outbox.info = "Aufnahme fehlt"
    save()
    return
  end
  if item.next == nil then
    -- Server fragen, welche Chunks er schon hat (Wiederaufnahme)
    phase(item.id, "connect", item.bytes)
    local t0 = now()
    Net.request("GET", Kern.config.recPath .. "/" .. item.id, nil, function(ok, status, body)
      local ms = now() - t0
      if not ok then return fail(item, status, ms, 0) end
      if not u.connMs then u.connMs = ms end
      success()
      local res = json.decode(body) or {}
      if res.status and res.status ~= "uploading" then
        item.next = item.chunks -- schon fertig verarbeitet
      else
        local have = {}
        for _, n in ipairs(res.have or {}) do have[math.tointeger(n) or n] = true end
        item.next = 0
        while have[item.next] do item.next = item.next + 1 end
        item.beyond = false
        for n in pairs(have) do
          if type(n) == "number" and n > item.next then item.beyond = true end
        end
        if item.next < item.chunks then mergeLegacy(item) end
      end
      Outbox.active = nil
      save()
    end)
  elseif item.next < item.chunks then
    sendChunk(item, item.next)
  else
    local meta = json.encode({ format = item.format, rate = item.rate, chunks = item.chunks, signed = Config.signed,
                               client = diag(item) })
    phase(item.id, "confirm", item.bytes)
    Net.request("POST", Kern.config.recPath .. "/" .. item.id .. "/done", meta, function(ok, status)
      if ok then success(); return confirmed(item) end
      if status == 409 then   -- Server fehlt etwas: neu abgleichen, Datei bleibt
        success()
        item.next = nil
        Outbox.active = nil
        save()
        return
      end
      fail(item, status, 0, 0)  -- alles andere: Datei und Eintrag bleiben, später neu versuchen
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
  Net.request("POST", Kern.config.interactionPath, body, function(ok, status)
    -- Spec 044: 410 = Karte gibt es nicht mehr: verwerfen, nicht wiederholen. Andere 4xx (außer 408/429)
    -- ändern sich durch Wiederholen nicht und blockierten sonst den ganzen Puffer.
    local final = status and status >= 400 and status < 500 and status ~= 408 and status ~= 429
    if not ok and not final then return fail(item, status) end
    success()
    removeItem(item)
    Outbox.active = nil
    if status == 410 then
      Outbox.info = "Karte nicht mehr aktuell"
      if Kern.config.onInteractionGone then Kern.config.onInteractionGone(item.card) end
    elseif not ok then
      Outbox.info = "nicht gesendet (" .. tostring(status) .. ")"
    end
    save()
  end)
end

-- Nächster Eintrag: Interaktionen in ihrer Reihenfolge, dann die neueste Aufnahme (Spec 048)
function Outbox.next()
  local rec = nil
  for _, it in ipairs(Outbox.items) do
    if it.kind ~= "rec" then return it end
    rec = it
  end
  return rec
end

-- Wird jeden Frame aufgerufen; startet höchstens eine Anfrage.
function Outbox.update()
  if Net.busy then return end
  if Netztest and Netztest.running then return end
  if now() < Outbox.retryAt then return end
  if Outbox.retrying then
    Outbox.retrying = false
    if Net.wake then Net.wake() end
  end
  if Outbox.diag and Outbox.backoff == 2 then   -- erst, wenn wieder eine Anfrage durchging
    local body = Outbox.diag
    Outbox.diag = nil
    Net.request("POST", Kern.config.diagPath, body, function() end)
    return
  end
  if #Outbox.items == 0 then return end
  local item = Outbox.next()
  Outbox.active = item
  if item.kind == "rec" then stepRecording(item) else stepChoice(item) end
end
