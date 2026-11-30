**For the guild:** download `DecadesMarket-2.21.1.zip` and unzip it into `World of Warcraft\_forever_\Interface\AddOns\` so it replaces the `DecadesMarket` folder. Leave `WTF` alone. `/reload`, then `/dm`.

**For the Decades GM:** download `decades-market-handoff.zip` and start with `HANDOFF_2.21.1.md`. Your Market was built from these handoffs and does not have 2.17 through 2.21.1 yet. There is no 2.19. The note is a walkthrough for adding them into the `Market*.lua` modules you already have. Do not replace that suite with `decades/Market.lua`.

In order: read every owned auction (the 300 cap), cancel every undercut after one fee confirm, watch one reset and say when it is undercut, five Pulse filters on a category, stop list scrolling from reloading items every frame, then the scan-save, stale post price, and craft `net_unit` fixes.
