"""wowd.py — local ingest watcher daemon (becomes the cloud worker unchanged later).

Polls source paths for changed SavedVariables / dump files, re-ingests into
wow_market.db, regenerates out/market_latest.json and, every cycle, the analysis board
(decades/MarketBoard.lua and addon/DecadesMarket/BoardData.lua, the copy the addon carries).
One-way: reads game files, never writes to them; copying BoardData.lua into the installed
addon folder is a separate sync step.

Run:  python wowd.py [--interval 300] [--watch PATH ...]
"""
from __future__ import annotations

import argparse
import glob
import hashlib
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import ingest_wow  # noqa: E402
import analyze_wow  # noqa: E402
import trend_wow  # noqa: E402
import craft_wow  # noqa: E402
import export_decades  # noqa: E402
import sync_lists  # noqa: E402
import import_prof_catalog  # noqa: E402
DEFAULT_SV = (r"C:\Program Files (x86)\World of Warcraft\_forever_\WTF"
              r"\Account\MISTUHDKIM\SavedVariables\Auctionator.lua")


GAME_BOARD = (r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns"
              r"\DecadesMarket\BoardData.lua")


def sync_board(dst=GAME_BOARD):
    """Opt-in (--sync-game): copy the freshly generated BoardData.lua into the installed addon.

    Only that one file, only when its bytes differ, written to a temp name and renamed so the game never
    reads a half-written file. The default daemon stays read-only without the flag."""
    src = os.path.join(ROOT, "addon", "DecadesMarket", "BoardData.lua")
    if not os.path.exists(src):
        raise RuntimeError("no generated BoardData.lua to sync")
    if not os.path.isdir(os.path.dirname(dst)):
        raise RuntimeError(f"installed addon folder not found: {os.path.dirname(dst)}")
    new = open(src, "rb").read()
    if os.path.exists(dst) and open(dst, "rb").read() == new:
        return False
    tmp = dst + ".tmp"
    with open(tmp, "wb") as fh:
        fh.write(new)
    os.replace(tmp, dst)
    return True


def digest(path):
    try:
        st = os.stat(path)
        return (st.st_size, int(st.st_mtime))
    except OSError:
        return None


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--interval", type=int, default=300)
    ap.add_argument("--watch", action="append", default=None)
    ap.add_argument("--sync-game", action="store_true",
                    help="after each cycle copy BoardData.lua into the installed addon folder")
    a = ap.parse_args(argv)

    watch = list(a.watch or [])
    if not watch:
        if os.path.exists(DEFAULT_SV):
            watch.append(DEFAULT_SV)
        dumps = os.path.join(ROOT, "dumps")
        os.makedirs(dumps, exist_ok=True)
        watch.append(os.path.join(dumps, "DecadesMarket.lua"))
        watch.append(os.path.join(dumps, "Auctionator.lua"))
        # per-character bridge dumps land in WTF (forward slashes for glob);
        # WoW names the SavedVariables file after the ADDON, not the global.
        wtf = ("C:/Program Files (x86)/World of Warcraft/_forever_/WTF"
               "/Account/MISTUHDKIM")
        watch.append(wtf + "/*/SavedVariables/DecadesMarket.lua")
        watch.append(wtf + "/*/*/SavedVariables/DecadesMarket.lua")
        # legacy pre-rename dumps (addon was ZinkoMarketBridge)
        watch.append(wtf + "/*/SavedVariables/ZinkoMarketBridge.lua")
        watch.append(wtf + "/*/*/SavedVariables/ZinkoMarketBridge.lua")
    watch = [w for w in watch]
    print(f"wowd watching: {watch} every {a.interval}s")

    known = {}
    out_json = os.path.join(ROOT, "out", "market_latest.json")
    trend_json = os.path.join(ROOT, "out", "trend_latest.json")
    craft_json = os.path.join(ROOT, "out", "craft_latest.json")

    # one-time recipe catalog (idempotent; cheap when table already populated)
    try:
        import sqlite3
        db = os.path.join(ROOT, "out", "wow_market.db")
        need = True
        if os.path.exists(db):
            c = sqlite3.connect(db)
            try:
                need = c.execute("SELECT COUNT(*) FROM recipes").fetchone()[0] == 0
            except sqlite3.OperationalError:
                need = True
            c.close()
        if need:
            import_prof_catalog.main(["--db", db, "--quiet"])
    except Exception as e:
        print(f"wowd: catalog import skipped: {e}")

    while True:
        changed, stamps = [], {}
        for pat in watch:
            import glob as g
            for f in g.glob(pat):
                dg = digest(f)
                if dg and known.get(f) != dg:
                    stamps[f] = dg
                    changed.append(f)
        if changed:
            ts = time.strftime("%H:%M:%S")
            problems = []

            def stage(name, fn):
                try:  # in-process: subprocess pipes are blocked in sandboxed contexts
                    fn()
                    return True
                except Exception as e:  # daemon must survive anything
                    problems.append(f"{name}: {e}")
                    return False

            ok = stage("ingest", lambda: ingest_wow.main(changed))
            if ok:
                # a file is only marked as seen once it was ingested; a failed one is retried next cycle
                known.update(stamps)
                stage("analyze", lambda: analyze_wow.main(["--json", out_json]))
                stage("trend", lambda: trend_wow.main(["--json", trend_json]))
                stage("craft", lambda: craft_wow.main(["--json", craft_json, "--quiet"]))
            # The board is re-rendered on every cycle, even when a stage above failed: it re-reads the latest
            # outputs and rewrites loose decades/MarketBoard.lua AND addon/DecadesMarket/BoardData.lua (the
            # copy the addon carries). Copying that file into the installed addon folder is a sync step
            # this daemon does not do: it never writes into the game folder.
            # lists.json is the sidecar's copy of guild needs, the watchlist and the shopping
            # lists, from a saved-variable file in this cycle. Any other file is ignored.
            stage("board", lambda: (export_decades.main([]), sync_lists.publish(changed, os.path.join(ROOT, "out", "decades"))))
            if a.sync_game:
                stage("sync", lambda: print("board synced to the game folder (/reload to load it)"
                                            if sync_board() else "game board already current"))
            if problems:
                print(f"[{ts}] cycle with problems: " + "; ".join(problems))
            else:
                print(f"[{ts}] cycle ok: {len(changed)} file(s); board refreshed (addon/DecadesMarket/BoardData.lua)")
        time.sleep(a.interval)


if __name__ == "__main__":
    main()
