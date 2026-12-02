# Decades Market

**Current tree: addon 2.23.1.** `addon/DecadesMarket/DecadesMarket.toc` and `addon/DecadesMarket/Core.lua` both say 2.23.1. This repository (`bottlefedchaney808/decades-market`) is that tree. 2.23.1 names the disenchant page Enchanting (`/dm enchanting`, `/dm open enchanting`). 2.23.0 added that page: gear listed cheaper than the expected sale of what it disenchants into, plus one or two tooltip lines for that yield. The disenchant tables are the ones already installed with Decades GuildOps. 2.22.1 sorts the Resets tabs: consumables are buffs (elixirs, flasks, food, and potions that buff, heal or restore mana), materials are the goods used to craft those plus other trade goods, and gear is armor and weapons without profession tools. 2.22.0 shows units a day on Resets, Invest and Sniper, and splits resets into those tabs. 2.21.1 finishes a scan that is already saving, keeps suggested posts one copper above a guildmate, reads every owned auction, and counts every crafted output on the pipeline board. The changelog is `addon/DecadesMarket/README.md`. Commits before the 2.13.0 publish were handoff markdown through 2.7.0. Addon snapshots are in `backups/game-*` (newest full copy before 2.13.0: `backups/game-20261127-2.12.4`). Not in git: SavedVariables (`backups/sv-*`, `dumps/`), `out/wow_market.db`, and `backups/DecadesMarket-53MB-overflow-20261124.lua`.

The auction tools behind the Market page in Decades. Built to be part of that
install, not a side project.

## What he ships in the addon

`decades/Market.lua` goes in `DecadesGuildOps/Features/`, loaded after
`decades/MarketBoard.lua`. See `DECADES_HANDOFF.md` for mounting that page.

The larger job — scanner, price store, pooled guild scans, desktop sync — is
`HANDOFF_2.21.1.md` is the walkthrough for the Decades GM to add 2.17 through 2.21.1 into their Market. Do not replace their `Features/Market*.lua` with `decades/Market.lua`. `HANDOFF_INTEGRATION.md` (revision 4, written for addon 2.7.0; read its current-tree note first). The reference addon is `addon/DecadesMarket/` at 2.23.1. Its README covers 2.8.0 through 2.23.1. Section 0a of the integration handoff is only what was proven as of 2.7.0. Port the maths from the live folder. Do not treat the Python mover
ranking as the spec.

Formulas and thresholds through 2.7.0, for the addon and for the pipeline board (squeeze, breakout
and drain included), are in `CALCULATIONS.md`. Later addon rules are in `addon/DecadesMarket/README.md`.

## What produces the numbers

`run_watcher.bat` runs `python tools\wowd.py --interval 300`.

Each cycle:

1. `tools/ingest_wow.py` reads the `DecadesMarket` SavedVariables dump.
2. `tools/analyze_wow.py`, `trend_wow.py`, `craft_wow.py` write the boards.
3. `tools/export_decades.py` writes `out/decades/market.json`.

`Features/MarketBoard.lua` is that board as one Lua global,
`DecadesMarketBoard`. The desktop app should overwrite that file on sync.
Do not put it in `DecadesGuildOps_Data/Data.lua`. That file is replaced whole.

**The standalone addon carries its own copy of the board (2.3.0).** DecadesGuildOps used to load
`MarketBoard.lua`; an update of that addon removed the file, and the Movers tab's Pipeline view
disappeared with it. `tools/export_decades.py` (run every cycle by `tools/wowd.py`) now also writes
`addon/DecadesMarket/BoardData.lua`, listed in the addon's toc before `Data.lua`. It keeps the board
in the addon's own namespace and publishes the global `DecadesMarketBoard` only when none exists or
the existing one has an older `generatedAt`; the addon reads whichever of the two is newer. **The
`BoardData.lua` in the INSTALLED addon folder
(`...\_forever_\Interface\AddOns\DecadesMarket\BoardData.lua`) is what a sync step must overwrite**
to refresh the board in game; nothing here writes into the game folder. Without a board the
Pipeline control stays on screen, disabled, and its tooltip says what produces one.

## The other addon

`addon/DecadesMarket/` (2.23.1 in this checkout) is the standalone addon: its own scanner, window (`/dm`),
watchlist, tooltip trends, bag value, movers, and a momentum meter. 2.4.0 adds posting at a
smart price, a weekday pattern and an in-game vendor-flip page. 2.5.0 adds cancel-and-repost
from My auctions, a crafting-cost floor on the smart price, and 35 days of price history.
2.5.1 makes the cancel work (the addon now asks the house for your auctions), corrects the
unit price of owned auctions, and adds crafting flips (craft and sell to a vendor).
2.5.2 to 2.5.5 fix "the auction house is busy" after posting. 2.6.0 adds buying (a Buy
panel fed by every page that recommends a purchase). 2.7.0 prices each version of a gear
item separately, searches by name, refuses single items under 1s, says when the house has
stopped answering, and removes the hitch on leaving the auction house. It is also the dump
pipe: `/dmdump` writes the SavedVariables this pipeline ingests. The Decades Market page
is the analysis; the window is the reference for the features still to be ported. See
`addon/DecadesMarket/README.md`.

## Run it

Python 3.11+. No extra packages.

```
selfcheck.bat
run_watcher.bat
```

`out/wow_market.db` is a working database from a live realm so the tools run
before the first scan. Raw character dumps from 2026-11-09 are in `dumps/`. Later SavedVariables snapshots, including the 53 MB file that failed to load on 2026-11-24, are in `backups/`.
