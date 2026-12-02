-- Tools.lua -- trading tools, core. Logic layer only: calculations, their saved state, slash
-- commands. The window pages are built on top of ns.Tools by someone else.
--
-- Files (toc order, after Ledger.lua and before Watch.lua):
--   Tools.lua         this file: thresholds, shared helpers, cache, saved state, help text, wiring
--   ToolsBook.lua     sniper list, reset finder
--   ToolsSell.lua     posting advisor, undercut check
--   ToolsPrice.lua    weekday pattern, smart price
--   ToolsPost.lua     posting and cancelling (the only places that post or cancel an auction)
--   ToolsFlips.lua    vendor-to-auction flips
--   ToolsNew.lua      the Enchanting page: gear listed under its disenchant yield
--   ToolsLists.lua    shopping lists
--   Recipes.lua       GENERATED recipe table (tools/gen_recipes_lua.py)
--   ToolsCraft.lua    recipe providers + craft profit
--   ToolsSellers.lua  seller view (on demand, one search request)
--   ToolsPortfolio.lua portfolio series + realised results
--   ToolsBuy.lua      the Buy panel's basket: live search, then buy (the only place that buys)
--
-- Conventions every public function follows:
--   * returns ONE plain table. r.ok == false means "could not evaluate": r.reason is a sentence
--     for the player and r.reasonKey one of ns.Tools.REASONS' keys. r.ok == true with an empty
--     r.rows means "evaluated, nothing qualifies"; r.note then says why.
--   * results are cached until PRICES_CHANGED / DUMP_DONE / LEDGER_CHANGED / SETTINGS_CHANGED /
--     TOOLS_RESET (ns.Tools.Invalidate()). Calling twice returns the same table.
--   * money is copper, prices are per unit, "net" means after the 5% auction-house cut.
--   * nothing here sends a request to the server except Tools.SellersLookup, Tools.PostNow,
--     Tools.CancelNow and Tools.BuyStep (one explicit call each, and only from a button click), and the
--     Buy panel's own look-up of the line it is on (a search, never a purchase).
local ADDON, ns = ...

local Tools = {}
ns.Tools = Tools

-- ---------------------------------------------------------------- thresholds
-- Every number below is a first guess to be tuned once real players use it. The reason for
-- each value is in the comment next to it.
local K = {
  AH_CUT = 0.95,               -- the auction house keeps 5% of a sale
  DEPOSIT_DURATION = 3,        -- fallback duration index when I.Durations is not loaded yet. Index 2 is 8h on this client (2h / 8h / 24h); index 3 is the longest auction on every known client. I.Deposit uses I.Durations()'s last entry at call time and only falls back to this.
  DEPOSIT_FALLBACK_PCT = 0.30, -- if the client cannot compute a deposit: 30% of the vendor sell price. It does not change with duration (assumption, unverified)

  -- sniper
  SNIPE_MIN_ROI = 0.25,        -- buy only when resale net of the cut is >= 25% above cost (about 24% under market): a 5% cut, deposit and a few days of waiting eat the rest
  SNIPE_MIN_PROFIT = 2000,     -- 20s total per row: below this the trip to the auction house is not worth it
  SNIPE_MIN_UNIT_PROFIT = 20,  -- 20c per unit: rows of copper dust are noise
  SNIPE_MIN_AUCTIONS = 5,      -- fewer listings than this and "market price" is one or two sellers' opinion (same idea as the 3-listing mover floor, stricter because money is spent)
  SNIPE_MIN_UNITS = 10,        -- ... and fewer units than this is the mover floor too
  SNIPE_VER_MIN_LISTINGS = 3, -- 2.7.0: one VERSION of a gear item ("... of the Boar") needs this many listings and units
                               -- of its own (the Sniper page can change it, 1-50); gear rarely lists 10 units of one version
  SNIPE_MIN_DAYS = 3,          -- recorded scan-days needed before a price is trusted (same as the trend rule)
  SNIPE_SPIKE_CAP = 1.5,       -- resale is never assumed above 1.5x the item's typical (median) day low: a spiking market price rarely holds
  SNIPE_MAX_SCAN_AGE_H = 12,   -- a book older than 12h has turned over too far to compare: past that, too many of the listings have been replaced. (The shortest auction on this client is 2h; this is a cap on how old a book may be, not an auction length.)
  SNIPE_SLOW_HOURS = 72,       -- flag resale estimates slower than 3 days
  SNIPE_LIST_MAX = 100,
  -- 2.10.0 Live Sniper: the auction house's browse list (every item's cheapest listing) read again and again
  LIVE_REST = 2,               -- seconds between the end of one sweep and the next: TSM rests 30s on this client; we rest less and stand aside for every other request
  LIVE_PAGE_TIMEOUT = 5,       -- seconds one browse page may take to answer (the trace shows about 0.1s)
  LIVE_MAX_PAGES = 100,        -- a sweep stops asking for more after this many pages
  LIVE_BACKOFF = 30,           -- seconds to wait after the house refused or ignored a browse request
  LIVE_CONFIRMS_PER_PASS = 4,  -- confirm searches one sweep may send (each costs one of the 100 searches a minute)
  LIVE_SEARCH_RESERVE = 20,    -- ... and never while fewer than this many searches are left this minute (the Buy panel needs them)
  LIVE_HITS_MAX = 40,          -- live rows kept
  LIVE_FLASH = 4,              -- seconds a new live row stays highlighted
  LIVE_IDLE_RECHECK = 0.5,     -- seconds between checks while something else holds the auction house

  -- posting
  UNDERCUT_PCT = 0.01,         -- undercut by 1% (at least 1c), the convention on this market
  POST_MARKET_STEPS = { 1.10, 1.25 }, -- the patient options sit 10% and 25% above the market price
  POST_BAIT_RATIO = 0.75,      -- a cheapest listing under 75% of the market price is treated as bait
  POST_THIN_AUCTIONS = 5,      -- fewer listings: the market price is weak evidence
  POST_HOURS_SCALE = 48,       -- recommendation score = net / (1 + hours / 48): capital tied up for two days costs half the gain
  POST_UNKNOWN_HOURS = 168,    -- an option with no sell-time estimate is scored as a week
  POST_LIST_MAX = 60,

  -- smart price (ToolsPrice.lua). The smart price is an anchor read off the order book, moved by a few
  -- small, named adjustments, then snapped back onto the book. Every adjustment is capped so no single
  -- signal can move the price far, and each one is shown to the player with its size.
  SMART_MAX_UP = 0.10,         -- all adjustments together never lift the anchor more than 10% ...
  SMART_MAX_DOWN = 0.04,       -- ... or drop it more than 4% (dumping far under the book only feeds the next undercutter)
  SMART_DRIFT_SHARE = 0.5,     -- price in half of the move the recent rate would make while the auction waits
  SMART_DRIFT_CAP = 0.06,      -- ... and never more than 6% either way
  SMART_SPIKE_CAP = 0.02,      -- a spiking price is chased by at most 2%: spikes usually give some back
  SMART_TREND_STEP = 0.01,     -- with a trend but no momentum yet (3 recorded days): 1% per strength step
  SMART_RANGE_LOW_UP = 0.02,   -- in the lowest fifth of its 14-day range and not falling: ask 2% more
  SMART_RANGE_HIGH_DOWN = 0.01,-- in the top fifth and not rising: give 1% to sell while it is expensive
  SMART_SUPPLY = 0.015,        -- listed quantity down / up 15% or more over the recent days: +-1.5%
  SMART_SUPPLY_MOVE = 15,      -- percent
  SMART_WEEKDAY_SHARE = 0.5,   -- price in half of the gap to a stronger weekday the auction will live into
  SMART_WEEKDAY_CAP = 0.03,
  SMART_SNAP = 0.03,           -- a price level up to 3% above the target is worth sitting just under (same queue, more gold)
  SMART_TARGET_SHARE = 0.5,    -- with sell-through evidence: sit where buyers get to you in half of the longest auction
  SMART_ANCHOR_MAX = 1.25,     -- the anchor is never more than 25% above the market price
  SMART_HOLD_RATE = 3,         -- percent a day: a climb this fast (and not fading) is worth pointing out before you sell
  SMART_HOLD_WEEKDAY = 0.04,   -- a weekday within 3 days that usually runs 4% above today's is worth pointing out
  SMART_QTY_SLACK = 1.5,       -- suggest posting less only when you hold over 1.5x what the market takes in one auction
  SEASON_WINDOW_DAYS = 35,     -- weekday pattern: the last 35 days, five 7-day blocks. Grades stay 2 weeks low, 3 fair, 4 good.
  SEASON_MIN_ITEM_DAYS = 6,    -- an item needs this many recorded days in the window to count
  SEASON_MIN_ITEMS = 20,       -- a date needs this many items to count
  SEASON_MIN_BLOCK_DAYS = 4,   -- a week needs this many recorded dates to count
  SEASON_MAX_ITEMS = 2500,     -- stop sampling after this many items (the pattern is market-wide; more adds nothing)
  SEASON_FLAT = 0.01,          -- best and worst weekday under 1% apart: no pattern worth acting on

  -- posting (ToolsPost.lua)
  ITEM_MIN_BUYOUT = 100,       -- 2.7.0: a single (non-commodity) item is never posted under 1s. On this server none is listed
                               -- under 1s (1 of 6,469 item books ever showed one; 80 pile up at exactly 1s), and a post of
                               -- Belamoore's Research Journal at 98c got no reply at all and locked the house until logout
  POST_CONFIRM_LOW = 0.5,      -- a price under half the market price asks for a second click (a typing slip costs real gold)
  POST_LOG_MAX = 300,
  CANCEL_LOG_MAX = 100,        -- cancels made from My auctions (ToolsPost.lua)
  OWNED_QUERY_GAP = 3,         -- seconds between two requests for your own auctions (ToolsSell.lua)
  OWNED_QUERY_TRIES = 30,      -- a request waiting on a scan or the throttle gives up after this many looks
  OWNED_MAX_AGE = 20,          -- the My auctions page asks again when its list is older than this (seconds)
  CANCEL_PENDING_SECONDS = 10, -- a cancelled row stays hidden this long waiting for the house to confirm it

  -- vendor flips (ToolsFlips.lua)
  FLIP_MIN_UNIT_PROFIT = 5,    -- 5c per unit after the cut
  FLIP_MIN_ROI = 0.15,         -- 15% on the vendor's price: the deposit and an undercut or two eat less than that
  FLIP_MAX_MULT = 50,          -- an auction price over 50x the vendor's with under 3 listings is one hopeful seller, not a market
  FLIP_THIN_AUCTIONS = 3,
  FLIP_LIST_MAX = 150,

  -- crafting flips: craft it, sell it to a vendor (ToolsCraft.lua)
  CFLIP_MIN_PROFIT = 1,        -- copper per craft: a vendor always pays, so any real margin counts
  CFLIP_MAX_CRAFTS = 2000,     -- stop counting profitable crafts here (materials a merchant sells never run out)
  CFLIP_LIST_MAX = 300,

  -- undercut
  UNDERCUT_MIN_PCT = 0,      -- any strictly cheaper listing by someone else counts; the window may filter
  UNDERCUT_ALERT_MAX_AGE_H = 6,-- do not chat-alert from a scan older than this

  -- reset finder (modes change the filter and the assumed re-list price, never what is computed)
  RESET_MODES = {
    conservative = { relistFactor = 0.90, histCap = 1.10, minDays = 4, minGrade = 2, maxUnits = 300, minRoi = 0.30,
                     minExpected = 1, maxPoints = 3, noEvidenceSold = 0.25, needExpected = true },
    standard     = { relistFactor = 0.97, histCap = 1.25, minDays = 3, minGrade = 1, maxUnits = 600, minRoi = 0.15,
                     minExpected = 1, maxPoints = 5, noEvidenceSold = 0.50, needExpected = true },
    aggressive   = { relistFactor = 1.00, histCap = nil,  minDays = 0, minGrade = 0, maxUnits = 1500, minRoi = 0.05,
                     minExpected = nil, maxPoints = 99, noEvidenceSold = 0.70, needExpected = false },
  },
  RESET_SANITY_MIN_UNITS = 2,   -- clearing a single unit is not a reset
  RESET_SANITY_MAX_MULT = 50,   -- a re-list price over 50x what you pay is an outlier listing (a 10,000g bait), not a market
  RESET_SANITY_MIN_PROFIT = 500,-- full-success profit under 5s is not worth a thought
  RESET_MAX_LEVELS = 8,         -- evaluate clearing up to the first 8 exact levels (the exact part of the ladder)
  RESET_MARKET_FRACTION = 0.15, -- the re-list price is the market price (cheapest 15% of quantity) of what is left
  RESET_UNDERCUT_SHARE = 0.10,  -- once new supply equal to 10% of the remaining book has appeared, assume someone undercuts the new floor
  RESET_DEFAULT_SUPPLY_PER_DAY = 0.25, -- with no history of supply: assume a quarter of the remaining book arrives per day
  RESET_FALLBACK_HOURS = 72,    -- beyond this a re-list is not a plan
  RESET_LIST_MAX = 60,
  RESET_RANK_MARKUP = 3,        -- ranking only: a re-list up to 3x the highest price you clear is ordinary; beyond that the row is ranked down in proportion
  RESET_RANK_UNITS = 100,       -- ranking only: clearing more than 100 units is ranked down in proportion (a real thin book is bought out in tens)
  RESET_RANK_WEIGHT = { good = 1.0, fair = 0.8, low = 0.4, none = 0.15 }, -- ranking only: how much of the expected profit counts, by sell-through grade

  -- shopping lists
  LIST_MAX_ITEMS = 60,

  -- seller view
  SELLER_KEEP = 40,             -- remembered item lookups per realm
  SELLER_ROWS_KEEP = 60,
  SELLER_MIN_GAP = 5,           -- seconds between two lookups, on top of the throttle check
  SELLER_TIMEOUT = 5,           -- seconds to wait for the server's answer (2.9.0: was 20; TSM waits 5 on this client, searches here answer in 0.1s),
                                -- counted from the last answer part, plus SEARCH_DB_ERROR_EXTEND per database-error line
  SELLER_MAX_MORE = 2,          -- extra "more results" requests when the first answer is not complete
  SELLER_CONCENTRATED = 0.50,   -- one seller holding half the book is "concentrated"
  SELLER_CHEAP_FRACTION = 0.15, -- the cheap end is the cheapest 15% of units (the market price definition)
  SELLER_FRESH_H = 24,

  -- craft
  CRAFT_MIN_PROFIT = 1000,      -- 10s per craft
  CRAFT_MIN_ROI = 0.10,
  CRAFT_MIN_AUCTIONS = 3,       -- sale book thinner than this is flagged and never "profitable now"
  CRAFT_LIST_MAX = 100,
  OBSERVED_RECIPES_MAX = 800,

  -- buying (ToolsBuy.lua)
  BUY_CAP_SLACK = 0.05,         -- a craft material's cap sits 5% over the dearest scanned listing the plan reaches: small moves still buy, a jump does not
  BUY_PACKS_MAX = 999,          -- packs (crafts' worth of materials) one basket can plan
  BUY_LINES_MAX = 40,           -- lines in one basket
  BUY_ROWS_MAX = 200,           -- live rows read from one search answer
  BUY_RESULTS_FRESH = 90,       -- seconds a live search stays good enough to buy from; older, the button searches again
  BUY_SEARCH_TIMEOUT = 5,       -- seconds to wait for a search answer (2.9.0: was 15), counted like SELLER_TIMEOUT
  BUY_QUOTE_TIMEOUT = 15,       -- seconds to wait for the house to quote a commodity price
  BUY_QUOTE_KEEP = 30,          -- seconds a quoted price waits for the Confirm click before it is let go (CancelCommoditiesPurchase), when the house does not say (GetQuoteDurationRemaining)
  BUY_QUOTE_MARGIN = 1,         -- 2.7.2: a held price is let go this many seconds before the house says it lapses
  BUY_QUOTE_KEEP_MAX = 60,      -- 2.7.2: never hold a price longer than this, whatever the house says
  BUY_QUOTE_DRIFT = 0.02,       -- a quoted total more than 2% over what the live search showed is flagged on Confirm (held, not let go); a Buy all budget is the search's total plus this
  BUY_CONFIRM_GUARD = 0.6,      -- seconds after a quote arrives or changes before Confirm takes a click (a double-click on Buy must not confirm it)
  BUY_ERROR_GRACE = 2,          -- seconds an error line waits for the gold to leave before a buyout counts as refused
  BUY_CONFIRM_TIMEOUT = 20,     -- seconds to wait for a purchase to be reported; after that the line says "no answer, check the mailbox"
  BUY_MAX_MORE = 3,             -- extra "more results" requests when an incomplete answer may hide listings under the cap
  BUY_AUTO_DELAY = 0.4,         -- seconds before the panel looks up the next line by itself (a search, never a purchase)
  BUY_LOG_MAX = 300,
  -- 2.9.0 every auction-house request (AHWatch.lua; the limits are TradeSkillMaster 4.15.9's on this client)
  AHWATCH_KEEP = 50,            -- hooked calls remembered for /dm ahwatch
  FOREIGN_WAIT = 5,             -- seconds another addon's (or the game frame's) unanswered request holds our gates
  SEARCH_MAX = 100,             -- searches (anyone's) ...
  SEARCH_WINDOW = 60,           -- ... in this many seconds; past that we wait for the oldest to age out
  SEARCH_DB_ERROR_EXTEND = 1,   -- a database-error line while a search waits is not a failure: wait this much longer
  NOTICE_GAP = 1,               -- seconds a burst of "sold" notifications is gathered into one owned-auctions request
  -- 2.8.0 farming (ToolsFarm.lua; the sources and rates are Polestar's)
  FARM_MIN_PRICE = 20,          -- copper: priced items under this are not worth reading sources for
  FARM_CANDIDATES = 1500,       -- at most this many items with a drop or gathering source are ranked (dearest first)
  FARM_BUDGET_MS = 3,           -- CPU per frame for reading sources in the background (2.8.1: was 6; slower to fill, lighter on a slow PC)
  FARM_IDLE = 3,                -- seconds after the page was last painted before the background read pauses
  FARM_RECHECK = 1800,          -- seconds an item's sources stay read (your level changing reads them again)
  FARM_LIST_MAX = 300,

  -- portfolio
  PORTFOLIO_GAP = 3600,         -- one point per hour at most, same cadence as the existing snapshots
  PORTFOLIO_CAP = 200,
  BAG_TTL = 30,                 -- seconds a bag read may be reused
}
Tools.K = K

-- ---------------------------------------------------------------- reasons (data, shared with HELP)
Tools.REASONS = {
  noscan   = "Needs a scan: open the auction house and run /dm scan.",
  nobook   = "No order book for this item. Its price comes from Auctionator or it was never scanned here; scan the auction house.",
  stale    = "The last scan is too old to act on; scan again.",
  history  = "Needs more scan-days of history for this item.",
  twodays  = "Needs two scan-days.",
  ahclosed = "The auction house must be open.",
  scanning = "A scan is running; try again when it finishes.",
  throttled= "The auction house is busy with another request; try again in a few seconds.",
  noapi    = "This client does not offer the auction search calls this needs.",
  noowned  = "Your auctions are not known yet. Open the auction house so they are read.",
  nobags   = "Nothing in your bags has scanned prices.",
  norecipes= "No recipe data is available (no recipe provider registered).",
  nolist   = "No such list.",
  noitem   = "Unknown item (use an item link or id).",
  nodb     = "Saved variables are not ready yet.",
  nowatch  = "The watchlist is not available.",
  pending  = "A seller lookup is already waiting for the auction house.",
  nodata   = "No remembered lookup for this item. Open the auction house and press the seller lookup button.",
  nosources = "The disenchant tables are not installed. They ship with Decades GuildOps' source data, which the Enchanting page reads when that data is present.",
  bound    = "This item is soulbound: it cannot be posted on the auction house.",
  nocandidate = "This item has no reset candidate in the current view.",
  nobagitem = "That item is not in your bags, or every unit of it is soulbound.",
  cantsell = "The auction house does not accept this item.",
  nomoney  = "You do not carry enough gold for the deposit.",
  badprice = "Enter a unit price like 12g 50s.",
  stuck = "The auction house stopped answering a request and the game now holds every auction-house request. Log out to the character screen and back in (a /reload does not clear it). /dm posttrace shows what was sent.",
  itemfloor = "Single items cannot be listed under 1s here: the server ignores such a post and the auction house then refuses everything until you log out. Post at 1s or more, or sell it to a vendor.",
  badqty   = "The quantity must be between 1 and what you can post.",
  confirm  = "Click Post again to confirm.",
  posterror= "The auction house refused the post.",
  notready = "The game has not finished loading this item's details; try again in a moment.",
  posting  = "Your last post is still going through the auction house. Wait for it to finish; if it is stuck, press Release, and if the house stays busy, /reload.",
  noauction= "That auction is not one of yours, or it is no longer listed.",
  notloaded= "The auction house has not handed over your auctions yet, so it would refuse the cancel. They have been asked for; try again in a few seconds.",
  sold     = "That auction has already sold.",
  cancelerror = "The auction house refused the cancel.",
  novendor = "No vendor prices are known yet. They are recorded whenever you open a merchant window.",
  buying   = "A purchase is waiting on the auction house. Finish it (or press Cancel) in the Buy panel first.",
  nobasket = "Nothing to buy yet: press Buy on a row, or Alt-click any item in a list.",
  nocap    = "This line has no price cap: type the highest unit price you will pay.",
  nogold   = "You do not carry enough gold for this purchase.",
  buyerror = "The auction house refused the purchase.",
  noall    = "Every unit this line needs is already at or under its cap, or none are listed.",
  quotechanged = "The price on the button just arrived or changed. Read it, then click Confirm again.",
  foreign  = "Another request is waiting on the auction house (another addon's, the game's own auction-house frame's, or Live Sniper's sweep); try again in a moment.",
  liveoff  = "Live Sniper is off.",
  nobrowse = "This client has no auction-house browse request, so Live Sniper cannot run.",
  searchlimit = "The auction house allows about 100 searches a minute and that many were sent; wait for the next slot.",
  cancelling = "A cancel is still going through the auction house; try again in a few seconds.",
  nopolestar = "Farming guides come from the Polestar addon, which is not installed or not loaded.",
  farmoff  = "Polestar's Lookup is turned off (Polestar options > Discovery > Lookup); it builds the farming guides.",
  nocodex  = "Polestar's item data (the Polestar_Codex addon) is missing or disabled.",
  nofarm   = "Polestar knows no place to get this item that it can guide you to.",
  farmtabs = "Polestar's guide tabs are full. Close one in Polestar and click again.",
  farmerror = "Polestar could not build a guide for this item.",
  perfrunning = "A perf run is already going: /dm perf stop ends it.",
  perfidle = "No perf run is going: /dm perf start [label] starts one.",
}

-- ---------------------------------------------------------------- help text for the window
-- Short title, plain explanation (what it does, what it costs or risks) and the "unavailable"
-- strings for the control's tooltip. Attach as given; do not reword. Keys of `unavailable`
-- are Tools.REASONS keys.
local R = Tools.REASONS
local function Why(...)
  local t = {}
  for _, k in ipairs({ ... }) do t[k] = R[k] end
  return t
end
Tools.HELP = {
  enchanting = {
    title = "Enchanting",
    text = "Lists armor and weapons whose current listing is cheaper than the expected sale of what a disenchant yields. The yield comes from the disenchant bands already installed with Decades GuildOps: quality, item level, and weapon or armor. "
      .. "Each material is priced at its current listing, and the house keeps 5% of that sale. A profession tool is not listed. Buy, post and cancel are unchanged.",
    unavailable = Why("nosources", "noscan", "stale"),
    actions = {
      sort_gain = { title = "Sort: gain", text = "The gap between the listing and the expected sale of the materials, after the house's 5%, biggest first. This is the default." },
      sort_roi = { title = "Sort: return", text = "That gap divided by the listing, highest first. Favours a cheap piece over a large one with a smaller return." },
      sort_level = { title = "Sort: item level", text = "Highest item level first. An item whose level the client has not loaded yet is left off the list until it is known." },
    },
    columns = {
      buy = { title = "Buy", text = "The current listing, which is what you would pay for one." },
      into = { title = "Into", text = "The expected sale of the materials a disenchant yields, after the house keeps 5%. A tilde means the band is inferred." },
      gain = { title = "Gain", text = "Into minus the listing. A row is here because this is above zero." },
      ["return"] = { title = "Return", text = "Gain divided by the listing." },
      ilvl = { title = "Item level", text = "The item level the client reports. It picks which disenchant band applies." },
      dust = { title = "Dust", text = "The material a disenchant is most likely to produce. The value in Into counts every material, not only this one." },
    },
  },
  sniper = {
    title = "Sniper list",
    text = "Lists auction-house listings priced well below the item's market price (the price covering the cheapest 15% of listed quantity, never the single cheapest listing). "
      .. "Shows how many units are available under the threshold, what they cost, the expected resale after the 5% auction-house cut, and how fast the item has been selling. "
      .. "It only reads your last scan and sends nothing to the server. Prices can have changed since the scan, and thin or short-history items are left out.",
    unavailable = Why("noscan", "stale"),
    actions = {
      minroi = { title = "Minimum return", text = "Only listings whose resale (after the 5% cut) beats what you pay by at least this percentage are shown. Raising it shows fewer, safer deals; lowering it shows thinner margins that a small price move or a few days of waiting can erase." },
      minprofit = { title = "Minimum profit", text = "Hides rows whose total profit (all units you would buy in that row) is below this amount. Small rows are rarely worth the trip to the auction house. Accepts amounts like 20s or 1g 50s." },
      spend = { title = "Spend cap per item", text = "Limits what one row may cost: the list buys the cheapest units first and stops when the cap is reached. Leave empty for no cap. It does not limit the total of the whole list; the footer shows that total." },
      vermin = { title = "Gear versions: minimum listings", text = "Weapons and armour that come in versions (\"Cruelian Ring of the Boar\", \"... of the Hawk\") are judged one version at a time, on that version's own listings. A version is only trusted when it has at least this many listings and units on the auction house (other items need 5 listings and 10 units). Lower shows more gear deals, priced on fewer sellers; higher shows fewer, safer ones. Every version still needs 3 scan-days of its own prices." },
      defaults = { title = "Back to defaults", text = "Puts the minimum return, minimum profit, spend cap and gear-version minimum back to the addon's defaults (25%, 20s, no cap, 3). Nothing is bought or sent." },
      live = { title = "Live Sniper", text = "While the auction house is open, reads its browse list (every item's cheapest listing) again and again, a few seconds a sweep, and judges each price with the same rules as this list. "
        .. "An item that drops under its 'buy up to' price gets one search to see exactly how many units are that cheap; it then appears at the top marked LIVE, with a sound. "
        .. "It starts a full scan by itself whenever the 15 minute limit allows, which keeps the market prices fresh (the game pauses for a moment while a scan is read). "
        .. "It stands aside while a scan, a post, a cancel, a purchase or another addon's request is going, and while the Buy panel has something to buy. It never buys: Buy still goes through the Buy panel. "
        .. "Gear that comes in versions (\"... of the Boar\") is left to the scan, because the browse list does not tell the versions apart. Turn it off, or close the auction house, to stop it.",
        unavailable = Why("ahclosed", "nobrowse") },
    },
    columns = {
      units = { title = "Units", text = "How many units to buy from the scanned listings, cheapest first, up to the 'buy up to' price." },
      maxbuy = { title = "Buy up to", text = "The highest unit price worth paying: above it the resale no longer leaves the minimum return. Do not pay more than this per unit." },
      cost = { title = "Cost", text = "What the units cost at the scanned prices. Prices may have changed since the scan." },
      profit = { title = "Profit", text = "Resale after the 5% auction-house cut, minus the cost, for all units in the row. Deposits for re-listing and time are not included." },
      roi = { title = "Return", text = "Profit divided by cost. A 25% return means 25 copper gained per 100 copper spent, if the resale price holds." },
      basis = { title = "Resale basis", text = "AH: resale is the market price on the auction house (never the single cheapest listing). VENDOR: a vendor pays more than the auction house would net, so sell it to a vendor." },
      sells = { title = "Volume", text = "Units a day. From how the order book changed between your scans, or from Decades' price file when your scans have not measured a sale yet. A dash means neither has a figure, so the profit is on paper only." },
      flags = { title = "Flags", text = "CAPPED: the market price looks spiked, so resale is assumed no higher than 1.5 times the item's typical price. MORE: some units sit in a premium price bucket, so more may be available under your price than shown. SLOW: the sell estimate is longer than 3 days. LIVE: Live Sniper saw this listing on the auction house just now (the time says how long ago); its units and cost come from a live search, not the scan." },
    },
  },
  post = {
    title = "Posting advisor",
    text = "For an item you hold, offers prices from quick (just under the cheapest listing) to patient (above the market price), with the units queued ahead of you, an estimated time to sell and how much to trust it, what you keep after the 5% cut and deposit, and what a vendor would pay instead. "
      .. "The recommendation is a suggestion from your own scans; it posts nothing. The time estimate only exists once you have scanned a few hours apart.",
    unavailable = Why("noscan", "nobook", "bound"),
    actions = {
      open = { title = "Open the posting advisor", text = "Opens the Bags page with this item selected, where the price options from quick to patient are listed. Nothing is posted." },
    },
  },
  sell = {
    title = "Post",
    text = "Posts the items in your bags on the auction house, one click per item, at a price you can see the reasons for. "
      .. "The smart price starts from the order book of your last scan and is moved by small, capped adjustments for the trend, momentum, where the price sits in its 14-day range, listed supply and the market-wide weekday pattern; each one is listed with its size. "
      .. "Posting sends one request to the auction house and pays the deposit, which comes back only if the auction sells. Nothing is posted until you press Post, and the price box is always yours to change.",
    unavailable = Why("noscan", "nobook", "bound", "ahclosed", "noapi", "nobagitem"),
    actions = {
      post = {
        title = "Post this item",
        text = "Posts the quantity at the unit price and duration shown. It sends one request to the auction house and pays the deposit; the deposit comes back only if the auction sells. A price below what a vendor pays, or under half the market price, asks for a second click.",
        unavailable = Why("ahclosed", "noapi", "scanning", "posting", "notready", "throttled", "foreign", "buying", "nobagitem", "cantsell", "nomoney", "badprice", "itemfloor", "badqty", "confirm", "posterror"),
      },
      skip = { title = "Next item", text = "Moves to the next item in the list without posting. Nothing is sent." },
      option = { title = "Use this price", text = "Puts this price in the price box. Smart is the addon's suggestion with its reasons below; Undercut is 1% under the cheapest listing; Market is the price covering the cheapest 15% of listed quantity; Patient and Premium sit 10% and 25% above it. Nothing is posted." },
      price = { title = "Unit price", text = "The buyout price of one unit, like 12g 50s. A bare number is gold. The suggestion fills it in; type over it to use your own." },
      qty = { title = "Quantity", text = "How many units to post. When the market takes fewer in one auction than you hold, the suggestion is the smaller number, so the rest does not expire and lose its deposit." },
      max = { title = "All of them", text = "Sets the quantity to everything the auction house will take of this item from your bags." },
      duration = { title = "Duration", text = "How long the auction runs. A longer auction costs a larger deposit; the deposit comes back only if it sells. The suggestion is the shortest one that leaves twice the estimated time to sell, or the longest when there is no estimate." },
      season = { title = "Weekday pattern", text = "How prices across the whole market usually sit on each weekday against that week's average, from your recorded scan days (the last 35 days, five weeks). It needs 2 full weeks of scans before it says anything, and it is market-wide, not per item." },
      open = { title = "Post this", text = "Opens the Post page with this item selected. Nothing is posted until you press Post there." },
    },
    columns = {
      qty = { title = "Quantity", text = "Units of the item you can post (soulbound units are left out)." },
      smart = { title = "Smart price", text = "The suggested unit price: the order-book anchor moved by the listed adjustments. Open the row for the reasons." },
      net = { title = "You keep", text = "The smart price times the quantity after the 5% auction-house cut. An estimate: it assumes everything sells at that price." },
      act = { title = "Advice", text = "POST: list it now. HOLD: something says waiting may pay (a fast climb, or a stronger weekday within three days); you can still post. VENDOR: a vendor pays more than the auction house would net. NO BOOK: the item was not in your scan, so there is no advice." },
    },
  },
  flips = {
    title = "Vendor flips",
    text = "Items a vendor sells for less than they fetch on the auction house after its 5% cut. It compares every vendor price the addon knows with your last scan: you would post just under the cheapest listing. "
      .. "Vendor prices are recorded whenever you open a merchant window (limited-stock items are left out), so the list grows as you visit vendors. "
      .. "The margin is on paper: others can do the same, the deposit is lost on what does not sell, and thin books are flagged. "
      .. "The second view, Craft to vendor, lists recipes whose product a vendor pays more for than the materials cost.",
    unavailable = Why("noscan", "novendor", "norecipes"),
    actions = {
      view_vendor = { title = "Vendor to auction", text = "Items to buy from a vendor and post on the auction house for more." },
      view_craft = { title = "Craft to vendor", text = "Recipes whose product a vendor pays more for than the materials cost on the auction house (or at a merchant). A vendor takes any quantity at a fixed price with no cut and no deposit, so the only limit is how many cheap materials are listed: each craft uses up the cheapest ones." },
      csort_total = { title = "Sort: total profit", text = "The profit over every craft that still pays, counting that each craft uses up the cheapest material listings. Recipes whose materials all come from a merchant have no limit and come first. The default." },
      csort_profit = { title = "Sort: profit a craft", text = "The profit of the first craft, biggest first, with no regard for how many times it can be repeated." },
      csort_roi = { title = "Sort: return", text = "Profit of the first craft divided by its materials cost, highest first. Favours cheap recipes." },
      cknown = { title = "Known only", text = "Shows only recipes this character has learned. Open the profession window once so they are read." },
      cprof = { title = "Profession filter", text = "Cycles through the professions that have a paying recipe: All, then one at a time." },
      sort_day = { title = "Sort: profit per day", text = "Rows with sell-through evidence first, by profit per unit times the units the market has been taking per day. The rest follow by return. The default." },
      sort_roi = { title = "Sort: return", text = "Profit per unit divided by the vendor's price, highest first. Favours cheap items." },
      sort_profit = { title = "Sort: profit each", text = "Profit per unit after the cut, biggest first, with no regard for how many sell." },
    },
    columns = {
      buy = { title = "Vendor price", text = "What the merchant charges for one unit, as last seen at a merchant window (or from Auctionator's record)." },
      sell = { title = "Post at", text = "One percent under the cheapest listing in your last scan: the price you would have to post at to be first in line." },
      profit = { title = "Profit each", text = "The post price after the 5% cut, minus the vendor's price. The deposit is not included; it comes back when the auction sells." },
      roi = { title = "Return", text = "Profit per unit divided by the vendor's price." },
      listed = { title = "Listed", text = "Units other sellers have on the auction house in your last scan. A deep book means many are already doing this." },
      day = { title = "Per day", text = "Units the market has been taking per day near this price, from how the order book changed between your scans. A dash means there is no sell-through evidence yet." },
      flags = { title = "Flags", text = "THIN: fewer than 3 listings, the price is one or two sellers' hope. NO BOOK: priced from Auctionator only, so there is no depth or sell rate. OK: neither." },
      cmats = { title = "Materials", text = "What the materials for the first craft cost: the cheapest exactly scanned listings, or a merchant when that is cheaper. A ~ means a material has too few exact listings and part of the price is an estimate." },
      cvendor = { title = "Vendor pays", text = "What a vendor pays for everything one craft makes, from the game's item data. No auction cut and no deposit apply." },
      cprofit = { title = "Profit", text = "Vendor pays minus materials, for the first craft. Later crafts earn less as the cheap listings run out." },
      croi = { title = "Return", text = "Profit of the first craft divided by its materials cost." },
      ccrafts = { title = "Crafts", text = "How many crafts in a row still pay, each priced off the listings the earlier ones left. A + means the count stopped where the exactly scanned listings end. 'no limit' means every material is sold by a merchant at a fixed price." },
      ctotal = { title = "Total", text = "The profit over all the crafts in the Crafts column, at the prices of your last scan. Others buying the same materials will shrink it." },
      cknown = { title = "Known", text = "KNOWN: this character has learned the recipe. NOT: it has not. A dash means the recipe source cannot tell." },
    },
  },
  postlist = {
    title = "Post these (bags)",
    text = "Ranks everything in your bags by what posting it is likely to bring in after the cut, using each item's recommended price. Items where a vendor pays more are listed separately. "
      .. "Reads your bags and your last scan only; nothing is sent to the server.",
    unavailable = Why("noscan", "nobags"),
    columns = {
      qty = { title = "Quantity", text = "How many of the item you carry. Soulbound units are not counted for posting advice because they cannot be sold on the auction house." },
      each = { title = "Each", text = "The current price of one unit from your scans (or Auctionator when you have not scanned the item)." },
      total = { title = "Total", text = "Quantity times the price at the better outlet, auction house after the cut or vendor." },
      post = { title = "Post at", text = "The recommended unit price for listing this stack, chosen from the options in the detail panel. It is a suggestion from your own scans; nothing is posted for you." },
      how = { title = "Option", text = "Which option the recommendation is: QUICK (just under the cheapest listing), MARKET, PATIENT (+10%), PREMIUM (+25%), or VENDOR when a vendor pays more than the auction house would." },
      best = { title = "Best outlet", text = "AH: the auction house pays more after its 5% cut. VENDOR: a vendor pays more. AH ? means the vendor price is not known yet. BOUND: soulbound, vendor only." },
      chg = { title = "Change", text = "How much the price moved against its earlier days." },
      range = { title = "Range", text = "Where today's price sits between its 14-day low and high; the white tick is the average." },
      spark = { title = "Last 7 days", text = "The price over the last 7 recorded days, newest bar in gold." },
    },
  },
  undercut = {
    title = "Undercut check",
    text = "Shows which of your active auctions are no longer the cheapest, by how much, and how many units sit below them. It is checked after every scan, and chat tells you once per newly undercut auction. "
      .. "Your auctions are asked for when the auction house opens, after every post and cancel, and when this page is shown; it also needs a scan newer than your last post.",
    unavailable = Why("noscan", "noowned"),
    actions = {
      cancel = {
        title = "Cancel this auction",
        text = "Cancels this one auction. The deposit is not returned, and the client may also charge a cancel fee. The items come back by mail, not into your bags. The first click states the cost; the second click cancels. One cancel per click.",
        unavailable = Why("ahclosed", "scanning", "posting", "throttled", "foreign", "buying", "noapi", "noowned", "notloaded", "noauction", "sold", "nomoney", "confirm", "cancelerror"),
      },
      cancelall = {
        title = "Cancel all undercut",
        text = "Cancels every auction of yours that is no longer the cheapest. Each one still goes through the cancel check: the house must be open, the auction loaded, and the fee affordable. The first click states how many and what the fees add up to. The second click sends them one at a time. Auctions that are still the cheapest are left listed.",
        unavailable = Why("ahclosed", "scanning", "posting", "throttled", "foreign", "buying", "noapi", "noowned", "notloaded", "nomoney", "confirm", "cancelerror", "noscan"),
      },
      repost = {
        title = "Repost this item",
        text = "Opens the Post page on this item, with its suggested price and the reasons. If none of it is in your bags (a cancelled auction comes back by mail) the page says so and waits: collect the mail and the Post button switches on. Nothing is posted or cancelled by this button.",
      },
    },
    columns = {
      qty = { title = "Quantity", text = "Units in the auction." },
      yours = { title = "Your price", text = "Your unit buyout price." },
      cheapest = { title = "Cheapest other", text = "The lowest unit price of anyone else's listing in your last scan." },
      by = { title = "Undercut by", text = "How much cheaper the cheapest other listing is than yours, in money and as a percentage of your price." },
      below = { title = "Units below", text = "How many units other sellers list below your price. A + means some sit in a premium price bucket that could not be counted exactly." },
      suggest = { title = "Suggested price", text = "One percent (at least 1 copper) under the cheapest other listing. Cancelling costs the deposit (it is not returned) and the items come back by mail; the x button on an undercut row does that, and it asks once before it sends." },
      left = { title = "Time left", text = "How long the auction has left, if the game reported it." },
      state = { title = "State", text = "UNDERCUT: someone lists cheaper. OK: yours is the cheapest. NO BOOK: the item was not in your last scan, so it cannot be compared. SOLD: sold, waiting to be collected." },
      posted = { title = "Posted", text = "The unit price you posted, from the ledger." },
      now = { title = "Now", text = "The item's current price from your scans." },
      vs = { title = "Versus now", text = "How far the current price is from the price you posted: negative means the market now sits below your price." },
      when = { title = "When", text = "How long ago the ledger saw the post." },
      result = { title = "Result", text = "SOLD: the auction sold. ACTIVE: still listed. GONE: it expired or was cancelled (the ledger cannot tell which)." },
    },
  },
  craft = {
    title = "Craft profit",
    text = "Compares the cost of a recipe's materials (the cheapest way to buy them: auction house or vendor) with what the product sells for after the 5% cut, from your latest scan. "
      .. "'Profitable now' also needs a sale book with enough listings. Recipes come from a recipe provider; items without a price are skipped and counted. "
      .. "Prices move; check the auction house before buying materials.",
    unavailable = Why("noscan", "norecipes"),
    actions = {
      profession = { title = "Profession filter", text = "Cycles through the professions that have recipes with prices: All, then one at a time. Only recipes of the shown profession are listed." },
      known = { title = "Known recipes only", text = "Shows only recipes this character has learned. Where the recipe source cannot say what you know, those recipes are hidden while this is on." },
      profitable = { title = "Profitable now", text = "Shows only recipes that pay at least 10s per craft and 10% on cost, with a sale book of 3 or more listings, no approximated prices and a scan under a day old. It is a snapshot; prices move." },
      open = { title = "Open the craft page", text = "Opens the Craft profit page, with the profession filter, the known-only and profitable-now switches, and the material costs of the selected recipe." },
    },
    columns = {
      cost = { title = "Cost", text = "The cheapest way to buy all materials once: from the scanned auction book (cheapest listings first) or from a vendor, whichever is cheaper per material." },
      sale = { title = "Sells for", text = "The product's market price from your scan (the price covering the cheapest 15% of listed quantity), or the plain price when there is no scanned book." },
      profit = { title = "Profit", text = "Sale value after the 5% auction-house cut, minus the materials cost. Deposits and the time to sell are not included." },
      roi = { title = "Return", text = "Profit divided by the materials cost." },
      flags = { title = "Flags", text = "NOW: profitable now. THIN: fewer than 3 listings, so the sale price is weak evidence. NO BOOK: the product was not in your scan. APPROX: a material needed more units than the scan lists, so part of its cost is estimated. VENDOR: a vendor pays more than the auction house nets." },
      known = { title = "Known", text = "KNOWN: this character has learned the recipe. A dash means the recipe source cannot tell." },
    },
  },
  sellers = {
    title = "Seller view",
    text = "Shows who is selling an item, how much each seller holds and whether one seller owns the cheap end of the book. "
      .. "Full scans carry no seller names, so this sends ONE search request for this item to the auction house, only when you press it, and needs the auction house open. The answer is remembered with a time. "
      .. "The game lists only a few names per price row, so shares can be given as a range.",
    unavailable = Why("ahclosed", "scanning", "throttled", "noapi", "pending", "foreign", "searchlimit", "buying"),
    columns = {
      share = { title = "Seller shares", text = "Each bar is the share of the listed units held by one seller. The solid part is units in rows only that seller owns; the lighter part is the most they could hold in rows shared with others (the game names only a few sellers per row)." },
    },
    actions = {
      lookup = {
        title = "Look up sellers",
        text = "Sends one search request for this item to the auction house (it may follow with up to two requests for more results if the first answer is incomplete). The auction house must be open and not busy; nothing is bought or posted. The result is saved with its time.",
        unavailable = Why("ahclosed", "scanning", "throttled", "noapi", "pending", "foreign", "searchlimit", "buying"),
      },
    },
  },
  invest = {
    title = "Invest",
    text = "Items whose price is rising, split into buys and setups to leave alone. A buy needs the rise and more than one sign that buyers want it: several up steps, the rise holding, measured sales, or listings thinning. A leap, a one-seller wall, or a spike into growing supply is not a buy. "
      .. "Short, medium and long say how established the climb already is. The target is a damped projection of that climb, capped. Nothing is bought from this page.",
    unavailable = Why("noscan", "stale"),
    actions = {
      all = { title = "All holds", text = "Shows short, medium and long buys together." },
      short = { title = "Short", text = "A rise that has not settled into a longer climb. The target looks about 4 days out and is capped at 20%." },
      medium = { title = "Medium", text = "Several up steps, or a rise that is up on the week and not down over 3 days. The target looks about 10 days out and is capped at 35%." },
      long = { title = "Long", text = "A climb that is up over two weeks as well as in steps. The target looks about 21 days out and is capped at 50%." },
      sort_gain = { title = "Most gain", text = "Largest expected gain first, if the target is reached." },
      sort_sure = { title = "Surest", text = "The calls with more supporting signs first." },
      sort_soon = { title = "Soonest", text = "Short holds first, then medium, then long." },
      budget = { title = "Budget per idea", text = "The most gold one idea may cost. Ideas that cost more are left off the list. Empty means no limit." },
      setups = { title = "Show setups", text = "Shows the rises that look set up: a leap, a wall, or a jump. They are labelled don't buy. Hiding them does not delete them." },
      back = { title = "Back to the list", text = "Returns to the list. Nothing is bought." },
      item = { title = "Item card", text = "Opens the item's card." },
      watch = { title = "Watch", text = "Alerts when the price falls to the buy cap, and when it reaches the target.", unavailable = Why("nowatch") },
    },
    columns = {
      buy = { title = "Buy", text = "How many to buy and the highest unit price. Watch means nothing is listed that cheap yet." },
      target = { title = "Target", text = "The price the damped climb points at. The gain assumes it gets there and you sell after the house's cut." },
      gain = { title = "Gain", text = "Target proceeds after the 5% cut, minus the cost and the deposit. Only shown when that gain is at least 1g and 10% of the cost." },
      when = { title = "When", text = "Short, medium or long: how established the climb is, which sets how far the target looks." },
      vol = { title = "Volume", text = "Units a day the market takes, from your scans, or from Decades' price file when the scans have no sales yet. A dash means neither has a figure." },
      sure = { title = "Sure", text = "High, medium, low or guess, from how many signs support the rise." },
    },
  },
  reset = {
    title = "Reset finder",
    text = "Finds items with a thin book where buying everything below some price level and re-listing higher could pay. Every candidate shows its cost, the units bought, the re-list price the remaining book supports, the profit after the cut and deposit, "
      .. "what happens if only part of the stock sells before someone undercuts the new floor, and a risk grade with its reasons. This is the tool most able to lose money: the re-list only works if buyers pay the higher price and nobody lists cheaper. "
      .. "The view setting (conservative, standard, aggressive) changes which candidates are shown and the assumed re-list price, not the maths.",
    unavailable = Why("noscan", "stale"),
    actions = {
      conservative = { title = "Conservative view", text = "Shows only candidates with at least 4 scan-days of history, good sell-through evidence and low risk, and assumes you re-list 10% below the supported price. Few rows; the safest. It changes which candidates are shown and the assumed re-list price, not the maths." },
      standard = { title = "Standard view", text = "Needs 3 scan-days of history and some sell-through evidence, and assumes you re-list 3% below the supported price (capped at 1.25 times the item's recent price). The default. It changes which candidates are shown and the assumed re-list price, not the maths." },
      aggressive = { title = "Aggressive view", text = "Shows every candidate the sanity checks allow, including ones with no history and no sell-through evidence, and assumes you re-list at the full supported price. Many rows, many of them stale or junk listings: the table is ranked so rows backed by evidence come first. The view most able to lose money." },
      budget = { title = "Budget", text = "The most gold you are willing to spend clearing one item, like 500g. Depths that cost more are marked over budget and never suggested. Empty means all the gold you carry." },
      sort_evidence = { title = "Sort: evidence first", text = "The default. Rows backed by sell-through evidence come before partly backed and unproven ones; inside each group the order is expected profit weighted by how much evidence there is and by how plausible the re-list price is. Nothing is hidden." },
      sort_expected = { title = "Sort: expected profit", text = "Raw expected profit under the partial-success model, biggest first, with no weighting for evidence. A stale junk listing far above the real price can top this list." },
      sort_full = { title = "Sort: profit if all sells", text = "The profit if every unit sells at the re-list price, biggest first. This is the most optimistic number and ignores whether anyone will buy at that price." },
      sort_roi = { title = "Sort: return on gold", text = "Expected profit divided by gold spent, highest first. Favours small cheap clears." },
      sort_risk = { title = "Sort: lowest risk", text = "Lowest risk points first, then expected profit. Risk counts weak evidence, slow selling, queues, fast new supply and large re-list multiples." },
      sort_volume = { title = "Sort: volume", text = "Units a day, most first. From your scans when they measured sales, otherwise from Decades' price file. Items with no figure sort last." },
      sort_level = { title = "Sort: item level", text = "Gear tab. Highest item level first. An item whose level the client has not loaded yet sorts last." },
      scope_all = { title = "All resets", text = "Every candidate in this view, whatever kind of item it is." },
      scope_gear = { title = "Gear resets", text = "Armor and weapons people reset. Not a pick, a skinning knife, a blacksmith hammer, an arclight spanner, a fishing pole, or another profession tool. Volume, expected profit, return, item level, or risk." },
      scope_consumables = { title = "Consumable resets", text = "Buffs you consume: elixirs, flasks, food and drink, and potions that buff, heal or restore mana, such as a mana potion, a health potion, Arcane Elixir and Flask of Supreme Power. Scrolls, weapon oils, sharpening stones and poisons too. Not a crafting material, a fishing lure such as Shiny Bauble, or a Sacred Candle. Volume, expected profit, return, or risk." },
      scope_materials = { title = "Materials resets", text = "Goods used to craft those consumables, and other trade goods: herbs, ore, bars, cloth, leather, meat, enchanting dust, gems and vials. Volume, expected profit, return, or risk." },
      demand_moving = { title = "Moving only", text = "Hides items with no measured sales, and items with only weak evidence that sell under one a day. This is the default, so quiet greens and commons leave the list." },
      demand_any = { title = "Any evidence", text = "Shows every candidate this view already found, including ones with no measured sales." },
      back = { title = "Back to the list", text = "Returns to the list of reset candidates. Nothing is bought or changed." },
      open = { title = "Open the reset finder", text = "Opens the Resets page on this item so you can see every clear-to depth." },
      depth = { title = "Choose this depth", text = "Uses this clear-to level instead of the suggested one, for the row in the list, for Buy out and for the watch alert. The numbers are the same maths for every depth. Only and Up to on the row buy without changing the pick." },
      only = { title = "Buy this price only", text = "Opens the Buy panel on the units listed at this price, and not the cheaper ones. The cap and the floor are both this price. Nothing is bought until you click in the panel. The usual checks still apply: live search, your gold, your own listings, item versions, and Confirm for a commodity. If cheaper listings would be bought first, the price is let go and nothing is bought." },
      upto = { title = "Buy up through this price", text = "Opens the Buy panel on this price and every cheaper one: the units up to this clear-to level, capped at this price. Nothing is bought until you click in the panel. The usual checks still apply." },
      item = { title = "Item card", text = "Opens the item's card with its price history, order book and sell-time estimate." },
      watch = {
        title = "Watch this reset",
        text = "Adds the item to your watchlist with an alert just under the planned re-list price, so you hear when someone undercuts the new floor. It replaces an existing 'below' alert on that item.",
        unavailable = Why("nowatch"),
      },
      live = {
        title = "Live",
        text = "Watches one reset while the auction house is open, the same way Live Sniper watches the house, but only that item. Pick the item with Watch live. A listing cheaper than the price you are defending is said once in chat, with a sound. It never buys and never posts. It waits while a scan, a post, a cancel, a purchase, or Live Sniper is using the house.",
      },
      liveitem = {
        title = "Watch live",
        text = "Watches this one item, and no other. If you already have it listed, that auction's price is the one defended. Otherwise the re-list price of the depth you picked is. Live turns on. A cheaper listing is said once in chat, with a sound. Click again to stop watching it. Nothing is bought, posted, or cancelled.",
      },
    },
    columns = {
      plan = { title = "The plan", text = "How many units to buy out (every listing up to the clear-to price), what that costs in total, and the price to re-list the stock at. The re-list price is what the remaining book supports, adjusted by the view." },
      full = { title = "Profit if all sells", text = "Profit after the 5% cut if every unit sells at the re-list price. Optimistic: it assumes nobody undercuts you and buyers pay the new price." },
      expected = { title = "Expected profit", text = "Profit under the partial-success model: only the share that sells before someone undercuts the new floor sells at the re-list price, the rest sells at the old floor, and the deposit on the unsold part is lost. Can be negative." },
      roi = { title = "Return on gold", text = "Expected profit divided by the gold spent clearing." },
      risk = { title = "Risk", text = "LOW, MEDIUM, HIGH or EXTREME from points for weak evidence, slow selling, queues ahead, fast new supply, large re-list multiples and short history. The reasons are in the detail." },
      evidence = { title = "Evidence", text = "BACKED: fair or good sell-through evidence and at least 3 recorded days. PARTIAL: some evidence. UNPROVEN: no measured sales, so the share that sells is an assumption of the view; treat the profit as unverified." },
      vol = { title = "Volume", text = "Units a day. From how the order book changed between your scans, or from Decades' price file when your scans have not measured a sale yet. A dash means neither has a figure." },
    },
  },
  buy = {
    title = "Buy panel",
    text = "Buys what a page recommends, one click per step. Each line is an item, how many to buy and the highest unit price you will pay (the cap). "
      .. "A line is first searched live (one search request), because your scan has no auction IDs and is minutes old; only listings at or under the cap are bought. "
      .. "A commodity takes two clicks: Buy asks the house for the price, Confirm pays it. Other items are bought one auction per click. Purchases arrive in your mailbox.",
    unavailable = Why("nobasket", "ahclosed", "scanning", "posting", "pending", "throttled", "foreign", "searchlimit", "cancelling", "noapi", "buying", "nocap", "nogold", "buyerror"),
    actions = {
      main = {
        title = "Search, buy or confirm",
        text = "Does the next step for the selected line: searches it, asks the price of the units at or under your cap (a commodity), confirms that price, or buys the cheapest auction at or under the cap (an item). Each click sends one request; gold is spent only by Confirm, or by the click that buys an item auction.",
        unavailable = Why("nobasket", "ahclosed", "scanning", "posting", "pending", "throttled", "foreign", "searchlimit", "cancelling", "noapi", "buying", "nocap", "nogold", "buyerror", "quotechanged"),
      },
      all = {
        title = "Buy all",
        text = "When fewer units than the line needs sit at or under its cap, asks the house for the price of the whole amount across every price level, cheapest first (a commodity). "
          .. "The house may ask up to 2% more than the search showed; a dearer answer is let go. Confirm is still a second click. The line's cap is not changed.",
        unavailable = Why("nobasket", "ahclosed", "scanning", "posting", "pending", "throttled", "foreign", "searchlimit", "cancelling", "noapi", "buying", "noall", "nogold"),
      },
      cancel = { title = "Cancel the price", text = "Lets go of the price the auction house is holding for you. Nothing is bought. The price is also let go when this panel closes, the auction house closes, or it is not confirmed within 30 seconds." },
      skip = { title = "Skip this line", text = "Moves to the next line that still needs buying. Nothing is sent." },
      search = { title = "Search again", text = "Asks the auction house again what is listed for this line (one search request). Nothing is bought." },
      packs = { title = "Packs", text = "How many crafts' worth of materials to buy. One pack is the materials for one craft. Changing it re-plans every line from your last scan: the units to buy at auction, what a merchant sells cheaper, and the cap." },
      bags = { title = "Use bags", text = "On: what you already carry of a material is taken off before anything is bought. Off: the full amount for every pack is bought." },
      set = { title = "Set the line", text = "Uses the quantity and cap typed here for the selected line. The cap is the highest unit price that line will ever pay; listings above it are left alone." },
      clear = { title = "Clear the basket", text = "Empties the panel. Nothing bought is undone; a held price is let go." },
      open = { title = "Buy", text = "Opens the Buy panel on this, with the quantity and the highest price worth paying filled in from the page. Nothing is bought until you click in the panel. Alt-click any item in a list does the same." },
    },
    columns = {
      need = { title = "Bought / to buy", text = "Units bought so far through this panel, out of the units to buy at auction." },
      cap = { title = "Cap", text = "The highest unit price this line pays. Listings above it are never bought. A commodity quote is one total for every unit, so the house's average is what is held to the cap. Buy all sets the cap aside for one purchase." },
      live = { title = "Live", text = "Units listed at or under the cap in the last live search. A ? means the line has not been searched yet. DONE: bought. MERCHANT: what is left is cheaper from a vendor." },
    },
  },
  farm = {
    title = "Farming",
    text = "The items worth farming yourself: your scan's price after the 5% cut, times how many an hour Polestar estimates you get from its best source (a mob that drops it or an object that holds it, like a herb or a vein). "
      .. "The rates are Polestar's estimates from the drop chance and the mob's level against yours, not measurements: drops can come in stacks and other players take spawns. "
      .. "Sells / day says how many the market takes; farming more than that only fills your bags. Needs the Polestar addon with its Lookup on.",
    unavailable = Why("noscan", "nopolestar", "farmoff"),
    actions = {
      kind = { title = "Source filter", text = "Cycles All sources, Kills only (mob drops) and Gathering only (herbs, veins, chests and other objects)." },
      reach = { title = "My level only", text = "On: only sources this character can reach now (Polestar blocks mobs more than 5 levels above you and dungeons you are under-level for). Off: every source, the rest marked TOO HIGH." },
      dungeons = { title = "Dungeons", text = "Off (the default): drops inside dungeons and raids are left out; Polestar counts one run per kill, so they rarely pay. On: they are listed too." },
      farm = { title = "Farm", text = "Opens a Polestar guide tab to the best place to farm this item, with its arrow and walking route. Without a mob or gathering spot, Polestar's own best source (a vendor or a quest). Polestar must be installed with its Lookup on.",
               unavailable = Why("nopolestar", "farmoff", "nocodex", "nofarm", "farmtabs", "farmerror") },
      go = { title = "Farm here", text = "Opens a Polestar guide tab to this source.",
             unavailable = Why("nopolestar", "farmoff", "nocodex", "nofarm", "farmtabs", "farmerror") },
      open = { title = "Open the farming page", text = "Opens the Farming page: what pays most an hour to farm, from your scan and Polestar's sources." },
    },
    columns = {
      source = { title = "Source", text = "Polestar's best place for this item that passes the filters: the mob or object, and its zone." },
      hour = { title = "Per hour", text = "Gold an hour at the market price after the 5% cut: each unit's net price times Polestar's units an hour. Travel to the spot is not counted." },
      each = { title = "Each", text = "One unit's market price after the 5% cut." },
      rate = { title = "Units / hour", text = "How many an hour Polestar expects: 100 / drop chance kills at its seconds per kill for that mob's level against yours (elites x3, a rare's respawn), or 100 / chance finds at 2 minutes per object." },
      sells = { title = "Sells / day", text = "Units the market takes a day near this price, from your scans a few hours apart. A dash: no sell-through evidence yet." },
      kind = { title = "Kind", text = "KILL: a mob drop. GATHER: an object (herb, vein, chest). DUNGEON: a drop inside a dungeon or raid. TOO HIGH: out of reach for this character now." },
    },
  },
  books = {
    title = "Books",
    text = "The gold you actually made and spent, as recorded by the Decades Bookkeeper addon: auction sales from the house's mail (after its cut, deposit returned), purchases, posting deposits, expired and cancelled auctions, vendors, repairs, flights and training, quest gold, looted gold, mail and trades. "
      .. "Unlike the Portfolio (estimates at today's prices) these are real amounts. A sale is counted when its mail is opened. Needs the Decades Bookkeeper addon (folder decades_bookeeper) installed and enabled; it records from then on.",
    actions = {
      period = { title = "Period", text = "Cycles the last day, 7 days, 30 days, 90 days and all time. Older records are opened a little at a time the first time you ask for them." },
      scope = { title = "Characters", text = "All characters: every character on this account that has run the bookkeeper. This character: only rows recorded by the one you are playing." },
      sort = { title = "Sort", text = "Cycles the item list's order: profit, sales income, units sold, gold spent, most recent." },
      open = { title = "Open the Books page", text = "Opens the Books page: real gold in and out from the Decades Bookkeeper." },
    },
    columns = {
      sold = { title = "Sold", text = "Units sold at auction in the period (from the sale mail you opened)." },
      income = { title = "Income", text = "What the sales paid you: the sale price minus the house's 5% cut, plus the deposit it returns." },
      bought = { title = "Bought", text = "Units you bought at auction in the period." },
      spent = { title = "Spent", text = "Gold paid for those purchases." },
      profit = { title = "Profit", text = "Income minus purchases minus posting deposits for this item in the period. It is cash flow, not margin: a stock bought last month and sold this month shows only the sale." },
      rate = { title = "Sold %", text = "Units sold out of units that finished: sold, expired or cancelled. A dash: nothing finished in the period." },
      last = { title = "Last", text = "The last time this item was sold, bought or posted." },
    },
  },
  portfolio = {
    title = "Portfolio",
    text = "Tracks the value of your bags and active auctions over time and your realised results from the ledger (posted versus sold). One point is saved per hour at most when the addon refreshes its data. Values use your scanned prices after the 5% cut; they are estimates, not what you will receive.",
    unavailable = Why("noscan", "twodays"),
    actions = {
      record = { title = "Save a point now", text = "Stores the current total as a point on the chart. The addon saves at most one point per hour by itself; this adds one immediately. It sends nothing to the server." },
    },
  },
  lists = {
    title = "Shopping lists",
    text = "Named lists of items with the quantity you want and the highest unit price you will pay. After every scan each list shows what you can buy now at or under your caps, what it costs, and a total. Nothing is bought for you. "
      .. "Guild sync keeps a list called Guild needs (what the guild asked for) and a list called Buy list (what Decades GuildOps queued). Buys still go through the Buy panel.",
    unavailable = Why("noscan", "nolist"),
    actions = {
      add = { title = "Add to list", text = "Adds an item with a wanted quantity and a maximum unit price to the list, or updates it if it is already there.", unavailable = Why("nodb", "noitem") },
      remove = { title = "Remove from list", text = "Removes the item from the list. The list itself is kept.", unavailable = Why("nolist") },
      create = { title = "Create list", text = "Makes a new empty list with the name you typed. A name can be up to 40 characters; an existing name is kept as it is." },
      rename = { title = "Rename list", text = "Gives the selected list the name you typed. Its items stay. If another list already has that name, nothing changes.", unavailable = Why("nolist") },
      delete = { title = "Delete list", text = "Deletes the selected list and all its items. Click twice: the first click asks for confirmation. This cannot be undone.", unavailable = Why("nolist") },
      select = { title = "Choose a list", text = "Shows this list's items. The number on the right is how many of its lines can be bought now at or under your caps." },
      item = { title = "Item to add", text = "Paste an item link or type an item ID. The list stores that item with the quantity and the maximum price beside it." },
      qty = { title = "Quantity", text = "How many units you want in total. The list counts a line as buyable only up to this quantity, at or under your maximum price." },
      max = { title = "Maximum unit price", text = "The most you will pay per unit, like 12g 50s. The list only counts listings at or under it." },
      open = { title = "Open the item card", text = "Opens this item's card with its price history and order book." },
      choose = { title = "Choose the list", text = "Cycles through your lists to pick which one the item is added to." },
    },
    columns = {
      want = { title = "Buy / want", text = "Units you can buy now under your cap, out of the quantity you want." },
      max = { title = "Your cap", text = "The highest unit price you will pay for this item." },
      avail = { title = "Under cap", text = "Units listed at or under your cap in your last scan (exact price levels only)." },
      cost = { title = "Cost", text = "What the units to buy cost, cheapest listings first." },
      short = { title = "Short", text = "Units you want that are not available under your cap right now." },
      state = { title = "State", text = "BUY: buyable now. NONE UNDER CAP: listed, but only above your cap. NO DATA: the item has no scanned book." },
    },
  },
}

-- ---------------------------------------------------------------- saved state
local DEFAULTS = {
  version = 1,
  settings = { resetMode = "standard", undercutAlerts = true, listAlerts = true, auctionNotices = false, liveSniper = false, liveReset = false },
  lists = {},          -- [name] = { created =, items = { { id =, qty =, max = } } }
  sellers = {},        -- [realm][idString] = remembered seller lookup (ToolsSellers.lua)
  owned = { t = 0, list = {} }, -- last trusted read of the player's auctions: { a=auctionID, i=itemID, q=qty, u=unit, s=sold, tl=seconds }
  portfolio = {},      -- [realm] = array of points (ToolsPortfolio.lua)
  recipes = {},        -- recipes observed through the trade-skill window (ToolsCraft.lua)
  undercutSeen = {},   -- [realm][auctionID] = cheapest other price we already told the player about
  listSeen = {},       -- [realm][listName] = signature of the last announced "buy now" state
  resetWatch = {},     -- [itemID] = { price =, t = }
  resetArmed = {},     -- [realm][itemID] = when a reset buy finished, waiting for the re-list
  resetPosts = {},     -- [realm][itemID] = { unit, qty, at, seen } the one post a reset live watch is defending
  resetFocus = {},     -- [realm] = itemID the live watch is following (one item)
  postLog = {},        -- [realm] = array of posts made through the Post page (ToolsPost.lua)
  cancelLog = {},      -- [realm] = array of cancels made from My auctions (ToolsPost.lua)
  buyLog = {},         -- [realm] = array of purchases made through the Buy panel (ToolsBuy.lua)
}

local function MergeDefaults(dst, src)
  for k, v in pairs(src) do
    if dst[k] == nil then
      if type(v) == "table" then dst[k] = {}; MergeDefaults(dst[k], v) else dst[k] = v end
    elseif type(v) == "table" and type(dst[k]) == "table" then
      MergeDefaults(dst[k], v)
    end
  end
end

local initedFor
local function State()
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.tools) ~= "table" then db.tools = {} end
  if initedFor ~= db then
    MergeDefaults(db.tools, DEFAULTS)
    initedFor = db
  end
  return db.tools
end

local function Realm() return ns.Util.RealmKey() end

local function Sub(tbl, key)
  local t = tbl[key]
  if type(t) ~= "table" then t = {}; tbl[key] = t end
  return t
end

-- ---------------------------------------------------------------- the internals table
local I = {}
Tools.I = I   -- shared with the sibling files; not part of the documented API
I.State, I.Realm, I.Sub = State, Realm, Sub

function I.Fail(key, extra)
  local text = R[key] or tostring(key)
  if extra then text = text .. " " .. extra end
  return { ok = false, reasonKey = key, reason = text, rows = {} }
end

function I.Cut(price) return math.floor((tonumber(price) or 0) * K.AH_CUT) end
function I.Money(c) return ns.Util.FormatMoney(c) end
function I.Name(id) return ns.Util.ItemLabel(id) end
function I.Eta(h) return h and ns.Data.EtaText(h) or nil end

function I.Pct(x)
  if x == nil then return "?" end
  return string.format("%+.0f%%", x * 100)
end

function I.Median(list)
  local n = #list
  if n == 0 then return nil end
  local c = {}
  for i = 1, n do c[i] = list[i] end
  table.sort(c)
  if n % 2 == 1 then return c[(n + 1) / 2] end
  return (c[n / 2] + c[n / 2 + 1]) / 2
end

-- nearest-rank percentile, p in 0..1
function I.Percentile(list, p)
  local n = #list
  if n == 0 then return nil end
  local c = {}
  for i = 1, n do c[i] = list[i] end
  table.sort(c)
  local idx = math.max(1, math.min(n, math.ceil(p * n)))
  return c[idx]
end

-- Parse "<link|id|name>" from a slash argument -> id, rest, versionKey.
-- 2.7.0: a NAME works too ("/dm buy cruelian ring of the boar 1 5g"): the longest run of leading words that is
-- an exact item name wins, then the longest run that matches one item only. A version's full name gives its key.
function I.ParseItem(text)
  text = text or ""
  local vkey
  local linkStr = text:match("|H(item:[%-%d:]+)|h")
  if linkStr and ns.Data.Version then
    local k = ns.Util.VersionKey(text)
    local lid = ns.Util.ItemID(linkStr)
    if k and k ~= "" and lid and ns.Data.Version(lid, k) then vkey = k end
  end
  text = text:gsub("|c%x%x%x%x%x%x%x%x|H(item:%d+)[^|]*|h.-|h|r", " %1 ")
  text = text:gsub("|H(item:%d+)[^|]*|h.-|h", " %1 ")
  local first, rest = text:match("^%s*(%S+)%s*(.-)%s*$")
  if not first then return nil, "" end
  local id = ns.Util.ItemID(first)
  if id or not ns.Data.FindItems then return id, rest or "", vkey end
  local words = {}
  for w in text:gmatch("%S+") do words[#words + 1] = w end
  local function tail(k) return table.concat(words, " ", k + 1) end
  for pass = 1, 2 do
    for k = #words, 1, -1 do
      local name = table.concat(words, " ", 1, k)
      local m = ns.Data.FindItems(name, 3)
      if pass == 1 and m[1] and m[1].exact and not (m[2] and m[2].exact) then return m[1].id, tail(k), m[1].key end
      if pass == 2 and #m == 1 then return m[1].id, tail(k), m[1].key end
    end
  end
  return nil, rest or ""
end

-- When a typed name matched several items: say the first few, so the player can type one exactly.
-- Returns true when something was said.
function I.SayMatches(text)
  if not ns.Data.FindItems then return false end
  local m, total = ns.Data.FindItems(((text or ""):gsub("%s+%d+.*$", "")), 6)
  if #m == 0 then return false end
  local names = {}
  for _, x in ipairs(m) do names[#names + 1] = x.name end
  ns.Print(string.format("%d items match: %s%s. Type the full name, or shift-click an item link.", total,
    table.concat(names, ", "), total > #m and ", ..." or ""))
  return true
end

-- ---------------------------------------------------------------- cache
local epoch = 0
local cache = {}
local bookCache = {}
I.hooks = {}   -- run after every data change: fn(fresh) where fresh == true for a new scan

function Tools.Invalidate()
  epoch = epoch + 1
  cache = {}
  bookCache = {}
end

-- I.Cached(key, fn, ...) -> fn's result, kept until the next invalidation. `key` includes options.
function I.Cached(key, fn, ...)
  local hit = cache[key]
  if hit ~= nil then return hit end
  local v = fn(...)
  cache[key] = v
  return v
end

function I.Epoch() return epoch end

-- ---------------------------------------------------------------- the order book of one item
-- I.Book(id) -> book | nil, reasonKey.
--   book = { id, entry, levels = { {price, qty, cum, bucket, band} }, exact = n exact levels,
--            cheapest, market, units (listed), auctions, scanned (epoch), ageH, hist }
function I.Book(id)
  id = ns.Util.ItemID(id)
  if not id then return nil, "noitem" end
  local hit = bookCache[id]
  if hit ~= nil then
    if hit == false then return nil, "nobook" end
    return hit
  end
  local tbl = ns.Data and ns.Data.PriceTable and ns.Data.PriceTable()
  if not tbl then return nil, "noscan" end
  local e = tbl[tostring(id)]
  if e == nil then e = tbl[id] end
  if type(e) ~= "table" or type(e.ld) ~= "table" or not ns.Store then
    bookCache[id] = false
    return nil, "nobook"
  end
  local levels, lx = ns.Store.Levels(e)
  if not levels or #levels == 0 then bookCache[id] = false; return nil, "nobook" end
  local b = { id = id, entry = e, levels = levels, exact = lx, cheapest = levels[1].price,
              market = tonumber(e.mk), units = levels[#levels].cum, auctions = tonumber(e.n) or 0,
              scanned = tonumber(e.lt) or 0 }
  b.ageH = (b.scanned > 0) and math.max(0, (time() - b.scanned) / 3600) or nil
  bookCache[id] = b
  return b
end

-- 2.12.2: never post under a guildmate (Decades Market Policy term 2, and Decades' own rule, MarketPostLogic guildRule).
-- A guildmate's order counts only at a live level of our book at its exact unit price. Of the guild's levels at or
-- under max(price, the level the price sits at or under), the dearest is g: a price at or under g goes one copper above
-- it (and above any guild level right above that). Returns price, nil when nothing moves, else the raised price and g.
function I.GuildGuard(book, price)
  local DB = ns.DecadesBook
  local adv = DB and DB.GuildLevels and DB.GuildLevels(book.id)
  if not adv or type(price) ~= "number" then return price end
  local guildAt, top, found = {}, price, false
  for i = 1, #book.levels do
    local lv = book.levels[i]
    if lv.bucket then break end
    if not found and lv.price >= price then top, found = lv.price, true end
    if (adv[lv.price] or 0) > 0 then guildAt[lv.price] = true end
  end
  local g
  for i = 1, #book.levels do
    local lv = book.levels[i]
    if lv.bucket or lv.price > top then break end
    if guildAt[lv.price] then g = lv.price end
  end
  if not g or price > g then return price end
  local above = g + 1
  while guildAt[above] do above = above + 1 end
  return above, g
end
ns.On("GUILD_BOOK_CHANGED", function() Tools.Invalidate() end)

-- Units listed at or below `price` using exact levels only (safe for buying decisions) and the
-- cost of the cheapest `want` of them (want nil = all). Returns units, cost, moreMaybe where
-- moreMaybe means a premium bucket starts at or below the price (units exist we cannot price).
function I.Buyable(book, price, want)
  local units, cost, more = 0, 0, false
  for i = 1, #book.levels do
    local lv = book.levels[i]
    if lv.price > price then break end
    if lv.bucket then more = true; break end
    local take = lv.qty
    if want and units + take > want then take = want - units end
    if take > 0 then units = units + take; cost = cost + take * lv.price end
    if want and units >= want then break end
  end
  return units, cost, more
end

-- Upper bound of units at or below price (buckets count whole), plus whether it is exact.
function I.UnitsAtOrBelow(book, price)
  local n, exact = 0, true
  for i = 1, #book.levels do
    local lv = book.levels[i]
    if lv.price <= price then
      n = n + lv.qty
      if lv.bucket then exact = false end
    end
  end
  return n, exact
end

-- I.VersionBook(id, key) -> the order book of one VERSION of an item (Store.lua e.vr[key]), same shape as I.Book
-- plus key, name, link. nil when the version was not listed at the item's last scan.
function I.VersionBook(id, key)
  id = ns.Util.ItemID(id)
  if not id or key == nil then return nil, "noitem" end
  local ck = id .. ":" .. tostring(key)
  local hit = bookCache[ck]
  if hit ~= nil then
    if hit == false then return nil, "nobook" end
    return hit
  end
  local x = ns.Data.Version and ns.Data.Version(id, key)
  local e = x and x.current and x.entry
  local levels, lx
  if e then levels, lx = ns.Store.Levels(e) end
  if not levels or #levels == 0 then bookCache[ck] = false; return nil, "nobook" end
  local b = { id = id, key = key, name = x.name, link = x.link, entry = e, levels = levels, exact = lx,
              cheapest = levels[1].price, market = tonumber(e.mk), units = levels[#levels].cum,
              auctions = tonumber(e.n) or 0, scanned = tonumber(e.lt) or 0 }
  b.ageH = (b.scanned > 0) and math.max(0, (time() - b.scanned) / 3600) or nil
  bookCache[ck] = b
  return b
end

-- ---------------------------------------------------------------- history
-- I.Hist(id) -> { n = recorded days (window), lows = {…}, medianLow, p75Low, lastQty, prevQty,
--                 supplyPerDay (units/day growth between the last two recorded days, or nil), gapDays }
function I.Hist(id, key)
  local days
  if key ~= nil then days = ns.Data.VersionHistory(id, key, 14) else days = ns.Data.History(id, 14) end
  local h = { n = #days, lows = {}, days = days }
  for i = 1, #days do h.lows[#h.lows + 1] = days[i].low end
  h.medianLow = I.Median(h.lows)
  h.p75Low = I.Percentile(h.lows, 0.75)
  if #days >= 2 then
    local a, b = days[#days - 1], days[#days]
    h.gapDays = math.max(1, b.day - a.day)
    -- imported (Auctionator) days measure quantity differently: never compare them with our own
    if a.qty and b.qty and a.qty > 0 and b.day - a.day <= 4 and not a.imported and not b.imported then
      h.prevQty, h.lastQty = a.qty, b.qty
      h.supplyPerDay = math.max(0, (b.qty - a.qty) / h.gapDays)
    end
  end
  return h
end

-- ---------------------------------------------------------------- sell-time estimate
-- I.SellHours(id, price, queueAfter, extra) -> hours|nil, grade, info.
-- Same evidence as Data.TimeToSell, but the queue ahead and the units we add are ours to set:
-- hours = (max(1, queue ahead) + extra - 1) / rate. nil without sell-through evidence.
function I.SellHours(id, price, queueAhead, extra, key)
  local hours, grade, info = ns.Data.TimeToSell(id, price, key)
  info = info or {}
  if info.rate and info.rate > 0 and grade ~= "none" then
    local q = queueAhead
    if q == nil then q = info.queue or 0 end
    hours = (math.max(1, q) + math.max(0, (extra or 1) - 1)) / info.rate
    return hours, grade, info
  end
  return nil, grade or "none", info
end

local GRADE_RANK = { none = 0, low = 1, fair = 2, good = 3 }
I.GradeRank = GRADE_RANK

-- ---------------------------------------------------------------- deposit
local depositCache = {}
-- Deposit the auction house asks for `qty` units of item `id` (copper, total), or nil + false when
-- only an estimate exists. Positive deposits come back when the auction sells.
-- duration is the post duration index (1..3). Omitted, it is the longest auction: resolved here, at
-- call time, because this file loads before ToolsPrice.lua defines I.Durations.
function I.Deposit(id, qty, duration)
  qty = math.max(1, math.floor(tonumber(qty) or 1))
  local dur = tonumber(duration)
  if not dur then
    local durs = I.Durations and I.Durations()
    if type(durs) == "table" and type(durs[#durs]) == "table" and durs[#durs].idx then
      dur = durs[#durs].idx
    else
      dur = K.DEPOSIT_DURATION
    end
  end
  dur = math.floor(dur)
  local key = id * 1000000 + dur * 100000 + math.min(qty, 99999)
  local c = depositCache[key]
  if c then return c[1], c[2] end
  local value, exactDep
  pcall(function()
    local AH = rawget(_G, "C_AuctionHouse")
    if type(AH) == "table" and type(AH.CalculateCommodityDeposit) == "function" then
      local v = AH.CalculateCommodityDeposit(id, dur, qty)
      if type(v) == "number" and v >= 0 then value, exactDep = v, true end
    end
  end)
  if value == nil then
    local vs = ns.Data.VendorSell(id)
    if vs then value, exactDep = math.floor(vs * qty * K.DEPOSIT_FALLBACK_PCT), false
    else value, exactDep = 0, false end
  end
  depositCache[key] = { value, exactDep }
  return value, exactDep
end

-- ---------------------------------------------------------------- bags
-- Bags the player can POST: the stack counts minus soulbound units (bound items cannot be auctioned).
-- I.BagsBound(id) -> units of the item that are soulbound; I.BoundOnly(id) -> true when the player holds the item
-- and every unit of it is soulbound.
local bagCache = { t = 0 }
local function ReadBags()
  if bagCache.qty and time() - bagCache.t <= K.BAG_TTL then return bagCache end
  local ok, _, qty, _, bound = pcall(ns.Data.ScanBags)
  local post, all, bd = {}, ok and qty or {}, ok and bound or {}
  for id, n in pairs(all) do
    local free = n - (bd[id] or 0)
    if free > 0 then post[id] = free end
  end
  bagCache = { t = time(), qty = post, all = all, bound = bd }
  return bagCache
end
function I.Bags() return ReadBags().qty end
function I.BagsBound(id) return ReadBags().bound[id] or 0 end
function I.BoundOnly(id)
  local c = ReadBags()
  return (c.all[id] or 0) > 0 and (c.bound[id] or 0) >= (c.all[id] or 0)
end
-- number of different items in the bags that are soulbound in every unit
function I.BoundOnlyCount()
  local c, n = ReadBags(), 0
  for id, total in pairs(c.all) do if (c.bound[id] or 0) >= total then n = n + 1 end end
  return n
end
ns.RegisterEvent("BAG_UPDATE_DELAYED", function() bagCache = { t = 0 } end)

-- ---------------------------------------------------------------- scan facts
function I.ScanInfo()
  local rec = ns.Store and ns.Store.Realm(false)
  local scanned = rec and tonumber(rec.scanned) or 0
  return { scanned = scanned, ageH = (scanned > 0) and math.max(0, (time() - scanned) / 3600) or nil,
           items = rec and next(rec.items) ~= nil }
end

function I.Money_Available()
  local m
  pcall(function() if type(GetMoney) == "function" then m = GetMoney() end end)
  if type(m) ~= "number" then
    local d = rawget(_G, "DecadesMarketDump")
    m = type(d) == "table" and type(d.meta) == "table" and tonumber(d.meta.money) or nil
  end
  return m
end

-- ---------------------------------------------------------------- messages and hooks
function I.Changed(tool) ns.Fire("TOOLS_CHANGED", tool) end

local function OnData(fresh)
  return function()
    Tools.Invalidate()
    for _, fn in ipairs(I.hooks) do
      local ok, err = pcall(fn, fresh)
      if not ok then ns.Fail("tools hook", err) end
    end
  end
end
ns.On("PRICES_CHANGED", OnData(true))
ns.On("DUMP_DONE", OnData(false))
ns.On("LEDGER_CHANGED", function() Tools.Invalidate() end)
ns.On("SETTINGS_CHANGED", function() Tools.Invalidate() end)
ns.On("TOOLS_RESET", function() Tools.Invalidate() end)
ns.On("DB_READY", function() State() end)

-- ---------------------------------------------------------------- public: settings
function Tools.Setting(key, value)
  local st = State()
  if not st then return nil end
  if value ~= nil then
    st.settings[key] = value
    Tools.Invalidate()
    I.Changed("settings")
  end
  return st.settings[key]
end

-- Tools.Status() -> what the tools currently rest on (for a footer line in the window)
function Tools.Status()
  local si = I.ScanInfo()
  local rp = Tools.RecipeSources and Tools.RecipeSources() or {}
  return { scanned = si.scanned, ageH = si.ageH, hasStore = si.items and true or false,
           resetMode = Tools.Setting("resetMode"), recipeProviders = rp,
           errors = #ns.errors }
end

-- ---------------------------------------------------------------- printing for the slash commands
function I.Say(lines)
  for _, l in ipairs(lines) do ns.Print(l) end
end

function I.NotOk(r)
  return "|cffff9060" .. tostring(r.reason) .. "|r"
end

-- sub-commands register themselves with I.Slash so help stays in one table
-- Every tool command also opens its window page: a trailing word "window" (alone, or after the usual
-- arguments) shows the page in the window. WINDOW_PAGE maps a command to the page it opens; /dm sellers
-- opens the item card of the item it is given.
local WINDOW_PAGE = { snipe = "sniper", reset = "reset", list = "lists", post = "sell", undercut = "auctions",
                      craft = "craft", portfolio = "portfolio", sellers = "card", flips = "flips", smart = "sell", craftflip = "flips",
                      invest = "invest" }
function I.Slash(sub, fn, help)
  local page = WINDOW_PAGE[sub]
  if page then help = (help or sub) .. "  [add 'window' to open its page]" end
  ns.RegisterSlash(sub, function(rest)
    rest = rest or ""
    local base, flag = rest:match("^(.-)%s*(%a*)$")
    if page and string.lower(flag or "") == "window" and (base == "" or base:match("%s$") == nil) then
      local arg = base or ""
      if arg ~= "" and page ~= "card" then
        local ok, err = pcall(fn, arg)
        if not ok then ns.Fail("/dm " .. sub, err) end
      end
      if ns.UI then
        if page == "card" then
          local id = I.ParseItem(arg)
          if id and ns.UI.ShowItem then ns.UI.ShowItem(id) else ns.Print("usage: /dm sellers <item> window") end
        elseif ns.UI.Show then
          ns.UI.Show(page)
        end
      end
      return
    end
    local ok, err = pcall(fn, rest)
    if not ok then ns.Fail("/dm " .. sub, err) end
  end, help)
end

if ns.db then State() end
