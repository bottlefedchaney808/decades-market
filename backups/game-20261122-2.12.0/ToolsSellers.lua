-- ToolsSellers.lua -- seller view: who sells an item and how concentrated the book is.
--
-- Full scans (ReplicateItems) carry no seller names; a per-item search does. A search is a
-- request to the server, so this is ON DEMAND ONLY: one explicit player action
-- (Tools.SellersLookup(id), the "Look up sellers" button or `/dm sellers <item> lookup`) for one item
-- while the auction house is open. Exactly these client calls are made, and only then:
--   C_AuctionHouse.IsThrottledMessageSystemReady()            -- gate (same as the scanner)
--   C_AuctionHouse.MakeItemKey(itemID)
--   C_AuctionHouse.SendSearchQuery(itemKey, { {sortOrder = 0, reverseSort = false} }, false)   -- THE request
--   then, only when the first answer is not complete and the throttle is ready, up to SELLER_MAX_MORE times:
--   C_AuctionHouse.RequestMoreCommoditySearchResults(itemID) or RequestMoreItemSearchResults(itemKey)
-- The answer arrives as COMMODITY_SEARCH_RESULTS_UPDATED(itemID) or ITEM_SEARCH_RESULTS_UPDATED(itemKey)
-- (and the *_ADDED events for the extra pages); reading it (GetNum*SearchResults, Get*SearchResultInfo,
-- HasFull*SearchResults) sends nothing. Events are only acted on while OUR lookup is pending, so searches
-- made by the normal auction-house window are never interfered with or read.
-- Row shapes (from the probe capture): commodity rows { unitPrice, quantity, owners = {names}, totalNumberOfOwners,
-- auctionID, containsOwnerItem }; item rows { buyoutAmount, quantity, owners, totalNumberOfOwners, ... }. The client
-- lists at most four owner names per row, and sometimes none even for a single owner, so shares are ranges.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local pending     -- { id, token, t0, more, itemKey }
local token = 0
local lastRequest = 0

local function AH() return rawget(_G, "C_AuctionHouse") end

local function AHOpen()
  if ns.Scan and ns.Scan.Status then return ns.Scan.Status().auctionHouseOpen and true or false end
  local f = rawget(_G, "AuctionHouseFrame")
  return type(f) == "table" and f.IsShown and f:IsShown() or false
end

-- Tools.SellersCanLookup(id) -> { ok, reason, reasonKey }  (no request is made)
function Tools.SellersCanLookup(id)
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  local A = AH()
  if not (type(A) == "table" and A.SendSearchQuery and A.MakeItemKey and A.GetNumCommoditySearchResults and A.GetCommoditySearchResultInfo
      and A.GetNumItemSearchResults and A.GetItemSearchResultInfo) then
    return I.Fail("noapi")
  end
  if pending then return I.Fail("pending") end
  if not AHOpen() then return I.Fail("ahclosed") end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return I.Fail("scanning") end
  if I.SellBusy and I.SellBusy() then return I.Fail("posting") end
  if I.BuyBusy and I.BuyBusy() then return I.Fail("buying") end
  if A.IsThrottledMessageSystemReady then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok and ready == false then return I.Fail("throttled") end
  end
  if lastRequest > 0 and GetTime and GetTime() - lastRequest < K.SELLER_MIN_GAP then return I.Fail("throttled") end
  -- 2.9.0: someone else's request still waiting, or the house's search budget spent (AHWatch.lua)
  local f = (I.ForeignFail and I.ForeignFail()) or (I.SearchLimitFail and I.SearchLimitFail())
  if f then return f end
  return { ok = true, rows = {} }
end

-- Tools.SellersState() -> { pending = bool, id, seconds }
function Tools.SellersState()
  if not pending then return { pending = false } end
  return { pending = true, id = pending.id, seconds = GetTime and (GetTime() - pending.t0) or 0 }
end

local function Store(id, rec)
  local st = I.State()
  if not st then return end
  local realm = I.Sub(st.sellers, I.Realm())
  realm[tostring(id)] = rec
  local n, oldest, oldestKey = 0, nil, nil
  for k, v in pairs(realm) do
    n = n + 1
    if not oldest or (v.t or 0) < oldest then oldest, oldestKey = v.t or 0, k end
  end
  if n > K.SELLER_KEEP and oldestKey then realm[oldestKey] = nil end
end

local function Finish(id, rec)
  pending = nil
  token = token + 1
  if rec then Store(id, rec) end
  Tools.Invalidate()
  I.Changed("sellers")
end

local function Names(o)
  local out = {}
  if type(o) == "table" then
    for i = 1, math.min(#o, 6) do if type(o[i]) == "string" and o[i] ~= "" then out[#out + 1] = o[i] end end
  end
  return out
end

-- read what the client now holds for the item: rec | nil, full, kind
local function Read(id, itemKey)
  local A = AH()
  local rows, kind, full = {}, nil, nil
  local okC, nC = pcall(A.GetNumCommoditySearchResults, id)
  if okC and type(nC) == "number" and nC > 0 then
    kind = "commodity"
    for i = 1, math.min(nC, K.SELLER_ROWS_KEEP) do
      local ok, r = pcall(A.GetCommoditySearchResultInfo, id, i)
      if ok and type(r) == "table" and tonumber(r.unitPrice) and tonumber(r.quantity) then
        rows[#rows + 1] = { p = r.unitPrice, q = r.quantity, o = Names(r.owners), n = tonumber(r.totalNumberOfOwners) or #Names(r.owners),
                            a = r.auctionID, mine = r.containsOwnerItem and true or nil }
      end
    end
    if A.HasFullCommoditySearchResults then
      local ok, f = pcall(A.HasFullCommoditySearchResults, id)
      full = ok and f == true
    end
  else
    local key = itemKey or A.MakeItemKey(id)
    local okI, nI = pcall(A.GetNumItemSearchResults, key)
    if okI and type(nI) == "number" and nI > 0 then
      kind = "item"
      for i = 1, math.min(nI, K.SELLER_ROWS_KEEP) do
        local ok, r = pcall(A.GetItemSearchResultInfo, key, i)
        if ok and type(r) == "table" and tonumber(r.buyoutAmount) and tonumber(r.quantity) then
          rows[#rows + 1] = { p = r.buyoutAmount, q = r.quantity, o = Names(r.owners), n = tonumber(r.totalNumberOfOwners) or #Names(r.owners),
                              a = r.auctionID, mine = r.containsOwnerItem and true or nil }
        end
      end
      if A.HasFullItemSearchResults then
        local ok, f = pcall(A.HasFullItemSearchResults, key)
        full = ok and f == true
      end
    end
  end
  table.sort(rows, function(a, b) return a.p < b.p end)
  return { t = time(), kind = kind, full = full, rows = rows }, full, kind
end

local function OnResult(id, itemKey)
  if not pending or pending.id ~= id then return end
  local A = AH()
  local rec, full, kind = Read(id, itemKey)
  if kind and full == false and pending.more < K.SELLER_MAX_MORE then
    local ready = true
    if A.IsThrottledMessageSystemReady then
      local ok, r = pcall(A.IsThrottledMessageSystemReady)
      if ok and r == false then ready = false end
    end
    if I.SellBusy and I.SellBusy() then ready = false end   -- a post is going through: keep what we have
    local fn = (kind == "commodity") and A.RequestMoreCommoditySearchResults or A.RequestMoreItemSearchResults
    if ready and fn then
      pending.more = pending.more + 1
      pending.deadline = (GetTime and GetTime() or 0) + K.SELLER_TIMEOUT
      local ok = pcall(fn, kind == "commodity" and id or (itemKey or A.MakeItemKey(id)))
      if ok then return end   -- wait for the *_ADDED event
    end
  end
  Finish(id, rec)
end

ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", function(_, itemID) OnResult(tonumber(itemID), nil) end)
ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED", function(_, itemID) OnResult(tonumber(itemID), nil) end)
local function ItemEvent(_, key)
  local id = type(key) == "table" and tonumber(key.itemID) or tonumber(key)
  OnResult(id, type(key) == "table" and key or nil)
end
ns.RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", ItemEvent)
ns.RegisterEvent("ITEM_SEARCH_RESULTS_ADDED", ItemEvent)

-- Tools.SellersLookup(id) -> { ok, pending = true } after sending ONE search request, or { ok = false, reason, reasonKey }.
-- The answer is delivered later: TOOLS_CHANGED "sellers" fires and Tools.Sellers(id) returns it.
function Tools.SellersLookup(id)
  local can = Tools.SellersCanLookup(id)
  if not can.ok then return can end
  id = ns.Util.ItemID(id)
  local A = AH()
  local okK, itemKey = pcall(A.MakeItemKey, id)
  if not okK or not itemKey then return I.Fail("noapi") end
  token = token + 1
  local my = token
  pending = { id = id, token = my, t0 = GetTime and GetTime() or 0, more = 0, deadline = (GetTime and GetTime() or 0) + K.SELLER_TIMEOUT }
  lastRequest = GetTime and GetTime() or 0
  local ok, err = pcall(A.SendSearchQuery, itemKey, { { sortOrder = 0, reverseSort = false } }, false)
  if not ok then
    pending = nil
    return { ok = false, reasonKey = "noapi", reason = "The search request failed: " .. tostring(err), rows = {} }
  end
  -- 2.9.0: the deadline moves with each part of the answer and each database-error line
  local function Wait()
    if not (pending and pending.token == my) then return end
    local now = GetTime and GetTime() or 0
    if now < pending.deadline - 0.05 then ns.After(pending.deadline - now, Wait) return end
    -- no answer: keep whatever the client holds for the item, if anything
    local rec, _, kind = Read(id, nil)
    Finish(id, kind and rec or nil)
  end
  ns.After(K.SELLER_TIMEOUT, Wait)
  I.Changed("sellers")
  return { ok = true, pending = true, id = id, rows = {} }
end

-- ---------------------------------------------------------------- analysis
local function Analyse(id, rec)
  local rows = rec.rows
  local total = 0
  for _, r in ipairs(rows) do total = total + r.q end
  local out = { ok = true, id = id, t = rec.t, ageH = math.max(0, (time() - rec.t) / 3600), kind = rec.kind, complete = rec.full,
                units = total, rowCount = #rows, rows = rows }
  out.fresh = out.ageH <= K.SELLER_FRESH_H
  if total == 0 then out.note = "The lookup found no listings for this item."; out.sellers = {}; return out end
  local sellers, maxOwners = {}, 0
  local function seller(key, named)
    local s = sellers[key]
    if not s then s = { name = key, named = named, soleUnits = 0, sharedUnits = 0, minPrice = nil, rows = 0 }; sellers[key] = s end
    return s
  end
  for _, r in ipairs(rows) do
    maxOwners = math.max(maxOwners, r.n or 0)
    if (r.n or 0) <= 1 then
      local key, named = r.o[1], true
      if not key then key, named = "(unnamed seller #" .. tostring(r.a or r.p) .. ")", false end
      local s = seller(key, named)
      s.soleUnits = s.soleUnits + r.q; s.rows = s.rows + 1
      s.minPrice = math.min(s.minPrice or r.p, r.p)
    else
      for _, nm in ipairs(r.o) do
        local s = seller(nm, true)
        s.sharedUnits = s.sharedUnits + r.q; s.rows = s.rows + 1
        s.minPrice = math.min(s.minPrice or r.p, r.p)
      end
    end
  end
  local list = {}
  for _, s in pairs(sellers) do
    s.shareMin = s.soleUnits / total
    s.shareMax = math.min(1, (s.soleUnits + s.sharedUnits) / total)
    list[#list + 1] = s
  end
  table.sort(list, function(a, b)
    if a.soleUnits ~= b.soleUnits then return a.soleUnits > b.soleUnits end
    if a.shareMax ~= b.shareMax then return a.shareMax > b.shareMax end
    return a.name < b.name
  end)
  out.sellers = list
  out.ownersAtLeast = math.max(#list, maxOwners)
  out.top = list[1]
  out.topShareMin = list[1] and list[1].shareMin or 0
  out.topShareMax = 0
  for _, s in ipairs(list) do if s.shareMax > out.topShareMax then out.topShareMax = s.shareMax end end
  out.concentrated = out.topShareMin >= K.SELLER_CONCENTRATED
  -- the cheap end: the cheapest 15% of units
  local target = math.max(1, math.ceil(total * K.SELLER_CHEAP_FRACTION))
  local acc, cheapRows = 0, {}
  for _, r in ipairs(rows) do
    cheapRows[#cheapRows + 1] = r
    acc = acc + r.q
    if acc >= target then break end
  end
  local verdict, owner = "yes", nil
  local keys, anon = {}, 0
  for _, r in ipairs(cheapRows) do
    if (r.n or 0) > 1 then verdict = "no"; break end
    local key = r.o[1]
    if key then keys[key] = true else anon = anon + 1 end
  end
  if verdict == "yes" then
    local nk = 0
    for k in pairs(keys) do nk = nk + 1; owner = k end
    if nk >= 2 then verdict, owner = "no", nil
    elseif nk == 1 and anon > 0 then verdict, owner = "unknown", nil
    elseif nk == 0 and anon > 1 then verdict = "unknown"
    elseif nk == 0 and anon == 1 then owner = nil end
  end
  local cheapSole = 0
  for _, r in ipairs(cheapRows) do if (r.n or 0) <= 1 then cheapSole = math.max(cheapSole, r.q) end end
  out.cheapEnd = { units = acc, rows = #cheapRows, oneSeller = verdict, owner = owner, topSoleShare = acc > 0 and cheapSole / acc or 0,
                   upToPrice = cheapRows[#cheapRows].p }
  return out
end

-- Tools.Sellers(id) -> {
--   ok, reason, reasonKey,                       -- reasonKey "nodata": never looked up on this realm
--   id, t (epoch of the lookup), ageH, fresh (<= 24h), kind ("commodity"|"item"), complete (the client had every row),
--   units (listed), rowCount, rows = { { p = unit price, q = units, o = {names, at most 4}, n = owners in the row, a = auctionID } },
--   sellers = { { name, named (false = the client gave no name), soleUnits (units in rows only this seller owns), sharedUnits (units in
--                 rows shared with others where this name was listed), shareMin (soleUnits/units), shareMax, minPrice, rows } } biggest first,
--   top (= sellers[1]), topShareMin, topShareMax (an upper bound among named sellers), concentrated (topShareMin >= 50%),
--   ownersAtLeast,
--   cheapEnd = { units (cheapest 15%), rows, upToPrice, oneSeller = "yes"|"no"|"unknown", owner (name|nil), topSoleShare },
--   note }
function Tools.Sellers(id)
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  return I.Cached("sellers:" .. id, function()
    local st = I.State()
    local rec = st and st.sellers[I.Realm()] and st.sellers[I.Realm()][tostring(id)]
    if not rec then return I.Fail("nodata") end
    return Analyse(id, rec)
  end)
end

-- Tools.SellersFor(id, maxAgeSeconds) -> Tools.Sellers(id) when a lookup no older than the limit exists, else nil
function Tools.SellersFor(id, maxAge)
  local r = Tools.Sellers(id)
  if r.ok and (time() - r.t) <= (maxAge or K.SELLER_FRESH_H * 3600) then return r end
  return nil
end

function Tools.SellersLines(r)
  if not r.ok then return { I.NotOk(r) } end
  if not r.sellers or #r.sellers == 0 then return { r.note or "no listings" } end
  local out = { string.format("Sellers of %s (looked up %.1fh ago, %d units, %d price rows%s)", I.Name(r.id), r.ageH, r.units, r.rowCount, r.complete == false and ", INCOMPLETE" or "") }
  for i = 1, math.min(6, #r.sellers) do
    local s = r.sellers[i]
    out[#out + 1] = string.format("  %s: %d units%s from %s (%.0f%%%s of the book)", s.name, s.soleUnits, s.sharedUnits > 0 and (" + up to " .. s.sharedUnits .. " shared") or "",
      I.Money(s.minPrice), s.shareMin * 100, s.shareMax > s.shareMin + 0.005 and (" to " .. string.format("%.0f%%", s.shareMax * 100)) or "")
  end
  out[#out + 1] = string.format("  top seller holds at least %.0f%%; %s; at least %d sellers", r.topShareMin * 100, r.concentrated and "CONCENTRATED" or "not concentrated", r.ownersAtLeast)
  out[#out + 1] = string.format("  cheap end (%d units up to %s): %s", r.cheapEnd.units, I.Money(r.cheapEnd.upToPrice),
    r.cheapEnd.oneSeller == "yes" and ("ONE SELLER" .. (r.cheapEnd.owner and (": " .. r.cheapEnd.owner) or "")) or (r.cheapEnd.oneSeller == "no" and "several sellers" or "cannot tell (names missing)"))
  return out
end

I.Slash("sellers", function(rest)
  local id, tail = I.ParseItem(rest)
  if not id then ns.Print("usage: /dm sellers <item> [lookup]   (lookup sends ONE search request; the auction house must be open)") return end
  if string.lower(tail or "") == "lookup" then
    local r = Tools.SellersLookup(id)
    ns.Print(r.ok and "seller lookup sent; run /dm sellers <item> again in a few seconds" or r.reason)
  else
    I.Say(Tools.SellersLines(Tools.Sellers(id)))
  end
end, "sellers <item> [lookup] - who sells an item (lookup = one search request, AH open)")

-- 2.9.0: a database-error line while the lookup waits is not a failure (TSM on this client): wait a little longer
ns.RegisterEvent("UI_ERROR_MESSAGE", function(_, _, msg)
  if not pending then return end
  local secret = rawget(_G, "issecretvalue")
  if type(secret) == "function" and select(2, pcall(secret, msg)) == true then return end
  local want = rawget(_G, "ERR_AUCTION_DATABASE_ERROR")
  if type(msg) == "string" and type(want) == "string" and msg == want then
    pending.deadline = pending.deadline + K.SEARCH_DB_ERROR_EXTEND
  end
end)
