"""Netz des Kerns: gehaltene Verbindung (net.lua), Lesezeit, Backoff, alte Einträge, Reihenfolge,
Diagnose, Upload über die TCP-API mit Fortschritt und Rückfall (nettcp.lua). Ohne lupa übersprungen."""
import json
import re

import pytest

from umgebung import capture, run  # noqa: F401


KEY = re.compile(r"[a-z_][a-z0-9_]{0,15}")


def calls(g):
    return [g.CALLS[i] for i in range(1, len(g.CALLS) + 1)]


def test_connection_reused_with_keepalive(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    assert g.Net.request("GET", "/a", None, cb) is True
    c = g.HTTP.conns[1]
    assert c.keepAlive is True and g.Net.busy is True
    assert g.Net.request("GET", "/b", None, cb) is False          # eine Anfrage gleichzeitig
    c.respond(c, 200, '{"x":1}')
    assert g.Net.busy is False and g.GOT[1].ok is True and g.GOT[1].body == '{"x":1}'
    g.NOW = 5000
    g.Net.request("PUT", "/rec/r1/chunk/0", "abc", cb)
    c.respond(c, 200, "{}")
    assert g.Net.opened == 1 and len(g.HTTP.conns) == 1 and c.closed == 0
    assert [c.requests[i].method for i in (1, 2)] == ["GET", "PUT"]
    # anderer Server (neu gekoppelt): alte Verbindung zu, neue auf
    g.Config.server = "other.invalid"
    g.Net.request("GET", "/a", None, cb)
    assert g.Net.opened == 2 and c.closed == 1 and g.HTTP.conns[2].server == "other.invalid"


def test_connection_dropped_after_error_close_idle_and_watchdog(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st) GOT[#GOT + 1] = {ok = ok, st = st} end")
    g.Net.request("GET", "/a", None, cb)
    c1 = g.HTTP.conns[1]
    c1.serverClose(c1)                                  # Abbruch mitten in der Anfrage
    assert g.GOT[1].ok is False and g.GOT[1].st == 0 and g.Net.busy is False
    g.Net.request("GET", "/a", None, cb)
    assert g.Net.opened == 2
    c2 = g.HTTP.conns[2]
    c2.respond(c2, 0, "")                              # Status 0: Fehler, Verbindung weg
    assert g.GOT[2].ok is False and c2.closed == 1
    g.Net.request("GET", "/a", None, cb)
    c3 = g.HTTP.conns[3]
    c3.respond(c3, 503, "")                            # HTTP-Fehler: Verbindung bleibt brauchbar
    g.Net.request("GET", "/a", None, cb)
    assert g.Net.opened == 3
    c3.respond(c3, 200, "{}")
    c3.serverClose(c3)                                 # Server schließt im Leerlauf
    g.Net.request("GET", "/a", None, cb)
    assert g.Net.opened == 4
    c4 = g.HTTP.conns[4]
    c4.respond(c4, 200, "{}")
    g.NOW = 21000                                      # länger als 20 s unbenutzt
    g.Net.request("GET", "/a", None, cb)
    assert g.Net.opened == 5 and c4.closed == 1
    g.NOW = 90000                                      # kein Callback: Wächter
    g.Net.update()
    assert g.Net.busy is False and g.GOT[len(g.GOT)].ok is False
    assert g.Net.lastError == "Zeitüberschreitung"


def test_read_timeout_30s_and_response_collected_while_arriving(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    g.Net.request("GET", "/rec/probe?n=70000", None, cb)
    c = g.HTTP.conns[1]
    assert c.readTimeout == 30 and g.Net.READ_TIMEOUT_S == 30      # SDK-Vorgabe wäre 1 s
    c.body = "a" * 40000
    c.onData()                                                      # Daten kommen in Teilen an
    assert c.body == ""
    c.respond(c, 200, "b" * 30000)
    assert g.GOT[1].ok is True and len(g.GOT[1].body) == 70000 and g.GOT[1].body.startswith("aaa")


def test_status_0_without_error_is_failure(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st) GOT[#GOT + 1] = {ok = ok, st = st} end")
    g.Net.request("PUT", "/rec/x/chunk/0", "abc", cb)
    c = g.HTTP.conns[1]
    c.respond(c, 0, "")
    assert g.GOT[1].ok is False and g.GOT[1].st == 0 and c.closed == 1


def test_backoff_capped_at_20s_and_wifi_woken(env):
    g = capture(env)
    g.FILES["rec/b1.raw"] = "b" * 1000
    g.Outbox.addRecording("b1", 1000, 8820)
    seen = []
    for k in range(8):
        g.NOW = 100000 * (k + 1)
        g.Outbox.update()
        g.CALLS[len(g.CALLS)].cb(False, 0, None)
        seen.append((g.Outbox.retryAt - g.NOW) // 1000)
    assert seen == [2, 4, 8, 16, 20, 20, 20, 20] and g.Outbox.BACKOFF_MAX == 20
    assert g.SETENABLED == 7                                        # vor jedem neuen Versuch (nicht vor dem ersten)


def drive(env, have, steps=40):
    g = capture(env)
    puts, meta = [], None
    for _ in range(steps):
        n = len(g.CALLS)
        g.Outbox.retryAt = 0
        g.Outbox.update()
        if len(g.CALLS) == n:
            break
        call = g.CALLS[len(g.CALLS)]
        if call.method == "GET":
            call.cb(True, 200, json.dumps({"have": have, "status": "uploading"}))
        elif call.method == "PUT":
            puts.append((call.path, call.body))
            call.cb(True, 200, "{}")
        elif call.path.endswith("/done"):
            meta = json.loads(call.body)
            call.cb(True, 200, "{}")
        else:
            call.cb(True, 200, "{}")
    return puts, meta


def legacy(env, rid, data, chunks):
    g = env.globals()
    run(env, f'FILES["rec/{rid}.raw"] = nil')
    g.FILES[f"rec/{rid}.raw"] = data
    g.Outbox["items"] = env.table_from([env.table_from({"kind": "rec", "id": rid, "chunks": chunks, "rate": 8820})])


def test_legacy_remainder_goes_as_one_chunk_with_next_index(env):
    """0.5 hat 15 von 33 Chunks zu 8 KB geschafft: der Rest geht als Chunk 15, done meldet chunks = 16."""
    g = env.globals()
    data = "".join(chr(65 + (i // 8192) % 26) for i in range(265000))
    legacy(env, "alt", data, 33)
    puts, meta = drive(env, list(range(15)))
    assert [p for p, _ in puts] == ["/rec/alt/chunk/15"]
    assert puts[0][1] == data[15 * 8192:]
    assert meta["chunks"] == 16
    assert g.FILES["rec/alt.raw"] is None and len(g.Outbox["items"]) == 0


def test_legacy_remainder_over_512k_is_split(env):
    data = "x" * 600000
    legacy(env, "gross", data, 74)
    puts, meta = drive(env, [0])
    assert [p for p, _ in puts] == ["/rec/gross/chunk/1", "/rec/gross/chunk/2"]
    assert [len(b) for _, b in puts] == [524288, 600000 - 8192 - 524288]
    assert "".join([data[:8192]] + [b for _, b in puts]) == data and meta["chunks"] == 3


def test_legacy_not_merged_if_server_has_chunks_behind_gap(env):
    data = "y" * 40000
    legacy(env, "luecke", data, 5)
    puts, _ = drive(env, [0, 1, 3])
    assert [len(b) for _, b in puts][:1] == [8192] and puts[0][0] == "/rec/luecke/chunk/2"


def test_newest_recording_first_interactions_before(env):
    g = capture(env)
    for rid in ("alt", "mitte", "neu"):
        g.FILES[f"rec/{rid}.raw"] = rid * 100
        g.Outbox.addRecording(rid, len(rid) * 100, 8820)
    g.Outbox["items"][1].next = 0                                   # angefangen, z. B. vor einem Fehler
    g.Outbox.addChoice(7, "ja")
    order = []
    for _ in range(20):
        n = len(g.CALLS)
        g.Outbox.retryAt = 0
        g.Outbox.update()
        if len(g.CALLS) == n:
            break
        c = g.CALLS[len(g.CALLS)]
        order.append(c.method + " " + c.path)
        if c.method == "GET":
            c.cb(True, 200, json.dumps({"have": [], "status": "uploading"}))
        else:
            c.cb(True, 200, "{}")
    assert order == ["POST /interaction",
                     "GET /rec/neu", "PUT /rec/neu/chunk/0", "POST /rec/neu/done",
                     "GET /rec/mitte", "PUT /rec/mitte/chunk/0", "POST /rec/mitte/done",
                     "PUT /rec/alt/chunk/0", "POST /rec/alt/done"]       # angefangene setzt fort


def test_upload_fail_diag_at_most_once_per_minute(env):
    g = capture(env)
    g.FILES["rec/f1.raw"] = "f" * 3000
    g.Outbox.addRecording("f1", 3000, 8820)
    g.Outbox.update()
    g.CALLS[1].cb(True, 200, json.dumps({"have": [], "status": "uploading"}))
    g.Net.lastError = "Zeit<über>schreitung lang"
    for t in (1000, 10000, 30000):
        g.NOW = t
        g.Outbox.retryAt = 0
        g.Outbox.update()
        g.CALLS[len(g.CALLS)].cb(False, 0, None)
    g.Outbox.backoff = 2                                            # Netz wieder da
    g.Outbox.retryAt = 0
    g.Outbox.update()
    diags = [c for c in calls(g) if c.path == "/rec/diag"]
    assert len(diags) == 1
    d = json.loads(diags[0].body)
    assert set(d) == {"why", "status", "err", "ms", "kb", "try", "weg"} and d["why"] == "upload_fail"
    assert d["err"] == "Zeitberschreitun" and all(KEY.fullmatch(k) for k in d)
    diags[0].cb(True, 200, "{}")
    g.NOW = 95000                                                   # nach einer Minute wieder erlaubt
    g.Outbox.retryAt = 0
    g.Outbox.update()
    g.CALLS[len(g.CALLS)].cb(False, 0, None)
    g.Outbox.backoff, g.Outbox.retryAt = 2, 0
    g.Outbox.update()
    assert len([c for c in calls(g) if c.path == "/rec/diag"]) == 2


def tcp_send(env, rid, data):
    """Aufnahme bis zum TCP-PUT fahren; liefert die TCP-Verbindung (open noch offen)."""
    g = capture(env)
    g.Config.uploadTcp = True
    g.FILES[f"rec/{rid}.raw"] = data
    g.Outbox.addRecording(rid, len(data), 8820)
    g.Outbox.update()
    g.CALLS[1].cb(True, 200, json.dumps({"have": [], "status": "uploading"}))
    g.Outbox.update()
    return g


def test_tcp_request_is_wellformed_http_and_progress_grows(env):
    data = "".join(chr(97 + i % 26) for i in range(20000))
    g = tcp_send(env, "t1", data)
    c = g.TCP.conns[1]
    assert c.server == "example.invalid" and c.port == 443 and c.ssl is True and g.Net.busy is True
    assert g.NetTcp.progress() is None                              # noch nicht offen
    g.NOW = 400
    c.openCb(True)
    progress = []
    for _ in range(20):
        g.NetTcp.update()
        p = g.NetTcp.progress()
        progress.append(p)
        c.tick(c)
        if p == 1 and g.NetTcp.progress() == 1:
            break
    assert progress[0] < progress[1] < progress[2] and progress == sorted(progress)
    raw = c.data(c)
    head, body = raw.split("\r\n\r\n", 1)
    lines = head.split("\r\n")
    assert lines[0] == "PUT /rec/t1/chunk/0 HTTP/1.1"
    assert set(lines[1:]) == {"Host: example.invalid", "X-Token: pkd_test", "User-Agent: Playdate-Kern",
                              "Content-Type: application/octet-stream", f"Content-Length: {len(data)}",
                              "Connection: close"}
    assert body == data
    c.reply(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 18\r\n\r\n")
    g.NetTcp.update()
    assert g.Net.busy is True                                       # Körper fehlt noch
    c.reply(c, '{"ok": true, "n":0}'[:18])
    g.NetTcp.update()
    assert g.Net.busy is False and c.closed == 1
    assert g.Outbox["items"][1].next == 1
    g.Outbox.update()
    meta = json.loads(g.CALLS[len(g.CALLS)].body)
    assert meta["client"]["weg"] == "tcp" and meta["client"]["conn_ms"] == 400


def test_tcp_response_until_close_and_timeout(env):
    g = tcp_send(env, "t2", "z" * 100)
    c = g.TCP.conns[1]
    c.openCb(True)
    for _ in range(3):
        g.NetTcp.update()
        c.tick(c)
    g.NetTcp.update()
    c.reply(c, "HTTP/1.1 503 Busy\r\n\r\n")                         # ohne Content-Length: bis der Server schließt
    g.NetTcp.update()
    assert g.Net.busy is True
    c.onClosed()
    g.NetTcp.update()
    assert g.Net.busy is False and g.Outbox.status("t2").state == "later"
    # zweiter Versuch (vorher geht die Fehler-Diagnose raus): keine Antwort → nach 30 s gescheitert
    g.Outbox.retryAt, g.Outbox.backoff = 0, 2
    g.Outbox.update()
    assert g.CALLS[len(g.CALLS)].path == "/rec/diag"
    g.Outbox.update()
    c2 = g.TCP.conns[2]
    c2.openCb(True)
    for _ in range(3):
        g.NetTcp.update()
        c2.tick(c2)
    g.NetTcp.update()
    g.NOW = g.NOW + 31000
    g.NetTcp.update()
    assert g.Net.busy is False and g.NetTcp.lastError == "keine Antwort"


@pytest.mark.parametrize("how", ["new", "open"])
def test_tcp_open_or_tls_fails_falls_back_to_http(env, how):
    g = env.globals()
    g.TCP.newFails = how == "new"
    g = tcp_send(env, "t3", "q" * 500)
    if how == "open":
        c = g.TCP.conns[1]
        c.openCb(False, "TLS")
        assert c.closed == 1
    assert g.Net.busy is False and g.Outbox["items"][1].noTcp is True
    g.Outbox.update()                                               # gleich noch einmal, jetzt über HTTP
    put = g.CALLS[len(g.CALLS)]
    assert put.method == "PUT" and put.path == "/rec/t3/chunk/0" and len(put.body) == 500
    put.cb(True, 200, "{}")
    g.Outbox.update()
    meta = json.loads(g.CALLS[len(g.CALLS)].body)
    assert meta["client"]["weg"] == "tcp_http"


def test_all_recordings_over_one_connection_then_held_60s_and_closed(env):
    """Alle offenen Aufnahmen über dieselbe Verbindung (echtes Net mit HTTP-Attrappe), danach 60 s halten,
    dann aktiv schließen."""
    g = env.globals()
    for rid in ("a1", "a2"):
        g.FILES[f"rec/{rid}.raw"] = "r" * 300
        g.Outbox.addRecording(rid, 300, 8820)
    for _ in range(12):
        g.NOW = g.NOW + 500
        g.Outbox.update()
        if not g.Net.busy:
            continue
        c = g.HTTP.conns[len(g.HTTP.conns)]
        last = c.requests[len(c.requests)]
        c.respond(c, 200, json.dumps({"have": [], "status": "uploading"}) if last.method == "GET" else "{}")
    assert len(g.Outbox["items"]) == 0 and g.Net.opened == 1 and len(g.HTTP.conns[1].requests) == 6
    c = g.HTTP.conns[1]
    t = g.NOW
    g.NOW = t + 50000
    g.Net.update()
    assert c.closed == 0 and g.Net.connected() is True              # nach dem Leeren: bis 60 s offen
    g.NOW = t + 61000
    g.Net.update()
    assert c.closed == 1 and g.Net.connected() is False             # dann zu (Akku)
    # ohne hold gilt wieder 20 s
    g.Net.request("GET", "/x", None, env.rt.eval("function() end"))
    c2 = g.HTTP.conns[2]
    c2.respond(c2, 200, "{}")
    g.NOW = g.NOW + 21000
    g.Net.update()
    assert c2.closed == 1


def test_done_reports_post_ms_from_end_of_recording(env):
    g = capture(env)
    g.FILES["rec/p1.raw"] = "p" * 200
    g.NOW = 10000
    g.Outbox.addRecording("p1", 200, 8820, 9000)                    # Aufnahme endete bei 9 s
    meta = None
    for _ in range(3):
        g.NOW = g.NOW + 700
        g.Outbox.update()
        c = g.CALLS[len(g.CALLS)]
        if c.path.endswith("/done"):
            meta = json.loads(c.body)
            break
        c.cb(True, 200, json.dumps({"have": [], "status": "uploading"}) if c.method == "GET" else "{}")
    assert meta["client"]["post_ms"] == 10000 + 3 * 700 - 9000 and len(meta["client"]) <= 8


# Spec 002: Empfang großer Antworten ohne Abschluss-Callback, Wächter ab letztem Stück, Net.info

def test_full_body_without_complete_callback_finishes_after_grace(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body, h) GOT[#GOT + 1] = {ok = ok, st = st, body = body, h = h} end")
    g.Net.request("GET", "/geraet/v1/paket/p/manifest.json", None, cb)
    c = g.HTTP.conns[1]
    assert g.Net.info().phase == "verbinden"
    c.status = 200
    c.headers = env.table_from({"Content-Length": "12608", "ETag": '"abc"'})
    c.body = "m" * 8000                       # erstes Stück, kein Request-Callback
    g.NOW = 1000
    g.Net.update()
    i = g.Net.info()
    assert i.phase == "body" and i.got == 8000 and i.want == 12608 and i.status == 200
    c.body = "m" * 4608
    g.NOW = 2000
    g.Net.update()                            # alles da, Gnadenfrist läuft
    assert g.Net.busy is True
    g.NOW = 3100
    g.Net.update()
    assert g.Net.busy is False and g.GOT[1].ok is True and len(g.GOT[1].body) == 12608
    assert g.Net.early == 1 and g.Net.last.phase == "fertig" and g.Net.last.early is True
    assert c.closed == 1                      # verworfen: ein später Callback träfe sonst die nächste Anfrage
    c.complete()                              # verspäteter Callback der alten Verbindung: ohne Wirkung
    assert len(g.GOT) == 1
    g.Net.request("GET", "/geraet/v1/paket/p/welt.json", None, cb)
    assert g.Net.opened == 2 and g.Net.busy is True


def test_watchdog_counts_from_last_received_chunk(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st} end")
    g.Net.request("GET", "/gross", None, cb)
    c = g.HTTP.conns[1]
    c.status = 200
    for k in range(1, 6):                     # 5 × 50 s, jedes Mal kommt etwas: kein Abbruch
        g.NOW = k * 50000
        c.body = "x" * 1000
        g.Net.update()
    assert g.Net.busy is True and g.Net.info().got == 5000
    g.NOW = 250000 + g.Net.WATCHDOG_MS + 1    # dann nichts mehr
    g.Net.update()
    assert g.Net.busy is False and g.GOT[1].ok is False
    last = g.Net.last
    assert last.phase == "fehler" and last.err == "Zeitüberschreitung" and last.got == 5000 and last.status == 200
    assert last.at == "body"
    assert c.closed == 1


def test_info_after_normal_completion(env):
    g = env.globals()
    cb = env.rt.eval("function() end")
    g.Net.request("GET", "/a", None, cb)
    c = g.HTTP.conns[1]
    g.NOW = 700
    c.respond(c, 200, "{}")
    i = g.Net.info()
    assert i.phase == "fertig" and i.got == 2 and i.ms == 700 and i.path == "/a" and i.early is False
