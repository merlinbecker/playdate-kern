"""Sendepuffer (outbox.lua) und Aufnahme ohne C-Teil (recorder.lua): ein Upload am Stück, alte Einträge,
413, Datei bis zur Bestätigung, fehlende Datei, Rettung nach Absturz, Herunterrechnen. Ohne lupa übersprungen."""
import json
import re

import pytest

from umgebung import capture, drive, run


def test_recording_goes_in_one_request_with_diag(env):
    g = env.globals()
    g.FILES["rec/r1.raw"] = "x" * 265000
    g.Outbox.addRecording("r1", 265000, 8820)
    item = g.Outbox["items"][1]
    assert item.chunks == 1 and item.size == 265000
    sizes, meta = drive(env)
    assert sizes == [265000]                              # ein PUT /chunk/0 mit allem
    assert [g.CALLS[i].method for i in range(1, len(g.CALLS) + 1)] == ["GET", "PUT", "POST"]
    assert g.CALLS[2].path == "/rec/r1/chunk/0" and meta["chunks"] == 1 and meta["rate"] == 8820
    c = meta["client"]
    # Spec 049: kb und fails fallen weg (Größe kennt der Server, Fehlschläge gehen als upload_fail), dafür codec
    assert c["up_ms"] == 1000 and "kb" not in c and "fails" not in c and "chunks" not in c and len(c) <= 8
    # Spec 048: Anfragen, KB/s × 10 (265000 B in 1000 ms = 258,7 KB/s), Aufbau (GET ohne Zeit), Weg
    assert c["req"] == 1 and c["kbps"] == 2587 and c["conn_ms"] == 0 and c["weg"] == "http"
    assert len(c) <= 8 and all(re.fullmatch(r"[a-z_][a-z0-9_]{0,15}", k) for k in c)
    assert all(isinstance(v, int) and not isinstance(v, bool) for k, v in c.items() if k != "weg")
    assert len(g.Outbox["items"]) == 0 and g.FILES["rec/r1.raw"] is None
    assert g.Outbox.status("r1").state == "done"


@pytest.mark.parametrize("size,parts", [(None, [20000]), (32768, [20000])])
def test_legacy_items_upload_unchanged(env, size, parts):
    """Einträge aus 0.5 (ohne size = 8 KB) und aus dem ersten Stand von 0.6 (32 KB): Spec 048 schickt den
    ganzen Rest in einem Chunk."""
    g = env.globals()
    g.FILES["rec/old.raw"] = "y" * 20000
    entry = {"kind": "rec", "id": "old", "chunks": 3 if size is None else 1, "rate": 8820, "bytes": 20000}
    if size:
        entry["size"] = size
    g.Outbox["items"] = env.table_from([env.table_from(entry)])
    sizes, meta = drive(env)
    assert sizes == parts and meta["chunks"] == len(parts)
    assert g.FILES["rec/old.raw"] is None


def test_413_from_old_server_splits_into_32k(env):
    g = env.globals()
    g.FILES["rec/big.raw"] = "z" * 70000
    g.Outbox.addRecording("big", 70000, 8820)
    sizes, meta = drive(env, put_status=[413])
    assert sizes == [32768, 32768, 70000 - 65536] and meta["chunks"] == 3


def test_file_kept_until_done_confirmed_retry_with_backoff_and_restart(env):
    """Spec 047: RAW und Eintrag erst nach done mit 2xx weg; Fehlschläge mit wachsender Pause neu;
    der Eintrag steht im datastore und lädt nach einem Neustart weiter."""
    g = capture(env)
    g.FILES["rec/k1.raw"] = "k" * 5000
    g.Outbox.addRecording("k1", 5000, 8820)
    g.Outbox.update()
    g.CALLS[1].cb(True, 200, json.dumps({"have": [], "status": "uploading"}))
    g.Outbox.update()
    g.CALLS[2].cb(False, 0, None)                          # PUT scheitert: Netz weg
    assert g.Outbox.retryAt == 2000 and g.Outbox.backoff == 4
    assert g.FILES["rec/k1.raw"] is not None and len(g.Outbox["items"]) == 1
    g.Outbox.update()
    assert len(g.CALLS) == 2                               # Pause läuft noch
    g.NOW = 2000
    g.Outbox.update()
    assert g.SETENABLED == 1                               # Spec 048: WLAN vor dem neuen Versuch an
    g.CALLS[3].cb(True, 200, "{}")                         # PUT geht durch
    g.Outbox.update()
    diag = g.CALLS[4]                                      # Spec 048: Fehler-Diagnose, sobald Netz da ist
    assert diag.path == "/rec/diag"
    d = json.loads(diag.body)
    assert d["why"] == "upload_fail" and d["status"] == 0 and d["kb"] == 5 and d["try"] == 1 and len(d) <= 8
    diag.cb(True, 200, "{}")
    g.Outbox.update()
    assert g.CALLS[5].path == "/rec/k1/done"
    g.CALLS[5].cb(False, 503, "")                          # done scheitert (Server)
    assert g.Outbox.retryAt == 2000 + 2000 and g.Outbox.backoff == 4   # PUT ging durch: Pause wieder kurz
    assert g.FILES["rec/k1.raw"] is not None and g.Outbox.status("k1").state == "later"
    g.NOW = 6000
    g.Outbox.update()
    g.CALLS[6].cb(False, 400, "")                          # auch ein 4xx auf done löscht nichts
    assert g.FILES["rec/k1.raw"] is not None and len(g.Outbox["items"]) == 1
    # Neustart: Eintrag aus dem datastore, Stand beim Server neu abfragen
    g.Outbox["items"] = env.table_from([])
    g.Outbox.load()
    item = g.Outbox["items"][1]
    assert item.id == "k1" and item.next is None and item.size == 5000
    g.Outbox.retryAt = 0
    g.Outbox.backoff = 2
    g.Outbox.update()
    assert g.CALLS[7].method == "GET"
    g.CALLS[7].cb(True, 200, json.dumps({"have": [0], "status": "uploading"}))
    g.Outbox.update()
    assert g.CALLS[8].path == "/rec/k1/done"
    g.CALLS[8].cb(True, 200, "{}")
    assert g.FILES["rec/k1.raw"] is None and len(g.Outbox["items"]) == 0


def test_missing_file_does_not_block_buffer(env):
    g = capture(env)
    g.Outbox.addRecording("weg", 100, 8820)
    g.Outbox.addRecording("weg2", 100, 8820)
    g.FILES["rec/weg2.raw"] = "w" * 100
    g.Outbox.addChoice(5, "ja")
    g.Outbox.update()
    assert g.CALLS[1].path == "/interaction"              # Spec 048: Interaktionen vor Aufnahmen
    g.CALLS[1].cb(True, 200, "{}")
    g.Outbox.update()                                      # neueste Aufnahme zuerst: weg2
    assert g.CALLS[2].path == "/rec/weg2"
    g.FILES["rec/weg2.raw"] = None
    g.CALLS[2].cb(False, 0, None)
    g.Outbox.retryAt = 0
    g.Outbox.update()                                      # weg2 fehlt jetzt: raus, Puffer läuft weiter
    assert len(g.Outbox["items"]) == 1 and g.Outbox.info == "Aufnahme fehlt"
    g.Outbox.update()
    assert len(g.Outbox["items"]) == 0


def test_recover_after_crash(env):
    """Nach einem Absturz: WAV ohne Eintrag wird neu verarbeitet, RAW ohne Eintrag kommt in den Puffer,
    ein WAV neben einem schon gepufferten RAW fällt weg."""
    g = env.globals()
    run(env, 'FILES["rec/a1.wav"] = string.rep("H", 44) .. string.rep(string.char(130), 50)')
    g.FILES["rec/a1.raw"] = "halb"
    g.FILES["rec/b2.raw"] = "r" * 300
    g.FILES["rec/c3.raw"] = "c" * 10
    g.FILES["rec/c3.wav"] = "H" * 44
    g.Outbox.addRecording("c3", 10, 8820)
    assert g.Recorder.recover() == 2
    while g.Recorder.processing:
        g.Recorder.update()
    ids = sorted(g.Outbox["items"][i].id for i in range(1, len(g.Outbox["items"]) + 1))
    assert ids == ["a1", "b2", "c3"]
    # Spec 049: leise Aufnahme normalisiert (Spitze 2 → Verstärkung höchstens x8: 128 + 2·8 = 144)
    assert env.rt.eval('FILES["rec/a1.raw"] == string.rep(string.char(144), 10)') is True
    assert g.FILES["rec/a1.wav"] is None and g.FILES["rec/c3.wav"] is None


def downsample(env, data, step, signed):
    """Bytes als Lua-String (ohne Umweg über Python-Strings) durch Recorder.downsample schicken."""
    f = env.rt.eval("""function(t, step, signed)
      local o = {}
      for i = 1, #t do o[i] = string.char(t[i]) end
      local out = {}
      local n = Recorder.downsample(table.concat(o), 1, step, signed,
        function(b) for _, v in ipairs(b) do out[#out + 1] = v end end, nil)
      return n, out
    end""")
    n, out = f(env.table_from(list(data)), step, signed)
    out = env.from_lua(out) or []
    assert n == len(out)
    return out


def test_downsample_averages_unsigned(env):
    assert downsample(env, [128, 130, 132, 134, 136, 0, 0, 0, 0, 1, 255, 255], 5, False) == [132, 0]
    assert downsample(env, [10, 11, 13, 200, 200, 201], 3, False) == [11, 200]  # 34/3 = 11,3; 601/3 = 200,3
    # Rauschen um die Mitte wird glatt: abwechselnd 128 ± 50 → 128 bzw. 138 (Rest der ungeraden Zahl)
    assert downsample(env, [178, 78, 178, 78, 128], 5, False) == [128]


def test_downsample_averages_signed(env):
    # -1, -1, 1, 1, -2 → -0,4 → 0;  -128 ×5 → 0x80;  100, 100, 101, 101, 101 → 100,6 → 101
    assert downsample(env, [0xFF, 0xFF, 1, 1, 0xFE, 0x80, 0x80, 0x80, 0x80, 0x80, 100, 100, 101, 101, 101], 5, True) \
        == [0, 0x80, 101]
    assert downsample(env, [0xF6, 0xF6, 0xF5], 3, True) == [0xF6]   # -10, -10, -11 → -10,3 → -10
