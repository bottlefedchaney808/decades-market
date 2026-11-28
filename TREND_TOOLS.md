# Trend-Spotting & BlackHole-Replacement Tools (wow_market)

Companion to [TOOLS_BRAINSTORM.md](TOOLS_BRAINSTORM.md) (cross-sectional/arb tools). This doc: **time-series** tools — WoW-native versions of everything BlackHole's suite gave us for markets, plus trend spotting it never had room for.

## Data reality (verified, shapes what's possible when)

Two independent series, both already flowing into `out/wow_market.db`:

1. **Auctionator's own 48-day window** (`prices` table: per-item, per scan-day `l`/`h` low-high of that day's lowest buyout, `a` max stock that day; `m` current). Available **today**, but only ~3 days deep in the current SV (window setting / install recency) — grows to full window automatically.
2. **Our snapshot series** (`price_history`: every ingest appends all ~4,900 items' full state; watcher cadence ≈ every 5 min check, Auctionator autoscan ≈ every 15 min → **~100–300 snapshots/day**). Long enough for hourly structure within *a day*, daily trends within *a week*, seasonality within *a couple of weeks*.

Everything below runs on 1+2. Nothing needs new game-side data; only two things enrich later: item-name mapping (static import), crafting graph (static JSON, hand-curated, then auto-grown from measured lead-lag).

Legend: ✅ today · 📈 after N days of snapshots · 🧾 static table needed

---

## Part A — Trend spotting

### T1. AH Index & Market Breadth ✅ *the gauge BlackHole never had*
Cap-nothing **index** = median log-price across all items per snapshot (robust to whale-item swings); day-over-day index return; **breadth** = % of items up vs 24h ago + count above their 7-day MA. Regime flag: `AH BULL / CHOP / BEAR`. Every flip/momentum tool reads this to separate "item moved" from "market moved". This is the whole-economy tape.

### T2. Momentum & Alpha Board 📈1d
Per item vs the index: 6h/24h/72h returns, rolling snapshot-σ, **z-score**, `alpha = item_ret − index_ret`. Board: top movers *after* market-neutralizing — kills the false signal where a gold-faucet patch lifts everything. Alert: |z|>2 sustained 2 snapshots.

### T3. MA Crossover / Trend Engine 📈2d
SMA(6h)/SMA(48h) and SMA(1d)/SMA(3d) cross events per item, with slope filter (fast MA slope > ε) to skip chop. Signal log table (`signals`): item, ts, kind, strength — feeds alerts and the backtester's trade ledger. Direct trend_engine replacement, tuned to 15-min cadence instead of daily bars.

### T4. Range Breakout Scanner ✅
`m` crossing **outside** Auctionator's trailing l/h envelope (the 48-day high-low box) = genuinely out-of-range move — not snapshot noise. Up-break on a *narrow* box (consolidation → break, the squeeze play from brainstorm #3) is the A+ setup. Works day one from window data.

### T5. Session Seasonality 📈7d
Heatmap per item-class: price/breadth by hour-of-day and day-of-week (EU vs US reset, raid nights, maintenance). Sell into the 9pm demand bulge, buy Monday-morning dump. Equities have "January effect" noise; here the calendar is *mechanical* — highest-value pattern in the whole dataset.

### T6. Lead-Lag Supply Chains 📈10d 🧾
Cross-correlation on **known crafting edges** (herb→flask→raid consumable, ore→gem→enchant): does the reagent lead the craft by N hours? Static seed graph (~50 edges) + graph grows from measured correlations. Output: "Flask of the Zephyr follows Volatile Fire +6h with r=0.7" → buy the *laggard* when the leader jumps. Sector-rotation analysis with a **fundamentally known** adjacency matrix — strictly better than equity correlation studies.

### T7. Lifecycle Stage Classifier 📈14d 🧾
Template-match each item's snapshot curve to stages: `NEW_PATCH_SPIKE → FADE → STEADY → POST_CLEAR_DUMP → ZOMBIE`. Per-template forecast: days-to-peak, half-life. Kills the classic losses: catching falling raid gear, buying the top of a flask spike at "all-time-high momentum". Needs one annotated month of data + ~10 template sketches.

### T8. Event Detector (patch-day shock tagging) ✅→📈2d
Cross-sectional jump detector: fraction of items moving |z|>2 in the same snapshot window. A synchronized spike = server-side event (patch, nerf, gold event) → **tag the snapshot timestamp**. Tags then condition every other tool ("momentum since last event", "post-nerf rebound"). Cheap now, gets sharp with snapshot density.

### T9. Volatility Regime & Band Walk 📈3d
Per item: rolling snapshot-σ regime (tight/normal/wide) + "band walk" (price riding the Bollinger edge > N snapshots = trend-following regime, mean-revert strategies off). The manipulation-adjacent cousin of squeeze: a *single actor* walking price up while depth stays zero.

---

## Part B — BlackHole → wow_market replacement map

| BlackHole tool | WoW-native replacement | Reads |
|---|---|---|
| `trend_engine_tool` | **T2+T3 momentum/MA engine** (15-min bars) | `price_history` |
| `bollinger_tool` | **Bollinger-on-snapshots + T9 band walk**; bands from per-snapshot `m`, squeeze from l/h box | `price_history`, `prices` |
| `price_dist_tool` | **Temporal percentile bands**: item's own P10/P50/P90 over 7/30d → "buy ≤P10, sell ≥P90" execution advisor (empirical VaR, no MC needed — WoW noise is thick-tailed, quantiles just work) | `price_history` |
| `liquidity_map_tool` | **Depth scorecard**: per item `a` stock level + box width (l,h)/m + posting outstock latency → 4-quadrant map *where can I move 50 stacks without moving price* | `prices`, `postings`, `price_history` |
| `whale_flow_tool` | **Market-maker / flipper detector**: stock-jump events (a: 4→300 = restock), synchronized repricers (N items of one actor changing in one scan), inventory-concentration proxy (box collapse + stable a) | `price_history` (a,m) |
| `backtesting_tool` / chart_app | **Snapshot backtester**: rule DSL (`buy: z<-2 & stock_drain`, `sell: P80`), walk-forward over snapshots with 5% fee + percentile slippage haircut from T-depth; per-strategy PnL, hit-rate, max-drawdown-gold | all tables |
| `vrp_term_structure` / options suite | No derivatives — the structural analog is **posting horizon premium**: expected time-to-sale vs posted premium (brainstorm #4) = the yield curve of this economy | `postings` × `price_history` |
| dashboard (Flask :8787) | `out/market_latest.json` + alerts.json now; same Flask pattern later, or Decades page | — |

One upgrade over the repo comes free: BlackHole's tools ran on *external* market data; every tool here writes its own **signal ledger** into SQLite, so the backtester tests *our exact historical signals*, not hypothetical indicator values. No look-ahead, by construction.

## Part C — Glue that makes them usable

- `alerts.json` emitter: each tool appends `{ts, tool, item, kind, payload}`; watcher dedupes (same item+kind suppressed 6h).
- `/market` in-game viewer reads the generated `MarketView.lua` (top alerts + index state) — the Decades-facing surface from the plan, unchanged.
- `report_wow.py` digest: one-screen daily board (index, breadth, top flips, z-movers, squeeze/drain, flips that paid off from `postings`).

## Build order
1. **T1 index+breadth** (feeds everything else; today)
2. **T2 momentum/z** (day 1 with 2+ snapshots, real by day 2)
3. **T4 breakout** (today, l/h box)
4. **Bollinger+percentile bands** (day 3)
5. **T8 event tags → T5 seasonality** (week 1–2)
6. **Depth scorecard → whale/restock detector** (week 2)
7. **Backtester on the signal ledger** (week 3, once tools have generated real signals to replay)
8. **T6 lead-lag → T7 lifecycle** (weeks 2–4, the long-horizon edge)
