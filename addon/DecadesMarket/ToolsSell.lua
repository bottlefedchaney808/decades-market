-- ToolsSell.lua -- posting advisor and undercut check.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

-- ================================================================ posting advisor
-- Tools.Post(id, opts) -> {
--   ok, reason, reasonKey,
--   id, count, cheapest, market, thinBook, baitBelow (cheapest is bait-priced),
--   options = { { key = "undercut"|"market"|"patient"|"premium", label, price (unit), ahead (units listed at or
--                 under the price), aheadExact, hours, grade ("none"|"low"|"fair"|"good"), eta (text), confidence (text),
--                 netUnit, netTotal (after the 5% cut), deposit (total, returned when it sells), depositExact,
--                 vsVendor (netTotal minus the vendor total, nil without a vendor price), bait } } quickest first,
--   vendor = { unit, total } | nil,
--   recommended = key|"vendor", reason (one line),
--   evidence = { grade, pairs, hours, sold } }
-- opts.count: units to post (default: what is in your bags, else 1).
-- "Quick" is an undercut of the cheapest listing by 1% (at least 1c); the others anchor on the market price
-- (the cheapest 15% of listed quantity), at the market price, +10% and +25%. Time to sell needs sell-through
-- evidence (scans a few hours apart); without it hours is nil and the confidence says "none".
local CONF = { none = "no estimate (needs scans a few hours apart)", low = "low confidence", fair = "fair confidence", good = "good confidence" }

local function Post(id, opts)
  opts = opts or {}
  local book, why = I.Book(id)
  if not book then return I.Fail(why) end
  id = book.id
  local count = math.floor(tonumber(opts.count) or I.Bags()[id] or 1)
  if count < 1 then count = 1 end
  local c = book.cheapest
  local mk = book.market or c
  local baseMk = math.max(mk, c)
  local vendorUnit = ns.Data.VendorSell(id)
  local anchors = {
    { "undercut", "Undercut (quick)", math.max(1, c - math.max(1, math.floor(c * K.UNDERCUT_PCT))) },
    { "market", baseMk <= c and "Match the cheapest" or "Market price", baseMk },
    { "patient", "Patient (+10%)", math.floor(baseMk * K.POST_MARKET_STEPS[1]) },
    { "premium", "Premium (+25%)", math.floor(baseMk * K.POST_MARKET_STEPS[2]) },
  }
  local options, last = {}, 0
  for _, a in ipairs(anchors) do
    local price, guildAt = I.GuildGuard(book, a[3])
    if price > last then
      last = price
      local ahead, exact = I.UnitsAtOrBelow(book, price)
      local hours, grade = I.SellHours(id, price, ahead, count)
      local dep, depExact = I.Deposit(id, count)
      local netUnit = I.Cut(price)
      local opt = { key = a[1], label = a[2], price = price, ahead = ahead, aheadExact = exact, hours = hours,
                    grade = grade or "none", eta = I.Eta(hours), netUnit = netUnit, netTotal = netUnit * count,
                    deposit = dep, depositExact = depExact,
                    bait = (a[1] == "undercut" and c < mk * K.POST_BAIT_RATIO) or nil, guild = guildAt }
      if guildAt then opt.label = opt.label .. ", above a guildmate" end
      opt.confidence = CONF[opt.grade] or CONF.none
      if vendorUnit then opt.vsVendor = opt.netTotal - vendorUnit * count end
      options[#options + 1] = opt
    end
  end
  -- recommendation
  local anyHours = false
  for _, o in ipairs(options) do if o.hours then anyHours = true break end end
  local best, bestScore
  if anyHours then
    for _, o in ipairs(options) do
      local h = o.hours or K.POST_UNKNOWN_HOURS
      local score = o.netTotal / (1 + h / K.POST_HOURS_SCALE)
      if not bestScore or score > bestScore then best, bestScore = o, score end
    end
  else
    -- no sell-through evidence: sit on the market price, or undercut when the book is tight
    best = options[1]
    if c >= mk * 0.9 then
      best = options[1]
    else
      for _, o in ipairs(options) do if o.key == "market" then best = o end end
    end
  end
  local res = { ok = true, id = id, count = count, cheapest = c, market = book.market, options = options,
                thinBook = book.auctions < K.POST_THIN_AUCTIONS, baitBelow = c < mk * K.POST_BAIT_RATIO,
                scanAgeH = book.ageH }
  local sr = ns.Data.SellRate(id)
  res.evidence = sr and { grade = sr.grade, pairs = sr.pairs, hours = sr.hours, sold = sr.sold } or { grade = "none", pairs = 0, hours = 0, sold = 0 }
  if vendorUnit then res.vendor = { unit = vendorUnit, total = vendorUnit * count } end
  -- one-line reason
  local quick = options[1]
  if vendorUnit and vendorUnit * count >= quick.netTotal then
    res.recommended = "vendor"
    res.reason = string.format("Vendor it: a vendor pays %s, more than the quickest auction (%s after the cut).",
      I.Money(vendorUnit * count), I.Money(quick.netTotal))
  else
    res.recommended = best.key
    if anyHours then
      res.reason = string.format("%s at %s: best net for the wait (%s after the cut, %s, %s).", best.label, I.Money(best.price),
        I.Money(best.netTotal), best.eta and ("sells in " .. best.eta) or "no sell-time estimate at this price", best.confidence)
    else
      res.reason = string.format("%s at %s: no sell-through evidence yet, so this follows the book (%s after the cut).%s",
        best.label, I.Money(best.price), I.Money(best.netTotal), res.thinBook and " Thin book: treat the market price with care." or "")
    end
    if res.baitBelow and best.key == "undercut" then res.reason = res.reason .. " The cheapest listing looks like bait." end
  end
  return res
end

function Tools.Post(id, opts)
  opts = opts or {}
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  -- soulbound items cannot be auctioned: no posting advice for an item the player holds only in bound slots
  if I.BoundOnly(id) then return I.Fail("bound") end
  return I.Cached("post:" .. id .. ":" .. tostring(opts.count), Post, id, opts)
end

-- Tools.PostList(opts) -> { ok, reason, rows = { { id, count, key, label, price, netTotal, vendorTotal, gain, eta, grade, reason } } ranked by netTotal,
--   vendorRows = same shape for items a vendor pays more for, skipped (bag items without a scanned book), value,
--   bound (different items skipped because every unit is soulbound) }
-- Soulbound units are never counted: they cannot be posted (ns.Data.ScanBags reports them from isBound).
local function PostList(opts)
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  local qty = I.Bags()
  local rows, vrows, skipped, value = {}, {}, 0, 0
  local any = false
  for id, count in pairs(qty) do
    any = true
    local p = Tools.Post(id, { count = count })
    if p.ok then
      local o
      for _, x in ipairs(p.options) do if x.key == p.recommended then o = x end end
      local row = { id = id, count = count, key = p.recommended, reason = p.reason, vendorTotal = p.vendor and p.vendor.total or nil }
      if p.recommended == "vendor" then
        row.label, row.price, row.netTotal = "Vendor", p.vendor.unit, p.vendor.total
        row.gain = 0
        vrows[#vrows + 1] = row
      else
        row.label, row.price, row.netTotal, row.eta, row.grade = o.label, o.price, o.netTotal, o.eta, o.grade
        row.gain = o.netTotal - (p.vendor and p.vendor.total or 0)
        rows[#rows + 1] = row
        value = value + o.netTotal
      end
    else
      skipped = skipped + 1
    end
  end
  local boundItems = I.BoundOnlyCount()
  if not any then
    if boundItems > 0 then
      local r = I.Fail("bound")
      r.bound = boundItems
      return r
    end
    return I.Fail("nobags")
  end
  table.sort(rows, function(a, b)
    if a.netTotal ~= b.netTotal then return a.netTotal > b.netTotal end
    return a.id < b.id
  end)
  table.sort(vrows, function(a, b) return a.netTotal > b.netTotal end)
  while #rows > K.POST_LIST_MAX do rows[#rows] = nil end
  local r = { ok = true, rows = rows, vendorRows = vrows, skipped = skipped, value = value, bound = boundItems }
  if #rows == 0 and #vrows == 0 then r.note = "None of the items in your bags has a scanned order book." end
  return r
end

function Tools.PostList(opts)
  return I.Cached("postlist", PostList, opts)
end

function Tools.PostLines(r)
  if not r.ok then return { I.NotOk(r) } end
  if r.options then
    local out = { string.format("Post %d x %s (cheapest %s, market %s)", r.count, I.Name(r.id), I.Money(r.cheapest), r.market and I.Money(r.market) or "?") }
    for _, o in ipairs(r.options) do
      out[#out + 1] = string.format("  %s%-18s %s  ahead %d  %s (%s)  net %s%s", o.key == r.recommended and "> " or "  ", o.label, I.Money(o.price), o.ahead,
        o.eta and ("sells ~" .. o.eta) or "no estimate", o.grade, I.Money(o.netTotal), o.vsVendor and ("  vs vendor " .. (o.vsVendor >= 0 and "+" or "") .. I.Money(o.vsVendor)) or "")
    end
    if r.vendor then out[#out + 1] = "  vendor pays " .. I.Money(r.vendor.total) end
    out[#out + 1] = "  " .. r.reason
    return out
  end
  if #r.rows == 0 and #r.vendorRows == 0 then return { r.note } end
  local out = { string.format("Post these (bags): %d items, about %s after the cut", #r.rows, I.Money(r.value)) }
  for i = 1, math.min(8, #r.rows) do
    local x = r.rows[i]
    out[#out + 1] = string.format("  %s x%d  %s at %s -> %s%s", I.Name(x.id), x.count, x.label, I.Money(x.price), I.Money(x.netTotal), x.eta and (" (~" .. x.eta .. ")") or "")
  end
  if #r.vendorRows > 0 then out[#out + 1] = string.format("  %d item(s) are worth more to a vendor", #r.vendorRows) end
  return out
end

I.Slash("post", function(rest)
  local id, tail = I.ParseItem(rest)
  if id then
    local n = tonumber(tail)
    I.Say(Tools.PostLines(Tools.Post(id, { count = n })))
  else
    I.Say(Tools.PostLines(Tools.PostList()))
  end
end, "post [item] - posting prices for an item, or a ranked list for your bags")

-- ================================================================ owned auctions
local function ReadOwnedLive()
  local AH = rawget(_G, "C_AuctionHouse")
  if not (type(AH) == "table" and AH.GetNumOwnedAuctions and AH.GetOwnedAuctionInfo) then return nil end
  local ok, n = pcall(AH.GetNumOwnedAuctions)
  if not ok or type(n) ~= "number" then return nil end
  local full = true
  if AH.HasFullOwnedAuctionResults then
    local ok2, v = pcall(AH.HasFullOwnedAuctionResults)
    full = ok2 and v == true
  end
  if n == 0 and not full then return nil end   -- an unloaded list also reads 0
  local list = {}
  for i = 1, math.min(n, 300) do
    local ok3, info = pcall(AH.GetOwnedAuctionInfo, i)
    if ok3 and type(info) == "table" and type(info.itemKey) == "table" then
      local id, q, amount = tonumber(info.itemKey.itemID), math.max(1, tonumber(info.quantity) or 1), tonumber(info.buyoutAmount)
      if id and id > 0 and info.auctionID then
        local sold = info.status == 1
        list[#list + 1] = { a = info.auctionID, i = id, q = q, u = I.OwnedUnit(amount, q, sold),
                            s = sold and 1 or 0, tl = tonumber(info.timeLeftSeconds) }
      end
    end
  end
  return list
end

-- The unit price of an owned auction. On this client buyoutAmount of an ACTIVE auction is the price of ONE unit
-- (Auctionator 346, Source_ModernAH\Tabs\DataProviders\Cancelling.lua: totalOnSale = price * quantity), and of a
-- SOLD row it is what the sale paid in total (totalPending = price). The owner's saved list agrees: 27 units of a
-- 10c fish read buyoutAmount 10 while active, and 60 for the 6 that sold.
function I.OwnedUnit(amount, quantity, sold)
  amount = tonumber(amount)
  if not amount or amount <= 0 then return nil end
  if sold then return math.floor(amount / math.max(1, tonumber(quantity) or 1)) end
  return amount
end

-- ---------------------------------------------------------------- asking the house for your auctions
-- The client only knows your auctions after C_AuctionHouse.QueryOwnedAuctions has been answered: until then
-- GetNumOwnedAuctions reads 0, no OWNED_AUCTIONS_UPDATED fires after a post, and CancelAuction is refused
-- ("To cancel an owned auction it must have been loaded by QueryOwnedAuctions", Auctionator 346,
-- SearchProvider.lua). The default Auctions tab and Auctionator's Cancelling tab send it; so do we now.
-- One request, never during a scan, never while the house is throttled, a few seconds apart at most.
local ownedQuery = { last = -1000, want = false, tries = 0, timer = false }

local function Clock()
  if type(GetTime) == "function" then return GetTime() end
  return time()
end

local function TryOwnedQuery()
  ownedQuery.timer = false
  if not ownedQuery.want then return end
  local AH = rawget(_G, "C_AuctionHouse")
  if type(AH) ~= "table" or type(AH.QueryOwnedAuctions) ~= "function" or not (I.AuctionHouseOpen and I.AuctionHouseOpen()) then
    ownedQuery.want = false
    return
  end
  local busy = (ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning())
    or (I.ClientPostPending and I.ClientPostPending())
    or (I.BuyBusy and I.BuyBusy())
    or (I.ForeignPending and I.ForeignPending() ~= nil)
  if not busy and type(AH.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(AH.IsThrottledMessageSystemReady)
    busy = ok and not ready
  end
  local wait = K.OWNED_QUERY_GAP - (Clock() - ownedQuery.last)
  if busy or wait > 0 then
    ownedQuery.tries = ownedQuery.tries + 1
    if ownedQuery.tries > K.OWNED_QUERY_TRIES then ownedQuery.want = false; return end
    ownedQuery.timer = true
    ns.After(math.max(1, wait), TryOwnedQuery)
    return
  end
  ownedQuery.want, ownedQuery.last = false, Clock()
  pcall(AH.QueryOwnedAuctions, {})
end

-- I.RequestOwned() -> true when a request is (or already was) on its way. Sends nothing with the house closed.
function I.RequestOwned()
  local AH = rawget(_G, "C_AuctionHouse")
  if type(AH) ~= "table" or type(AH.QueryOwnedAuctions) ~= "function" then return false end
  if not (I.AuctionHouseOpen and I.AuctionHouseOpen()) then return false end
  ownedQuery.want, ownedQuery.tries = true, 0
  if not ownedQuery.timer then TryOwnedQuery() end
  return true
end

-- Tools.RefreshOwned(maxAgeSeconds) -> asks again when the last trusted read is older than that (the My auctions page)
function Tools.RefreshOwned(maxAge)
  local st = I.State()
  local age = st and st.owned and (st.owned.t or 0) > 0 and (time() - st.owned.t) or math.huge
  if age < (tonumber(maxAge) or 30) then return false end
  return I.RequestOwned()
end

ns.RegisterEvent("AUCTION_HOUSE_SHOW", function() ns.After(0.5, I.RequestOwned) end)
ns.RegisterEvent("AUCTION_HOUSE_AUCTION_CREATED", function() ns.After(0.5, I.RequestOwned) end)

-- Auctions a cancel was sent for. The row leaves the lists at once; if the house never confirms it (no
-- AUCTION_CANCELED within a few seconds) it comes back.
local cancelSent, cancelDone = {}, {}
function I.MarkCancelSent(auctionID) cancelSent[auctionID] = Clock() end
-- 2.9.0: true while a cancel was sent and the house has not confirmed it (the Buy panel waits for it)
function I.CancelPending()
  local now = Clock()
  for a, t in pairs(cancelSent) do
    if not cancelDone[a] and now - t < K.CANCEL_PENDING_SECONDS then return true end
  end
  return false
end
local function Cancelled(auctionID)
  if cancelDone[auctionID] then return true end
  local t = cancelSent[auctionID]
  return t ~= nil and (Clock() - t) < K.CANCEL_PENDING_SECONDS
end
ns.RegisterEvent("AUCTION_CANCELED", function(_, auctionID)
  auctionID = tonumber(auctionID)
  if auctionID and auctionID > 0 then
    cancelDone[auctionID] = true
  else
    for a in pairs(cancelSent) do cancelDone[a] = true end
  end
  ns.After(0.5, I.RequestOwned)
end)
-- 2.9.0: the house tells us an auction sold or expired (AUCTION_HOUSE_SHOW_NOTIFICATION, the item's name as the
-- second argument; TSM reads it the same way on this client). One owned-auctions request per burst, NOTICE_GAP
-- apart, and a chat line only when the "auctionNotices" setting is on (/dm notices on; off by default).
local noticeWaiting = false
ns.RegisterEvent("AUCTION_HOUSE_SHOW_NOTIFICATION", function(_, note, arg)
  local E = rawget(_G, "Enum")
  local N = type(E) == "table" and type(E.AuctionHouseNotification) == "table" and E.AuctionHouseNotification or nil
  if not N or note == nil then return end
  local kind = (note == N.AuctionSold and "sold") or (note == N.AuctionExpired and "expired") or (note == N.AuctionOutbid and "outbid") or nil
  if not kind then return end
  if I.PostTrace then I.PostTrace("notice " .. kind, type(arg) == "string" and arg or nil) end
  local st = I.State()
  if st and st.settings and st.settings.auctionNotices and type(arg) == "string" and arg ~= "" then
    local f = rawget(_G, "issecretvalue")
    local secret = type(f) == "function" and select(2, pcall(f, arg)) == true
    if not secret then
      ns.Print((kind == "sold" and "Sold: " or kind == "expired" and "Expired: " or "Outbid: ") .. arg)
    end
  end
  if kind == "outbid" or noticeWaiting then return end
  noticeWaiting = true
  ns.After(K.NOTICE_GAP, function()
    noticeWaiting = false
    I.RequestOwned()
  end)
end)

I.Slash("notices", function(rest)
  local w = string.lower((rest or ""):match("^%s*(%S*)") or "")
  if w == "on" or w == "off" then Tools.Setting("auctionNotices", w == "on") end
  ns.Print("Sold / expired notices in chat: " .. (Tools.Setting("auctionNotices") and "on" or "off") .. ". /dm notices on|off")
end, "notices on|off - a chat line when one of your auctions sells or expires (off by default)")

local function WithoutCancelled(list)
  if next(cancelSent) == nil and next(cancelDone) == nil then return list end
  local out = {}
  for _, a in ipairs(list) do
    if a.s == 1 or not Cancelled(a.a) then out[#out + 1] = a end
  end
  return out
end

-- I.Owned() -> list, source ("live"|"saved"|"ledger"), ageSeconds | nil
function I.Owned()
  local live = ReadOwnedLive()
  local st = I.State()
  if live then
    if st then st.owned = { t = time(), list = live } end
    return WithoutCancelled(live), "live", 0
  end
  if st and st.owned and (st.owned.t or 0) > 0 then
    return WithoutCancelled(st.owned.list), "saved", time() - st.owned.t
  end
  local L = ns.db and ns.db.ledger and ns.db.ledger[I.Realm()]
  if L and type(L.posts) == "table" and next(L.active or {}) ~= nil then
    local list = {}
    for _, p in ipairs(L.posts) do
      if p.state == "active" and p.auctionID and L.active[p.auctionID] then
        list[#list + 1] = { a = p.auctionID, i = p.id, q = p.quantity, u = p.price, s = 0 }
      end
    end
    if #list > 0 then return list, "ledger", nil end
  end
  return nil
end

ns.RegisterEvent("OWNED_AUCTIONS_UPDATED", function()
  ns.After(0.3, function()
    local live = ReadOwnedLive()
    local st = I.State()
    if live and st then
      st.owned = { t = time(), list = live }
      Tools.Invalidate()
      for _, fn in ipairs(I.hooks) do pcall(fn, false, "owned") end
      I.Changed("owned")
    end
  end)
end)

-- ================================================================ undercut check
-- Tools.Undercuts() -> {
--   ok, reason, reasonKey,
--   rows = { { auctionID, id, quantity, unit (your price), cheapest (cheapest price by others), by (copper), byPct,
--              unitsBelow (units listed by others below your price), unitsBelowExact, market, suggest (a price 1% under the cheapest),
--              timeLeft (seconds, if known) } } biggest gap first,
--   all (every active auction: { auctionID, id, quantity, unit, state = "undercut"|"ok"|"nobook"|"sold", timeLeft, market,
--        and for "undercut" the fields above }, undercut ones first),
--   checked (auctions compared), unchecked (no scanned book for the item), ownedSource ("live"|"saved"|"ledger"),
--   ownedAgeSeconds, scanAgeH, note }
-- Your own units in the book are subtracted when the auction was posted before the scan (the ledger knows when).
local function PostTimes()
  local L = ns.db and ns.db.ledger and ns.db.ledger[I.Realm()]
  local map = {}
  if L and type(L.posts) == "table" then
    for _, p in ipairs(L.posts) do if p.auctionID then map[p.auctionID] = p.time end end
  end
  return map
end

local function Undercuts()
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  local list, src, age = I.Owned()
  if not list then return I.Fail("noowned") end
  local times = PostTimes()
  local byItem = {}
  for _, a in ipairs(list) do
    if a.s ~= 1 and a.u then
      local t = byItem[a.i]
      if not t then t = {}; byItem[a.i] = t end
      t[#t + 1] = a
    end
  end
  local rows, checked, unchecked = {}, 0, 0
  local all = {}   -- every active auction with its state, undercut ones first
  for id, mine in pairs(byItem) do
    local book = I.Book(id)
    if not book then
      unchecked = unchecked + #mine
      for _, a in ipairs(mine) do
        all[#all + 1] = { auctionID = a.a, id = id, quantity = a.q, unit = a.u, state = "nobook", timeLeft = a.tl }
      end
    else
      for _, a in ipairs(mine) do
        checked = checked + 1
        -- own units already inside the scanned ladder, by price
        local ownAt = {}
        for _, o in ipairs(mine) do
          local posted = times[o.a]
          if o.u < a.u and not (posted and book.scanned > 0 and posted > book.scanned) then
            ownAt[o.u] = (ownAt[o.u] or 0) + o.q
          end
        end
        local cheapest, below, exact = nil, 0, true
        for _, lv in ipairs(book.levels) do
          if lv.price >= a.u then break end
          local others = lv.qty
          if lv.bucket then exact = false else others = lv.qty - (ownAt[lv.price] or 0) end
          if others > 0 then
            below = below + others
            if not cheapest then cheapest = lv.price end
          end
        end
        if cheapest then
          local by = a.u - cheapest
          local row = { auctionID = a.a, id = id, quantity = a.q, unit = a.u, cheapest = cheapest, by = by,
                        byPct = by / a.u, unitsBelow = below, unitsBelowExact = exact, market = book.market,
                        suggest = math.max(1, cheapest - math.max(1, math.floor(cheapest * K.UNDERCUT_PCT))),
                        timeLeft = a.tl, state = "undercut" }
          rows[#rows + 1] = row
          all[#all + 1] = row
        else
          all[#all + 1] = { auctionID = a.a, id = id, quantity = a.q, unit = a.u, market = book.market, state = "ok", timeLeft = a.tl }
        end
      end
    end
  end
  table.sort(rows, function(x, y)
    if x.byPct ~= y.byPct then return x.byPct > y.byPct end
    return x.auctionID < y.auctionID
  end)
  -- auctions already sold and waiting to be collected are listed last
  for _, a in ipairs(list) do
    if a.s == 1 then all[#all + 1] = { auctionID = a.a, id = a.i, quantity = a.q, unit = a.u, state = "sold", timeLeft = a.tl } end
  end
  local ORDER = { undercut = 1, ok = 2, nobook = 3, sold = 4 }
  table.sort(all, function(x, y)
    if x.state ~= y.state then return ORDER[x.state] < ORDER[y.state] end
    if x.state == "undercut" and x.byPct ~= y.byPct then return x.byPct > y.byPct end
    return (x.auctionID or 0) < (y.auctionID or 0)
  end)
  local r = { ok = true, rows = rows, all = all, checked = checked, unchecked = unchecked, ownedSource = src, ownedAgeSeconds = age, scanAgeH = si.ageH }
  if #rows == 0 then
    r.note = checked == 0 and "None of your active auctions has a scanned book to compare with." or "None of your auctions is undercut."
  end
  return r
end

function Tools.Undercuts()
  return I.Cached("undercuts", Undercuts)
end

function Tools.UndercutLines(r)
  if not r.ok then return { I.NotOk(r) } end
  if #r.rows == 0 then return { r.note } end
  local out = { string.format("Undercut: %d of %d auctions are no longer the cheapest", #r.rows, r.checked) }
  for _, x in ipairs(r.rows) do
    out[#out + 1] = string.format("  %s x%d at %s: cheapest is %s (%s under you, %.1f%%), %d%s units below. Suggest %s", I.Name(x.id), x.quantity,
      I.Money(x.unit), I.Money(x.cheapest), I.Money(x.by), x.byPct * 100, x.unitsBelow, x.unitsBelowExact and "" or "+", I.Money(x.suggest))
  end
  return out
end

-- chat alert: one line per newly undercut auction, not repeated while unchanged
I.hooks[#I.hooks + 1] = function(fresh)
  local st = I.State()
  if not st then return end
  local r = Tools.Undercuts()
  if not r.ok then return end
  local seen = I.Sub(st.undercutSeen, I.Realm())
  local now = {}
  for _, x in ipairs(r.rows) do now[x.auctionID] = x end
  for aid in pairs(seen) do if not now[aid] then seen[aid] = nil end end   -- cleared: re-arm
  local alertsOn = (not ns.db.settings or ns.db.settings.alerts ~= false) and st.settings.undercutAlerts ~= false
  local fresh_ok = fresh and (r.scanAgeH == nil or r.scanAgeH <= K.UNDERCUT_ALERT_MAX_AGE_H)
  local n = 0
  for _, x in ipairs(r.rows) do
    if seen[x.auctionID] ~= x.cheapest then
      if alertsOn and fresh_ok then
        ns.Print(string.format("Undercut: your %s x%d at %s is no longer the cheapest (%s now, %d units below). Suggest %s.",
          I.Name(x.id), x.quantity, I.Money(x.unit), I.Money(x.cheapest), x.unitsBelow, I.Money(x.suggest)))
        n = n + 1
      end
      if fresh_ok or alertsOn == false then seen[x.auctionID] = x.cheapest end
    end
  end
  if n > 0 then I.Changed("undercut") end
end

I.Slash("undercut", function()
  I.Say(Tools.UndercutLines(Tools.Undercuts()))
end, "undercut - which of your auctions are no longer the cheapest")
