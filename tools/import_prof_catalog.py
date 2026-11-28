"""Import Decades' ProfCatalogForever.lua (Forever recipe DB2 export) into wow_market.db.

The catalog ships inside DecadesGuildOps/Data/ProfCatalogForever.lua:
  ns.ProfCatalog = { build, F, professions, specs, stations, recipes }
  recipes[spellID] = {line,yellow,grey,out_item,out_qty,enchant,reqSkill,spec,
                      focus,src,recipe_item,category,{reagent,qty,...}}
(All tables are plain data; we strip the `local ... = ...` preamble, expose the
table as a global, and feed it through the same SV parser as game dumps.)

Usage:
  python import_prof_catalog.py [--catalog PATH] [--db wow_market.db]
"""
from __future__ import annotations

import argparse
import os
import sqlite3
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sv_parser  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_CATALOG = (r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface"
                   r"\AddOns\DecadesGuildOps\Data\ProfCatalogForever.lua")

CATALOG_SCHEMA = """
CREATE TABLE IF NOT EXISTS recipes(
  spell_id INTEGER PRIMARY KEY, profession INTEGER, out_item INTEGER, out_qty INTEGER,
  recipe_item INTEGER, category INTEGER, src INTEGER, spec INTEGER,
  yellow INTEGER, grey INTEGER);
CREATE TABLE IF NOT EXISTS recipe_reagents(
  spell_id INTEGER, item_id INTEGER, qty INTEGER,
  PRIMARY KEY(spell_id, item_id));
CREATE TABLE IF NOT EXISTS catalog_meta(key TEXT PRIMARY KEY, value TEXT);
"""


def load_catalog(path):
    """Read the Decades catalog file, neutralize its Lua preamble, parse as SV data."""
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        text = fh.read()
    # The file is data-only; make the namespaced table a plain global for our parser.
    text = text.replace("local ADDON, ns = ...", "", 1)
    text = text.replace("ns.ProfCatalog", "ProfCatalogForeverData", 1)
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False,
                                     encoding="utf-8") as tf:
        tf.write(text)
        tmp = tf.name
    try:
        sv = sv_parser.parse_file(tmp)
    finally:
        os.unlink(tmp)
    cat = sv.get("ProfCatalogForeverData")
    if not isinstance(cat, dict):
        raise SystemExit("catalog did not parse into a table")
    return cat


def as_list(x):
    """The parser returns Lua array tables as dicts keyed 1..n; normalize."""
    if isinstance(x, dict):
        ks = sorted(k for k in x if isinstance(k, int))
        return [x[k] for k in ks]
    return list(x)


def import_catalog(cat, conn):
    recipes = cat.get("recipes") or {}
    n_rec = n_reag = 0
    items = recipes.items() if isinstance(recipes, dict) else enumerate(recipes, 1)
    for k, entry in items:
        try:
            spell = int(k)
        except (TypeError, ValueError):
            continue
        e = as_list(entry)
        if len(e) < 13:
            continue
        # Lua arrays come back 0-indexed python lists in parser order:
        out_item, out_qty = e[3], e[4]
        conn.execute(
            "INSERT OR REPLACE INTO recipes VALUES(?,?,?,?,?,?,?,?,?,?)",
            (spell, int(e[0]), int(out_item), int(out_qty or 1),
             int(e[10] or 0), int(e[11] or 0), int(e[9] or 0), int(e[7] or 0),
             int(e[1] or 0), int(e[2] or 0)))
        n_rec += 1
        conn.execute("DELETE FROM recipe_reagents WHERE spell_id=?", (spell,))
        reag = as_list(e[12])
        if reag:
            rl = reag
            for i in range(0, len(rl) - 1, 2):
                try:
                    conn.execute("INSERT OR REPLACE INTO recipe_reagents VALUES(?,?,?)",
                                 (spell, int(rl[i]), int(rl[i + 1] or 1)))
                    n_reag += 1
                except (TypeError, ValueError):
                    continue
    conn.execute("INSERT OR REPLACE INTO catalog_meta VALUES('build',?)",
                 (str(cat.get("build", "?")),))
    conn.execute("INSERT OR REPLACE INTO catalog_meta VALUES('imported',?)",
                 (str(int(__import__("time").time())),))
    return n_rec, n_reag


def ensure_schema(conn):
    conn.executescript(CATALOG_SCHEMA)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--catalog", default=DEFAULT_CATALOG)
    ap.add_argument("--db", default=os.path.join(ROOT, "out", "wow_market.db"))
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args(argv)

    if not os.path.exists(a.catalog):
        print(f"catalog not found: {a.catalog}")
        return 1
    cat = load_catalog(a.catalog)
    conn = sqlite3.connect(a.db)
    ensure_schema(conn)
    n_rec, n_reag = import_catalog(cat, conn)
    conn.commit()
    if not a.quiet:
        print(f"catalog build {cat.get('build')}: {n_rec} recipes, {n_reag} reagent rows -> {a.db}")
    conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
