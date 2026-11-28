# Decades Market 2.1.0

An in-game auction-house companion with its **own scanner**, plus the SavedVariables dump
the external Python pipeline (`wow_market/tools/ingest_wow.py`) has always read. Plain Lua
5.1, no libs, no XML. Auctionator is **optional**: with it installed it fills in items we
have not scanned; without it everything works from our own scans.

## What it does

- **Scanner** (`Scan` button in the window header, or `/dm scan`, at the auction house):
  one `C_AuctionHouse.ReplicateItems()` request, read in small time-budgeted batches, one
  entry per item. Never automatic. 15 minutes between scans (Auctionator's figure; the
  server's own limit is unknown), kept in the saved variables so it survives `/reload`.
  Progress shows in the window; a one-line summary prints at the end and a dump follows.
- **Window** (`/dm`): Pulse (market index, movers, your bag value, and category trends), Bags,
  Watch, Movers, Ledger (your auctions, price snapshots), Settings (including the price source),
  and an item card (click any row) with trend, 1/3/7/14-day change, range bar, order book and
  time to sell. See "Reading the market at a glance".
- **Watchlist and alerts**, **item tooltips** (price when Auctionator is not printing one,
  trend, range, verdict, stack value, market price, signals), **minimap button**.
- **Depth and sell-through data** for the next UI job: `ns.Data.Depth`, `SellRate`,
  `TimeToSell` (see below).
- **Dump** for the pipeline: unchanged purpose and safety behaviour.
- **Analysis board** (optional global `DecadesMarketBoard`, shape in `DECADES_HANDOFF.md`).

Everything that touches an API the client might lack is existence-checked and
pcall-guarded: a missing API degrades one feature, it does not raise.

## Slash commands

| Command | Does |
| --- | --- |
| `/dm` | open / close the window |
| `/dm scan` | scan the auction house (must be open; 15 min apart). `scan force` overrides our own limit, `scan cancel`, `scan status` |
| `/dm scantest` | debug: one scan attempt with the auction house **closed**, watched for 30s; prints what the call returned, whether `REPLICATE_ITEM_LIST_UPDATE` arrived and how `GetNumReplicateItems()` read before and after. Shares the scan cooldown. If rows arrive they are processed as a normal scan. The outcome is saved in `DecadesMarketDB.scan.tests` |
| `/dm storeinfo` | size and age of our price store |
| `/dm show`, `/dm bags`, `/dm item <link\|id>` | open the window on a tab / an item card |
| `/dm watch <link\|id> [below <price>] [above <price>]`, `/dm unwatch`, `/dm watchlist` | watchlist. Prices: `12g50s`, `1.5g`, `50s`, bare number = gold |
| `/dm minimap` | show or hide the minimap button |
| `/dm dump` or `/dmdump` | force a dump now |
| `/dm status` or `/dmdump status` | dump state, Auctionator link, saved set |
| `/dm help` | list every command |

## Price source

Setting `priceSource` (Settings tab, button "Price source"): `auto` (default), `own`,
`auctionator`.

- `auto`: per item, whichever entry was seen more recently (the later recorded scan-day), ours
  on a tie; Auctionator's fills in the items we have not scanned. Tooltips, window, watchlist
  and the dump all follow it.
- `own`: only our store. `auctionator`: only Auctionator's.

The dump's `prices_from` says which was used: `own_scan`, `merged_scan` (auto with both),
`db_table` / `realm_savedvar` (Auctionator). See [DUMP_SPEC.md](DUMP_SPEC.md).

## Our price store

Account-wide saved variable `DecadesMarketPrices`, one record per realm, keyed by itemID
(a string, like Auctionator). **Random-suffix gear shares one entry per itemID** ("of the
Eagle" and "of the Bear" versions are priced together; the minimum is the cheapest of
them). Each entry uses Auctionator's layout: `m` (current minimum buyout per unit),
`h[day]` / `l[day]` (highest / lowest of the day's lows, `l` only when different),
`a[day]` (most units listed that day), same day epoch. Beside them: `n` (auctions listed),
`mk` (market price: the unit price at which the cheapest 15% of listed quantity is
covered, so one bait listing cannot drag it down; for very deep markets it is a lower
bound), the price ladder `ld`/`lx`/`lt`, and sell-through accumulators `sr`. History is
pruned at 21 days. Measured with ~4,900 items: 2.4 MB after the first scan, +about
0.15 MB per extra day with one scan a day, so roughly 5 to 6 MB at steady state, more if
you scan several times a day (every extra scan on a day adds `l` entries).

Rows with a buyout of 0 (bid-only) are skipped. Unit price is `floor(buyout / count)`.

## Depth (order book)

`ns.Data.Depth(id)` returns the cheapest-first ladder of the latest own scan:
`{ price, qty, cum, bucket }` per level, with `.total`, `.auctions`, `.scanned`, `.exact`,
`.market` on the array. The first 8 levels are exact unit prices; the rest are up to four
premium buckets (to +10%, +25%, +50%, beyond) labelled by the lowest price they hold, so
at most 12 levels (36 numbers) per item. Empty for items that come from Auctionator.
`ns.Data.UnitsAtOrBelow(id, price)` answers "how many units are listed at or below X"
(exact within the exact levels; a bucket counts whole once its lowest price is within
reach). The ladder is also written to the dump (`depth`).

## Time to sell (an estimate)

Replicate rows carry no auction ID, so single auctions cannot be followed. The signal is the
change of an item's ladder between two scans. Units that vanish from a price level either
sold, were cancelled or expired. Method (the same text is in `Store.lua`):

- A pair of scans more than 12 hours apart is discarded (the shortest auction lasts 12
  hours, so sold and expired cannot be told apart); so is a pair under 6 minutes apart. The
  reason is counted in `DecadesMarketPrices.realms[realm].pairs` / `pairTotals`.
- Each level records the shortest time-left band among its auctions. A level only counts
  when no auction in it could have expired in the interval (the interval is below the
  band's lower bound: 0 / 0.5 / 2 / 12 hours).
- Levels are grouped by how far above the previous scan's cheapest price they were: at
  market (to +2%), to +10%, +25%, +50%, beyond. A group counts when at least half its
  units are testable; units that disappeared are scaled up to the whole group. New
  listings are never subtracted, so heavy relisting makes the rate too low and cancels
  make it too high.
- Older evidence fades (x0.95 per new pair).
- `ns.Data.SellRate(id)`: per-group rate (units/hour) with its evidence (units, hours,
  pairs) and an overall grade. `ns.Data.TimeToSell(id, price)`: hours = units listed at
  or below `price` / the summed rates of the groups up to `price`'s group (buyers take the
  cheapest units first, so a unit waits behind everything cheaper). Returns `nil` plus a
  reason whenever the evidence is not enough, never a made-up number. Grades: none, low
  (2 pairs, 2 hours, 3 units sold), fair (4 / 8 / 10), good (8 / 24 / 30).

It only gets better with repeated scans, ideally a few hours apart and several times a day.

## Vendor prices and your auctions

- **Vendor prices**: two different numbers, kept apart. `Data.VendorBuy(id)` is what a
  merchant *charges*: recorded whenever a merchant window opens (`ns.db.vendor`), only for
  unlimited-stock items with a plain gold price, per unit, Auctionator's cache as the fallback
  (the cost side of a vendor-to-AH flip, and what the dump's `vendor_prices` carries).
  `Data.VendorSell(id)` (also `Data.Vendor`) is what a vendor *pays you*: the 11th return of
  `C_Item.GetItemInfo`, which needs the item cached. The "Vendor it / Sell on AH" verdict in the
  tooltip and the Bags tab compare the AH against that one; when it is unknown (item not cached
  yet, or it cannot be sold) there is no verdict, never a verdict from the merchant's price.
- **Your auctions** (`ns.db.ledger`): fed by `OWNED_AUCTIONS_UPDATED`, so auctions posted
  through the default UI count. The first list seen is a baseline (those were posted at
  unknown times); later new auctions become rows with their unit price, quantity and state
  (`active`, `sold`, `gone`). Auctionator's older posting history is merged in before the
  first ledger row.

## Reading the market at a glance

Everything below comes from one place (`Data.lua`), so a trend arrow means the same thing in a
list row, a category tile, the item card and the tooltip.

**Trend classification** (`Data.Classify`, `Data.Trend(id)`). The change is the current price
against the average of the *earlier* recorded days of the 14-day window (the same number as the
percentage in the lists).

- Fewer than 3 recorded days: "Not enough history", no arrow direction. One or two points are never guessed from.
- Under 3% either way: flat (a grey bar). 3% to 8%: *drifting* (a small arrowhead). 8% to 20%: *moving* (arrowhead with a shaft). 20% or more: *spiking* (a doubled arrowhead with a shaft).
- 20% or more is always "Spiking" (up) or "Crashing" (down).
- Otherwise, if the 14-day range is at least 10% wide and the price sits in its lowest fifth and is not falling: "Bottoming"; in its top fifth and not rising: "Topping".
- Otherwise "Drifting up" / "Rising", "Drifting down" / "Falling", or "Flat".

Green is up, red is down, grey is flat; an arrow for a price that is more than 3 scan-days old is drawn faded.

**Change over 1, 3, 7 and 14 days** (`Data.Changes(id)`). History has one point per recorded
scan-day and gaps. "N days ago" is the latest recorded day minus N. If that exact day was not
scanned, the nearest *earlier* recorded day within a tolerance stands in for it (1 day: none,
3 days: 1 day, 7 days: 2 days, 14 days: 3 days); a later day is never used, and with no
qualifying day the card shows a muted dash and "no history that far". When a stand-in was used
the cell says so ("vs 4d earlier").

**Range bar** (`Data.Range(id)`): the 14-day low to high, a gold marker for the current price and
a white tick for the average. The caption says "Cheap right now" in the lowest fifth,
"Expensive right now" in the highest fifth. Rows in Bags, Watchlist, Ledger and the category view
carry a compact version.

**Categories** (Pulse, "Categories"): tiles for herbs, ore and metal, cloth, leather, enchanting,
gems, food and cooking, consumables, other trade goods, weapons and armor, everything else, and an
"Uncategorised" remainder for ids the client does not know. Grouping uses the item class from
`C_Item.GetItemInfoInstant`, done lazily (400 items per window paint, a progress line while it
runs). A tile's number is the median move of its items against their own first day in the window,
and its arrow, word and sparkline are classified from that index like any other series. Click a
tile for the category's items, biggest movers first.

**Order book and time to sell** (item card). The book draws units per price level cheapest first
with the running total, the market price marked with a gold edge and the premium buckets faded and
labelled by their lowest price. Time to sell shows an estimate at five price points (1% under the
cheapest, the cheapest, the market price, 10% and 25% above) with its confidence grade and one
sentence on what it rests on. With no own scan (price from Auctionator) or no evidence yet the
panel says what is needed instead ("Needs a few scans a few hours apart").

## Files (toc load order)

`Core.lua` namespace, SavedVariables, message bus, slash router. `Data.lua` every lookup
and the source selection. `Store.lua` our price store, ladder and sell-through maths.
`Dump.lua` the dump. `Scan.lua` the scanner. `Ledger.lua` vendor prices and auction
ledger. `Watch.lua`, `Tooltip.lua`, `Minimap.lua`, `UI.lua`.

SavedVariables: `DecadesMarketDB` (account-wide: settings, watchlist, snapshots, scan
bookkeeping and scantest results, vendor prices, ledger), `DecadesMarketPrices`
(account-wide: our price store) and `DecadesMarketDump` (per character, the pipeline's
input; format in [DUMP_SPEC.md](DUMP_SPEC.md)).

## Dump safety behaviour (unchanged from 1.4.0)

- A smaller harvest never replaces a bigger good dump. (Switching to an own-only source
  that holds fewer items than the previous dump keeps the old dump until a bigger one
  exists.)
- Login dump at 8s (retry at 45s), at most one per 10 minutes; `/dmdump` forces.
- If no price table is visible, itemIDs are probed in timed batches through
  Auctionator's API (only when Auctionator is installed); logging out mid-probe saves what
  was found.
- Closing the auction house re-dumps ~2s later (own 60s throttle, setting `autoDumpAH`);
  a finished scan triggers a dump too.

## Install

Copy this folder to `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\DecadesMarket`
and `/reload`. The two account-wide variables are saved on `/reload` or logout.

## Testing without the game

`tools/addon_test/run.js` loads the toc files into a Lua VM (fengari) with a strict stub of
the client API, a synthetic Auctionator, and a `C_AuctionHouse` replicate mock built from
the shapes the in-game probe recorded (240,670 rows, a 28,393-event storm, rows with item
data not loaded yet, bid-only rows). Scenarios cover scanning, failures, `/dm scantest`
(answering and silent servers), the price sources, ladders, scripted sell-through, vendor
and ledger records, and feed every dump through `tools/sv_parser.py` and
`tools/ingest_wow.py`. See the header of `run.js`. It cannot show real rendering, real
timing, or whether the real server answers.
