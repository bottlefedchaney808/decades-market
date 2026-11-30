# 2.17 through 2.21.1 — walkthrough for the Decades GM

**Start here.** There is no 2.19. Your Market (`DecadesGuildOps/Features/Market*.lua`, read 2026-11-30) was built from these handoffs through the Pulse page and My auctions. It does not have 2.17, 2.18, 2.20, 2.21.0, or 2.21.1. This note is how to add them.

The source is `addon/DecadesMarket/` at tag `v2.21.1`. Port the behavior into the module named below. Do not replace your `Market*.lua` suite with `decades/Market.lua`. That file is the old five-tool page from 2.0, and dropping it in would remove the Market you already have.

Where an older handoff disagrees with this file on these versions, this file wins.

Do them in this order. Each one can ship alone. Cancel-all is wrong until the owned list is complete, and the Pulse filters are what stuttered until list scrolling was fixed.

1. Read every owned auction (2.21.1).
2. Cancel every undercut auction (2.17).
3. Watch one reset and say when it is undercut (2.17, one item in 2.18).
4. Pulse filters (2.20).
5. Scrolling a list (2.21.0).
6. Scan save, a stale post price, and the craft board (2.21.1).

## 1. Read every owned auction (2.21.1)

Our `ToolsSell.ReadOwnedLive` loops `for i = 1, GetNumOwnedAuctions()`. Yours stops at 300, and a longer list is never treated as complete, so a sale past that row is invisible.

In `Features/MarketLedger.lua`:

- `ML.OWNED_READ = 300` is the cap. Stop using it as the end of the list.
- `ML:OnOwned` uses `math.min(n, ML.OWNED_READ)` and sets `whole` only when `n <= ML.OWNED_READ`.

In `Features/MarketMyAuctions.lua`, `MMA:ReadOwned` does the same, and `listWhole` requires `n <= OWNED_READ`.

Change both loops to `for i = 1, n`. `whole` and `listWhole` stay true only when `HasFullOwnedAuctionResults` is true and every row was readable. A list of 301 can be whole. A row that does not read is still not proof that an auction ended. You already refuse to treat a partial read as "this auction left." Keep that. Drop only the 300.

## 2. Cancel every undercut (2.17)

You already cancel one auction per click. `MMA:Cancel` sends one `CancelAuction`. `MMA:CancelNext` picks a single row from `MarketMyAuctionsLogic.NextUndercut`. There is no "cancel all."

Ours is `Tools.CancelUndercut` in `ToolsPost.lua`, fed by `Tools.Undercuts` in `ToolsSell.lua`. The button is on My auctions.

What the player does:

- First click sends nothing. It counts every auction of yours that is no longer the cheapest and adds up the cancel fees. The line is "Cancel N undercut auctions. The fees add up to X. The deposits are not returned, and the items come back by mail. Click again to cancel them."
- Second click sends them one at a time, about 0.35 seconds apart. Each send goes through the same check as the single cancel button (loaded this visit, fee affordable, house not busy).
- Auctions that are still the cheapest stay listed.
- A hard refusal stops the rest and says why. A busy house, or a post, buy, cancel, or scan already in flight, waits and retries that one up to 8 times, half a second apart.
- A new click of Cancel all replaces a batch that has not finished.

What "undercut" means in our list (`ToolsSell.Undercuts`): an active auction of yours whose scanned book has someone else's units on a level strictly below your unit price. Your own cheaper units are subtracted when they were posted before that scan. No scanned book means the row is skipped, not cancelled.

Your `L.CancelEligible` is stricter than that. It also wants a fresh read, a repost that is worth it, and it will not treat a guildmate's order as the cheaper listing. Keep the guildmate exception. Cancelling so you can post under a guildmate breaks the policy you already enforce in `MarketPostLogic`. Do not require "worth" for this button. Worth is a repost suggestion. Cancel all means "I am no longer the cheapest."

Steps:

1. Build the id list from the current My auctions view: every row your undercut test marks, excluding a row whose only cheaper listing is a guild order, excluding a row that is not loaded this visit. Recompute the list at the first click. Do not use a list painted earlier.
2. Run each id through the same checks `MMA:Cancel` uses, without calling `CancelAuction`. Sum `GetCancelCost` where the client returns one. If any id fails for a reason other than "not loaded," stop and show that reason. Not loaded means ask for the owned list again and do not confirm yet.
3. Show the sentence. Store the id list and the fee total on the confirm. If the list changes before the second click, throw the confirm away and say it changed.
4. On the second click, call `MMA:Cancel` for the first id. When `AUCTION_CANCELED` comes for it, or your existing answer timeout settles it, send the next. Do not have two cancels in flight. Your buy path must keep waiting while any of these cancels is unanswered, the same way it waits for one cancel today.
5. When the list is done, one chat line: how many were sent. The items come back by mail. The deposit is not returned.

Put the button next to Cancel next, in `MarketMyAuctions.lua` and the auctions window that calls it (`MarketWindowAuctionsUI.lua`). Label it Cancel all. The first click's label becomes the confirm sentence.

## 3. Watch one reset (2.17, one item in 2.18)

2.17 watched every reset you had armed. 2.18 watches one item. Port 2.18, not the earlier "every armed reset" loop.

The file is `ToolsResetLive.lua`. The button is `Watch live` on the reset detail in `UIResets.lua`. It calls `Tools.ResetLiveWatch(itemId, relistPrice)` where `relistPrice` is the re-list price of the depth the player picked. `/dm resetlive <item>` does the same when that item is already listed. `/dm resetlive on` and `off` only turn the search loop on and off.

You do not have this module. Add `Features/MarketResetLive.lua`. If the reset detail page is not in your window yet, the slash command and a button on the item card are enough to start. The button text is "Watch live", and "Watching" while that item is the one pinned. Clicking it again clears the pin.

Rules, in order:

- One item. Picking another replaces the first. The old pin is dropped.
- The price you defend: your own listed unit price if you have one up, otherwise the re-list price passed in. No price at all is a refusal: "No price to defend. Open the item on Resets and click Watch live, or list it first."
- Turning it on only searches. It never buys, posts, or cancels.
- A reset buy notes the item for six hours (`ResetLiveNoteBuy`). The next post of that item inside those six hours (`ResetLiveNotePost`) becomes the defended price and clears the note. A post of some other item does not.
- The loop searches only that item: `MakeItemKey` plus `SendSearchQuery`. Gap between searches is 2.5 seconds. A search with no answer is given up after 8 seconds and the loop continues.
- It stands aside, and says why, while any of these is true: the auction house is closed, a full scan is running, a post is in flight, a purchase is in flight, the Buy panel has a line ready, a cancel is in flight, a seller look-up is in flight, another addon's auction-house request is unanswered, the house says it is throttled, or Live Sniper is in the middle of a browse. It also leaves searches for the Buy panel: do not send when fewer than 20 searches are left this minute (the shared budget is about 100 searches a minute, anyone's).
- When the search rows come back, ignore rows that are yours. The cheapest other price below the defended price is an undercut. Say it once: "Reset undercut: your ITEM at PRICE is no longer the cheapest. CHEAPER is listed now." Play a raid-warning sound, and not again within 2 seconds. The same cheaper price is not said again. If that listing goes away, forget the price you said so the next cheaper one can be said.
- Closing the auction house pauses the loop. It resumes about a second after the house opens, if the watch is still on.
- The on/off flag is saved (`liveReset` in our settings). The pin and the six-hour note are per realm.

Wire the search results you already get from `ITEM_SEARCH_RESULTS_UPDATED` and `COMMODITY_SEARCH_RESULTS_UPDATED` into `ResetLiveConsider`. Do not start a second full browse. Live Sniper, if you have it, keeps the whole-house sweep. This watch only ever asks for one item, and it waits while that sweep is reading.

## 4. Pulse filters (2.20)

Your Pulse (`MarketPulseLogic.lua`, drawn by `MarketWindowMoversUI.lua`) can narrow a card to the map category the player clicked (`PUL.ListIn`). It does not have the five filters. They sit on a category, and they apply to the list and the map of that category. Herbs and ore use the same buttons as gear. Gear is just where level and type matter most.

The pure test is `Data.PassesFilter` and `Data.FilterItems` in our `Data.lua`. The buttons are in `UI.lua` on the category drill (`cycleFilter`). Copy the test into `MarketPulseLogic` as something like `PUL.Passes(item, filter, signals)` and run it before `PUL.MapEntries`, `PUL.ListIn`, and the category's row list. A filter of "any" on every key changes nothing.

The five keys:

- **Level.** `any`, `1` (item level 1–19), `20` (20–39), `40` (40–59), `60` (60 and up). An item whose level the client has not cached yet fails a band. It stays visible on "any". Do not guess a level. Ask for the item once, then leave it out of the band until `GET_ITEM_INFO_RECEIVED`.
- **Type.** `any`, or one type that is actually in this category (cloth, leather, a weapon). Build the button's choices from the items in the category, not from a fixed list. The label is the client's subclass name. Class 4 with no subclass name reads "Armor". Class 2 reads "Weapon".
- **Quality.** `any`, `0` poor, `1` common, `2` uncommon, `3` rare, `4` epic, `5` legendary. Same cache rule as level: unknown quality fails a chosen quality and passes "any".
- **Demand.** From your sell-through grade. `fast` is fair or good. `some` is low. Anything else, including no grade, is `none`.
- **Signals.** `any`, `buy`, `sell`, `either`, or `quiet` (the button says "none"). A buy is a sniper row, a shopping line at or under its cap with quantity at least 1, or a watch whose "below" price the current price has reached. A sell is a watch whose "above" price the current price has reached, or an auction of yours that is still up and priced above the current price. Print BUY and SELL on the row and on the map tile when that set contains the item.

The filter is applied before the row cap. "Show 40" means 40 that passed, not 40 of which some are hidden. The map's "+N more" counts only items that passed. Switching category clears nothing; the same five settings stay until the player changes them.

## 5. Scrolling a list (2.21.0)

Dragging a scrollbar used to ask the client for every visible item's name on every frame, and rebuild that item's price history, trend, and version list each time. That is what stuttered the auction house.

Two separate fixes. Do both.

**The thumb and the rows.** In our list widget (`UI.lua`, the scrollbar thumb's `OnUpdate`): the thumb follows the cursor every frame. The rows repaint at most 20 times a second (0.05s). A drag that ends with a pending repaint paints once on mouse-up. Wheel scrolling can paint immediately. It is one step, not a drag.

Find every Market list whose `OnUpdate` both moves a thumb and rebuilds rows (`MarketTableUI.lua` and any window that paints items while the mouse is down). Split those. Move the thumb every frame. Rebuild the rows on the 0.05s clock.

**The name, and the history.** `Util.ItemInfo` in `Core.lua` remembers a name for the session. A miss remembers the time and does not call `RequestLoadItemDataByID` again for 2 seconds. `GET_ITEM_INFO_RECEIVED` forgets the miss so the next read can take the name. Your `Compat.ItemInfo` already refuses to request, and `ItemLabel.ask` already asks once a session. Keep that. The hole is a row builder that, on every paint, recomputes history, trend, or the version list from the raw snapshots.

Cache those three per item. Drop the cache when prices change (our event is `PRICES_CHANGED`; your collector's equivalent is whatever already refreshes the Pulse after a scan lands). A scroll must not recompute them. Buy, post, and cancel checks are not cached this way. They read the live book at the click.

## 6. Scan save, a stale post price, and the craft board (2.21.1)

### Scan save

Your `MarketScan.lua` scans a scout list one item at a time. It does not use `ReplicateItems`, and `MS:Cancel` / `MS:Stop` correctly save nothing of a run that had not finished. Leave that scan alone.

The bug is in the full-house replicate scan, `Scan.lua`, for when you port that scanner. The phases are `requested` (waiting for the server), `reading` (aggregating rows into memory), then `committing` (writing the price store). Commit writes 600 items per tick. Each item calls `Store.SetPrice` and `Store.UpdateSell`. Sell-through is updated as it goes, so a commit that stops in the middle has already changed the book.

- Closing the auction house, or cancel, during `requested` or `reading` aborts. Nothing from that scan is written. Say so. The 15 minute limit still counts, because `ReplicateItems` already went out. `/dm scan force` is the override. Restore the cooldown only when `ReplicateItems` itself raises before the request leaves.
- Closing the auction house, or cancel, during `committing` does not abort. The rows are already in memory. The save finishes. Cancel says "the scan is already saving; it will finish." and does not also say "no scan is running."
- If a commit chunk errors, stop. Say that the prices already written were kept and the rest of the book is still the previous scan. Fire the price-changed refresh and mark the logout dump stale. Do not claim a clean miss.

### A suggested post that went stale

`MarketPostLogic` already raises a fresh suggestion to one copper above a guild order. The hole we hit is the number sitting in the box. It was computed when the row was built. A guild order can arrive after that. Post then sent the old number.

At send time, if the player did not type the price, run the guild raise again on the number in the box (`I.GuildGuard` in our `Tools.lua`: a guild order counts only when a live book level is exactly that unit price; a price at or under it becomes one copper above it, and above any guild level stacked on that copper). If the number moved, put the new number in the box and arm the confirm on the new number, not the old one. A price the player typed is not moved. Your amber "under a guildmate" warning stays, and nothing is blocked.

Our call is `Tools.GuardPostPrice`. It does not check whether the house is open or the stack is legal. Those stay in the post check. The raise is only the price.

### Craft board `net_unit`

Your `MarketCraftLogic.Decide` already sells every output (`units = recipe.count * n`). Do not change that function.

The pipeline board was the one that was wrong, and any Decades view that shows `crafts.top[].net_unit` from `datasets.market` or `MarketBoard.lua` was showing the wrong number for a recipe that makes more than one. The formula now matches yours:

```
n        = out_qty when out_qty > 0, else 1
net      = sale * (1 - 0.05) * n - reagent_cost
net_unit = net / n
roi      = net / reagent_cost
```

`sale` and `reagent_cost` are copper. Sale 100, cost 50, five outputs: net 425, net_unit 85. The old board said 45 and 9. A one-output recipe is unchanged.

Dataset `version` stays 1. If the desktop app writes `Features/MarketBoard.lua`, replace the whole file from `decades/MarketBoard.lua` on each sync. Do not put the board inside `DecadesGuildOps_Data/Data.lua`.

## What did not change

- This addon still never sends on your guild channel. Our own auctions go out as `O1` on our channel.
- Decades' price file, when the policy is accepted, still stays in the game. The dump, the guild channel, and the outbox do not carry its history, sell rate, or trend.
- A buy the server refuses stays off the session's try-list, so the next click takes the next listing. A buy that never reached the house is not put on that list.
- Your post rule for a freshly computed price is already the guild rule. Section 6 only closes the stale-box hole.
