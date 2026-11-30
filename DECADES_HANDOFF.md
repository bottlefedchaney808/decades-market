# Market — handoff for the Decades app

**Historical mount note for the five-tool Market page.** The live addon in this repository is **2.21.1** at `addon/DecadesMarket/`. The walkthrough for adding 2.17 through 2.21.1 to the Decades Market is `HANDOFF_2.21.1.md`. Do not replace `DecadesGuildOps/Features/Market*.lua` with `decades/Market.lua`. `HANDOFF_INTEGRATION.md` is the later integration note (its body is the 2.7.0 revision; its top says what is current). The "no sixth tab" rule and the "standalone addon is 2.0.0" sentence below are the 2.0 page. The standalone addon has grown past both.

The Market page is running inside Decades now. This is how to make the install own it,
so a Decades update does not delete it.

Two files. Both live in the addon, not in `DecadesGuildOps_Data`.

| File | What it is | Who writes it |
| --- | --- | --- |
| `Features/Market.lua` | The page. Sidebar entry, five tools, item card. | You, once. Ship it with the addon. |
| `Features/MarketBoard.lua` | The analysis the page reads. One global, `DecadesMarketBoard`. | The desktop app, every sync. |

`wow_market/decades/Market.lua` is the page as it is running today. Copy it in.
`wow_market/decades/MarketBoard.lua` is one generated board, so you can see the shape.

## Load order

In `DecadesGuildOps.toc`, after `Features\InboxImport.lua`:

```
Features\MarketBoard.lua
Features\Market.lua
```

Board first. The page reads the global at show time, so a missing board shows
"No analysis yet" instead of erroring. A missing page means no sidebar entry.

## The page

`UI.MainWindow:RegisterTab("market", ...)`. Guild group, order 425, icon `coin`.

Do not register it with `GuildTab:RegisterPage`. That only adds a sub-tab of Guild,
and it does not appear until Guild rebuilds. That is why the first version was
invisible. The sidebar is `MainWindow:RegisterTab`. `/market` calls
`UI.MainWindow:Open("market")`.

Inside the page: Movers, Flips, Crafts, Breaks, Squeeze. Click a row and the page
becomes that item — move, break, vendor buy, auction sell, craft profit, and one
line that says what to do (now an item card: hero, price chart, stat tiles, signal chips,
call banner with its reason; the Back button returns to the same list position, signal
chips and tool tabs also leave the card). Rows carry icon, quality-coloured name,
sparkline and a magnitude bar; the header is a market banner.

Names come from `ns.ItemSearch` (`NameOf`, then `ItemName`, then `EntryName` to
queue the server ask). The page redraws on `GET_ITEM_INFO_RECEIVED` and
`ITEM_DATA_LOAD_RESULT`. Do not ship a name table.

## The board

`MarketBoard.lua` is a single statement:

```lua
DecadesMarketBoard = {
  generatedAt = 1794272495,   -- unix
  realm = "PvP",
  ret_kind = "pct",           -- ret_pct below is a TRUE percentage change (see "Percentages")
  index = { state = "BEAR", median_copper = 2400, ret_pct = 9.091, ret_log_pct = 8.701,
            breadth_up_pct = 13.0, snapshots = 24 },
  movers = { up = { {i=, ret_pct=, ret_log_pct=}, ... }, down = { ... } },
  breaks = { up = { {i=, p=}, ... }, down = { ... } },
  flips  = { {i=, buy=, sell=}, ... },          -- vendor copper, auction copper
  crafts = { top = { {spell=, out=, net_unit=, roi=, prof=}, ... } },
  squeeze = { {i=, box_pct=}, ... },
  drain = { {i=, stock=}, ... },
}
```

Prices are copper. `ret_pct`, `breadth_up_pct`, `roi`, `box_pct` are numbers.

### Percentages (changed: `ret_pct` is now a real percentage)

Until now `movers[].ret_pct` was `100 * ln(last / prev)`, a log return printed with a `%` sign
(a 300-fold rise read "+570.4%", a fall to 1% of the price read "-460.5%"). It is now
`100 * (last / prev - 1)`: +29,900% for the 300-fold rise, never below -100. `ret_kind = "pct"` on the
board says so. The log figure is still there as `movers[].ret_log_pct` (and `index.ret_log_pct`) for anyone
ranking by it. `index.ret_pct` was already a true percentage and is unchanged. A board **without**
`ret_kind` is an old one: `movers[].ret_pct` in it is the log return, and readers convert it with
`(exp(v / 100) - 1) * 100` (both `Market.lua` and the DecadesMarket addon do).

Very large percentages need care when shown: `Market.lua` prints +1000% and up as a multiple (`x300`),
draws the bar on a log scale capped at +1000% / -91%, and the "It is running" / "It is falling" calls fire at
+150% / -60% (they were +/-100 on the log figure).

Movers rows now also have to pass an evidence floor in the pipeline (at least 10 units listed and at least
50 copper at both compared snapshots), so one bait listing or a one-unit item cannot top the list.
Item identity is the id. The page localizes it.

### Additive fields (visual page)

All optional. Every existing key keeps its name and meaning; a board without these
renders correctly (no sparklines, the card chart shows a "no history" placeholder).

- `index.s` — market index series, last 12 snapshots, copper, oldest first (median of
  log prices per snapshot, same maths as `trend_wow.market_index`). Header sparkline.
- `index.breadth_down_pct`, `index.span_hours`, `index.last_ts` — share of items down
  (second tone of the breadth bar), hours covered, unix time of the newest snapshot.
  The page measures freshness ("12m ago", amber after 6h, red after 24h) from `last_ts`,
  falling back to `generatedAt`.
- On every item row (movers, breaks, flips, squeeze, drain, crafts.top; crafts by `out`):
  - `s` — last 12 market prices (`price_history`, kind `m`), copper, oldest first;
    omitted when the item has fewer than 2 points.
  - `now` current market price, `lo` lowest current listing, `qty` units on the auction
    house (sum of the per-duration "max available" counts), `v` vendor price, `d` days of
    history, `n` history points. Each omitted when unknown.
- `squeeze[].band_first/band_last` and `drain[].qty_first/qty_last` — the numbers the
  analysis already had (the page draws the tightness meter and stock pips from them).
  `box_pct` and `stock` are still emitted but the analysis does not produce them, so
  they are nil today; the page prefers them when present.

`tools/export_decades.py` now also writes `decades/MarketBoard.lua` itself.

`wow_market/out/decades/market.lua` is the inbox envelope, not the board. The board the
page reads is `wow_market/decades/MarketBoard.lua`, regenerated from
`wow_market/out/decades/market.json` by `python tools/export_decades.py`.

## Status of this version

The visual page was checked for Lua 5.1 syntax and driven headlessly against stubs of
`ns.UI.MainWindow`, `ns.Widgets` and `ns.Theme` (every tool, item cards, no board, an
older board without the additive fields): 0 failures. It has not been reviewed in the
live client by anyone but the author's own install, so layout (fixed column widths, a
card about 400px tall with no scroll) is the thing to look at first.

## What the app should do on sync

Write `Interface/AddOns/DecadesGuildOps/Features/MarketBoard.lua`.
Whole file, every sync, same way you already replace `DecadesGuildOps_Data/Data.lua`.

Do not put the board in `Data.lua`. You replace that file whole, and a board
written there dies on the next sync that does not know about it. The feature
file survives because you are the one writing it.

Do not rewrite `DecadesGuildOps.toc` on update without keeping those two lines.
An update that regenerates the toc is what removes the page.

## What not to do

- Do not scrape `DecadesMarketDump` in the page. That dump is the pipeline's
  input. The window shows the analysis.
- Do not add a sixth tab for a new tool. The next tool is the item card getting
  richer, or a tooltip line, not another tab.
- Craft rows are `{spell, out, net_unit, roi, prof}`. Not `{i, name, margin}`.

## The other addon

`DecadesMarket` (separate addon; 2.0.0 when this note was written, **2.21.1** in this checkout) writes the SavedVariables the pipeline ingests
(`/dmdump`) and also has its own window (`/dm`: watchlist, tooltips, bags, movers). It
reads `DecadesMarketBoard` if present, so a synced board shows up there too. Leave it out
of the Decades install: it is its own addon with its own toc, and the Decades page does
not depend on it. The desktop app never needs to read its dump if the pipeline is already
running on the box.
