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

-- Auctionator's table for the current realm. Calls no Auctionator code: the live
-- database mixin table first, else the deserialized realm entry inside the
-- AUCTIONATOR_PRICE_DATABASE saved variable (other realms stay CBOR strings,
-- so the first table-valued key is the live one).
local function AuctionatorTable()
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

function Data.AuctionatorInstalled()
  return (Auctionator ~= nil) or (type(AUCTIONATOR_PRICE_DATABASE) == "table")
end

function Data.SourceSetting()
  local s = ns.db and ns.db.settings and ns.db.settings.priceSource
  if s == "own" or s == "auctionator" then return s end
  return "auto"
end

-- Which table prices come from. Returns tbl, how, realmKey where how is
--   "own"          our scanned store only
--   "db_mixin" / "realm_savedvar"   Auctionator only
--   "merged"       auto mode with both: per item the entry seen more recently wins (ours on
--                  a tie), Auctionator fills the items we have not scanned
local resolved = nil
local MERGE_TTL = 300

function Data.PriceTable()
  local src = Data.SourceSetting()
  local own = (src ~= "auctionator") and ns.Store and ns.Store.Items() or nil
  local aTbl, aHow, aRealm
  if src ~= "own" then aTbl, aHow, aRealm = AuctionatorTable() end
  if own and aTbl and src == "auto" then
    local r = resolved
    if r and r.own == own and r.a == aTbl and time() - r.t <= MERGE_TTL then
      return r.tbl, "merged", r.realm
    end
    -- An item in both tables takes the entry that was seen more recently (the later
    -- recorded scan-day); ours on a tie, or when either side has no readable day.
    local merged = {}
    for k, v in pairs(aTbl) do merged[k] = v end
    for k, v in pairs(own) do
      local theirs = aTbl[k]
      if type(theirs) == "table" and type(v) == "table" then
        local od, ad = Data.LatestDay(v), Data.LatestDay(theirs)
        if od and ad and ad > od then v = theirs end
      end
      merged[k] = v
    end
    resolved = { own = own, a = aTbl, tbl = merged, t = time(), realm = ns.Util.RealmKey() }
    return merged, "merged", resolved.realm
  end
  if own then return own, "own", ns.Util.RealmKey() end
  if aTbl then return aTbl, aHow, aRealm end
  return nil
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

function Data.AuctionatorVendorCache() return AUCTIONATOR_VENDOR_PRICE_CACHE end
function Data.AuctionatorPostingHistory() return AUCTIONATOR_POSTING_HISTORY end

-- Vendor prices for the dump: Auctionator's cache with our merchant records over it.
function Data.RawVendorCache()
  local out, any = {}, false
  local a = Data.AuctionatorVendorCache()
  if type(a) == "table" then for k, v in pairs(a) do out[k] = v; any = true end end
  local own = ns.db and ns.db.vendor
  if type(own) == "table" then for k, v in pairs(own) do out[tostring(k)] = v; any = true end end
  return any and out or a
end

-- Flat posting rows { id, price (per unit), quantity, time, state }, newest first.
-- Our own ledger first; Auctionator's history only for postings older than the
-- ledger's first row, so a post seen by both is not counted twice.
local function PostRows()
  local rows, ledgerStart = {}, nil
  local L = ns.db and ns.db.ledger and ns.db.ledger[ns.Util.RealmKey()]
  if type(L) == "table" and type(L.posts) == "table" then
    for i = 1, #L.posts do
      local r = L.posts[i]
      if type(r) == "table" and tonumber(r.id) and tonumber(r.price) then
        local t = tonumber(r.time) or 0
        rows[#rows + 1] = { id = tonumber(r.id), price = tonumber(r.price), quantity = tonumber(r.quantity) or 1,
                            time = t, state = r.state, seq = i }
        if not ledgerStart or t < ledgerStart then ledgerStart = t end
      end
    end
  end
  local src = Data.AuctionatorPostingHistory()
  if type(src) == "table" then
    for key, list in pairs(src) do
      local id = (key ~= "__dbversion") and tonumber(key) or nil
      if id and type(list) == "table" then
        for i = 1, #list do
          local r = list[i]
          local price = type(r) == "table" and tonumber(r.price) or nil
          local t = type(r) == "table" and tonumber(r.time) or 0
          if price and (not ledgerStart or t < ledgerStart) then
            rows[#rows + 1] = { id = id, price = price, quantity = tonumber(r.quantity) or 1,
                                time = t or 0, bid = tonumber(r.bidPrice), seq = i }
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
  return rows
end

-- The same rows in Auctionator's posting-history shape, for the dump:
-- ["itemID"] = { {price=, quantity=, time=, bidPrice=}, ... } oldest first.
function Data.RawPostingHistory()
  local out, any = {}, false
  local rows = PostRows()
  for i = #rows, 1, -1 do
    local r = rows[i]
    local k = tostring(r.id)
    out[k] = out[k] or {}
    out[k][#out[k] + 1] = { price = r.price, quantity = r.quantity, time = r.time, bidPrice = r.bid }
    any = true
  end
  -- variant-keyed Auctionator rows are mirrored too, as the dump always has
  local src = Data.AuctionatorPostingHistory()
  if type(src) == "table" then
    for key, list in pairs(src) do
      if key ~= "__dbversion" and not tonumber(key) then out[key] = list; any = true end
    end
  end
  return any and out or src
end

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

local function InvalidateAll() resolved = nil; Invalidate() end
ns.On("PRICES_CHANGED", InvalidateAll)
ns.On("DUMP_DONE", InvalidateAll)
ns.On("SETTINGS_CHANGED", InvalidateAll)
ns.On("LEDGER_CHANGED", function() if cache.posts then cache.posts = nil end end)
Data.Invalidate = InvalidateAll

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

-- Vendor SELL price: what a vendor pays the player for one unit. This is the number the
-- "Vendor it / Sell on AH" verdicts and the Bags tab compare the AH against.
-- Source: the 11th return of C_Item.GetItemInfo (itemSellPrice), the call Auctionator's
-- tooltip uses on this client (Source\Tooltips\Main.lua:60-63, index
-- Auctionator.Constants.ITEM_INFO.SELL_PRICE = 11). Needs the item cached; an uncached
-- item asks for a load and answers nil now, a cached item that cannot be sold (0) is nil
-- as well. Positive answers never change, so they are kept for the session.
local sellCache = {}
local sellAsked = {}
function Data.VendorSell(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local hit = sellCache[id]
  if hit then return hit end
  local ok, price = pcall(function()
    local getter = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if type(getter) ~= "function" then return nil end
    local r = { getter(id) }
    if r[1] == nil then
      if not sellAsked[id] and C_Item and C_Item.RequestLoadItemDataByID then
        sellAsked[id] = true
        C_Item.RequestLoadItemDataByID(id)
      end
      return nil
    end
    local v = r[11]
    if type(v) == "number" and v > 0 then return v end
    return nil
  end)
  if ok and type(price) == "number" then
    sellCache[id] = price
    return price
  end
  return nil
end

-- Merchant BUY price: what a merchant charges the player for the item (what Auctionator's
-- vendor cache holds too). Our own merchant record wins, Auctionator's cache is the
-- fallback. This is the cost side of a vendor-to-AH flip, NOT what a vendor pays.
function Data.VendorBuy(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local v
  local own = ns.db and ns.db.vendor
  if type(own) == "table" then v = tonumber(own[id]) end
  if v == nil then
    local c = Data.AuctionatorVendorCache()
    if type(c) == "table" then v = tonumber(c[tostring(id)]) end
  end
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

-- Data.Vendor is what the vendor PAYS (it used to return the merchant's price).
Data.Vendor = Data.VendorSell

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

-- Sturdier than the bare minimum: the unit price at which the cheapest 15% of
-- listed quantity is covered. Only our own scans record it.
function Data.Market(id)
  local e = Entry(id)
  if not e then return nil end
  local mk = tonumber(e.mk)
  if mk and mk > 0 then return mk end
  return nil
end

-- ---------------------------------------------------------------- depth / sell-through
-- Only our own scans record a ladder (Auctionator keeps just the minimum), so for an
-- item that comes from Auctionator's table these return empty / nil.
-- Depth(id) -> array cheapest first of { price =, qty =, cum =, bucket = bool }.
--   Leading levels are exact unit prices; levels with bucket = true are premium
--   buckets labelled by the lowest price they hold (see Store.lua). The array also
--   carries: .total (units listed), .auctions, .scanned (epoch), .exact (number of
--   exact levels) and .market. The same table is returned as the second value.
function Data.Depth(id)
  local out = {}
  out.total, out.auctions, out.scanned, out.exact = 0, 0, 0, 0
  local e = Entry(id)
  if not e or not ns.Store then return out, out end
  local levels, lx = ns.Store.Levels(e)
  if not levels then return out, out end
  for i = 1, #levels do
    local lv = levels[i]
    out[i] = { price = lv.price, qty = lv.qty, cum = lv.cum, bucket = lv.bucket }
  end
  out.total = (#levels > 0) and levels[#levels].cum or 0
  out.auctions, out.scanned, out.exact = tonumber(e.n) or 0, tonumber(e.lt) or 0, lx
  out.market = tonumber(e.mk)
  return out, out
end

-- Units listed at or below `price` in the latest own scan. A premium bucket counts
-- whole once its lowest price is within reach, so beyond the exact levels this is an
-- upper bound; the second value says whether the answer is exact.
function Data.UnitsAtOrBelow(id, price)
  local d = Data.Depth(id)
  price = tonumber(price)
  if not price or #d == 0 then return nil end
  local n, exact = 0, true
  for i = 1, #d do
    if d[i].price <= price then
      n = n + d[i].qty
      if d[i].bucket then exact = false end
    end
  end
  return n, exact
end

local BUCKET_NAMES = { "at market (to +2%)", "to +10%", "to +25%", "to +50%", "beyond +50%" }

local function Grade(pairs_, hours, sold)
  if pairs_ >= 8 and hours >= 24 and sold >= 30 then return "good" end
  if pairs_ >= 4 and hours >= 8 and sold >= 10 then return "fair" end
  if pairs_ >= 2 and hours >= 2 and sold >= 3 then return "low" end
  return "none"
end
Data.SellGrade = Grade

-- SellRate(id) -> nil without evidence, else
--   { buckets = { {name=, maxPremium=, rate= (units/hour or nil), sold=, hours=, pairs=}, x5 },
--     pairs = valid scan pairs, hours = observation hours, sold = estimated units sold,
--     grade = "none"|"low"|"fair"|"good" }
-- Estimated by construction: cancels count as sales, new listings hide sales.
function Data.SellRate(id)
  local e = Entry(id)
  if not e or type(e.sr) ~= "table" then return nil end
  local sr = e.sr
  local out = { buckets = {}, pairs = tonumber(sr.n) or 0, hours = 0, sold = 0 }
  local prem = ns.Store and ns.Store.PREMIUM or { 1.02, 1.10, 1.25, 1.50 }
  for b = 1, 5 do
    local sold, hours = tonumber(sr.s[b]) or 0, tonumber(sr.h[b]) or 0
    out.buckets[b] = { name = BUCKET_NAMES[b], maxPremium = prem[b] and (prem[b] - 1) or nil,
                       rate = (hours > 0) and (sold / hours) or nil, sold = sold, hours = hours,
                       pairs = tonumber(sr.c[b]) or 0 }
    out.sold = out.sold + sold
    if hours > out.hours then out.hours = hours end
  end
  out.grade = Grade(out.pairs, out.hours, out.sold)
  return out
end

-- TimeToSell(id, price) -> hours, grade, info   (hours is nil when the evidence is not enough)
--   hours = max(1, units listed at or below price) / (sum of the rates of the premium
--   buckets up to price's bucket). `price` is measured against the cheapest listing of
--   the latest own scan. info = { queue =, rate =, bucket =, pairs =, hours =, sold =,
--   exact =, reason = "..." when nil }. See Store.lua for the method and its biases.
function Data.TimeToSell(id, price)
  local info = {}
  price = tonumber(price)
  local e = Entry(id)
  if not price or not e or type(e.sr) ~= "table" then
    info.reason = "no sell-through evidence recorded for this item"
    return nil, "none", info
  end
  local levels = ns.Store and ns.Store.Levels(e)
  if not levels or #levels == 0 then
    info.reason = "no own scan ladder for this item"
    return nil, "none", info
  end
  local sr = e.sr
  local b = ns.Store.BucketOf(price, levels[1].price)
  local rate, sold, hours, pairs_ = 0, 0, 0, 0
  for k = 1, b do
    local h = tonumber(sr.h[k]) or 0
    if h > 0 then
      rate = rate + (tonumber(sr.s[k]) or 0) / h
      sold = sold + (tonumber(sr.s[k]) or 0)
      if h > hours then hours = h end
      local c = tonumber(sr.c[k]) or 0
      if c > pairs_ then pairs_ = c end
    end
  end
  local queue, exact = Data.UnitsAtOrBelow(id, price)
  info.queue, info.rate, info.bucket, info.pairs, info.hours, info.sold, info.exact = queue or 0, rate, b, pairs_, hours, sold, exact
  local grade = Grade(pairs_, hours, sold)
  if grade == "none" then
    if pairs_ >= 2 and hours >= 2 then
      info.reason = "no sales observed in " .. string.format("%.0f", hours) .. " hours"
    else
      info.reason = "not enough scan pairs yet"
    end
    return nil, "none", info
  end
  if rate <= 0 then
    info.reason = "no sales observed in " .. string.format("%.0f", hours) .. " hours"
    return nil, grade, info
  end
  return math.max(1, queue or 0) / rate, grade, info
end

-- Data.EtaText(hours) -> a phrase that sounds like the estimate it is ("about 2h", "2-3 days").
function Data.EtaText(hours)
  hours = tonumber(hours)
  if not hours or hours < 0 then return nil end
  if hours < 0.75 then return "under an hour" end
  if hours < 1.5 then return "about 1h" end
  if hours < 20 then return "about " .. math.floor(hours + 0.5) .. "h" end
  if hours < 36 then return "about a day" end
  local d = hours / 24
  if d < 14 then
    local lo = math.floor(d)
    return lo .. "-" .. (lo + 1) .. " days"
  end
  if d < 60 then return "about " .. math.floor(d / 7 + 0.5) .. " weeks" end
  return "over 2 months"
end

-- Data.SellPlan(id) -> the rows the card's time-to-sell panel shows.
--   { state = "ok" | "noevidence" | "nodepth",
--     reason = text when not ok (what is needed),
--     cheapest = lowest listed unit price of the latest own scan,
--     rows = { { key =, label =, price =, hours = (nil without an estimate), grade =, eta = text,
--                info = TimeToSell's info }, ... } ascending by price: undercut the cheapest by
--            1% (at least 1c), match it, the market price (only when it differs from the
--            cheapest by more than 2%), then 10% and 25% above the cheapest,
--     evidence = { pairs =, hours =, sold =, grade = } from SellRate (zeros without) }
-- "nodepth": no own ladder (price from Auctionator, or never scanned by us); "noevidence":
-- a ladder but not enough scan pairs yet, or no sale observed at any of the price points.
function Data.SellPlan(id)
  local plan = { state = "nodepth", rows = {}, evidence = { pairs = 0, hours = 0, sold = 0, grade = "none" } }
  local d = Data.Depth(id)
  if #d == 0 then
    plan.reason = "Needs your own scan of this item"
    return plan
  end
  local cheapest = d[1].price
  plan.cheapest = cheapest
  local pts = {}
  local function add(key, label, price)
    price = math.floor(price)
    if price < 1 then price = 1 end
    pts[#pts + 1] = { key = key, label = label, price = price }
  end
  add("undercut", "Undercut", cheapest - math.max(1, math.floor(cheapest * 0.01)))
  local mk = tonumber(d.market)
  local marketRow = mk and mk > cheapest * 1.02
  add("match", marketRow and "Match" or "Match (market)", cheapest)
  if marketRow then add("market", "Market price", mk) end
  -- (a step that lands on the market price is not listed twice: the market row stays)
  if not (marketRow and math.floor(cheapest * 1.10) == math.floor(mk)) then add("up10", "10% above", cheapest * 1.10) end
  if not (marketRow and math.floor(cheapest * 1.25) == math.floor(mk)) then add("up25", "25% above", cheapest * 1.25) end
  table.sort(pts, function(a, b) return a.price < b.price end)
  local last
  local any = false
  for _, p in ipairs(pts) do
    if not last or p.price > last then   -- tiny prices can collapse onto each other: keep one
      local hours, grade, info = Data.TimeToSell(id, p.price)
      p.hours, p.grade, p.info = hours, grade, info
      p.eta = hours and Data.EtaText(hours) or nil
      if hours then any = true end
      plan.rows[#plan.rows + 1] = p
      last = p.price
    end
  end
  local sr = Data.SellRate(id)
  if sr then plan.evidence = { pairs = sr.pairs, hours = sr.hours, sold = sr.sold, grade = sr.grade } end
  if any then
    plan.state = "ok"
  else
    plan.state = "noevidence"
    plan.reason = "Needs a few scans a few hours apart"
  end
  return plan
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
    price = price, vendor = Data.VendorSell(nid), vendorBuy = Data.VendorBuy(nid), age = Data.Age(nid),
    lo = lo, hi = hi, avg = avg, days = #win,
    changePct = changePct, trend = trend,
    qty = (#days > 0) and days[#days].qty or nil,
    market = tonumber(e.mk), listings = tonumber(e.n),
  }
end

-- ---------------------------------------------------------------- trend, timeframes, range
-- Everything the arrows, the trend word, the change strip and the range bar show comes from
-- the functions below, so every screen means the same thing by "rising".
--
-- Window days of an entry (recorded scan-days newer than WINDOW_DAYS), oldest -> newest.
local function WindowOf(id)
  if not id then return nil end
  local c = Fresh()
  c.win = c.win or {}
  local hit = c.win[id]
  if hit ~= nil then return hit or nil end
  local e, nid = Entry(id)
  local out = false
  if e then
    local price = Data.Price(nid)
    if price then
      local today = Data.ScanDay()
      local days = {}
      for _, d in ipairs(EntryDays(e)) do
        if d.day > today - WINDOW_DAYS then days[#days + 1] = d end
      end
      out = { id = nid, price = price, days = days, today = today, last = Data.LatestDay(e) }
    end
  end
  c.win[id] = out
  return out or nil
end

local TREND_MIN_DAYS = 3        -- fewer recorded days than this: no verdict
local FLAT_PCT, DRIFT_PCT, MOVE_PCT = 3, 8, 20
local EXTREME_SPREAD = 0.10     -- a range must be 10% wide before we talk about bottoms and tops
local LOW_ZONE, HIGH_ZONE = 0.20, 0.80

-- Data.Classify(days, price) -> the one classification every arrow and word comes from.
--   days  = recorded days, oldest -> newest, each { low =, high = } (what Stats uses)
--   price = the current price (defaults to the newest day's low)
-- Rules (the same text is in the README):
--   * fewer than 3 recorded days -> dir "none", word "Not enough history".
--   * pct = price against the average of the EARLIER days (the same number as Stats.changePct).
--     |pct| < 3 = flat, < 8 = strength 1 (drifting), < 20 = strength 2 (moving), else 3 (spiking).
--   * strength 3 is always "Spiking" (up) or "Crashing" (down).
--   * otherwise, if the 14-day range is at least 10% wide and the price sits in its lowest
--     fifth while not falling: "Bottoming"; in its top fifth while not rising: "Topping".
--   * otherwise "Drifting up" / "Rising" (strength 1 / 2), "Drifting down" / "Falling", "Flat".
-- Returns { dir = "up"|"down"|"flat"|"none", strength = 0..3, word =, pct =, pos = 0..1 (place
-- in the range), lo =, hi =, avg =, n = recorded days, spread = }.
function Data.Classify(days, price)
  local n = type(days) == "table" and #days or 0
  local out = { dir = "none", strength = 0, word = "Not enough history", n = n }
  if n == 0 then return out end
  price = tonumber(price) or tonumber(days[n].low)
  if not price or price <= 0 then return out end
  local lo, hi, sum = price, price, 0
  for i = 1, n do
    local d = days[i]
    local l, h = tonumber(d.low) or tonumber(d.high), tonumber(d.high) or tonumber(d.low)
    if not l then return out end
    if l < lo then lo = l end
    if h > hi then hi = h end
    sum = sum + l
  end
  out.lo, out.hi, out.avg = lo, hi, sum / n
  if hi > lo then
    out.pos = (price - lo) / (hi - lo)
    if out.pos < 0 then out.pos = 0 elseif out.pos > 1 then out.pos = 1 end
    out.spread = (hi - lo) / lo
  else
    out.pos, out.spread = 0.5, 0
  end
  if n < TREND_MIN_DAYS then return out end
  local prev = 0
  for i = 1, n - 1 do prev = prev + (tonumber(days[i].low) or tonumber(days[i].high)) end
  prev = prev / (n - 1)
  if prev <= 0 then return out end
  local pct = (price - prev) / prev * 100
  out.pct = pct
  local a = math.abs(pct)
  local strength = (a < FLAT_PCT and 0) or (a < DRIFT_PCT and 1) or (a < MOVE_PCT and 2) or 3
  out.strength = strength
  out.dir = (strength == 0 and "flat") or (pct > 0 and "up" or "down")
  if strength == 3 then
    out.word = pct > 0 and "Spiking" or "Crashing"
  elseif out.spread >= EXTREME_SPREAD and out.pos <= LOW_ZONE and out.dir ~= "down" then
    out.word = "Bottoming"
  elseif out.spread >= EXTREME_SPREAD and out.pos >= HIGH_ZONE and out.dir ~= "up" then
    out.word = "Topping"
  elseif strength == 0 then
    out.word = "Flat"
  elseif pct > 0 then
    out.word = (strength == 1) and "Drifting up" or "Rising"
  else
    out.word = (strength == 1) and "Drifting down" or "Falling"
  end
  return out
end

-- Data.Trend(id) -> Classify of the item's 14-day window at its current price, plus
-- .age (scan-days since it was last seen), .price and .id. nil when the item has no price.
function Data.Trend(id)
  local w = WindowOf(ns.Util.ItemID(id))
  if not w then return nil end
  local c = Fresh()
  c.trend = c.trend or {}
  local t = c.trend[w.id]
  if t then return t end
  t = Data.Classify(w.days, w.price)
  t.id = w.id
  t.age = w.last and math.max(0, w.today - w.last) or nil
  t.price = w.price
  c.trend[w.id] = t
  return t
end

-- Multi-timeframe change. "N days ago" means the SCAN-DAY (latest recorded day) - N, because
-- history is one point per recorded scan-day and has gaps. If that exact day was not scanned,
-- the nearest EARLIER recorded day within a tolerance stands in for it (1 day: none,
-- 3 days: 1, 7 days: 2, 14 days: 3 days earlier); a later day is never used, and when no
-- recorded day qualifies the timeframe has no value (pct = nil), never a guess.
-- The reference price of a day is its low (what Stats uses); "now" is the current price.
local FRAMES = { { days = 1, tol = 0 }, { days = 3, tol = 1 }, { days = 7, tol = 2 }, { days = 14, tol = 3 } }
Data.TIMEFRAMES = FRAMES

-- Pure form for tests: days = EntryDays-shaped array, latest = the day "now" belongs to.
-- Returns one { days =, pct =, ref =, refDay =, span = } per timeframe (pct nil = no value).
function Data.ChangesFor(days, latest, price)
  local out = {}
  for i, f in ipairs(FRAMES) do
    local row = { days = f.days }
    out[i] = row
    local target = latest and (latest - f.days)
    if target and price and price > 0 and type(days) == "table" then
      local best
      for j = 1, #days do
        local d = days[j].day
        if d <= target and target - d <= f.tol and (not best or d > days[best].day) then best = j end
      end
      if best then
        local ref = tonumber(days[best].low) or tonumber(days[best].high)
        if ref and ref > 0 then
          row.pct, row.ref, row.refDay = (price - ref) / ref * 100, ref, days[best].day
          row.span = latest - days[best].day
        end
      end
    end
  end
  return out
end

function Data.Changes(id)
  local e, nid = Entry(id)
  if not e then return Data.ChangesFor(nil, nil, nil) end
  local price = Data.Price(nid)
  local latest = Data.LatestDay(e)
  if not price or not latest then return Data.ChangesFor(nil, nil, nil) end
  return Data.ChangesFor(EntryDays(e), latest, price)
end

-- Data.Range(id) -> { lo, hi, avg, price, pos (0..1), flat = true when the range is a single
-- price, n = days } for the range bar; nil without a price. Same window and numbers as Stats.
function Data.Range(id)
  local w = WindowOf(ns.Util.ItemID(id))
  if not w then return nil end
  local c = Data.Classify(w.days, w.price)
  if not c.lo then return nil end
  return { lo = c.lo, hi = c.hi, avg = c.avg, price = w.price,
           pos = c.pos or 0.5, flat = not (c.hi > c.lo), n = #w.days }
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

-- ---------------------------------------------------------------- categories
-- Item class comes from C_Item.GetItemInfoInstant (itemID, type, subType, equipLoc, icon,
-- classID, subClassID): DecadesGuildOps reads it the same way (Features\GearAudit.lua:110,
-- classID / subClassID are returns 6 and 7) and Auctionator uses select(6, ...) on it
-- (Source\Utilities\DBKeyFromLink.lua:20). It answers from client data without needing the
-- item cached, but an id it does not know answers nil: that item is "Uncategorised".
Data.CATEGORIES = {
  { "herbs", "Herbs" }, { "ore", "Ore and metal" }, { "cloth", "Cloth" }, { "leather", "Leather" },
  { "enchanting", "Enchanting" }, { "gems", "Gems" }, { "cooking", "Food and cooking" },
  { "consumables", "Consumables" }, { "tradeother", "Other trade goods" }, { "gear", "Weapons and armor" },
  { "other", "Everything else" }, { "unknown", "Uncategorised" },
}
local CAT_LABEL = {}
for _, c in ipairs(Data.CATEGORIES) do CAT_LABEL[c[1]] = c[2] end
Data.CATEGORY_LABEL = CAT_LABEL

-- Item class ids: 0 consumable, 2 weapon, 3 gem, 4 armor, 7 trade goods. Trade-goods
-- subclasses: 5 cloth, 6 leather, 7 metal and stone, 8 meat, 9 herb, 12 enchanting.
-- Consumable subclass 5 is food and drink.
function Data.CategoryOf(classID, subClassID)
  classID, subClassID = tonumber(classID), tonumber(subClassID)
  if not classID then return "unknown" end
  if classID == 7 then
    if subClassID == 9 then return "herbs" end
    if subClassID == 7 then return "ore" end
    if subClassID == 5 then return "cloth" end
    if subClassID == 6 then return "leather" end
    if subClassID == 12 then return "enchanting" end
    if subClassID == 8 then return "cooking" end
    return "tradeother"
  end
  if classID == 3 then return "gems" end
  if classID == 0 then return (subClassID == 5) and "cooking" or "consumables" end
  if classID == 2 or classID == 4 then return "gear" end
  return "other"
end

local classCache = {}
local CLASS_RETRY = 120 -- seconds before an id the client did not know is asked again
local function ClassOf(id)
  local c = classCache[id]
  if c and (c.k ~= "unknown" or time() - c.t < CLASS_RETRY) then return c.k end
  local cls, sub
  pcall(function()
    local api = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if type(api) == "function" then
      local r = { api(id) }
      cls, sub = r[6], r[7]
    end
  end)
  local k = Data.CategoryOf(type(cls) == "number" and cls or nil, sub)
  classCache[id] = { k = k, t = time() }
  return k
end
Data.ItemCategory = ClassOf

local CAT_CHUNK = 400   -- items classified per call, so a window paint never stalls
local CAT_MIN_SAMPLES = 3
local catLast = nil     -- the last finished result, shown (flagged stale) while a rebuild runs

local function median(a)
  table.sort(a)
  local n = #a
  if n == 0 then return nil end
  if n % 2 == 1 then return a[(n + 1) / 2] end
  return (a[n / 2] + a[n / 2 + 1]) / 2
end

local function CatFinish(b)
  local list = {}
  for _, def in ipairs(Data.CATEGORIES) do
    local cat = b.cats[def[1]]
    if cat then
      -- index series: per recorded day the MEDIAN of each item's price relative to its own first
      -- day in the window (x100), over items with at least two recorded days
      local dayList = {}
      for day in pairs(cat.slots) do dayList[#dayList + 1] = day end
      table.sort(dayList)
      local points, series = {}, {}
      for _, day in ipairs(dayList) do
        local arr = cat.slots[day]
        if #arr >= CAT_MIN_SAMPLES then
          local v = median(arr) * 100
          points[#points + 1] = { day = day, low = v, high = v }
          series[#series + 1] = v
        end
      end
      cat.slots = nil
      cat.series = series
      cat.trend = Data.Classify(points, series[#series])
      cat.pct = cat.trend.pct
      cat.spark = {}
      for i = math.max(1, #series - 6), #series do cat.spark[#cat.spark + 1] = series[i] end
      table.sort(cat.items, function(x, y)
        local ax, ay = x.pct and math.abs(x.pct) or -1, y.pct and math.abs(y.pct) or -1
        if ax ~= ay then return ax > ay end
        if x.price ~= y.price then return x.price > y.price end
        return x.id < y.id
      end)
      list[#list + 1] = cat
    end
  end
  b.result = { done = true, progress = 1, total = #b.keys, list = list, unknown = b.unknown }
end

local function CatStep(b, limit)
  local tbl = Data.PriceTable()
  local today = b.today
  local n = 0
  while b.pos <= #b.keys and n < limit do
    local key = b.keys[b.pos]
    b.pos = b.pos + 1
    n = n + 1
    local e = tbl and (tbl[key] or tbl[tostring(key)])
    local id = tonumber(key)
    local m = type(e) == "table" and tonumber(e.m) or nil
    if id and m and m > 0 then
      local k = ClassOf(id)
      if k == "unknown" then b.unknown = b.unknown + 1 end
      local cat = b.cats[k]
      if not cat then
        cat = { key = k, label = CAT_LABEL[k], count = 0, items = {}, slots = {} }
        b.cats[k] = cat
      end
      cat.count = cat.count + 1
      local win = {}
      for _, d in ipairs(EntryDays(e)) do
        if d.day > today - WINDOW_DAYS then win[#win + 1] = d end
      end
      local pct
      if #win >= 2 then
        local prev = 0
        for i = 1, #win - 1 do prev = prev + win[i].low end
        prev = prev / (#win - 1)
        if prev > 0 then pct = (m - prev) / prev * 100 end
        local base = win[1].low
        if base > 0 then
          for i = 1, #win do
            local arr = cat.slots[win[i].day]
            if not arr then arr = {}; cat.slots[win[i].day] = arr end
            arr[#arr + 1] = win[i].low / base
          end
        end
      end
      cat.items[#cat.items + 1] = { id = id, price = m, pct = pct }
    end
  end
end

-- Data.Categories(opts) -> { done =, progress = 0..1, total =, list =, unknown = n, stale = bool }
-- Items are grouped lazily: every call classifies at most CAT_CHUNK more items (opts.chunk
-- changes that, opts.all finishes the job) and the caller asks again until done. While a rebuild
-- runs the previous finished list is returned flagged stale. Each list entry:
--   { key, label, count = priced items, pct = change of the category index (nil without history),
--     trend = Classify of the index series, spark = last 7 index values, items = { {id, price,
--     pct} } sorted by size of move }.
function Data.Categories(opts)
  opts = opts or {}
  local c = Fresh()
  local b = c.catBuild
  if not b then
    local tbl = Data.PriceTable()
    local keys = {}
    if tbl then
      for key, e in pairs(tbl) do
        if type(e) == "table" and tonumber(key) and tonumber(e.m) and tonumber(e.m) > 0 then keys[#keys + 1] = tonumber(key) end
      end
    end
    table.sort(keys)
    b = { keys = keys, pos = 1, today = Data.ScanDay(), cats = {}, unknown = 0 }
    c.catBuild = b
  end
  if not b.result then
    CatStep(b, opts.all and math.huge or (opts.chunk or CAT_CHUNK))
    if b.pos > #b.keys then
      CatFinish(b)
      catLast = b.result
    end
  end
  if b.result then return b.result end
  return { done = false, progress = (b.pos - 1) / math.max(1, #b.keys), total = #b.keys,
           list = catLast and catLast.list or {}, unknown = b.unknown, stale = catLast ~= nil }
end

-- Data.CategoryItems(key, limit) -> the category's items ({id, price, pct}), biggest movers first,
-- from the latest finished (or in-progress stale) result. Empty for an unknown key.
function Data.CategoryItems(key, limit)
  local r = Data.Categories({ chunk = 0 })
  local out = {}
  limit = tonumber(limit) or 300
  for _, cat in ipairs(r.list or {}) do
    if cat.key == key then
      for i = 1, math.min(#cat.items, limit) do
        local it = cat.items[i]
        out[i] = { id = it.id, price = it.price, pct = it.pct }
      end
    end
  end
  return out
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
    c.posts, c.postsT = PostRows(), time()
  end
  local out = {}
  for i = 1, math.min(#c.posts, limit) do
    local r = c.posts[i]
    out[i] = { id = r.id, price = r.price, quantity = r.quantity, time = r.time, state = r.state }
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
