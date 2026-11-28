# WoW Market Tools — Beyond BlackHole's Existing Suite

Context: BlackHole's tools (price_dist, liquidity_map, whale_flow, bollinger, trend, backtesting) are built for *financial* data — OHLC series, options chains, order books. The WoW AH gives us primitives markets **don't** have: a full-market cross-sectional price snapshot every ~15 min (4,866 items), vendor price floors, per-duration auction pricing (12/24/48h), our own posting history, and a deterministic 15% AH fee. These tools exploit *that* edge. All follow BlackHole house style: `run(context)` + `TOOL_SPEC`, read `out/wow_market.db`, return JSON-friendly dicts, dashboard-registerable via `dashboard/panels.py`.

Status legend: ✅ buildable today (data ingested) · 🟡 needs bridge addon / more snapshots · 🔵 needs new data source

## Tier 1 — buildable today / days of snapshots

### 1. Vendor Flip Scanner ✅ *new primitive: vendor price = risk-free floor*
- **What:** every item where `vendor_sell < market_buyout`: guaranteed ROI after 15% AH fee and crafting/buy cost. Rank by ROI% and by `margin_copper / click` (gold-per-action).
- **Why it doesn't exist in repo:** no quant market has a guaranteed bid. This is an arbitrage floor detector — closest analogue is "riskless hedge exists" flags, but here it's the *entire market scan*.
- **Data:** `vendor` + `prices(m)` (308 vendor rows today; bridge grows it with vendor-cache from tooltips).

### 2. Market Percentile / Fair-Value Positioner ✅ *new primitive: whole-market cross-section*
- **What:** for any item: percentile rank of its market price within the whole log-price distribution, within its "cohort" (price bucket), plus z-score. "Farmable Flask of Warding sits at the 3rd percentile of consumables — underpriced vs market structure."
- **Why:** BlackHole's price_dist is *temporal* VaR for one ticker. WoW gives us *cross-sectional* VaR across thousands of items — a fundamentally different, richer distribution.
- **Data:** `prices(m)` — full market snapshot.

### 3. Intra-Day Squeeze + Supply Drain ✅ *corrected after mixin verification*
- **What:** Auctionator stores per scan-day: `l`=lowest low price, `h`=highest low price, `a`=max available **quantity** (stock!), `m`=current min buyout. Two tools, one primitive:
  - **Squeeze:** band = `(h−l)/l` per item/day. A collapsing band on a normally wide item = supply lockup forming (see #6). Sudden wide band = new competitor warping in.
  - **Supply drain:** falling `a` with steady `m` = inventory thinning → pre-spike alert; high `a` + falling `m` = dumping in progress → buy-the-dip window.
- **Why not in repo:** options flow has volume but never *standing inventory count per asset at daily granularity* — this is order-book depth as a free time series.
- **Data:** `prices` (l/h/a per scan-day over the 48-day window + m) — already in the DB.

### 4. Posting Calibration (smart-post advisor) ✅→🟡 *our own fills as the truth signal*
- **What:** join `postings` (what WE posted, price+time) to later snapshots (did market survive/drop): empirical sell-probability curves by posting premium over market. Output: "posting at +2% of market: median 6h to outstock; at +8%: 3 days."
- **Why:** sell-through curves need fill data; equities give us only public fills. Our posting history is *our own order book*. Grows strong within weeks of playing normally.
- **Data:** `postings` + `price_history`.

## Tier 2 — needs the bridge addon (T+1) or several snapshots

### 5. Price Momentum & Z-Score Alerts 🟡
- **What:** 15-min-to-daily returns per item from `price_history`; rolling σ; alert |z|>2 moves; rank movers board (top gainers/losers by %, volume-agnostic).
- **BlackHole parallel:** trend_engine port, but WoW's 15-min cadence and 4.8k-item breadth make a market-wide heat map, not a per-ticker study.

### 6. Manipulation / Spread-Compression Detector 🟡
- **What:** per item track `min(a,l,m)` dispersion over time; manipulation = price rises while dispersion collapses (one actor controlling supply). Flag "thin-market lockup" items.
- **Why new:** needs per-item price *dispersion history* at market granularity — options GEX/liquidity tools approximate dealer positioning; here we see the actual supply lock.

### 7. Outstock Predictor / Restock Timing 🟡
- **What:** hazard model: P(item goes outstock in next N hours) from time-of-day, historical price trend, and `h`-vs-`m` gap (hist-low far under market = stale listings about to vanish). Feeds "buy now / wait" timing for our own buying.

### 8. Season-Phase Event Forecast 🟡
- **What:** price-lifecycle templates per item-class (new-patch spike→fade, flask/food demand waves, raid-gear after-clear dump). Fit on months of snapshots, then forecast "this item follows the Phase-3 enchanting template — peak in ~9 days."

### 9. Gold-Per-Hour Overlay 🟡 (couples with DecadesGuildOps)
- **What:** combine flip scan + restock timing + our posting velocity into a GPH board for known farm/craft sources (static table we maintain, like Decades datasets). Output = what to do *tonight* for max gold.

## Tier 3 — new data source, big payoff

### 10. Crafting Margin Matrix 🔵 (needs recipe data)
- **What:** every craftable: `sell_price − Σ material_buyout`, with reagent-liquidity haircut from tool #2. The classic "crafting profit" addon, but with percentile-adjusted realistic sell prices instead of naive marketvalue — plus margin *trend* from snapshots.
- **Source:** a recipe-enumeration pass in DecadesMarket (C_TradeSkillInfo / GetRecipe spell IDs) — same bridge, one more dump field.

### 11. Disenchant Floor Checker 🔵
- **What:** Auctionator already computes `GetDisenchantPrice` (API v1 file exists in source). Vendor-flip's evil twin: "can never lose" items — `max(de, vendor) > buyout`. Needs item-level listing data; bridge-side field.

### 12. Cross-Faction / Cross-Realm Arbitrage Radar 🔵
- **What:** we can run the bridge on alts (SVPerCharacter!) → same item on two economies → structural spread (classic real-world tradable-arb study, tiny data, clean math).

## Watcher / Ops (not analysis, but needed)

- **wowd.py** ✅ — folder-watcher daemon: polls `dumps/` + direct SV path, ingests new files into the DB, writes `out/market_latest.json` for the Decades-side viewer. This is the thing that becomes the cloud worker later, unchanged.

## Recommended build order
1. #2 percentile positioner (uses only what's ingested, immediate value)
2. #1 vendor flip (308 vendor items today, trivial)
3. #3 duration arb (data already in)
4. #5 momentum once bridge installs + ~2 days of snapshots
5. #4 posting calibration (passive accumulation)
6. #10 crafting matrix once bridge adds recipes
