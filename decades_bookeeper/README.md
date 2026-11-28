# Decades Bookkeeper

Records your gold in and out: auction sales and purchases (from the house's mail), posts and their deposits,
expired and cancelled auctions, vendor sales and purchases, repairs, flights, training, quest gold, looted
gold, mail and trades. It has no window of its own: **Decades Market shows the records on its Books page**
(`/dm books`, or `/decades_bookeeper` / `/bookkeeper` with no arguments).

Based on [Journalator](https://github.com/plusmouse/Journalator) 172 by plusmouse (MIT, see `LICENSE`).

## What changed from Journalator 172 (172-dm1)

- **Dependency.** `## OptionalDeps: Auctionator` is now `## OptionalDeps: DecadesMarket`. Decades Market loads
  first; the bookkeeper still records if Decades Market is disabled.
- **`Source/AddToLogs.lua`.** After the new rows are stored, `DecadesMarketAPI.BooksChanged(newEntries)` is called
  (under `pcall`) instead of `Auctionator.EventBus:Fire(...)`. Nothing registers with Auctionator any more.
- **`Source/Monitor/AuctionPosting.lua`.** The legacy-client branch that listened for Auctionator's
  `AuctionCreated` event is gone. Posts are recorded by hooking `C_AuctionHouse.PostItem` and `PostCommodity`,
  which is what already ran on Forever; it sees posts from every addon and from the game's own frame.
- **`Source/SlashCmd.lua`.** `/jnr` is left to Journalator, so both can be installed; `/bookkeeper` is added. The
  bare command opens Decades Market's Books page.
- Title "Decades Bookkeeper", version `172-dm1`, the MIT `LICENSE` restored.

The folder must stay named `decades_bookeeper` (lower case, as spelt): the addon recognises itself by that name
at `ADDON_LOADED`, and its icon path and SavedVariables names use it.

## Saved data

`decades_bookeeper_CONFIG`, `decades_bookeeper_ARCHIVE`, `decades_bookeeper_ARCHIVE_TIMES` in
`WTF\Account\<account>\SavedVariables\decades_bookeeper.lua`, separate from Decades Market's file. Old stores are
kept compressed (Archivist + LibDeflate). Recording starts when the addon is first enabled.

## Settings

`/decades_bookeeper config` lists the options (`/decades_bookeeper config <name> true|false` sets one), for
example `monitor_auction_house`, `monitor_vendoring`, `monitor_basic_mail`. `/decades_bookeeper debug` toggles
debug messages.

If Journalator is also enabled, both record the same events into their own files. Disable one of them.
