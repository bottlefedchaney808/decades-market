-- ToolsLive.lua -- 2.10.0 Live Sniper: the Sniper list kept as close to live as the auction house allows.
--
-- The Sniper list reads the last full scan, and a full scan is allowed once every 15 minutes. Between scans the
-- auction house's BROWSE list is cheap: one request (SendBrowseQuery with an empty search) and a few "more" pages
-- (RequestMoreBrowseResults) hand over every item's cheapest listing (minPrice) and its listed quantity. That is how
-- TradeSkillMaster 4.15.9 snipes on this client (LibTSMApp Sniper: an empty browse query, read again and again), and
-- the owner's post trace shows the game's own frame sending SendBrowseQuery here with an answer in about 0.1s.
-- Browse requests are not searches: they do not spend the 100-a-minute search budget (I.SearchBudget).
--
-- One SWEEP: browse, then judge every result against the same rule the Sniper list uses (I.SnipeValue: market price
-- with the spike cap, the 5% cut, the vendor exit, minimum return), with the Sniper page's own settings. A price
-- under an item's "buy up to" is a CANDIDATE. The browse list does not say how many units are that cheap, so a
-- candidate gets one CONFIRM search (SendSearchQuery, read with the Buy panel's own reader) before it is shown: the
-- row's units, cost and profit are the live listings at or under "buy up to", and the row passes the same minimum
-- profit as the list. A confirmed row is a HIT: it plays a sound and is highlighted for K.LIVE_FLASH seconds.
-- A sweep that read the whole list drops hits whose item is no longer that cheap. Then it rests K.LIVE_REST seconds.
--
-- 2.11.1: a SNIPE, not a reset. Each sweep remembers every item's cheapest browse price (its FLOOR). An item is a
-- candidate only when a listing lands UNDER the floor the last sweep saw (or the item had no listings at all), so a
-- floor that was already cheap before Live looked is the scan Sniper's and Reset's business, not Live's. The first
-- complete sweep only records floors. A candidate is valued against the lower of the market price and that old floor
-- (nobody resells above the cheapest competitor), and the row buys only the listings priced under the old floor:
-- the ones that just hit, never the whole cheap lot.
--
-- Whenever the 15 minute limit allows, it starts a full scan (quietly), so the market prices stay fresh.
--
-- It stands aside for everything else: a scan, a post, a cancel, a purchase, a seller look-up, another addon's or
-- the game frame's request, a busy house, and the Buy panel while it has a line to buy (so a sweep never lands
-- between the player's search and their Buy click). Its own requests are marked live in AHWatch (I.AHAsLive), so
-- the other gates wait for them the way they wait for a foreign request.
--
-- Left out: gear that comes in versions ("... of the Boar"). The browse list's item key does not tell this client's
-- versions apart, and a cheap "of the Monkey" must never be judged on the "of the Boar" price; the scan finds those.
-- Never buys. Never runs with the auction house closed.
--
-- Tools.LiveSet(on) -> { ok } | Fail("nobrowse")     turns it on or off (kept in the setting liveSniper)
-- Tools.LiveState() -> { on, phase, why, whyText, pass, last = { secs, pages, results, complete, g }, scans,
--                        hits (count), confirming (itemID), lastError }
-- Tools.LiveRows()  -> the hits, newest first: Sniper rows plus live = true, found, seen, flashUntil, kind
-- Tools.LiveOptsSource = fn() -> Sniper options (the window sets it so Live judges with the page's settings)
-- /dm live [on|off]
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local floor, min, max = math.floor, math.min, math.max

local function AH() return rawget(_G, "C_AuctionHouse") end
local function Now() return (type(GetTime) == "function" and GetTime()) or time() end
local function Trace(e, a, b) if I.PostTrace then I.PostTrace("live " .. e, a, b) end end
local function Call(fn, ...)
  if I.AHAsLive then return I.AHAsLive(fn, ...) end
  return pcall(fn, ...)
end

local L = {
  on = false, phase = "off", why = nil, extra = nil,
  gen = 0,          -- bumped on start, stop and the house closing: every timer of an older generation does nothing
  armed = false,    -- a Tick is scheduled
  pass = 0, pages = 0, t0 = 0, deadline = 0, passToken = 0,
  last = nil, fails = 0, backoffUntil = 0, lastError = nil, scans = 0,
  hits = {},        -- [itemID] = row
  floor = {},       -- [itemID] = the cheapest browse price the last sweep read (2.11.1)
  floorReady = false, -- a complete sweep has recorded every floor: an item missing from it had no listings
  nohit = {},       -- [itemID] = browse price a confirm search found nothing worth buying at (asked again only when it moves)
  queue = {},       -- candidates waiting for a confirm search: { id, price, gain }
  confirm = nil,    -- the confirm search in flight: { id, key, price, token, deadline }
  confirmsThisPass = 0,
  lastSound = -100,
}

local function Changed() I.Changed("live") end

local function HasAPI()
  local A = AH()
  return type(A) == "table" and type(A.SendBrowseQuery) == "function" and type(A.GetBrowseResults) == "function"
end

local function Opts()
  local src = Tools.LiveOptsSource
  if type(src) == "function" then
    local ok, o = pcall(src)
    if ok and type(o) == "table" then return o end
  end
  return {}
end

-- ---------------------------------------------------------------- why it waits
local WHY = {
  ahclosed = "waiting for the auction house to open",
  scanning = "a full scan is running",
  posting = "a post is going through",
  buying = "a purchase is waiting on the auction house",
  buypanel = "the Buy panel has something to buy",
  cancelling = "a cancel is going through",
  pending = "a seller look-up is waiting",
  foreign = "%s is waiting on the auction house",
  throttled = "the auction house is busy",
  noscan = "needs a full scan first; one starts when the 15 minute limit allows",
  stale = "the last scan is over 12 hours old; a new one starts when the 15 minute limit allows",
  backoff = "the auction house did not answer the last sweep; trying again shortly",
  nobrowse = "this client has no browse request",
}

local function Blocker()
  if not (I.AuctionHouseOpen and I.AuctionHouseOpen()) then return "ahclosed" end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return "scanning" end
  if I.SellBusy and I.SellBusy() then return "posting" end
  if I.BuyBusy and I.BuyBusy() then return "buying" end
  if I.BuyActive and I.BuyActive() then return "buypanel" end
  if I.CancelPending and I.CancelPending() then return "cancelling" end
  local ss = Tools.SellersState and Tools.SellersState()
  if type(ss) == "table" and ss.pending then return "pending" end
  local fp = I.ForeignPending and I.ForeignPending()
  if fp and not fp.live then return "foreign", I.WhoText and I.WhoText(fp.who) or "another request" end
  local A = AH()
  if type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, r = pcall(A.IsThrottledMessageSystemReady)
    if ok and r == false then return "throttled" end
  end
  return nil
end

local function Pause(why, extra)
  if L.phase ~= "paused" or L.why ~= why or L.extra ~= extra then
    L.phase, L.why, L.extra = "paused", why, extra
    Changed()
  end
end

-- ---------------------------------------------------------------- the loop
local Tick

local function Arm(delay)
  if L.armed or not L.on then return end
  L.armed = true
  local gen = L.gen
  ns.After(max(0, delay or 0), function()
    if gen ~= L.gen then return end
    L.armed = false
    if L.on then Tick() end
  end)
end

local function Rest(seconds)
  L.phase, L.why, L.extra = "resting", nil, nil
  L.restUntil = Now() + seconds
  Changed()
  Arm(seconds)
end

local function Fail(why)
  L.fails = L.fails + 1
  L.lastError = why
  L.confirm = nil
  L.passToken = L.passToken + 1   -- whatever answer still arrives belongs to no sweep
  local wait = (L.fails == 1) and 5 or K.LIVE_BACKOFF
  L.backoffUntil = Now() + wait
  Trace("failed", why, string.format("wait %ds", wait))
  Rest(wait)
end

local function Query()
  local E = rawget(_G, "Enum")
  local so = type(E) == "table" and E.AuctionHouseSortOrder or nil
  return { searchString = "", minLevel = 0, maxLevel = 0,
           sorts = { { sortOrder = so and so.Price or 0, reverseSort = false }, { sortOrder = so and so.Name or 1, reverseSort = false } },
           filters = {}, itemClassFilters = {} }
end

-- ---------------------------------------------------------------- judging one sweep
local function CountHits() local n = 0 for _ in pairs(L.hits) do n = n + 1 end return n end

-- 2.11.1: what a listing that landed under oldFloor is worth: resale at the lower of the market price and the old
-- floor, and a buy-up-to price under that floor, so only the new listings are bought
local function LiveValue(v, oldFloor, minRoi)
  local ref = v.ref
  if oldFloor and oldFloor < ref then ref = oldFloor end
  local resale, exit = I.Cut(ref), "ah"
  if v.vendor and v.vendor >= resale then resale, exit = v.vendor, "vendor" end
  local maxBuy = floor(resale / (1 + minRoi))
  if oldFloor then maxBuy = min(maxBuy, oldFloor - 1) end
  return { ref = ref, resale = resale, exit = exit, maxBuy = maxBuy, floorCapped = ref < v.ref }
end

local function Alert()
  if Now() - L.lastSound < 2 then return end
  L.lastSound = Now()
  if type(PlaySound) ~= "function" or type(SOUNDKIT) ~= "table" then return end
  local kit = SOUNDKIT.RAID_WARNING or SOUNDKIT.MAP_PING or SOUNDKIT.AUCTION_WINDOW_OPEN
  if kit then pcall(PlaySound, kit) end
end

local function Judge(list, complete)
  local opts = Opts()
  local minRoi = opts.minRoi or K.SNIPE_MIN_ROI
  local cutRoi = K.AH_CUT / (1 + minRoi)
  local tbl = ns.Data.PriceTable()
  local scanned = I.ScanInfo().scanned
  local seen, present, values, cands = {}, {}, {}, 0
  local ready = L.floorReady
  local q = {}
  for _, r in ipairs(list) do
    local key = type(r) == "table" and r.itemKey or nil
    local id = type(key) == "table" and tonumber(key.itemID) or nil
    local price = tonumber(r and r.minPrice)
    if id and price and price > 0 and (tonumber(key.battlePetSpeciesID) or 0) == 0 then
      present[id] = true
      local prev, h, queued = L.floor[id], L.hits[id], false
      if L.nohit[id] and L.nohit[id] ~= price then L.nohit[id] = nil end
      if h and price <= h.maxBuy then
        -- a hit whose new listings are still there; asked again only when the price or the scan moved
        seen[id] = true
        cands = cands + 1
        if h.browsePrice == price and h.scanned == scanned then
          h.seen = Now()
        else
          q[#q + 1] = { id = id, price = price, gain = h.resaleUnit - price, oldFloor = h.oldFloor }
          queued = true
        end
      elseif ready and (prev == nil or price < prev) and tbl and not L.nohit[id] then
        -- a listing under the floor the last sweep saw: it just hit
        local e = tbl[tostring(id)] or tbl[id]
        local mk = type(e) == "table" and tonumber(e.mk) or nil
        -- the cheap pre-filter the Sniper list uses; a cheapest listing that is ours is never a snipe
        if mk and mk > 0 and price <= mk * cutRoi and not r.containsOwnerItem and not r.containsAccountItem
          and not ns.Data.Versions(id) then
          local v = values[id]
          if v == nil then
            local book = I.Book(id)
            v = book and I.SnipeValue(id, book, nil, minRoi, K.SNIPE_VER_MIN_LISTINGS) or false
            values[id] = v
          end
          local lv = v and LiveValue(v, prev, minRoi)
          if lv and price <= lv.maxBuy and lv.resale - price >= K.SNIPE_MIN_UNIT_PROFIT then
            cands = cands + 1
            q[#q + 1] = { id = id, price = price, gain = lv.resale - price, oldFloor = prev }
            queued = true
          end
        end
      end
      -- a queued item keeps its old floor until its confirm search answers (a candidate left for the next sweep
      -- must still look new to it)
      if not queued then L.floor[id] = price end
    end
  end
  table.sort(q, function(a, b) if a.gain ~= b.gain then return a.gain > b.gain end return a.id < b.id end)
  L.queue = q
  local dropped = 0
  if complete then
    for id in pairs(L.hits) do if not seen[id] then L.hits[id] = nil; dropped = dropped + 1 end end
    for id in pairs(L.nohit) do if not present[id] then L.nohit[id] = nil end end
    for id in pairs(L.floor) do if not present[id] then L.floor[id] = nil end end   -- no listings left
    L.floorReady = true
  end
  return cands, dropped
end

-- a confirm search's answer: the live listings at or under "buy up to", priced by the same rule as the list
local function Confirmed(c, rec)
  local id = c.id
  local opts = Opts()
  local minRoi = opts.minRoi or K.SNIPE_MIN_ROI
  local minProfit = opts.minProfit or K.SNIPE_MIN_PROFIT
  local book = I.Book(id)
  local v = book and I.SnipeValue(id, book, nil, minRoi, K.SNIPE_VER_MIN_LISTINGS)
  L.floor[id] = c.price
  if not v then L.hits[id] = nil; return end
  local lv = LiveValue(v, c.oldFloor, minRoi)
  local units, cost, cheapest = 0, 0, nil
  for _, r in ipairs(rec.rows or {}) do
    if not r.mine then
      cheapest = cheapest or r.p
      if r.p > lv.maxBuy then break end   -- only the listings under the old floor: the ones that just hit
      local take = r.q
      if opts.maxSpend then take = min(take, floor((opts.maxSpend - cost) / r.p)) end
      if take <= 0 then break end
      units, cost = units + take, cost + take * r.p
      if take < r.q then break end
    end
  end
  local profit = units * lv.resale - cost
  if units == 0 or profit < minProfit or profit / units < K.SNIPE_MIN_UNIT_PROFIT then
    L.hits[id] = nil
    L.nohit[id] = c.price
    return
  end
  local old = L.hits[id]
  local row = { id = id, units = units, cost = cost, avgUnit = cost / units, cheapest = cheapest, maxBuy = lv.maxBuy,
                market = book.market, ref = lv.ref, refClamped = v.clamped, exit = lv.exit, resaleUnit = lv.resale,
                oldFloor = c.oldFloor, floorCapped = lv.floorCapped,
                net = units * lv.resale, profit = profit, roi = profit / cost, vendor = v.vendor, days = v.hist.n,
                auctions = book.auctions, bookUnits = book.units, moreMaybe = rec.full == false or nil,
                live = true, kind = rec.kind, browsePrice = c.price, scanned = I.ScanInfo().scanned,
                found = old and old.found or Now(), seen = Now(), flashUntil = old and old.flashUntil or nil }
  if lv.exit == "ah" then
    local atRef = I.UnitsAtOrBelow(book, lv.ref)
    local hours, grade = I.SellHours(id, lv.ref, max(0, atRef - units), units)
    row.sellHours, row.sellGrade, row.sellEta = hours, grade, I.Eta(hours)
    row.slow = hours and hours > K.SNIPE_SLOW_HOURS or false
  end
  L.hits[id] = row
  if not old then
    row.flashUntil = Now() + K.LIVE_FLASH
    Trace("hit", id .. " x" .. units, cost)
    Alert()
    local gen = L.gen
    ns.After(K.LIVE_FLASH + 0.05, function() if gen == L.gen then Changed() end end)
  end
  -- keep the newest K.LIVE_HITS_MAX
  if CountHits() > K.LIVE_HITS_MAX then
    local oldest
    for hid, h in pairs(L.hits) do if not oldest or h.found < L.hits[oldest].found then oldest = hid end end
    if oldest then L.hits[oldest] = nil end
  end
end

-- ---------------------------------------------------------------- requests
local function EndSweep(complete)
  local A = AH()
  local ok, res = pcall(A.GetBrowseResults)
  local list = ok and type(res) == "table" and res or {}
  L.passToken = L.passToken + 1
  local cands, dropped = Judge(list, complete)
  L.last = { secs = Now() - L.t0, pages = L.pages, results = #list, complete = complete, g = Now(), candidates = cands, dropped = dropped }
  L.fails, L.lastError = 0, nil
  if not L.traced then
    L.traced = true
    Trace("first sweep", string.format("%d results, %d pages", #list, L.pages), string.format("%.1fs%s", L.last.secs, complete and "" or " partial"))
  end
  if #L.queue > 0 then
    L.phase, L.why = "resting", nil
    Changed()
    Arm(0.05)
  else
    Rest(K.LIVE_REST)
  end
end

local function More(token)
  if L.passToken ~= token or L.phase ~= "browsing" then return end
  local b = Blocker()
  if b == "throttled" then
    if Now() > L.deadline then return Fail("the auction house did not get ready for the next browse page") end
    ns.After(0.1, function() More(token) end)
    return
  elseif b then
    -- someone else wants the house: judge what was read, and leave the rest for the next sweep
    return EndSweep(false)
  end
  local A = AH()
  if type(A.RequestMoreBrowseResults) ~= "function" then return EndSweep(false) end
  local ok = Call(A.RequestMoreBrowseResults)
  if not ok then return EndSweep(false) end
  L.deadline = Now() + K.LIVE_PAGE_TIMEOUT
end

local function OnBrowse()
  if L.phase ~= "browsing" then return end
  L.pages = L.pages + 1
  L.deadline = Now() + K.LIVE_PAGE_TIMEOUT
  local A = AH()
  local full = true
  if type(A.HasFullBrowseResults) == "function" then
    local ok, f = pcall(A.HasFullBrowseResults)
    full = not ok or f ~= false
  end
  if full then return EndSweep(true) end
  if L.pages >= K.LIVE_MAX_PAGES then return EndSweep(false) end
  local token = L.passToken
  -- the house takes a moment to be ready for the next request after an answer
  ns.After(0.05, function() More(token) end)
end

local function WatchDeadline(token)
  local function check()
    if L.passToken ~= token or (L.phase ~= "browsing" and L.phase ~= "confirming") then return end
    if Now() < L.deadline - 0.05 then ns.After(L.deadline - Now(), check) return end
    if L.phase == "browsing" then
      if L.pages > 0 then return EndSweep(false) end
      return Fail("no answer to the browse request")
    end
    -- a confirm search nobody answered: forget the candidate for this price
    local id = L.confirm and L.confirm.id
    if L.confirm then L.nohit[L.confirm.id] = L.confirm.price; L.floor[L.confirm.id] = L.confirm.price end
    L.confirm = nil
    Trace("confirm timeout", id)
    Rest(K.LIVE_REST)
  end
  ns.After(K.LIVE_PAGE_TIMEOUT, check)
end

local function Browse()
  local A = AH()
  L.pass = L.pass + 1
  L.pages, L.t0 = 0, Now()
  L.confirmsThisPass = 0
  L.passToken = L.passToken + 1
  L.phase, L.why, L.extra = "browsing", nil, nil
  local ok, err = Call(A.SendBrowseQuery, Query())
  if not ok then return Fail("the browse request raised: " .. tostring(err)) end
  L.deadline = Now() + K.LIVE_PAGE_TIMEOUT
  WatchDeadline(L.passToken)
  Changed()
end

local function SendConfirm()
  local A = AH()
  local c = table.remove(L.queue, 1)
  if not c then return false end
  local okK, key = pcall(A.MakeItemKey, c.id)
  if not okK or not key then return false end
  L.confirmsThisPass = L.confirmsThisPass + 1
  L.passToken = L.passToken + 1
  L.confirm = { id = c.id, key = key, price = c.price, oldFloor = c.oldFloor, token = L.passToken }
  L.phase, L.why, L.extra = "confirming", nil, nil
  local ok = Call(A.SendSearchQuery, key, { { sortOrder = 0, reverseSort = false } }, false)
  if not ok then L.confirm = nil; return false end
  L.deadline = Now() + K.LIVE_PAGE_TIMEOUT
  WatchDeadline(L.passToken)
  Changed()
  return true
end

local function OnSearch(id)
  local c = L.confirm
  if not c or L.phase ~= "confirming" or c.id ~= id then return end
  L.confirm = nil
  L.passToken = L.passToken + 1
  local rec = I.ReadSearchResults and I.ReadSearchResults(id, c.key) or { rows = {} }
  Confirmed(c, rec)
  if #L.queue > 0 then
    L.phase = "resting"
    Changed()
    Arm(0.05)
  else
    Rest(K.LIVE_REST)
  end
end

Tick = function()
  if not L.on then return end
  if L.phase == "browsing" or L.phase == "confirming" then return end
  if not HasAPI() then return Pause("nobrowse") end
  local b, extra = Blocker()
  if b then
    Pause(b, extra)
    if b ~= "ahclosed" then Arm(K.LIVE_IDLE_RECHECK) end   -- AUCTION_HOUSE_SHOW wakes it otherwise
    return
  end
  if Now() < L.backoffUntil then Pause("backoff"); return Arm(L.backoffUntil - Now()) end
  -- a full scan whenever the 15 minute limit allows: fresh market prices for every judgement
  -- 2.11.0: not when a guildmate scanned in the last 15 minutes (Bridge.lua) and our own scan is still usable
  local guildFresh = ns.Bridge and ns.Bridge.GuildScanFresh and ns.Bridge.GuildScanFresh()
  if not guildFresh and ns.Scan and ns.Scan.CooldownLeft and ns.Scan.CooldownLeft() <= 0 then
    local ok = ns.Scan.Start(false, { auto = true })
    if ok then
      L.scans = L.scans + 1
      Pause("scanning")
      return Arm(1)
    end
  end
  local si = I.ScanInfo()
  if not si.items then Pause("noscan"); return Arm(1) end
  if si.ageH and si.ageH > K.SNIPE_MAX_SCAN_AGE_H then Pause("stale"); return Arm(1) end
  -- candidates of the last sweep first, within this sweep's share of the search budget; the rest wait for the next
  -- sweep, which finds them again if they are still there
  if #L.queue > 0 then
    if L.confirmsThisPass < K.LIVE_CONFIRMS_PER_PASS and type(AH().SendSearchQuery) == "function" then
      local left = I.SearchBudget and (I.SearchBudget()) or K.SEARCH_MAX
      if left >= K.LIVE_SEARCH_RESERVE and SendConfirm() then return end
    end
    L.queue = {}
    return Rest(K.LIVE_REST)
  end
  if L.restUntil and Now() < L.restUntil - 0.05 then return Arm(L.restUntil - Now()) end
  Browse()
end

-- ---------------------------------------------------------------- events
ns.RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", function() OnBrowse() end)
ns.RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", function() OnBrowse() end)
ns.RegisterEvent("AUCTION_HOUSE_BROWSE_FAILURE", function()
  if L.phase == "browsing" then Fail("the auction house refused the browse request") end
end)
ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", function(_, itemID) OnSearch(tonumber(itemID)) end)
ns.RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", function(_, key)
  OnSearch(type(key) == "table" and tonumber(key.itemID) or tonumber(key))
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW", function()
  if L.on then ns.After(1, function() if L.on then Arm(0) end end) end
end)
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
  if not L.on then return end
  L.gen = L.gen + 1
  L.armed, L.confirm, L.queue = false, nil, {}
  L.passToken = L.passToken + 1
  L.phase, L.why, L.extra = "paused", "ahclosed", nil
  Changed()
end)
if ns.On then
  ns.On("SCAN_STATE", function(phase)
    -- a new scan re-prices everything: each live row is checked again on the next sweep (its scan time moved)
    if L.on and phase ~= "requested" then L.nohit = {}; Arm(0.5) end
  end)
  ns.On("DB_READY", function()
    if Tools.Setting("liveSniper") and HasAPI() then L.on = true; L.phase = "paused"; L.why = "ahclosed" end
  end)
end

-- ---------------------------------------------------------------- public
function Tools.LiveSet(on)
  on = on and true or false
  if on and not HasAPI() then return I.Fail("nobrowse") end
  if Tools.Setting("liveSniper") ~= on then Tools.Setting("liveSniper", on) end
  if on == L.on then return { ok = true, on = on } end
  L.on = on
  L.gen = L.gen + 1
  L.armed, L.confirm, L.queue = false, nil, {}
  L.passToken = L.passToken + 1
  L.backoffUntil, L.fails = 0, 0
  if on then
    L.phase, L.why = "paused", nil
    Arm(0)
  else
    L.phase, L.why, L.extra = "off", nil, nil
    L.hits, L.nohit, L.floor, L.floorReady = {}, {}, {}, false
  end
  Changed()
  return { ok = true, on = on }
end

function Tools.LiveState()
  local text
  if not L.on then text = "off"
  elseif L.phase == "browsing" then text = string.format("reading the auction house (page %d)", L.pages + 1)
  elseif L.phase == "confirming" then text = "checking a cheap listing: " .. I.Name(L.confirm and L.confirm.id or 0)
  elseif L.phase == "resting" then text = "watching"
  elseif L.phase == "paused" then
    text = WHY[L.why or ""] or "waiting"
    if L.why == "foreign" then text = string.format(text, L.extra or "another request") end
  else text = L.phase end
  return { on = L.on, phase = L.phase, why = L.why, whyText = text, pass = L.pass, last = L.last, scans = L.scans,
           hits = CountHits(), confirming = L.confirm and L.confirm.id or nil, lastError = L.lastError,
           sinceLast = L.last and (Now() - L.last.g) or nil }
end

function Tools.LiveRows()
  local out = {}
  for _, h in pairs(L.hits) do out[#out + 1] = h end
  table.sort(out, function(a, b) if a.found ~= b.found then return a.found > b.found end return a.id < b.id end)
  return out
end

-- for the tests
function I.LiveReset()
  L.gen = L.gen + 1
  L.on, L.phase, L.why, L.armed, L.confirm, L.queue = false, "off", nil, false, nil, {}
  L.floor, L.floorReady = {}, false
  L.hits, L.nohit, L.pass, L.scans, L.fails, L.backoffUntil, L.last, L.traced = {}, {}, 0, 0, 0, 0, nil, nil
end

I.Slash("live", function(rest)
  local w = string.lower((rest or ""):match("^%s*(%S*)") or "")
  if w == "on" or w == "off" then
    local r = Tools.LiveSet(w == "on")
    if not r.ok then ns.Print(r.reason) return end
  end
  local s = Tools.LiveState()
  local line = "Live Sniper: " .. s.whyText
  if s.on and s.last then
    line = line .. string.format(". Last sweep: %d items in %d page%s, %.1fs, %.0fs ago%s; %d live row%s",
      s.last.results, s.last.pages, s.last.pages == 1 and "" or "s", s.last.secs, s.sinceLast or 0,
      s.last.complete and "" or " (partial)", s.hits, s.hits == 1 and "" or "s")
  end
  if s.lastError then line = line .. ". Last problem: " .. s.lastError end
  ns.Print(line .. ". /dm live on|off")
end, "live on|off - Live Sniper: reads the auction house again and again while it is open and adds cheap listings to the Sniper page")
