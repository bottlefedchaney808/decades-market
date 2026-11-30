"""sync_lists.py — the picture of guild needs, the watchlist and the shopping lists.

The addon keeps those lists in step while the game is open (GuildSync.lua). This is the
sidecar's copy of the same facts, read from the saved-variable files the watcher already
sees. It never writes a game file.

  build(market_db, guild_cache, guild_settings) -> dict
  publish(paths, out_dir) -> dict | None   when one of the paths is a saved-variable file
"""
from __future__ import annotations

import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))


def _whole(v, least=1):
    if isinstance(v, bool) or v is None:
        return None
    if isinstance(v, float) and v != int(v):
        return None
    try:
        n = int(v)
    except (TypeError, ValueError):
        return None
    if n < least or n > 100000:
        return None
    return n


def _needs(cache):
    out = {}
    lists = cache.get("officerLists") if isinstance(cache, dict) else None
    if not isinstance(lists, dict):
        return out

    def take(section, kind, field):
        block = lists.get(section)
        if not isinstance(block, dict):
            return
        for guild in block.values():
            if not isinstance(guild, dict):
                continue
            for entry in guild.values():
                if not isinstance(entry, dict) or entry.get("del") is True:
                    continue
                item = _whole(entry.get("name"))
                qty = _whole(entry.get("n")) or 1 if kind == "send" else _whole(entry.get(field))
                if kind != "send":
                    qty = _whole(entry.get(field))
                if not item or not qty:
                    continue
                cur = out.get(item)
                if cur is None or (kind == "send" and cur["kind"] != "send"):
                    out[item] = {"qty": qty, "kind": kind}
                elif cur["kind"] == kind and qty > cur["qty"]:
                    cur["qty"] = qty

    take("bank_target", "bank", "target")
    take("guild_need", "send", "n")
    return out


def _watch(db, settings):
    ids = {}
    watch = db.get("watch") if isinstance(db, dict) else None
    if isinstance(watch, dict):
        for key, entry in watch.items():
            item = _whole(key)
            if item and isinstance(entry, dict):
                row = {"id": item}
                if _whole(entry.get("below")):
                    row["below"] = _whole(entry.get("below"))
                if _whole(entry.get("above")):
                    row["above"] = _whole(entry.get("above"))
                ids[item] = row
    market = None
    if isinstance(settings, dict):
        global_ = settings.get("global") if isinstance(settings.get("global"), dict) else {}
        market = global_.get("market") if isinstance(global_.get("market"), dict) else None
    arr = market.get("watch") if isinstance(market, dict) else None
    if isinstance(arr, list):
        for rec in arr:
            if isinstance(rec, dict):
                item = _whole(rec.get("id"))
                if item and item not in ids:
                    ids[item] = {"id": item}
    return [ids[k] for k in sorted(ids)]


def _shop(db):
    tools = db.get("tools") if isinstance(db, dict) else None
    lists = tools.get("lists") if isinstance(tools, dict) else None
    rows = []
    if not isinstance(lists, dict):
        return rows
    for name, lst in lists.items():
        if name == "Buy list" or not isinstance(lst, dict):
            continue
        for it in lst.get("items") or []:
            if not isinstance(it, dict):
                continue
            item, qty, cap = _whole(it.get("id")), _whole(it.get("qty")), _whole(it.get("max"))
            if item and qty and cap:
                rows.append({"list": name, "id": item, "qty": qty, "max": cap})
    rows.sort(key=lambda r: (r["list"], r["id"]))
    return rows


def _buy(settings):
    rows = []
    if not isinstance(settings, dict):
        return rows
    global_ = settings.get("global") if isinstance(settings.get("global"), dict) else {}
    market = global_.get("market") if isinstance(global_.get("market"), dict) else None
    buy = market.get("buyList") if isinstance(market, dict) else None
    lines = buy.get("lines") if isinstance(buy, dict) else None
    if not isinstance(lines, list):
        return rows
    for line in lines:
        if not isinstance(line, dict):
            continue
        src = line.get("src") if isinstance(line.get("src"), dict) else {}
        qty = 0
        for key, units in src.items():
            n = _whole(units)
            if n and key != "dm":
                qty += n
        if qty:
            cap = _whole(line.get("max")) or _whole(line.get("exp"))
            item = _whole(line.get("id"))
            if item and cap:
                rows.append({"id": item, "qty": qty, "max": cap})
    rows.sort(key=lambda r: r["id"])
    return rows


def build(market_db, guild_cache, guild_settings):
    """The lists, from the three saved tables. Missing tables count as empty."""
    market_db = market_db if isinstance(market_db, dict) else {}
    return {
        "version": 1,
        "needs": _needs(guild_cache),
        "watch": _watch(market_db, guild_settings),
        "shop": _shop(market_db),
        "buy": _buy(guild_settings),
    }


def publish(paths, out_dir):
    """Write lists.json when a path is DecadesMarket.lua or DecadesGuildOps.lua. Otherwise None."""
    import sv_parser  # local: the watcher already has tools/ on the path
    market = cache = settings = None
    seen = False
    for path in paths or []:
        base = os.path.basename(path).lower()
        if base not in ("decadesmarket.lua", "decadesguildops.lua", "zinkomarketbridge.lua"):
            continue
        try:
            parsed = sv_parser.parse_file(path)
        except Exception:
            continue
        if not isinstance(parsed, dict):
            continue
        seen = True
        if isinstance(parsed.get("DecadesMarketDB"), dict):
            market = parsed["DecadesMarketDB"]
        if isinstance(parsed.get("DecadesGuildOpsCache"), dict):
            cache = parsed["DecadesGuildOpsCache"]
        if isinstance(parsed.get("DecadesGuildOpsSettings"), dict):
            settings = parsed["DecadesGuildOpsSettings"]
    if not seen:
        return None
    data = build(market, cache, settings)
    os.makedirs(out_dir, exist_ok=True)
    dest = os.path.join(out_dir, "lists.json")
    tmp = dest + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=1, sort_keys=True)
    os.replace(tmp, dest)
    return data
