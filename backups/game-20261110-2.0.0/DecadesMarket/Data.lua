-- Data.lua -- every price / stat / bag / board lookup. The only file that reads
-- Auctionator (Dump.lua goes through ns.Data for its raw access too).
--
-- Auctionator entry layout (Source/Database/Mixin.lua), db key = itemID as a string:
--   m      last seen minimum buyout (copper)
--   h[day] highest of that day's lows        (day keys are STRINGS in the live db)
--   l[day] lowest of that day's lows, omitted when equal to h
--   a[day] max quantity seen that day        (absent in pre-2020-12 databases)
-- day = floor((time() - Auctionator.Constants.SCAN_DAY_0) / 86400)
-- Per-day price used throughout = l[day] or h[day]  (what a buyer could pay).
local ADDON, ns = ...

local Data = {}
ns.Data = Data

local FALLBACK_SCAN_DAY0 = 1577836800 -- 2020-01-01T00:00:00Z
local WINDOW_DAYS = 14                -- Stats window, in scan-days
local MOVER_MIN_PRICE = 50            -- copper
local MOVER_MAX_AGE = 3               -- scan-days
local HEAVY_TTL = 300                 -- seconds a computed table may live without an invalidation
local AH_CUT = 0.95
local BAG_ITEM_CAP = 800

-- ---------------------------------------------------------------- raw Auctionator access
function Data.APIv1()
  local a = Auctionator
  if a and a.API and a.API.v1 then return a.API.v1 end
  return nil
end

function Data.ScanDay0()
  local c = Auctionator and Auctionator.Constants and Auctionator.Constants.SCAN_DAY_0
  if type(c) ~= "number" or c <= 0 then c = FALLBACK_SCAN_DAY0 end
  return c
end

function Data.ScanDay() return math.floor((time() - Data.ScanDay0()) / 86400) end

-- Read-only lookup of the current realm price table. Calls no Auctionator code:
-- the live database mixin table first, else the deserialized realm entry inside
-- the AUCTIONATOR_PRICE_DATABASE saved variable (other realms stay CBOR strings,
-- so the first table-valued key is the live one).
function Data.PriceTable()
  local ok, tbl, how, realmKey = pcall(function()
    local a = Auctionator
    if a and a.Database and type(a.Database.db) == "table" then
      return a.Database.db, "db_mixin", tostring((a.State and a.State.CurrentRealm) or "unknown")
    end
    local pd = AUCTIONATOR_PRICE_DATABASE
    if type(pd) == "table" then
      for key, val in pairs(pd) do
        if key ~= "__dbversion" and type(val) == "table" then
          return val, "realm_savedvar", tostring(key)
        end
      end
    end
    return nil
  end)
  if not ok then return nil, "error", nil end
  return tbl, how, realmKey
end

function Data.Available() return (Data.PriceTable()) ~= nil end

function Data.LatestDay(entry)
  local best = nil
  for _, name in ipairs({ "h", "l", "a" }) do
    local sub = entry[name]
    if type(sub) == "table" then
      for day, _ in pairs(sub) do
        local d = tonumber(day)
        if d then
          d = math.floor(d)
          if best == nil or d > best then best = d end
        end
      end
    end
  end
  return best
end

function Data.DayValue(sub, day)
  if type(sub) ~= "table" or day == nil then return nil end
  local v = sub[day]
  if v == nil then v = sub[tostring(day)] end -- day keys are strings or numbers
  return (type(v) == "number") and v or nil
end

function Data.RawPostingHistory() return AUCTIONATOR_POSTING_HISTORY end
function Data.RawVendorCache() return AUCTIONATOR_VENDOR_PRICE_CACHE end

-- ---------------------------------------------------------------- caches
local cache = { t = 0, items = {} }

local function Invalidate() cache = { t = 0, items = {} } end
local function Fresh()
  local now, day = time(), Data.ScanDay()
  if cache.t == 0 or now - cache.t > HEAVY_TTL or cache.day ~= day then
    cache = { t = now, day = day, items = {} }
  end
  return cache
end

ns.On("PRICES_CHANGED", Invalidate)
ns.On("DUMP_DONE", Invalidate)
Data.Invalidate = Invalidate

local function Entry(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local tbl = Data.PriceTable()
  if not tbl then return nil, id end
  local e = tbl[tostring(id)]
  if e == nil then e = tbl[id] end
  if type(e) ~= "table" then return nil, id end
  return e, id
end

-- Recorded days of an entry, oldest -> newest: { day =, low =, high =, qty = }
local function EntryDays(e)
  local seen, days = {}, {}
  local function scan(sub)
    if type(sub) ~= "table" then return end
    for k in pairs(sub) do
      local d = tonumber(k)
      if d and not seen[d] then
        d = math.floor(d)
        seen[d] = true
        local high = Data.DayValue(e.h, d)
        local low = Data.DayValue(e.l, d)
        high = high or low
        low = low or high
        if high then
          days[#days + 1] = { day = d, low = low, high = high, qty = Data.DayValue(e.a, d) }
        end
      end
    end
  end
  scan(e.h)
  scan(e.l)
  table.sort(days, function(a, b) return a.day < b.day end)
  return days
end

-- ---------------------------------------------------------------- simple lookups
function Data.Price(id)
  local e = Entry(id)
  if not e then return nil end
  local m = tonumber(e.m)
  if m and m > 0 then return m end
  return nil
end

function Data.Vendor(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local v
  local c = Data.RawVendorCache()
  if type(c) == "table" then v = tonumber(c[tostring(id)]) end
  if v == nil then
    local api = Data.APIv1()
    if api and api.GetVendorPriceByItemID then
      local ok, r = pcall(api.GetVendorPriceByItemID, "DecadesMarket", id)
      if ok then v = tonumber(r) end
    end
  end
  if v and v > 0 then return v end
  return nil
end

function Data.Age(id)
  local e = Entry(id)
  if not e then return nil end
  local latest = Data.LatestDay(e)
  if not latest then return nil end
  local age = Data.ScanDay() - latest
  if age < 0 then age = 0 end
  return age
end

function Data.History(id, maxDays)
  local out = {}
  local e = Entry(id)
  if not e then return out end
  maxDays = tonumber(maxDays) or 14
  local days = EntryDays(e)
  local first = #days - maxDays + 1
  if first < 1 then first = 1 end
  for i = first, #days do out[#out + 1] = days[i] end
  return out
end

function Data.Stats(id)
  local e, nid = Entry(id)
  if not e then return nil end
  local price = Data.Price(nid)
  if not price then return nil end

  local days = EntryDays(e)
  local today = Data.ScanDay()
  local win = {}
  for i = 1, #days do
    if days[i].day > today - WINDOW_DAYS then win[#win + 1] = days[i] end
  end

  local lo, hi, sum = nil, nil, 0
  for i = 1, #win do
    local d = win[i]
    if lo == nil or d.low < lo then lo = d.low end
    if hi == nil or d.high > hi then hi = d.high end
    sum = sum + d.low
  end
  local avg
  if #win > 0 then avg = sum / #win else lo, hi, avg = price, price, price end

  -- price vs the average of the window days BEFORE the latest recorded one
  local changePct
  if #win >= 2 then
    local prev = 0
    for i = 1, #win - 1 do prev = prev + win[i].low end
    prev = prev / (#win - 1)
    if prev > 0 then changePct = (price - prev) / prev * 100 end
  end
  local trend = "flat"
  if changePct then
    if changePct >= 5 then trend = "up" elseif changePct <= -5 then trend = "down" end
  end

  return {
    price = price, vendor = Data.Vendor(nid), age = Data.Age(nid),
    lo = lo, hi = hi, avg = avg, days = #win,
    changePct = changePct, trend = trend,
    qty = (#days > 0) and days[#days].qty or nil,
  }
end

-- ---------------------------------------------------------------- whole-table pass
-- One walk over the price table produces both LocalMovers and Index.
local function Compute()
  local c = Fresh()
  if c.computed then return c.computed end
  local out = { count = 0, fresh = 0, median = 0, up = {}, down = {}, nUp = 0, nDown = 0 }
  local tbl = Data.PriceTable()
  if tbl then
    local today = Data.ScanDay()
    local prices = {}
    local d1, d2
    local function scan(sub)
      if type(sub) ~= "table" then return end
      for k in pairs(sub) do
        local d = tonumber(k)
        if d then
          if d1 == nil or d > d1 then
            if d1 ~= nil then d2 = d1 end
            d1 = d
          elseif d ~= d1 and (d2 == nil or d > d2) then
            d2 = d
          end
        end
      end
    end
    for key, e in pairs(tbl) do
      local id = (type(key) == "number") and key or (type(key) == "string" and string.find(key, "^%d+$") and tonumber(key)) or nil
      local m = id and type(e) == "table" and tonumber(e.m) or nil
      if id and m and m > 0 then
        out.count = out.count + 1
        prices[#prices + 1] = m
        -- latest and previous recorded day, no allocation per entry
        d1, d2 = nil, nil
        scan(e.h)
        scan(e.l)
        if d1 then
          if d1 >= today then out.fresh = out.fresh + 1 end
          if d2 and today - d1 <= MOVER_MAX_AGE then
            local prev = Data.DayValue(e.l, d2) or Data.DayValue(e.h, d2)
            if prev and prev >= MOVER_MIN_PRICE and m >= MOVER_MIN_PRICE then
              local pct = (m - prev) / prev * 100
              if pct > 0 then
                out.nUp = out.nUp + 1
                out.up[#out.up + 1] = { id = id, price = m, prev = prev, pct = pct }
              elseif pct < 0 then
                out.nDown = out.nDown + 1
                out.down[#out.down + 1] = { id = id, price = m, prev = prev, pct = pct }
              end
            end
          end
        end
      end
    end
    if #prices > 0 then
      table.sort(prices)
      local mid = math.floor((#prices + 1) / 2)
      if #prices % 2 == 1 then out.median = prices[mid]
      else out.median = math.floor((prices[mid] + prices[mid + 1]) / 2) end
    end
    table.sort(out.up, function(a, b)
      if a.pct ~= b.pct then return a.pct > b.pct end
      return a.id < b.id
    end)
    table.sort(out.down, function(a, b)
      if a.pct ~= b.pct then return a.pct < b.pct end
      return a.id < b.id
    end)
  end
  c.computed = out
  return out
end

local function Slice(list, limit)
  local r = {}
  for i = 1, math.min(#list, limit) do
    local row = list[i]
    r[i] = { id = row.id, price = row.price, prev = row.prev, pct = row.pct }
  end
  return r
end

function Data.LocalMovers(limit)
  limit = math.floor(tonumber(limit) or 10)
  if limit < 0 then limit = 0 end
  local c = Compute()
  return { up = Slice(c.up, limit), down = Slice(c.down, limit) }
end

function Data.Index()
  local c = Compute()
  return { count = c.count, fresh = c.fresh, median = c.median, up = c.nUp, down = c.nDown }
end

-- ---------------------------------------------------------------- bags
-- Walk bags 0-4. piles = number of occupied slots per item (what the dump has
-- always called `bags`), qty = real stack quantity. Capped like the 1.4.0 dump.
function Data.ScanBags(cap)
  cap = cap or BAG_ITEM_CAP
  local piles, qty, count = {}, {}, 0
  for bag = 0, 4 do
    local okN, numSlots = pcall(function()
      if C_Container and C_Container.GetContainerNumSlots then
        return C_Container.GetContainerNumSlots(bag)
      end
      if type(GetContainerNumSlots) == "function" then return GetContainerNumSlots(bag) end
      return 0
    end)
    if okN and type(numSlots) == "number" then
      for slot = 1, numSlots do
        if count >= cap then return piles, qty, count end
        local okI, itemID = pcall(function()
          if C_Container and C_Container.GetContainerItemID then
            return C_Container.GetContainerItemID(bag, slot)
          end
          if type(GetContainerItemID) == "function" then return GetContainerItemID(bag, slot) end
          return nil
        end)
        local id = okI and tonumber(itemID) or nil
        if id and id > 0 then
          if piles[id] == nil then
            count = count + 1
            piles[id] = 0
            qty[id] = 0
          end
          piles[id] = piles[id] + 1
          local stack = 1
          pcall(function()
            if C_Container and C_Container.GetContainerItemInfo then
              local info = C_Container.GetContainerItemInfo(bag, slot)
              if type(info) == "table" then stack = tonumber(info.stackCount) or 1 end
            elseif type(GetContainerItemInfo) == "function" then
              local _, n = GetContainerItemInfo(bag, slot)
              stack = tonumber(n) or 1
            end
          end)
          if stack < 1 then stack = 1 end
          qty[id] = qty[id] + stack
        end
      end
    end
  end
  return piles, qty, count
end

function Data.Bags()
  local _, qty = Data.ScanBags()
  local items, ahTotal, vendorTotal, bestTotal = {}, 0, 0, 0
  for id, count in pairs(qty) do
    local price, vendor = Data.Price(id), Data.Vendor(id)
    local ahUnit = price and math.floor(price * AH_CUT) or nil
    local best, unit = "none", 0
    if ahUnit and (not vendor or ahUnit >= vendor) then best, unit = "ah", ahUnit
    elseif vendor then best, unit = "vendor", vendor end
    if ahUnit then ahTotal = ahTotal + ahUnit * count end
    if vendor then vendorTotal = vendorTotal + vendor * count end
    local value = unit * count
    bestTotal = bestTotal + value
    items[#items + 1] = { id = id, count = count, price = price, vendor = vendor,
                          value = value, best = best }
  end
  table.sort(items, function(a, b)
    if a.value ~= b.value then return a.value > b.value end
    return a.id < b.id
  end)
  return { items = items, ahTotal = ahTotal, vendorTotal = vendorTotal, bestTotal = bestTotal }
end

-- ---------------------------------------------------------------- own postings
function Data.MyPosts(limit)
  limit = math.floor(tonumber(limit) or 20)
  local c = Fresh()
  if not c.posts or time() - (c.postsT or 0) > 30 then
    local rows = {}
    local src = Data.RawPostingHistory()
    if type(src) == "table" then
      for key, list in pairs(src) do
        local id = (key ~= "__dbversion") and tonumber(key) or nil
        if id and type(list) == "table" then
          for i = 1, #list do
            local r = list[i]
            local price = type(r) == "table" and tonumber(r.price) or nil
            if price then
              rows[#rows + 1] = { id = id, price = price, quantity = tonumber(r.quantity) or 1,
                                  time = tonumber(r.time) or 0, seq = i }
            end
          end
        end
      end
    end
    table.sort(rows, function(a, b)
      if a.time ~= b.time then return a.time > b.time end
      if a.id ~= b.id then return a.id < b.id end
      return a.seq > b.seq
    end)
    c.posts, c.postsT = rows, time()
  end
  local out = {}
  for i = 1, math.min(#c.posts, limit) do
    local r = c.posts[i]
    out[i] = { id = r.id, price = r.price, quantity = r.quantity, time = r.time }
  end
  return out
end

function Data.Snapshots()
  local db = ns.db
  if type(db) ~= "table" or type(db.snapshots) ~= "table" then return {} end
  return db.snapshots[ns.Util.RealmKey()] or {}
end

-- ---------------------------------------------------------------- analysis board
function Data.Board()
  local b = _G.DecadesMarketBoard
  if type(b) == "table" then return b end
  return nil
end

local boardIndex = { stamp = nil, byId = nil }

local function Add(map, id, kind, text, tone)
  id = tonumber(id)
  if not id then return end
  local list = map[id]
  if not list then list = {}; map[id] = list end
  list[#list + 1] = { kind = kind, text = text, tone = tone }
end

local function ListOf(t) if type(t) == "table" then return t end return {} end

local function BuildBoardIndex(b)
  local map = {}
  local M = ns.Util.FormatMoney
  local mv = ListOf(b.movers)
  for _, r in ipairs(ListOf(mv.up)) do
    if tonumber(r.ret_pct) then Add(map, r.i, "mover", string.format("Mover %+.1f%%", r.ret_pct), "good") end
  end
  for _, r in ipairs(ListOf(mv.down)) do
    if tonumber(r.ret_pct) then Add(map, r.i, "mover", string.format("Mover %+.1f%%", r.ret_pct), "bad") end
  end
  local br = ListOf(b.breaks)
  for _, r in ipairs(ListOf(br.up)) do
    Add(map, r.i, "break", "Breakout up" .. (tonumber(r.p) and (" @ " .. M(r.p)) or ""), "good")
  end
  for _, r in ipairs(ListOf(br.down)) do
    Add(map, r.i, "break", "Breakdown" .. (tonumber(r.p) and (" @ " .. M(r.p)) or ""), "bad")
  end
  local arrow = "\226\134\146" -- UTF-8 right arrow
  for _, r in ipairs(ListOf(b.flips)) do
    if tonumber(r.buy) and tonumber(r.sell) then
      Add(map, r.i, "flip", "Flip: vendor " .. M(r.buy) .. " " .. arrow .. " AH " .. M(r.sell), "good")
    end
  end
  for _, r in ipairs(ListOf(b.squeeze)) do
    local t = "Squeeze"
    if tonumber(r.box_pct) then t = t .. string.format(" (box %.0f%%)", r.box_pct) end
    Add(map, r.i, "squeeze", t, "info")
  end
  for _, r in ipairs(ListOf(b.drain)) do
    local t = "Drain"
    if tonumber(r.stock) then t = t .. string.format(": %d left", math.floor(r.stock)) end
    Add(map, r.i, "drain", t, "info")
  end
  local cr = ListOf(b.crafts)
  for _, r in ipairs(ListOf(cr.top)) do
    if tonumber(r.out) then
      local t = "Craft"
      if tonumber(r.net_unit) then t = t .. ": " .. M(r.net_unit) .. " net" end
      if tonumber(r.roi) then t = t .. string.format(" (ROI %.0f%%)", r.roi * 100) end
      Add(map, r.out, "craft", t, (tonumber(r.net_unit) or 0) >= 0 and "good" or "bad")
    end
  end
  return map
end

function Data.Signals(id)
  id = ns.Util.ItemID(id)
  local out = {}
  local b = Data.Board()
  if not b or not id then return out end
  local stamp = tostring(b.generatedAt) .. ":" .. tostring(b)
  if boardIndex.stamp ~= stamp then
    local ok, map = pcall(BuildBoardIndex, b)
    boardIndex.stamp = stamp
    boardIndex.byId = ok and map or {}
    if not ok then ns.Fail("board index", map) end
  end
  local list = boardIndex.byId and boardIndex.byId[id]
  if list then
    for i = 1, #list do
      out[i] = { kind = list[i].kind, text = list[i].text, tone = list[i].tone }
    end
  end
  return out
end

-- ---------------------------------------------------------------- scan hook
-- Auctionator fires no game event after a scan; it has its own EventBus. Listen
-- (guarded, pcall'd inside) so the window refreshes when a scan finishes.
ns.RegisterEvent("PLAYER_LOGIN", function()
  pcall(function()
    local bus = Auctionator and Auctionator.EventBus
    if not bus or type(bus.Register) ~= "function" then return end
    local names = {}
    local fs = Auctionator.FullScan and Auctionator.FullScan.Events
    local inc = Auctionator.IncrementalScan and Auctionator.IncrementalScan.Events
    names[#names + 1] = fs and fs.ScanComplete or "replicate_scan_complete"
    names[#names + 1] = inc and inc.ScanComplete or "full_incremental_scan_complete"
    local listener = {}
    function listener:ReceiveEvent()
      local ok, err = pcall(ns.Fire, "PRICES_CHANGED")
      if not ok then ns.Fail("scan hook", err) end
    end
    bus:Register(listener, names)
  end)
end)
