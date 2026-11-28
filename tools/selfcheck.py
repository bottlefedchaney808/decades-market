"""selfcheck.py — one-shot read-only pipeline health report.

Run any time (game closed or open). Prints PASS/WARN/FAIL lines covering:
bridge dumps on disk, dump contents (craft harvest), DB ingestion,
craft board, and Decades handover files. Logs to out/selfcheck.txt.
Usage:  python tools/selfcheck.py
"""
from __future__ import annotations

import glob
import json
import os
import sqlite3
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import sv_parser  # noqa: E402

WTF = (r"C:\Program Files (x86)\World of Warcraft\_forever_\WTF"
       r"\Account\MISTUHDKIM")
DB = os.path.join(ROOT, "out", "wow_market.db")
NOW = time.time()
lines = []


def say(tag, msg):
    lines.append(f"[{tag}] {msg}")
    print(f"[{tag}] {msg}")


def age_str(path):
    return f"{int(NOW - os.path.getmtime(path))}s ago, {os.path.getsize(path)}B"


def main():
    # ---- 1. bridge dumps on disk -----------------------------------------
    pats = [os.path.join(WTF, "*", "SavedVariables", "DecadesMarket.lua"),
            os.path.join(WTF, "*", "*", "SavedVariables", "DecadesMarket.lua"),
            os.path.join(WTF, "*", "SavedVariables", "ZinkoMarketBridge.lua"),
            os.path.join(WTF, "*", "*", "SavedVariables", "ZinkoMarketBridge.lua")]
    dumps = sorted({f for p in pats for f in glob.glob(p)})
    if not dumps:
        say("FAIL", "no DecadesMarket.lua dumps under WTF — did /dmdump "
                    "run? (SV file is named after the ADDON; it only flushes on "
                    "/reload or logout; the addon must show v1.4.0)")
    for d in dumps:
        say("PASS", f"dump: {d} ({age_str(d)})")

    # ---- 2. latest dump contents ------------------------------------------
    if dumps:
        latest = max(dumps, key=os.path.getmtime)
        try:
            sv = sv_parser.parse_file(latest)
            dump = sv.get("DecadesMarketDump") or sv.get("ZinkoMarketDump") or {}
            meta = dump.get("meta") or {}
            say("PASS", f"parsed {os.path.basename(latest)}: "
                        f"v{meta.get('version')} addon={meta.get('addon_version')} "
                        f"char={meta.get('character')} realm={meta.get('realm')}")
            craft = dump.get("craft") or {}
            api = craft.get("api")
            counts = {
                "professions": len(craft.get("professions") or {}),
                "known": len(craft.get("known") or {}),
                "spellbook": len(craft.get("spellbook") or {}),
                "bags": len(dump.get("bags") or {}),
            }
            say("PASS" if api != "error" else "FAIL",
                f"craft harvest api={api} {counts}")
            if api == "none" and counts["spellbook"] == 0:
                diag = meta.get("diag") or {}
                if not diag:
                    say("WARN", "craft api=none, no spellbook ids, and no diag block "
                                "— this dump predates v1.4.0. /reload (to load 1.3.0) "
                                "then /dmdump, then /reload or logout to flush.")
                else:
                    say("INFO", f"client build={diag.get('build')} "
                                f"apis_have={diag.get('api_have')} "
                                f"apis_missing={diag.get('api_missing')}")
                    probes = diag.get("probes") or {}
                    for k in sorted(probes):
                        say("INFO", f"  probe {k} = {probes[k]}")
                    missing = diag.get("apis") or []
                    if isinstance(missing, dict):  # SV lists parse as {1: ..., 2: ...}
                        missing = [missing[k] for k in sorted(missing)]
                    if missing:
                        say("INFO", "  absent on this client: " + ", ".join(missing))
                    say("INFO", "  → send this diag block to the lead; it names the "
                                "exact harvest path this client needs")
            if counts["bags"] == 0:
                say("WARN", "bags empty — log in somewhere with backpack items "
                            "then /dmdump")
        except Exception as e:
            say("FAIL", f"dump parse error on {latest}: {e}")

    # ---- 3. DB ingestion ---------------------------------------------------
    if not os.path.exists(DB):
        say("FAIL", f"no db at {DB} — watcher not run")
    else:
        c = sqlite3.connect(DB)
        try:
            snaps = c.execute("select count(distinct snap_ts),"
                              " max(snap_ts) from price_history").fetchone()
            say("PASS" if snaps[0] else "WARN",
                f"price_history: {snaps[0]} snapshots, last epoch={snaps[1]}")
            for tbl, label in [("craft_known", "known recipes"),
                               ("craft_spellbook", "spellbook ids"),
                               ("bags", "bag piles"),
                               ("profession_known", "professions")]:
                try:
                    n = c.execute(f"select count(*) from {tbl}").fetchone()[0]
                except sqlite3.OperationalError:
                    n = -1
                say("PASS" if n > 0 else "WARN", f"db {tbl}: {n} rows")
            chars = []
            try:
                chars = c.execute(
                    "select character, realm, count(*) from craft_known "
                    "group by character, realm").fetchall()
            except sqlite3.OperationalError:
                pass
            if chars:
                say("PASS", "per-char boards: "
                    + ", ".join(f"{ch}@{rl}={n}" for ch, rl, n in chars))
            else:
                say("WARN", "no craft_known rows yet — run watcher after dumps "
                            "(python tools/wowd.py or watcher terminal)")
            sig = c.execute("select count(*) from signals where "
                            "tool='craft_wow'").fetchone()[0]
            say("PASS" if sig else "WARN", f"craft_wow signals: {sig}")
        finally:
            c.close()

    # ---- 4. outputs & decades handover -------------------------------------
    for p in [os.path.join(ROOT, "out", "craft_latest.json"),
              os.path.join(ROOT, "out", "decades", "market.lua"),
              os.path.join(ROOT, "out", "decades", "market_dataset.lua"),
              os.path.join(ROOT, "out", "decades", "market.json")]:
        if not os.path.exists(p):
            say("FAIL", f"missing {p}")
            continue
        a = int(NOW - os.path.getmtime(p))
        say("PASS" if a <= 86400 else "WARN",
            f"{os.path.basename(p)}: " + age_str(p))
    mj = os.path.join(ROOT, "out", "decades", "market.json")
    if os.path.exists(mj):
        try:
            d = json.load(open(mj, encoding="utf-8"))
            body = d.get("datasets", {}).get("market", {}).get("body") or d
            say("PASS", f"market.json: realm={body.get('realm')} "
                        f"state={(body.get('index') or {}).get('state')} "
                        f"crafts={len(body.get('crafts') or [])} "
                        f"chars={len(body.get('chars') or [])}")
        except Exception as e:
            say("FAIL", f"market.json unreadable: {e}")

    # ---- 5. log ------------------------------------------------------------
    out = os.path.join(ROOT, "out", "selfcheck.txt")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write(time.strftime("%Y-%m-%d %H:%M:%S") + "\n")
        f.write("\n".join(lines) + "\n")
    print(f"\nlogged -> {out}")
    fails = sum(1 for l in lines if l.startswith("[FAIL]"))
    print(f"summary: {len(lines)} checks, {fails} FAIL")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
