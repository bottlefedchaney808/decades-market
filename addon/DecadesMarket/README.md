# Decades Market 2.23.1

This folder is the live addon in `bottlefedchaney808/decades-market`. Commits before the 2.13.0 publish were handoff markdown through 2.7.0. `backups/game-20261127-2.12.4` is the newest full addon copy before 2.13.0. SavedVariables and `out/wow_market.db` are not in git.

An in-game auction-house companion with its **own scanner**, plus the SavedVariables dump
the external Python pipeline (`wow_market/tools/ingest_wow.py`) has always read. Plain Lua
5.1, no XML. Since 2.12.0 four small shared libraries ride along in `Libs\` (LibStub, AceSerializer-3.0,
LibDeflate, LibSerialize), used only to read Decades GuildOps' guild messages. Auctionator is **optional**: with it installed it fills in items we
have not scanned; without it everything works from our own scans.

## What it does

- **Scanner** (`Scan` button in the window header, or `/dm scan`, at the auction house):
  one `C_AuctionHouse.ReplicateItems()` request, read in small time-budgeted batches, one
  entry per item. Automatic only while Live Sniper is on (2.10.0). 15 minutes between scans (Auctionator's figure; the
  server's own limit is unknown), kept in the saved variables so it survives `/reload`.
  Progress shows in the window; a one-line summary prints at the end and a dump follows.
- **Window** (`/dm`): a left rail, grouped so it can grow. MARKET: Pulse, Movers. BUY: Sniper,
  Resets, Enchanting, Vendor flips, Shopping lists. SELL: Post (2.4.0: posts your bags at a smart price),
  Bags (value plus a posting advisor), My auctions (undercuts, then the posting ledger).
  CRAFT: Craft profit, Farming (2.8.0). ME: Portfolio, Watchlist. Settings. An older saved tab still opens:
  `ledger` is My auctions, `snipe` is Sniper, `post` is the Post page. The item
  card adds posting advice, any reset candidate, recipes, a seller lookup and add-to-list.
  See "Reading the market at a glance".
- **Watchlist and alerts**, **item tooltips** (price when Auctionator is not printing one,
  trend, range, verdict, stack value, market price, signals), **minimap button**.
- **Depth and sell-through data** for the next UI job: `ns.Data.Depth`, `SellRate`,
  `TimeToSell` (see below).
- **Dump** for the pipeline: unchanged purpose and safety behaviour.
- **Analysis board** (global `DecadesMarketBoard`, shape in `DECADES_HANDOFF.md`). The addon carries its own copy
  in `BoardData.lua` (see "The pipeline board").

Everything that touches an API the client might lack is existence-checked and
pcall-guarded: a missing API degrades one feature, it does not raise.

## Slash commands

| Command | Does |
| --- | --- |
| `/dm` | open / close the window |
| `/dm scan` | scan the auction house (must be open; 15 min apart). `scan force` overrides our own limit, `scan cancel`, `scan status` |
| `/dm scantest` | debug: one scan attempt with the auction house **closed**, watched for 30s; prints what the call returned, whether `REPLICATE_ITEM_LIST_UPDATE` arrived and how `GetNumReplicateItems()` read before and after. Shares the scan cooldown. If rows arrive they are processed as a normal scan. The outcome is saved in `DecadesMarketDB.scan.tests` |
| `/dm storeinfo` | size and age of our price store |
| `/dm show`, `/dm bags`, `/dm open <page>`, `/dm item <link\|id>` | open the window, one page, or an item card. Pages: pulse, movers, invest, sniper, reset, flips, lists, sell, bags, auctions, craft, farm, portfolio, books, watch, settings |
| `/dm smart <link\|id> [qty]` | the suggested posting price for an item with every reason that moved it (`window` opens the Post page) |
| `/dm flips` | vendor items that sell for more on the auction house, from your last scan (`window` opens the page) |
| `/dm season` | the market-wide weekday price pattern from your recorded scan days |
| `/dm snipe`, `/dm post`, `/dm undercut`, `/dm reset`, `/dm craft`, `/dm portfolio`, `/dm list`, `/dm sellers` | the trading tools, in chat. Add `window` to open that tool's page (`/dm sellers <item> window` opens the card) |
| `/dm watch <link\|id> [below <price>] [above <price>]`, `/dm unwatch`, `/dm watchlist` | watchlist. Prices: `12g50s`, `1.5g`, `50s`, bare number = gold |
| `/dm buy <link\|id> [qty] [max price]`, `/dm buy cancel`, `/dm buy log` | open the Buy panel on an item; let go of a held price; the last purchases |
| `/dm books`, `/dm books day\|week\|month\|quarter\|all [me]`, `/dm books tooltip on\|off` | the Books page (2.13.0); the same totals in chat (`me` = this character only); the "You sold / You bought (30 days)" tooltip lines |
| `/dm farm`, `/dm farm <item>` | the best items to farm now; a Polestar guide to where an item drops or grows |
| `/dm perf start [label]`, `stop`, `report [a b]`, `list`, `clear` | a before-and-after meter: frame times and hitches, and Polestar's and this addon's share of each frame and memory |
| `/dm ahwatch` | the last 20 auction-house requests, whoever sent them (this addon, another addon, the game's own frame), and whether each was answered; the searches left this minute |
| `/dm live on\|off` | Live Sniper (2.10.0): reads the auction house again and again while it is open and puts cheap listings at the top of the Sniper page; `/dm live` alone says what it is doing |
| `/dm resetlive on\|off` or `/dm resetlive <item>` | watch one reset and say when someone lists cheaper (2.18.0) |
| `/dm decades`, `/dm decades share on\|off`, `/dm decades outbox on\|off` | what this addon exchanges with the Decades app and the guild (2.11.0), plus Decades GuildOps' price file and the guild order book (2.12.0) |
| `/dm sync` | guild needs, the watchlist and their buy list, kept with ours (2.16.0) |
| `/dm notices on\|off` | a chat line when one of your auctions sells or expires (off by default) |
| `/dm minimap` | show or hide the minimap button |
| `/dm dump` or `/dmdump` | force a dump now |
| `/dm status` or `/dmdump status` | dump state, Auctionator link, saved set |
| `/dm help` | list every command |

## The saved file's size limit (2.12.4)

The client loads each SavedVariables file as one Lua chunk, and a chunk holds at most 262143 distinct constants (every
distinct string and number, table keys included). Past that, `DecadesMarket.lua` fails to load with *constant table
overflow*, the addon starts empty, and the next logout overwrites the history. Seen 2026-11-24 at 262219.

- **Cause.** The per-item sell-through rates (`sr`) were decayed doubles (`x * 0.95`), each a unique number: about 118k
  of the constants. 2.12.4 rounds them to two decimals where they are made and once on the first login after the update.
- **Safety net** (`Budget.lua`, loaded last so it runs after Dump and Bridge at `PLAYER_LOGOUT`). It counts the distinct
  constants; above 215000 it trims, least valuable first, until under 190000: per-version sell-through and versions
  not listed for a week, per-version history to 14 days, all history to 21 days, the per-version table, then the items
  not seen for longest. The next login prints what it did. `/dm budget` shows the count.
- Not covered: the per-character `DecadesMarketDump` file is its own chunk and much smaller.

## Living beside Decades GuildOps' Market (2.12.0)

Decades GuildOps v0.3.0-beta.1 ships its own Market. This version makes the two get along, on one PC and across
the guild.

- **The guild order book.** Every Decades client shares its own active auctions on the guild channel (Decades'
  `mkt_ord` message), so members don't post under each other. `DecadesBook.lua` now reads those messages: plain,
  compressed and multi-part. It never sends on Decades' channel. Decades' messages carry the sending character's own
  counter, and every guildmate remembers it, so a second sender could make that character's real Decades messages
  look stale. Our own active auctions go out on our channel instead (`O1`, the same order string, no name). Other
  copies of this addon read it, and the handoff `HANDOFF_DECADES_ORDERS.md` asks Decades to read it too. A guildmate
  heard both ways counts once, and their Decades set comes first. Nothing about who lists what is kept or shown: a
  guildmate is an opaque key, in memory only.
- **The Post page** shows, when guildmates list the item, "3 guild members list this: 40 units at 1g 20s to 1g
  45s." It turns amber with "Your price is below a guildmate's listing." when your price is under theirs. Nothing is
  blocked.
- **Decades' price file** (`DecadesGuildOps_Market`, which the Decades app writes for members it gives Market
  access) is read only when **both** hold: the Decades inbox's `access` dataset lists `market`, **and** you have
  accepted the Decades Market Policy in Decades. Then its price, market price, listing count and book join the
  pooled guild prices (auto price source only). Without both, it is left alone, and `/dm decades` says why.
  2.12.1: the file may be loaded before the Decades inbox that says whether you have access; it is held (only the
  items) and judged when the inbox arrives, so the order of the two loads no longer matters (`/dm decades` shows
  "waiting"). It is read in the background, 250 items a slice, not in one hitch (about 7,000 items). It is also the
  guild's data, for the guild (Decades Market Policy): it shows in game, but `/dmdump` leaves it out, so it can never
  reach the board file or a release, and it is never shared on the guild channel (that carries only your own scans).
  We use only what Decades itself shows in its limited mode: price, market price, count and book, never its trend,
  momentum or flip fields.
- **Never under a guildmate (2.12.2).** The Decades Market Policy you accept in Decades says "post through Decades,
  don't undercut". The Post page's four rows and the Smart price now follow Decades' own rule: a guildmate's order
  counts when a live level of the book holds that exact price; a price at or under it (or one that would sit
  under it) goes one copper above it, and above any guild level right above that. The Smart price lists it as a
  "Guild" reason; a moved row says "above a guildmate". Typed prices are still yours, with the amber warning.
- **Its history and sales (2.12.3).** The price file also holds each item's daily history (about 11 days of price,
  quantity and market price) and how many it sells a day. With the policy accepted and no officer suspension (the
  same gate Decades puts on trends), the history joins our price entries, so trends, momentum, ranges and movers
  work at once for every item, not only ones you have scanned across several days, and the tooltip says "Sells about
  N a day (Decades)". Both stay in game: `/dmdump`, the guild channel and the outbox never carry them.
- **One PC, both addons.** The 2.9.0 watchdog already saw Decades' own auction-house reads (Sell this, its Buy list,
  My auctions) and waited for them; it now names them "Decades GuildOps". New: a search by anyone while a Buy price
  quote is open spoils the quote (a search resets the house's commodity list). Confirm now refuses then: "Decades
  GuildOps searched while the quote was open; nothing was bought, ask for a new price". The Buy panel sits beside
  Decades' Market side panel instead of over it.

## Guild sync (2.16.0)

The guild addon already keeps its needs, its watchlist and its buy list in saved variables this addon can read. `/dm sync` (also on login, and after you change a list) keeps them with ours. Nothing is bought from the sync. The Buy panel is unchanged.

- **Guild needs** (a council send-list, and a guild-bank stock target) become the shopping list **Guild needs**. A send need wins when both name an item. An open-ended need is listed as 1. Stopped needs leave that list. They are also watched.
- **Watchlists** are joined. An item on either list is on both. Taking one off does not take it off the other.
- **Their buy list** becomes the shopping list **Buy list**. Our shopping lists are written back on their buy list as the source `dm`, beside any line they queued themselves.
- The watcher writes the same picture to `out/decades/lists.json` when it sees `DecadesMarket.lua` or `DecadesGuildOps.lua`.

One file in the guild addon was changed so a replaced buy list is picked up without a reload: `Features/MarketBuy.lua` (`MB:List` re-reads when the saved table changes).

## Invest (2.15.0)

A page for what is rising and worth sitting on. It is our own reading of the guild Market window's Investments view, from our scan, not their raid calendar.

- **Short, medium, long** say how established the climb already is. The target is a damped projection of that climb, capped at 20%, 35% or 50%.
- A buy needs the rise (about 8%) and more than one sign that buyers want it: several up steps, the rise holding across windows, measured sales, or listings thinning. The line says how many to buy and the highest price.
- **A leap, a one-seller wall, or a spike into growing supply is not a buy.** Show setups lists those as don't buy.
- **Buy** opens the Buy panel. Gold, the cap, your own listings, item versions and Confirm are unchanged. **Watch** alerts at the buy price and at the target.

## Enchanting, gear under its disenchant (2.23.1)

The Enchanting page (`/dm enchanting`, or `/dm open enchanting`) lists armor and weapons whose current listing is cheaper than the expected sale of what a disenchant yields. 2.23.0 added the page. 2.23.1 is the name. The bands are the ones already installed with Decades GuildOps (`DecadesGuildOps_Sources`). Nothing from Enchantrix is copied, and the addon does not gain a dependency. Without those tables the page says they are not installed.

A row qualifies when all of these hold. It is armor or a weapon (not a pick, a skinning knife, or another profession tool). It is uncommon, rare or epic, and it is not on the list of items that never disenchant. A band matches its quality, item level, and whether it counts as a weapon (a weapon, a shield, or a held off-hand). Every material in that band has a current listing. The gear's listing is strictly below the expected proceeds: each material's expected count times its listing, summed, then the house's 5%.

The item tooltip adds one line, "Disenchants into", with that expected sale and the likeliest material. When the band is inferred the line says "Disenchants into about". A second line, "Under that", appears only when the listing is cheaper, and it shows the gap. Items that do not disenchant, and yields whose materials have no price, add nothing.

Buy, post and cancel checks are unchanged.

## Reset tabs, what belongs on each (2.22.1)

2.22.0 split Resets into Gear, Consumables and Materials using the same groups as the Pulse map. That put cooking meat with the food, every consumable-class item (a Shiny Bauble, a bomb) on Consumables, and every weapon (a Mining Pick, a Skinning Knife) on Gear. 2.22.1 sorts the tabs on their own.

- **Consumables** are buffs you consume. Elixirs, flasks, food and drink, and potions that buff, heal or restore mana: a mana potion, a health potion, Arcane Elixir, Flask of Supreme Power. Scrolls, weapon oils, sharpening stones and poisons are buffs too. Not a crafting material, a fishing lure (Shiny Bauble, Nightcrawlers, Bright Baubles) or a spell candle (Sacred Candle, Holy Candle).
- **Materials** are the goods used to craft those consumables (a herb, a vial, meat, and a cooking reagent the client did not file as a trade good) and the other trade goods: ore, bars, cloth, leather, enchanting dust, gems.
- **Gear** is armor and weapons. Not a pick, a skinning knife, a blacksmith hammer, an arclight spanner, a fishing pole, or another profession tool.

Buy, post and cancel checks are unchanged.

## Volume, and reset tabs (2.22.0)

Resets, Invest and Sniper each show units a day. The figure is how many your scans saw sell, across the price buckets, times 24. When your scans have not measured a sale, it is Decades' price-file units a day. A dash means neither has a number.

Resets opens on **Moving**. Items with no measured sales drop out, and so does weak evidence under one a day. **Any evidence** shows the full view again, including the unproven rows. **Gear**, **Consumables** and **Materials** are separate tabs. Gear sorts by volume, expected profit, return, item level or risk. Consumables and materials sort by volume, expected profit, return or risk. All keeps the evidence sort and adds volume. Buy, post and cancel checks are unchanged.

## Scan save, posts, owned auctions, craft board (2.21.1)

- Closing the auction house, or `/dm scan cancel`, while a scan is already saving lets that save finish. The 15 minute limit still counts (`/dm scan force` overrides it). If a save errors partway, the chat line says the prices already written were kept and the rest of the book is still the previous scan. The window and the logout dump refresh from that.
- A suggested post price follows the guild rule: one copper above a guildmate at the same live book level. The price box and the confirm check use that raised price. A price you type is still yours, with the amber warning, and nothing is blocked.
- My auctions reads every auction the house returns, including past the first 300.
- A buy click that never reaches the house is not skipped for the rest of the session. A listing the server refuses stays skipped, so the next click moves to the next one.
- The pipeline craft board matches the in-game craft profit: `net = sale*(1-fee)*out_qty - reagent cost`, then per unit is that net divided by the output count. `analyze_wow.py` prints gold as copper/10000. Ingest prints how many versioned-gear keys it skipped. Those keys are still not stored. The price table holds numeric item ids.

## Moving through a list (2.21.0)

Scrolling a list, or moving the cursor across auction-house rows, used to ask the client to load every item again on each frame and rebuild that item's price history each time. A name is asked for once, and the history, the trend and the version list are kept until prices change. Dragging a list's scrollbar moves the thumb every frame and repaints the rows at most 20 times a second. Buy, post and cancel checks are unchanged.

## Pulse filters (2.20.0)

On a category, in the list and on the map, five filters narrow the items. They are the same on every category. Gear is where level and type do the most work; herbs, ore and the rest use the same buttons.

- **Level:** any, 1-19, 20-39, 40-59, or 60+. An item the client has not cached yet stays out of a band until its level is known.
- **Type:** any, or one type that is actually in this category (cloth, leather, a weapon, and so on).
- **Quality:** any, poor, common, uncommon, rare, epic, or legendary.
- **Demand:** any, fast (fair or good sell-through), some, or none.
- **Signals:** any, buy, sell, either, or none. A buy is a sniper row, a shopping line at or under its cap, or a watch the price has fallen to. A sell is a watch the price has reached, or an auction of yours now above the current price. BUY and SELL are printed on the row and the tile.

## Reset live, and cancel every undercut (2.17.0, one item in 2.18.0)

- **Watch live** on a reset's detail pins that one item. If you already have it listed, that price is the one defended. Otherwise it is the re-list price of the depth you picked. Live turns on. A cheaper listing is said once in chat, with a sound, until that price changes. Click Watching to stop. `/dm resetlive <item>` does the same when you already have the item listed. Picking another item replaces the first. It searches only that item and waits while Live Sniper, a scan, a post, a cancel, or a purchase is using the house. It never buys and never posts. The Buy panel and the Post page keep their own checks.
- **Cancel all** on My auctions cancels every auction of yours that is no longer the cheapest. The first click states how many and what the fees add up to. The second click sends them one at a time, each through the same cancel check as the x button. Auctions that are still the cheapest stay listed.

## Resets: buy a price level (2.14.0)

On a reset's detail, each clear-to row has two buttons beside the level:

- **Only** buys the units listed at that price, and not the cheaper ones. The Buy line's cap and floor are both that price.
- **Up to** buys that price and every cheaper one (the clear-to depth). **Buy out** and Alt-click still do this for the depth you picked.

Both open the Buy panel. Nothing is bought until you click there. Gold, the cap, your own listings, item versions and Confirm are unchanged. A commodity quote the house fills from cheaper listings is let go.

## Books: the Decades Bookkeeper (2.13.0)

Real gold in and out, recorded by the **Decades Bookkeeper** addon (`decades_bookeeper`, a Journalator 172
recorder by plusmouse, MIT). Its dependency used to be Auctionator; it is now Decades Market
(`## OptionalDeps: DecadesMarket`, so it loads after us and still records if we are disabled).

- **Two addons, on purpose.** The bookkeeper keeps its rows in its own SavedVariables file
  (`decades_bookeeper.lua`, Archivist stores, old months compressed). `Books.lua` reads them where they are and
  never copies them into `DecadesMarketDB`, the dump, the outbox or anything `Budget.lua` counts: the game loads
  each SavedVariables file as one chunk and `DecadesMarket.lua` already met its constant limit once.
- **The link.** The bookkeeper calls `DecadesMarketAPI.BooksChanged(newEntries)` after every row it adds (that was
  `Auctionator.EventBus:Fire`), and its bare slash (`/decades_bookeeper`, `/bookkeeper`) calls
  `DecadesMarketAPI.ShowBooks()`. `DecadesMarketAPI` is the only global we publish for it.
- **The page** (rail: ME > Books). Period (day, 7, 30, 90 days, all time), all characters or this one, and a sort.
  On top: in, out and net, then each kind (auction house, vendors, repairs, flights and training, quests, looted
  gold, mail, trades), then the auction counts. Below: every item sold, bought or posted, with its profit (cash
  flow in the period: income - purchases - deposits), sold %, and when it last moved. Click a row for its card.
- **The maths** follow Journalator's display: a sale brings `value + deposit - consignment` (the deposit comes back,
  the house keeps its cut), a purchase costs `value`, a post costs its deposit.
- **Sales by name.** A sale's mail carries money, not the item, so a sale row has a name and no link. The name is
  matched to the link of a post or purchase of the same name, then to our own name index (exact matches only),
  then to the client's item cache; a name nothing knows keeps a row of its own.
- **Older records** are opened a store per frame (`Archiving.LoadUpTo`) the first time a period reaches them; the
  page says "Opening older records" and fills by itself. The tooltip reads a cached 30-day report only.
- **The tooltip** adds "You sold (30 days)" (units, average price, share of tries that sold) and "You bought
  (30 days)", for items we hold no price for too. `/dm books tooltip off` hides them.
- **What it does not record.** It starts recording when installed; nothing before that. A sale counts when its
  mail is opened. Journalator, if also enabled, records the same events into its own file: disable one of them.

## Talking to Decades (2.11.0)

The guild runs Decades; a few members run this addon on its own. `Bridge.lua` speaks the Decades contract from
this side, so the standalone keeps working whatever Decades ships. The exact formats are in the comment at the top
of `Bridge.lua`.

- **Outbox (upload).** Every complete scan adds a record to `DecadesMarketDB.bridge.outbox`. The record carries
  realm, faction, scan time, scanner (`Name-Realm`), addon version, auctions, and at logout the scan's per-item
  summary (min, market, listings, quantity, depth ladder, per-version prices). The store holds one book per realm,
  so only the newest record of a realm carries items; older unacknowledged ones keep their header, marked
  superseded. At most 20 records are kept. The Decades app reads the account file `DecadesMarket.lua`, sends what
  its server lacks, and acknowledges with `acks = { [installId] = { seq, id } }`, the shape Decades already uses
  for its own streams. An acknowledgement whose id does not match our record is refused.
- **Inbox (download).** Pooled guild prices and the board come from our own load-on-demand data addon
  `DecadesMarket_Data` (global `DecadesMarketInbox`, written whole by the app), or from the Decades inbox itself
  (`DecadesGuildOpsInbox.datasets.market_prices` and `.market`, read when `DecadesGuildOps_Data` loads). The newer
  `generatedAt` wins. Pooled entries use the store's own layout, so with the **auto** price source they merge like
  Auctionator's: per item the more recently seen entry wins, ours on a tie. "My scans only" never uses them. A
  Decades board competes with the bundled one by `generatedAt`. Decades datasets sent in parts cannot be read here.
- **Guild channel (in game, no app needed).** Addon messages on the guild channel, prefix `DecadesMkt`. After each
  scan: `S1` (a scan was made: time, items, auctions), then `P1` messages with the prices that moved 5% or more since
  we last shared them (at most 120, under 250 bytes a message, one message every 1.2s). Received prices show on the
  tooltip as "Guild (Name, 4m ago)" when they are newer than our own scan of the item. Everything received is
  checked and capped; our own messages and anything off the guild channel are ignored.
- **Scan etiquette.** A guildmate's scan under 15 minutes old (heard on the channel, or the inbox's
  `lastCompleteScan`) makes Live Sniper's automatic scan wait, while our own scan is under 12 hours old. A scan you
  start yourself always runs.

`/dm decades` says what was received, sent and acknowledged. `/dm decades share on|off` and
`/dm decades outbox on|off` turn the two parts off (both on by default).

What Decades still has to do on its side: add `DecadesMarket.lua` to the app's synced files, merge the uploaded
scans on its server, and write `DecadesMarket_Data` (or the two inbox datasets) with the acknowledgement.

## Live Sniper (2.10.0)

The Sniper list reads the last full scan, and a full scan is allowed once every 15 minutes. Live Sniper fills the
gap. The **Live** button on the Sniper page (or `/dm live on`) turns it on; the setting is kept. While the auction
house is open it:

1. **Sweeps** the house's browse list: `SendBrowseQuery` with an empty search, then `RequestMoreBrowseResults` until
   `HasFullBrowseResults`. That gives every item's cheapest listing in a few requests. TradeSkillMaster snipes the same
   way on this client, and the owner's trace shows the game's own frame sending this request here, answered in about
   0.1s. Browse requests do not spend the 100-a-minute search budget.
2. **Judges** each price with the Sniper list's own rule (`I.SnipeValue`: market price with the 1.5x spike cap, the 5%
   cut, the vendor exit, the page's minimum return), so a live row and a scan row agree. A price under the item's
   "buy up to" is a candidate.
3. **Confirms** a candidate with one search (`SendSearchQuery`, read with the Buy panel's reader), because the browse
   list does not say how many units are that cheap. The row's units, cost and profit are the live listings at or
   under "buy up to"; it must clear the page's minimum profit. At most `LIVE_CONFIRMS_PER_PASS` (4) a sweep, and
   never while fewer than `LIVE_SEARCH_RESERVE` (20) searches are left this minute.
4. Shows the hit at the **top of the Sniper page**, flagged **LIVE** with its age, highlighted for 4s, with a sound.
   No chat line. A complete sweep that no longer sees the cheap price drops the row; an unchanged price is not
   searched again.
5. **Rests** `LIVE_REST` (2s), then sweeps again.

Whenever the 15 minute limit allows, it starts a **full scan by itself**, quietly (only a stopped scan is said in
chat), so market prices stay fresh. The game pauses for a moment while a scan is read.

It **stands aside** for a scan, a post, a cancel, a purchase, a seller look-up, another addon's or the game frame's
request, a busy house, and the Buy panel while it has a line to buy. Its own requests are marked in AHWatch, so the
Buy panel, Post, cancel and scan wait for a sweep the way they wait for a foreign request (well under a second). A
browse request nobody answers is given up after 5s, retried after 5s, then every 30s.

Not covered: gear that comes in versions ("... of the Boar"), because the browse list does not tell this client's
versions apart; the full scan still finds those. Live Sniper never buys: Buy goes through the Buy panel as before.
Every new hit, the first sweep's size and every failure are written to the post trace (`live ...` rows).

Not proven live yet: that an empty browse search returns the whole house on this server, how many pages it takes,
and how fast the house lets a sweep repeat.

## Every auction-house request, the search budget, sold notices (2.9.0)

Items 4, 5 and 6 of the TradeSkillMaster 4.15.9 review (TSM's toc lists this client, 16001). Facts and ideas only;
no TSM code. Item 3 (reading auction mail) is not built.

- **Every request is watched** (`AHWatch.lua`). Each `C_AuctionHouse` request (searches, browse, scan, owned
  auctions, posts, cancels, buyouts, commodity purchases) is noticed with `hooksecurefunc`, after the call, without
  replacing or blocking it. The caller is read off the call stack: this addon, another addon by its folder name, or
  the game's own auction-house frame.
  - While someone else's request is unanswered and under **5 seconds** old, our Buy panel, posts, cancels, seller
    lookup and scan wait (reason "Another addon or the game's own auction-house frame is waiting..."). Two requests
    out at once is how the house got stuck before. The Buy panel's own look-up tries again by itself.
  - The stuck-house warning now names whose request got no reply ("Auctionator's PostItem"), not just "a request
    from the game's own frame or another addon". Other addons' requests are also written to `/dm posttrace`
    (`foreign <call>` rows).
  - `/dm ahwatch` lists the last 20 requests with their sender and how long each took to answer.
- **Search budget.** About 100 searches a minute (anyone's `SendSearchQuery` / `SendSellSearchQuery`, TSM's limit on
  this client). When they are spent, the Buy panel's search and the seller lookup wait for the next slot ("Wait to
  search"). The automatic look-up waits silently. This matters for Sniper "Buy all" and long shopping lists.
- **Shorter search timeout.** A Buy-panel search or seller lookup now gives up after **5 s** without an answer (was
  15 s and 20 s). The clock restarts with each part of the answer. A "database error" line while a search waits is
  not a failure: it adds 1 s. Your trace shows searches answering in about 0.1 s here. The stuck-house watchdog
  (15 s), the quote and purchase timeouts (money involved) and the scan's timeout are unchanged.
- **My auctions stays current.** When the house reports one of your auctions sold or expired, your auctions are read
  again: one request per burst of notices. `/dm notices on` also prints "Sold: X" / "Expired: X" in chat (off by
  default; the price will come with the mail ledger).
- **A cancel and a buyout are never out together.** A cancel's `AUCTION_CANCELED` would otherwise read as a buyout's
  answer. The Buy panel now waits while a cancel is unconfirmed (up to 10 s); cancels already waited for purchases.
- **Not built:** remapping an auction ID that changes after a partial buy (TSM sees it after a *bid*; we only buy
  out). Nothing in the live trace has shown it.
- **Not proven on this client yet:** that `debugstack` names addon folders as expected, and which notifications this
  server sends. `/dm ahwatch` and the `notice sold` / `foreign ...` rows in `/dm posttrace` show both.

## Lighter on Polestar, and a meter (2.8.1)

- **One farm tab.** Polestar re-checks every open guide tab on each update (up to 10 times a second while you kill and
  loot), so tabs left open cost frames. Farm now closes the farm tab it opened last before it opens a guide to another
  item; the same item is reloaded in its own tab. Your own tabs (a leveling guide, a lookup you opened) are never
  touched, and a farm tab you closed yourself is not looked for.
- **The Farming page's background read** takes 3 ms a frame at most (was 6): the list fills more slowly, the game
  stays smoother on a slower PC.
- **`/dm perf`**, to measure a change. `/dm perf start before`, play for 10 minutes or more, `/dm perf stop`; change one
  thing (a Polestar option, tabs closed); `/dm perf start after`, the same activity in the same place for about as long,
  `/dm perf stop`; then `/dm perf report` sets the two side by side with the change. A run measures every frame (frames
  a second, the share slower than 33 ms, hitches of 50 and 100 ms, the worst), and, where the client has the game's
  addon profiler (`C_AddOnProfiler`, the source of Polestar's own `/polestar perf`), each Polestar part's and this
  addon's milliseconds a frame and frames over 10 / 50 ms during the run, plus the memory each holds. The last 10
  runs are kept (`DecadesMarketDB.tools.perfRuns`); nothing personal is stored. A run stops by itself after 30 minutes.

## Farming (2.8.0)

Needs **Polestar** (optional; without it the page and the button say so and nothing else changes). Polestar's Codex
knows which mobs drop an item, at what chance, and which objects (herbs, veins, chests) hold it; its Lookup ranks those
sources for your character with an effort estimate and builds a guide tab with its arrow and walking route. The addon
calls Polestar's functions; none of Polestar's code is copied.

- **Farm** on every item card (beside Buy), on the Farming page, and `/dm farm <item>`: opens a Polestar guide to the
  best place to farm the item (a mob drop or a gathering spot you can reach). An item with no such place gets
  Polestar's own best source (a vendor or a quest). Polestar's Lookup must be on (Polestar options > Discovery >
  Lookup); its guide tabs must have room.
- **Farming page** (CRAFT > Farming, `/dm open farm`): your scanned items that Polestar can farm, ranked by **gold an
  hour**: the market price after the 5% cut times Polestar's units an hour from the best source. Columns: source and
  zone, per hour, each, units an hour, sells a day (from your own scans; farming more than the market takes only fills
  bags), and the kind (KILL, GATHER, DUNGEON, TOO HIGH). Filters: All sources / Kills only / Gathering only, My level
  only (on), Dungeons (off). Click a row for its four best sources, each with a **Go** button.
- The rates are **Polestar's estimates**, not measurements: 100 / drop chance kills at its seconds per kill for that
  mob's level against yours (elites x3, a rare's respawn, a dungeon run per kill), or 100 / chance finds at two
  minutes each. Drops can come in stacks and other players take spawns. Travel is not counted.
- The list is read in the background, a few milliseconds a frame, and only while the page is open: first every priced
  item is checked against the Codex for a drop or gathering source, then those are ranked, dearest first (at most
  1,500). The header shows the progress. The first look loads `Polestar_Codex`, a large data addon: one short pause
  per session. Results are kept 30 minutes, or until your level changes; a new scan reads the list again.
- **Not proven in the game yet:** that `Polestar.Lookup.Sources` / `Lookup.Guide` behave on the live client as their
  source reads (the tests use a fake Polestar built from that source), and how long the background read takes with
  a full scan.

## Buyout answers and quote hold time (2.7.2)

Both come from TradeSkillMaster 4.15.9, whose code supports this client (interface 16001). Only the facts about the
game were taken; no TSM code is in the addon.

- **A gear-item buyout now ends on the answers TSM waits for**: `BIDS_UPDATED`, `AUCTION_CANCELED` for the auction
  bought (or with no ID; another auction's ID is one of yours selling and is ignored), the system line "Bid accepted."
  (`ERR_AUCTION_BID_PLACED`), the "You won an auction for ..." line, or the AuctionWon notification. The 2.6.0 signals
  (`AUCTION_HOUSE_PURCHASE_COMPLETED`, the gold leaving) still count. Each answer is traced as `buy answer` with the
  signal's name, so the live trace shows which one this client sends.
- **Refusals end at once.** The error lines TSM treats as a refused purchase (`ERR_AUCTION_DATABASE_ERROR`,
  `ERR_AUCTION_HIGHER_BID`, `ERR_ITEM_NOT_FOUND`, `ERR_AUCTION_BID_OWN`, `ERR_NOT_ENOUGH_MONEY`, `ERR_ITEM_MAX_COUNT`)
  end a buyout or a commodity Confirm at once (`buy refused` in the trace). Any other error line still waits 2 seconds
  for the gold to leave, as before.
- **A held commodity price lasts as long as the house says.** `C_AuctionHouse.GetQuoteDurationRemaining()` is read
  when the quote arrives (and again on a re-quote); the price is let go 1 second before that, never later than
  60 seconds. The Buy panel's sentence says how long is left. Without an answer from the client the old 30 seconds
  apply. The trace row `buy hold` records what the house said.

## Buying across price levels (2.7.1)

- **Buy all.** When a line wants more than its cap reaches (200 Silk Cloth at a cap of 1s 89c, 60 listed under
  it), the panel says what the whole amount costs across every price level and shows a **Buy all** button
  ("All 200: 3g 84s"). One click asks the house for all of it; Confirm is still a second click. The house may
  ask up to 2% more than the search showed; a dearer answer is let go. The line's cap is not changed.
- **A moved price is held, not thrown away.** 2.7.0 let go of any quote over what the search showed and
  searched again, cutting the quantity each time while the cheap units went on selling. Now the quote is held and the
  Confirm button shows how far it moved ("Confirm: 122 for 2g 23s (+4.7%)"). A quote whose average is over
  the cap is still let go. The house's quote is one total, so the cap is held against the average unit price.
- **Confirm guard.** Quotes come back in 0.1-0.25s, faster than a double-click. Confirm now ignores clicks for
  0.6s after a price arrives or changes, and refuses a click made on a price that changed since it was drawn.
  A price the house re-quotes while it is held is updated and tested again.
- A price level that holds some of your own units no longer hides the other sellers' units at that price.

## Item versions, search by name, the close hitch (2.7.0)

- **Versions.** Weapons and armour that come as "Cruelian Ring of the Boar", "... of the Hawk" share one item ID
  but not one price. Your scan now prices every version separately (this client puts the "of the X" in the item
  link's bonus IDs). The Sniper judges each version on its own listings and history, so a cheap "of the Monkey"
  is never shown as a snipe against the "of the Boar" price. A version needs 3 listings, 3 units (the Sniper's GEAR
  VERSION MIN field, 1-50) and 3 of its own scan-days before the Sniper trusts it. The item card has a **Versions** section: hover a line for that version's
  stats, Shift-click to link it, Buy to buy exactly that version. The tooltip shows the hovered version's price.
  The Buy panel only buys auctions whose own link is the version asked for. Watch alerts, shopping lists, movers
  and posting advice still use one price per item ID.
- **Search by name.** The header search, Watchlist add and Shopping list add take part of a name; matches drop
  down as you type. Slash commands take names too (`/dm buy cruelian ring of the boar 1 5g`).
- **The hitch on leaving the auction house.** The SavedVariables dump for the Decades pipeline is now built at
  logout or `/reload` (the only time the game writes it), not when the auction house closes.

## Buying (2.6.0)

Every page that recommends a purchase can now buy it, through one **Buy panel** that docks beside the window
(or beside the auction house when the window is closed; drag its title to move it, Esc closes it).

| Where | What it puts in the panel |
| --- | --- |
| **Alt-click any item row, on any page** | that item. Pages with their own numbers use them (below); elsewhere 1 unit with the market price as the cap |
| Sniper: **Buy** on each row, **Buy all** in the footer | the row's units, capped at its "buy up to" price (Buy all: the first 40 rows) |
| Resets: **Only** on a level | the units at that price only. The floor and the cap are both that price. A quote filled from cheaper listings is let go |
| Resets: **Up to** on a level | that price and every cheaper one, capped at that price |
| Resets: **Buy out** on the detail, Alt-click a row | the same as **Up to** for the depth you picked |
| Shopping lists: **Buy this list**, Alt-click a line | each line's wanted quantity at its own cap |
| Craft profit: **Buy materials**, Alt-click a recipe | the recipe's materials, with the **packs** stepper |
| Craft to vendor: **Buy materials**, Alt-click a recipe | the same, starting at as many packs as still pay |
| Item card: **Buy** beside Back, and **Buy** in the shopping-list box | 1 unit at the market price, or the quantity and price typed in the box |
| `/dm buy <item> [qty] [max price]` | that line. `/dm buy cancel` lets go of a held price, `/dm buy log` lists the last purchases |

**How a line is bought.** Your scan has no auction IDs and is minutes old, so nothing is bought from it. Each line is
first **searched live** (one search request; the panel does this by itself for the line it is on, once the house is
open). Only listings **at or under the line's cap** are ever bought, never your own.

- *Commodities* (materials and other stackables): two clicks. **Buy N for X** asks the house for the price of the units
  at or under the cap. The house answers with a price; if that price is over the cap it is let go at once, and nothing is
  bought; the same when it is more than 2% over what the search showed (the cheap units sold meanwhile), and the line is
  searched again. **Confirm** pays it. A price left unconfirmed for 30 seconds, the panel closing, the house closing or a new
  basket all let it go (`CancelCommoditiesPurchase`), so nothing is left half-open.
- *Other items*: one auction per click, the cheapest at or under the cap first. An auction that was refused is not tried
  again.
- Purchases arrive in your **mailbox**. A purchase the house never reports within 20 seconds is not counted; the line
  says to check the mailbox before buying more of it.
- While a purchase is waiting, the addon sends nothing else: no post, cancel, scan, seller lookup or owned-auctions
  request (and a post in flight holds the buy back the same way).

**Packs.** One pack is the materials for one craft. Choose how many with `-` / `+` / `+10` or type a number. Every
line is re-planned from your scan the way Craft to vendor plans it: scanned listings cheapest first while they are not
dearer than a merchant, the merchant for the rest. The cap is the dearest scanned listing that plan reaches **plus 5%**,
never above a merchant's price. Units a merchant sells cheaper are shown as MERCHANT (buy those at a vendor). **Use
bags** (on by default) takes what you already carry off first. A cap you type yourself is kept when the packs change.

Every purchase is logged in `DecadesMarketDB.tools.buyLog` and in the post trace (`/dm posttrace`, rows starting
`buy`). Tested against a strict mock of the buy calls (the quote must exist before Confirm, no second purchase while
one is held, every request sent while one is held is counted), built from Auctionator 346's buying code on this
client. That the live client accepts these calls, and which event reports a finished item buyout, is **not proven yet**.

## Posting (2.4.0)

The **Post** page (SELL > Post, `/dm post window`, or "Post this" on the Bags page) lists what you carry that
can be sold, each with a smart price and a word of advice (POST, HOLD, VENDOR, NO BOOK). Click an item for
the price points (Smart, Undercut, Market, Patient +10%, Premium +25%) with the queue ahead, the time-to-sell
estimate and what you keep; click one to use it, or type your own price. Quantity and duration are filled in
and yours to change. **Post** sends one post per click: the client only accepts a post from a real click, so
there is no "post everything" button, and after a post the button waits until the bags have caught up.

- Posting needs the auction house open. The button is never hidden: when it is off, hovering says why
  (closed, throttled, not enough gold for the deposit, a bad price or quantity).
- A price that nets less than a vendor pays, or under half the market price, asks for a second click.
- Commodities go through `C_AuctionHouse.PostCommodity`, everything else through `PostItem` with a buyout
  and no bid, the same calls Auctionator makes on this client. Durations on this client are 2h / 8h / 24h.
- Every post is logged (`DecadesMarketDB.tools.postLog`: price, quantity, which price point, the market and
  cheapest price at the time) so the suggestions can later be checked against what sold. The ledger still
  records the auction itself when the game reports your auctions.
- "Last time" under the item name is the ledger's newest row for it: your price and whether it sold.

**The smart price** (`ns.Tools.SmartPrice`, `ToolsPrice.lua`). An anchor read off the order book, moved by
small capped adjustments, snapped back onto the book, then guarded. Every step is shown with its size.

1. *Anchor.* With fair or good sell-through evidence: just under the highest price level buyers have been
   reaching within half of the longest auction, never above market + 25%. Without it: 1% under the cheapest
   listing when the book is tight (cheapest within 10% of the market price), else the market price (the
   cheap end is bait or a stray listing).
2. *Adjustments*, together never more than +10% / -4%:
   - **Momentum**: half of what the recent daily rate would move the price while the auction waits, at most
     6% either way; half weight when the move is fading or reversing, none when quiet; a spike is chased by
     at most 2%. With only 3 recorded days the **trend** stands in (1% per strength step).
   - **Range**: +2% in the lowest fifth of the 14-day range and not falling; -1% in the top fifth and not rising.
   - **Supply**: +-1.5% when listed quantity fell or rose 15% or more over the recent days.
   - **Weekday**: half of the gap to tomorrow's weekday when the auction lives into it, at most 3%.
3. *Snap.* A listing up to 3% above the target is worth sitting just under (same queue, more gold). A price
   is never left on top of an existing listing (a tie waits behind it).
4. *Guards.* Never below your own auction when you already hold the cheapest; never where a vendor would pay
   more; when a recipe's materials have an exact cost, never below the price that covers them after the 5%
   cut unless that price is more than 25% above the market (then the price is left and the page says so);
   with sell-through evidence, stepped down until the estimate fits inside one auction.

Beside the price: **HOLD** when the price is climbing 3% a day or more and not slowing, or a weekday within
three days usually runs 4% or more above today's (you can still post); a line when the price is falling
and not slowing; a smaller **quantity** when you hold more than 1.5 times what the market takes in one
auction (the rest would expire and lose its deposit); the shortest **duration** that leaves twice the
estimated time to sell; and a **confidence** word with what holds it back.

**Weekday pattern** (`ns.Tools.Season`, `/dm season`). Market-wide, from the last 35 days of recorded days
(five 7-day blocks): each item's daily low against its own average, averaged per date across items, each
date measured against its own 7-day block so a market that is simply rising does not look like a weekday
effect. It says nothing before 2 full weeks of scans, and nothing when the best and worst weekday are under
1% apart. Grades stay 2 weeks low, 3 fair, 4 good. The price store keeps 35 days, so four full weeks and a
grade of good can come from your own scans. It is not per item: one item has a handful of points per
weekday, the whole market has thousands.

**2.5.0.** On My auctions, an undercut row has two buttons. **x** cancels that auction: the first click
states the cost (the deposit is not returned, plus a cancel fee when the client reports one) and that the
items come back by mail; the second click cancels. One cancel per click, and only from that click. **post**
opens the Post page for the item. The items have to be collected from the mailbox before they can be posted
again. Cancels are logged in `DecadesMarketDB.tools.cancelLog`.

When a recipe's materials have an exact price, the smart price will not sit below the price that covers
those materials after the 5% cut, unless that price is more than 25% above the market. Above that the price
is left alone and the Post page says the market is below what the materials cost today. The materials may
have been farmed. The price store keeps 35 days, so the weekday pattern can reach good from your own scans.
The window still draws 14 days.

**2.5.5.** The 2.5.4 trace from the live client: Flint and Tinder x5 started a multisell (AUCTION_MULTISELL_START) and then nothing came back; Release / `/dm unstick` (CancelSell) did not free the house, the throttle stayed not-ready, and only a reload cleared it. Every jam on record was an item (not a commodity) posted with quantity above 1; no single post ever jammed. So an item now posts **one unit per click** (the quantity box caps at 1 for it), and the addon never starts a multisell. The trace also records the throttle events, `UI_ERROR_MESSAGE` text, auction-house open/close, loads, refused posts and each CancelSell call, with sub-second times (400 rows).

**2.5.4.** The cause, as first understood of "the auction house is busy" after posting: an item that is not a commodity, posted with a quantity above 1, is listed by the game as that many auctions, one at a time (a multisell). The house refuses every other post until it finishes. Blizzard's sell frame calls `C_AuctionHouse.CancelSell()` to free it when it hides; posting from our page, nobody did, so a multisell that stalled left the house busy for every addon until logout. Now every post is tracked until its last auction is created (or the multisell finishes, fails, or errors). While it runs the addon sends nothing else: no second post, cancel, scan, owned-auctions request or seller lookup. The Post button shows the progress. If nothing happens for 8 seconds it turns into **Release**, which calls `CancelSell`; `/dm unstick` does the same from chat, and closing the auction house does it too. `/dm posttrace` prints the last post events (also saved as `DecadesMarketDB.postTrace`) for a post that still sticks.

**2.5.3.** A post the game wants confirmed stays busy until you click Accept on the auction house dialog. 2.5.2 confirmed it in the same click and hid that dialog, so the house stayed busy until logout. The dialog is left up, and its Accept is what finishes the post.

**2.5.2.** Some posts greyed out the Post button and then every auction-house action answered that the house was busy, until logout. A post call that returns true has not posted: the client is holding it and fires `AUCTION_HOUSE_POST_WARNING`.

**2.5.1.** Three faults in My auctions, all found from the owner's report that the cancel button did nothing.

- The client only knows your auctions after `C_AuctionHouse.QueryOwnedAuctions` has been answered. The addon
  never sent it, so unless the default Auctions tab or Auctionator's Cancelling tab had been opened, the page
  showed the list of an earlier visit, a post never reached the ledger, and the house refused every cancel
  ("To cancel an owned auction it must have been loaded by QueryOwnedAuctions", Auctionator 346). It is now
  sent when the auction house opens, after each post and cancel, and when the page is shown with a list older
  than 20 seconds; never during a scan or while the house is throttled, and at most once every 3 seconds. A
  cancel from a list that is not live is refused with its own reason (`notloaded`) and the list is asked for.
- `buyoutAmount` of an active owned auction is the price of ONE unit, and of a sold row the whole payment.
  Both readers divided the active one by the quantity, so 27 fish at 10c read as 0c each and the undercut
  check compared the wrong price. Fixed in `Ledger.lua` and `ToolsSell.lua`; a ledger row still listed is put
  right the next time the list arrives. Rows of auctions that already ended keep the old number.
- A partly sold commodity auction is listed as sold rows plus the active remainder under one auctionID. The
  cancel found the sold row first and answered "already sold". The active row now wins, in the ledger too.

The second button is **repost**: it opens the Post page on that item, with its suggested price, even when
none of it is in your bags; the page says so and Post switches on when the mail is collected. A cancelled row
leaves the list at once and returns if the house does not confirm the cancel within 10 seconds.

None of this is a forecast. It has not been measured against real sales yet; that is what the post log is for.

## Vendor flips (2.4.0)

BUY > Vendor flips, or `/dm flips`. Every vendor price the addon knows (`Data.VendorBuy`: recorded when a
merchant window opens, unlimited stock only, Auctionator's vendor cache as the fallback) against your last
scan: you would post 1% under the cheapest listing, the profit is that after the 5% cut minus the vendor's
price. Rows need 5c and 15% per unit; an auction price over 50 times the vendor's with fewer than 3 listings
is left out. Sorted by profit per day where there is sell-through evidence (weighted by how good it is),
then by return; THIN and NO BOOK are flagged. The list can only hold items whose vendor you have visited.

This is the tool that used to be reachable only as Movers > Pipeline > Flips, where it showed the desktop
tools' board and nothing when the board was missing or old. That view is still there; this page needs no board.

## Crafting flips (2.5.1)

BUY > Vendor flips > **Craft to vendor**, or `/dm craftflip [known|profession]`. Every recipe the addon knows
whose product a vendor pays more for than its materials cost. A vendor takes any quantity at a fixed price
with no cut and no deposit, so nothing here depends on someone buying your auction.

- **Vendor pays** is the client's own sell price of the product (`Data.VendorSell`) times the units one craft
  makes. Prices of products the client has not loaded yet arrive within a few seconds; the note counts them.
- **Materials** are bought the cheapest way: exactly scanned listings cheapest first for as long as they do
  not cost more than a merchant, the merchant for the rest.
- **Crafts** is how many crafts in a row still pay, each priced off the listings the earlier ones left: the
  n-th craft counts while it adds less to the bill than the vendor gives for it. `+` means the count stopped
  where the exact listings end. `no limit` means every material is merchant-sold. **Total** is the profit over
  those crafts.
- The line under the list is the shopping list for the selected recipe: units of each material, where to buy
  them, and the highest unit price worth paying.

A row marked `~` has a material with too few exact listings for even one craft; it is listed, not counted.
Limits: the prices are those of your last scan and other players are buying the same materials; the recipe
catalog may list a product this server prices differently, so sell one before buying materials for many;
recipe skill-ups, cooldowns and the time to craft are not counted.

## Price source

Settings tab, three buttons (setting `priceSource`: `auto`, `own`, `auctionator`), and beside them four plain
lines that state what each source holds right now, read off the real tables: items, recorded days, when it
was last scanned, what the window is showing and how deep the history is.

```
PRICE SOURCE
[ My scans + Auctionator ] [ My scans only ] [ Auctionator only ]            [ Run price dump now ]
My scans: 5,271 items, 1 recorded day, last scanned 15m ago
Auctionator: 5,557 items, 5 recorded days, newest today
Showing 5,687 items: 5,271 from your scans, 416 from Auctionator.
History: up to 5 days per item, the older 4 days imported from Auctionator.
```

- **My scans + Auctionator** (`auto`, default): per item, whichever entry was seen more recently (the later
  recorded scan-day), ours on a tie; Auctionator's fills in the items we have not scanned.
- **My scans only** (`own`): only the items our scanner priced, and only our prices. Auctionator's *earlier days*
  are still offered as history for those items (see below), because a brand-new store has one recorded day and
  would otherwise show no trend, no movers, no momentum and no category colours for days. Before 2.3.0 `own`
  ignored Auctionator completely, which is why choosing it made the movers, the breadth bar, the trends and the
  category tiles go blank (the store's keys and prices were fine; only the history was missing).
- **Auctionator only** (`auctionator`): Auctionator's table alone; our scans are ignored.

**Imported history.** In `auto` and `own`, days Auctionator recorded and our store lacks (and that are not newer
than our own latest day) are added to an item's history. That view is built when the table is read; our saved
store is never rewritten and a day we recorded is never replaced. Imported days have a low, a high and a
quantity, and no market price or auction count, so a series made of them is measured on the minimum. They are
marked `imported` in `Data.History`, counted in `Data.Trend(id).imported`, and the item card says "N of the M days
are Auctionator's earlier prices, imported". Tooltips, window, watchlist and the dump all follow the source
setting (the dump's price rows are unchanged by the history view).

**Honest empty states.** With one recorded day and nothing to import there is genuinely nothing to compare. The
window says so in words instead of looking broken: the breadth bar reads "needs a 2nd scan day", the Movers tab
explains ("Nothing to compare yet ... movers appear with your second scan day"), the heatmap shows neutral tiles
and a line that colour arrives with the second day of scans.

**The scan report.** The line printed when a scan completes is followed by two lines that connect it to what you
see ("My scans: 5,271 items, 1 recorded day ... (5,161 seen by this scan, the rest kept from earlier scans)" and
"Showing ... History: ..."); the same lines come from `/dm scan status` and `/dm storeinfo`, and the strip at the
top of the window reads "Scan 15m ago: 5,161 items".

The dump's `prices_from` says which was used: `own_scan`, `merged_scan` (auto with both),
`db_table` / `realm_savedvar` (Auctionator). See [DUMP_SPEC.md](DUMP_SPEC.md).

## The pipeline board

The Movers tab's **Live / Pipeline** toggle and the tooltip's pipeline signals read `DecadesMarketBoard`. It used
to be defined by another addon (DecadesGuildOps) from a file our exporter wrote; that addon's update removed the
file. From 2.3.0 this addon carries its own: `BoardData.lua`, generated by `tools/export_decades.py` and refreshed
by `tools/wowd.py` on every cycle, listed in the toc after `Core.lua` and before `Data.lua`. It keeps the board in
`ns.BundledBoard` and sets the global only when none exists or the existing one has an older `generatedAt`;
`Data.Board()` returns whichever of the two is newer (the global on a tie), so a board another addon defines is
never clobbered by an older one. **The `BoardData.lua` in the installed addon folder is what a sync step must
overwrite** to refresh the board in game (a `/reload` loads it); the pipeline never writes into the game folder.
`generatedAt` is the time the exporter ran, not the time of the data behind it.

With no board at all the Pipeline button is still there, disabled, with a line beside it and a tooltip saying why
and what produces a board (`run_watcher.bat` / `tools/wowd.py` writes `BoardData.lua`). The Live view works
without it. `Data.BoardState()` reports which copy won and how old it is; the view says "(carried by this addon)"
and flags a board over two days old.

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
pruned at 35 days. Measured with ~4,900 items: 2.4 MB after the first scan, +about
0.15 MB per extra day with one scan a day, so roughly 7.5 MB at steady state, more if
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

- A pair of scans more than 12 hours apart is discarded. Twelve hours is a cap on the gap
  between two scans: beyond it too much of the book has turned over to compare. The shortest
  auction on this client is 2 hours; the time-left bands below already keep an expired auction
  out of the count. A pair under 6 minutes apart is discarded too. The reason is counted in
  `DecadesMarketPrices.realms[realm].pairs` / `pairTotals`.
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

**Which price** (`Data.BasisOf`). The card still shows the cheapest listing. The trend, the
change strip and momentum use the market price when the latest run of recorded days all have one
(3 days for the trend and the changes, 4 for momentum), and the day's low otherwise. Auctionator
days and days recorded before 2.2.0 can only offer the low. One series never mixes the two: a
change whose reference day has no market price is left blank rather than compared against a low.

**Movers** (`Data.LocalMovers`). A true percent, `(today - earlier) / earlier`, never a log
return. The two days are the item's latest recorded day and the one before it. The market price
is used when both days have one; otherwise the minimum. An item is left off both lists when
either price is under 50 copper, the latest day is more than 3 scan-days old, either day listed
fewer than 10 units, or (when that day's auction count was recorded) either day had fewer than
3 auctions. Unknown quantity is not evidence. The Movers tab sorts by biggest move, by momentum,
or by "just starting" (state Building, in the list's direction).

**Momentum** (`Data.Momentum`, `Data.MomentumFor`). Whether the move is gaining or losing force.
Only the latest run of recorded scan-days counts, and a gap of more than 3 days ends the run.
Fewer than 4 days in that run, or a last scan more than 3 scan-days old: "Not enough history",
and no number.

- The recent rate is the per-day change over the last two steps. The earlier rate is the per-day
  change over everything before that. A rate under 1% a day counts as not moving.
- Neither moving: Quiet. Recent still and earlier moving: Fading. Recent moving and earlier
  still: Building. Opposite directions: Reversing. Same direction: recent at least 1.25x the
  earlier rate is Building, at most 0.8x is Fading, otherwise Steady.
- The streak is how many latest steps in a row moved at least 0.5% the same way as the latest step.
- The score is -100 to +100. Positive means upward force is gaining. It is 40% speed (5% a day
  is full), 30% acceleration (4% a day is full), 20% streak (5 days is full), and 10% supply
  when quantity is known at both ends of the recent window (quantity down 25% is full bullish,
  up 25% is full bearish). Without quantity the other three are rescaled. Quantity changes the
  score only, never the word.

The item card draws a centre-zero meter, the word (Building, Steady, Fading, Reversing, Quiet),
and one sentence. A fading move is drawn fainter. The tooltip does not add a line for it.

| Reading | What it needs |
| --- | --- |
| Trend arrow and word | 3 recorded days inside the 14-day window |
| 1-day change | a scan on the previous day (no stand-in) |
| 3-day change | a scan 3 days back, or 4 |
| 7-day change | a scan 7 days back, or as far as 9 |
| 14-day change | a scan 14 days back, or as far as 17 |
| Momentum | 4 recorded days with no gap longer than 3, and a scan within the last 3 days |

"Recorded days" are days a scan actually happened. Days you do not scan are gaps, and nothing is invented to fill them. In `auto` and `own`, Auctionator's earlier days count toward this (marked imported) for the items our scanner has priced.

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

**Categories** (Pulse, "Categories"): a market heatmap of herbs, ore and metal, cloth, leather, enchanting,
gems, food and cooking, consumables, other trade goods, weapons and armor, everything else, and an
"Uncategorised" remainder for ids the client does not know. Grouping uses the item class from
`C_Item.GetItemInfoInstant`, done lazily (400 items per window paint, a progress line while it
runs).

```
+-----------------------------+-------------+--------------+
| WEAPONS AND ARMOR     ^^    | GEMS        | LEATHER      |
| -15.2%                      | -10.2%      | -9.5%        |
| Falling                     |             +--------------+
| Fading  -  42 items         |             | CONSUMABLES  |
+--------------+--------------+-------------+ -13.5%       |
| FOOD AND     | ENCHANTING   | ORE   -9.3% |              |
| COOKING ...  | -11.8%  ...  |  ...        |              |
+--------------+--------------+-------------+--------------+
CHANGE VS EARLIER DAYS   [red ## ## ## ## ## grey ## ## ## ## ## green]   Area = value listed on the AH
                          -10% or worse           0              +10% or better
```

- **Area** is the value listed on the auction house: units listed on the latest day times the unit price (the
  market price where our scanner has one, so a bait listing cannot inflate it). Each item counts at most the 99th
  percentile of all item values (one 10-million-gold price must not own the map), and a category gets at least
  2.5% of the area so a small one can still be seen and clicked. A squarified treemap lays the tiles out; it is
  deterministic (same numbers, same rectangles), so tiles do not jump between repaints.
- **Colour** is the median move of the category's items against their earlier days on one diverging scale: deep red,
  a neutral slate, deep green, saturating at +-10% for a category and +-25% for a single item. No data is the
  neutral slate too. This is the one place with saturated fills; every fill is dark enough for light text
  (contrast at least 4.5:1, checked at every intensity in the rig).
- **Tile text** degrades with size: everything (name, change, arrow and trend word, a centre-zero momentum bar
  and word, item count, sparkline), then name and change, then the name alone, then colour only. The detail is
  always on hover (change, trend, the momentum sentence, items and listed value, share of the map).
- **Momentum hint** is `Data.MomentumFor` run on the category's index series: the bar points right when upward
  force is gaining, left when it is losing; it appears when the category has 4 recorded days in a row.
- **Click** a tile for that category's items as a second-level heatmap (largest 60 by weight plus one "+N more"
  tile, the same colour scale at +-25%); `List` flips to the sortable list (biggest movers first), `Map` back.
- **Thin data.** With one recorded day nothing has a change to colour by: the tiles are neutral and sized by
  weight, and the legend is replaced by the line "Colour arrives with the second day of scans".

**Order book and time to sell** (item card). The book draws units per price level cheapest first
with the running total, the market price marked with a gold edge and the premium buckets faded and
labelled by their lowest price. Time to sell shows an estimate at five price points (1% under the
cheapest, the cheapest, the market price, 10% and 25% above) with its confidence grade and one
sentence on what it rests on. With no own scan (price from Auctionator) or no evidence yet the
panel says what is needed instead ("Needs a few scans a few hours apart").

## Files (toc load order)

`Core.lua` namespace, SavedVariables, message bus, slash router. `BoardData.lua` the generated pipeline board
(see above; do not edit). `Data.lua` every lookup
and the source selection. `Store.lua` our price store, ladder and sell-through maths.
`Dump.lua` the dump. `Scan.lua` the scanner. `Bridge.lua` the Decades outbox, inbox and guild channel (2.11.0), Decades GuildOps' price file and our O1 listings (2.12.0). `DecadesBook.lua` the guild order book, read from Decades GuildOps (2.12.0). `Libs\` the four shared libraries it reads with. `AHWatch.lua` watches every auction-house request (2.9.0). `Ledger.lua` vendor prices and auction
ledger. `Books.lua` reads the Decades Bookkeeper (2.13.0). `Tools*.lua` the trading tools (`ToolsPrice.lua` smart price and weekday pattern,
`ToolsPost.lua` the one place that posts, `ToolsBuy.lua` the one place that buys, `ToolsLive.lua` Live Sniper, `ToolsFlips.lua` vendor flips). `Watch.lua`,
`Tooltip.lua`, `Minimap.lua`, `UI.lua` and the `UI*.lua` pages (`UIPost.lua`: Post, Vendor flips; `UIBuy.lua`: the Buy panel; `UIBooks.lua`: Books).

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

`tools/addon_test/run.js` (500+ steps; `--only=<scenarios>` runs a subset) loads the toc files into a Lua VM (fengari) with a strict stub of
the client API, a synthetic Auctionator, and a `C_AuctionHouse` replicate mock built from
the shapes the in-game probe recorded (240,670 rows, a 28,393-event storm, rows with item
data not loaded yet, bid-only rows). Scenarios cover scanning, failures, `/dm scantest`
(answering and silent servers), the price sources, ladders, scripted sell-through, vendor
and ledger records, and feed every dump through `tools/sv_parser.py` and
`tools/ingest_wow.py`. Scenario `real_store` loads the owner's real saved store and Auctionator's real price table
(`real_fixture.py`, read-only on the game folder; skipped when it is not there) under each price source;
scenario `board` covers the bundled board absent / alone / older / newer than another addon's. See the header of `run.js`. It cannot show real rendering, real
timing, or whether the real server answers. Posting (2.4.0) is tested against a mock of the post calls: the refusals, the guards, one call per click and the right call per item kind are proven; that the real client accepts the post is not. Cancelling (2.5.0) is tested the same way against a mock of `CancelAuction`: the refusals, the confirm step, one call per click and the row leaving the list are proven; that the real client accepts the cancel, and that the items come back by mail, is not. That gap is what let 2.5.0 ship a cancel that never worked: the mock handed over the owned list without being asked. In 2.5.1 the mock counts `QueryOwnedAuctions` and its owned rows carry the unit price the way the real client does, both taken from Auctionator's source and the owner's saved list; it is still a mock.
