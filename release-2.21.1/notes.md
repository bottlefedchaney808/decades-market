**For the guild:** download `DecadesMarket-2.21.1.zip` and unzip it into `World of Warcraft\_forever_\Interface\AddOns\` so it replaces the `DecadesMarket` folder. Leave `WTF` alone. `/reload`, then `/dm`. The window title and `/dm status` should say 2.21.1.

**For the Decades GM:** download `decades-market-handoff.zip` and start with `HANDOFF_2.21.1.md`. Do not replace `DecadesGuildOps/Features/Market*.lua` with `decades/Market.lua`. Your Market is already the larger suite. Two things in this release are yours to take:

- Our board's `crafts.top[].net_unit` is now the profit of one output after selling every output the recipe makes (`net = sale*(1-0.05)*out_qty - reagent_cost`). Your `MarketCraftLogic.Decide` already does this. One-output rows are unchanged.
- Your owned-auction read still stops at `ML.OWNED_READ = 300` (`MarketLedger.lua`, `MarketMyAuctions.lua`). A longer list is never treated as whole. Read every row. Keep the "not whole" flag for a partial client result, not for passing 300.

Suggested posts in the standalone addon stay one copper above a guildmate. A typed price is still the player's. This addon still does not send on the Decades guild channel.

Headless checks for this tag: `scan_failures` and `board`, 123 pass, 0 fail. The full runner was not re-run. Not yet confirmed in the live client after this install: a save that continues when the auction house closes, and a suggested post raised after the price box went stale.
