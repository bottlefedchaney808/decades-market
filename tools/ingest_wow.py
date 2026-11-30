"""Ingest Auctionator / DecadesMarket dumps into wow_market.db (SQLite).

Sources (auto-detected by top-level table names):
  - Auctionator.lua  : AUCTIONATOR_PRICE_DATABASE (CBOR blobs), AUCTIONATOR_POSTING_HISTORY,
                       AUCTIONATOR_VENDOR_PRICE_CACHE
  - DecadesMarket.lua  : DecadesMarketDump {meta, prices, posting_history, vendor_prices}

Usage:
  python ingest_wow.py <path ...> [--db wow_market.db] [--replace|--append]
"""
from __future__ import annotations

import argparse
import glob
import os
import sqlite3
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sv_parser  # noqa: E402
import cbor_lite  # noqa: E402

# Field semantics verified against Auctionator Source/Database/Mixin.lua:
#   m = last seen minimum buyout (copper)
#   l = LOWEST low price seen on a scan-day · h = HIGHEST low price on a scan-day
#   a = max AVAILABLE QUANTITY seen on a scan-day (quantity, not price!)
# Sub-table keys are scan-day offsets (days since 2020-01-01 SCAN_DAY_0;
# ~2516 in Nov 2026), pruned to the PRICE_HISTORY_DAYS window -> 48h lookback.
DURATIONS = {"2502": 12, "2503": 24, "2504": 48}  # fallback; real keys = scan-day offsets
KINDS = ("a", "l", "h", "m")
KIND_NAMES = {"a": "max_available_qty", "l": "low_price", "h": "high_price", "m": "market_buyout"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(
  key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS sources(
  id INTEGER PRIMARY KEY, path TEXT, ingested_at INTEGER, source TEXT,
  realm TEXT, items INTEGER, postings INTEGER, vendors INTEGER);
-- Current price DB snapshot (latest values per item/kind/duration)
CREATE TABLE IF NOT EXISTS prices(
  item_id INTEGER, kind TEXT, duration INTEGER, price INTEGER,
  PRIMARY KEY(item_id, kind, duration));
-- Append-only posting history (our user's own postings); idempotent per re-ingest
CREATE TABLE IF NOT EXISTS postings(
  id INTEGER PRIMARY KEY, item_id INTEGER, price INTEGER,
  quantity INTEGER, ts INTEGER, source_id INTEGER,
  UNIQUE(item_id, price, quantity, ts));
CREATE INDEX IF NOT EXISTS postings_item_ts ON postings(item_id, ts);
-- Vendor buy price cache (copper)
CREATE TABLE IF NOT EXISTS vendor(item_id INTEGER PRIMARY KEY, price INTEGER);
-- Point-in-time snapshots of the whole price DB (append-only time series)
CREATE TABLE IF NOT EXISTS price_history(
  id INTEGER PRIMARY KEY, source_id INTEGER, snap_ts INTEGER,
  item_id INTEGER, kind TEXT, duration INTEGER, price INTEGER,
  UNIQUE(snap_ts, item_id, kind, duration));
CREATE INDEX IF NOT EXISTS ph_item ON price_history(item_id, snap_ts);
-- v2 bridge sections: per-character crafting profile + bag contents (piles)
CREATE TABLE IF NOT EXISTS profession_known(
  character TEXT, realm TEXT, spell_id INTEGER,
  PRIMARY KEY(character, realm, spell_id));
CREATE TABLE IF NOT EXISTS craft_known(
  character TEXT, realm TEXT, spell_id INTEGER,
  PRIMARY KEY(character, realm, spell_id));
CREATE TABLE IF NOT EXISTS craft_spellbook(
  character TEXT, realm TEXT, spell_id INTEGER,
  PRIMARY KEY(character, realm, spell_id));
CREATE TABLE IF NOT EXISTS bags(
  character TEXT, realm TEXT, item_id INTEGER, qty INTEGER, ts INTEGER,
  PRIMARY KEY(character, realm, item_id));
"""


def norm_item(k):
    if isinstance(k, bytes):
        k = k.decode("utf-8", "replace")
    k = str(k)
    return int(k) if k.isdigit() else None


def ingest_auctionator(sv, conn, path, ts_now):
    pdb = sv.get("AUCTIONATOR_PRICE_DATABASE") or {}
    realm, blobs = None, []
    pending_hist = []
    for k, v in pdb.items():
        ks = k.decode() if isinstance(k, bytes) else str(k)
        if ks == "__dbversion":
            continue
        # Parser normalizes strings to str(surrogateescape); re-encode gives
        # byte-exact round-trip of the binary CBOR blob.
        if isinstance(v, str):
            v = v.encode("utf-8", "surrogateescape")
        if isinstance(v, bytes):
            blobs.append((ks, v))
    items = 0
    for realm_name, blob in blobs:
        realm = realm_name
        dec = cbor_lite.loads(blob)
        if not isinstance(dec, dict):
            continue
        for k, entry in dec.items():
            item = norm_item(k)
            if item is None or not isinstance(entry, dict):
                continue
            rows = []
            mm = entry.get("m")
            if isinstance(mm, (int, float)) and mm > 0:
                rows.append((item, "m", 0, int(mm)))  # m is a scalar, not per-day
            for kind in KINDS:
                if kind == "m":
                    continue
                field = entry.get(kind)
                if not isinstance(field, dict):
                    continue
                for dur, price in field.items():
                    if not isinstance(price, (int, float)):
                        continue
                    sd = str(dur)
                    d = int(sd) if sd.isdigit() else 0  # scan-day offset
                    rows.append((item, kind, d, int(price)))
            if rows:
                conn.executemany(
                    "INSERT OR REPLACE INTO prices VALUES(?,?,?,?)", rows)
                items += len(rows)
                hist_rows = [(realm, item, kind, d, int(price))
                             for (item, kind, d, price) in rows]
                pending_hist.extend(hist_rows)
    ph = sv.get("AUCTIONATOR_POSTING_HISTORY") or {}
    n_post = 0
    for k, entries in ph.items():
        item = norm_item(k)
        if item is None or not isinstance(entries, (list, dict)):
            continue
        rows = [(item, e.get("price"), e.get("quantity", 1), e.get("time"))
                for e in (entries.values() if isinstance(entries, dict) else entries)
                if isinstance(e, dict) and isinstance(e.get("price"), (int, float))]
        if rows:
            conn.executemany(
                "INSERT OR IGNORE INTO postings(item_id,price,quantity,ts) VALUES(?,?,?,?)", rows)
            n_post += len(rows)
    vc = sv.get("AUCTIONATOR_VENDOR_PRICE_CACHE") or {}
    vrows = [(norm_item(k), int(v)) for k, v in vc.items()
             if norm_item(k) is not None and isinstance(v, (int, float))]
    conn.executemany("INSERT OR REPLACE INTO vendor VALUES(?,?)", vrows)
    cur = conn.execute(
        "INSERT INTO sources(path,ingested_at,source,realm,items,postings,vendors)"
        " VALUES(?,?,?,?,?,?,?)",
        (path, ts_now, "auctionator", realm, items, n_post, len(vrows)))
    sid = cur.lastrowid
    if pending_hist:
        conn.executemany(
            "INSERT OR IGNORE INTO price_history(source_id,snap_ts,item_id,kind,duration,price)"
            " VALUES(?,?,?,?,?,?)",
            [(sid, ts_now, it, k, d, p) for (_r, it, k, d, p) in pending_hist])
    return sid


def ingest_decades_market(sv, conn, path, ts_now):
    dump = sv.get("DecadesMarketDump") or sv.get("ZinkoMarketDump") or {}  # legacy name
    meta = dump.get("meta") or {}
    realm = meta.get("realm")
    rows = []
    prices = dump.get("prices") or {}
    dropped = 0
    for k, e in prices.items():
        item = norm_item(k)
        if item is None:
            if isinstance(e, dict) and isinstance(e.get("p"), (int, float)):
                dropped += 1
            continue
        if not isinstance(e, dict):
            continue
        day = int(e["t"]) if isinstance(e.get("t"), (int, float)) else 0
        if isinstance(e.get("p"), (int, float)):
            rows.append((item, "m", 0, int(e["p"])))
        for field, kind in (("h", "h"), ("l", "l"), ("q", "a")):
            v = e.get(field)
            if isinstance(v, (int, float)):
                rows.append((item, kind, day, int(v)))
    conn.executemany("INSERT OR REPLACE INTO prices VALUES(?,?,?,?)", rows)
    hist = list(rows)
    ph = dump.get("posting_history") or {}
    prows = []
    for k, entries in ph.items():
        item = norm_item(k)
        if item is None or not isinstance(entries, (list, dict)):
            continue
        for e in (entries.values() if isinstance(entries, dict) else entries):
            if isinstance(e, dict) and isinstance(e.get("price"), (int, float)):
                prows.append((item, e.get("price"), e.get("quantity", 1),
                              e.get("time")))
    conn.executemany(
        "INSERT OR IGNORE INTO postings(item_id,price,quantity,ts) VALUES(?,?,?,?)", prows)
    vc = dump.get("vendor_prices") or {}
    vrows = [(norm_item(k), int(v)) for k, v in vc.items()
             if norm_item(k) is not None and isinstance(v, (int, float))]
    conn.executemany("INSERT OR REPLACE INTO vendor VALUES(?,?)", vrows)
    # ---- v2: craft + bags sections (character-scoped) ----
    char = str(meta.get("character") or "?")
    realm_c = realm or "?"
    craft = dump.get("craft") or {}
    n_craft = 0
    if craft:
        api = str(craft.get("api") or "none")
        def _ids(key, table):
            nonlocal n_craft
            vals = craft.get(key) or {}
            rows = []
            it = vals.values() if isinstance(vals, dict) else vals
            for v in it:
                sid = int(v) if isinstance(v, (int, float)) else None
                if sid:
                    rows.append((char, realm_c, sid))
            if rows:
                conn.executemany(f"INSERT OR REPLACE INTO {table} VALUES(?,?,?)", rows)
                n_craft += len(rows)
            return len(rows)
        if api != "error":
            _ids("professions", "profession_known")
            # retail known list is ownership-filtered; spellbook is raw and gets
            # intersected with the recipe catalog downstream.
            _ids("known", "craft_known")
            _ids("spellbook", "craft_spellbook")
    bags = dump.get("bags") or {}
    brows = []
    bag_it = bags.items() if isinstance(bags, dict) else enumerate(bags, 1)
    for k, v in bag_it:
        item = norm_item(k)
        if item is not None and isinstance(v, (int, float)):
            brows.append((char, realm_c, item, int(v), ts_now))
    if brows:
        conn.executemany("INSERT OR REPLACE INTO bags VALUES(?,?,?,?,?)", brows)
    cur = conn.execute(
        "INSERT INTO sources(path,ingested_at,source,realm,items,postings,vendors)"
        " VALUES(?,?,?,?,?,?,?)",
        (path, ts_now, "decades_market", realm, len(rows), len(prows), len(vrows)))
    sid = cur.lastrowid
    if hist:
        conn.executemany(
            "INSERT OR IGNORE INTO price_history(source_id,snap_ts,item_id,kind,duration,price)"
            " VALUES(?,?,?,?,?,?)",
            [(sid, ts_now, it, k, d, p) for (it, k, d, p) in hist])
    if dropped:
        print(f"ingest: skipped {dropped} non-numeric price keys "
              f"(versioned gear). The price table stores numeric item ids only.")
    return sid


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--db", default=os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "out", "wow_market.db"))
    args = ap.parse_args(argv)

    files = []
    for p in args.paths:
        files.extend(sorted(glob.glob(p)) or [p])

    os.makedirs(os.path.dirname(args.db), exist_ok=True)
    conn = sqlite3.connect(args.db)
    conn.executescript(SCHEMA)
    ts_now = int(time.time())
    for f in files:
        with open(f, "rb") as fh:
            head = fh.read(65536)
        sv = sv_parser.parse_file(f)
        if "AUCTIONATOR_PRICE_DATABASE" in sv or "AUCTIONATOR_POSTING_HISTORY" in sv:
            sid = ingest_auctionator(sv, conn, f, ts_now)
        elif "DecadesMarketDump" in sv or "ZinkoMarketDump" in sv:  # legacy name
            sid = ingest_decades_market(sv, conn, f, ts_now)
        else:
            print(f"skip (unrecognized): {f}")
            continue
        print(f"ingested source#{sid}: {f}")
    conn.commit()
    stats = {
        "prices": conn.execute("SELECT COUNT(*), COUNT(DISTINCT item_id) FROM prices").fetchone(),
        "postings": conn.execute("SELECT COUNT(*) FROM postings").fetchone()[0],
        "vendors": conn.execute("SELECT COUNT(*) FROM vendor").fetchone()[0],
    }
    print("db:", args.db, stats)
    conn.close()


if __name__ == "__main__":
    main()
