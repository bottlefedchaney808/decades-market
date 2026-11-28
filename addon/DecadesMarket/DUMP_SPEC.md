# DecadesMarketDump format — v2 (field list written for addon 2.0.0; timing corrected against 2.13.0)

The live addon is 2.13.0 in this folder. The field list below is the v2 shape. Per-version prices are still not in the dump (`HANDOFF_INTEGRATION.md` section 6). Where this file and `Dump.lua` disagree, `Dump.lua` wins.

SavedVariable file: `WTF/Account/<ACCOUNT>/<REALM>/<CHARACTER>/SavedVariables/DecadesMarket.lua`
(SavedVariablesPerCharacter). Plain Lua table `DecadesMarketDump`; parsed externally by
`tools/sv_parser.py` and ingested by `tools/ingest_wow.py` (source="decades_market").

v1 = market data (prices / posting_history / vendor_prices). **v2 adds the
character's crafting profile (`craft`) and bag contents (`bags`)** for the
craft-margin board (`tools/craft_wow.py`), which joins recipe data from
Decades' `ProfCatalogForever.lua` (imported by `tools/import_prof_catalog.py`).

```lua
DecadesMarketDump = {
  ["meta"] = {
    ["version"] = 1,
    ["when"] = 1794268963,          -- time() at dump
    ["source"] = "DecadesMarket",
    ["addon_version"] = "1.0.0",
    ["realm"] = "Stormrage",         -- GetRealmName()
    ["faction"] = "Horde",
    ["region"] = "enUS",
    ["character"] = "Mistu",
    ["db_realm_key"] = "Stormrage",  -- key used inside Auctionator's price DB
    ["scan_day0"] = 1577836800,      -- Auctionator epoch (days-since offset base)
    ["probe_id_cap"] = 300000,
    ["auctionator"] = 1,             -- API v1 present
    ["prices_from"] = "db_table",    -- db_table | realm_savedvar | id_probe | partial_id_probe | none
                                     --   2.1.0 adds: own_scan | merged_scan (see below)
    ["price_count"] = 4866,
    ["posting_history_items"] = 49,
    ["vendor_price_items"] = 308,
    ["forced"] = 1,                  -- only when /dmdump
  },
  ["prices"] = {                     -- keyed by numeric itemID (variant keys like
    ["15115"] = {                    --   "g:45000:522" kept verbatim as string keys)
      ["p"] = 600,   -- m: last seen minimum buyout, copper  -> prices(kind=m)
      ["e"] = 1,     -- data considered exact (1/0)
      ["t"] = 2504,  -- latest scan-day with history, days since scan_day0
      ["h"] = 600,   -- highest low price on day t           -> kind=h
      ["l"] = 700,   -- lowest low price on day t (omitted = same as h) -> kind=l
      ["q"] = 31,    -- max available quantity on day t      -> kind=a
    },
  },
  ["posting_history"] = {            -- mirror of AUCTIONATOR_POSTING_HISTORY (our own posts)
    ["2962"] = { {["price"]=200, ["quantity"]=1, ["time"]=1794068552}, },
  },
  ["vendor_prices"] = {              -- mirror of AUCTIONATOR_VENDOR_PRICE_CACHE
    ["236"] = 2795,                  -- vendor sell price, copper
  },
}
```

Notes
- Booleans are written as 1/0 where possible; SV parsers get either.
- `prices` harvest preference: live `Auctionator.Database.db` table, else the live
  (deserialized) realm entry in `AUCTIONATOR_PRICE_DATABASE`, else timed itemID probing.
- A failed/smaller harvest never overwrites a bigger good dump (see `CommitDump`).
- Throttle: auto dump on login (8s, retry 45s), min 10 min apart; `/dmdump` forces,
  `/dmdump status` or `/dm status` prints state. Since 2.7.0, and still in 2.13.0, closing
  the auction house does not rebuild the dump. `AUCTION_HOUSE_CLOSED` calls `Dump.MarkStale()`
  unless `settings.autoDumpAH` is false, and `PLAYER_LOGOUT` (which `/reload` also fires) calls
  `Dump.Flush()`. The 2.0.0 behavior was a rebuild about 2s after the house closed, on its
  own 60s throttle, not marked `forced`. That close-time rebuild was the hitch 2.7.0 removed.
- Sync side: copy this file out with your sync tool (or watch it locally); ingest is idempotent
  per run via `sources`, and every run appends the whole `prices` set to `price_history`.

## v2 sections

```lua
  ["craft"] = {
    api = "retail_recipes" | "spellbook_classic" | "spellbook" | "none" | "error",
    professions = { 164, 186 },        -- owned profession spellIDs (ProfCatalog ids)
    known = { 2149, 2152 },            -- recipe spellIDs, ownership-filtered (retail API only)
    spellbook = { 2149, 133, 99999 },  -- raw trained spellIDs (classic path); pipeline keeps
                                       --   only IDs that exist in the recipe catalog
  },
  ["bags"] = {                         -- itemID -> number of PILES (not stack sizes)
    ["2318"] = 3, ["2320"] = 1,
  },
```

- `meta` gains: `craft_professions`, `craft_known`, `craft_spellbook`, `bag_items`.
- DB targets: `profession_known`, `craft_known`, `craft_spellbook`, `bags`
  (all keyed by character + realm, replaced per char per dump).
- Harvest is fully pcall-defended; on unsupported clients `api = "none"` and the
  sections are empty — market dumping is unaffected.

## 2.0.0 additions (additive only)

Every key above is still written with the same meaning; `meta.version` stays `2`. The
pipeline reads dumps with `.get(...)`, so unknown keys are ignored (verified against
`tools/ingest_wow.py` and `tools/sv_parser.py`; no Python change was needed).

```lua
  ["bag_qty"] = {                      -- itemID -> TOTAL quantity across bags 0-4
    ["2318"] = 41, ["2320"] = 3,       --   (`bags` above still counts piles, i.e. occupied slots)
  },
  -- meta gains:
  ["money"] = 123456789,               -- copper on hand at dump time (GetMoney)
  ["addon_version"] = "2.0.0",
```

- `bag_qty` has exactly the keys `bags` has; `bag_qty[id] >= bags[id]`. When the client gives
  no stack counts it falls back to one per pile.
- `meta.money` is omitted if `GetMoney` is unavailable.
- A dump taken after an auction-house close has no `meta.forced`; `/dmdump` still sets it.
- Not part of the dump: the in-game window's own data lives in the separate account-wide
  SavedVariable `DecadesMarketDB` (settings, watchlist, price snapshots). The pipeline does
  not read it.
- `tools/addon_test/` proves the 2.0.0 login dump equals the 1.4.0 login dump on the same
  fixtures except for `bag_qty`, `meta.money` and `meta.addon_version`.

## 2.1.0 additions (additive only)

Auctionator is optional from 2.1.0: prices can come from the addon's own replicate scan.
Every record in `prices` keeps the layout above whatever the source.

- `meta.prices_from` gains two values:
  - `own_scan`: the table was our own scanned store (`DecadesMarketPrices`) only;
  - `merged_scan`: `priceSource = auto` with both: our entry per item where we have one,
    Auctionator's for the rest.
  `tools/ingest_wow.py` does not read `prices_from` at all, so both are accepted. The
  harness proves the `prices` / `price_history` rows ingested from an own-scan dump equal
  those from an Auctionator-sourced dump of the same data (`equiv` scenario).
  Notes on equivalence: day `t` uses the same epoch (`scan_day0`); `p` is the minimum unit
  buyout (`floor(buyout / count)`, bid-only rows skipped); `q` is the total quantity
  listed; with one scan on the day `h == p` and `l` is omitted, exactly as in Auctionator.
  Auctionator itself stores the unrounded `buyout / count`; ours is floored.
- Prices are keyed by itemID; random-suffix gear shares one record.
- New top-level key `depth` (only when the source had ladders, i.e. own scans):
  ```lua
  ["depth"] = {                      -- itemID -> ladder of the latest own scan
    ["2589"] = {
      ["ld"] = { 87, 40, 3,  90, 12, 3,  ... },  -- flat triples: unit price, quantity, shortest time-left band
      ["lx"] = 8,                    -- the first lx triples are exact levels; later ones are premium buckets
      ["n"]  = 31,                   -- auctions listed
      ["mk"] = 91,                   -- market price: cheapest 15% of quantity covered
      ["t"]  = 1794300000,           -- epoch of the scan the ladder came from
    },
  },
  ```
  Time-left bands: 0 under 30 minutes, 1 to 2 hours, 2 to 12 hours, 3 over 12 hours. Bucket
  levels are labelled by the lowest unit price they contain (to +10%, +25%, +50%, beyond,
  measured from the cheapest price). `meta.depth_items` counts them. The pipeline ignores the
  key for now (it reads the dump with `.get(...)`), so nothing changes for the existing tools;
  it is there so the Decades page can use it later. It adds about 0.4 KB per item (a 4,866-item dump grows from about 0.45 MB to 2.4 MB) to the
  character's saved file.
- `vendor_prices` now merges our own merchant records over Auctionator's cache, and
  `posting_history` merges our own auction ledger (unit price per row, quantity, time) with
  Auctionator's older history. Same shapes as before.
- The dump never carries the sell-through accumulators; they live in `DecadesMarketPrices`.
