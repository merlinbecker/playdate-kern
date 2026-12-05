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


# Spec 003: Teilabruf mit Range über die gehaltene Verbindung

def _range_server(env, data, etag='"e1"', ranges=True):
    """Beantwortet die letzte Anfrage der ersten Verbindung wie der Server (206 bzw. 200)."""
    g = env.globals()

    def answer():
        c = g.HTTP.conns[len(g.HTTP.conns)]
        req = c.requests[len(c.requests)]
        h = dict(req.headers) if req.headers else {}
        rng = h.get("Range")
        if ranges and rng:
            a, b = (int(x) for x in rng.removeprefix("bytes=").split("-"))
            b = min(b, len(data) - 1)
            c.headers = env.table_from({"Content-Range": f"bytes {a}-{b}/{len(data)}", "ETag": etag,
                                        "Content-Length": str(b - a + 1)})
            c.respond(c, 206, data[a:b + 1])
        else:
            c.headers = env.table_from({"ETag": etag, "Content-Length": str(len(data))})
            c.respond(c, 200, data)
        return h
    return answer


def test_fetch_in_parts_assembles_and_checks_length(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body, h) GOT[#GOT + 1] = {ok = ok, st = st, body = body, h = h} end")
    data = "".join(chr(65 + i % 26) for i in range(20000))
    answer = _range_server(env, data)
    assert g.Net.fetch("/p/gross.json", cb, env.table_from({"If-None-Match": '"alt"'})) is True
    assert g.Net.busy is True and g.Net.request("GET", "/x", None, cb) is False
    h1 = answer()
    assert h1["Range"] == "bytes=0-8191" and h1["If-None-Match"] == '"alt"' and "If-Range" not in h1
    assert g.Net.busy is True                        # reserviert zwischen den Teilen
    i = g.Net.info()
    assert i.got == 8192 and i.want == 20000 and i.path == "/p/gross.json"
    g.Net.update()                                   # zweiter Teil aus Net.update
    h2 = answer()
    assert h2["Range"] == "bytes=8192-16383" and h2["If-Range"] == '"e1"' and "If-None-Match" not in h2
    g.Net.update()
    answer()
    assert g.Net.busy is False and len(g.GOT) == 1
    r = g.GOT[1]
    assert r.ok is True and r.st == 200 and r.body == data
    assert g.Net.header(r.h, "ETag") == '"e1"' and g.Net.header(r.h, "Content-Length") == "20000"
    assert g.Net.opened == 1 and len(g.HTTP.conns[1].requests) == 3   # eine Verbindung für alle Teile
    assert g.Net.last.got == 20000 and g.Net.last.want == 20000


def test_fetch_without_range_support_and_304(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    _range_server(env, "abc", ranges=False)
    g.Net.fetch("/p/a.json", cb)
    _range_server(env, "abc", ranges=False)()
    assert g.GOT[1].ok is True and g.GOT[1].st == 200 and g.GOT[1].body == "abc"
    g.Net.fetch("/p/a.json", cb, env.table_from({"If-None-Match": '"e1"'}))
    c = g.HTTP.conns[1]
    c.respond(c, 304, "")
    assert g.GOT[2].ok is False and g.GOT[2].st == 304 and g.Net.busy is False


def test_fetch_retries_part_then_fails_with_totals(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st} end")
    data = "x" * 12608
    answer = _range_server(env, data)
    g.Net.fetch("/p/manifest.json", cb)
    answer()                                         # erster Teil gut
    for k in range(g.Net.PART_TRIES):
        g.Net.update()
        c = g.HTTP.conns[len(g.HTTP.conns)]
        c.respond(c, 0, "")                          # zweiter Teil scheitert
    assert len(g.GOT) == 1 and g.GOT[1].ok is False and g.GOT[1].st == 0 and g.Net.busy is False
    assert g.Net.last.got == 8192 and g.Net.last.want == 12608 and g.Net.last.path == "/p/manifest.json"
    # zweiter Versuch nach Wiederholung: geht durch
    g.Net.fetch("/p/manifest.json", cb)
    answer()
    g.Net.update()
    answer()
    assert g.GOT[2].ok is True


def test_fetch_file_changed_midway_takes_full_200(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    _range_server(env, "a" * 10000)
    g.Net.fetch("/p/w.json", cb)
    _range_server(env, "a" * 10000)()
    g.Net.update()
    _range_server(env, "neu", etag='"e2"', ranges=False)()   # If-Range passt nicht: ganze neue Datei
    assert g.GOT[1].ok is True and g.GOT[1].body == "neu"


# Spec 004: Stillstand im Teilabruf, Schluss-Modus, Schließen als Ende eines Teils

def _head_only(env, data, n, close=False):
    """Letzte Anfrage: Kopf (206, Content-Range des verlangten Teils) und nur n Bytes Körper, kein Abschluss.
    close: danach schließt der Server die Verbindung."""
    g = env.globals()
    c = g.HTTP.conns[len(g.HTTP.conns)]
    req = c.requests[len(c.requests)]
    h = dict(req.headers)
    a, b = (int(x) for x in h["Range"].removeprefix("bytes=").split("-"))
    b = min(b, len(data) - 1)
    c.status = 206
    c.headers = env.table_from({"Content-Range": f"bytes {a}-{b}/{len(data)}", "ETag": '"e1"',
                                "Content-Length": str(b - a + 1)})
    c.body = data[a:a + n]
    if close:
        c.serverClose(c)
    return c, h


def test_fetch_part_stalls_then_continues_with_connection_close(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    data = "".join(chr(65 + i % 26) for i in range(20000))
    answer = _range_server(env, data)
    assert g.Net.STALL_MS == 4000 and g.Net.closeParts is False
    g.Net.fetch("/p/gross.json", cb)
    c1, h1 = _head_only(env, data, 6656)
    assert "Connection" not in h1 and c1.keepAlive is True
    g.NOW = 1000
    g.Net.update()                                   # Kopf und 6656 Bytes da, dann nichts mehr
    assert g.Net.busy is True and g.Net.info().got == 6656
    g.NOW = 1000 + g.Net.STALL_MS                    # noch nicht
    g.Net.update()
    assert g.Net.info().part == 1
    g.NOW = 1000 + g.Net.STALL_MS + 1
    g.Net.update()                                   # Stillstand: Teil endet mit dem Empfangenen
    assert c1.closed == 1 and g.Net.early == 0 and len(g.GOT) == 0
    i = g.Net.info()
    assert i.got == 6656 and i.stalls == 1 and i.close is True and g.Net.closeParts is True
    g.Net.update()                                   # nächster Teil ab dem tatsächlichen Stand
    c2 = g.HTTP.conns[2]
    assert c2.keepAlive is False
    h2 = answer()
    assert h2["Range"] == "bytes=6656-14847" and h2["Connection"] == "close" and h2["If-Range"] == '"e1"'
    assert c2.closed == 1                            # Schluss-Modus: Verbindung nicht gehalten
    g.Net.update()
    h3 = answer()
    assert g.HTTP.conns[3].keepAlive is False and h3["Connection"] == "close" and h3["Range"] == "bytes=14848-23039"
    assert len(g.GOT) == 1 and g.GOT[1].ok is True and g.GOT[1].st == 200 and g.GOT[1].body == data
    last = g.Net.last
    assert last.got == 20000 and last.want == 20000 and last.stalls == 1 and last.close is True
    assert g.Net.opened == 3 and g.Net.busy is False
    # Net.closeParts: der nächste Abruf startet gleich im Schluss-Modus
    g.Net.fetch("/p/klein.json", cb)
    c4 = g.HTTP.conns[4]
    h4 = _range_server(env, "kurz")()
    assert c4.keepAlive is False and h4["Connection"] == "close"
    assert g.GOT[2].ok is True and g.GOT[2].body == "kurz"
    assert g.Net.last.stalls == 0 and g.Net.last.close is True


def test_fetch_server_close_after_full_part_is_success(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    data = "z" * 10000
    g.Net.closeParts = True
    g.Net.fetch("/p/w.json", cb)
    c1, h1 = _head_only(env, data, 8192, close=True)  # ganzer Teil, dann schließt der Server
    assert h1["Connection"] == "close" and c1.keepAlive is False
    assert len(g.GOT) == 0 and g.Net.info().got == 8192 and g.Net.info().stalls == 0
    g.Net.update()
    _head_only(env, data, 1808, close=True)
    assert len(g.GOT) == 1 and g.GOT[1].ok is True and g.GOT[1].body == data
    assert g.Net.last.stalls == 0 and g.Net.last.close is True and g.Net.last.phase == "fertig"
    # Schließen mitten im Teil: kürzerer Teil, weiter ab dem Stand
    g.Net.fetch("/p/w.json", cb)
    _head_only(env, data, 5000, close=True)
    g.Net.update()
    assert g.HTTP.conns[len(g.HTTP.conns)].requests[1].headers["Range"] == "bytes=5000-13191"
    _range_server(env, data)()
    assert g.GOT[2].ok is True and g.GOT[2].body == data and g.Net.last.stalls == 1


def test_fetch_stall_without_body_retries_then_fails(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    data = "y" * 12608
    g.Net.fetch("/p/manifest.json", cb)
    t = 0
    for k in range(g.Net.PART_TRIES):
        if k:
            g.Net.update()                           # Wiederholung aus Net.update
        _, h = _head_only(env, data, 0)
        assert h["Range"] == "bytes=0-8191"
        if k:
            assert h["Connection"] == "close"
        t += 1000
        g.NOW = t
        g.Net.update()                               # Kopf da, kein Byte Körper
        t += g.Net.STALL_MS + 1
        g.NOW = t
        g.Net.update()
    assert len(g.GOT) == 1 and g.GOT[1].ok is False and g.GOT[1].st == 0 and g.Net.busy is False
    last = g.Net.last
    assert last.err == "Stillstand" and last.phase == "fehler" and g.Net.lastError == "Stillstand"
    assert last.stalls == g.Net.PART_TRIES and last.close is True and last.got == 0 and last.want == 12608


def test_fetch_short_200_is_not_passed_on(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    g.Net.fetch("/p/a.json", cb)                     # Server ohne Ranges, Antwort bleibt stehen
    c = g.HTTP.conns[1]
    c.status, c.body = 200, "a" * 6000
    c.headers = env.table_from({"Content-Length": "9000", "ETag": '"e1"'})
    g.Net.update()
    g.NOW = g.Net.STALL_MS + 1
    g.Net.update()
    assert len(g.GOT) == 0 and g.Net.info().stalls == 1
    g.Net.update()
    _range_server(env, "a" * 9000, ranges=False)()
    assert g.GOT[1].ok is True and len(g.GOT[1].body) == 9000


def test_request_not_ended_by_stall_and_close_stays_error(env):
    g = env.globals()
    run(env, "GOT = {}")
    cb = env.rt.eval("function(ok, st, body) GOT[#GOT + 1] = {ok = ok, st = st, body = body} end")
    g.Net.closeParts = True                          # gilt nur für Teilabrufe
    g.Net.request("GET", "/gross", None, cb)
    c = g.HTTP.conns[1]
    assert c.keepAlive is True and "Connection" not in dict(c.requests[1].headers)
    c.status, c.body = 200, "x" * 6656
    c.headers = env.table_from({"Content-Length": "8192"})
    g.Net.update()
    g.NOW = g.Net.STALL_MS * 3                       # Stillstand: kein Abbruch, nur der Wächter
    g.Net.update()
    assert g.Net.busy is True and len(g.GOT) == 0
    i = g.Net.info()
    assert i.stalls is None and i.close is None
    g.NOW = g.Net.WATCHDOG_MS + 1
    g.Net.update()
    assert g.GOT[1].ok is False and g.Net.lastError == "Zeitüberschreitung"
    g.Net.request("GET", "/gross", None, cb)
    c2 = g.HTTP.conns[2]
    c2.status, c2.body = 200, "x" * 100
    c2.serverClose(c2)                               # Schließen bleibt bei Net.request ein Fehler
    assert len(g.GOT) == 2 and g.GOT[2].ok is False and g.Net.busy is False
