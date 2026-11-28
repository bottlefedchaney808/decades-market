# DecadesMarketDump format — v2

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
  `/dmdump status` or `/decadesmarket` prints state.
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
