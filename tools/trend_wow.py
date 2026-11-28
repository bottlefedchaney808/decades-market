"""trend_wow.py — trend-spotting foundation (TREND_TOOLS.md T1/T2/T4 + signal ledger).

Tools (house style run(context) + TOOL_SPEC):
  market_index      T1  median-log-price index, 24h breadth, regime
  momentum_alpha    T2  per-item returns vs index, snapshot z-scores, movers
  breakout_scanner  T4  m outside Auctionator's trailing l/h envelope
Every strong signal is appended to the `signals` table (backtester's ledger).

CLI: python trend_wow.py [--db ...] [--json out/trend_latest.json]
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sqlite3
import statistics
import time

DB_DEFAULT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                          "out", "wow_market.db")
SUPPRESS_S = 6 * 3600
# Evidence floor for the movers board (same numbers as the addon's Data.LocalMovers): an item may
# only be a mover when at least MOVER_MIN_QTY units were listed at BOTH compared snapshots (the
# available quantity of the item's latest scan-day in that snapshot) and its price was at least
# MOVER_MIN_PRICE copper at both. One bait listing or a one-unit item is not a market.
# NOT done here: a market price (the addon's `mk`, cheapest 15% of quantity). The addon writes it
# to the dump's `depth` section, but ingest_wow.py stores nothing from `depth`, so price_history
# only has the minimum. Using it needs a new ingest table; left out rather than half-done.
MOVER_MIN_QTY = 10
MOVER_MIN_PRICE = 50

SIGNALS_SCHEMA = """
CREATE TABLE IF NOT EXISTS signals(
  id INTEGER PRIMARY KEY, ts INTEGER, tool TEXT, item_id INTEGER,
  kind TEXT, strength REAL, payload TEXT,
  UNIQUE(ts, tool, item_id, kind));
CREATE INDEX IF NOT EXISTS sig_tool_ts ON signals(tool, ts);
"""


def _conn(path):
    c = sqlite3.connect(path)
    c.row_factory = sqlite3.Row
    c.executescript(SIGNALS_SCHEMA)
    return c


def _emit(conn, ts, tool, item_id, kind, strength, payload=None):
    """Append a signal; 6h same-item/same-kind suppression, infinite values guarded."""
    if not (math.isfinite(strength)):
        return
    cut = ts - SUPPRESS_S
    dupe = conn.execute(
        "SELECT id FROM signals WHERE tool=? AND item_id=? AND kind=? AND ts>? ORDER BY ts DESC LIMIT 1",
        (tool, item_id, kind, cut)).fetchone()
    if dupe:
        return
    conn.execute(
        "INSERT OR IGNORE INTO signals(ts,tool,item_id,kind,strength,payload) VALUES(?,?,?,?,?,?)",
        (ts, tool, item_id, kind, strength,
         json.dumps(payload, default=str) if payload else None))


# ---------------------------------------------------------------- T1
def market_index(context):
    c = _conn(context["db"])
    snaps = c.execute(
        "SELECT snap_ts, price FROM price_history WHERE kind='m' AND price>0 ORDER BY snap_ts").fetchall()
    by_ts = {}
    for r in snaps:
        by_ts.setdefault(r["snap_ts"], []).append(math.log(r["price"]))
    ts_sorted = sorted(by_ts)
    if not ts_sorted:
        return {"error": "no snapshots"}
    index = {t: statistics.median(v) for t, v in by_ts.items()}
    out = {"snapshots": len(ts_sorted),
           "first_ts": ts_sorted[0], "last_ts": ts_sorted[-1],
           "index_now_copper": round(math.exp(index[ts_sorted[-1]]), 1)}
    if len(ts_sorted) >= 2:
        t0, t1 = ts_sorted[0], ts_sorted[-1]
        span_h = (t1 - t0) / 3600.0
        out["index_return_pct_since_first"] = round(100.0 * (math.exp(index[t1]) - math.exp(index[t0]))
                                                     / math.exp(index[t0]), 3)
        out["index_return_log_pct_since_first"] = round(100.0 * (index[t1] - index[t0]), 3)
        out["span_hours"] = round(span_h, 2)
        # breadth vs the snapshot closest to 24h before last
        want = t1 - 24 * 3600
        tref = min(ts_sorted, key=lambda t: abs(t - want))
        prev = {r["item_id"]: r["price"] for r in c.execute(
            "SELECT item_id, price FROM price_history WHERE kind='m' AND snap_ts=?", (tref,))}
        last = {r["item_id"]: r["price"] for r in c.execute(
            "SELECT item_id, price FROM price_history WHERE kind='m' AND snap_ts=?", (t1,))}
        common = set(prev) & set(last)
        if common:
            ups = sum(1 for i in common if last[i] > prev[i])
            downs = sum(1 for i in common if last[i] < prev[i])
            n = len(common)
            breadth = 100.0 * ups / n
            out["breadth"] = {"compared_ts": tref, "items": n,
                              "up_pct": round(breadth, 1),
                              "down_pct": round(100.0 * downs / n, 1)}
            out["regime"] = ("BULL" if breadth >= 55 else
                             "BEAR" if breadth <= 45 else "CHOP")
    return out


market_index.TOOL_SPEC = {"name": "AH Index & Breadth", "slug": "wow-index",
                          "requires": ["db"]}


def _snapshot_qty(c, ts):
    """Available quantity per item at one snapshot: the 'a' row of the item's latest scan-day."""
    best = {}
    for r in c.execute("SELECT item_id, duration, price FROM price_history "
                       "WHERE kind='a' AND snap_ts=?", (ts,)):
        cur = best.get(r["item_id"])
        if cur is None or r["duration"] > cur[0]:
            best[r["item_id"]] = (r["duration"], r["price"])
    return {i: v[1] for i, v in best.items()}


def _true_pct(log_pct):
    """100*ln(last/prev) -> the real percentage change, 100*(last/prev - 1)."""
    return (math.exp(log_pct / 100.0) - 1.0) * 100.0


# ---------------------------------------------------------------- T2
def momentum_alpha(context):
    c = _conn(context["db"])
    ts_sorted = [r["snap_ts"] for r in c.execute(
        "SELECT DISTINCT snap_ts FROM price_history WHERE kind='m' ORDER BY snap_ts")]
    if len(ts_sorted) < 2:
        return {"skipped": "need >=2 snapshots", "snapshots": len(ts_sorted)}
    # Compare the latest snapshot with the one closest to a day earlier, not with the first
    # snapshot ever. A weeks-long span turns a slow drift (or one ancient bait print) into a
    # "mover". When only two snapshots exist, this is still those two.
    t1 = ts_sorted[-1]
    earlier = [t for t in ts_sorted if t < t1]
    want = t1 - 24 * 3600
    t0 = min(earlier, key=lambda t: (abs(t - want), -t))
    prev = {r["item_id"]: r["price"] for r in c.execute(
        "SELECT item_id, price FROM price_history WHERE kind='m' AND snap_ts=?", (t0,))}
    last = {r["item_id"]: r["price"] for r in c.execute(
        "SELECT item_id, price FROM price_history WHERE kind='m' AND snap_ts=?", (t1,))}
    common = sorted(set(prev) & set(last))
    if len(common) < 50:
        return {"skipped": "too few overlapping items", "overlap": len(common)}
    # r below is the LOG return in percent (100*ln(last/prev)): the right quantity for the z-score
    # and the market-neutral alpha. What the board prints as ret_pct is the true percentage change.
    mret = statistics.median(math.log(b / a) * 100.0 for a, b in
                             ((prev[i], last[i]) for i in common if prev[i] > 0))
    q0, q1 = _snapshot_qty(c, t0), _snapshot_qty(c, t1)
    rets, thin = [], 0
    for i in common:
        if prev[i] <= 0:
            continue
        r = math.log(last[i] / prev[i]) * 100.0
        if (prev[i] < MOVER_MIN_PRICE or last[i] < MOVER_MIN_PRICE
                or q0.get(i, 0) < MOVER_MIN_QTY or q1.get(i, 0) < MOVER_MIN_QTY):
            thin += 1
            continue
        rets.append((i, r, r - mret, last[i], prev[i]))
    if len(rets) < 2:
        return {"skipped": "too few items with enough listings", "eligible": len(rets), "thin": thin}
    # location and spread over the items with evidence, so thin outliers do not widen sigma
    rs = [r for _, r, _, _, _ in rets]
    mu, sd = statistics.median(rs), (statistics.pstdev(rs) or 1e-9)
    movers = sorted(rets, key=lambda x: abs((x[1] - mu) / sd), reverse=True)
    top = []
    for item, r, alpha, px, pv in movers[:20]:
        z = (r - mu) / sd
        top.append({"item_id": item,
                    "ret_pct": round(_true_pct(r), 1),            # true percentage change (>= -100)
                    "ret_log_pct": round(r, 1),                   # 100*ln(last/prev), for ranking
                    "alpha_pct": round(_true_pct(alpha), 1),      # true % change relative to the market median
                    "alpha_log_pct": round(alpha, 1),
                    "z": round(z, 1), "price": px, "prev_price": pv,
                    "qty_prev": q0.get(item), "qty_last": q1.get(item)})
        if abs(z) >= 3:
            _emit(c, t1, "momentum", item, "up" if z > 0 else "down",
                  abs(z), {"ret_pct": round(_true_pct(r), 1), "ret_log_pct": round(r, 1),
                           "alpha_pct": round(_true_pct(alpha), 1)})
    c.commit()
    return {"window_h": round((t1 - t0) / 3600.0, 2), "compared_ts": t0, "latest_ts": t1,
            "items": len(rets), "eligible": len(rets),
            "thin": thin,
            "index_median_ret_pct": round(_true_pct(mret), 3),
            "index_median_ret_log_pct": round(mret, 3), "sigma_pct": round(sd, 2),
            "ret_kind": "pct", "top_movers": top}


momentum_alpha.TOOL_SPEC = {"name": "Momentum & Alpha Board", "slug": "wow-momentum",
                            "requires": ["db"]}


# ---------------------------------------------------------------- T4
def breakout_scanner(context):
    """m crossing OUTSIDE the HISTORICAL l/h envelope. Today's scan-day is
    excluded from the box: m equals today's last observation, so including
    today makes up-breaks structurally impossible (h[day] >= m always)."""
    c = _conn(context["db"])
    mkt = {r["item_id"]: r["price"] for r in c.execute(
        "SELECT item_id, price FROM prices WHERE kind='m' AND price>0")}
    rows = c.execute("SELECT item_id, kind, price, duration FROM prices "
                     "WHERE kind IN ('l','h') AND duration>0").fetchall()
    max_day = max((r["duration"] for r in rows), default=0)
    lo_hi = {}
    for r in rows:
        if r["duration"] >= max_day:
            continue  # historical envelope only
        d = lo_hi.setdefault(r["item_id"], [None, None])
        p = r["price"]
        if r["kind"] == "l":
            d[0] = p if d[0] is None else min(d[0], p)
        else:
            d[1] = p if d[1] is None else max(d[1], p)
    up, down = [], []
    snap = c.execute("SELECT MAX(snap_ts) t FROM price_history").fetchone()["t"] or int(time.time())
    for item, m in mkt.items():
        box = lo_hi.get(item)
        if not box or (box[0] is None and box[1] is None):
            continue
        lo = box[0] if box[0] else box[1]
        hi = box[1] if box[1] else box[0]
        if hi and m > hi:
            pct = 100.0 * (m - hi) / hi
            width = (hi - (lo or hi)) / hi if lo else 0.0
            up.append({"item_id": item, "price": m, "box_high": hi, "break_pct": round(pct, 1),
                       "box_width": round(width, 3), "tight": width < 0.10})
            _emit(c, snap, "breakout", item, "up", pct, {"tight": width < 0.10})
        elif lo and m < lo:
            pct = 100.0 * (lo - m) / lo
            width = (hi - lo) / lo if hi else 0.0
            down.append({"item_id": item, "price": m, "box_low": lo, "break_pct": round(pct, 1),
                         "box_width": round(width, 3), "tight": width < 0.10})
            _emit(c, snap, "breakout", item, "down", pct, {"tight": width < 0.10})
    c.commit()
    tight_up = [u for u in up if u["tight"]]
    tight_down = [d for d in down if d["tight"]]
    tight_up.sort(key=lambda u: u["break_pct"], reverse=True)
    tight_down.sort(key=lambda d: d["break_pct"], reverse=True)
    up.sort(key=lambda u: u["break_pct"], reverse=True)
    down.sort(key=lambda d: d["break_pct"], reverse=True)
    return {"with_hist_box": len(lo_hi), "up_breaks": len(up), "down_breaks": len(down),
            "tight_up_breaks": len(tight_up), "tight_down_breaks": len(tight_down),
            "tight_up_top": tight_up[:10], "tight_down_top": tight_down[:10],
            "up_top": up[:10], "down_top": down[:10]}


breakout_scanner.TOOL_SPEC = {"name": "Range Breakout Scanner", "slug": "wow-breakout",
                              "requires": ["db"]}


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=DB_DEFAULT)
    ap.add_argument("--json")
    a = ap.parse_args(argv)
    ctx = {"db": a.db}
    report = {"generated_at": int(time.time())}
    report["index"] = market_index(ctx)
    report["momentum"] = momentum_alpha(ctx)
    report["breakout"] = breakout_scanner(ctx)

    idx = report["index"]
    print(f"index: {idx.get('index_now_copper', '?')}c median, {idx.get('snapshots')} snaps"
          f", regime={idx.get('regime', 'n/a')}",
          f"breadth={idx.get('breadth', {}).get('up_pct', '?')}% up" if idx.get("breadth") else "")
    mo = report["momentum"]
    if "top_movers" in mo:
        print(f"momentum over {mo['window_h']}h, sigma {mo['sigma_pct']}% (log), "
              f"{mo['eligible']} items with enough listings, {mo['thin']} too thin:")
        for m in mo["top_movers"][:8]:
            print(f"  #{m['item_id']:<7} {m['ret_pct']:>9.1f}% (log {m['ret_log_pct']:>6.1f}, alpha {m['alpha_pct']:>9.1f}%, z={m['z']:>4.1f})")
    else:
        print("momentum:", mo.get("skipped"))
    br = report["breakout"]
    print(f"breakouts vs historical box ({br['with_hist_box']} items boxed): "
          f"{br['up_breaks']} up / {br['down_breaks']} down "
          f"({br['tight_up_breaks']} tight-up, {br['tight_down_breaks']} tight-down)")
    for u in br["tight_up_top"][:5]:
        print(f"  TIGHT-UP #{u['item_id']:<7} +{u['break_pct']}% past {u['box_high']}c (box width {u['box_width']})")
    for d in br["tight_down_top"][:5]:
        print(f"  TIGHT-DOWN #{d['item_id']:<7} -{d['break_pct']}% under {d['box_low']}c (box width {d['box_width']})")
    if a.json:
        os.makedirs(os.path.dirname(a.json), exist_ok=True)
        with open(a.json, "w") as fh:
            json.dump(report, fh, indent=1)
        print("wrote", a.json)


if __name__ == "__main__":
    main()
