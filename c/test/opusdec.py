"""PDOP-Decoder für den Prüfstand (ctypes gegen die System-libopus, Paket ``libopus0``).

Kleinste Fassung des Decoders, den der Server der App nutzt (dort ``server/opusdec.py``): PDOP v1 lesen,
Opus-Pakete dekodieren, Rückfall-Pakete (PCM, signed 8 Bit, halbe Rate) verdoppeln. ``quality.py`` nimmt
diese Datei, wenn ``OPUSDEC_DIR`` nicht auf einen anderen Decoder zeigt.

Format PDOP v1 (big-endian), siehe ``c/opusrec_core.h``:
``"PDOP" | u8 Version 1 | u8 Rahmen-ms | u32 Rate | u16 reserviert``, dann je Paket
``u16 Länge`` + Daten. Bit 15 der Länge: Rückfall-Paket mit PCM. Ein abgeschnittenes letztes Paket fällt weg.
Libopus-Pfad überschreiben: ``PDC_LIBOPUS=/pfad/libopus.so.0``.
"""
from __future__ import annotations

import ctypes
import ctypes.util
import os
import struct

MAGIC = b"PDOP"
HEADER = struct.Struct(">4sBBIH")
MAX_FRAME = 5760               # 120 ms bei 48 kHz, größtes Opus-Paket


class OpusError(ValueError):
    """Datei kaputt oder nicht dekodierbar."""


def _load():
    path = os.environ.get("PDC_LIBOPUS") or ctypes.util.find_library("opus") or "libopus.so.0"
    lib = ctypes.CDLL(path)
    lib.opus_decoder_create.restype = ctypes.c_void_p
    lib.opus_decoder_create.argtypes = [ctypes.c_int32, ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
    lib.opus_decode.restype = ctypes.c_int
    lib.opus_decode.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int32,
                                ctypes.POINTER(ctypes.c_int16), ctypes.c_int, ctypes.c_int]
    lib.opus_decoder_destroy.argtypes = [ctypes.c_void_p]
    return lib


def parse(data: bytes) -> tuple[int, int, list[tuple[bool, bytes]]]:
    """PDOP → (Rate, Rahmen-ms, [(ist_pcm, Daten)]). Abgeschnittenes Ende fällt weg."""
    if len(data) < HEADER.size:
        raise OpusError("Datei zu kurz")
    magic, ver, frame_ms, rate, _ = HEADER.unpack_from(data)
    if magic != MAGIC or ver != 1:
        raise OpusError("kein PDOP v1")
    if rate not in (8000, 12000, 16000, 24000, 48000) or not 2 <= frame_ms <= 120:
        raise OpusError("Rate oder Rahmen ungültig")
    packets, pos = [], HEADER.size
    while pos + 2 <= len(data):
        (n,) = struct.unpack_from(">H", data, pos)
        pcm, size = bool(n & 0x8000), n & 0x7FFF
        if pos + 2 + size > len(data):
            break
        packets.append((pcm, data[pos + 2:pos + 2 + size]))
        pos += 2 + size
    return rate, frame_ms, packets


def decode(data: bytes) -> tuple[bytes, int]:
    """PDOP → (PCM s16le mono, Rate)."""
    lib = _load()
    rate, frame_ms, packets = parse(data)
    err = ctypes.c_int(0)
    dec = lib.opus_decoder_create(rate, 1, ctypes.byref(err))
    if err.value != 0 or not dec:
        raise OpusError(f"Decoder: Fehler {err.value}")
    buf = (ctypes.c_int16 * MAX_FRAME)()
    out = bytearray()
    try:
        for pcm, payload in packets:
            if pcm:
                out += _pcm8_up(payload)
            else:
                n = lib.opus_decode(dec, payload, len(payload), buf, MAX_FRAME, 0)
                if n < 0:   # kaputtes Paket: Verlustverdeckung statt Abbruch
                    n = lib.opus_decode(dec, None, 0, buf, rate * frame_ms // 1000, 0)
                if n > 0:
                    out += bytes(memoryview(buf).cast("B")[: n * 2])
    finally:
        lib.opus_decoder_destroy(dec)
    return bytes(out), rate


def _pcm8_up(payload: bytes) -> bytes:
    """Rückfall-Paket: signed 8 Bit mit halber Rate → s16le, linear verdoppelt."""
    vals = [(b - 256 if b > 127 else b) << 8 for b in payload]
    out = bytearray()
    for i, v in enumerate(vals):
        nxt = vals[i + 1] if i + 1 < len(vals) else v
        out += struct.pack("<hh", v, (v + nxt) // 2)
    return bytes(out)
