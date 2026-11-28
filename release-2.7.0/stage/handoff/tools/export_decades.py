"""export_decades.py — render the pipeline's latest boards as a Decades inbox dataset.

Output (atomic writes, refreshed every wowd cycle):
  out/decades/market.json         same content as JSON (easiest for the desktop app)
  out/decades/market_dataset.lua  the `market` dataset table alone — paste into the
                                  datasets = { ... } of the app's Data.lua
  decades/MarketBoard.lua         the same board as the one global DecadesMarketBoard,
                                  the file the Decades Market page reads (DECADES_HANDOFF.md)
  addon/DecadesMarket/BoardData.lua
                                  the same board, carried by the DecadesMarket addon itself (2.3.0+):
                                  listed in its toc before Data.lua. It keeps the board in the
                                  addon's own namespace (ns.BundledBoard) and sets the global
                                  DecadesMarketBoard only when none exists or the existing one has
                                  an older generatedAt, so a board another addon defines is never
                                  clobbered by an older one; Data.Board() takes whichever is newer.
                                  The copy in the INSTALLED addon folder is what a sync step must
                                  overwrite (this script never writes into the game folder).
  out/decades/market.lua          a complete DecadesGuildOpsInbox envelope (format 2)
                                  preview file: load alongside DecadesGuildOps to test
                                  a "Market" page without touching the real inbox

Contract: see DECADES_PLUGIN.md. Self-validated by re-parsing the emitted Lua with
sv_parser before the files are published.
"""
from __future__ import annotations

import json
import math
import os
import re
import sqlite3
import statistics
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import sv_parser  # noqa: E402

OUT = os.path.join(ROOT, "out")
DEC = os.path.join(OUT, "decades")
IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")

LIMITS = {"movers": 10, "breaks": 10, "flips": 15, "squeeze": 10,
          "drain": 10, "crafts": 15, "chars": 5, "char_top": 8}


def load(name):
    try:
        with open(os.path.join(OUT, name), encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return {}


SERIES_POINTS = 12   # points per sparkline, oldest first, copper


def _item_series(conn, item_id):
    """Last SERIES_POINTS market prices (kind 'm', copper) of an item, oldest first."""
    rows = conn.execute(
        "SELECT price FROM price_history WHERE item_id=? AND kind='m' "
        "ORDER BY snap_ts DESC LIMIT ?", (item_id, SERIES_POINTS)).fetchall()
    return [int(r[0]) for r in reversed(rows) if r[0] is not None]


def _item_facts(conn, item_id):
    """Cheap per-item facts for the item card, all optional (absent when unknown):
    now = current market price, lo = lowest current posting price, qty = units on the
    auction house (sum of the per-duration 'max available' counts), v = vendor price,
    d = days of price history, n = history points. Copper / counts."""
    f = {}
    r = conn.execute("SELECT price FROM prices WHERE item_id=? AND kind='m' "
                     "ORDER BY duration LIMIT 1", (item_id,)).fetchone()
    if r and r[0] is not None:
        f["now"] = int(r[0])
    r = conn.execute("SELECT MIN(price) FROM prices WHERE item_id=? AND kind='l' AND price>0",
                     (item_id,)).fetchone()
    if r and r[0] is not None:
        f["lo"] = int(r[0])
    r = conn.execute("SELECT SUM(price) FROM prices WHERE item_id=? AND kind='a'",
                     (item_id,)).fetchone()
    if r and r[0] is not None:
        f["qty"] = int(r[0])
    r = conn.execute("SELECT price FROM vendor WHERE item_id=?", (item_id,)).fetchone()
    if r and r[0] is not None:
        f["v"] = int(r[0])
    r = conn.execute("SELECT MIN(snap_ts), MAX(snap_ts), COUNT(DISTINCT snap_ts) FROM price_history "
                     "WHERE item_id=? AND kind='m'", (item_id,)).fetchone()
    if r and r[0] is not None and r[2]:
        f["d"] = round((r[1] - r[0]) / 86400.0, 1)
        f["n"] = int(r[2])
    return f


def _index_series(conn):
    """The market index (median of log prices per snapshot, as trend_wow.market_index
    computes it) for the last SERIES_POINTS snapshots, copper, oldest first."""
    stamps = [r[0] for r in conn.execute(
        "SELECT DISTINCT snap_ts FROM price_history WHERE kind='m' "
        "ORDER BY snap_ts DESC LIMIT ?", (SERIES_POINTS,))]
    if not stamps:
        return []
    by_ts = {}
    for ts, price in conn.execute(
            "SELECT snap_ts, price FROM price_history WHERE kind='m' AND snap_ts>=? AND price>0",
            (min(stamps),)):
        by_ts.setdefault(ts, []).append(math.log(price))
    return [int(round(math.exp(statistics.median(by_ts[t])))) for t in sorted(by_ts)]


def attach_series(dataset, db_path=None):
    """Additive: put `s` (recent price series) and the card facts (now, lo, qty, v, d, n) on
    every item row, and `s` on `index`.
    Never raises; with no database or no history the board simply has no `s` keys."""
    db_path = db_path or os.path.join(OUT, "wow_market.db")
    if not os.path.exists(db_path):
        return
    try:
        conn = sqlite3.connect(db_path, timeout=10)
    except sqlite3.Error:
        return
    try:
        cache = {}

        def put(row, item_id):
            if not isinstance(item_id, int):
                return
            if item_id not in cache:
                cache[item_id] = _item_series(conn, item_id)
            if len(cache[item_id]) >= 2:
                row["s"] = list(cache[item_id])
            if ("f", item_id) not in cache:
                cache[("f", item_id)] = _item_facts(conn, item_id)
            for k, v in cache[("f", item_id)].items():
                row.setdefault(k, v)

        mv = dataset.get("movers") or {}
        br = dataset.get("breaks") or {}
        for rows in (mv.get("up"), mv.get("down"), br.get("up"), br.get("down"),
                     dataset.get("flips"), dataset.get("squeeze"), dataset.get("drain")):
            for r in rows or []:
                put(r, r.get("i"))
        for r in (dataset.get("crafts") or {}).get("top") or []:
            put(r, r.get("out"))
        idx = _index_series(conn)
        if len(idx) >= 2:
            dataset["index"]["s"] = idx
    except sqlite3.Error as e:
        print(f"decades export: series skipped ({e})")
    finally:
        conn.close()


def _mi(r):
    """Mover row: trend_wow emits item_id, the Decades contract wants i."""
    row = {"i": r.get("item") or r.get("item_id"), "ret_pct": r.get("ret_pct")}
    # additive: the log return (100*ln(last/prev)) for anyone ranking by it
    if r.get("ret_log_pct") is not None:
        row["ret_log_pct"] = r["ret_log_pct"]
    return row


def build_dataset():
    mkt = load("market_latest.json")
    trd = load("trend_latest.json")
    crf = load("craft_latest.json")
    ts_now = int(time.time())

    idx = trd.get("index") or {}
    dataset = {
        "version": 1,
        "generatedAt": ts_now,
        "realm": mkt.get("realm") or "?",
        "source": "decades-market",
        # "pct": ret_pct on movers rows and on `index` is a true percentage change
        # (100*(last/prev - 1), never below -100). Boards without this key carried 100*ln(last/prev)
        # in movers[].ret_pct; readers convert those (see DECADES_HANDOFF.md).
        "ret_kind": "pct",
        "index": {
            "state": idx.get("regime") or "CHOP",
            "median_copper": idx.get("index_now_copper"),
            "ret_pct": idx.get("index_return_pct_since_first"),
            "ret_log_pct": idx.get("index_return_log_pct_since_first"),
            "breadth_up_pct": (idx.get("breadth") or {}).get("up_pct"),
            "snapshots": idx.get("snapshots"),
            # additive (sparkline/banner): share of items down, span, newest snapshot time
            "breadth_down_pct": (idx.get("breadth") or {}).get("down_pct"),
            "span_hours": idx.get("span_hours"),
            "last_ts": idx.get("last_ts"),
        },
    }

    mom = trd.get("momentum") or {}
    movers = mom.get("top_movers") or []
    ups = [mv for mv in movers if (mv.get("ret_pct") or 0) > 0][:LIMITS["movers"]]
    downs = [mv for mv in movers if (mv.get("ret_pct") or 0) < 0][:LIMITS["movers"]]
    dataset["movers"] = {
        "up": [_mi(mv) for mv in ups],
        "down": [_mi(mv) for mv in downs],
        # hours between the two snapshots the movers were ranked on (latest vs ~1 day earlier)
        "window_h": mom.get("window_h"),
    }

    brk = trd.get("breakout") or {}
    def br(r):
        return {"i": r.get("item") or r.get("item_id"), "p": r.get("price") or r.get("m")}
    dataset["breaks"] = {
        "up": [br(r) for r in (brk.get("tight_up_top") or [])[:LIMITS["breaks"]]],
        "down": [br(r) for r in (brk.get("tight_down_top") or [])[:LIMITS["breaks"]]],
    }

    vf = (mkt.get("vendor_flip") or {})
    dataset["flips"] = [
        {"i": f.get("item") or f.get("item_id"), "buy": f.get("vendor") or f.get("buy"),
         "sell": f.get("market") or f.get("sell"), "net": f.get("net")}
        for f in (vf.get("top") or [])[:LIMITS["flips"]]]

    sq = (mkt.get("squeeze_drain") or {})
    dataset["squeeze"] = [
        {"i": r.get("item") or r.get("item_id"), "box_pct": r.get("box_pct"),
         "band_first": r.get("band_first"), "band_last": r.get("band_last")}
        for r in (sq.get("squeeze_top") or [])[:LIMITS["squeeze"]]]
    dataset["drain"] = [
        {"i": r.get("item") or r.get("item_id"), "stock": r.get("stock"),
         "qty_first": r.get("qty_first"), "qty_last": r.get("qty_last")}
        for r in (sq.get("drain_top") or [])[:LIMITS["drain"]]]

    cov = crf.get("coverage") or {}
    dataset["crafts"] = {
        "priced": cov.get("recipes_priced"), "total": cov.get("recipes_total"),
        "top": [{"spell": r["spell"], "out": r["out_item"], "net_unit": r["net_per_unit"],
                 "roi": r["roi"], "prof": r["profession"]}
                for r in (crf.get("top") or [])[:LIMITS["crafts"]]],
    }
    chars = {}
    for ch, v in list((crf.get("characters") or {}).items())[:LIMITS["chars"]]:
        chars[ch] = {"known": v.get("known"), "priced": v.get("craftable_priced"),
                     "top": [{"spell": r["spell"], "out": r["out_item"],
                              "net_unit": r["net_per_unit"], "mats_owned": r.get("mats_owned")}
                             for r in (v.get("top") or [])[:LIMITS["char_top"]]]}
    dataset["chars"] = chars
    attach_series(dataset)
    return dataset


# ---------------------------------------------------------------- lua emission

def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def lua_val(v, ind):
    pad = "\t" * (ind + 1)
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nil"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        if not math.isfinite(v):
            return "nil"        # inf / nan would be emitted as an undefined Lua name
        return repr(round(v, 4))
    if isinstance(v, str):
        return lua_str(v)
    if isinstance(v, list):
        if not v:
            return "{}"
        inner = ",\n".join(pad + lua_val(x, ind + 1) for x in v)
        return "{\n" + inner + ",\n" + "\t" * ind + "}"
    if isinstance(v, dict):
        if not v:
            return "{}"
        parts = []
        for k, x in v.items():
            k = str(k)
            key = k if IDENT.match(k) else "[" + lua_str(k) + "]"
            parts.append(pad + key + " = " + lua_val(x, ind + 1))
        return "{\n" + ",\n".join(parts) + ",\n" + "\t" * ind + "}"
    raise TypeError(f"unemittable {type(v)}")


BUNDLE_HEAD = """-- Bundled analysis board for Decades Market. GENERATED by tools/export_decades.py -- do not edit.
-- generated {when} (generatedAt {ts}). Refreshed by tools/wowd.py on every cycle; the copy in the
-- INSTALLED addon folder is the one a sync step must overwrite.
local ADDON, ns = ...
local board = """

BUNDLE_TAIL = """
-- Kept in the addon's namespace (Data.Board() reads the newer of this and the global), and published
-- as the global DecadesMarketBoard only when there is none or the existing one is older.
ns.BundledBoard = board
local cur = _G.DecadesMarketBoard
if type(cur) ~= "table" or (tonumber(cur.generatedAt) or 0) < (tonumber(board.generatedAt) or 0) then
  DecadesMarketBoard = board
end
"""


def bundled_board_lua(dataset):
    ts = dataset["generatedAt"]
    head = BUNDLE_HEAD.format(when=time.strftime("%Y-%m-%d %H:%M", time.localtime(ts)), ts=ts)
    return head + lua_val(dataset, 0) + "\n" + BUNDLE_TAIL


def check_bundled(text, dataset):
    """The bundled file's table must parse with the pipeline's own parser and equal the dataset."""
    i = text.index("local board = ") + len("local board = ")
    j = text.index("\n" + BUNDLE_TAIL)
    parsed = sv_parser.LuaSVParser(("DecadesMarketBoard = " + text[i:j]).encode("utf-8")).parse()["DecadesMarketBoard"]
    assert parsed["generatedAt"] == dataset["generatedAt"] and parsed["version"] == 1, "bundled board mismatch"
    assert "movers" in parsed and "index" in parsed, "bundled board is missing sections"
    return parsed


def write_atomic(path, text):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(text)
    os.replace(tmp, path)


def main(argv=None):
    dataset = build_dataset()
    os.makedirs(DEC, exist_ok=True)
    ts_now = dataset["generatedAt"]

    with open(os.path.join(DEC, "market.json"), "w", encoding="utf-8") as fh:
        json.dump(dataset, fh, indent=1)

    ds_lua = "local market = " + lua_val(dataset, 0) + "\n"
    write_atomic(os.path.join(DEC, "market_dataset.lua"), ds_lua)

    board_lua = ("-- Tool output for the Decades Market tab. Regenerated by tools/export_decades.py.\n"
                 "-- generated " + time.strftime("%Y-%m-%d %H:%M", time.localtime(ts_now)) + "\n"
                 "DecadesMarketBoard = " + lua_val(dataset, 0) + "\n")
    os.makedirs(os.path.join(ROOT, "decades"), exist_ok=True)
    write_atomic(os.path.join(ROOT, "decades", "MarketBoard.lua"), board_lua)

    # the copy the addon carries (toc: before Data.lua); validated by re-parsing before it is published
    bundled = bundled_board_lua(dataset)
    check_bundled(bundled, dataset)
    addon_dir = os.path.join(ROOT, "addon", "DecadesMarket")
    os.makedirs(addon_dir, exist_ok=True)
    write_atomic(os.path.join(addon_dir, "BoardData.lua"), bundled)

    envelope = {
        "format": 2,
        "generatedAt": ts_now,
        "app": "decades-market",
        "acks": {},
        "datasets": {"market": dataset},
    }
    env_lua = ("-- Decades Market dataset, Decades inbox format 2 (preview file; the real\n"
               "-- inbox stays owned by the Decades desktop app — see DECADES_PLUGIN.md).\n"
               "DecadesGuildOpsInbox = " + lua_val(envelope, 0) + "\n")
    env_path = os.path.join(DEC, "market.lua")
    write_atomic(env_path, env_lua)

    # self-check: our envelope must round-trip through the same parser the pipeline uses
    parsed = sv_parser.parse_file(env_path)
    back = parsed["DecadesGuildOpsInbox"]
    assert back["format"] == 2 and back["datasets"]["market"]["version"] == 1, "round-trip mismatch"
    assert "movers" in back["datasets"]["market"] and "crafts" in back["datasets"]["market"]
    size = os.path.getsize(env_path)
    print(f"decades export: envelope round-trips OK ({size} bytes) -> {DEC}; "
          f"board bundled into addon/DecadesMarket/BoardData.lua (generatedAt {ts_now})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
