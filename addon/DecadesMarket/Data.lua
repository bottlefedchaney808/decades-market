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
-- Evidence a day needs before an item may be a mover (both compared days): at least this many
-- units listed (the day's largest quantity) and, when the day's auction count was recorded
-- (own scans since 2.2.0), at least this many auctions. A single stack or a single seller is
-- not a market; below these floors a 1 copper bait listing or one sale moves the "price" alone.
local MOVER_MIN_QTY = 10
local MOVER_MIN_LISTINGS = 3
-- A day-to-day comparison on the market price needs the market price recorded on BOTH days;
-- a trend needs this many consecutive latest days with one, momentum needs MOM_MIN_DAYS.
local MARKET_RUN_TREND = 3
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
local resolvedOwn = nil
local MERGE_TTL = 300

-- 2.11.0: the guild's pooled prices (Bridge.lua: from the Decades app) join Auctionator's as the "other" side of the
-- auto merge. Per item the more recently seen entry wins, the guild's on a tie; the loser's earlier days are carried
-- in as history (CarryOver). Only the "auto" source uses them.
local guildMix = nil
local function OtherTable(src, ungated)
  local aTbl, aHow, aRealm = AuctionatorTable()
  if src ~= "auto" then return aTbl, aHow, aRealm end
  local g = ns.Bridge and ns.Bridge.GuildTable and ns.Bridge.GuildTable(ungated)
  if not g then return aTbl, aHow, aRealm end
  if not aTbl then return g, "guild", ns.Util.RealmKey() end
  local m = guildMix
  if m and m.g == g and m.a == aTbl and time() - m.t <= MERGE_TTL then return m.tbl, "guild", m.realm end
  local tbl = {}
  for k, v in pairs(aTbl) do tbl[k] = v end
  for k, v in pairs(g) do
    if type(v) == "table" then
      local theirs = aTbl[k]
      if type(theirs) == "table" then
        local gd, ad = Data.LatestDay(v), Data.LatestDay(theirs)
        if gd and ad and ad > gd then v = Data.CarryOver(theirs, v, ad) else v = Data.CarryOver(v, theirs, gd) end
      end
      tbl[k] = v
    end
  end
  guildMix = { g = g, a = aTbl, tbl = tbl, t = time(), realm = ns.Util.RealmKey() }
  return tbl, "guild", guildMix.realm
end

-- a new inbox arrived: rebuild the merges on the next read
function Data.ForgetMerge() resolved, resolvedOwn, guildMix = nil, nil, nil end

-- ungated = true leaves out what Decades' Market price file gave us (2.12.1). That file is the guild's, for the guild
-- (Decades Market Policy): it is shown here in game, but nothing that leaves the game (the /dmdump file, which feeds
-- the public board) may be made from it.
function Data.PriceTable(ungated)
  local src = Data.SourceSetting()
  local own = (src ~= "auctionator") and ns.Store and ns.Store.Items() or nil
  local aTbl, aHow, aRealm
  if src ~= "own" or own then aTbl, aHow, aRealm = OtherTable(src, ungated) end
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
        if od and ad and ad > od then v = theirs
        else v = Data.CarryOver(v, theirs, od) end
      end
      merged[k] = v
    end
    resolved = { own = own, a = aTbl, tbl = merged, t = time(), realm = ns.Util.RealmKey() }
    return merged, "merged", resolved.realm
  end
  if own and aTbl and src == "own" then
    -- "My scans only": only the items we scanned, only OUR prices. Auctionator's earlier days are
    -- still offered as history (a read-only view, every such day marked imported), because a fresh
    -- store has one day and would otherwise show no trend, no movers and no momentum for a week.
    local r = resolvedOwn
    if r and r.own == own and r.a == aTbl and time() - r.t <= MERGE_TTL then
      return r.tbl, "own", r.realm
    end
    local view = {}
    for k, v in pairs(own) do
      local theirs = aTbl[k]
      if type(theirs) == "table" and type(v) == "table" then v = Data.CarryOver(v, theirs, Data.LatestDay(v)) end
      view[k] = v
    end
    resolvedOwn = { own = own, a = aTbl, tbl = view, t = time(), realm = ns.Util.RealmKey() }
    return view, "own", resolvedOwn.realm
  end
  if own then return own, "own", ns.Util.RealmKey() end
  if aTbl and src ~= "own" then return aTbl, aHow, aRealm end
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

-- History carry-over (the "auto" and "own" sources). An entry comes wholly from one source, so the first time
-- our scanner prices an item its history would restart at one day although Auctionator may hold
-- weeks. CarryOver(ours, theirs) returns a READ-ONLY VIEW of our entry in which every day that
-- Auctionator recorded and ours lacks is added (its low/high of the minimum and its quantity),
-- never a day later than `maxDay` (our own latest day; nothing newer than our current price).
-- Our store is never written: view.imp[day] = true marks the imported days. A day our scanner
-- recorded is never replaced. Imported days carry no market price (k) or auction count (c), so
-- they are handled like days recorded before per-day market prices existed. Returns `ours`
-- itself when there is nothing to add.
local function copyTable(t)
  local o = {}
  if type(t) == "table" then for k, v in pairs(t) do o[k] = v end end
  return o
end

function Data.CarryOver(ours, theirs, maxDay)
  if type(ours) ~= "table" or type(theirs) ~= "table" then return ours end
  local add
  for _, name in ipairs({ "h", "l" }) do
    local sub = theirs[name]
    if type(sub) == "table" then
      for k, v in pairs(sub) do
        local d = tonumber(k)
        if d and type(v) == "number" then
          d = math.floor(d)
          if (maxDay == nil or d <= maxDay) and Data.DayValue(ours.h, d) == nil and Data.DayValue(ours.l, d) == nil then
            add = add or {}
            add[d] = true
          end
        end
      end
    end
  end
  if not add then return ours end
  local view = {}
  for k, v in pairs(ours) do view[k] = v end
  view.h, view.l, view.a = copyTable(ours.h), copyTable(ours.l), copyTable(ours.a)
  view.imp = {}
  for d in pairs(add) do
    local hi, lo = Data.DayValue(theirs.h, d), Data.DayValue(theirs.l, d)
    hi = hi or lo
    lo = lo or hi
    if hi and hi > 0 then
      view.h[d] = hi
      if lo and lo < hi then view.l[d] = lo end
      local q = Data.DayValue(theirs.a, d)
      if q then view.a[d] = q end
      view.imp[d] = true
    end
  end
  return view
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

local dayMemo = setmetatable({}, { __mode = "k" })

local function Invalidate()
  cache = { t = 0, items = {} }
  dayMemo = setmetatable({}, { __mode = "k" })
end
local function Fresh()
  local now, day = time(), Data.ScanDay()
  if cache.t == 0 or now - cache.t > HEAVY_TTL or cache.day ~= day then
    cache = { t = now, day = day, items = {} }
    dayMemo = setmetatable({}, { __mode = "k" })
  end
  return cache
end

local function InvalidateAll() resolved = nil; resolvedOwn = nil; Invalidate() end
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
  local hit = dayMemo[e]
  if hit then return hit end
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
          days[#days + 1] = { day = d, low = low, high = high, qty = Data.DayValue(e.a, d),
                              mkt = Data.DayValue(e.k, d), listings = Data.DayValue(e.c, d),
                              imported = (type(e.imp) == "table" and e.imp[d]) and true or nil }
        end
      end
    end
  end
  scan(e.h)
  scan(e.l)
  table.sort(days, function(a, b) return a.day < b.day end)
  dayMemo[e] = days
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
  -- second return: true when the answer is nil only because the item's data has not arrived yet (asked for now)
  local ok, price, loading = pcall(function()
    local getter = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if type(getter) ~= "function" then return nil end
    local r = { getter(id) }
    if r[1] == nil then
      if not sellAsked[id] and C_Item and C_Item.RequestLoadItemDataByID then
        sellAsked[id] = true
        C_Item.RequestLoadItemDataByID(id)
      end
      return nil, true
    end
    local v = r[11]
    if type(v) == "number" and v > 0 then return v end
    return nil
  end)
  if ok and type(price) == "number" then
    sellCache[id] = price
    return price
  end
  return nil, (ok and loading) or nil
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

-- Units a day. Scan sell-through when it measured any, otherwise Decades' price-file figure.
-- { perDay = number|nil, source = "scan"|"decades"|nil, grade = sell-through grade or nil }
function Data.Volume(id)
  local sr = Data.SellRate(id)
  local perDay, source
  if sr and sr.buckets then
    local rate = 0
    for _, b in ipairs(sr.buckets) do
      if b.rate and b.rate > 0 then rate = rate + b.rate end
    end
    if rate > 0 then perDay, source = rate * 24, "scan" end
  end
  if not perDay and ns.Bridge and ns.Bridge.SoldPerDay then
    local sp = ns.Bridge.SoldPerDay(id)
    if sp and sp > 0 then perDay, source = sp, "decades" end
  end
  return { perDay = perDay, source = source, grade = sr and sr.grade or nil }
end

function Data.FormatPerDay(n)
  n = tonumber(n)
  if not n or n <= 0 then return nil end
  if n >= 10 then return string.format("%d/d", math.floor(n + 0.5)) end
  if n >= 1 then return string.format("%.1f/d", n) end
  return string.format("%.2f/d", n)
end

function Data.VolumeText(id)
  local v = Data.Volume(id)
  return Data.FormatPerDay(v.perDay), v
end

-- TimeToSell(id, price) -> hours, grade, info   (hours is nil when the evidence is not enough)
--   hours = max(1, units listed at or below price) / (sum of the rates of the premium
--   buckets up to price's bucket). `price` is measured against the cheapest listing of
--   the latest own scan. info = { queue =, rate =, bucket =, pairs =, hours =, sold =,
--   exact =, reason = "..." when nil }. See Store.lua for the method and its biases.
-- key (2.7.0): a VERSION of the item ("... of the Boar"): its own sell-through and its own listings only.
function Data.TimeToSell(id, price, key)
  local info = {}
  price = tonumber(price)
  local e
  if key ~= nil then
    local v = Data.Version and Data.Version(id, key)
    e = v and v.current and v.entry or nil
  else
    e = Entry(id)
  end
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
  local queue, exact
  if key ~= nil then
    queue, exact = 0, true
    for _, lv in ipairs(levels) do
      if lv.price <= price then queue = queue + lv.qty; if lv.bucket then exact = false end end
    end
  else
    queue, exact = Data.UnitsAtOrBelow(id, price)
  end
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
  -- when the trend is computed on the market price, the change shown beside it is the same number
  local basis = "min"
  local tr = Data.Trend(nid)
  if tr and tr.basis == "market" and tr.pct then changePct, basis = tr.pct, "market" end
  local trend = "flat"
  if changePct then
    if changePct >= 5 then trend = "up" elseif changePct <= -5 then trend = "down" end
  end

  return {
    basis = basis,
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

-- Data.BasisOf(id, minRun) -> { basis = "market" | "min", days =, price =, id =, imported = n }.
-- The numbers a trend, the change strip and momentum are measured on. "market": the item's
-- latest `minRun` or more consecutive recorded days all have a market price recorded by our own
-- scanner (k); the series is those days and the current market price, so one bait listing cannot
-- fake a move. Otherwise "min": every window day's low, as before (this is also all that
-- Auctionator days and days recorded before 2.2.0 can offer). The two kinds of number are never
-- mixed inside one series.
function Data.BasisOf(id, minRun)
  local w = WindowOf(ns.Util.ItemID(id))
  if not w then return nil end
  minRun = minRun or MARKET_RUN_TREND
  local c = Fresh()
  c.basis = c.basis or {}
  local key = w.id * 16 + minRun
  local hit = c.basis[key]
  if hit then return hit end
  local days = w.days
  local run = 0
  for i = #days, 1, -1 do
    if days[i].mkt and days[i].mkt > 0 then run = run + 1 else break end
  end
  local out
  if run >= minRun and run >= 1 and days[#days].day == w.last then
    local d2 = {}
    for i = #days - run + 1, #days do
      local d = days[i]
      d2[#d2 + 1] = { day = d.day, low = d.mkt, high = d.mkt, qty = d.qty, listings = d.listings }
    end
    out = { basis = "market", days = d2, price = days[#days].mkt, id = w.id, imported = 0 }
  else
    local imp = 0
    for i = 1, #days do if days[i].imported then imp = imp + 1 end end
    out = { basis = "min", days = days, price = w.price, id = w.id, imported = imp }
  end
  c.basis[key] = out
  return out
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
  local b = Data.BasisOf(w.id, MARKET_RUN_TREND)
  t = Data.Classify(b.days, b.price)
  t.id = w.id
  t.age = w.last and math.max(0, w.today - w.last) or nil
  t.price = b.price
  t.basis = b.basis
  t.imported = b.imported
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
  local b = Data.BasisOf(nid, MARKET_RUN_TREND)
  local out
  if b and b.basis == "market" then
    -- same basis as the trend word: reference days without a market price give no value
    out = Data.ChangesFor(b.days, latest, b.price)
  else
    out = Data.ChangesFor(EntryDays(e), latest, price)
  end
  out.basis = b and b.basis or "min"
  return out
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

-- ---------------------------------------------------------------- momentum
-- Trend says which way and how far; momentum says whether the move is gaining or losing force.
-- Data.MomentumFor(days) is the pure form (days = { {day=, low=, high=, qty=}, ... } oldest first,
-- one point per RECORDED scan-day, gaps allowed); Data.Momentum(id) feeds it the item's series on
-- the same basis as the trend (market price when our scanner has it, else the minimum).
-- Rules (the README repeats them):
--   * Only the latest contiguous run of recorded days counts: a gap of more than 3 days ends the
--     run. Fewer than 4 days in the run -> state "none" ("Not enough history"), no number.
--   * recent = per-day rate (log change / days) over the last two steps (last 3 days);
--     earlier = the same over everything before that. A rate under 1% a day counts as not moving.
--   * state: neither moving = Quiet; recent not moving but earlier was = Fading; recent moving
--     but earlier not = Building; opposite directions = Reversing; same direction: recent at
--     least 1.25x the earlier rate = Building, at most 0.8x = Fading, else Steady.
--   * streak = consecutive latest steps (each at least 0.5%) in the direction of the latest step.
--   * score, -100..+100 (positive = the price is gaining upward force): 40% speed (recent rate,
--     5% a day = full), 30% acceleration (recent minus earlier, 4% a day = full), 20% streak (5
--     days = full), 10% supply when listed quantity is known on both ends of the recent window
--     (quantity down 25% = full bullish, up 25% = full bearish). Without quantity the other three
--     are rescaled, so the score is on the same scale either way; evidence.hasQty says which.
local MOM_MIN_DAYS = 4
local MOM_MAX_GAP = 3
local MOM_MOVING = 0.01      -- per-day log rate that counts as moving
local MOM_STEP = 0.005       -- per-step change that counts toward a streak
local MOM_FASTER, MOM_SLOWER = 1.25, 0.8
Data.MOMENTUM_MIN_DAYS = MOM_MIN_DAYS

local function clamp1(x) if x > 1 then return 1 elseif x < -1 then return -1 end return x end
local function sgn(x) if x > 0 then return 1 elseif x < 0 then return -1 end return 0 end

function Data.MomentumFor(days)
  local out = { state = "none", word = "Not enough history", score = nil, streak = 0, n = 0, need = MOM_MIN_DAYS,
                evidence = { n = 0, hasQty = false } }
  if type(days) ~= "table" then return out end
  -- positive prices only; then the trailing contiguous run
  local pts = {}
  for i = 1, #days do
    local d = days[i]
    local v = tonumber(d.low) or tonumber(d.high)
    if v and v > 0 and tonumber(d.day) then pts[#pts + 1] = { day = d.day, v = v, qty = tonumber(d.qty) } end
  end
  local first = #pts
  while first > 1 and pts[first].day - pts[first - 1].day <= MOM_MAX_GAP do first = first - 1 end
  local run = {}
  for i = first, #pts do run[#run + 1] = pts[i] end
  local m = #run
  out.n = m
  out.evidence.n = m
  if m < MOM_MIN_DAYS then
    out.reason = string.format("%d recorded scan-day%s in a row; momentum needs %d", m, m == 1 and "" or "s", MOM_MIN_DAYS)
    return out
  end
  local a, b, z = run[1], run[m - 2], run[m]
  local recent = math.log(z.v / b.v) / (z.day - b.day)
  local earlier = math.log(b.v / a.v) / (b.day - a.day)
  local rd = (math.abs(recent) >= MOM_MOVING) and sgn(recent) or 0
  local ed = (math.abs(earlier) >= MOM_MOVING) and sgn(earlier) or 0
  local state
  if rd == 0 and ed == 0 then state = "quiet"
  elseif rd == 0 then state = "fading"
  elseif ed == 0 then state = "building"
  elseif rd ~= ed then state = "reversing"
  else
    local ratio = math.abs(recent) / math.abs(earlier)
    state = (ratio >= MOM_FASTER and "building") or (ratio <= MOM_SLOWER and "fading") or "steady"
  end
  -- streak of the latest steps
  local streak, sdir = 0, 0
  for i = m, 2, -1 do
    local r = math.log(run[i].v / run[i - 1].v)
    local d = (math.abs(r) >= MOM_STEP) and sgn(r) or 0
    if streak == 0 then
      if d == 0 then break end
      sdir, streak = d, 1
    elseif d == sdir then streak = streak + 1
    else break end
  end
  -- supply: quantity over the recent window
  local hasQty, qtyChange = false, nil
  if z.qty and b.qty and z.qty > 0 and b.qty > 0 then
    hasQty = true
    qtyChange = math.log(z.qty / b.qty)
  end
  local spd = clamp1(recent / 0.05)
  local acc = clamp1((recent - earlier) / 0.04)
  local stk = sdir * math.min(streak, 5) / 5
  local sum, wsum = 0.4 * spd + 0.3 * acc + 0.2 * stk, 0.9
  if hasQty then sum = sum + 0.1 * (-clamp1(qtyChange / 0.25)); wsum = 1.0 end
  local score = math.floor(100 * sum / wsum + 0.5)
  if score > 100 then score = 100 elseif score < -100 then score = -100 end
  local dir = (rd ~= 0 and rd) or sdir
  out.state = state
  out.word = ({ building = "Building", steady = "Steady", fading = "Fading", reversing = "Reversing", quiet = "Quiet" })[state]
  out.score = score
  out.streak = streak
  out.dir = (dir > 0 and "up") or (dir < 0 and "down") or "flat"
  out.reason = nil
  out.evidence = { n = m, span = z.day - a.day, hasQty = hasQty,
                   recent = (math.exp(recent) - 1) * 100, earlier = (math.exp(earlier) - 1) * 100,
                   qtyChange = qtyChange and (math.exp(qtyChange) - 1) * 100 or nil }
  return out
end

-- Data.Momentum(id) -> MomentumFor on the item's trend basis; nil when the item has no price.
-- A series whose latest day is more than 3 scan-days old says "none" (stale), not a number.
function Data.Momentum(id)
  local w = WindowOf(ns.Util.ItemID(id))
  if not w then return nil end
  local c = Fresh()
  c.mom = c.mom or {}
  local hit = c.mom[w.id]
  if hit then return hit end
  local b = Data.BasisOf(w.id, MOM_MIN_DAYS)
  local r = Data.MomentumFor(b.days)
  r.id, r.basis = w.id, b.basis
  r.evidence.imported = b.imported   -- how many of the days came from Auctionator (history carry-over)
  local age = w.last and math.max(0, w.today - w.last) or nil
  r.age = age
  if r.state ~= "none" and age and age > MOVER_MAX_AGE then
    r.state, r.word, r.score, r.streak, r.dir = "none", "Not enough history", nil, 0, nil
    r.reason = string.format("last scanned %d days ago", age)
  end
  c.mom[w.id] = r
  return r
end

-- One plain sentence, e.g. "Up 4 scan-days running and speeding up, while listings are thinning."
function Data.MomentumText(m)
  if type(m) ~= "table" or m.state == "none" or not m.state then
    return (type(m) == "table" and m.reason) and ("No momentum yet: " .. m.reason .. ".") or "No momentum yet: not enough history."
  end
  local up = m.dir == "up"
  local dirWord = up and "Up" or (m.dir == "down" and "Down" or "Flat")
  local st = m.streak or 0
  local run = (st >= 2) and string.format("%s %d scan-days running", dirWord, st) or (dirWord .. " over the last scans")
  local t
  if m.state == "quiet" then
    t = string.format("Quiet over the last %d scan-days; nothing is building", m.n or 0)
  elseif m.state == "reversing" then
    t = string.format("%s after turning around; the earlier move has reversed", dirWord)
  elseif m.state == "fading" and m.dir == "flat" then
    t = "Stalled after an earlier move"
  else
    local how = (m.state == "building" and "speeding up") or (m.state == "fading" and "slowing down") or "at a steady pace"
    t = run .. " and " .. how
  end
  local ev = m.evidence
  if ev and ev.hasQty and ev.qtyChange and m.state ~= "quiet" then
    local q = ev.qtyChange
    if q <= -10 then t = t .. (up and ", while listings are thinning" or ", even as listings thin")
    elseif q >= 10 then t = t .. (up and ", into growing supply" or ", while listings pile up") end
  end
  return t .. "."
end

-- Data.MomentumMovers(limit, mode) -> { up =, down = } rows of LocalMovers with .mom attached,
-- for the Movers tab: mode "momentum" sorts gainers by the strongest upward score and losers by
-- the strongest downward score (rows without momentum last, by size); mode "start" keeps only
-- rows whose state is Building and whose direction matches the list: "just starting to move".
function Data.MomentumMovers(limit, mode)
  limit = math.floor(tonumber(limit) or 60)
  local base = Data.LocalMovers(400)
  local function build(list, sign)
    local rows = {}
    for i = 1, #list do
      local r = list[i]
      r.mom = Data.Momentum(r.id)
      r.order = i
      local m = r.mom
      local has = m and m.state ~= "none" and m.score ~= nil
      if mode == "start" then
        if has and m.state == "building" and ((sign > 0 and m.dir == "up") or (sign < 0 and m.dir == "down")) then
          rows[#rows + 1] = r
        end
      else
        rows[#rows + 1] = r
      end
    end
    if mode == "momentum" or mode == "start" then
      table.sort(rows, function(x, y)
        local xs = (x.mom and x.mom.score) and x.mom.score * sign or nil
        local ys = (y.mom and y.mom.score) and y.mom.score * sign or nil
        if xs and ys then
          if xs ~= ys then return xs > ys end
        elseif xs or ys then return xs ~= nil end
        return x.order < y.order
      end)
    end
    local out = {}
    for i = 1, math.min(limit, #rows) do out[i] = rows[i] end
    return out
  end
  return { up = build(base.up, 1), down = build(base.down, -1) }
end

-- ---------------------------------------------------------------- board percentages
-- The pipeline board's mover figure ret_pct is a true percentage change since board.ret_kind =
-- "pct". Older boards (no ret_kind) carried 100*ln(last/prev) under the same name: converted here
-- so both read as a real percentage. Returns nil for a row without a number.
function Data.BoardPct(board, row)
  local v = type(row) == "table" and tonumber(row.ret_pct) or nil
  if not v then return nil end
  if type(board) == "table" and board.ret_kind == "pct" then return v end
  return (math.exp(v / 100) - 1) * 100
end

-- A percentage for display: real percentages below +1000%, a multiple above ("x300"), never a
-- six-digit percent.
function Data.FormatPct(v)
  v = tonumber(v)
  if not v then return "-" end
  if v >= 999.5 then
    local ratio = 1 + v / 100
    if ratio >= 10000 then return ">x9999" end
    return string.format("x%.0f", ratio)
  end
  return string.format("%+.1f%%", v)
end

-- ---------------------------------------------------------------- whole-table pass
-- One walk over the price table produces both LocalMovers and Index.
local function Compute()
  local c = Fresh()
  if c.computed then return c.computed end
  local out = { count = 0, fresh = 0, median = 0, up = {}, down = {}, nUp = 0, nDown = 0, nThin = 0, nHist = 0 }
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
          if d2 then out.nHist = out.nHist + 1 end   -- has an earlier recorded day to compare with
          if d2 and today - d1 <= MOVER_MAX_AGE then
            -- Basis: the market price recorded by our own scanner on BOTH days, else (Auctionator
            -- days, days recorded before 2.2.0) the minimum: the current minimum against the
            -- previous day's low. Never one of each.
            local cur, prev, basis = m, Data.DayValue(e.l, d2) or Data.DayValue(e.h, d2), "min"
            local k1, k2 = Data.DayValue(e.k, d1), Data.DayValue(e.k, d2)
            if k1 and k2 and k1 > 0 and k2 > 0 then cur, prev, basis = k1, k2, "market" end
            if prev and prev >= MOVER_MIN_PRICE and cur >= MOVER_MIN_PRICE then
              -- evidence floor on both days; unknown quantity is no evidence
              local q1, q2 = Data.DayValue(e.a, d1), Data.DayValue(e.a, d2)
              local c1, c2 = Data.DayValue(e.c, d1), Data.DayValue(e.c, d2)
              local ok = q1 and q2 and q1 >= MOVER_MIN_QTY and q2 >= MOVER_MIN_QTY
              if ok and c1 and c1 < MOVER_MIN_LISTINGS then ok = false end
              if ok and c2 and c2 < MOVER_MIN_LISTINGS then ok = false end
              if not ok then
                out.nThin = out.nThin + 1
              else
                local pct = (cur - prev) / prev * 100
                local row = { id = id, price = cur, prev = prev, pct = pct, basis = basis, qty = q1, prevQty = q2 }
                if pct > 0 then
                  out.nUp = out.nUp + 1
                  out.up[#out.up + 1] = row
                elseif pct < 0 then
                  out.nDown = out.nDown + 1
                  out.down[#out.down + 1] = row
                end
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
    r[i] = { id = row.id, price = row.price, prev = row.prev, pct = row.pct,
             basis = row.basis, qty = row.qty, prevQty = row.prevQty }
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
  return { count = c.count, fresh = c.fresh, median = c.median, up = c.nUp, down = c.nDown, thin = c.nThin,
           history = c.nHist }   -- history: items with at least two recorded days (0 = a brand-new store)
end

-- Data.IndexIfWarm() -> Data.Index() when it is already computed and current, else nil. Never computes: for
-- callers on a frame that must stay light (closing the auction house, 2.7.0).
function Data.IndexIfWarm()
  local now = time()
  if cache.t == 0 or now - cache.t > HEAVY_TTL or cache.day ~= Data.ScanDay() or not cache.computed then return nil end
  return Data.Index()
end

-- Data.MoversEmptyText() -> the sentence under an empty movers list, saying WHY it is empty (a brand-new
-- store genuinely has nothing to compare; that is not a fault).
function Data.MoversEmptyText()
  local idx = Data.Index()
  local S = Data.SourceSummary()
  if idx.count == 0 then
    return "No prices from this source yet. Open the auction house and press Scan, or pick another price source in Settings."
  end
  if idx.history == 0 then
    local txt = string.format("Nothing to compare yet: these prices come from %s. A mover is the latest day against an earlier one, so movers appear with your second scan day.",
      S.active.depth == 1 and "one recorded day" or "a single recorded day per item")
    if S.setting == "auctionator" and S.own.days >= 2 then
      txt = txt .. " Your own scans already hold " .. S.own.days .. " days: choose \"My scans + Auctionator\" in Settings."
    elseif S.setting ~= "auctionator" and S.auctionator.items > 0 and S.auctionator.days < 2 then
      txt = txt .. " Auctionator has no earlier day to lend."
    end
    return txt
  end
  return string.format("Nothing moved this way between the two latest scan days. Items with fewer than %d units or %d auctions listed on either day are left out (%s so far).",
    MOVER_MIN_QTY, MOVER_MIN_LISTINGS, Data.CommaN(idx.thin or 0))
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

-- ---------------------------------------------------------------- reset tabs (2.22.1)
-- The Resets page does not use Data.CategoryOf. That grouping is the Pulse map: it files
-- every consumable together, and it files meat with the food. A reset tab is narrower.
--
-- Consumables are the buffs. Class 0 subclasses: 1 potion, 2 elixir, 3 flask, 4 scroll,
-- 5 food and drink. A potion covers a heal and a mana restore as well as a stat buff
-- (Major Healing Potion, Major Mana Potion, Arcane Elixir, Flask of Supreme Power).
-- EXTRA_BUFF is the same kind of use when the client files it somewhere else: weapon
-- oils, sharpening stones, weightstones and poisons (subclass 8, or, for the lesser
-- oils, enchanting), and one cooked food filed as "other".
--
-- Not a consumable: a crafting material, a fishing lure (Shiny Bauble and the other
-- baits), a Sacred Candle or Holy Candle. Those candles are spell reagents. A lure is
-- a consumable the client calls "other".
--
-- Materials are the goods used to craft those consumables (an alchemy or cooking
-- reagent, including one the client did not file as a trade good) and the other real
-- trade goods (class 7, and gems). A buff that is also a reagent stays a consumable.
--
-- Gear is armor and weapons. Not a profession tool: weapon subclass 14 (pick, skinning
-- knife, blacksmith hammer, arclight spanner), subclass 20 (fishing poles), and the
-- tools the client files as a part, a rod or a philosopher's stone.
--
-- Buy, post and cancel do not read this.
local BUFF_SUB = { [1] = true, [2] = true, [3] = true, [4] = true, [5] = true }
local EXTRA_BUFF = {
  [2862] = true, [2863] = true, [2871] = true, [3239] = true, [3240] = true, [3241] = true,
  [3824] = true, [3829] = true, [7964] = true, [7965] = true, [8956] = true,
  [12404] = true, [12643] = true, [18262] = true,
  [20744] = true, [20745] = true, [20746] = true, [20747] = true, [20748] = true, [20749] = true, [20750] = true,
  [23122] = true, [23123] = true, [251525] = true,
  [2892] = true, [2893] = true, [3775] = true, [3776] = true, [5237] = true, [6951] = true, [9186] = true,
  [6947] = true, [6949] = true, [6950] = true, [8926] = true, [8927] = true, [8928] = true,
  [8984] = true, [8985] = true, [10918] = true, [10920] = true, [10921] = true, [10922] = true, [20844] = true,
  [217345] = true, [217346] = true, [217347] = true, [226374] = true, [228980] = true, [232611] = true, [234444] = true,
  [275067] = true, [274947] = true, [277487] = true, [277489] = true, [277486] = true, [277485] = true,
  [277488] = true, [277494] = true, [277495] = true, [277497] = true, [277496] = true, [277498] = true,
  [277500] = true, [277501] = true, [277502] = true,
}
local NOT_BUFF = {
  [6529] = true, [6530] = true, [6532] = true, [6533] = true, [6811] = true,
  [17028] = true, [17029] = true,
}
local TOOL_SUB = { [14] = true, [20] = true }
local TOOL = {
  [2901] = true, [7005] = true, [5956] = true, [6219] = true, [10498] = true,
  [6256] = true, [6365] = true, [6366] = true, [6367] = true, [12225] = true, [19022] = true, [19970] = true,
  [6218] = true, [6339] = true, [11130] = true, [11145] = true, [16207] = true, [9149] = true,
}
local CRAFT_SKILL = { [171] = true, [185] = true } -- alchemy and cooking: they make the buffs
local craftReagent

local function isCraftReagent(id)
  if not craftReagent then
    craftReagent = {}
    local recipes = ns.RecipeCatalog and ns.RecipeCatalog.recipes
    if type(recipes) == "table" then
      for _, rec in pairs(recipes) do
        local regs = type(rec) == "table" and CRAFT_SKILL[rec[1]] and rec[7]
        if type(regs) == "table" then
          for i = 1, #regs, 2 do
            local rid = regs[i]
            if type(rid) == "number" then craftReagent[rid] = true end
          end
        end
      end
    end
  end
  return craftReagent[id] == true
end

-- Data.ResetScope(classID, subClassID, itemID) -> "consumables" | "materials" | "gear" | "other"
-- "other" is shown on All and on no other tab. An unknown class is "other" unless the id
-- itself is a known buff, tool or consumable-craft reagent.
function Data.ResetScope(classID, subClassID, itemID)
  classID, subClassID, itemID = tonumber(classID), tonumber(subClassID), tonumber(itemID)
  if itemID and (NOT_BUFF[itemID] or TOOL[itemID]) then return "other" end
  if classID == 2 and subClassID and TOOL_SUB[subClassID] then return "other" end
  if itemID and EXTRA_BUFF[itemID] then return "consumables" end
  if classID == 0 and subClassID and BUFF_SUB[subClassID] then return "consumables" end
  if classID == 2 or classID == 4 then return "gear" end
  if classID == 7 or classID == 3 then return "materials" end
  if itemID and isCraftReagent(itemID) then return "materials" end
  return "other"
end

Data.HEAT_MIN_SHARE = 0.025   -- smallest share of the heatmap's area a category may have
Data.HEAT_CAP_Q = 0.99        -- an item's weight is capped at this quantile of all item values
local CAT_CHUNK = 400   -- items classified per call, so a window paint never stalls
local CAT_MIN_SAMPLES = 3
local catLast = nil     -- the last finished result, shown (flagged stale) while a rebuild runs
-- A different price source is a different set of items: never show the old source's list as "stale".
ns.On("SETTINGS_CHANGED", function(key) if key == nil or key == "priceSource" then catLast = nil end end)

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
      cat.mom = Data.MomentumFor(points)   -- is the category's move gaining or losing force (nil score = too little history)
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
  -- Heatmap weight = the value listed on the auction house (units x price), with a floor of
  -- HEAT_MIN_SHARE of the total so a small category still gets a tile you can see and click.
  -- One absurd price (a 10-million-gold bait listing, or a stale Auctionator entry) must not own the
  -- map: each item counts at most the HEAT_CAP_Q quantile of all item values (winsorising).
  local all = {}
  for _, cat in ipairs(list) do for i = 1, #cat.items do all[#all + 1] = cat.items[i].value or 0 end end
  local cap
  if #all >= 20 then
    table.sort(all)
    cap = all[math.max(1, math.ceil(#all * Data.HEAT_CAP_Q))]
  end
  local total, nItems = 0, 0
  for _, cat in ipairs(list) do
    cat.rawValue, cat.value = cat.value or 0, 0
    for i = 1, #cat.items do
      local it = cat.items[i]
      it.weight = math.max(1, cap and math.min(it.value or 1, cap) or (it.value or 1))
      cat.value = cat.value + it.weight
    end
    total = total + cat.value
    nItems = nItems + cat.count
  end
  for _, cat in ipairs(list) do
    cat.share = (total > 0) and (cat.value or 0) / total or (nItems > 0 and cat.count / nItems or 0)
    cat.weight = math.max(cat.share, Data.HEAT_MIN_SHARE)
  end
  b.result = { done = true, progress = 1, total = #b.keys, list = list, unknown = b.unknown, value = total, valueCap = cap }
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
      local all = EntryDays(e)
      for _, d in ipairs(all) do
        if d.day > today - WINDOW_DAYS then win[#win + 1] = d end
      end
      -- listed value: the unit price (the market price where our scanner has one: a bait listing cannot
      -- inflate it) times the units listed on the latest recorded day (1 where the quantity is unknown)
      local unit = tonumber(e.mk)
      if not unit or unit <= 0 then unit = m end
      local qty = all[#all] and all[#all].qty
      if not qty or qty < 1 then qty = 1 end
      local value = unit * qty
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
      cat.items[#cat.items + 1] = { id = id, price = m, pct = pct, qty = qty, value = value }
      cat.value = (cat.value or 0) + value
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

-- ---------------------------------------------------------------- filters (2.20.0)
-- The same filters on every category. Gear is the case they were drawn for (level, armor
-- or weapon type, quality); herbs and the rest use the same row.
-- filter = { level = "any"|"1"|"20"|"40"|"60", type = "any"|"class:sub", quality = "any"|"0".."5",
--            demand = "any"|"fast"|"some"|"none", signal = "any"|"buy"|"sell"|"either"|"quiet" }
-- signals = Data.SignalSets(): { buy = { [id] = true }, sell = { [id] = true } }

local faceCache = {}

local function InstantFace(id)
  local face = { classID = nil, sub = nil, typeName = nil }
  pcall(function()
    local api = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if type(api) ~= "function" then return end
    local r = { api(id) }
    if type(r[3]) == "string" and r[3] ~= "" then face.typeName = r[3] end
    if type(r[4]) == "string" and r[4] ~= "" then face.equip = r[4] end
    face.classID = tonumber(r[6])
    face.sub = tonumber(r[7])
  end)
  return face
end

-- Data.ItemFace(id, withStats) -> { classID, sub, typeName, typeKey, equip, ilvl, quality }
-- withStats also reads the cached item (level and quality). An uncached item stays without them
-- and is asked again a moment later; it is not dropped from an "any" filter.
function Data.ItemFace(id, withStats)
  id = tonumber(id)
  if not id then return {} end
  local face = faceCache[id]
  if not face then
    face = InstantFace(id)
    if face.classID and face.sub then face.typeKey = face.classID .. ":" .. face.sub end
    faceCache[id] = face
  end
  if withStats and face.ilvl == nil and face.quality == nil and (not face.asked or time() - face.asked >= 2) then
    face.asked = time()
    pcall(function()
      local api = (C_Item and C_Item.GetItemInfo) or GetItemInfo
      if type(api) ~= "function" then return end
      local r = { api(id) }
      if r[1] == nil then return end
      face.quality = tonumber(r[3])
      face.ilvl = tonumber(r[4])
    end)
  end
  return face
end

function Data.TypeLabel(face)
  if type(face) ~= "table" then return "Type" end
  if type(face.typeName) == "string" and face.typeName ~= "" and face.typeName ~= "Subclass" then return face.typeName end
  if face.classID == 4 then return "Armor" end
  if face.classID == 2 then return "Weapon" end
  return face.typeName or "Type"
end

-- Buy: a sniper row, a shopping line at or under its cap, or a watch "below" that the price has hit.
-- Sell: a watch "above" that the price has hit, or an auction of yours priced above the current price.
function Data.SignalSets()
  local buy, sell = {}, {}
  local function price(id)
    local p = Data.Price(id)
    if p and p > 0 then return p end
    return nil
  end
  local watch = ns.db and ns.db.watch
  if type(watch) == "table" then
    for id, w in pairs(watch) do
      id = tonumber(id)
      if id and type(w) == "table" then
        local p = price(id)
        if p and tonumber(w.below) and p <= w.below then buy[id] = true end
        if p and tonumber(w.above) and p >= w.above then sell[id] = true end
      end
    end
  end
  local lists = ns.db and ns.db.tools and ns.db.tools.lists
  if type(lists) == "table" then
    for _, list in pairs(lists) do
      if type(list) == "table" and type(list.items) == "table" then
        for _, it in ipairs(list.items) do
          local p = price(it.id)
          if p and tonumber(it.max) and p <= it.max and (tonumber(it.qty) or 0) >= 1 then buy[it.id] = true end
        end
      end
    end
  end
  local owned = ns.db and ns.db.tools and ns.db.tools.owned and ns.db.tools.owned.list
  if type(owned) == "table" then
    for _, a in ipairs(owned) do
      local p = price(a.i)
      if a.s ~= 1 and p and tonumber(a.u) and p < a.u then sell[a.i] = true end
    end
  end
  if ns.Tools and ns.Tools.Sniper then
    local ok, r = pcall(ns.Tools.Sniper, { limit = 80 })
    if ok and type(r) == "table" and r.ok then
      for _, row in ipairs(r.rows or {}) do if row.id then buy[row.id] = true end end
    end
  end
  return { buy = buy, sell = sell }
end

local function LevelOk(band, ilvl)
  if band == nil or band == "any" then return true end
  if not ilvl then return false end
  if band == "1" then return ilvl >= 1 and ilvl < 20 end
  if band == "20" then return ilvl >= 20 and ilvl < 40 end
  if band == "40" then return ilvl >= 40 and ilvl < 60 end
  if band == "60" then return ilvl >= 60 end
  return true
end

local function DemandBand(id)
  local sr = Data.SellRate(id)
  local g = sr and sr.grade or "none"
  if g == "good" or g == "fair" then return "fast" end
  if g == "low" then return "some" end
  return "none"
end

-- Data.PassesFilter(it, filter, signals) -> true when the item stays
function Data.PassesFilter(it, filter, signals)
  if type(filter) ~= "table" or type(it) ~= "table" then return true end
  local needStats = (filter.level and filter.level ~= "any") or (filter.quality and filter.quality ~= "any")
  local needType = filter.type and filter.type ~= "any"
  local face = (needStats or needType) and Data.ItemFace(it.id, needStats) or nil
  if not LevelOk(filter.level, face and face.ilvl) then return false end
  if needType and (not face or face.typeKey ~= filter.type) then return false end
  if filter.quality and filter.quality ~= "any" then
    if not face or tostring(face.quality) ~= tostring(filter.quality) then return false end
  end
  if filter.demand and filter.demand ~= "any" and DemandBand(it.id) ~= filter.demand then return false end
  local sig = filter.signal
  if sig and sig ~= "any" then
    local buy = signals and signals.buy and signals.buy[it.id]
    local sell = signals and signals.sell and signals.sell[it.id]
    if sig == "buy" and not buy then return false end
    if sig == "sell" and not sell then return false end
    if sig == "either" and not (buy or sell) then return false end
    if sig == "quiet" and (buy or sell) then return false end
  end
  return true
end

function Data.FilterItems(items, filter, signals)
  local out = {}
  for _, it in ipairs(items or {}) do
    if Data.PassesFilter(it, filter, signals) then
      local copy = { id = it.id, price = it.price, pct = it.pct, qty = it.qty, value = it.value, weight = it.weight }
      if signals then
        copy.buy = signals.buy and signals.buy[it.id] or nil
        copy.sell = signals.sell and signals.sell[it.id] or nil
      end
      out[#out + 1] = copy
    end
  end
  return out
end

-- Data.CategoryItems(key, limit, filter, signals) -> the category's items ({id, price, pct}), biggest movers first,
-- from the latest finished (or in-progress stale) result. Empty for an unknown key.
-- filter and signals (2.20.0) drop items before the limit. Omit them and every item is returned.
function Data.CategoryItems(key, limit, filter, signals)
  local r = Data.Categories({ chunk = 0 })
  local out = {}
  limit = tonumber(limit) or 300
  for _, cat in ipairs(r.list or {}) do
    if cat.key == key then
      for i = 1, #cat.items do
        local it = cat.items[i]
        if Data.PassesFilter(it, filter, signals) then
          local row = { id = it.id, price = it.price, pct = it.pct, qty = it.qty, value = it.value, weight = it.weight }
          if signals then
            row.buy = signals.buy and signals.buy[it.id] or nil
            row.sell = signals.sell and signals.sell[it.id] or nil
          end
          out[#out + 1] = row
          if #out >= limit then break end
        end
      end
    end
  end
  return out
end

-- Data.CategoryHeat(key, maxTiles, filter, signals) -> the category's items as heatmap tiles, largest weight
-- first (the weight is the listed value, capped at the HEAT_CAP_Q quantile so one absurd price cannot own the map): { items = { {id, price, pct, qty, value, weight} }, rest = { count =, value =, pct = median move }
-- or nil, total = listed value of the whole category }. Items past maxTiles are one aggregate tile.
-- Same colour scale as the category tiles; the weight is the item's listed value (at least 1).
function Data.CategoryHeat(key, maxTiles, filter, signals)
  maxTiles = math.floor(tonumber(maxTiles) or 60)
  local r = Data.Categories({ chunk = 0 })
  local out = { items = {}, total = 0, matched = 0, seen = 0 }
  for _, cat in ipairs(r.list or {}) do
    if cat.key == key then
      local sorted = {}
      out.seen = #cat.items
      for i = 1, #cat.items do
        local it = cat.items[i]
        if Data.PassesFilter(it, filter, signals) then sorted[#sorted + 1] = it end
      end
      out.matched = #sorted
      table.sort(sorted, function(x, y)
        if (x.weight or 0) ~= (y.weight or 0) then return (x.weight or 0) > (y.weight or 0) end
        return x.id < y.id
      end)
      local restN, restV, restPcts = 0, 0, {}
      for i = 1, #sorted do
        local it = sorted[i]
        out.total = out.total + (it.weight or 0)
        if i <= maxTiles then
          local row = { id = it.id, price = it.price, pct = it.pct, qty = it.qty, value = it.value,
                        weight = it.weight, capped = (it.weight or 0) < (it.value or 0) }
          if signals then
            row.buy = signals.buy and signals.buy[it.id] or nil
            row.sell = signals.sell and signals.sell[it.id] or nil
          end
          out.items[#out.items + 1] = row
        else
          restN = restN + 1
          restV = restV + (it.weight or 0)
          if it.pct then restPcts[#restPcts + 1] = it.pct end
        end
      end
      if restN > 0 then
        out.rest = { count = restN, value = restV, pct = median(restPcts), weight = math.max(1, restV) }
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------- what each price source holds
-- Data.SourceSummary() -> what the player is choosing between, read off the real tables:
--   { setting = "auto" | "own" | "auctionator",
--     own = { items =, days = distinct recorded scan-days, first =, last = (scan-day numbers), lastScan = epoch,
--             lastItems = items in the latest scan (the scan report's number), lastRows = rows read,
--             inLatest = items the latest scan itself saw (the rest were seen by an earlier scan and kept) },
--     auctionator = { installed =, items =, days =, first =, last =, lastAge = scan-days since its newest day },
--     active = { items = what the window prices now, from = "own"|"auctionator"|"both", ownItems =, aucItems =,
--                depth = most recorded days any item has in what the window sees, imported = items that carry
--                Auctionator days we imported, importedDays = their distinct days } }
-- Cached with the other heavy reads; any invalidation rebuilds it.
local function countKeys(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

local function tableDays(tbl, into)
  local items, first, last = 0, nil, nil
  for _, e in pairs(tbl) do
    if type(e) == "table" and type(e.h) == "table" then
      items = items + 1
      for k in pairs(e.h) do
        local d = tonumber(k)
        if d then
          d = math.floor(d)
          into[d] = true
          if not first or d < first then first = d end
          if not last or d > last then last = d end
        end
      end
    end
  end
  return items, first, last
end

function Data.SourceSummary()
  local c = Fresh()
  if c.sources then return c.sources end
  local out = { setting = Data.SourceSetting(), own = { items = 0, days = 0 },
                auctionator = { installed = Data.AuctionatorInstalled(), items = 0, days = 0 },
                active = { items = 0, ownItems = 0, aucItems = 0, depth = 0, imported = 0, importedDays = 0 } }
  local ownTbl = ns.Store and ns.Store.Items() or nil
  if ownTbl then
    local days = {}
    local items, first, last = tableDays(ownTbl, days)
    local rec = ns.Store.Realm(false)
    local scanInfo = ns.db and ns.db.scan or {}
    local scanned = rec and tonumber(rec.scanned)
    out.own = { items = items, days = countKeys(days), first = first, last = last,
                lastScan = (scanned and scanned > 0 and scanned) or tonumber(scanInfo.lastDone),
                lastItems = tonumber(scanInfo.lastItems), lastRows = tonumber(scanInfo.lastRows) }
    local maxLt = 0
    for _, e in pairs(ownTbl) do
      local lt = type(e) == "table" and tonumber(e.lt) or nil
      if lt and lt > maxLt then maxLt = lt end
    end
    if maxLt > 0 then
      local n = 0
      for _, e in pairs(ownTbl) do if type(e) == "table" and tonumber(e.lt) == maxLt then n = n + 1 end end
      out.own.inLatest = n
    end
  end
  local aTbl = AuctionatorTable()
  if aTbl then
    local days = {}
    local items, first, last = tableDays(aTbl, days)
    out.auctionator = { installed = true, items = items, days = countKeys(days), first = first, last = last,
                        lastAge = last and math.max(0, Data.ScanDay() - last) or nil }
  end
  -- what the window actually prices from right now
  local tbl, how = Data.PriceTable()
  local a = out.active
  if tbl then
    local importedSet = {}
    for key, e in pairs(tbl) do
      if type(e) == "table" and tonumber(e.m) and tonumber(e.m) > 0 then
        a.items = a.items + 1
        local mine = ownTbl and ownTbl[key]
        local fromOwn = false
        if mine ~= nil then
          if how == "own" then fromOwn = true
          elseif how == "merged" then fromOwn = (Data.LatestDay(mine) == Data.LatestDay(e)) end
        end
        if fromOwn then a.ownItems = a.ownItems + 1 else a.aucItems = a.aucItems + 1 end
        local seen, n = {}, 0
        for _, name in ipairs({ "h", "l" }) do
          if type(e[name]) == "table" then
            for k in pairs(e[name]) do
              local d = tonumber(k)
              if d and not seen[d] then seen[d] = true; n = n + 1 end
            end
          end
        end
        if n > a.depth then a.depth = n end
        if type(e.imp) == "table" then
          a.imported = a.imported + 1
          for d in pairs(e.imp) do importedSet[d] = true end
        end
      end
    end
    a.importedDays = countKeys(importedSet)
  end
  a.from = (how == "own" and "own") or (how == "merged" and "both") or (how and "auctionator") or nil
  c.sources = out
  return out
end

-- Plain-text sentences for the Settings tab and the scan report.
local function commaN(n)
  local s = string.format("%d", math.floor((tonumber(n) or 0) + 0.5))
  local k
  repeat s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2") until k == 0
  return s
end
Data.CommaN = commaN

local function plural(n, one, many) return commaN(n) .. " " .. (n == 1 and one or many) end

local function agoText(t)
  t = tonumber(t)
  if not t then return nil end
  local d = math.max(0, time() - t)
  if d < 60 then return "just now" end
  if d < 3600 then return string.format("%dm ago", math.floor(d / 60)) end
  if d < 86400 then return string.format("%dh ago", math.floor(d / 3600)) end
  return string.format("%dd ago", math.floor(d / 86400))
end

-- Data.SourceText() -> { own =, auctionator =, showing =, history = } one plain line each.
function Data.SourceText()
  local S = Data.SourceSummary()
  local o, a, v = S.own, S.auctionator, S.active
  local t = {}
  if o.items > 0 then
    t.own = string.format("My scans: %s, %s%s", plural(o.items, "item", "items"), plural(o.days, "recorded day", "recorded days"),
      o.lastScan and (", last scanned " .. agoText(o.lastScan)) or "")
  else
    t.own = "My scans: nothing yet (open the auction house and press Scan)"
  end
  if a.items > 0 then
    t.auctionator = string.format("Auctionator: %s, %s, newest %s", plural(a.items, "item", "items"), plural(a.days, "recorded day", "recorded days"),
      (a.lastAge == 0 and "today") or (a.lastAge == 1 and "1 day ago") or (a.lastAge and (a.lastAge .. " days ago")) or "of unknown age")
  elseif a.installed then
    t.auctionator = "Auctionator: installed, no prices recorded yet"
  else
    t.auctionator = "Auctionator: not installed"
  end
  local src = S.setting
  if v.items == 0 then
    t.showing = "Showing nothing yet: this source holds no prices."
  elseif src == "auctionator" then
    t.showing = string.format("Showing %s from Auctionator only; your own scans are ignored.", plural(v.items, "item", "items"))
  elseif src == "own" then
    t.showing = string.format("Showing %s from your scans only.", plural(v.items, "item", "items"))
  else
    t.showing = string.format("Showing %s: %s from your scans, %s from Auctionator.", plural(v.items, "item", "items"),
      commaN(v.ownItems), commaN(v.aucItems))
  end
  if v.items > 0 then
    t.history = string.format("History: up to %s per item", plural(v.depth, "day", "days"))
    if v.importedDays > 0 then
      t.history = t.history .. string.format(", the older %s imported from Auctionator", plural(v.importedDays, "day", "days"))
    end
    if v.depth < 2 then
      t.history = t.history .. ". Movers, trends and category colours start with the second scan day."
    elseif v.depth < 4 then
      t.history = t.history .. ". Momentum needs 4 days."
    else
      t.history = t.history .. "."
    end
  end
  return t
end

-- ---------------------------------------------------------------- bags
-- Walk bags 0-4. piles = number of occupied slots per item (what the dump has
-- always called `bags`), qty = real stack quantity. Capped like the 1.4.0 dump.
-- Fourth return: bound[id] = units of the item that sit in soulbound slots (C_Container.GetContainerItemInfo(...).isBound,
-- the same field DecadesGuildOps reads). Bound units cannot be posted; only items with a bound slot appear in it.
function Data.ScanBags(cap)
  cap = cap or BAG_ITEM_CAP
  local piles, qty, count, bound = {}, {}, 0, {}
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
        if count >= cap then return piles, qty, count, bound end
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
          local stack, isBound = 1, false
          pcall(function()
            if C_Container and C_Container.GetContainerItemInfo then
              local info = C_Container.GetContainerItemInfo(bag, slot)
              if type(info) == "table" then
                stack = tonumber(info.stackCount) or 1
                isBound = info.isBound == true
              end
            elseif type(GetContainerItemInfo) == "function" then
              local _, n = GetContainerItemInfo(bag, slot)
              stack = tonumber(n) or 1
            end
          end)
          if stack < 1 then stack = 1 end
          qty[id] = qty[id] + stack
          if isBound then bound[id] = (bound[id] or 0) + stack end
        end
      end
    end
  end
  return piles, qty, count, bound
end

function Data.Bags()
  local _, qty, _, boundQty = Data.ScanBags()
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
                          value = value, best = best, bound = boundQty[id] or 0 }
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
-- Two places can hold a board: the global DecadesMarketBoard (another addon, DecadesGuildOps, used to
-- define it from a file of its own; it can be replaced while the game runs) and the copy this addon
-- carries (BoardData.lua, ns.BundledBoard). Whichever has the later generatedAt wins; on a tie the
-- global. nil when neither exists, which the window says in words (Data.BoardState).
function Data.Board()
  local g, b = _G.DecadesMarketBoard, ns.BundledBoard
  -- 2.11.0: a board delivered by the Decades app (Bridge.lua) competes the same way
  local x = ns.Bridge and ns.Bridge.Board and ns.Bridge.Board()
  if type(x) == "table" then
    local xt = tonumber(x.generatedAt) or 0
    if (type(g) ~= "table" or xt > (tonumber(g.generatedAt) or 0)) and (type(b) ~= "table" or xt > (tonumber(b.generatedAt) or 0)) then return x end
  end
  local gt, bt = type(g) == "table", type(b) == "table"
  if gt and bt then
    if (tonumber(b.generatedAt) or 0) > (tonumber(g.generatedAt) or 0) then return b end
    return g
  end
  if gt then return g end
  if bt then return b end
  return nil
end

-- Data.BoardState() -> { board =, source = "bundled" | "global" | nil, generatedAt =, ageHours = }
-- source says which copy won; nil board means "no pipeline board": the window shows the Pipeline
-- control disabled with the reason and what produces a board.
function Data.BoardState()
  local board = Data.Board()
  if not board then return { board = nil } end
  local when = tonumber(board.generatedAt)
  return { board = board, source = (board == ns.BundledBoard) and "bundled" or ((ns.Bridge and board == ns.Bridge.Board()) and "decades" or "global"), generatedAt = when,
           ageHours = when and math.max(0, (time() - when) / 3600) or nil }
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
    local v = Data.BoardPct(b, r)
    if v then Add(map, r.i, "mover", "Mover " .. Data.FormatPct(v), "good") end
  end
  for _, r in ipairs(ListOf(mv.down)) do
    local v = Data.BoardPct(b, r)
    if v then Add(map, r.i, "mover", "Mover " .. Data.FormatPct(v), "bad") end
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

-- ---------------------------------------------------------------- item versions (2.7.0)
-- Data.Versions(id) -> nil | { current = n listed at the last scan, list = { { key, name, link, min, market,
--   auctions, units, current (listed at the last scan), lt, entry } } } dearest market first. Own scans only
-- (Store.lua: e.vr); Auctionator keeps one price per itemID.
function Data.EntryDays(e) return EntryDays(e) end

function Data.Versions(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local c = Fresh()
  c.versions = c.versions or {}
  local hit = c.versions[id]
  if hit then return hit end
  local own = ns.Store and ns.Store.Items()
  local e = own and own[tostring(id)]
  if type(e) ~= "table" or type(e.vr) ~= "table" then return nil end
  local list, current = {}, 0
  for k, ve in pairs(e.vr) do
    if type(ve) == "table" then
      local lv = ns.Store.Levels(ve)
      -- current = read by the item's latest scan (a scan whose gear links were all missing leaves every
      -- version behind, and none of them is current)
      local cur = e.lt ~= nil and ve.lt == e.lt
      if cur then current = current + 1 end
      list[#list + 1] = { key = k, name = ve.nm, link = ve.lk, min = tonumber(ve.m), market = tonumber(ve.mk) or tonumber(ve.m),
                          auctions = tonumber(ve.n) or 0, units = lv and #lv > 0 and lv[#lv].cum or 0, current = cur,
                          lt = tonumber(ve.lt), entry = ve }
    end
  end
  if #list == 0 then return nil end
  table.sort(list, function(a, b)
    if a.current ~= b.current then return a.current end
    if (a.market or 0) ~= (b.market or 0) then return (a.market or 0) > (b.market or 0) end
    return tostring(a.key) < tostring(b.key)
  end)
  local out = { current = current, list = list }
  c.versions[id] = out
  return out
end

-- Data.Version(id, key) -> one entry of Data.Versions(id).list, or nil
function Data.Version(id, key)
  if key == nil then return nil end
  local v = Data.Versions(id)
  if not v then return nil end
  for _, x in ipairs(v.list) do if x.key == key then return x end end
  return nil
end

-- Data.VersionHistory(id, key, maxDays) -> the version's recorded days, oldest first (like Data.History)
function Data.VersionHistory(id, key, maxDays)
  local x = Data.Version(id, key)
  if not x then return {} end
  local days = EntryDays(x.entry)
  maxDays = tonumber(maxDays) or 14
  local out = {}
  for i = math.max(1, #days - maxDays + 1), #days do out[#out + 1] = days[i] end
  return out
end

-- ---------------------------------------------------------------- search by name (2.7.0)
-- Names come from our own scans (the auction house reports every listed item's name: e.nm, and each version's
-- full name), and from the client's item cache for anything else the price table holds (never requested: asking
-- the server about thousands of items would stall the client). Built on first use, rebuilt after a scan.
local nameIndex = nil
local NAME_TTL = 600

local function BuildNames()
  local list, seen = {}, {}
  local function add(id, name, vkey)
    if type(name) ~= "string" or name == "" then return end
    local k = id .. "\0" .. (vkey or "")
    if seen[k] then return end
    seen[k] = true
    list[#list + 1] = { id = id, key = vkey, name = name, low = string.lower(name) }
  end
  local own = ns.Store and ns.Store.Items()
  if own then
    for key, e in pairs(own) do
      local id = tonumber(key)
      if id and type(e) == "table" then
        add(id, e.nm)
        if type(e.vr) == "table" then
          for vk, ve in pairs(e.vr) do if type(ve) == "table" and vk ~= "" then add(id, ve.nm, vk) end end
        end
      end
    end
  end
  local getter = (C_Item and C_Item.GetItemInfo) or rawget(_G, "GetItemInfo")
  local tbl = Data.PriceTable()
  if tbl and type(getter) == "function" then
    for key in pairs(tbl) do
      local id = tonumber(key)
      if id and not seen[id .. "\0"] then
        local ok, name = pcall(getter, id)
        if ok and type(name) == "table" then name = name.itemName or name.name end
        if ok then add(id, name) end
      end
    end
  end
  return list
end

local function Names()
  if not nameIndex or time() - nameIndex.t > NAME_TTL then nameIndex = { t = time(), list = BuildNames() } end
  return nameIndex.list
end
ns.On("PRICES_CHANGED", function() nameIndex = nil end)

-- Data.FindItems(text, limit) -> { { id, key (version key or nil), name, exact } } best first: exact names, then
-- names starting with the text, then names holding it; shorter names first within each. Plain items before their
-- versions on a tie. plainOnly: leave the versions out (the watchlist and shopping lists track an item across
-- all its versions, so offering "... of the Boar" there would promise something they do not do).
function Data.FindItems(text, limit, plainOnly)
  local q = string.lower((tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")))
  if #q < 2 then return {} end
  limit = limit or 12
  local hits = {}
  for _, n in ipairs(Names()) do
    local rank
    if plainOnly and n.key then rank = nil
    elseif n.low == q then rank = 0
    elseif string.sub(n.low, 1, #q) == q then rank = 1
    elseif string.find(n.low, q, 1, true) then rank = 2 end
    if rank then hits[#hits + 1] = { id = n.id, key = n.key, name = n.name, rank = rank, exact = rank == 0 } end
  end
  table.sort(hits, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if #a.name ~= #b.name then return #a.name < #b.name end
    if (a.key ~= nil) ~= (b.key ~= nil) then return a.key == nil end
    if a.name ~= b.name then return a.name < b.name end
    return a.id < b.id
  end)
  local out = {}
  for i = 1, math.min(limit, #hits) do out[i] = hits[i] end
  return out, #hits
end

-- Data.ResolveItem(text) -> id, versionKey, matches. A link or an ID answers at once (a link of a version also
-- gives its key). A name answers when it is exact or the only match; otherwise id is nil and `matches` holds the
-- candidates (Data.FindItems) for the caller to show.
function Data.ResolveItem(text, plainOnly)
  text = tostring(text or "")
  local id = ns.Util.ItemID(text)
  if id then
    local key = nil
    if string.find(text, "item:", 1, true) then
      local k = ns.Util.VersionKey(text)
      if k and k ~= "" and Data.Version(id, k) then key = k end
    end
    return id, key, nil
  end
  local m = Data.FindItems(text, 12, plainOnly)
  if #m == 1 or (m[1] and m[1].exact and not (m[2] and m[2].exact)) then return m[1].id, m[1].key, m end
  return nil, nil, m
end
