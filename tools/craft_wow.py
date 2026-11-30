"""craft_wow.py — craft margin / GPH board from recipes + live AH prices.

Reads `recipes`/`recipe_reagents` (from import_prof_catalog.py), current buyouts
(`prices` kind=m) and vendor floors, plus optional per-character tables
(`craft_known` recipes the char knows, `bags` what the char is carrying — filled
by DecadesMarket v2 dumps when installed).

Margin model:  net = sale*(1-fee)*out_qty - Σ reagent_cost
               (same as the addon's Craft panel; 5% fee, adjustable)
Coverage counts every recipe whose materials AND output are AH-priced.

Writes: signals (kind=craft_margin), out/craft_latest.json.
Usage: python craft_wow.py [--json PATH] [--top 25] [--fee 0.05] [--db PATH]
"""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)


def craft_margin(sale, cost, out_qty, fee):
    """Net of every output after the house cut, minus the reagent bill."""
    n = out_qty if isinstance(out_qty, (int, float)) and out_qty > 0 else 1
    net = sale * (1.0 - fee) * n - cost
    return net, net / n


def fetch_prices(conn):
    return {item: price for item, price in
            conn.execute("SELECT item_id, price FROM prices WHERE kind='m' AND duration=0")}


def fetch_vendor(conn):
    return dict(conn.execute("SELECT item_id, price FROM vendor"))


def build_board(conn, fee, top):
    prices = fetch_prices(conn)
    vendor = fetch_vendor(conn)
    recipes = conn.execute(
        "SELECT spell_id, profession, out_item, out_qty FROM recipes "
        "WHERE out_item IS NOT NULL").fetchall()
    reag = {}
    for spell, item, qty in conn.execute(
            "SELECT spell_id, item_id, qty FROM recipe_reagents"):
        reag.setdefault(spell, []).append((item, qty))

    # per-character known recipes + bag ownership (empty tables are fine)
    known_by_char, owned = {}, {}
    try:
        for ch, realm, spell in conn.execute(
                "SELECT character, realm, spell_id FROM craft_known"):
            known_by_char.setdefault(f"{ch}-{realm}", set()).add(spell)
        # raw spellbook dumps: the catalog join filters them to real recipes
        for ch, realm, spell in conn.execute(
                "SELECT s.character, s.realm, s.spell_id FROM craft_spellbook s "
                "JOIN recipes r ON r.spell_id = s.spell_id"):
            known_by_char.setdefault(f"{ch}-{realm}", set()).add(spell)
    except sqlite3.OperationalError:
        pass
    try:
        for ch, realm, item, qty in conn.execute(
                "SELECT character, realm, item_id, qty FROM bags"):
            owned[f"{ch}-{realm}"] = owned.get(f"{ch}-{realm}", {}) | {item: qty}
    except sqlite3.OperationalError:
        pass

    rows, total, priceable = [], len(recipes), 0
    for spell, prof, out_item, out_qty in recipes:
        mats = reag.get(spell) or []
        if not mats or out_qty is None:
            continue
        cost = 0
        ok = True
        for item, qty in mats:
            m = prices.get(item)
            if m is None:
                ok = False
                break
            cost += m * qty
        sale = prices.get(out_item)
        if not ok or sale is None or cost <= 0:
            continue
        priceable += 1
        net, per_unit = craft_margin(sale, cost, out_qty, fee)
        rows.append({
            "spell": spell, "profession": prof, "out_item": out_item,
            "out_qty": out_qty, "cost": int(cost), "sale": int(sale),
            "net": int(net), "net_per_unit": int(per_unit),
            "roi": round(net / cost, 3),
            "mats": [[i, q] for i, q in mats],
        })

    rows.sort(key=lambda r: r["net_per_unit"], reverse=True)
    top_rows = rows[:top]

    # per-character boards: known recipes only; materials-in-bags coverage
    chars = {}
    for ch, spells in known_by_char.items():
        crows = [r for r in rows if r["spell"] in spells]
        ctop = crows[:top]
        have = 0
        for r in ctop:
            bag = owned.get(ch, {})
            r["mats_owned"] = sum(1 for i, q in r["mats"] if bag.get(i, 0) >= q)
        chars[ch] = {"known": len(spells), "craftable_priced": len(crows), "top": ctop}

    # signal ledger: top N positive margins (dedup is per ts/tool/item/kind)
    ts_now = int(time.time())
    for r in top_rows:
        if r["net"] > 0:
            conn.execute(
                "INSERT OR IGNORE INTO signals(ts,tool,item_id,kind,strength,payload)"
                " VALUES(?,?,?,?,?,?)",
                (ts_now, "craft_wow", r["out_item"], "craft_margin",
                 r["net_per_unit"],
                 json.dumps({"cost": r["cost"], "sale": r["sale"], "roi": r["roi"]})))
    return {
        "generated_at": ts_now,
        "fee_pct": fee * 100,
        "coverage": {"recipes_total": total, "recipes_priced": priceable},
        "index_note": "net_per_unit in copper; profession ids per ProfCatalog "
                      "(164 BS,165 LW,171 ALCH,197 TAIL,202 ENG,333 ENC)",
        "top": top_rows,
        "characters": chars,
    }


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=os.path.join(ROOT, "out", "wow_market.db"))
    ap.add_argument("--json", default=os.path.join(ROOT, "out", "craft_latest.json"))
    ap.add_argument("--top", type=int, default=25)
    ap.add_argument("--fee", type=float, default=0.05)
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args(argv)

    conn = sqlite3.connect(a.db)
    conn.execute(
        "CREATE TABLE IF NOT EXISTS signals("
        "id INTEGER PRIMARY KEY, ts INTEGER, tool TEXT, item_id INTEGER, "
        "kind TEXT, strength REAL, payload TEXT, "
        "UNIQUE(ts, tool, item_id, kind))")
    board = build_board(conn, a.fee, a.top)
    conn.commit()
    conn.close()

    os.makedirs(os.path.dirname(a.json), exist_ok=True)
    with open(a.json, "w", encoding="utf-8") as fh:
        json.dump(board, fh, indent=1)
    if not a.quiet:
        cov = board["coverage"]
        print(f"craft board: {cov['recipes_priced']}/{cov['recipes_total']} recipes priced; "
              f"top net/unit: "
              + ", ".join(f"item{r['out_item']} {r['net_per_unit']//100}s" for r in board["top"][:5]))
        if board["characters"]:
            print("chars:", {k: v["craftable_priced"] for k, v in board["characters"].items()})
    return 0


if __name__ == "__main__":
    sys.exit(main())
