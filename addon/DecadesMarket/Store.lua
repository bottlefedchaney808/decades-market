-- Store.lua -- our own per-realm price store (account-wide SavedVariable
-- DecadesMarketPrices), written by Scan.lua and read through Data.lua.
--
-- Entries use Auctionator's layout so every reader works on them unchanged:
--   m      min buyout seen by the latest scan (copper per unit)
--   h[d]   highest of that day's lows        l[d]  lowest (omitted when equal to h)
--   a[d]   largest total quantity listed that day
--   plus our own extras beside them:
--   n      number of auctions listed at the latest scan
--   mk     "market" price: the unit price at which the cheapest 15% of listed
--          quantity is covered (one bait listing cannot move it)
--   k[d]   (2.2.0) the market price at the LAST scan of day d, c[d] the auction count at
--          that scan. Days recorded before 2.2.0 have neither; readers fall back to the
--          day's minimum for them and never mix the two kinds of number in one comparison.
-- Day keys are numbers here (Auctionator's are strings); every reader accepts both.
-- Key = itemID as a string. Random-suffix gear shares one entry per itemID; since 2.7.0 that entry also carries
--   nm     the item's name as the auction house reported it (for searching by name)
--   vr[k]  one sub-entry per VERSION of the item (k = Util.VersionKey: its bonus IDs), in this same layout
--          (m, h, l, a, k, c, n, mk, ld, lx, lt, sr) plus nm (the version's full name, "Cruelian Ring of the Boar")
--          and lk (an item string of it, for a tooltip with its real stats). Weapons and armour only.
--   vt     when the versions were last read. A version is current when its lt equals the item's lt (it was
--          listed at the item's latest scan).
local ADDON, ns = ...

local Store = {}
ns.Store = Store

local HISTORY_DAYS = 35 -- five weeks, so the weekday pattern can reach a "good" grade from our own scans
Store.HISTORY_DAYS = HISTORY_DAYS

local function root()
  if type(DecadesMarketPrices) ~= "table" then DecadesMarketPrices = {} end
  local r = DecadesMarketPrices
  if type(r.realms) ~= "table" then r.realms = {} end
  r.version = 1
  return r
end

-- The current realm's record, created on demand.
function Store.Realm(create)
  local r = root()
  local key = ns.Util.RealmKey()
  local rec = r.realms[key]
  if not rec and create then
    rec = { items = {}, scanned = 0, auctions = 0 }
    r.realms[key] = rec
  end
  if rec and type(rec.items) ~= "table" then rec.items = {} end
  return rec, key
end

-- The items table, or nil while we hold no data for this realm.
function Store.Items()
  if type(DecadesMarketPrices) ~= "table" then return nil end
  local rec = Store.Realm(false)
  if rec and next(rec.items) ~= nil then return rec.items end
  return nil
end

-- Same bookkeeping as Auctionator's DatabaseMixin:SetPrice, plus pruning.
function Store.SetPrice(items, key, price, available, day, market, listings)
  local e = items[key]
  if not e then
    e = { l = {}, h = {}, a = {}, m = 0 }
    items[key] = e
  end
  e.m = price
  local lowestLow, highestLow = e.l[day], e.h[day]
  if highestLow == nil or price > highestLow then
    e.h[day] = price
    highestLow = price
  end
  if price < highestLow and (lowestLow == nil or price < lowestLow) then
    e.l[day] = price
  end
  if available ~= nil then
    local prev = e.a[day]
    if prev ~= nil then e.a[day] = math.max(prev, available) else e.a[day] = available end
  end
  -- per-day market price and auction count: the latest scan of the day wins
  if tonumber(market) and market > 0 then
    if type(e.k) ~= "table" then e.k = {} end
    e.k[day] = market
    if tonumber(listings) then
      if type(e.c) ~= "table" then e.c = {} end
      e.c[day] = listings
    end
  end
  return e
end

local function pruneEntry(e, cutoff)
  for _, name in ipairs({ "h", "l", "a", "k", "c" }) do
    local sub = e[name]
    if type(sub) == "table" then
      for d in pairs(sub) do
        if (tonumber(d) or 0) <= cutoff then sub[d] = nil end
      end
    end
  end
  if type(e.vr) == "table" then
    for k, ve in pairs(e.vr) do
      if type(ve) ~= "table" or type(ve.h) ~= "table" or not pruneEntry(ve, cutoff) then e.vr[k] = nil end
    end
    if next(e.vr) == nil then e.vr = nil end
  end
  return type(e.h) == "table" and next(e.h) ~= nil
end

-- Store the per-version aggregates of one item's scan (a.V, a.VN, a.VL from Scan.lua) under e.vr.
-- Nothing is stored when every listing is the plain item (one version with the empty key).
-- Returns true when the item was priced per version.
function Store.CommitVersions(e, a, day, readAt, marketOf)
  local V = a.V
  if type(V) ~= "table" then return false end
  local real = false
  for k in pairs(V) do if k ~= "" then real = true break end end
  if not real then return false end
  if type(e.vr) ~= "table" then e.vr = {} end
  for k, va in pairs(V) do
    local old = e.vr[k]
    if old then Store.UpdateSell(old, va, readAt) end
    local mkt = marketOf(va)
    local ve = Store.SetPrice(e.vr, k, va.min, va.qty, day, mkt, va.n)
    ve.n, ve.mk = va.n, mkt
    ve.ld, ve.lx = Store.BuildLadder(va)
    ve.lt = readAt
    if a.VN and a.VN[k] then ve.nm = a.VN[k] end
    if a.VL and a.VL[k] then ve.lk = a.VL[k] end
  end
  e.vt = readAt
  return true
end

-- Drop history past HISTORY_DAYS; forget items with nothing left.
function Store.Prune(today)
  local rec = Store.Realm(false)
  if not rec then return 0 end
  local cutoff = today - HISTORY_DAYS
  local dropped = 0
  for key, e in pairs(rec.items) do
    if type(e) ~= "table" or type(e.h) ~= "table" or not pruneEntry(e, cutoff) then
      rec.items[key] = nil
      dropped = dropped + 1
    end
  end
  return dropped
end

function Store.Info()
  local rec = Store.Realm(false)
  if not rec then return { items = 0, scanned = 0, auctions = 0, bytes = 0 } end
  local n, bytes = 0, 0
  for _, e in pairs(rec.items) do
    n = n + 1
    local entries = 0
    for _, name in ipairs({ "h", "l", "a", "k", "c" }) do
      if type(e[name]) == "table" then for _ in pairs(e[name]) do entries = entries + 1 end end
    end
    bytes = bytes + 130 + entries * 20
    if type(e.ld) == "table" then bytes = bytes + 40 + #e.ld * 8 end
    if type(e.sr) == "table" then bytes = bytes + 150 end
    if type(e.vr) == "table" then for _ in pairs(e.vr) do bytes = bytes + 400 end end
  end
  return { items = n, scanned = tonumber(rec.scanned) or 0, auctions = tonumber(rec.auctions) or 0, bytes = bytes }
end

function Store.Wipe()
  local rec = Store.Realm(false)
  if rec then rec.items = {}; rec.scanned = 0; rec.auctions = 0 end
  ns.Fire("PRICES_CHANGED")
end

-- ---------------------------------------------------------------------------
-- Order-book ladder
--
-- For every item the latest own scan keeps a compact price ladder on the entry:
--   ld  flat array { price1, qty1, band1, price2, qty2, band2, ... } cheapest first
--   lx  how many leading levels are exact (distinct unit prices, up to EXACT = 8);
--       the levels after them are premium buckets over the cheapest price, each
--       labelled by the LOWEST price it holds: up to +10%, +25%, +50%, beyond
--       (units already covered by an exact level are not repeated)
--   lt  epoch second the ladder was read
--   band is the shortest time-left band among the auctions at the level
--       (0 Short <30m, 1 Medium 30m-2h, 2 Long 2-12h, 3 Very long >12h)
-- At most EXACT + 4 = 12 levels, so 36 numbers per item.
--
-- Sell-through (ESTIMATED). Replicate rows carry no auction id, so single auctions
-- cannot be followed. What can be compared is each item's ladder between two scans:
-- units that vanished from a price level either sold, were cancelled, or expired.
-- For a pair of consecutive scans of an item, dt = hours between them:
--   * dt > 12h  : discarded ("far"). Twelve hours is a cap on the gap between two scans:
--                 beyond it too much of the book has turned over to compare. The shortest
--                 auction on this client is 2 hours; the time-left bands below already keep
--                 an expired auction out of the count. dt < 0.1h is discarded too ("near").
--   * a previous level is testable when dt is below the lower bound of its shortest
--     time-left band (0 / 0.5 / 2 / 12 hours): none of its auctions can have expired
--     in dt. Other levels are skipped.
--   * for each premium bucket b (cheapest price of the PREVIOUS scan x 1.02 / 1.10 /
--     1.25 / 1.50 / beyond) with at least half of its units testable, the units that
--     disappeared from the testable levels are scaled up to the whole bucket and added
--     to sold[b]; dt is added to hours[b]; c[b] counts the pair. Units that appear
--     (new listings) are never subtracted, so listing activity makes the rate an
--     UNDER-estimate and cancels make it an OVER-estimate.
--   * older evidence fades: sold and hours are multiplied by 0.95 for every new pair.
-- rate[b] = sold[b] / hours[b] units per hour. Buyers take the cheapest units first,
-- so a unit listed in bucket b waits behind every unit in buckets <= b:
--   TimeToSell(price) = units listed at or below price / (rate[1] + ... + rate[b])
-- ---------------------------------------------------------------------------
local EXACT = 8
local PREMIUM = { 1.02, 1.10, 1.25, 1.50 } -- bucket upper bounds over the cheapest price; 5 = beyond
local BAND_LOWER_HOURS = { [0] = 0, [1] = 0.5, [2] = 2, [3] = 12 }
local MIN_DT, MAX_DT = 0.1, 12
local DECAY = 0.95
Store.EXACT, Store.PREMIUM, Store.NBUCKETS = EXACT, PREMIUM, 5
Store.MIN_DT_HOURS, Store.MAX_DT_HOURS = MIN_DT, MAX_DT

function Store.BucketOf(price, minPrice)
  if not minPrice or minPrice <= 0 then return 1 end
  local r = price / minPrice
  for i = 1, #PREMIUM do if r <= PREMIUM[i] then return i end end
  return 5
end
local BucketOf = Store.BucketOf

-- a = scan aggregate { P, Q, T = sorted distinct levels, tailq, tailmin, tailt, min }
-- returns the flat ladder and the number of exact levels
function Store.BuildLadder(a)
  local P, Q, T = a.P, a.Q, a.T
  local k = #P
  local exact = math.min(EXACT, k)
  local out = {}
  for i = 1, exact do
    out[#out + 1] = P[i]; out[#out + 1] = Q[i]; out[#out + 1] = T[i]
  end
  local bp, bq, bt = {}, {}, {}
  for i = exact + 1, k do
    local b = BucketOf(P[i], a.min)
    if b == 1 then b = 2 end -- 'at market' is covered by the exact levels
    bq[b] = (bq[b] or 0) + Q[i]
    bp[b] = bp[b] or P[i]
    bt[b] = math.min(bt[b] or 3, T[i])
  end
  if (a.tailq or 0) > 0 then
    -- units beyond the kept levels: filed under the bucket of their cheapest price
    local tb = BucketOf(a.tailmin, a.min)
    if tb == 1 then tb = 2 end
    bq[tb] = (bq[tb] or 0) + a.tailq
    if not bp[tb] or a.tailmin < bp[tb] then bp[tb] = a.tailmin end
    bt[tb] = math.min(bt[tb] or 3, a.tailt or 3)
  end
  for b = 2, 5 do
    if bq[b] then
      out[#out + 1] = bp[b]; out[#out + 1] = bq[b]; out[#out + 1] = bt[b]
    end
  end
  return out, exact
end

-- Decode an entry's ladder: ({ {price=, qty=, band=, bucket=bool, cum=}, ... }, exactCount)
function Store.Levels(e)
  local ld = e and e.ld
  if type(ld) ~= "table" then return nil end
  local lx = tonumber(e.lx) or math.floor(#ld / 3)
  local out, cum = {}, 0
  for i = 1, math.floor(#ld / 3) do
    local q = ld[i * 3 - 1]
    cum = cum + q
    out[i] = { price = ld[i * 3 - 2], qty = q, band = ld[i * 3], bucket = (i > lx), cum = cum }
  end
  return out, lx
end

local function newSell() return { n = 0, s = { 0, 0, 0, 0, 0 }, h = { 0, 0, 0, 0, 0 }, c = { 0, 0, 0, 0, 0 } } end

-- Compare the previous ladder on entry `e` with the new scan aggregate `a`.
-- Returns why the pair did or did not count: "used" | "far" | "near" | "noprev" | "expiring"
function Store.UpdateSell(e, a, now)
  if type(e.ld) ~= "table" or not tonumber(e.lt) then return "noprev" end
  local dt = (now - e.lt) / 3600
  if dt > MAX_DT then return "far" end
  if dt < MIN_DT then return "near" end
  local levels, lx = Store.Levels(e)
  if not levels or #levels == 0 then return "noprev" end
  local prevMin = levels[1].price
  local P, Q = a.P, a.Q
  local deepest = P[#P]
  local tail = (a.tailq or 0) > 0

  local tot, valid, sold = { 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0 }
  local exactTop = levels[math.min(lx, #levels)].price
  for _, lv in ipairs(levels) do
    local b = BucketOf(lv.price, prevMin)
    if lv.bucket and b == 1 then b = 2 end
    tot[b] = tot[b] + lv.qty
    local testable = dt < (BAND_LOWER_HOURS[lv.band] or 0)
    if testable then
      local curq
      if not lv.bucket then
        if not (lv.price > deepest and tail) then
          curq = 0
          for j = 1, #P do if P[j] == lv.price then curq = Q[j] break end end
        end
      else
        -- everything in the new scan that falls in this bucket's price range
        local hiKnown = not (tail and (b == 5 or (PREMIUM[b] * prevMin) > deepest))
        if hiKnown then
          curq = 0
          for j = 1, #P do
            if P[j] > exactTop and BucketOf(P[j], prevMin) == b then curq = curq + Q[j] end
          end
        end
      end
      if curq ~= nil then
        valid[b] = valid[b] + lv.qty
        if lv.qty > curq then sold[b] = sold[b] + (lv.qty - curq) end
      end
    end
  end

  local sr = e.sr
  local used = false
  for b = 1, 5 do
    if tot[b] > 0 and valid[b] > 0 and valid[b] * 2 >= tot[b] then
      if not used then
        if type(sr) ~= "table" then sr = newSell(); e.sr = sr end
        for k = 1, 5 do sr.s[k] = sr.s[k] * DECAY; sr.h[k] = sr.h[k] * DECAY end
        used = true
      end
      sr.s[b] = sr.s[b] + sold[b] * tot[b] / valid[b]
      sr.h[b] = sr.h[b] + dt
      sr.c[b] = math.min(999, sr.c[b] + 1)
    end
  end
  if used then
    -- 2.12.4: two decimals. The decay multiply makes a new unique double on every pair, and every distinct number in
    -- the saved file counts against the game's 262143-constants-per-file limit (see Budget.lua).
    for k = 1, 5 do
      sr.s[k] = math.floor(sr.s[k] * 100 + 0.5) / 100
      sr.h[k] = math.floor(sr.h[k] * 100 + 0.5) / 100
    end
    sr.n = math.min(999, sr.n + 1)
    return "used"
  end
  return "expiring"
end

ns.RegisterSlash("storeinfo", function()
  local i = Store.Info()
  ns.Print(string.format("own price store: %d items, ~%d KB saved, last scan %s", i.items, math.floor(i.bytes / 1024),
    i.scanned > 0 and date("%Y-%m-%d %H:%M", i.scanned) or "never"))
  if ns.Scan and ns.Scan.ReportShown then ns.Scan.ReportShown() end
end, "size and age of our own price store")
