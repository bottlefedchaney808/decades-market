-- ToolsBuy.lua -- buying from the auction house. The only place in the addon that buys.
--
-- A BASKET is what the Buy panel works through: lines of { item, units wanted, highest unit price (the cap) }.
-- Every page that recommends a purchase hands its numbers over (Sniper: units and "buy up to"; Resets: the
-- clear-to depth; Shopping lists: want and cap; Craft: a recipe and a number of PACKS, one pack being the
-- materials for one craft). Nothing is bought from the scan: a scan has no auction IDs and is minutes old, so
-- every line is first SEARCHED live, and only listings at or under the cap are ever bought.
--
-- Tools.BuyStart(spec)      replaces the basket (spec below) and searches its first line when it can
-- Tools.BuyState()          the basket with each line's live numbers, and what the main button would do now
-- Tools.BuyCheck()          what the main button would do now, and why not (sends nothing)
-- Tools.BuyStep()           does it: search, start a commodity purchase, confirm it, or buy one item auction.
--                           Buying must come from a button click (the client only accepts it from a real click);
--                           one call does one step.
-- Tools.BuyRelease(why)     drops a commodity price the house is holding for us (CancelCommoditiesPurchase)
-- Tools.BuySetPacks(n), Tools.BuySetLine(i, qty, cap), Tools.BuySelect(i), Tools.BuySkip(), Tools.BuyUseBags(on),
-- Tools.BuyClear(), Tools.BuyLog(limit), Tools.BuyCap(id)
--
-- Evidence for the calls: Auctionator 346 on this client (Source_ModernAH\Tabs\Buying\Commodity\Mixins\Main.lua,
-- Dialogs.lua, Tabs\Buying\Item\Mixins\Dialog.lua, Tabs\Selling\Mixins\ConfirmDropDown.lua):
--   * a commodity: C_AuctionHouse.StartCommoditiesPurchase(itemID, quantity) asks the house for a price;
--     COMMODITY_PRICE_UPDATED(unitPrice, totalPrice) answers (COMMODITY_PRICE_UNAVAILABLE when the listings are
--     gone); ConfirmCommoditiesPurchase(itemID, quantity) from a second click buys; COMMODITY_PURCHASE_SUCCEEDED /
--     COMMODITY_PURCHASE_FAILED report it. CancelCommoditiesPurchase() drops a price that is not confirmed:
--     Auctionator calls it whenever its dialog hides. We do the same (panel hidden, house closed, a new basket,
--     a price over the cap, a price left unconfirmed for BUY_QUOTE_KEEP seconds). This is the 2.5.4 lesson: a
--     half-finished request nobody released kept the house busy until logout.
--   * an item: C_AuctionHouse.PlaceBid(auctionID, buyoutAmount) with the buyoutAmount the search reported.
--     The amount sent is what is paid, so a unit price is that amount divided by the auction's quantity.
--   * the live rows: SendSearchQuery(itemKey, sorts, false), then COMMODITY_SEARCH_RESULTS_UPDATED(itemID) or
--     ITEM_SEARCH_RESULTS_UPDATED(itemKey), read with Get*SearchResultInfo. Rows holding our own auctions
--     (containsOwnerItem / containsAccountItem) are never counted or bought.
-- NOT proven on this client: which event reports a finished item buyout. 2.7.2 takes the answers TradeSkillMaster
-- 4.15.9 waits for on this client (its toc lists 16001; LibTSMWoW API\AuctionHouseWrapper.lua, API_EVENT_INFO.PlaceBid):
-- BIDS_UPDATED, AUCTION_CANCELED (for our auction, or with no ID), the system line ERR_AUCTION_BID_PLACED, plus the
-- "you won" line / AuctionWon notification and the 2.6.0 signals (AUCTION_HOUSE_PURCHASE_COMPLETED, the money
-- leaving). A refusal is one of the error lines TSM lists (REFUSALS below), at once; any other error line still
-- waits BUY_ERROR_GRACE for the gold. With none of them within BUY_CONFIRM_TIMEOUT the line says "no answer, check
-- your mailbox" and nothing is counted. Every answer is traced ("buy answer"), so the live test shows which one came.
-- A held commodity price lasts as long as C_AuctionHouse.GetQuoteDurationRemaining() says (TSM reads it on this
-- client), less BUY_QUOTE_MARGIN; BUY_QUOTE_KEEP only when the client says nothing.
-- Bought goods go to the mailbox, not the bags.
--
-- 2.7.0, item VERSIONS: a line may name one version of an item (vkey, vname: "Cruelian Ring of the Boar", see
-- Util.VersionKey). Its live rows are only the auctions whose own itemLink has that version key, so a cheaper
-- "of the Monkey" is never bought for it. A line is identified by its key (l.key: the itemID, or "id:vkey"), and
-- the live rows and the flight carry that key, so two versions of one item can share a basket.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max

local function AH() return rawget(_G, "C_AuctionHouse") end
local function Now() return (type(GetTime) == "function" and GetTime()) or time() end
local function Trace(e, a, b) if I.PostTrace then I.PostTrace("buy " .. e, a, b) end end

local function Money()
  local m
  pcall(function() if type(GetMoney) == "function" then m = GetMoney() end end)
  return type(m) == "number" and m or nil
end

-- ---------------------------------------------------------------- state
local basket = nil   -- { title, source, recipe, outId, outQty, packs, useBags, lines = { line }, cur, spent, made }
-- line = { id, per (units per pack, recipe lines), qty (units to buy at auction), max (cap per unit), min (floor per unit), userMax,
--          bought, spent, vendor (units a merchant sells cheaper), vendorPrice, scanCost, approx, noPrice, note, unknown }
local results = {}   -- [itemID] = { t, kind = "commodity"|"item", full, rows = { { p = unit, q, a = auctionID, amt, mine } } }
local flight = nil   -- { kind = "search"|"quote"|"confirm"|"bid", id, token, t0, ... }
local quote = nil    -- { id, qty, unit, total, t, token }
local tried = {}     -- [auctionID] = true: a buyout was sent for it in this session
local token = 0
local autoPending = false
local panelShown = false   -- the automatic look-up only runs while the Buy panel is on screen

function I.BuyBusy() return flight ~= nil or quote ~= nil end

local function Changed() I.Changed("buy") end

local function LineOf(key)
  if not basket then return nil end
  for i, l in ipairs(basket.lines) do if l.key == key then return l, i end end
  return nil
end

local function KeyOf(id, vkey)
  if vkey ~= nil and vkey ~= "" then return id .. ":" .. vkey end
  return id
end

local function LineName(l) return l.vname or I.Name(l.id) end

local function Need(l) return max(0, (l.qty or 0) - (l.bought or 0)) end

local function HeldInBags(id)
  local free = (I.Bags() or {})[id] or 0
  return free + (I.BagsBound(id) or 0)
end

-- Tools.BuyCap(id) -> the default cap for an item bought on its own: the market price of the last scan
-- (the price covering the cheapest 15% of listed units), else the cheapest listing, else any known price.
function Tools.BuyCap(id, vkey)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  if vkey then
    local vb = I.VersionBook(id, vkey)
    if vb then return vb.market or vb.cheapest end
    local v = ns.Data.Version(id, vkey)
    return v and (v.market or v.min) or nil
  end
  local book = I.Book(id)
  if book then return book.market or book.cheapest end
  return ns.Data.Price(id)
end

-- ---------------------------------------------------------------- recipe baskets (packs)
-- One pack is the materials for one craft. For n packs each material is planned the way Craft to vendor plans it
-- (Tools.MaterialPlan: the scanned listings cheapest first while they are not dearer than a merchant, the merchant
-- for the rest). The cap is the dearest scanned listing that plan reaches, plus BUY_CAP_SLACK for small moves,
-- and never above what a merchant charges. Units in the bags are taken off first when "use bags" is on.
local function PlanRecipe()
  local b = basket
  for _, l in ipairs(b.lines) do
    local total = l.per * b.packs
    local have = b.useBags and HeldInBags(l.id) or 0
    local want = max(0, total - have)
    l.total, l.have = total, have
    local m = Tools.MaterialPlan and Tools.MaterialPlan(l.id, want) or nil
    l.vendor, l.vendorPrice, l.approx, l.noPrice = 0, ns.Data.VendorBuy(l.id), nil, nil
    if want == 0 then
      l.qty, l.scanCost = 0, 0
    elseif m then
      l.qty = (m.ah or 0) + (m.estimated or 0)
      l.vendor, l.scanCost, l.approx = m.vendor or 0, m.cost, m.approx
      if not l.userMax then
        local top = m.ahMax
        if (m.estimated or 0) > 0 then
          local book = I.Book(l.id)
          local est = book and (book.market or book.cheapest) or ns.Data.Price(l.id)
          if est and (not top or est > top) then top = est end
        end
        l.max = top and ceil(top * (1 + K.BUY_CAP_SLACK)) or nil
        if l.max and l.vendorPrice and l.max > l.vendorPrice then l.max = l.vendorPrice end
      end
    else
      -- no price anywhere: the player types a cap before anything can be bought
      l.qty = want
      if not l.userMax then l.max = nil end
    end
    if not l.max then l.noPrice = true end
  end
end

-- ---------------------------------------------------------------- basket
local function FirstOpen(from)
  if not basket then return nil end
  for i = from or 1, #basket.lines do
    if Need(basket.lines[i]) > 0 and basket.lines[i].max then return i end
  end
  for i = 1, (from or 1) - 1 do
    if Need(basket.lines[i]) > 0 and basket.lines[i].max then return i end
  end
  return nil
end

local Release, Auto

-- spec = { title, source, lines = { { id, qty, max } }, recipe (id), packs, useBags (default true for a recipe) }
-- A recipe spec builds its lines from the recipe's materials; plain lines need an id and take qty 1 and the
-- default cap (Tools.BuyCap) when those are missing.
function Tools.BuyStart(spec)
  spec = type(spec) == "table" and spec or {}
  -- a purchase still waiting for its answer belongs to this basket: a new one would lose it
  if flight and (flight.kind == "confirm" or flight.kind == "bid") then return I.Fail("buying") end
  if quote or (flight and (flight.kind == "quote" or flight.kind == "search")) then Release("new basket") end
  local b = { title = spec.title, source = spec.source, packs = 1, useBags = spec.useBags ~= false, lines = {}, spent = 0 }
  if spec.recipe then
    local r = Tools.Recipe and Tools.Recipe(spec.recipe)
    if type(r) ~= "table" or type(r.reagents) ~= "table" or #r.reagents == 0 then return I.Fail("norecipes") end
    b.recipe, b.outId, b.outQty = r.id, r.out, r.outQty or 1
    b.packs = max(1, min(K.BUY_PACKS_MAX, floor(tonumber(spec.packs) or 1)))
    b.title = b.title or ("Materials for " .. I.Name(r.out))
    for _, rg in ipairs(r.reagents) do
      b.lines[#b.lines + 1] = { id = rg.id, key = rg.id, per = rg.qty, bought = 0, spent = 0 }
    end
  else
    for _, x in ipairs(spec.lines or {}) do
      local id = ns.Util.ItemID(x.id)
      if id and #b.lines < K.BUY_LINES_MAX then
        local qty = max(1, floor(tonumber(x.qty) or 1))
        local vkey = (type(x.vkey) == "string" and x.vkey ~= "") and x.vkey or nil
        local cap = tonumber(x.max)
        cap = cap and cap >= 1 and floor(cap) or Tools.BuyCap(id, vkey)
        local floorP = tonumber(x.min)
        floorP = floorP and floorP >= 1 and floor(floorP) or nil
        b.lines[#b.lines + 1] = { id = id, key = KeyOf(id, vkey), vkey = vkey, vname = vkey and x.vname or nil,
                                  qty = qty, max = cap and floor(cap) or nil, min = floorP, userMax = tonumber(x.max) and true or nil,
                                  noPrice = cap == nil or nil, bought = 0, spent = 0, note = x.note }
      end
    end
    if #b.lines == 0 then return I.Fail("noitem") end
    b.title = b.title or (#b.lines == 1 and LineName(b.lines[1]) or (#b.lines .. " items"))
  end
  basket = b
  if b.recipe then PlanRecipe() end
  b.cur = FirstOpen(1) or 1
  Trace("basket", b.title, #b.lines)
  Changed()
  Auto()
  return { ok = true, lines = #b.lines }
end

function Tools.BuyClear()
  if flight and (flight.kind == "confirm" or flight.kind == "bid") then return I.Fail("buying") end
  if quote or (flight and (flight.kind == "quote" or flight.kind == "search")) then Release("cleared") end
  basket = nil
  Changed()
  return { ok = true }
end

function Tools.BuySetPacks(n)
  if not basket or not basket.recipe then return I.Fail("nobasket") end
  n = floor(tonumber(n) or basket.packs)
  n = max(1, min(K.BUY_PACKS_MAX, n))
  if quote then Release("packs changed") end
  basket.packs = n
  PlanRecipe()
  if not (basket.cur and Need(basket.lines[basket.cur]) > 0) then basket.cur = FirstOpen(1) or basket.cur end
  Changed()
  Auto()
  return { ok = true, packs = n }
end

function Tools.BuyUseBags(on)
  if not basket or not basket.recipe then return I.Fail("nobasket") end
  basket.useBags = on and true or false
  if quote then Release("bags changed") end
  PlanRecipe()
  basket.cur = FirstOpen(1) or basket.cur
  Changed()
  return { ok = true }
end

-- qty: units to buy at auction on this line (nil keeps it); cap: highest unit price (nil keeps it)
function Tools.BuySetLine(i, qty, cap)
  local l = basket and basket.lines[i]
  if not l then return I.Fail("nobasket") end
  if quote and quote.id == l.id then Release("line changed") end
  qty, cap = tonumber(qty), tonumber(cap)
  if qty then l.qty = max(0, floor(qty)) end
  if cap and cap >= 1 then l.max, l.userMax, l.noPrice = floor(cap), true, nil end
  Changed()
  return { ok = true }
end

function Tools.BuySelect(i)
  if not basket or not basket.lines[i] then return I.Fail("nobasket") end
  if basket.cur ~= i and quote then Release("line changed") end
  basket.cur = i
  Changed()
  Auto()
  return { ok = true }
end

function Tools.BuySkip()
  if not basket then return I.Fail("nobasket") end
  if quote then Release("skipped") end
  local nxt = FirstOpen((basket.cur or 0) + 1)
  if nxt == basket.cur then nxt = nil end
  basket.cur = nxt or basket.cur
  Changed()
  Auto()
  return { ok = true, moved = nxt ~= nil }
end

-- ---------------------------------------------------------------- live rows
local function Owned(r) return (r.containsOwnerItem or r.containsAccountItem) and true or nil end

local function ReadResults(id, itemKey, vkey)
  local A = AH()
  local rows, kind, full = {}, nil, nil
  local skipped = 0   -- auctions of other versions of the item (lines for one version only)
  local okC, nC = pcall(A.GetNumCommoditySearchResults, id)
  if okC and type(nC) == "number" and nC > 0 then
    kind = "commodity"
    for i = 1, min(nC, K.BUY_ROWS_MAX) do
      local ok, r = pcall(A.GetCommoditySearchResultInfo, id, i)
      if ok and type(r) == "table" and tonumber(r.unitPrice) and tonumber(r.quantity) and r.quantity > 0 then
        local q, mine = r.quantity, Owned(r)
        -- a level holding some of our own units: the others at that price are still buyable (numOwnerItems
        -- says how many are ours; without it the whole level is left alone, as before)
        local own = tonumber(r.numOwnerItems)
        if mine and r.containsOwnerItem and not r.containsAccountItem and own and own > 0 and own < q then
          q, mine = q - own, nil
        end
        rows[#rows + 1] = { p = r.unitPrice, q = q, a = r.auctionID, mine = mine }
      end
    end
    if A.HasFullCommoditySearchResults then
      local ok, f = pcall(A.HasFullCommoditySearchResults, id)
      full = ok and f == true
    end
  else
    local key = itemKey
    if not key then
      local ok, k = pcall(A.MakeItemKey, id)
      key = ok and k or nil
    end
    local okI, nI = false, 0
    if key then okI, nI = pcall(A.GetNumItemSearchResults, key) end
    if okI and type(nI) == "number" and nI > 0 then
      kind = "item"
      for i = 1, min(nI, K.BUY_ROWS_MAX) do
        local ok, r = pcall(A.GetItemSearchResultInfo, key, i)
        local q = ok and type(r) == "table" and tonumber(r.quantity) or nil
        local amt = ok and type(r) == "table" and tonumber(r.buyoutAmount) or nil
        -- a row without a buyout can only be bid on: never bought here
        if q and q > 0 and amt and amt > 0 and r.auctionID then
          local rk, rname = ns.Util.VersionKey(r.itemLink)
          -- a line for one version takes only auctions of exactly that version; an auction without a link is
          -- never assumed to be it
          if vkey == nil or rk == vkey then
            rows[#rows + 1] = { p = ceil(amt / q), q = q, a = r.auctionID, amt = amt, mine = Owned(r), nm = rname, vk = rk }
          else
            skipped = skipped + 1
          end
        end
      end
      if A.HasFullItemSearchResults then
        local ok, f = pcall(A.HasFullItemSearchResults, key)
        full = ok and f == true
      end
    end
  end
  table.sort(rows, function(x, y) if x.p ~= y.p then return x.p < y.p end return (x.a or 0) < (y.a or 0) end)
  return { t = Now(), kind = kind or "none", full = full, rows = rows, otherVersions = skipped }
end

-- 2.10.0: Live Sniper reads a confirm search the same way (I.ReadSearchResults(id, itemKey) -> { kind, full, rows })
I.ReadSearchResults = function(id, itemKey) return ReadResults(id, itemKey, nil) end

-- what the live rows offer a line: units to buy now and what they cost, everything at or under the cap
local function Live(l)
  local res = results[l.key]
  if not res then return nil end
  local need, cap = Need(l), l.max or 0
  local floorP = l.min
  -- all*: the whole need bought cheapest first across every price level, the cap ignored (what "Buy all" pays):
  -- allUnits (less than need when not that many are listed), allCost, allTop (the dearest unit price it reaches).
  -- A floor (one price level) keeps "Buy all" inside that band, so it cannot pull cheaper or dearer listings.
  local out = { kind = res.kind, age = Now() - res.t, under = 0, units = 0, cost = 0, cheapest = nil, full = res.full,
                otherVersions = res.otherVersions, allUnits = 0, allCost = 0, allTop = nil }
  for _, r in ipairs(res.rows) do
    if not r.mine and not (r.a and tried[r.a] and res.kind == "item") then
      if not out.cheapest then out.cheapest = r.p end
      local above = (not floorP or r.p >= floorP)
      local forAll = above and (not floorP or r.p <= cap)
      if forAll and out.allUnits < need then
        local take = (res.kind == "commodity") and min(r.q, need - out.allUnits) or r.q
        out.allUnits = out.allUnits + take
        out.allCost = out.allCost + ((res.kind == "commodity") and take * r.p or (r.amt or r.p * r.q))
        out.allTop = r.p
      end
      if above and r.p <= cap then
        out.under = out.under + r.q
        if res.kind == "commodity" then
          local take = min(r.q, need - out.units)
          if take > 0 then out.units, out.cost = out.units + take, out.cost + take * r.p end
        elseif not out.auction and need > 0 then
          out.auction = r   -- the cheapest buyable auction in the band: one per click
          out.units, out.cost = r.q, r.amt
        end
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------- gates
local function Gate()
  local A = AH()
  if type(A) ~= "table" or type(A.SendSearchQuery) ~= "function" or type(A.MakeItemKey) ~= "function"
    or type(A.StartCommoditiesPurchase) ~= "function" or type(A.ConfirmCommoditiesPurchase) ~= "function"
    or type(A.PlaceBid) ~= "function" or type(A.GetNumCommoditySearchResults) ~= "function"
    or type(A.GetNumItemSearchResults) ~= "function" then
    return "noapi"
  end
  if not (I.AuctionHouseOpen and I.AuctionHouseOpen()) then return "ahclosed" end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return "scanning" end
  if I.SellBusy and I.SellBusy() then return "posting" end
  local ss = Tools.SellersState and Tools.SellersState()
  if type(ss) == "table" and ss.pending then return "pending" end
  -- 2.9.0: a cancel's answer (AUCTION_CANCELED) would read as a buyout's answer, so the two are never out together
  if I.CancelPending and I.CancelPending() then return "cancelling" end
  if type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok and ready == false then return (I.HouseStuck and I.HouseStuck()) and "stuck" or "throttled" end
  end
  -- 2.9.0: another addon's (or the game frame's) request still waiting: ours would queue behind it
  local ff = I.ForeignFail and I.ForeignFail()
  if ff then return "foreign", ff.reason end
  return nil
end

-- ---------------------------------------------------------------- the main button
local function Say(c, label, sentence) c.label, c.sentence = label, sentence return c end

-- the most a "Buy all" quote may come to: what the search showed for all of it, plus BUY_QUOTE_DRIFT
local function Budget(cost, qty) return floor(cost * (1 + K.BUY_QUOTE_DRIFT) + qty) end

-- the "Buy all" offer: more of the line's need is listed than the cap reaches. { units, cost, top, short } or nil
local function AllOffer(l, live)
  if not live or not live.allTop or live.allUnits <= live.units then return nil end
  return { units = live.allUnits, cost = live.allCost, top = live.allTop, short = max(0, Need(l) - live.allUnits) }
end

-- one sentence on what the whole need costs across every price level
local function AllSentence(l, live, all)
  local s = string.format("%s %d cost %s (about %s each, the dearest %s).",
    all.short == 0 and "All" or (live.full == false and "The first" or "The only"), all.units, I.Money(all.cost), I.Money(floor(all.cost / all.units + 0.5)), I.Money(all.top))
  if live.kind == "commodity" then
    return s .. string.format(" Buy all asks the house for all of them at once, up to %s; your cap stays as it is.", I.Money(Budget(all.cost, all.units)))
  end
  return s .. " Raise the cap to buy past it."
end

-- Tools.BuyCheck() -> { ok, reason, reasonKey, action = "search"|"buy"|"confirm"|"bid"|"wait"|"done"|"none",
--   label (the button's words), sentence, line (index), id, qty, cost, unit, live }. Sends nothing.
-- 2.9.0: a search is refused ("searchlimit") while the house's search budget (I.SearchBudget) is spent.
local Check
function Tools.BuyCheck()
  local c = Check()
  if c.ok and c.action == "search" and I.SearchLimitFail then
    local f = I.SearchLimitFail()
    if f then
      f.action, f.line, f.id, f.key, f.live, f.all, f.label = "none", c.line, c.id, c.key, c.live, c.all, "Wait to search"
      return f
    end
  end
  return c
end
Check = function()
  if not basket then return I.Fail("nobasket") end
  if quote then
    local _, i = LineOf(quote.line)
    local c = { ok = true, action = "confirm", line = i, id = quote.id, qty = quote.qty, cost = quote.total, unit = quote.unit, rev = quote.rev }
    local moved = ""
    if quote.expected and quote.expected > 0 and quote.total > quote.expected * (1 + K.BUY_QUOTE_DRIFT) + quote.qty then
      moved = string.format(" (+%.1f%%)", (quote.total / quote.expected - 1) * 100)
    end
    local s = string.format("The auction house holds %d x %s for you at about %s each, %s in all. Click Confirm to buy, or Cancel.",
      quote.qty, I.Name(quote.id), I.Money(quote.unit), I.Money(quote.total))
    if moved ~= "" then
      s = string.format("The price moved since the search: the house asks %s for %d, the search showed %s. %s",
        I.Money(quote.total), quote.qty, I.Money(quote.expected), "Click Confirm to pay it, or Cancel.")
    end
    if quote.houseLeft and quote.expires then
      s = s .. string.format(" The house holds this price for %ds more.", max(0, floor(quote.expires - Now())))
    end
    return Say(c, string.format("Confirm: %d for %s%s", quote.qty, I.Money(quote.total), moved), s)
  end
  if flight then
    local f = I.Fail("buying")
    f.action = "wait"
    f.label = (flight.kind == "search") and "Searching..." or "Waiting for the auction house..."
    return f
  end
  local i = basket.cur
  local l = i and basket.lines[i]
  if not l or Need(l) == 0 then
    local nxt = FirstOpen(1)
    if not nxt then
      local c = { ok = true, action = "done" }
      local missing = 0
      for _, x in ipairs(basket.lines) do if Need(x) > 0 and not x.max then missing = missing + 1 end end
      if missing > 0 then
        local f = I.Fail("nocap")
        f.action, f.label = "none", "Set a price cap"
        return f
      end
      return Say(c, "All bought", "Every line is bought. Purchases arrive in your mailbox.")
    end
    i, l = nxt, basket.lines[nxt]
    basket.cur = nxt
  end
  if not l.max then
    local f = I.Fail("nocap")
    f.action, f.line, f.id, f.label = "none", i, l.id, "Set a price cap"
    return f
  end
  if l.unknown then
    local c = { ok = true, action = "ack", line = i, id = l.id }
    return Say(c, "Check the mailbox, then click to go on",
      (l.note or "The last purchase on this line was never reported.") .. " Click once you have looked; nothing is bought by that click.")
  end
  local gate, gateText = Gate()
  if gate then
    local f = I.Fail(gate)
    if gateText then f.reason = gateText end
    f.action, f.line, f.id = "none", i, l.id
    f.label = gate == "ahclosed" and "Open the auction house" or "Buy"
    return f
  end
  local live = Live(l)
  local c = { ok = true, line = i, id = l.id, key = l.key, live = live }
  if not live or live.age > K.BUY_RESULTS_FRESH then
    c.action = "search"
    return Say(c, "Search: " .. LineName(l), "Asks the auction house what is listed right now (one search request).")
  end
  c.all = AllOffer(l, live)
  if live.units == 0 then
    c.action = "search"
    local s
    if l.min and live.cheapest and not c.all then
      s = string.format("Nothing is listed at %s. The cheapest is %s. Cheaper listings are left alone.",
        I.Money(l.min), I.Money(live.cheapest))
    elseif live.cheapest and c.all then
      s = string.format("Nothing is listed at or under your cap of %s. %s", I.Money(l.max), AllSentence(l, live, c.all))
    elseif live.cheapest then
      s = string.format("Nothing is listed at or under your cap of %s; the cheapest is %s. Raise the cap, skip this line, or search again later.",
        I.Money(l.max), I.Money(live.cheapest))
    elseif l.vkey and (live.otherVersions or 0) > 0 then
      s = string.format("None of %s is listed at the moment; the search found %d auction(s) of other versions of this item and buys none of them. Skip this line or search again later.",
        LineName(l), live.otherVersions)
    else
      s = "The search found none of this listed. Skip this line or search again later. (Gear with a random suffix may not be found by this search; check the auction house's own Browse tab for it.)"
    end
    return Say(c, "Search again", s)
  end
  local money = Money()
  if money and money < live.cost then
    local f = I.Fail("nogold", string.format("(it costs %s)", I.Money(live.cost)))
    f.action, f.line, f.id, f.label, f.live = "none", i, l.id, "Not enough gold", live
    return f
  end
  if live.kind == "commodity" then
    c.action, c.qty, c.cost = "buy", live.units, live.cost
    local s = string.format("Asks the house for the price of %d, about %s each. Nothing is bought until you click Confirm.", live.units, I.Money(floor(live.cost / live.units + 0.5)))
    if c.all then
      s = string.format("Only %d of %d are at or under your cap of %s (%s). %s", live.units, Need(l), I.Money(l.max), I.Money(live.cost), AllSentence(l, live, c.all))
    end
    if l.min and l.min == l.max then
      s = s .. string.format(" Only listings at %s. Cheaper ones are left alone.", I.Money(l.min))
    elseif l.min then
      s = s .. string.format(" Only listings from %s up to the cap.", I.Money(l.min))
    end
    return Say(c, string.format("Buy %d for %s", live.units, I.Money(live.cost)), s)
  end
  local a = live.auction
  c.action, c.qty, c.cost, c.unit, c.auction = "bid", a.q, a.amt, a.p, a.a
  -- the auction's own name ("... of the Boar"), so the player sees which version the click buys
  local what = a.nm and (" x " .. a.nm) or ""
  return Say(c, a.q > 1 and string.format("Buy %d (one auction) for %s", a.q, I.Money(a.amt)) or string.format("Buy 1 for %s", I.Money(a.amt)),
    string.format("Buys the cheapest listing at or under your cap with one click: %d%s for %s (%s each). This is not a commodity, so each auction is its own click.",
      a.q, what, I.Money(a.amt), I.Money(a.p)))
end

-- ---------------------------------------------------------------- the steps
local function Search(l)
  local A = AH()
  local okK, key = pcall(A.MakeItemKey, l.id)
  if not okK or not key then return I.Fail("noapi") end
  token = token + 1
  local my = token
  flight = { kind = "search", id = l.id, line = l.key, vkey = l.vkey, token = my, t0 = Now(), key = key, more = 0,
             deadline = Now() + K.BUY_SEARCH_TIMEOUT }
  if I.NoteRequest then I.NoteRequest("search for " .. LineName(l)) end
  local ok, err = pcall(A.SendSearchQuery, key, { { sortOrder = 0, reverseSort = false } }, false)
  Trace("search", l.id, ok and "sent" or tostring(err))
  if not ok then
    flight = nil
    Changed()
    return I.Fail("noapi", "(" .. tostring(err) .. ")")
  end
  -- 2.9.0: the deadline moves with each part of the answer and each database-error line (see UI_ERROR_MESSAGE)
  local function Wait()
    if not (flight and flight.token == my) then return end
    if Now() < flight.deadline - 0.05 then ns.After(flight.deadline - Now(), Wait) return end
    -- no answer: keep whatever the client holds for the item
    local waited = Now() - flight.t0
    results[l.key] = ReadResults(l.id, key, l.vkey)
    flight = nil
    l.snote = "The auction house did not answer the search; the numbers shown are what the client held."
    Trace("search timeout", l.id, string.format("%.1fs", waited))
    Changed()
  end
  ns.After(K.BUY_SEARCH_TIMEOUT, Wait)
  Changed()
  return { ok = true, action = "search", sent = true }
end

local function Done(success, why)
  local f = flight
  if not f then return end
  flight = nil
  local l = LineOf(f.line or f.id)
  if success then
    local cost = f.total or f.amt or 0
    if l then
      l.bought, l.spent, l.note, l.unknown = (l.bought or 0) + f.qty, (l.spent or 0) + cost, nil, nil
    end
    if basket then basket.spent = (basket.spent or 0) + cost end
    local st = I.State()
    if st then
      local logT = I.Sub(st.buyLog, I.Realm())
      logT[#logT + 1] = { t = time(), i = f.id, q = f.qty, c = cost, k = f.kind == "bid" and "item" or "commodity",
                          s = basket and basket.title or nil, cap = l and l.max or nil, v = l and l.vname or nil }
      while #logT > K.BUY_LOG_MAX do table.remove(logT, 1) end
    end
    -- the rows we bought are gone: take them off the live copy
    local res = results[f.line or f.id]
    if res then
      if f.kind == "bid" then
        for k = #res.rows, 1, -1 do if res.rows[k].a == f.auctionID then table.remove(res.rows, k) end end
      else
        local left = f.qty
        for _, r in ipairs(res.rows) do
          if left <= 0 then break end
          if not r.mine and r.p <= (f.cap or math.huge) and (not f.floor or r.p >= f.floor) then
            local take = min(r.q, left)
            r.q, left = r.q - take, left - take
          end
        end
        for k = #res.rows, 1, -1 do if res.rows[k].q <= 0 then table.remove(res.rows, k) end end
        res.t = 0   -- a commodity book moves as it is bought: search again before the next purchase
      end
    end
    ns.Print(string.format("Bought %d x %s for %s. It arrives in your mailbox.", f.qty, f.nm or (l and LineName(l)) or I.Name(f.id), I.Money(cost)))
    if basket and basket.source == "reset" and f.id and Tools.ResetLiveNoteBuy then Tools.ResetLiveNoteBuy(f.id) end
    Trace("bought", f.id .. " x" .. f.qty, cost)
    if basket and l and Need(l) == 0 then basket.cur = FirstOpen(1) or basket.cur end
  else
    if l then l.note = why end
    local res = results[f.line or f.id]
    if res then res.t = 0 end
    Trace("failed", f.id, why)
    if why then ns.Print(why) end
  end
  Changed()
  Auto()
end

-- the house's money check: whatever events this client sends, a purchase takes the gold
-- 2.7.2: how long the house holds a quoted price, in seconds (nil when the client lacks the call or says nothing)
local function QuoteLeft()
  local A = AH()
  if type(A) ~= "table" or type(A.GetQuoteDurationRemaining) ~= "function" then return nil end
  local ok, s = pcall(A.GetQuoteDurationRemaining)
  s = ok and tonumber(s) or nil
  if s and s > 0 then return s end
  return nil
end
-- -> seconds to hold the price, and what the house said (nil: it said nothing, BUY_QUOTE_KEEP is used)
local function QuoteKeep()
  local left = QuoteLeft()
  if not left then return K.BUY_QUOTE_KEEP, nil end
  return max(1, min(left - K.BUY_QUOTE_MARGIN, K.BUY_QUOTE_KEEP_MAX)), left
end

-- secret values (this client has issecretvalue) are never compared or printed
local function Secret(v)
  local f = rawget(_G, "issecretvalue")
  if type(f) ~= "function" then return false end
  local ok, r = pcall(f, v)
  return ok and r and true or false
end
local function SameText(a, b)
  if type(a) ~= "string" or type(b) ~= "string" or Secret(a) then return false end
  local ok, r = pcall(function() return a == b end)
  return ok and r
end
-- the error lines that mean the house refused a buyout or a commodity purchase (TSM 4.15.9, PlaceBid and
-- ConfirmCommoditiesPurchase on this client). A global the client lacks is skipped.
local REFUSALS = { "ERR_AUCTION_DATABASE_ERROR", "ERR_AUCTION_HIGHER_BID", "ERR_ITEM_NOT_FOUND", "ERR_AUCTION_BID_OWN",
                   "ERR_NOT_ENOUGH_MONEY", "ERR_ITEM_MAX_COUNT" }
local function Refusal(msg)
  for _, k in ipairs(REFUSALS) do
    if SameText(msg, rawget(_G, k)) then return k end
  end
  return nil
end

local function MoneyTaken(f)
  local now = Money()
  local paid = f.total or f.amt
  if not (now and f.moneyBefore and paid and paid > 0) then return false end
  return (f.moneyBefore - now) >= paid * 0.98
end

local function WaitFor(f, seconds)
  local my = f.token
  ns.After(seconds, function()
    if not flight or flight.token ~= my then return end
    if MoneyTaken(flight) then Done(true) return end
    local l = LineOf(flight.line or flight.id)
    if l then
      l.unknown = true
      l.note = "No answer from the auction house about that purchase. Check your mailbox before buying more of it."
    end
    Trace("no answer", flight.id, flight.kind)
    flight = nil
    local res = results[f.line or f.id]
    if res then res.t = 0 end
    Changed()
  end)
end

local function StartPurchase(c)
  local A = AH()
  token = token + 1
  flight = { kind = "quote", id = c.id, line = c.key or c.id, qty = c.qty, expected = c.cost, budget = c.budget, token = token, t0 = Now() }
  local l = LineOf(flight.line)
  flight.cap = l and l.max
  if l then l.note = nil end
  if I.NoteRequest then I.NoteRequest(string.format("price quote for %d x %s", c.qty, I.Name(c.id))) end
  local ok, err = pcall(A.StartCommoditiesPurchase, c.id, c.qty)
  Trace("start", c.id .. " x" .. c.qty, ok and c.cost or ("raised: " .. tostring(err)))
  if not ok then
    flight = nil
    Changed()
    return I.Fail("buyerror", "(" .. tostring(err) .. ")")
  end
  local my = token
  ns.After(K.BUY_QUOTE_TIMEOUT, function()
    if flight and flight.token == my and flight.kind == "quote" then
      Release("no price")
      local ln = LineOf(c.key or c.id)
      if ln then ln.note = "The auction house did not quote a price. Nothing was bought." end
      Changed()
    end
  end)
  Changed()
  return { ok = true, action = "buy", sent = true }
end

-- 2.12.0: any search since the quote was asked for spoils it (a search resets the house's commodity list). Decades
-- GuildOps v0.3.0 reads the house on its own (Sell this, its Buy list, My auctions); AHWatch.lua sees every caller.
local SPOILS = { SendSearchQuery = true, SendSellSearchQuery = true, SendBrowseQuery = true, RefreshCommoditySearchResults = true }
function I.QuoteSpoiledBy(since)
  if type(since) ~= "number" or not I.AHCalls then return nil end
  for _, x in ipairs(I.AHCalls(K.AHWATCH_KEEP or 50)) do
    if x.g >= since and SPOILS[x.api] then return x end
  end
  return nil
end

local function Confirm()
  local q = quote
  local A = AH()
  if not (AH() and I.AuctionHouseOpen and I.AuctionHouseOpen()) then
    Release("closed")
    return I.Fail("ahclosed")
  end
  local spoiled = I.QuoteSpoiledBy(q.g0 or q.t)
  if spoiled then
    Release("searched")
    local ln = LineOf(q.line)
    local who = I.WhoText and I.WhoText(spoiled.live and "live" or spoiled.who) or "another addon"
    if ln then ln.note = "Get a new price: " .. who .. " searched the auction house while this quote was open. Nothing was bought." end
    Changed()
    return I.Fail("foreign", string.format("(%s searched while the quote was open; nothing was bought, ask for a new price)", who))
  end
  local money = Money()
  if money and money < q.total then
    Release("no gold")
    return I.Fail("nogold", string.format("(it costs %s)", I.Money(q.total)))
  end
  quote = nil
  token = token + 1
  flight = { kind = "confirm", id = q.id, line = q.line, qty = q.qty, total = q.total, unit = q.unit, token = token, t0 = Now(), moneyBefore = money }
  local l = LineOf(q.line)
  -- a "Buy all" took units past the cap: Done takes them off the live rows whatever their price
  flight.cap = q.budget and math.huge or (l and l.max)
  flight.floor = l and l.min
  if I.NoteRequest then I.NoteRequest(string.format("purchase of %d x %s", q.qty, I.Name(q.id))) end
  local ok, err = pcall(A.ConfirmCommoditiesPurchase, q.id, q.qty)
  Trace("confirm", q.id .. " x" .. q.qty, ok and q.total or ("raised: " .. tostring(err)))
  if not ok then
    flight = nil
    pcall(A.CancelCommoditiesPurchase)
    Changed()
    return I.Fail("buyerror", "(" .. tostring(err) .. ")")
  end
  WaitFor(flight, K.BUY_CONFIRM_TIMEOUT)
  Changed()
  return { ok = true, action = "confirm", sent = true }
end

local function Bid(c)
  local A = AH()
  token = token + 1
  local bl = LineOf(c.key or c.id)
  local live = bl and Live(bl)
  flight = { kind = "bid", id = c.id, line = c.key or c.id, qty = c.qty, amt = c.cost, auctionID = c.auction, token = token, t0 = Now(),
             moneyBefore = Money(), nm = live and live.auction and live.auction.nm or nil }
  if bl then bl.note = nil end
  if I.NoteRequest then I.NoteRequest(string.format("buyout of %s for %s", (live and live.auction and live.auction.nm) or I.Name(c.id), I.Money(c.cost))) end
  local ok, err = pcall(A.PlaceBid, c.auction, c.cost)
  Trace("bid", c.id .. " a" .. tostring(c.auction), ok and c.cost or ("raised: " .. tostring(err)))
  if not ok then
    flight = nil
    Changed()
    return I.Fail("buyerror", "(" .. tostring(err) .. ")")
  end
  -- only a bid the client accepted is skipped for the rest of the session
  tried[c.auction] = true
  WaitFor(flight, K.BUY_CONFIRM_TIMEOUT)
  Changed()
  return { ok = true, action = "bid", sent = true }
end

-- Tools.BuySearchNow() -> searches the current line again even when its live rows are fresh (Search again)
function Tools.BuySearchNow()
  if not basket then return I.Fail("nobasket") end
  if quote or flight then return I.Fail("buying") end
  local l = basket.lines[basket.cur or 0]
  if not l then return I.Fail("nobasket") end
  local gate = Gate()
  if gate then return I.Fail(gate) end
  return Search(l)
end

-- Tools.BuyAll() -> for a commodity line, asks the house for the price of the line's whole need across every
-- price level, the cap set aside for this one purchase (the line's cap is not changed). The quote is accepted
-- only up to Budget(); Confirm is still a second click. From a click only.
function Tools.BuyAll()
  local c = Check()
  if not c.ok then return c end
  if c.action ~= "buy" and c.action ~= "search" then return c end
  local all = c.all
  if not all or not (c.live and c.live.kind == "commodity") then return I.Fail("noall") end
  local money = Money()
  if money and money < all.cost then return I.Fail("nogold", string.format("(it costs %s)", I.Money(all.cost))) end
  Trace("all", c.id .. " x" .. all.units, all.cost)
  return StartPurchase({ id = c.id, key = c.key, qty = all.units, cost = all.cost, budget = Budget(all.cost, all.units) })
end

-- Tools.BuyStep() -> BuyCheck's table, with sent = true when a request went out. From a button click only.
-- rev: the quote revision the panel showed when it was clicked. A Confirm is refused when the quote is not
-- the one on screen, or arrived or changed less than BUY_CONFIRM_GUARD seconds ago (quotes come back in
-- 0.1-0.25s, so the second click of a double-click on Buy would otherwise confirm a price nobody read).
function Tools.BuyStep(rev)
  local c = Tools.BuyCheck()
  if not c.ok then return c end
  if c.action == "search" then return Search(basket.lines[c.line])
  elseif c.action == "buy" then return StartPurchase(c)
  elseif c.action == "confirm" then
    if (rev ~= nil and rev ~= quote.rev) or (Now() - (quote.changed or 0)) < K.BUY_CONFIRM_GUARD then
      return I.Fail("quotechanged")
    end
    return Confirm()
  elseif c.action == "bid" then return Bid(c)
  elseif c.action == "ack" then
    local l = basket.lines[c.line]
    if l then l.unknown, l.note = nil, nil end
    Changed()
    Auto()
    return { ok = true, action = "ack" }
  end
  return c
end

-- Tools.BuyRelease(why) -> true when a held price was dropped. Safe to call at any time: it only touches a
-- commodity price the house is holding for us (or asked for), and a search that has not been answered.
Release = function(why)
  local A = AH()
  local dropped = false
  if quote or (flight and flight.kind == "quote") then
    if type(A) == "table" and type(A.CancelCommoditiesPurchase) == "function" then pcall(A.CancelCommoditiesPurchase) end
    Trace("release", why)
    quote = nil
    if flight and flight.kind == "quote" then flight = nil end
    dropped = true
  end
  if flight and flight.kind == "search" then flight = nil end
  if dropped then Changed() end
  return dropped
end
Tools.BuyRelease = function(why) return Release(why or "asked") end

-- a search for the current line when nothing stands in the way: never a purchase, only the look-up
Auto = function()
  if autoPending or not panelShown then return end
  autoPending = true
  ns.After(K.BUY_AUTO_DELAY, function()
    autoPending = false
    if not panelShown or not basket or quote or flight then return end
    local c = Tools.BuyCheck()
    -- 2.9.0: someone else's request or a spent search budget: look again once it has cleared, silently
    if not c.ok and (c.reasonKey == "foreign" or c.reasonKey == "searchlimit" or c.reasonKey == "cancelling") then
      local wait = 1
      if c.reasonKey == "searchlimit" and I.SearchBudget then wait = max(1, select(2, I.SearchBudget()) + 0.1) end
      ns.After(wait, function() Changed(); Auto() end)
      return
    end
    if c.ok and c.action == "search" then
      local l = basket.lines[c.line]
      local live = l and Live(l)
      -- searched and found nothing: wait for the player rather than asking again and again
      if live and live.age <= K.BUY_RESULTS_FRESH and live.units == 0 then return end
      Search(l)
    end
  end)
end

-- Tools.BuyPanelShown(on): the panel tells the engine when it is on screen. The automatic look-up of the current
-- line only runs while it is, so opening the auction house with the panel closed sends nothing.
-- 2.10.0: the Buy panel is on screen with a line still to buy. Live Sniper rests meanwhile, so its sweep never
-- sends a request between the player's search and their Buy click.
function I.BuyActive() return panelShown and basket ~= nil and FirstOpen(1) ~= nil end

function Tools.BuyPanelShown(on)
  panelShown = on and true or false
  if panelShown then Auto() end
end

-- ---------------------------------------------------------------- state for the panel
-- Tools.BuyState() -> nil | { title, source, recipe, outId, outQty, packs, useBags, cur, spent, check = BuyCheck(),
--   flight = { kind, seconds } | nil, quote = { id, qty, unit, total, seconds } | nil,
--   lines = { { id, per, total, have, qty, bought, spent, need, max, userMax, vendor, vendorPrice, scanCost,
--               approx, noPrice, note, unknown, live = Live() | nil, state = "done"|"vendor"|"nocap"|"open" } },
--   vendorLines (lines with merchant units), remaining (open lines) }
function Tools.BuyState()
  if not basket then return nil end
  local b = basket
  local out = { title = b.title, source = b.source, recipe = b.recipe, outId = b.outId, outQty = b.outQty, packs = b.packs,
                useBags = b.useBags, spent = b.spent, lines = {}, vendorLines = 0, remaining = 0 }
  out.check = Tools.BuyCheck()
  out.cur = b.cur
  if flight then out.flight = { kind = flight.kind, id = flight.id, seconds = Now() - flight.t0 } end
  if quote then out.quote = { id = quote.id, qty = quote.qty, unit = quote.unit, total = quote.total, seconds = Now() - quote.t, rev = quote.rev, budget = quote.budget,
                                left = quote.expires and max(0, quote.expires - Now()) or nil, houseLeft = quote.houseLeft } end
  for _, l in ipairs(b.lines) do
    local x = { id = l.id, key = l.key, vkey = l.vkey, vname = l.vname, per = l.per, total = l.total, have = l.have, qty = l.qty, bought = l.bought, spent = l.spent, need = Need(l),
                max = l.max, min = l.min, userMax = l.userMax, vendor = l.vendor or 0, vendorPrice = l.vendorPrice, scanCost = l.scanCost,
                approx = l.approx, noPrice = l.noPrice, note = l.note, snote = l.snote, unknown = l.unknown, live = Live(l) }
    if x.need == 0 then x.state = (x.vendor > 0) and "vendor" or "done"
    elseif not l.max then x.state = "nocap"
    else x.state = "open"; out.remaining = out.remaining + 1 end
    if x.vendor > 0 then out.vendorLines = out.vendorLines + 1 end
    out.lines[#out.lines + 1] = x
  end
  return out
end

function Tools.BuyLog(limit)
  local st = I.State()
  local out = {}
  local logT = st and st.buyLog and st.buyLog[I.Realm()] or nil
  if type(logT) ~= "table" then return out end
  for i = #logT, max(1, #logT - (limit or 50) + 1), -1 do out[#out + 1] = logT[i] end
  return out
end

-- ---------------------------------------------------------------- events
local function OnSearch(id, itemKey)
  if not flight or flight.kind ~= "search" or flight.id ~= id then return end
  local A = AH()
  local rec = ReadResults(id, itemKey or flight.key, flight.vkey)
  local l = LineOf(flight.line or id)
  -- an incomplete answer whose dearest row is still under the cap may hide more: ask for the rest
  if rec.full == false and flight.more < K.BUY_MAX_MORE and l then
    local last = rec.rows[#rec.rows]
    local under, listed = 0, 0
    for _, r in ipairs(rec.rows) do
      if not r.mine then
        listed = listed + r.q
        if r.p <= (l.max or 0) and (not l.min or r.p >= l.min) then under = under + r.q end
      end
    end
    -- more may hide under the cap, or (for "Buy all") the rows so far do not cover the need at any price
    if last and ((last.p <= (l.max or 0) and under < Need(l)) or (rec.kind == "commodity" and listed < Need(l))) then
      local fn = (rec.kind == "commodity") and A.RequestMoreCommoditySearchResults or A.RequestMoreItemSearchResults
      local ready = true
      if A.IsThrottledMessageSystemReady then
        local ok, r = pcall(A.IsThrottledMessageSystemReady)
        if ok and r == false then ready = false end
      end
      if fn and ready then
        flight.more = flight.more + 1
        flight.deadline = Now() + K.BUY_SEARCH_TIMEOUT
        local ok = pcall(fn, rec.kind == "commodity" and id or (itemKey or flight.key))
        if ok then results[flight.line or id] = rec; Changed(); return end
      end
    end
  end
  results[flight.line or id] = rec
  flight = nil
  if l then l.snote = nil end   -- a purchase note stays until the next buy click or a success
  Trace("results", id, string.format("%s %d rows%s", rec.kind, #rec.rows, rec.full == false and " partial" or ""))
  Changed()
end

ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", function(_, itemID) OnSearch(tonumber(itemID), nil) end)
ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED", function(_, itemID) OnSearch(tonumber(itemID), nil) end)
local function ItemEvent(_, key)
  local id = type(key) == "table" and tonumber(key.itemID) or tonumber(key)
  OnSearch(id, type(key) == "table" and key or nil)
end
ns.RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", ItemEvent)
ns.RegisterEvent("ITEM_SEARCH_RESULTS_ADDED", ItemEvent)

-- a held price is let go when its hold runs out (quote.expires); a re-quote that moved the expiry re-arms the timer
local function ArmQuoteExpiry(q)
  local my = q.token
  ns.After(max(0.1, (q.expires or Now()) - Now()), function()
    if not (quote and quote.token == my) then return end
    if quote.expires and Now() < quote.expires - 0.05 then ArmQuoteExpiry(quote) return end
    local key = quote.line
    Release("not confirmed")
    local ln = LineOf(key)
    if ln then ln.note = "The price was not confirmed in time and has been let go. Nothing was bought." end
    Changed()
  end)
end

-- A quote is tested against the line's cap as an AVERAGE (the house quotes a total for the whole quantity, so
-- that is the only per-unit test there is; some units may sit over the cap when the average does not), or, for a
-- "Buy all", against its budget. A total above what the search showed (the cheap units sold meanwhile) is HELD
-- and the Confirm button says how far it moved: 2.7.0 let it go and searched again, which shrank the quantity at
-- every try while the cheap units went on selling. A quote the house updates while it is held is tested again.
ns.RegisterEvent("COMMODITY_PRICE_UPDATED", function(_, unit, total)
  local f
  if flight and flight.kind == "quote" then f = flight
  elseif quote and not flight then f = quote   -- the house re-quoted a price it holds for us
  else return end
  unit, total = tonumber(unit), tonumber(total)
  if not total and unit then total = unit * f.qty end
  if not unit and total then unit = ceil(total / f.qty) end
  Trace(f == quote and "requote" or "quote", f.id .. " x" .. f.qty, tostring(total))
  local key = f.line or f.id
  local l = LineOf(key)
  local cap = f.cap or (l and l.max) or 0
  local money = Money()
  local over
  if not total then over = true
  elseif f.budget then over = total > f.budget
  else over = total > f.qty * cap end
  local floorP = l and l.min
  if not over and floorP and unit and unit < floorP then
    Release("under floor")
    if l then
      l.note = string.format("The house would buy cheaper listings first (about %s each, under this level's %s). Nothing was bought.",
        I.Money(unit), I.Money(floorP))
    end
    local res = results[key]
    if res then res.t = 0 end
    Changed()
    Auto()
    return
  end
  if over then
    Release(f.budget and "over budget" or "over cap")
    if l then
      if f.budget then
        l.note = string.format("The house asked %s for all %d, over the %s the search allowed for. Nothing was bought; searching again.",
          I.Money(total or 0), f.qty, I.Money(f.budget))
      else
        l.note = string.format("The house asked about %s each (%s for %d), over your cap of %s: cheaper units sold since the search. Nothing was bought; searching again (Buy all then shows what the whole amount costs).",
          I.Money(unit or 0), I.Money(total or 0), f.qty, I.Money(cap))
      end
    end
    local res = results[key]
    if res then res.t = 0 end
    Changed()
    Auto()
    return
  end
  if money and money < total then
    Release("no gold")
    if l then l.note = "You do not carry the " .. I.Money(total) .. " the house asks. Nothing was bought." end
    local res = results[key]
    if res then res.t = 0 end
    Changed()
    return
  end
  local keep, left = QuoteKeep()
  if f == quote then
    if total ~= quote.total then
      quote.unit, quote.total, quote.rev, quote.changed = unit, total, (quote.rev or 0) + 1, Now()
    end
    -- a re-quote may come with a fresh hold time; the expiry timer follows it
    if left then quote.expires, quote.houseLeft = Now() + keep, left end
    Changed()
    return
  end
  flight = nil
  quote = { id = f.id, line = key, qty = f.qty, unit = unit, total = total, t = Now(), g0 = f.t0, changed = Now(), rev = 1,
            token = f.token, expected = f.expected, budget = f.budget, cap = f.cap, expires = Now() + keep, houseLeft = left }
  Trace("hold", f.id, string.format("%ds (house says %s)", floor(keep), left and string.format("%.1fs", left) or "nothing"))
  ArmQuoteExpiry(quote)
  Changed()
end)

ns.RegisterEvent("COMMODITY_PRICE_UNAVAILABLE", function()
  local f = (flight and flight.kind == "quote") and flight or ((quote and not flight) and quote) or nil
  if not f then return end
  local key = f.line or f.id
  Release("unavailable")
  local l = LineOf(key)
  if l then l.note = "Those listings are gone. Nothing was bought; searching again." end
  local res = results[key]
  if res then res.t = 0 end
  Changed()
  Auto()
end)

ns.RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED", function()
  if flight and flight.kind == "confirm" then Done(true) end
end)
ns.RegisterEvent("COMMODITY_PURCHASE_FAILED", function()
  if flight and flight.kind == "confirm" then
    Done(false, "The auction house refused that purchase (the listings may have sold first). Nothing was bought; searching again.")
  end
end)
-- 2.7.2: the answers to a buyout (see the header). Each is traced so the live test shows which one this client sends.
local function Answered(kind, how)
  if not (flight and flight.kind == kind) then return end
  Trace("answer", flight.id, how)
  Done(true)
end
ns.RegisterEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", function(_, auctionID)
  if flight and flight.kind == "bid" and (auctionID == nil or tonumber(auctionID) == flight.auctionID) then Answered("bid", "PURCHASE_COMPLETED") end
end)
ns.RegisterEvent("BIDS_UPDATED", function() Answered("bid", "BIDS_UPDATED") end)
ns.RegisterEvent("AUCTION_CANCELED", function(_, auctionID)
  if not (flight and flight.kind == "bid") then return end
  local a = tonumber(auctionID)
  if a == nil or a == 0 or a == flight.auctionID then Answered("bid", "AUCTION_CANCELED " .. tostring(a))
  else Trace("other auction gone", flight.id, tostring(a)) end   -- one of your own auctions sold meanwhile
end)
ns.RegisterEvent("CHAT_MSG_SYSTEM", function(_, msg)
  if not (flight and flight.kind == "bid") then return end
  if SameText(msg, rawget(_G, "ERR_AUCTION_BID_PLACED")) then Answered("bid", "bid placed line") return end
  local won = rawget(_G, "ERR_AUCTION_WON_S")
  if type(won) == "string" and flight.nm then
    local ok, line = pcall(string.format, won, flight.nm)
    if ok and SameText(msg, line) then Answered("bid", "won line") end
  end
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW_NOTIFICATION", function(_, note)
  local E = rawget(_G, "Enum")
  local won = type(E) == "table" and type(E.AuctionHouseNotification) == "table" and E.AuctionHouseNotification.AuctionWon or nil
  if won ~= nil and note == won then Answered("bid", "won notification") end
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION", function() Answered("confirm", "commodity won notification") end)
ns.RegisterEvent("PLAYER_MONEY", function()
  if flight and (flight.kind == "bid" or flight.kind == "confirm") and MoneyTaken(flight) then Answered(flight.kind, "gold left") end
end)
-- An error line the house sends for a refused purchase (REFUSALS) ends it at once. Any other error line while a
-- buyout waits may be about something else ("out of range"): give the gold BUY_ERROR_GRACE seconds to leave
-- before calling it refused.
ns.RegisterEvent("UI_ERROR_MESSAGE", function(_, _, msg)
  -- 2.9.0: while a search waits, a database-error line is not a failure (TSM on this client): wait a little longer
  if flight and flight.kind == "search" then
    if not Secret(msg) and SameText(msg, rawget(_G, "ERR_AUCTION_DATABASE_ERROR")) then
      flight.deadline = flight.deadline + K.SEARCH_DB_ERROR_EXTEND
      Trace("search db error", flight.id, "waiting longer")
    end
    return
  end
  if not (flight and (flight.kind == "bid" or flight.kind == "confirm")) then return end
  if Secret(msg) then msg = nil end
  local which = Refusal(msg)
  if which then
    Trace("refused", flight.id, which)
    if MoneyTaken(flight) then Answered(flight.kind, "gold left") return end
    Done(false, (flight.kind == "bid" and "The auction house refused that buyout: " or "The auction house refused that purchase: ")
      .. msg .. ". Nothing was bought.")
    return
  end
  if flight.kind ~= "bid" or flight.errorSeen then return end
  flight.errorSeen = true
  local my = flight.token
  local text = type(msg) == "string" and msg or nil
  ns.After(K.BUY_ERROR_GRACE, function()
    if not flight or flight.token ~= my then return end
    if MoneyTaken(flight) then Answered("bid", "gold left") return end
    Done(false, "The auction house refused that buyout" .. (text and (": " .. text) or "") .. ". Nothing was bought.")
  end)
end)

ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
  Release("closed")
  if flight and flight.kind == "search" then flight = nil end
  Changed()
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW", function()
  if basket then ns.After(1, Auto) end
end)

-- ---------------------------------------------------------------- /dm buy
I.Slash("buy", function(rest)
  rest = rest or ""
  local word = string.lower(rest:match("^%s*(%S*)") or "")
  if word == "cancel" or word == "release" then
    local dropped = Release("slash")
    ns.Print(dropped and "Let go of the price the auction house was holding. Nothing was bought." or "Nothing is waiting to be confirmed.")
    return
  elseif word == "log" then
    local rows = Tools.BuyLog(15)
    if #rows == 0 then ns.Print("Nothing bought through the Buy panel yet.") return end
    ns.Print("Last purchases (newest first):")
    for _, x in ipairs(rows) do
      ns.Print(string.format("  %s  %d x %s for %s%s", date("%m-%d %H:%M", x.t), x.q, I.Name(x.i), I.Money(x.c), x.s and ("  (" .. x.s .. ")") or ""))
    end
    return
  elseif word == "" then
    if ns.UI and ns.UI.ShowBuy then ns.UI.ShowBuy() else ns.Print("usage: /dm buy <item> [quantity] [max price]") end
    return
  end
  local id, tail, vkey = I.ParseItem(rest)
  if not id then
    if not (I.SayMatches and I.SayMatches(rest)) then
      ns.Print("usage: /dm buy <item> [quantity] [max price]   |   /dm buy cancel   |   /dm buy log")
    end
    return
  end
  local ver = vkey and ns.Data.Version(id, vkey)
  local qty, capText = (tail or ""):match("^(%d+)%s*(.-)$")
  local cap = capText and capText ~= "" and ns.Util.ParseMoney and ns.Util.ParseMoney(capText) or nil
  local spec = { title = ver and ver.name or I.Name(id), source = "slash",
                 lines = { { id = id, qty = tonumber(qty) or 1, max = cap, vkey = vkey, vname = ver and ver.name } } }
  if ns.UI and ns.UI.ShowBuy then ns.UI.ShowBuy(spec) else
    local r = Tools.BuyStart(spec)
    ns.Print(r.ok and "Basket ready; open /dm to buy it." or r.reason)
  end
end, "buy <item> [qty] [max price] - open the Buy panel on an item. buy cancel | buy log")
