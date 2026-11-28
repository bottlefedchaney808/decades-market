-- ahmock.lua -- a C_AuctionHouse stand-in built from the shapes the in-game probe saw
-- (DecadesMarketProbe, build 1.60.1): replicate rows as the 18-value tuple, row past the
-- end reads back zeros, a 25 second answer delay, an event storm of 28,393
-- REPLICATE_ITEM_LIST_UPDATE, rows whose item data is not loaded yet (name "",
-- hasAllInfo false but correct itemID/count/buyout), bid-only rows (buyout 0), owned
-- auctions as { itemKey = {itemID=...}, quantity, buyoutAmount (ONE unit while active, the whole sale once sold), status,
-- auctionID, timeLeftSeconds }, merchant APIs as Auctionator calls them.
local H = ...
local G = H.G

local AHM = { open = false, mode = "answer", delay = 25, storm = 28393, calls = 0, answersClosed = false,
              delivered = false, owned = {}, cancels = {}, installed = true, throttleReady = true }
H.ah = AHM

-- modelled CPU cost of the two per-row API calls (assumption: ~5us and ~1us in the client)
local COST_INFO_MS, COST_TIME_MS = 0.005, 0.001
AHM.costInfoMs, AHM.costTimeMs = COST_INFO_MS, COST_TIME_MS

-- ---------------------------------------------------------------- world
local function hash(a, b)
  -- plain float-safe modular arithmetic (stays below 2^53)
  local x = ((a % 2147483647) * 48271 + (b or 0) * 40503 + 12345) % 2147483647
  x = (x * 16807 + 1013) % 2147483647
  x = (x * 48271 + 7) % 2147483647
  return math.floor(x)
end

-- items = array of { id=, m=, q= }; rows are generated deterministically.
-- opts.rows: exact row count (default 240670), opts.bidEvery, opts.incompleteEvery
function H.make_world(items, opts)
  opts = opts or {}
  local target = opts.rows or 240670
  local W = { ids = {}, counts = {}, buyouts = {}, tls = {}, complete = {} }
  local function push(id, count, buyout, tl, complete)
    local n = #W.ids + 1
    W.ids[n], W.counts[n], W.buyouts[n], W.tls[n], W.complete[n] = id, count, buyout, tl, complete
  end
  local bidEvery, incEvery = opts.bidEvery or 53, opts.incompleteEvery or 7
  for _, it in ipairs(items) do
    local n_i = 5 + (it.id * 7919) % 90
    for r = 1, n_i do
      local unit = it.m
      if r > 1 then unit = it.m + math.floor(it.m * (r - 1) * 0.013) + hash(it.id, r) % 3 end
      local count = (r == 1) and (1 + hash(it.id, 99) % 5) or (1 + hash(it.id, r) % 20)
      local gi = #W.ids + 1
      local buyout = unit * count
      if r > 1 and gi % bidEvery == 0 then buyout = 0 end -- bid-only
      push(it.id, count, buyout, hash(it.id, r + 500) % 4, gi % incEvery ~= 0)
    end
  end
  while #W.ids > target do -- trim the tail
    local n = #W.ids
    W.ids[n], W.counts[n], W.buyouts[n], W.tls[n], W.complete[n] = nil, nil, nil, nil, nil
  end
  local fill = 1
  while #W.ids < target do -- or pad with extra listings
    local it = items[(fill - 1) % #items + 1]
    push(it.id, 1 + fill % 7, it.m * (3 + fill % 5) * (1 + fill % 7), fill % 4, true)
    fill = fill + 1
  end
  -- deterministic shuffle: items interleave like a real auction list
  local N = #W.ids
  for i = N, 2, -1 do
    local j = 1 + hash(i, 7) % i
    W.ids[i], W.ids[j] = W.ids[j], W.ids[i]
    W.counts[i], W.counts[j] = W.counts[j], W.counts[i]
    W.buyouts[i], W.buyouts[j] = W.buyouts[j], W.buyouts[i]
    W.tls[i], W.tls[j] = W.tls[j], W.tls[i]
    W.complete[i], W.complete[j] = W.complete[j], W.complete[i]
  end
  W.count = N
  return W
end

-- Independent aggregate, straight from the definition (no streaming, no caps except the
-- documented 40-level window used by the market price).
function H.expected_aggregate(W)
  local per = {}
  for i = 1, W.count do
    local id, count, buyout = W.ids[i], W.counts[i], W.buyouts[i]
    if id > 0 and count > 0 and buyout > 0 then
      local unit = math.floor(buyout / count)
      if unit > 0 then
        local p = per[id]
        if not p then p = { qty = 0, n = 0, min = unit, by = {} }; per[id] = p end
        p.qty, p.n = p.qty + count, p.n + 1
        if unit < p.min then p.min = unit end
        local lv = p.by[unit]
        if not lv then lv = { qty = 0, band = 3 }; p.by[unit] = lv end
        lv.qty = lv.qty + count
        if W.tls[i] < lv.band then lv.band = W.tls[i] end
      end
    end
  end
  for id, p in pairs(per) do
    local prices = {}
    for price in pairs(p.by) do prices[#prices + 1] = price end
    table.sort(prices)
    p.prices = prices
    -- market price: cheapest 15% of quantity, from the first 40 distinct levels
    local target = math.max(1, math.ceil(p.qty * 0.15))
    local cum, mk = 0, nil
    for k = 1, math.min(40, #prices) do
      cum = cum + p.by[prices[k]].qty
      if cum >= target then mk = prices[k] break end
    end
    p.mk = mk or prices[math.min(40, #prices)]
  end
  return per
end

-- Expected ladder per the documented layout: 8 exact levels, then premium buckets
-- (+10%, +25%, +50%, beyond; 'at market' is covered by exact levels).
function H.expected_ladder(p)
  local PREM = { 1.02, 1.10, 1.25, 1.50 }
  local function bucketOf(price)
    local r = price / p.min
    for i = 1, 4 do if r <= PREM[i] then return i end end
    return 5
  end
  local out = {}
  local prices = p.prices
  local exact = math.min(8, #prices)
  for i = 1, exact do
    local lv = p.by[prices[i]]
    out[#out + 1] = prices[i]; out[#out + 1] = lv.qty; out[#out + 1] = lv.band
  end
  local bp, bq, bt = {}, {}, {}
  for i = exact + 1, #prices do
    local b = bucketOf(prices[i])
    if b == 1 then b = 2 end
    local lv = p.by[prices[i]]
    bq[b] = (bq[b] or 0) + lv.qty
    bp[b] = bp[b] or prices[i]
    bt[b] = math.min(bt[b] or 3, lv.band)
  end
  for b = 2, 5 do
    if bq[b] then out[#out + 1] = bp[b]; out[#out + 1] = bq[b]; out[#out + 1] = bt[b] end
  end
  return out, exact
end

-- ---------------------------------------------------------------- the API
local cpu = function(ms) H.cpu_ms = H.cpu_ms + ms end

local function zeros() return nil, nil, -1, -1, nil, 0, nil, 0, 0, 0, 0, nil, nil, nil, nil, 0, 0, nil end

local C = {}
function C.ReplicateItems()
  H.ah_busy_check()
  AHM.calls = AHM.calls + 1
  AHM.lastCallAt = H.clock.t
  if AHM.raise then error(AHM.raise, 2) end
  if AHM.mode == "silent" then return end
  if not AHM.open and not AHM.answersClosed then return end -- the server ignores it away from an auctioneer
  local w = AHM.world
  C_Timer.After(AHM.delay, function()
    AHM.delivered = true
    AHM.deliveredAt = H.clock.t
    AHM.eventsFired = 0
    local function burst(n)
      for _ = 1, n do
        AHM.eventsFired = AHM.eventsFired + 1
        H.fire_event("REPLICATE_ITEM_LIST_UPDATE")
      end
    end
    burst(1)
    if AHM.storm > 1 then
      C_Timer.NewTicker(0.05, function(t)
        local n = math.min(500, AHM.storm - AHM.eventsFired)
        if n <= 0 then t:Cancel() return end
        burst(n)
      end)
    end
  end)
end
function C.GetNumReplicateItems()
  if AHM.delivered and AHM.world then return AHM.world.count end
  return 0
end
function C.GetReplicateItemInfo(i)
  if type(i) ~= "number" then error("GetReplicateItemInfo: index must be a number", 2) end
  cpu(AHM.costInfoMs)
  if AHM.failAt and i == AHM.failAt then error("mock: GetReplicateItemInfo failed at row " .. i) end
  local w = AHM.world
  if not (AHM.delivered and w) or i < 0 or i >= w.count then return zeros() end
  local n = i + 1
  local id, count, buyout = w.ids[n], w.counts[n], w.buyouts[n]
  if w.complete[n] then
    return "Item " .. id, 133635, count, 1, true, 1, "REQ_LEVEL_ABBR", 0, 0, buyout, 0, nil, nil, nil, nil, 0, id, true
  end
  -- item data not loaded yet: no name, hasAllInfo false, but itemID/count/buyout are right
  return "", nil, count, -1, false, 1, nil, 0, 0, buyout, 0, nil, nil, nil, nil, 0, id, false
end
function C.GetReplicateItemTimeLeft(i)
  cpu(AHM.costTimeMs)
  local w = AHM.world
  if not (AHM.delivered and w) or i < 0 or i >= w.count then return 0 end
  return w.tls[i + 1]
end
-- 2.7.0: a world may carry links per row (W.links[n]); a row whose item data is not loaded has none
function C.GetReplicateItemLink(i)
  local w = AHM.world
  if not (AHM.delivered and w and w.links) or i < 0 or i >= w.count then return nil end
  if not w.complete[i + 1] then return nil end
  return w.links[i + 1]
end
function C.IsThrottledMessageSystemReady() return AHM.throttleReady end
function C.GetNumOwnedAuctions() return #AHM.owned end
function C.GetOwnedAuctionInfo(i) return AHM.owned[i] end
function C.HasFullOwnedAuctionResults() return true end
-- the request the client needs before it knows your auctions; AHM.ownedQueries counts them
AHM.ownedQueries = AHM.ownedQueries or 0
function C.QueryOwnedAuctions(sorts)
  if type(sorts) ~= "table" then error("QueryOwnedAuctions: sorts table expected", 2) end
  if not AHM.open then error("mock: the auction house is closed", 2) end
  AHM.ownedQueries = AHM.ownedQueries + 1
  H.ah_busy_check()
  C_Timer.After(0.2, function() H.fire_event("OWNED_AUCTIONS_UPDATED") end)
end

-- posting (2.4.0). AHM.posts records every call; AHM.commodity[itemID] = true makes an item a commodity;
-- AHM.postRaise makes the call raise; AHM.postPending makes it return true (the default frame wants to confirm).
-- A post removes the units from H.bag_contents and fires BAG_UPDATE_DELAYED a moment later, like the game.
AHM.posts = AHM.posts or {}
AHM.commodity = AHM.commodity or {}
local function slot_of(loc)
  local b = H.bag_contents[loc.bag]
  return b and b[loc.slot] or nil
end
local function count_of(id)
  local n = 0
  for bag = 0, 4 do
    local b = H.bag_contents[bag]
    if b then for s = 1, b.n do if b[s] and b[s].id == id and not b[s].bound then n = n + b[s].count end end end
  end
  return n
end
local function take(id, qty)
  for bag = 0, 4 do
    local b = H.bag_contents[bag]
    if b then
      for s = 1, b.n do
        local it = b[s]
        if it and it.id == id and not it.bound and qty > 0 then
          local t = math.min(qty, it.count)
          it.count = it.count - t
          qty = qty - t
          if it.count <= 0 then b[s] = nil end
        end
      end
    end
  end
  C_Timer.After(0.3, function() H.fire_event("BAG_UPDATE_DELAYED") end)
end
rawset(G, "ItemLocation", { CreateFromBagAndSlot = function(self, bag, slot)
  if type(bag) ~= "number" or type(slot) ~= "number" then error("ItemLocation:CreateFromBagAndSlot: numbers expected", 2) end
  return { bag = bag, slot = slot, IsValid = function(l) return slot_of(l) ~= nil end }
end })
rawset(G, "Enum", rawget(G, "Enum") or {})
G.Enum.ItemCommodityStatus = { Unknown = 0, Item = 1, Commodity = 2 }
function C.IsSellItemValid(loc) local s = slot_of(loc) return s ~= nil and not s.bound and not s.unsellable end
function C.GetItemCommodityStatus(loc)
  local s = slot_of(loc)
  if not s then return 0 end
  return AHM.commodity[s.id] and 2 or 1
end
function C.GetAvailablePostCount(loc)
  local s = slot_of(loc)
  return s and count_of(s.id) or 0
end
-- the deposit calls are opt-in (H.ah_deposits(true)): the older scenarios were written against a client
-- that cannot compute a deposit, and their expected numbers rest on the addon's fallback
local function depCommodity(id, duration, qty)
  if type(id) ~= "number" or type(duration) ~= "number" or type(qty) ~= "number" then error("CalculateCommodityDeposit: bad arguments", 2) end
  return 10 * duration * qty
end
local function depItem(loc, duration, qty)
  if type(loc) ~= "table" or type(duration) ~= "number" or type(qty) ~= "number" then error("CalculateItemDeposit: bad arguments", 2) end
  return 25 * duration * qty
end
function H.ah_deposits(on)
  C.CalculateCommodityDeposit = on and depCommodity or nil
  C.CalculateItemDeposit = on and depItem or nil
end
-- A true return is the client's "needs confirmation", not "posted". Until ConfirmPost* is called with the
-- same arguments the house stays busy (throttleReady false) and nothing is listed. That is the state that
-- lasts until logout if the confirmation is never sent.
local function commitPost(kind, id, duration, qty, bid, buyout)
  AHM.posts[#AHM.posts + 1] = { kind = kind, id = id, duration = duration, qty = qty, bid = bid, price = buyout, t = H.clock.t }
  take(id, qty)
  C_Timer.After(0.2, function() H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 90000 + #AHM.posts) end)
end
local function checkPost(kind, loc, duration, qty, buyout)
  if not AHM.open then error("mock: the auction house is closed", 2) end
  if AHM.postRaise then error(AHM.postRaise, 2) end
  local s = slot_of(loc)
  if not s then error("mock: empty item location", 2) end
  if type(duration) ~= "number" or duration < 1 or duration > 3 then error("mock: bad duration " .. tostring(duration), 2) end
  if type(qty) ~= "number" or qty < 1 or qty > count_of(s.id) then error("mock: bad quantity " .. tostring(qty), 2) end
  if type(buyout) ~= "number" or buyout < 1 then error("mock: bad price " .. tostring(buyout), 2) end
  if (kind == "commodity") ~= (AHM.commodity[s.id] == true) then error("mock: wrong post call for this item (" .. kind .. ")", 2) end
  return s.id
end
-- a multisell (H.ah.multisell = true): an ITEM with quantity > 1 is listed as that many auctions of 1, one
-- every 0.5s, with AUCTION_MULTISELL_START / _UPDATE(numPosted, total). H.ah.multisellStallAt = n stops it
-- after n auctions with the house left busy, the way the owner's Flint and Tinder post did. While one runs,
-- every other request the addon sends is counted in AHM.busyRequests. CancelSell ends it and frees the house.
AHM.busyRequests, AHM.cancelSells = 0, 0
local function multisell(id, duration, qty, buyout)
  local run = { id = id, total = qty, done = 0 }
  AHM.ms = run
  AHM.throttleReady = false
  H.fire_event("AUCTION_MULTISELL_START", qty)
  local function step()
    if AHM.ms ~= run then return end
    if AHM.multisellStallAt and run.done >= AHM.multisellStallAt then return end   -- stuck: nothing more arrives
    run.done = run.done + 1
    AHM.posts[#AHM.posts + 1] = { kind = "item", id = id, duration = duration, qty = 1, price = buyout, t = H.clock.t }
    take(id, 1)
    H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 90000 + #AHM.posts)
    H.fire_event("AUCTION_MULTISELL_UPDATE", run.done, run.total)
    if run.done >= run.total then AHM.ms = nil; AHM.throttleReady = true; return end
    C_Timer.After(0.5, step)
  end
  C_Timer.After(0.5, step)
end
function C.CancelSell()
  AHM.cancelSells = AHM.cancelSells + 1
  if AHM.ms then AHM.ms = nil; AHM.throttleReady = true end
end
function H.ah_busy_check() if AHM.ms then AHM.busyRequests = AHM.busyRequests + 1 end end
local function post(kind, loc, duration, qty, bid, buyout)
  if AHM.ms then AHM.busyRequests = AHM.busyRequests + 1; error("mock: the auction house is busy (multisell running)", 2) end
  local id = checkPost(kind, loc, duration, qty, buyout)
  if AHM.multisell and kind == "item" and qty > 1 then
    multisell(id, duration, qty, buyout)
    return nil
  end
  if AHM.postPending then
    AHM.awaiting = { kind = kind, loc = loc, duration = duration, qty = qty, bid = bid, price = buyout, id = id }
    AHM.throttleReady = false
    H.fire_event("AUCTION_HOUSE_POST_WARNING")
    return true
  end
  commitPost(kind, id, duration, qty, bid, buyout)
  return nil
end
local function confirm(kind, loc, duration, qty, bid, buyout)
  local w = AHM.awaiting
  if not w then error("mock: no post is waiting for confirmation", 2) end
  if w.kind ~= kind or w.loc ~= loc or w.duration ~= duration or w.qty ~= qty or w.bid ~= bid or w.price ~= buyout then
    error("mock: confirmation does not match the post", 2)
  end
  AHM.awaiting = nil
  AHM.confirms = (AHM.confirms or 0) + 1
  AHM.throttleReady = true
  commitPost(kind, w.id, duration, qty, bid, buyout)
end
function C.PostCommodity(loc, duration, qty, unitPrice) return post("commodity", loc, duration, qty, nil, unitPrice) end
function C.PostItem(loc, duration, qty, bid, buyout) return post("item", loc, duration, qty, bid, buyout) end
function C.ConfirmPostCommodity(loc, duration, qty, unitPrice) return confirm("commodity", loc, duration, qty, nil, unitPrice) end
function C.ConfirmPostItem(loc, duration, qty, bid, buyout) return confirm("item", loc, duration, qty, bid, buyout) end

-- cancel. AHM.cancels records every accepted call. The auction leaves AHM.owned immediately; the
-- events follow a moment later, the way the client reports them. CanCancelAuction and GetCancelCost
-- are absent until H.ah_cancel_info(true, cost) opts in.
function C.CancelAuction(auctionID)
  if type(auctionID) ~= "number" then error("CancelAuction: auctionID", 2) end
  if not AHM.open then error("mock: the auction house is closed", 2) end
  if AHM.cancelRaise then error(AHM.cancelRaise, 2) end
  local idx
  for i, a in ipairs(AHM.owned) do
    if a.auctionID == auctionID then idx = i break end
  end
  if not idx then error("mock: unknown auction " .. tostring(auctionID), 2) end
  local a = AHM.owned[idx]
  AHM.cancels[#AHM.cancels + 1] = { auctionID = auctionID, id = a.itemKey and a.itemKey.itemID, t = H.clock.t }
  table.remove(AHM.owned, idx)
  C_Timer.After(0.2, function()
    H.fire_event("AUCTION_CANCELED", auctionID)
    H.fire_event("OWNED_AUCTIONS_UPDATED")
  end)
end
function H.ah_cancel_info(on, cost)
  if on then
    C.CanCancelAuction = function(auctionID)
      for _, a in ipairs(AHM.owned) do
        if a.auctionID == auctionID and a.status ~= 1 then return true end
      end
      return false
    end
    C.GetCancelCost = function(auctionID)
      if type(auctionID) ~= "number" then error("GetCancelCost: auctionID", 2) end
      return cost or 150
    end
  else
    C.CanCancelAuction = nil
    C.GetCancelCost = nil
  end
end

function H.install_ah()
  rawset(G, "C_AuctionHouse", C)
end
if AHM.installed then rawset(G, "C_AuctionHouse", C) end

function H.set_world(W) AHM.world = W; AHM.delivered = false end
function H.reset_delivery() AHM.delivered = false; AHM.eventsFired = 0 end

local function sellFrame()
  return {
    CachePendingPost = function(self, ...)
      self.pendingPost = { ... }
      AHM.cached = (AHM.cached or 0) + 1
    end,
    -- Blizzard's Accept button calls this. It confirms with the arguments CachePendingPost stored.
    ConfirmPost = function(self)
      local p = self.pendingPost
      if not p then return end
      self.pendingPost = nil
      AHM.frameConfirms = (AHM.frameConfirms or 0) + 1
      local w = AHM.awaiting
      if not w then error("mock: dialog confirm with nothing waiting", 2) end
      if w.kind == "commodity" then return C.ConfirmPostCommodity(p[1], p[2], p[3], p[4]) end
      return C.ConfirmPostItem(p[1], p[2], p[3], p[4], p[5])
    end,
  }
end
local ahFrame = {
  IsShown = function() return AHM.open end,
  CommoditiesSellFrame = sellFrame(),
  ItemSellFrame = sellFrame(),
}
function H.open_ah()
  AHM.open = true
  rawset(G, "AuctionHouseFrame", ahFrame)
  H.fire_event("AUCTION_HOUSE_SHOW")
end
function H.close_ah()
  AHM.open = false
  H.fire_event("AUCTION_HOUSE_CLOSED")
end

-- ---------------------------------------------------------------- merchants
H.merchant = {}
G.GetMerchantNumItems = function() return #H.merchant end
G.GetMerchantItemID = function(i) local m = H.merchant[i] return m and m.id or nil end
G.GetMerchantItemLink = function(i) local m = H.merchant[i] return m and ("|Hitem:" .. m.id .. "|h[x]|h") or nil end
G.C_MerchantFrame = {
  GetItemInfo = function(i)
    local m = H.merchant[i]
    if not m then return nil end
    return { name = "Merchant item " .. m.id, texture = 134400, price = m.price, stackCount = m.stack or 1,
             numAvailable = m.avail or -1, isPurchasable = true, isUsable = true, hasExtendedCost = false }
  end,
}
-- owned auctions helper
function H.fire_owned() H.fire_event("OWNED_AUCTIONS_UPDATED") end
