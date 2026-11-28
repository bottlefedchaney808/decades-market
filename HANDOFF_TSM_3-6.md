# Handoff: TSM-derived improvements 3–6 for DecadesMarket

**Current tree: addon 2.13.0** at `addon/DecadesMarket/` in this repository. This note was written 2026-11-20 against **2.7.2** and is not the current addon. Addon snapshots are in `backups/game-*`.

Written 2026-11-20, against addon **2.7.2** (`addon/DecadesMarket/`, installed in the game folder, not released).
Items 1 and 2 of the same review shipped in 2.7.2; see the addon README, "Buyout answers and quote hold time (2.7.2)".

## Read this first

- **Source of the ideas.** `TradeSkillMaster.zip` (TSM v4.15.9) in this folder. Its toc lists interface `16001`,
  the Forever client we target, and its `IsForever()` branches use the same modern `C_AuctionHouse` path we use.
  That makes it better evidence for this client than the Auctionator 346 code we used before.
- **License.** TSM is "all rights reserved, no derivative works". Take facts about how the game behaves (events,
  argument orders, limits) and design ideas. **Copy no code** and do not paraphrase it line by line. Write ours in the
  addon's own style.
- **Order.** Before starting, ask the user how the 2.7.2 live test went: `/dm posttrace`, the rows `buy answer`,
  `buy refused` and `buy hold`. If no buyout answer arrived, fix that first.
- **Release rule.** Nothing goes to GitHub until the user has tested it in the game and likes it.
- **House rules of this addon.** Plain Lua 5.1, no libs, no XML. Every API call is existence-checked and wrapped in
  `pcall`, and every event goes through `ns.RegisterEvent`, which survives event names the client does not know.
  Nothing is sent to the house without a click, except the existing automatic owned-auctions and Buy-panel searches.
  Never send a second request while one of ours is waiting (see `I.BuyBusy`, `I.SellBusy`, `ClientPostPending`,
  `Scan.IsRunning`, and the `Gate()` functions). Secret values: this client has `issecretvalue`; never compare or
  print one. `Secret()` and `SameText()` in `ToolsBuy.lua` show the pattern.
- **Tests.** `node tools/addon_test/run.js` with `DM_NODE_MODULES` pointing at a folder literally named
  `node_modules` that holds fengari and luaparse. Copy one from an older Claude scratchpad, as described in
  memory `addon-test-runner-setup`. Use `--only=tools` (about 5s) while working and run the full suite (about 4 min) before
  installing. The fake auction house lives in the buy step of `tools/addon_test/tools_steps.lua`. Client globals
  (error strings, Enums) go in `tools/addon_test/wowstub.lua`. A test that assigns a new global fails the
  "no stray globals" check.
- **Install pattern.** Bump `ns.VERSION` (Core.lua), the toc `## Version` and the README title. Copy the installed
  folder `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\DecadesMarket` to
  `backups/game-YYYYMMDD-<old version>`. Copy `addon/DecadesMarket/*.lua *.toc *.md` over it, then
  `diff -rq` the two.

Suggested order: **5, 6, 4, 3**. 5 and 6 are small. 4 changes how stuck-house reports read. 3 is a new feature and the largest.

---

## 3. Mail ledger: what actually sold, bought, expired, was cancelled

**Why.** The addon reads no mail. The post log (`DecadesMarketDB.tools.postLog`) records every post with the smart
price, but whether it sold, and for how much, is only inferred from owned-auction status. Auction mail is the ground
truth. With it the smart price can be checked against outcomes, the Buy panel's "check your mailbox" can be resolved,
and expiries (lost deposits) can be counted.

**Facts from TSM** (`LibTSMWoW/Source/API/Inbox.lua`, `LibTSMService/Source/Ledger/Mail.lua`):

- `GetInboxInvoiceInfo(i)` returns `invoiceType, itemName, playerName, bid, buyout, deposit, consignment, moneyDelay,
  etaHour, etaMin, count`. `invoiceType` values:
  - `"seller"`: a sale. Net money = `bid - consignment` (consignment is the AH cut). Unit = that net / `count`.
    `playerName` is the buyer. It can be `nil` for several buyers (`AUCTION_HOUSE_MAIL_MULTIPLE_BUYERS`) or `""` while
    the name is still loading; TSM retries a few times, then records `"?"`.
  - `"seller_temp_invoice"`: a sale whose money has not arrived yet. TSM does not record it; skip it.
  - `"buyer"`: a purchase. `bid` is the total paid. The item is the attachment: `GetInboxItemLink(i, 1)`, and the
    quantity is the attachment's count.
- Otherwise the mail type comes from `GetInboxHeaderInfo(i)` (sender, money, COD, item count, subject, daysLeft, ...)
  and the subject:
  - cancelled: subject contains `AUCTION_REMOVED_MAIL_SUBJECT` with `%s` removed. It is a cancelled bid instead when
    the mail carries money.
  - expired: subject contains `AUCTION_EXPIRED_MAIL_SUBJECT` with `%s` removed.
  - outbid: `AUCTION_OUTBID_MAIL_SUBJECT`, with `%s` becoming `(.+)`.
  - Match with `string.find(subject, text, 1, true)` (plain), not as a pattern.
- When it happened: `now + (daysLeft - 30) * 86400`. Auction mail lives 30 days.
- A sale invoice carries only the item **name**. TSM maps it back with its name cache, then a "sale hint" (the
  name, quantity and price of a recent post). Ours: match the name against our own `postLog` / `ledger` rows first
  (same name, quantity, unit price within a copper or two), then the name index the 2.7.0 search uses
  (`I.ParseItem` / `I.SayMatches` in Tools*.lua). Keep the row with `id = nil` if nothing matches. Do not drop it.
- TSM records mail at the moment it is looted by **replacing** the globals `TakeInboxItem`, `TakeInboxMoney` and
  `AutoLootMailItem`. **Do not do that.** Replacing a Blizzard global taints it. Use one of these instead:
  - (a) Read every auction mail on `MAIL_INBOX_UPDATE` while the mailbox is open, and de-duplicate. Recommended:
    nothing to hook, and it works when the player opens mail with another addon.
  - (b) `hooksecurefunc` on those three, as a post-hook, reading the mail index the call was given. Riskier: the
    mail may already be changing.

**Design (recommended).**

- New file `Mail.lua`, listed in the toc after `Ledger.lua`. Namespace `ns.Mail`.
- Events: `MAIL_SHOW`, `MAIL_INBOX_UPDATE`, `MAIL_CLOSED`. On an update, wait about 0.3s (updates come in bursts),
  then walk `GetInboxNumItems()`.
- Store per realm in `DecadesMarketDB.mail[realm] = { rows = {...}, seen = { [key] = true } }`. One row is
  `{ k = "sale"|"buy"|"expire"|"cancel", t, id, nm, q, u (net unit copper), who }`. Cap it around 2000 rows and
  trim the oldest. A large SavedVariables file is the risk TSM warns about.
- De-duplication key: `k|nm|q|total|who|floor(t/600)`. Also check the neighbouring 10-minute bucket, because daysLeft
  is a float and `t` wobbles by seconds. A mail read again on the next visit must not count twice.
- Link it up:
  - Sale rows: mark the matching `postLog` row `sold = { t, u }`. The ledger page (My auctions, "Last time" on the
    Post page) can then say "sold for X", not just "sold".
  - Buy rows: when the Buy panel has a line flagged `unknown` ("check your mailbox") and a buy mail for that item and
    quantity arrives after the purchase time, clear the flag and count it as bought.
  - Expire rows: count expiries per item. That feeds the posting advisor's quantity and duration advice, and counts
    lost deposits.
- The dump (`Dump.lua`, spec in `DUMP_SPEC.md`) should carry the mail rows so the Python pipeline can score the smart
  price. Add a section and update DUMP_SPEC. `tools/ingest_wow.py` already tolerates unknown top-level keys (the pipeline check reports them as "extra
top-level keys"). Teach it to store the new section if the pipeline is meant to score the smart price.
- `/dm mail` prints the last 15 rows. That is how the user verifies it live.

**Tests.** Stub `GetInboxNumItems`, `GetInboxHeaderInfo`, `GetInboxInvoiceInfo`, `GetInboxItemLink` and the three
`AUCTION_*_MAIL_SUBJECT` globals in `wowstub.lua`. Cases to cover:
- a sale with the buyer name `""` at first and filled in later
- multiple buyers (nil name)
- a temp invoice, which is skipped
- a buy that clears an `unknown` Buy line
- the same inbox read twice, which records nothing new
- an expired and a cancelled mail
- a sale whose name matches nothing we posted, which is kept with `id = nil`

**Not proven on this client.** That `GetInboxInvoiceInfo` returns these fields in this order on Forever. TSM's code
for this is shared by Retail and Forever, which is good evidence, but log the raw values in a trace row the first
time (`/dm mail raw`).

---

## 4. Watch every auction-house request, ours or not

**Why.** The 2.7.0 watchdog (`ToolsPost.lua`, `STUCK_SECONDS = 15`, `MarkStuck`) names the stuck request from
`I.NoteRequest`. Anything else it calls "a request from the game's own frame or another addon". TSM hooks every
`C_AuctionHouse` request with `hooksecurefunc`, so it always knows what was sent and by whom. It also refuses to send
while any request, from anyone, is pending (`AuctionHouseWrapper.lua`: `APIWrapper`, states `PENDING_REQUESTED` /
`PENDING_HOOKED`, `CheckAllIdle()`; it finds the calling addon by matching `AddOns\\([^\\]+)\\` in `debugstack`).

**Design.**

- New file `AHWatch.lua`, loaded early (after `Core.lua`). Call `hooksecurefunc(C_AuctionHouse, name, fn)` for:
  `SendBrowseQuery`, `SendSearchQuery`, `SendSellSearchQuery`, `RequestMoreBrowseResults`,
  `RequestMoreCommoditySearchResults`, `RequestMoreItemSearchResults`, `ReplicateItems`, `QueryOwnedAuctions`,
  `QueryBids`, `PostItem`, `PostCommodity`, `CancelAuction`, `PlaceBid`, `StartCommoditiesPurchase`,
  `ConfirmCommoditiesPurchase`, `CancelCommoditiesPurchase`.
  Guard each: skip a name the table lacks. `hooksecurefunc` on a missing key raises.
- In each hook record `{ g = GetTime(), api = name, who = AddonFromStack() }`. `AddonFromStack`:
  `pcall(debugstack, 3)`, then match `AddOns[\\/]([^\\/]+)[\\/]`. "DecadesMarket" means us; no addon path means the
  Blizzard UI.
- Keep one "outstanding" request: the last hooked call not yet followed by
  `AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED` or that API's own answer event (the 2.7.2 header of
  `ToolsBuy.lua` and TSM's `API_EVENT_INFO` table list them). Expose
  `I.ForeignPending()`, which returns `{ api, who, age }` or nil.
- Use it in three places:
  1. `MarkStuck` / `SayStuck` name the API and the addon ("Auctionator's PostItem got no reply").
  2. The gates (`Gate()` in ToolsBuy, the post check in ToolsPost, `TryOwnedQuery` in ToolsSell, the seller lookup,
     the scan start) refuse with a new reason key `foreign` ("Another addon (X) is waiting on the auction house")
     while a foreign request is under 5s old. Add `foreign` to the reasons table in `Tools.lua` and to the relevant
     `Why(...)` lists, or `reasons_ok` in the tests fails.
  3. A `/dm ahwatch` that prints the last 20 hooked calls, a cheap diagnostic for the user.
- Hooked calls from our own code are expected. Do not double-count them with `I.NoteRequest`; it can become a thin
  wrapper.

**Careful.** `hooksecurefunc` runs after the call returns. It cannot block a foreign call, only notice it. Do not
replace `C_AuctionHouse` functions.

**Tests.** The harness's `C_AuctionHouse` is a plain table. `wowstub.lua:150` has a `hooksecurefunc` stub, and it
raises on a missing function, as the client does. There is no `debugstack` stub: add one that returns a test-set
string. Cover: a foreign `PostItem` (fake the stack text) makes the Buy gate say
`foreign` and the watchdog name it, and our own calls never trip `foreign`.

---

## 5. Search budget, shorter search timeout, database-error retry

**Facts from TSM** (`AuctionHouseWrapper.lua`):

- `SEARCH_QUERY_THROTTLE_MAX = 100` within `SEARCH_QUERY_THROTTLE_INTERVAL = 60` seconds. That counts
  `SendSearchQuery` plus `SendSellSearchQuery`, hooked, so other addons' calls count too. Over the budget, TSM
  waits until the oldest call is 60s old.
- `API_TIMEOUT = 5` seconds for every request except a full scan (`GET_ALL_TIMEOUT = 30`). TSM uses it to free
  its own state machine, not to declare the house stuck.
- An `ERR_AUCTION_DATABASE_ERROR` error line during `SendSearchQuery`, `SendSellSearchQuery` or
  `RequestMoreBrowseResults` is **not** a failure. TSM extends that request's timeout by 1 second and keeps
  waiting.

**Design.**

- Keep a ring of search times in `AHWatch.lua` (from item 4's hooks, so foreign searches count). Without item 4, record
  our own calls at `ToolsBuy.lua` Search (`pcall(A.SendSearchQuery, ...)`) and `ToolsSellers.lua` (same call).
  Expose `I.SearchBudget()`, which returns how many are left and the seconds until the next slot frees up.
- When none are left, the Buy panel's search and the seller lookup refuse with a reason key `searchlimit` ("Searched 100
  times in a minute; next search in Ns"). The automatic Buy-panel search (`Auto()`) waits silently. This matters
  for Sniper "Buy all" (up to 40 lines) and Shopping lists.
- Timeouts: `K.BUY_SEARCH_TIMEOUT` 15 → 5, `K.SELLER_TIMEOUT` 20 → 5, plus 1s for each database-error line seen while
  the search waits (`UI_ERROR_MESSAGE` with `ERR_AUCTION_DATABASE_ERROR`; compare with `SameText`). A late answer
  after we give up is already ignored (the `flight` is gone), so this is safe.
- **Leave alone:** `STUCK_SECONDS = 15` (that is "tell the player to log out", a different job; a 5s false alarm would
  be bad), `BUY_QUOTE_TIMEOUT` and `BUY_CONFIRM_TIMEOUT` (money is involved; the mailbox fallback depends on them),
  and the scan's `REQUEST_TIMEOUT = 120` (the probe saw about 25s on this server, far over TSM's 30).

**Tests.** 101 searches in 60s of fake time: the 101st is refused with `searchlimit` and allowed once the window moves.
A database-error line extends a waiting search. The timeout fires at 5s, not 15.

---

## 6. Keep My auctions current

**Already there (check before building):** `ToolsSell.lua` asks for owned auctions 0.5s after `AUCTION_HOUSE_SHOW`,
after `AUCTION_HOUSE_AUCTION_CREATED`, and after **any** `AUCTION_CANCELED` (`I.RequestOwned`, spaced by
`K.OWNED_QUERY_GAP`, retried while the house is busy). TSM does the same: on AH open, and on `AUCTION_CANCELED`
with a nonzero ID, which it reads as "one of your auctions sold". So most of item 6 exists.

**What is left:**

- **Sold, live.** `AUCTION_HOUSE_SHOW_NOTIFICATION` with `Enum.AuctionHouseNotification.AuctionSold` carries the
  item name (TSM `AuctionHouse.lua`, `HandleNotification`). Also `AuctionExpired` and `AuctionOutbid`. On
  AuctionSold: request owned auctions, and drop a one-line chat notice ("Sold: X") behind a Settings toggle,
  off by default. Item 3 later supplies the price.
- **The auction ID changes after a bid.** TSM sees `AUCTION_CANCELED(oldID)` followed in the **same frame** by
  `ITEM_SEARCH_RESULTS_UPDATED(itemKey, newID)` and maps old to new (`ItemSearchResultsUpdated` in
  `AuctionHouseWrapper.lua`). We only buy out, never bid, so this mostly does not reach us. Still, the Buy panel's
  `tried[auctionID]` and the live rows (`results[...]`, field `a`) are keyed by auction ID. If the live trace ever shows
  a buyout on an auction whose ID then reappears changed, apply the same mapping to `tried` and the rows. Otherwise
  skip this part and say so.
- During a Buy-panel buyout, `ToolsSell`'s `AUCTION_CANCELED` handler marks **all** pending cancels done when the
  event's ID is 0 (line ~307). 2.7.2 now treats `AUCTION_CANCELED` as a buyout answer, so check that a buyout and a
  cancel can never be in flight together. The gates say they cannot. Add a test that proves it.

**Tests.** The AuctionSold notification makes one owned request (spaced, not one per event in a burst) and prints
only when the toggle is on.

---

## When done

- README: one section per version, in the style of the existing ones (what changed, why, what is not proven).
- Memory: update `buy-answers-2-7-2-status` (or write a new status memory) with what was built and what still needs
  live proof.
- Tell the user exactly which `/dm` command or trace row proves each piece in the game.
