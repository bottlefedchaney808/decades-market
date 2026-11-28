"""Minimal CBOR decoder (RFC 8949 core types + tags) — enough for
WoW's C_EncodingUtil.SerializeCBOR output and LibCBOR-1.0 payloads.

Decoded mapping: maps -> dict, arrays -> list, byte strings -> bytes,
text -> str, tags -> {'__tag__': n, 'v': value}.
"""
from __future__ import annotations


class CBORError(Exception):
    pass


class CBORDecoder:
    def __init__(self, data: bytes):
        self.d = data
        self.i = 0
        self.n = len(data)

    def decode(self):
        v = self._item()
        return v

    def _arg(self, ai):
        d = self.d
        if ai < 24:
            return ai
        if ai == 24:
            v = d[self.i]
            self.i += 1
            return v
        if ai == 25:
            v = int.from_bytes(d[self.i:self.i + 2], "big")
            self.i += 2
            return v
        if ai == 26:
            v = int.from_bytes(d[self.i:self.i + 4], "big")
            self.i += 4
            return v
        if ai == 27:
            v = int.from_bytes(d[self.i:self.i + 8], "big")
            self.i += 8
            return v
        raise CBORError(f"indefinite/invalid length ai={ai} at {self.i}")

    def _item(self):
        d, n = self.d, self.n
        if self.i >= n:
            raise CBORError("truncated")
        ib = d[self.i]
        self.i += 1
        mt, ai = ib >> 5, ib & 31
        if mt == 0:  # unsigned
            return self._arg(ai)
        if mt == 1:  # negative
            return -1 - self._arg(ai)
        if mt == 2:  # byte string
            ln = self._arg(ai)
            v = d[self.i:self.i + ln]
            if len(v) != ln:
                raise CBORError("truncated bstr")
            self.i += ln
            return v
        if mt == 3:  # text string
            ln = self._arg(ai)
            v = d[self.i:self.i + ln]
            if len(v) != ln:
                raise CBORError("truncated tstr")
            self.i += ln
            return v.decode("utf-8", "replace")
        if mt == 4:  # array
            ln = self._arg(ai)
            return [self._item() for _ in range(ln)]
        if mt == 5:  # map
            ln = self._arg(ai)
            out = {}
            for _ in range(ln):
                k = self._item()
                if isinstance(k, bytes):
                    k = k.decode("utf-8", "surrogateescape")
                elif isinstance(k, list):
                    k = repr(k)
                out[k] = self._item()
            return out
        if mt == 6:  # tag
            tag = self._arg(ai)
            return {"__tag__": tag, "v": self._item()}
        # mt == 7 simple/float
        if ai < 20:
            return {"__simple__": ai}
        if ai == 20:
            return False
        if ai == 21:
            return True
        if ai == 22:
            return None
        if ai == 23:
            return None  # undefined
        if ai == 24:
            v = d[self.i]
            self.i += 1
            return {"__simple__": v}
        if ai == 25:  # half float
            h = int.from_bytes(d[self.i:self.i + 2], "big")
            self.i += 2
            return _half(h)
        if ai == 26:  # float32
            import struct
            v = struct.unpack(">f", d[self.i:self.i + 4])[0]
            self.i += 4
            return v
        if ai == 27:  # float64
            import struct
            v = struct.unpack(">d", d[self.i:self.i + 8])[0]
            self.i += 8
            return v
        if ai == 31:  # break
            raise CBORError("unexpected break")
        raise CBORError(f"bad simple ai={ai}")


def _half(h):
    import struct
    return struct.unpack(">e", h.to_bytes(2, "big"))[0]


def loads(data: bytes):
    return CBORDecoder(data).decode()
