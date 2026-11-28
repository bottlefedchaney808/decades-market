# Decades Market 2.0.0

An in-game auction-house companion built on Auctionator's price data, plus the
SavedVariables dump the external Python pipeline (`wow_market/tools/ingest_wow.py`)
has always read. Plain Lua 5.1, no libs, no XML. Needs Auctionator (`## Dependencies`).
Optional: DecadesGuildOps (the Decades Market page there reads the pipeline's board).

## What it does

- **Window** (`/dm`): Pulse (market index, movers, your bag value), Bags (what each
  stack is worth on the AH vs a vendor), Watch, Movers, Ledger (your own postings and
  price snapshots), Settings.
- **Watchlist and alerts**: track an item, optionally with a `below` and/or `above`
  price; a chat line (and sound) when it crosses.
- **Item tooltips**: trend over the last 14 scan-days, price range, a sell-on-AH or
  vendor-it verdict, stack value, signals from the analysis board, watch state.
- **Minimap button**: left-click opens the window, right-click forces a dump, shift-click checks the watchlist, drag to move.
- **Dump** (unchanged purpose): copies Auctionator's price table, your posting history,
  vendor prices, crafting profile and bags into `DecadesMarketDump`. Shows nothing in
  game beyond a chat line.
- **Analysis board** (optional): if the global `DecadesMarketBoard` exists (written by
  `tools/export_decades.py`, shape in `DECADES_HANDOFF.md`) its movers, breakouts, flips,
  squeezes, drains and crafts appear as signals in tooltips and the window.

Everything that touches an API the client might lack is existence-checked and
pcall-guarded: a missing API degrades one feature, it does not raise.

## Slash commands

| Command | Does |
| --- | --- |
| `/dm` | open / close the window (help if the window is unavailable) |
| `/dm help` | list every command |
| `/dm show`, `/dm bags`, `/dm item <link\|id>` | open the window on a tab / an item card |
| `/dm watch <link\|id> [below <price>] [above <price>]` | track an item. Prices: `12g50s`, `1.5g`, `50s`, bare number = gold |
| `/dm unwatch <link\|id>`, `/dm watchlist` | stop tracking / list |
| `/dm minimap` | show or hide the minimap button |
| `/dm dump` or `/dmdump` | force a dump now |
| `/dm status` or `/dmdump status` | dump state, Auctionator link, saved set |
| `/decadesmarket` | same as `/dm` (1.4.0 printed status here; use `/dm status`) |

## Files (toc load order)

`Core.lua` namespace, SavedVariables, message bus, event hub, slash router, utilities.
`Data.lua` every Auctionator lookup (history, stats, movers, index, bags, board signals).
`Dump.lua` the dump. `Watch.lua`, `Tooltip.lua`, `Minimap.lua`, `UI.lua`.

SavedVariables: `DecadesMarketDB` (account-wide: settings, watchlist, price snapshots,
at most one per realm per hour, 90 kept) and `DecadesMarketDump` (per character,
the pipeline's input; format in [DUMP_SPEC.md](DUMP_SPEC.md)).

## Dump safety behaviour (unchanged from 1.4.0)

- A smaller harvest never replaces a bigger good dump.
- Login dump at 8s (retry at 45s), at most one per 10 minutes; `/dmdump` forces.
- If no price table is visible, itemIDs are probed in timed batches; logging out
  mid-probe saves what was found (`partial_id_probe`).
- New: closing the auction house re-dumps ~2s later (own 60s throttle, setting
  `autoDumpAH`) and refreshes the window.
- New, additive keys: `bag_qty` (itemID to total quantity) and `meta.money`.

## Install

Copy this folder to `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\DecadesMarket`
and `/reload`. Output: `WTF\Account\<ACCOUNT>\<REALM>\<CHAR>\SavedVariables\DecadesMarket.lua`
(flushed on `/reload` or logout). The pipeline only reads copies; it never writes into the
game folder.

## Testing without the game

`tools/addon_test/run.js` loads the toc files into a Lua VM (fengari) with a strict stub
of the client API and a synthetic Auctionator built from a real dump, then runs every
slash command, event and `ns.Data` function and feeds the written dump through
`tools/sv_parser.py` and `tools/ingest_wow.py`. See the header of `run.js` for the command.
It cannot test real rendering or whether a given API exists on build 1.60.1.
