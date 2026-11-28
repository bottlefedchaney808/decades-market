"""Pipeline half of the addon harness.

Usage: python -I check_sv.py <repo> <out_dir>

For every dump the Lua harness wrote (out_dir/<scenario>/dump_*.lua):
  * parse it with tools/sv_parser.py (the real parser the owner's pipeline uses),
  * check the keys the 1.4.0 dump always had,
  * ingest it with tools/ingest_wow.ingest_decades_market into an in-memory db,
and diff the 2.0.0 login dump against the 1.4.0 login dump produced by the same
fixtures: only meta.addon_version and the additive keys (bag_qty, meta.money) may differ.
"""
import copy
import os
import sqlite3
import sys

repo, out = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(repo, "tools"))
import sv_parser  # noqa: E402
import ingest_wow  # noqa: E402

fails = 0


def say(tag, msg):
    global fails
    if tag == "FAIL":
        fails += 1
    print(f"[{tag}] {msg}")


TOP = ["meta", "prices", "posting_history", "vendor_prices", "craft", "bags"]
META = ["version", "when", "source", "addon_version", "realm", "faction", "region", "character", "db_realm_key",
        "scan_day0", "probe_id_cap", "auctionator", "prices_from", "price_count", "posting_history_items",
        "vendor_price_items", "craft_professions", "craft_known", "craft_spellbook", "bag_items", "diag"]


def load(path):
    sv = sv_parser.parse_file(path)
    return sv, sv.get("DecadesMarketDump")


def diff(a, b, where=""):
    """First difference between two parsed structures, or None."""
    if type(a) != type(b) and not (isinstance(a, (int, float)) and isinstance(b, (int, float))):
        return f"{where}: type {type(a).__name__} vs {type(b).__name__}"
    if isinstance(a, dict):
        for k in sorted(set(a) | set(b), key=str):
            if k not in a:
                return f"{where}/{k}: missing in 1.4.0 dump"
            if k not in b:
                return f"{where}/{k}: missing in 2.0.0 dump"
            d = diff(a[k], b[k], f"{where}/{k}")
            if d:
                return d
        return None
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{where}: length {len(a)} vs {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            d = diff(x, y, f"{where}[{i}]")
            if d:
                return d
        return None
    return None if a == b else f"{where}: {a!r} vs {b!r}"


dumps = []
for scen in sorted(os.listdir(out)):
    d = os.path.join(out, scen)
    if not os.path.isdir(d):
        continue
    for name in ("dump_login.lua", "dump_final.lua", "dump_auc.lua", "dump_own.lua"):
        p = os.path.join(d, name)
        if os.path.exists(p):
            dumps.append((scen, name, p))

for scen, name, p in dumps:
    try:
        sv, dump = load(p)
        if not isinstance(dump, dict):
            say("FAIL", f"{scen}/{name}: no DecadesMarketDump table")
            continue
        missing = [k for k in TOP if k not in dump] + ["meta." + k for k in META if k not in (dump.get("meta") or {})]
        if missing:
            say("FAIL", f"{scen}/{name}: missing keys {missing}")
            continue
        conn = sqlite3.connect(":memory:")
        conn.executescript(ingest_wow.SCHEMA)
        ingest_wow.ingest_decades_market(sv, conn, p, 1794300000)
        n_prices = conn.execute("select count(*) from prices").fetchone()[0]
        n_bags = conn.execute("select count(*) from bags").fetchone()[0]
        n_known = conn.execute("select count(*) from craft_known").fetchone()[0]
        n_vendor = conn.execute("select count(*) from vendor").fetchone()[0]
        meta = dump["meta"]
        if meta["price_count"] and n_prices == 0:
            say("FAIL", f"{scen}/{name}: ingest stored no prices from {meta['price_count']} records")
            continue
        if len(dump["bags"]) != n_bags:
            say("FAIL", f"{scen}/{name}: ingest bags rows {n_bags} != dump bags {len(dump['bags'])}")
            continue
        extra = sorted(set(dump) - set(TOP))
        say("PASS", f"{scen}/{name}: parsed + ingested (addon {meta['addon_version']}, from={meta['prices_from']}, "
                    f"price_count={meta['price_count']}, price rows={n_prices}, bags={n_bags}, known={n_known}, "
                    f"vendor={n_vendor}, extra top-level keys={extra}, meta.money={meta.get('money')})")
        conn.close()
    except Exception as e:  # noqa: BLE001
        say("FAIL", f"{scen}/{name}: {type(e).__name__}: {e}")

# the account-wide saved variables must at least parse
for scen in sorted(os.listdir(out)):
    for fname, var in (("db_final.lua", "DecadesMarketDB"), ("prices_final.lua", "DecadesMarketPrices")):
        p = os.path.join(out, scen, fname)
        if not os.path.exists(p):
            continue
        try:
            sv = sv_parser.parse_file(p)
            obj = sv[var]
            if var == "DecadesMarketDB":
                extra = ""
                if obj.get("scan", {}).get("tests"):
                    extra = f", scantest verdict={list(obj['scan']['tests'].values())[-1].get('verdict')!r}"
                say("PASS", f"{scen}/{fname} parsed: keys={sorted(obj)}{extra}")
            else:
                realms = obj.get("realms", {})
                n = sum(len(r.get("items", {})) for r in realms.values())
                say("PASS", f"{scen}/{fname} parsed: {n} items in {len(realms)} realm(s), {os.path.getsize(p) / 1048576:.2f} MB on disk")
        except Exception as e:  # noqa: BLE001
            say("FAIL", f"{scen}/{fname} does not parse: {type(e).__name__}: {e}")

# own-scan dump vs Auctionator-sourced dump of the same data: identical price rows after ingest
pa, po = os.path.join(out, "equiv", "dump_auc.lua"), os.path.join(out, "equiv", "dump_own.lua")
if os.path.exists(pa) and os.path.exists(po):
    rows = {}
    for tag, p in (("auctionator", pa), ("own", po)):
        sv, dump = load(p)
        conn = sqlite3.connect(":memory:")
        conn.executescript(ingest_wow.SCHEMA)
        ingest_wow.ingest_decades_market(sv, conn, p, 1794300000)
        rows[tag] = {
            "prices": sorted(conn.execute("select * from prices").fetchall()),
            "history": sorted(conn.execute("select item_id,kind,duration,price from price_history").fetchall()),
            "from": dump["meta"]["prices_from"],
        }
        conn.close()
    if rows["auctionator"]["prices"] == rows["own"]["prices"] and rows["auctionator"]["history"] == rows["own"]["history"] \
            and rows["own"]["prices"]:
        say("PASS", f"equiv: ingest rows identical for prices_from={rows['auctionator']['from']} and {rows['own']['from']} "
                    f"({len(rows['own']['prices'])} prices rows, {len(rows['own']['history'])} price_history rows)")
    else:
        say("FAIL", "equiv: ingest rows differ between the Auctionator-sourced and own-scan dumps")

# regression: 2.0.0 login dump vs the 1.4.0 one
old_p = os.path.join(out, "legacy_1_4_0", "dump_login.lua")
new_p = os.path.join(out, "full", "dump_login.lua")
if os.path.exists(old_p) and os.path.exists(new_p):
    _, old = load(old_p)
    _, new = load(new_p)
    new = copy.deepcopy(new)
    removed = []
    for key in ("bag_qty",):
        if key in new:
            new.pop(key)
            removed.append(key)
    if "money" in new["meta"]:
        new["meta"].pop("money")
        removed.append("meta.money")
    old_v, new_v = old["meta"].pop("addon_version"), new["meta"].pop("addon_version")
    d = diff(old, new)
    if d:
        say("FAIL", f"2.0.0 login dump differs from 1.4.0 beyond the additive keys: {d}")
    else:
        say("PASS", f"2.0.0 login dump == 1.4.0 login dump on the same fixtures (addon_version {old_v} -> {new_v}; "
                    f"only additive keys differ: {removed}; {len(old['prices'])} prices compared)")
else:
    say("WARN", "regression diff skipped (legacy or full login dump missing)")

print(f"python check: {len(dumps)} dumps, {fails} FAIL")
sys.exit(1 if fails else 0)
