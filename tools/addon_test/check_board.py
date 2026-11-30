"""check_board.py <repo> <out_dir> -- the exporter's bundled board, end to end, without touching the repo.

  1. the committed addon/DecadesMarket/BoardData.lua parses (same parser the pipeline uses) and is the
     current board: it equals decades/MarketBoard.lua, and the toc lists it before Data.lua;
  2. export_decades.main() run in a scratch copy of the pipeline's outputs writes the board into the
     scratch addon folder, atomically, and every file it wrote parses back (Lua via sv_parser, JSON via json);
  3. the board file keeps its own copy in the addon namespace and only publishes the global when none exists
     or the existing one is older (checked on the file's text, the Lua behaviour is in scenario `board`).
Exit code 1 on any failure.
"""
import json
import os
import shutil
import sys

repo, out_dir = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(repo, "tools"))
import export_decades  # noqa: E402
import sv_parser  # noqa: E402

fails = []


def check(cond, msg):
    print(("[PASS] " if cond else "[FAIL] ") + msg)
    if not cond:
        fails.append(msg)


def parse_board_table(text):
    i = text.index("local board = ") + len("local board = ")
    j = text.index("\n" + export_decades.BUNDLE_TAIL)
    return sv_parser.LuaSVParser(("DecadesMarketBoard = " + text[i:j]).encode("utf-8")).parse()["DecadesMarketBoard"]


# ---- 1. the committed copy
addon_dir = os.path.join(repo, "addon", "DecadesMarket")
bundled_path = os.path.join(addon_dir, "BoardData.lua")
check(os.path.exists(bundled_path), "repo carries addon/DecadesMarket/BoardData.lua")
if os.path.exists(bundled_path):
    text = open(bundled_path, encoding="utf-8").read()
    try:
        b = parse_board_table(text)
        check(b.get("version") == 1 and isinstance(b.get("generatedAt"), int) and b.get("ret_kind") == "pct",
              "committed board parses: version 1, ret_kind pct, generatedAt %s" % b.get("generatedAt"))
        loose = os.path.join(repo, "decades", "MarketBoard.lua")
        if os.path.exists(loose):
            lb = sv_parser.parse_file(loose)["DecadesMarketBoard"]
            check(lb.get("generatedAt") == b.get("generatedAt"), "the committed copy is the same board as decades/MarketBoard.lua")
        for sec in ("index", "movers", "breaks", "flips", "crafts"):
            check(sec in b, "board section '%s' present" % sec)
    except Exception as e:  # noqa: BLE001
        check(False, "committed board parses: %s" % e)
    check("ns.BundledBoard = board" in text and "(tonumber(cur.generatedAt) or 0) < (tonumber(board.generatedAt) or 0)" in text,
          "the file keeps ns.BundledBoard and only publishes the global when none exists or it is older")
    check("local ADDON, ns = ..." in text.split("\n")[3], "the file takes the addon namespace")
toc = open(os.path.join(addon_dir, "DecadesMarket.toc"), encoding="utf-8").read().splitlines()
files = [l.strip() for l in toc if l.strip() and not l.startswith("##")]
check("BoardData.lua" in files and files.index("Core.lua") < files.index("BoardData.lua") < files.index("Data.lua"),
      "toc: Core.lua, BoardData.lua, Data.lua in that order")

# ---- 2. a scratch run of the exporter
scratch = os.path.join(out_dir, "board_export")
shutil.rmtree(scratch, ignore_errors=True)
os.makedirs(os.path.join(scratch, "out"))
os.makedirs(os.path.join(scratch, "addon", "DecadesMarket"))
for name in ("market_latest.json", "trend_latest.json", "craft_latest.json"):
    src = os.path.join(repo, "out", name)
    if os.path.exists(src):
        shutil.copyfile(src, os.path.join(scratch, "out", name))
export_decades.ROOT = scratch
export_decades.OUT = os.path.join(scratch, "out")
export_decades.DEC = os.path.join(scratch, "out", "decades")
rc = export_decades.main([])
check(rc == 0, "export_decades.main() ran in the scratch copy")
sb = os.path.join(scratch, "addon", "DecadesMarket", "BoardData.lua")
check(os.path.exists(sb), "it wrote addon/DecadesMarket/BoardData.lua")
check(not os.path.exists(sb + ".tmp"), "the write was atomic (no .tmp left behind)")
stext = open(sb, encoding="utf-8").read()
sdata = parse_board_table(stext)
mj = json.load(open(os.path.join(scratch, "out", "decades", "market.json"), encoding="utf-8"))
check(sdata["generatedAt"] == mj["generatedAt"] and sdata["realm"] == mj["realm"], "bundled board = market.json (generatedAt, realm)")
check(sdata.get("ret_kind") == "pct" and "movers" in sdata and "up" in sdata["movers"], "true-percentage board with movers")
loose = sv_parser.parse_file(os.path.join(scratch, "decades", "MarketBoard.lua"))["DecadesMarketBoard"]
check(loose["generatedAt"] == sdata["generatedAt"], "the loose board and the bundled one come from the same run")
env = sv_parser.parse_file(os.path.join(scratch, "out", "decades", "market.lua"))["DecadesGuildOpsInbox"]
check(env["format"] == 2 and env["datasets"]["market"]["generatedAt"] == sdata["generatedAt"], "the inbox preview envelope parses and agrees")
# the Lua text is plain Lua 5.1: no goto, no integer division, no bit operators
for bad in ("goto ", "//", "<<", ">>"):
    check(bad not in stext, "board file has no %r" % bad)


# ---- 3. the watcher refreshes the board on every cycle, even when an earlier stage fails
import wowd  # noqa: E402

watched = os.path.join(scratch, "watched.lua")
open(watched, "w").write("x = 1\n")


def one_cycle(fail_ingest=False, fail_craft=False, cycles=1):
    calls = []
    sleeps = {"n": 0}

    def boom(*_a, **_k):
        raise RuntimeError("boom")

    wowd.ingest_wow.main = boom if fail_ingest else (lambda files: calls.append(("ingest", list(files))))
    wowd.analyze_wow.main = lambda a: calls.append(("analyze",))
    wowd.trend_wow.main = lambda a: calls.append(("trend",))
    wowd.craft_wow.main = boom if fail_craft else (lambda a: calls.append(("craft",)))
    wowd.export_decades.main = lambda a: calls.append(("board",))
    wowd.import_prof_catalog.main = lambda a: None

    def fake_sleep(_s):
        sleeps["n"] += 1
        if sleeps["n"] >= cycles:
            raise KeyboardInterrupt

    wowd.time.sleep = fake_sleep
    try:
        wowd.main(["--watch", watched, "--interval", "1"])
    except KeyboardInterrupt:
        pass
    return [c[0] for c in calls]


names = one_cycle()
check(names == ["ingest", "analyze", "trend", "craft", "board"], "watcher cycle runs every stage and ends with the board: %s" % names)
names = one_cycle(fail_craft=True)
check(names[-1] == "board" and "trend" in names, "a failing craft stage still refreshes the board: %s" % names)
names = one_cycle(fail_ingest=True, cycles=2)
check(names.count("board") == 2 and "analyze" not in names, "a failing ingest skips the analysis but still refreshes the board, and is retried: %s" % names)

# ---- 4. trend_wow: the evidence floor and the true percentage (the last job's pipeline half, previously untested)
import sqlite3  # noqa: E402
import trend_wow  # noqa: E402

tdb = os.path.join(scratch, "trend_test.db")
if os.path.exists(tdb):
    os.remove(tdb)
con = sqlite3.connect(tdb)
con.executescript("""CREATE TABLE price_history(id INTEGER PRIMARY KEY, source_id INTEGER, snap_ts INTEGER,
  item_id INTEGER, kind TEXT, duration INTEGER, price INTEGER, UNIQUE(snap_ts, item_id, kind, duration));""")
T0, T1, DAY = 1_000_000, 1_000_000 + 12 * 3600, 2500


def put(item, t, price, qty):
    con.execute("INSERT INTO price_history(snap_ts,item_id,kind,duration,price) VALUES(?,?,?,?,?)", (t, item, "m", 0, price))
    con.execute("INSERT INTO price_history(snap_ts,item_id,kind,duration,price) VALUES(?,?,?,?,?)", (t, item, "a", DAY, qty))


for i in range(100, 160):                      # 60 ordinary items, small moves, plenty listed
    put(i, T0, 1000 + i, 50)
    put(i, T1, 1000 + i + (i % 7) - 3, 50)
TOLD = T1 - 10 * 24 * 3600
for i in range(100, 160):                      # an old snapshot, same prices: must not become the window
    put(i, TOLD, 1000 + i, 50)
put(900, T0, 100, 20); put(900, T1, 300, 20)   # a real tripling: +200% (log return 109.9)
put(900, TOLD, 100, 20)
put(901, T0, 100, 3); put(901, T1, 900, 3)     # nine-fold, but only 3 units listed: not a market
put(901, TOLD, 100, 3)
put(902, T0, 40, 99); put(902, T1, 400, 99)    # under 50 copper at the first snapshot
put(902, TOLD, 40, 99)
put(903, T0, 500, 99); put(903, T1, 20, 99)    # collapses to 20 copper: excluded as well
put(903, TOLD, 500, 99)
put(910, TOLD, 10, 40); put(910, T0, 1000, 40); put(910, T1, 1010, 40)  # +10000% since the first print, +1% on the day
con.commit()
con.close()
res = trend_wow.momentum_alpha({"db": tdb})
tops = {m["item_id"]: m for m in res.get("top_movers", [])}
check(900 in tops, "an item with 20 units listed and a real move is a mover")
if 900 in tops:
    check(abs(tops[900]["ret_pct"] - 200.0) < 0.2, "ret_pct is a TRUE percentage: +200.0, not the log return (got %s)" % tops[900]["ret_pct"])
    check(abs(tops[900]["ret_log_pct"] - 109.9) < 0.2, "ret_log_pct still carries 100*ln(last/prev)")
check(901 not in tops and 902 not in tops and 903 not in tops, "thin (3 units) and sub-50-copper items are not movers")
check(res.get("thin") == 3 and res.get("ret_kind") == "pct", "3 items counted as thin; board says ret_kind pct")
check(res.get("compared_ts") == T0 and res.get("window_h", 999) < 20,
      "movers compare the latest snapshot with the one about a day earlier, not the first ever (window %s h from %s)" % (res.get("window_h"), res.get("compared_ts")))
check(910 not in tops or abs(tops[910]["ret_pct"]) < 5, "a 10-day-old bait print is not a mover: %s" % (tops.get(910),))
fall = trend_wow._true_pct(trend_wow.math.log(0.01) * 100)
check(abs(fall - (-99.0)) < 1e-6, "a fall to 1% of the price reads -99%, never below -100")
try:
    os.remove(tdb)
except OSError:  # trend_wow keeps its sqlite connections open; Windows will not delete the file yet
    pass

import sync_lists  # noqa: E402
pic = sync_lists.build(
    {"watch": {"100": {"added": 1, "below": 50}},
     "tools": {"lists": {"Ore": {"items": [{"id": 100, "qty": 2, "max": 80}]},
                         "Buy list": {"items": [{"id": 1, "qty": 1, "max": 1}]}}}},
    {"officerLists": {"guild_need": {"g": {"100": {"name": "100", "to": "A", "n": 4},
                                           "9": {"name": "9", "del": True}}},
                      "bank_target": {"g": {"200": {"name": "200", "target": 3},
                                            "100": {"name": "100", "target": 99}}}}},
    {"global": {"market": {"watch": [{"id": 200, "at": 2}],
                           "buyList": {"lines": [{"id": 300, "src": {"i": 5, "dm": 2}, "max": 10}]}}}},
)
needs = pic["needs"]
check(needs.get("100", needs.get(100, {})).get("qty") == 4, "a send need beats a bank target: %s" % needs)
check(9 not in needs and "9" not in needs, "a deleted need is left out")
check(needs.get(200, needs.get("200", {})).get("qty") == 3, "a bank target is a need: %s" % needs)
watch_ids = [row["id"] for row in pic["watch"]]
check(watch_ids == [100, 200], "the watch is both lists: %s" % watch_ids)
check(pic["watch"][0].get("below") == 50, "our threshold is kept")
check(any(row["id"] == 100 and row["qty"] == 2 and row["list"] == "Ore" for row in pic["shop"]), "the shopping line")
check(all(row["list"] != "Buy list" for row in pic["shop"]), "the buy-list mirror is not pushed back")
check(pic["buy"] == [{"id": 300, "qty": 5, "max": 10}], "their own buy line, not the dm source: %s" % pic["buy"])
check(sync_lists.publish([os.path.join(out_dir, "nope.txt")], out_dir) is None, "an unrelated file is not a list source")

print("board check: %d failure(s)" % len(fails))
sys.exit(1 if fails else 0)
