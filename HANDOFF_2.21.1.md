# Decades Market 2.21.1 — handoff for the Decades GM

**Read this first.** Addon `2.21.1` is `addon/DecadesMarket/` in `bottlefedchaney808/decades-market`, tag `v2.21.1`. `DecadesMarket.toc` and `Core.lua` both say `2.21.1`.

This note is for the Decades app and `DecadesGuildOps`. It is not a request to replace your Market.

Your installed `DecadesGuildOps` (read 2026-11-30) already has its own Market: `Features/Market*.lua`, including `MarketCraftLogic.lua`, `MarketPostLogic.lua`, `MarketLedger.lua`, and `MarketMyAuctions.lua`. It does not load `Features/Market.lua` or `Features/MarketBoard.lua`. **Do not copy `decades/Market.lua` over that suite.** `decades/Market.lua` is the old five-tool page. `DECADES_HANDOFF.md` describes that page and is historical. Where it disagrees with this file, this file wins.

The standalone addon is a separate folder, `Interface/AddOns/DecadesMarket`. Guild members who use it install `DecadesMarket-2.21.1.zip` there. Your addon does not depend on it.

## What changed that you should take

### 1. Craft `net_unit` on our board

Your own craft maths already sell every output. `MarketCraftLogic.Decide` sets `units = recipe.count * n` and the sale is the post price times those units. Leave that alone.

The number on **our** pipeline board was wrong for a recipe that makes more than one item. `tools/craft_wow.py` now matches your rule:

```
n        = out_qty when out_qty > 0, else 1
net      = sale * (1 - 0.05) * n - reagent_cost
net_unit = net / n
roi      = net / reagent_cost
```

`sale` is the minimum buyout of one output, in copper. `reagent_cost` is the full bill, in copper. Before 2.21.1 the pipeline did `net = sale * 0.95 - reagent_cost` and then divided by `out_qty`, so a five-output recipe was short by almost the whole reagent bill.

Example: sale 100 copper, cost 50, five outputs. Now `net` is 425 and `net_unit` is 85. The old board said `net` 45 and `net_unit` 9. A recipe that makes one item is unchanged (net 45, per unit 45).

`crafts.top[].net_unit` in `decades/MarketBoard.lua` and in `datasets.market` is that per-unit figure, still copper. Dataset `version` stays 1. `ret_kind` stays `"pct"`. One-output rows in the 2026-11-30 board did not move; the formula is what changed.

If the desktop app writes the board, replace the whole file each sync:

`Interface/AddOns/DecadesGuildOps/Features/MarketBoard.lua`

Source: `decades/MarketBoard.lua` in this tag (`generatedAt` 1796053228). Do not put the board in `DecadesGuildOps_Data/Data.lua`. You replace that file whole, and a board written there dies on the next sync.

Your current Market does not read `DecadesMarketBoard`. Nothing in your `Features/` has to change to keep showing your own craft page. Take the new `net_unit` only if a view displays our board.

### 2. Owned auctions stop at 300 in your addon

Our addon used to read the first 300 owned auctions and ignore the rest. 2.21.1 reads `for i = 1, GetNumOwnedAuctions()`.

Your copy still stops at 300, and a longer list is never treated as complete, so a sale past that row is not seen:

- `Features/MarketLedger.lua`: `ML.OWNED_READ = 300`
- `ML:OnOwned`: `math.min(n, ML.OWNED_READ)`, and `whole` requires `n <= ML.OWNED_READ`
- `Features/MarketMyAuctions.lua` `MMA:ReadOwned`: the same cap, and `listWhole` requires `n <= OWNED_READ`

Read `1..n`. Keep `whole` / `listWhole` true only when `HasFullOwnedAuctionResults` is true and every row was readable. A list longer than 300 can still be whole. A row that does not read is still not proof that an auction ended. That second part you already have; the cap is the part to drop.

## What you should leave as it is

- **Posts.** `MarketPostLogic.lua` already puts a price one copper above a guild order at or under it. Our 2.21.1 change is only the standalone Post page: a suggested price that has been sitting in the box is raised the same way before it is sent. A price the player typed is not moved. We still never send on your guild channel. Our own auctions go out as `O1` on our channel.
- **Your craft page.** Do not port the old pipeline line into `MarketCraftLogic`. Yours already multiplies by `recipe.count`.
- **Your scanner.** The standalone scan bug was: closing the auction house, or `/dm scan cancel`, while prices were already being written aborted the save and said nothing was saved. The save now finishes. The 15 minute limit still counts once the replicate request has been sent. That is `addon/DecadesMarket/Scan.lua` only.
- **Decades price file.** With the policy accepted, our dump, guild channel, and outbox still do not carry Decades' history, sell rate, or trend.

## Install the standalone addon

Unzip `DecadesMarket-2.21.1.zip` into `World of Warcraft\_forever_\Interface\AddOns\` so it replaces the `DecadesMarket` folder. Do not touch `WTF`. `/reload`, then `/dm status` should show 2.21.1.

The author's game install of this tag is that folder. SavedVariables stay where they are.
