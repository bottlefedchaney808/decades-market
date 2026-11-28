r"""Parse WoW SavedVariables files (Lua 5.1 table syntax) into Python objects.

Handles the subset produced by the game client: nested tables with ["k"]=v
and {v,v} list forms, numbers (dec/hex/exp/neg), strings (single/double
quoted, Lua escape sequences incl. \z and binary bytes), true/false/nil.
"""
from __future__ import annotations

import re
import sys

_ESC = {
    "a": 7, "b": 8, "f": 12, "n": 10, "r": 13, "t": 9, "v": 11,
    "\\": 92, '"': 34, "'": 39, "\n": 10,
}

class ParseError(Exception):
    def __init__(self, msg, pos):
        super().__init__(f"{msg} at byte {pos}")
        self.pos = pos


_NUM = re.compile(rb"[+-]?(?:0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)[lL]?")

_IDENT = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*")


class LuaSVParser:
    # data is bytes: string values decode to str via latin-1-safe handling
    # (raw bytes preserved as-is in str via surrogateescape downstream)
    def __init__(self, data: bytes):
        self.d = data
        self.i = 0
        self.n = len(data)

    def parse(self):
        """Parse a sequence of top-level `NAME = value` assignments."""
        out = {}
        while True:
            self._ws()
            if self.i >= self.n:
                break
            m = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*").match(self.d, self.i)
            if not m:
                raise ParseError("expected assignment name", self.i)
            self.i = m.end()
            self._ws()
            if self.d[self.i:self.i + 1] != b"=":
                raise ParseError("expected '='", self.i)
            self.i += 1
            self._ws()
            out[m.group().decode()] = self._value()
            self._ws_optional_sep()
        return out

    def _ws_optional_sep(self):
        self._ws()
        if self.i < self.n and self.d[self.i:self.i + 1] in (b";", b","):
            self.i += 1
            self._ws()

    def _ws(self):
        d, n = self.d, self.n
        i = self.i
        while i < n:
            c = d[i]
            if c in (9, 10, 13, 32):
                i += 1
            elif c == 45 and d[i + 1:i + 2] == b"-":  # -- comment
                if d[i + 2:i + 4] == b"[[" or d[i + 2:i + 5] == b"--[":
                    # long comment --[[ ... ]]
                    lm = re.compile(rb"--\[(=*)\[").match(d, i)
                    if lm:
                        close = (b"]" + lm.group(1) + b"]")
                        j = d.find(close, lm.end())
                        i = n if j < 0 else j + len(close)
                        continue
                j = d.find(b"\n", i)
                i = n if j < 0 else j + 1
            else:
                break
        self.i = i

    def _value(self):
        self._ws()
        d, i, n = self.d, self.i, self.n
        if i >= n:
            raise ParseError("unexpected end", i)
        c = d[i:i + 1]
        if c == b"{":
            return self._table()
        if c in (b'"', b"'"):
            return self._string(c)
        lm = re.compile(rb"\[(=*)\[").match(d, i)
        if lm:  # long-bracket string
            close = b"]" + lm.group(1) + b"]"
            j = d.find(close, lm.end())
            if j < 0:
                raise ParseError("unterminated long string", i)
            body = d[lm.end():j]
            if body.startswith(b"\r\n"):
                body = body[2:]
            elif body[:1] in (b"\n", b"\r"):
                body = body[1:]
            self.i = j + len(close)
            return body
        if d[i:i + 4] == b"true":
            self.i = i + 4
            return True
        if d[i:i + 5] == b"false":
            self.i = i + 5
            return False
        if d[i:i + 3] == b"nil":
            self.i = i + 3
            return None
        m = _NUM.match(d, i)
        if not m:
            raise ParseError("bad value token", i)
        # boundary: token must not be followed by identifier chars
        nxt = d[m.end():m.end() + 1]
        if nxt and (nxt[0:1].isalnum() or nxt in (b"_", b".", b"+", b"-")):
            if not (nxt == b"," or nxt.isspace()):
                raise ParseError("bad value token", i)
        self.i = m.end()
        tok = m.group().rstrip(b"lL")
        s = tok.decode()
        if s[:2].lower() == "0x":
            return int(s, 16)
        if any(ch in s for ch in ".eE"):
            return float(s)
        return int(s)

    def _table(self):
        d, n = self.d, self.n
        self.i += 1  # consume '{'
        arr = {}
        index = 0
        is_array = True
        while True:
            self._ws()
            if self.i >= n:
                raise ParseError("unterminated table", self.i)
            c = d[self.i:self.i + 1]
            if c == b"}":
                self.i += 1
                break
            if c == b",":
                self.i += 1
                continue
            m = _IDENT.match(d, self.i)
            if m:
                # bare `ident = value` field (Decades inbox / catalog style);
                # true/false/nil positional values fall through to _value below
                j = m.end()
                while j < n and d[j] in (9, 10, 13, 32):
                    j += 1
                if d[j:j + 1] == b"=" and d[j + 1:j + 2] != b"=":
                    key = m.group().decode()
                    self.i = j + 1
                    val = self._value()
                    if is_array:
                        is_array = False
                    arr[key] = val
                    continue
            if d[self.i:self.i + 1] == b"[" and not (self.i + 1 < n and d[self.i + 1:self.i + 2] in (b"=",)):
                # could be ["key"]= or [1]= or [=...=[ long string ...]=] as key
                key = None
                save = self.i
                lm = re.compile(rb"\[(=*)\[").match(d, self.i)
                if lm:
                    # long-bracket string as key: [= ... =]  -> rare; treat via _value path
                    self.i = save
                    key = self._value()
                    self._ws()
                    if d[self.i:self.i + 1] != b"]":
                        raise ParseError("expected ']' after key", self.i)
                    self.i += 1
                else:
                    self.i += 1
                    key = self._value()
                    self._ws()
                    if d[self.i:self.i + 1] != b"]":
                        raise ParseError("expected ']' after key", self.i)
                    self.i += 1
                self._ws()
                if d[self.i:self.i + 1] != b"=":
                    raise ParseError("expected '=' after key", self.i)
                self.i += 1
                val = self._value()
                if is_array:
                    is_array = False
                if isinstance(key, (bool,)):
                    key = str(key)
                elif key is None:
                    raise ParseError("nil key", save)
                elif isinstance(key, float) and key.is_integer():
                    key = int(key)
                arr[key] = val
            else:
                val = self._value()
                index += 1
                if not is_array:
                    arr[index] = val  # positional after named: still record
                else:
                    arr[index] = val
        return arr

    def _string(self, quote):
        d, n = self.d, self.n
        buf = bytearray()
        self.i += 1
        while True:
            if self.i >= n:
                raise ParseError("unterminated string", self.i)
            c = d[self.i]
            if c == quote[0]:
                self.i += 1
                break
            if c == 92:  # backslash
                self.i += 1
                if self.i >= n:
                    raise ParseError("bad escape", self.i)
                e = d[self.i]
                ch = d[self.i:self.i + 1]
                if ch in (b"z",):  # \z skip all whitespace
                    self.i += 1
                    while self.i < n and d[self.i] in (9, 10, 13, 32):
                        self.i += 1
                    continue
                if e in (120, 88):  # \xXX
                    self.i += 1
                    buf.append(int(d[self.i:self.i + 2], 16))
                    self.i += 2
                    continue
                if 48 <= e <= 57:  # \ddd
                    j = self.i
                    while j < n and 48 <= d[j] <= 57 and j - self.i < 3:
                        j += 1
                    buf.append(int(d[self.i:j]) & 0xFF)
                    self.i = j
                    continue
                if ch in (b"n", b"t", b"r", b"a", b"b", b"f", b"v", b"\\", b'"', b"'", b"\n"):
                    buf.append(_ESC[ch.decode()])
                    self.i += 1
                    continue
                raise ParseError(f"unknown escape \\{ch.decode(errors='replace')}", self.i)
            buf.append(c)
            self.i += 1
        # Lua SV files are UTF-8 text; surrogateescape keeps any odd bytes
        # lossless for round-tripping while giving us str keys downstream.
        return bytes(buf).decode("utf-8", "surrogateescape")


def parse_file(path):
    with open(path, "rb") as f:
        return LuaSVParser(f.read()).parse()


if __name__ == "__main__":
    p = sys.argv[1]
    sv = parse_file(p)
    for k, v in sv.items():
        print(k, type(v).__name__, len(v) if hasattr(v, "__len__") else v)
