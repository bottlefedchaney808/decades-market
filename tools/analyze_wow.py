"""analyze_wow.py — Tier-1 WoW market tools over wow_market.db.

House style (BlackHole Tools/tools): each tool is run(context) -> dict + TOOL_SPEC.
CLI:  python analyze_wow.py [--db out/wow_market.db] [--fee 0.05] [--json out/market_latest.json]
      python analyze_wow.py --item 15115
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sqlite3
import time

DB_DEFAULT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                          "out", "wow_market.db")


def _conn(path):
    c = sqlite3.connect(path)
    c.row_factory = sqlite3.Row
    return c


def _market_prices(c):
    rows = c.execute("SELECT item_id, price FROM prices WHERE kind='m' AND price>0").fetchall()
    return [(r["item_id"], r["price"]) for r in rows]


# ---------------------------------------------------------------- tool 1
def percentile_positioner(context):
    """Where does an item's buyout sit in the whole-market log-price distribution
    and in its price-cohort? Cross-sectional percentile, WoW-style."""
    c = _conn(context["db"])
    target = context.get("item")
    pairs = _market_prices(c)
    if not pairs:
        return {"error": "no market prices"}
    logs = sorted(math.log(p) for _, p in pairs)
    n = len(logs)

    def pct(x):
        lo, hi = 0, n
        import bisect
        lo = bisect.bisect_left(logs, math.log(x))
        return round(100.0 * lo / n, 1)

    price_by_item = dict(pairs)
    # cohort: same order of magnitude bucket (10x wide log decades)
    def cohort_pct(item, x):
        dec = 10 ** math.floor(math.log10(x))
        coh = sorted(math.log(p) for i, p in pairs
                     if i != item and dec <= p < dec * 10)
        if len(coh) < 5:
            return None, len(coh)
        import bisect
        return round(100.0 * bisect.bisect_left(coh, math.log(x)) / len(coh), 1), len(coh)

    out = {"market": {"items": n,
                      "min": pairs and min(price_by_item.values()),
                      "max": max(price_by_item.values()),
                      "median_copper": math.exp(logs[n // 2])}}
    if target is not None:
        x = price_by_item.get(target)
        if x is None:
            out["item"] = {"item_id": target, "error": "no market price"}
        else:
            cp, cn = cohort_pct(target, x)
            out["item"] = {"item_id": target, "price": x,
                           "market_percentile": pct(x),
                           "cohort_percentile": cp, "cohort_size": cn}
    return out


percentile_positioner.TOOL_SPEC = {
    "name": "Market Percentile Positioner", "slug": "wow-percentile",
    "requires": ["db"], "optional": ["item"],
    "description": "Cross-sectional percentile of an item's buyout vs whole market and its log-decade cohort."}


# ---------------------------------------------------------------- tool 2
def vendor_flip(context):
    """Vendor sell price is a risk-free source cost; rank items where AH buyout
    clears it after the AH fee. No such thing in equity markets."""
    c = _conn(context["db"])
    fee = float(context.get("fee", 0.05))
    keep = 1.0 - fee
    rows = c.execute(
        """SELECT v.item_id, v.price AS vendor, p.price AS market
           FROM vendor v JOIN prices p ON p.item_id=v.item_id AND p.kind='m'
           WHERE v.price>0 AND p.price>0""").fetchall()
    flips = []
    for r in rows:
        net = r["market"] * keep
        if net > r["vendor"]:
            flips.append({"item_id": r["item_id"], "vendor": r["vendor"],
                          "market": r["market"],
                          "roi_pct": round(100.0 * (net - r["vendor"]) / r["vendor"], 1),
                          "margin_copper": int(net - r["vendor"])})
    flips.sort(key=lambda f: f["roi_pct"], reverse=True)
    return {"scanned": len(rows), "fee": fee, "flips": len(flips), "top": flips[:25]}


vendor_flip.TOOL_SPEC = {
    "name": "Vendor Flip Scanner", "slug": "wow-flip",
    "requires": ["db"], "optional": ["fee"],
    "description": "Risk-free-floor arbitrage: vendor cost vs AH buyout after fee."}


# ---------------------------------------------------------------- tool 3
def squeeze_drain(context):
    """Per item across its scan-days: l/h band collapse (supply lockup forming)
    and max-available-quantity a trending down with stable price (pre-spike)."""
    c = _conn(context["db"])
    rows = c.execute(
        """SELECT item_id, kind, duration, price FROM prices
           WHERE kind IN ('l','h','a','m') AND duration>0""").fetchall()
    by_item = {}
    for r in rows:
        d = by_item.setdefault(r["item_id"], {"l": {}, "h": {}, "a": {}})
        d[r["kind"]][r["duration"]] = r["price"]
    mkt = dict(c.execute("SELECT item_id, price FROM prices WHERE kind='m'"))
    squeeze, drain = [], []
    for item, d in by_item.items():
        days = sorted(set(d["l"]) & set(d["h"]))
        if len(days) >= 2:
            d0, d1 = days[0], days[-1]
            lo = d["l"][d0] or 1
            band0 = (d["h"][d0] - d["l"][d0]) / lo
            lo1 = d["l"][d1] or 1
            band1 = (d["h"][d1] - d["l"][d1]) / lo1
            if band0 > 0.10 and band1 < band0 * 0.5:
                squeeze.append({"item_id": item, "band_first": round(band0, 3),
                                "band_last": round(band1, 3), "price": mkt.get(item)})
        adays = sorted(d["a"])
        if len(adays) >= 3:
            a0, aN = d["a"][adays[0]], d["a"][adays[-1]]
            if a0 >= 10 and aN <= a0 * 0.4:
                drain.append({"item_id": item, "qty_first": a0, "qty_last": aN,
                              "price": mkt.get(item)})
    squeeze.sort(key=lambda s: s["band_last"] / max(s["band_first"], 1e-9))
    drain.sort(key=lambda s: s["qty_last"] / max(s["qty_first"], 1e-9))
    return {"items_with_history": len(by_item),
            "squeeze_candidates": len(squeeze), "squeeze_top": squeeze[:25],
            "drain_candidates": len(drain), "drain_top": drain[:25]}


squeeze_drain.TOOL_SPEC = {
    "name": "Squeeze & Supply Drain", "slug": "wow-squeeze",
    "requires": ["db"],
    "description": "Per-day l/h band collapse and max-available-quantity drain alerts."}


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=DB_DEFAULT)
    ap.add_argument("--fee", type=float, default=0.05)
    ap.add_argument("--item", type=int)
    ap.add_argument("--json")
    a = ap.parse_args(argv)

    ctx = {"db": a.db, "fee": a.fee, "item": a.item}
    report = {"generated_at": int(time.time()), "db": a.db}
    meta = _conn(a.db).execute(
        "SELECT realm, MAX(ingested_at) t FROM sources").fetchone()
    report["realm"] = meta["realm"]
    report["snapshot_at"] = meta["t"]
    report["percentile"] = percentile_positioner(ctx)
    report["vendor_flip"] = vendor_flip(ctx)
    report["squeeze_drain"] = squeeze_drain(ctx)

    p = report["percentile"]
    print(f"market: {p['market']['items']} items, median {p['market']['median_copper']/10000:.2f}g")
    if a.item:
        print("item:", json.dumps(p.get("item"), indent=2))
    v = report["vendor_flip"]
    print(f"vendor flips: {v['flips']}/{v['scanned']} scanned (fee {v['fee']:.0%})")
    for f in v["top"][:10]:
        print(f"  #{f['item_id']:<7} buy {f['vendor']:>8}c  sell {f['market']:>9}c  "
              f"roi {f['roi_pct']:>6.1f}%  margin {f['margin_copper']/10000:.2f}g")
    s = report["squeeze_drain"]
    print(f"squeeze candidates: {s['squeeze_candidates']}  drain candidates: {s['drain_candidates']}")
    for f in s["squeeze_top"][:5]:
        print(f"  squeeze #{f['item_id']:<7} band {f['band_first']:.2f} -> {f['band_last']:.2f}")
    for f in s["drain_top"][:5]:
        print(f"  drain   #{f['item_id']:<7} stock {f['qty_first']} -> {f['qty_last']}")

    if a.json:
        os.makedirs(os.path.dirname(a.json), exist_ok=True)
        with open(a.json, "w") as fh:
            json.dump(report, fh, indent=1)
        print("wrote", a.json)


if __name__ == "__main__":
    main()
