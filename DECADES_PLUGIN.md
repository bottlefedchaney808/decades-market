# Decades Market → Decades plugin module — data contract v1

**Current tree: addon 2.22.0** at `addon/DecadesMarket/` in this repository. The walkthrough for adding 2.17 through 2.21.1 is `HANDOFF_2.21.1.md`. Commits before the 2.13.0 publish were handoff markdown through 2.7.0. `out/decades/` is generated on the machine that runs the watcher and is not committed; `addon/DecadesMarket/BoardData.lua` is the board shipped with the addon.

For the Decades app/addon owner: this is everything the pipeline hands over. We do the
work; the desktop app adds the `market` dataset to the sync, the addon shows a Market
page. We never patch DecadesGuildOps, never write its `Data.lua`, never touch the game
folder.

Pipeline status: running on the game box (`wow_market/`), refreshed every watcher cycle
(Auctionator autoscan ≈ 15 min). Files under `wow_market/out/decades/` are rewritten
atomically (tmp + rename) — safe to read at any moment.

## What we hand over (three renderings of the same payload)

| File | Use |
| --- | --- |
| `market.json` | The dataset as JSON — easiest to merge in the desktop app. |
| `market_dataset.lua` | `local market = { ... }` — the dataset table alone, ready to paste as `datasets.market` when the app writes its inbox. |
| `market.lua` | Complete format-2 inbox envelope, self-validated. Preview only — do not ship alongside the real `DecadesGuildOps_Data/Data.lua` (both set `DecadesGuildOpsInbox`). |

Envelope facts we matched against the installed addon (`Features/Inbox.lua`,
`Features/InboxLogic.lua`, format 2): datasets are plain Lua tables (no `encoding`
field), extra envelope fields are tolerated (forward compat), dataset readers register
a version spec, big payloads may part via `DecadesGuildOpsInbox_Add` — ours is ~6 KB,
well inside one inline dataset, so no parts needed.

## Where it plugs in (observed on a live sync, 2026-11-09)

The desktop app (`AppData\Local\Decades\Decades.exe`, Tauri profile at
`AppData\Local\gg.decades.desktop`) already owns the full loop this dataset joins:

- **Upload side:** it reads the account SV `WTF\Account\<acct>\SavedVariables\DecadesGuildOps.lua`
  (`config.json: syncedPaths`) — the addon's `DecadesGuildOpsDB` with streams
  `craft_sale, gold_received, session, level_up`, seq/ack bookkeeping, per-character
  GUIDs. It keeps timestamped backups of these files in `gg.decades.desktop/backups/`.
- **Download side:** it *generates* `Interface\AddOns\DecadesGuildOps_Data\Data.lua`,
  which currently carries exactly the envelope we match — `DecadesGuildOpsInbox`,
  `format = 2`, `generatedAt`, `manifest`, `acks`, and **20 datasets**:
  `schedule, mains, members, profiles, events, lfg, personal, notes, rivalries, sims,
  item_sims, accolades, accolade_rules, recruits, bank_needs, loot_tiers, polls,
  parses, leaderboards, appearances` (all `{version=1, generatedAt, ...}`).
- **Sync cadence:** observed roughly every login and every couple of hours.

So `market` is simply the **21st dataset** in that `datasets` table — same shape, same
budget class (~6 KB vs the whole file's ~230 KB). `market_dataset.lua` pastes directly
as `datasets.market`; `market.json` is the same payload for the app's own data model.

**v1.1 idea, cheap for you:** your addon already streams `craft_sale` (real guild
craft-sale events). Merged with our per-recipe `crafts` board (margin vs live AH) that
becomes "what the guild actually sells and what it's actually worth" — the two halves
are already collected, nobody needs new harvesting.


## Dataset `market`, version 1

All prices are **copper integers** unless the field name ends in `_pct` / `roi`
(floats). Item identity is numeric `itemID` only — the page should localize names with
`GetItemInfo` on demand (our side has no name DB).

```lua
market = {
  version = 1,
  generatedAt = 1794272495,        -- unix, pipeline time
  realm = "PvP",                   -- GetRealmName of the scanning account
  source = "decades-market",

  index = {                        -- whole-economy tape (median log-price gauge)
    state = "BEAR",                -- "BULL" | "CHOP" | "BEAR"
    median_copper = 2200,          -- median current buyout across ~4.9k items
    ret_pct = 0.0,                 -- index move since first snapshot (grows in)
    breadth_up_pct = 0.0,          -- % items up vs previous snapshot
    snapshots = 2,                 -- snapshots accumulated (trends arm as this grows)
  },

  movers = { up = { {i=, ret_pct=}, ... }, down = { ... } },  -- top 10; ret_pct is a true % change when ret_kind = "pct"
  breaks = {                       -- current price outside Auctionator's trailing low/high box
    up   = { {i=, p=}, ... },      --   tightest-box up-breaks (A+ setups first)
    down = { {i=, p=}, ... },
  },

  flips = {                        -- vendor→AH arbitrage, priced with vendor cache
    { i=, buy=, sell=, net= }, ... --   top 15 by net
  },

  squeeze = { {i=, box_pct=}, ... }, -- box narrowing (consolidation), top 10
  drain   = { {i=, stock=}, ... },   -- stock falling while price holds, top 10

  crafts = {                       -- recipe economics vs live AH prices
    priced = 751, total = 2490,    -- recipes whose mats AND output are AH-priced
    top = { {spell=, out=, net_unit=, roi=, prof=}, ... },  -- top 15 by copper per output
  },

  chars = {                        -- per-character boards (only when DecadesMarket
    ["Char-Realm"] = {             --   v2 is installed in the game; empty otherwise)
      known = 312,                 --   catalog recipes the character knows
      priced = 84,                 --   of those fully priceable now
      top = { {spell=, out=, net_unit=, mats_owned=}, ... }, -- mats_owned = # mats already in bags
    },
  },
}
```

`net_unit` (2.21.1) is copper per output after the house cut on every output the recipe makes: `net = sale*(1-0.05)*out_qty - reagent_cost`, then divide by `out_qty` (or by 1 when `out_qty` is missing). A one-output recipe is unchanged. Before 2.21.1 `out_qty` did not multiply the sale, so a multi-output recipe was far too low. `HANDOFF_2.21.1.md` has the worked example.

Budget: lists are capped as noted (10–15 rows); whole dataset < 10 KB, so no chunking
and no `DecadesGuildOpsInbox_Add` parts. If a future version needs more, we bump
`version` and follow the parts contract already in your InboxLogic.

## Suggested plugin module shape (your side, for reference)

- Dataset reader registered for `market` with `spec = { version = 1 }`.
- One "Market" page: header = index.state + breadth + median; tabs/sections = Movers,
  Breaks, Flips, Squeeze/Drain, Crafts (+ per-char blocks when `chars` is non-empty).
- Item rows: `GetItemInfo(itemID)` for name/icon/quality; render copper via your
  money formatter; "stale data" flag when `generatedAt` is older than ~2 h.

## Cadence & freshness

- Pipeline writes only when the Auctionator scan data actually changed (≈ every 15 min
  while the game runs; silent when the game is off).
- Recommended page behavior: show `generatedAt`; grey out boards older than 2 h.

## Roadmap versions (heads-up, not promises)

- v1.1: `alerts` — deduped signal stream (breakouts, band walks, event tags) once
  enough snapshots accumulate for z-scores.
- v2: per-item percentile bands (`buy ≤P10 / sell ≥P90`) — needs ~3 days of snapshots.
- Later: if you want the pipeline in the cloud instead of the game box, the same
  folder runs unchanged on any Linux box (single Python 3.12, stdlib only); the
  three files here are the entire interface.

## Preview in-game without the app

Temporarily disable the real `DecadesGuildOps_Data/Data.lua` and load `market.lua`
(rename to a `.lua` your loader picks up, same AddOns tree). It sets
`DecadesGuildOpsInbox` exactly like the app's file; the addon will ingest `market`
like any dataset. Remove it before real syncs — the app's file owns the envelope.

## Contact surface

Everything lives in `wow_market/` in the default workspace:
`tools/` = pipeline (ingest / analyze / trend / craft / export),
`addon/DecadesMarket/` = optional in-game character dumper (v2, staged not
installed — game-folder writes need the user's go-ahead),
`out/decades/` = the three handover files, regenerated every cycle.
