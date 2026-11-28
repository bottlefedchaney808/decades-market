-- ToolsPost.lua -- posting and cancelling. The only places in the addon that create or cancel an auction.
--
-- Tools.PostInfo(id)            what the auction house will take of an item in your bags, read live
-- Tools.PostCheck(id, opts)     whether a post with these numbers can go, and why not
-- Tools.PostNow(id, opts)       posts. Must be called from a button click: the client only accepts a post
--                               from a hardware event. One call posts one item (all the quantity asked for).
-- Tools.CancelCheck(auctionID)  whether this owned auction can be cancelled, and what it costs
-- Tools.CancelNow(auctionID, opts) cancels. Same rule as a post: one call, from a button click.
-- Tools.LastPost(id)            the ledger's newest row for the item (what you asked last time and what became of it)
--
-- Evidence for the calls (Auctionator 346, Source_ModernAH\Tabs\Selling\Mixins\SaleItem.lua, the code path this
-- client loads): commodities post with C_AuctionHouse.PostCommodity(itemLocation, duration, quantity, unitPrice),
-- everything else with C_AuctionHouse.PostItem(itemLocation, duration, quantity, bid, buyout) where buyout is per
-- item; duration is the index 1..3; a true return means the default frame wants to confirm the post
-- (CachePendingPost). GetItemCommodityStatus(location) == 2 is a commodity; GetAvailablePostCount(location) is how
-- many the house will take from the bags; CalculateCommodityDeposit(itemID, duration, quantity) /
-- CalculateItemDeposit(location, duration, quantity) give the deposit. NOT proven here: which event reports a
-- refused post on this client, so a refusal is only known when the call itself raises; the game prints its own
-- error line in that case.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local floor = math.floor

local function AH() return rawget(_G, "C_AuctionHouse") end

local function AuctionHouseOpen()
  local st
  if ns.Scan and ns.Scan.Status then
    local ok, s = pcall(ns.Scan.Status)
    if ok and type(s) == "table" then st = s.auctionHouseOpen end
  end
  if st ~= nil then return st and true or false end
  local f = rawget(_G, "AuctionHouseFrame")
  if type(f) == "table" and f.IsShown then
    local ok, shown = pcall(f.IsShown, f)
    return ok and shown and true or false
  end
  return false
end
I.AuctionHouseOpen = AuctionHouseOpen

-- unbound bag slots holding the item: { { bag, slot, count } }, total
local function Slots(id)
  local out, total = {}, 0
  local C = rawget(_G, "C_Container")
  if type(C) ~= "table" or not C.GetContainerNumSlots then return out, 0 end
  for bag = 0, 4 do
    local okN, n = pcall(C.GetContainerNumSlots, bag)
    if okN and type(n) == "number" then
      for slot = 1, n do
        local okI, item = pcall(C.GetContainerItemID, bag, slot)
        if okI and tonumber(item) == id then
          local count, bound, locked = 1, false, false
          pcall(function()
            local info = C.GetContainerItemInfo(bag, slot)
            if type(info) == "table" then
              count = tonumber(info.stackCount) or 1
              bound = info.isBound == true
              locked = info.isLocked == true
            end
          end)
          if not bound and not locked then
            out[#out + 1] = { bag = bag, slot = slot, count = count }
            total = total + count
          end
        end
      end
    end
  end
  return out, total
end

local function LocationOf(s)
  local IL = rawget(_G, "ItemLocation")
  if type(IL) ~= "table" or type(IL.CreateFromBagAndSlot) ~= "function" then return nil end
  local ok, loc = pcall(IL.CreateFromBagAndSlot, IL, s.bag, s.slot)
  if ok and loc ~= nil then return loc end
  return nil
end

-- Tools.PostInfo(id) -> { ok, reason, reasonKey, id, inBags (unbound units), available (units the house will take),
--   commodity (true|false), location, ready (the house is not throttled) }
function Tools.PostInfo(id)
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  local A = AH()
  if type(A) ~= "table" or type(A.PostItem) ~= "function" or type(A.PostCommodity) ~= "function"
    or type(rawget(_G, "ItemLocation")) ~= "table" then
    return I.Fail("noapi")
  end
  local slots, total = Slots(id)
  if #slots == 0 then return I.Fail(I.BoundOnly(id) and "bound" or "nobagitem") end
  local loc = LocationOf(slots[1])
  if not loc then return I.Fail("noapi") end
  local r = { ok = true, id = id, inBags = total, available = total, commodity = false, location = loc, ready = true }
  if type(A.IsSellItemValid) == "function" then
    local ok, valid = pcall(A.IsSellItemValid, loc, false)
    if ok and valid == false then return I.Fail("cantsell") end
  end
  if type(A.GetItemCommodityStatus) == "function" then
    local ok, st = pcall(A.GetItemCommodityStatus, loc)
    local E = rawget(_G, "Enum")
    local commodity = type(E) == "table" and type(E.ItemCommodityStatus) == "table" and E.ItemCommodityStatus.Commodity or 2
    if ok then r.commodity = (st == commodity) end
  end
  -- the house's own count of what it will take (identical items across the bags); never more than we can see
  if type(A.GetAvailablePostCount) == "function" then
    local ok, n = pcall(A.GetAvailablePostCount, loc)
    if ok and type(n) == "number" and n > 0 then r.available = math.min(n, total) end
  end
  if type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok then r.ready = ready and true or false end
  end
  return r
end

local function DepositFor(info, duration, qty)
  local A = AH()
  local value
  pcall(function()
    if info.commodity and type(A.CalculateCommodityDeposit) == "function" then
      value = A.CalculateCommodityDeposit(info.id, duration, qty)
    elseif not info.commodity and type(A.CalculateItemDeposit) == "function" then
      value = A.CalculateItemDeposit(info.location, duration, qty)
    end
  end)
  if type(value) == "number" and value >= 0 then return floor(value), true end
  return nil, false
end

-- Tools.PostCheck(id, opts) -> { ok, reason, reasonKey, confirm (sentence, when a second click is wanted),
--   id, price, qty, duration, durationLabel, deposit (nil when the client cannot say), depositExact, total, net,
--   commodity, available, info }
-- opts = { price (unit, copper), qty, duration (1..3), confirmed (true on the second click) }. Sends nothing.
function Tools.PostCheck(id, opts)
  opts = opts or {}
  local info = Tools.PostInfo(id)
  if not info.ok then return info end
  if not AuctionHouseOpen() then return I.Fail("ahclosed") end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return I.Fail("scanning") end
  if not info.ready then return I.Fail("throttled") end
  local price = tonumber(opts.price)
  if not price or price < 1 or price ~= floor(price) then return I.Fail("badprice") end
  local qty = tonumber(opts.qty)
  if not qty or qty < 1 or qty ~= floor(qty) or qty > info.available then
    return I.Fail("badqty", string.format("(you can post up to %d)", info.available))
  end
  local durs = I.Durations()
  local d = durs[tonumber(opts.duration) or #durs]
  if not d then d = durs[#durs] end
  local deposit, exact = DepositFor(info, d.idx, qty)
  local money = I.Money_Available()
  if deposit and money and money < deposit then
    return I.Fail("nomoney", string.format("(the deposit is %s)", I.Money(deposit)))
  end
  local r = { ok = true, id = info.id, price = price, qty = qty, duration = d.idx, durationLabel = d.label,
              deposit = deposit, depositExact = exact, total = price * qty, net = I.Cut(price) * qty,
              commodity = info.commodity, available = info.available, info = info }
  if not opts.confirmed then
    local vendorUnit = ns.Data.VendorSell(info.id)
    local book = I.Book(info.id)
    if vendorUnit and vendorUnit >= I.Cut(price) then
      r.confirm = string.format("A vendor pays %s each, more than this auction would net (%s). Click Post again to post anyway.", I.Money(vendorUnit), I.Money(I.Cut(price)))
    elseif book and book.market and price < book.market * K.POST_CONFIRM_LOW then
      r.confirm = string.format("%s is under half the market price (%s). Click Post again if that is what you mean.", I.Money(price), I.Money(book.market))
    end
  end
  return r
end

-- Tools.PostNow(id, opts) -> PostCheck's table; ok == true means the post call was made (posted = true), with
--   pending = true when the default frame asked to confirm it. A wanted second click comes back as
--   ok == false, reasonKey "confirm", with the sentence in reason. opts.key names the option used (for the log).
function Tools.PostNow(id, opts)
  opts = opts or {}
  local c = Tools.PostCheck(id, opts)
  if not c.ok then return c end
  if c.confirm then
    local f = I.Fail("confirm")
    f.reason, f.confirm = c.confirm, c.confirm
    return f
  end
  local A = AH()
  local info = c.info
  local ok, ret
  if info.commodity then
    ok, ret = pcall(A.PostCommodity, info.location, c.duration, c.qty, c.price)
  else
    ok, ret = pcall(A.PostItem, info.location, c.duration, c.qty, nil, c.price)
  end
  if not ok then
    -- the client raised (not an addon fault): say what it said, post nothing
    return I.Fail("posterror", "(" .. tostring(ret) .. ")")
  end
  if ret == true then
    -- the default frame confirms some posts itself; hand it the same arguments Auctionator does
    c.pending = true
    pcall(function()
      local f = rawget(_G, "AuctionHouseFrame")
      local sell = f and (info.commodity and f.CommoditiesSellFrame or f.ItemSellFrame)
      if sell and sell.CachePendingPost then
        if info.commodity then sell:CachePendingPost(info.location, c.duration, c.qty, c.price)
        else sell:CachePendingPost(info.location, c.duration, c.qty, nil, c.price) end
      end
    end)
  end
  c.posted = true
  c.info = nil
  local st = I.State()
  if st then
    local logT = I.Sub(st.postLog, I.Realm())
    local book = I.Book(c.id)
    logT[#logT + 1] = { t = time(), i = c.id, q = c.qty, u = c.price, d = c.duration, k = opts.key,
                        mk = book and book.market or nil, ch = book and book.cheapest or nil, dep = c.deposit }
    while #logT > K.POST_LOG_MAX do table.remove(logT, 1) end
  end
  ns.Print(string.format("Post sent: %d x %s at %s each for %s (%s after the cut if it all sells%s).", c.qty, I.Name(c.id), I.Money(c.price), c.durationLabel,
    I.Money(c.net), c.deposit and (", deposit " .. I.Money(c.deposit)) or ""))
  Tools.Invalidate()
  I.Changed("post")
  return c
end

-- Tools.PostLog(limit) -> the newest posts made through the Post page, newest first
function Tools.PostLog(limit)
  local st = I.State()
  local out = {}
  local logT = st and st.postLog and st.postLog[I.Realm()] or nil
  if type(logT) ~= "table" then return out end
  for i = #logT, math.max(1, #logT - (limit or 50) + 1), -1 do out[#out + 1] = logT[i] end
  return out
end

-- ---------------------------------------------------------------- cancel
-- A cancel is accepted only from a hardware event, the same rule as a post. The deposit is not returned.
-- The items come back through the mailbox, not the bags. CanCancelAuction and GetCancelCost are optional
-- on this client: used when present, ignored when missing or when they raise.
local function OwnedRow(auctionID)
  local list = I.Owned()
  if not list then return nil, "noowned" end
  auctionID = tonumber(auctionID)
  if not auctionID then return nil, "noauction" end
  for _, a in ipairs(list) do
    if a.a == auctionID then
      if a.s == 1 then return nil, "sold" end
      return a
    end
  end
  return nil, "noauction"
end

local function CancelSentence(cost)
  if cost and cost > 0 then
    return string.format("Cancelling loses the deposit, and it also costs %s. The items come back by mail, not into your bags. Click again to cancel.", I.Money(cost))
  end
  return "Cancelling loses the deposit. The items come back by mail, not into your bags. Click again to cancel."
end

-- Tools.CancelCheck(auctionID, opts) -> { ok, reason, reasonKey, confirm (sentence, until opts.confirmed),
--   auctionID, id, quantity, unit, cost (copper the client reports, or nil) }. Sends nothing.
function Tools.CancelCheck(auctionID, opts)
  opts = opts or {}
  local A = AH()
  if type(A) ~= "table" or type(A.CancelAuction) ~= "function" then return I.Fail("noapi") end
  if not AuctionHouseOpen() then return I.Fail("ahclosed") end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return I.Fail("scanning") end
  if type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok and not ready then return I.Fail("throttled") end
  end
  local row, why = OwnedRow(auctionID)
  if not row then return I.Fail(why) end
  if type(A.CanCancelAuction) == "function" then
    local ok, can = pcall(A.CanCancelAuction, row.a)
    if ok and can == false then return I.Fail("noauction") end
  end
  local cost
  if type(A.GetCancelCost) == "function" then
    local ok, v = pcall(A.GetCancelCost, row.a)
    if ok and type(v) == "number" and v >= 0 then cost = floor(v) end
  end
  if cost and cost > 0 then
    local money = I.Money_Available()
    if money and money < cost then
      return I.Fail("nomoney", string.format("(the cancel fee is %s)", I.Money(cost)))
    end
  end
  local r = { ok = true, auctionID = row.a, id = row.i, quantity = row.q, unit = row.u, cost = cost }
  if not opts.confirmed then r.confirm = CancelSentence(cost) end
  return r
end

-- Tools.CancelNow(auctionID, opts) -> CancelCheck's table. ok == true means CancelAuction was called
--   (cancelled = true). The first click comes back as ok == false, reasonKey "confirm", with the cost
--   sentence in reason. opts.confirmed does the cancel.
function Tools.CancelNow(auctionID, opts)
  opts = opts or {}
  local c = Tools.CancelCheck(auctionID, opts)
  if not c.ok then return c end
  if c.confirm then
    local f = I.Fail("confirm")
    f.reason, f.confirm = c.confirm, c.confirm
    f.auctionID, f.id = c.auctionID, c.id
    return f
  end
  local A = AH()
  local ok, ret = pcall(A.CancelAuction, c.auctionID)
  if not ok then
    return I.Fail("cancelerror", "(" .. tostring(ret) .. ")")
  end
  c.cancelled = true
  local st = I.State()
  if st then
    local logT = I.Sub(st.cancelLog, I.Realm())
    logT[#logT + 1] = { t = time(), a = c.auctionID, i = c.id, q = c.quantity, u = c.unit, cost = c.cost }
    while #logT > K.CANCEL_LOG_MAX do table.remove(logT, 1) end
  end
  ns.Print(string.format("Cancel sent: %d x %s. The deposit is not returned; the items come back by mail.", c.quantity or 1, I.Name(c.id)))
  Tools.Invalidate()
  I.Changed("cancel")
  return c
end

-- Tools.CancelLog(limit) -> the newest cancels made from My auctions, newest first
function Tools.CancelLog(limit)
  local st = I.State()
  local out = {}
  local logT = st and st.cancelLog and st.cancelLog[I.Realm()] or nil
  if type(logT) ~= "table" then return out end
  for i = #logT, math.max(1, #logT - (limit or 50) + 1), -1 do out[#out + 1] = logT[i] end
  return out
end

-- Tools.LastPost(id) -> { price, quantity, time, state = "active"|"sold"|"gone" } | nil : the newest ledger row
function Tools.LastPost(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local ok, posts = pcall(ns.Data.MyPosts, 400)
  if not ok or type(posts) ~= "table" then return nil end
  local best
  for _, p in ipairs(posts) do
    if p.id == id and (not best or (p.time or 0) > (best.time or 0)) then best = p end
  end
  return best
end

-- the bags change when a post goes through: drop the cached answers that count them
ns.RegisterEvent("AUCTION_HOUSE_AUCTION_CREATED", function()
  Tools.Invalidate()
  I.Changed("post")
end)

ns.RegisterEvent("AUCTION_CANCELED", function()
  Tools.Invalidate()
  I.Changed("cancel")
end)
