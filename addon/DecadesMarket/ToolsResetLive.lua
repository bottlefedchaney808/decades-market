-- ToolsResetLive.lua -- 2.17.0. After a reset buy and the post that follows, watch that price.
--
-- Live Sniper already sweeps the whole browse list. A second sweep would fight it, so this one searches
-- only the items a reset is defending, one at a time, and waits while Live Sniper is reading the house.
-- It stands aside for a scan, a post, a cancel, a purchase, the Buy panel, a seller look-up and a busy
-- house, the same way Live Sniper does. It never buys, posts or cancels.
--
-- A reset is a Buy panel purchase whose source is "reset" (Only, Up to, or Buy out). The post that
-- follows within six hours, through the Post page's own check, is the price to defend. A cheaper listing
-- that is not yours is said once, until that price changes.
--
-- Tools.ResetLiveSet(on) -> { ok, on } | Fail("noapi")
-- Tools.ResetLiveState() -> { on, phase, why, whyText, posts, armed }
-- Tools.ResetLiveNoteBuy(id) / ResetLiveNotePost(id, unit, qty) / ResetLiveConsider(id, rows)
-- /dm resetlive [on|off]
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local ARM_SECONDS = 6 * 3600
local GAP = 2.5
local PAGE_TIMEOUT = 8

local function AH() return rawget(_G, "C_AuctionHouse") end
local function Now() return (type(GetTime) == "function" and GetTime()) or time() end

local R = {
  on = false, phase = "off", why = nil, extra = nil,
  gen = 0, armed = false, cursor = 0, checking = nil, token = 0, lastSound = -100,
}

local function Changed() I.Changed("reset") end

local function HasAPI()
  local A = AH()
  return type(A) == "table" and type(A.SendSearchQuery) == "function" and type(A.MakeItemKey) == "function"
end

local function Bag(name)
  local st = I.State()
  if not st then return nil end
  if type(st[name]) ~= "table" then st[name] = {} end
  return I.Sub(st[name], I.Realm())
end

local function Count(t)
  local n = 0
  if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end
  return n
end

-- a reset buy only waits six hours for the re-list; older ones are dropped
local function FreshArmed(armed)
  if type(armed) ~= "table" then return 0 end
  local n, now = 0, time()
  for id, when in pairs(armed) do
    if tonumber(when) and now - when <= ARM_SECONDS then n = n + 1 else armed[id] = nil end
  end
  return n
end

local function Ids(t)
  local out = {}
  if type(t) == "table" then for id in pairs(t) do out[#out + 1] = id end end
  table.sort(out)
  return out
end

-- a reset buy finished: the next post of this item, within six hours, is the one to defend
function Tools.ResetLiveNoteBuy(id)
  id = ns.Util.ItemID(id)
  local armed = Bag("resetArmed")
  if not id or not armed then return false end
  armed[id] = time()
  Changed()
  return true
end

-- the Post page logged a post (or the house created it). Only a recent reset buy, or a post we
-- already defend, is recorded. The posted unit price is the floor.
function Tools.ResetLiveNotePost(id, unit, qty)
  id = ns.Util.ItemID(id)
  unit = math.floor(tonumber(unit) or 0)
  local armed, posts = Bag("resetArmed"), Bag("resetPosts")
  if not id or unit < 1 or not armed or not posts then return false end
  local when = tonumber(armed[id])
  local fresh = when and (time() - when) <= ARM_SECONDS
  if not fresh and not posts[id] then return false end
  local prev = posts[id]
  posts[id] = {
    unit = unit,
    qty = math.max(1, math.floor(tonumber(qty) or 1)),
    at = time(),
    seen = prev and prev.unit == unit and prev.seen or nil,
  }
  armed[id] = nil
  Changed()
  return true
end

local function Alert()
  if Now() - R.lastSound < 2 then return end
  R.lastSound = Now()
  if type(PlaySound) ~= "function" or type(SOUNDKIT) ~= "table" then return end
  local kit = SOUNDKIT.RAID_WARNING or SOUNDKIT.MAP_PING or SOUNDKIT.AUCTION_WINDOW_OPEN
  if kit then pcall(PlaySound, kit) end
end

-- rows are the Buy panel's search rows: { p, q, mine }. Returns true when a new undercut was said.
function Tools.ResetLiveConsider(id, rows)
  if not R.on then return false end
  id = ns.Util.ItemID(id)
  local posts = Bag("resetPosts")
  local post = id and posts and posts[id]
  if not post or not post.unit then return false end
  local cheapest
  for _, row in ipairs(type(rows) == "table" and rows or {}) do
    local price = tonumber(row.p or row.price)
    if not row.mine and price and price > 0 and (not cheapest or price < cheapest) then cheapest = price end
  end
  if not cheapest or cheapest >= post.unit then
    if post.seen then post.seen = nil; Changed() end
    return false
  end
  if post.seen == cheapest then return false end
  post.seen = cheapest
  ns.Print(string.format("Reset undercut: your %s at %s is no longer the cheapest. %s is listed now.",
    I.Name(id), I.Money(post.unit), I.Money(cheapest)))
  Alert()
  Changed()
  return true
end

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
  sniper = "Live Sniper is reading the auction house",
  budget = "leaving searches for the Buy panel",
  none = "watching; no reset has been posted yet",
  waiting = "a reset was bought; post it and this watches that price",
  noapi = "this client cannot search the auction house",
}

local function Blocker()
  if not (I.AuctionHouseOpen and I.AuctionHouseOpen()) then return "ahclosed" end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return "scanning" end
  if I.SellBusy and I.SellBusy() then return "posting" end
  if I.BuyBusy and I.BuyBusy() then return "buying" end
  if I.BuyActive and I.BuyActive() then return "buypanel" end
  if I.CancelPending and I.CancelPending() then return "cancelling" end
  local live = Tools.LiveState and Tools.LiveState()
  if type(live) == "table" and live.on and (live.phase == "browsing" or live.phase == "confirming") then return "sniper" end
  local ss = Tools.SellersState and Tools.SellersState()
  if type(ss) == "table" and ss.pending then return "pending" end
  local fp = I.ForeignPending and I.ForeignPending()
  if fp and not fp.live then return "foreign", I.WhoText and I.WhoText(fp.who) or "another request" end
  local A = AH()
  if A and type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok and ready == false then return "throttled" end
  end
  return nil
end

local function Pause(why, extra)
  if R.phase ~= "paused" or R.why ~= why or R.extra ~= extra then
    R.phase, R.why, R.extra = "paused", why, extra
    Changed()
  end
end

local Tick

local function Arm(delay)
  if R.armed or not R.on then return end
  R.armed = true
  local gen = R.gen
  ns.After(math.max(0, delay or 0), function()
    if gen ~= R.gen then return end
    R.armed = false
    if R.on then Tick() end
  end)
end

local function Finish(id, rows)
  R.checking = nil
  R.token = R.token + 1
  Tools.ResetLiveConsider(id, rows)
  R.phase, R.why, R.extra = "resting", nil, nil
  Changed()
  Arm(GAP)
end

local function SendOne(id)
  local A = AH()
  local left = I.SearchBudget and I.SearchBudget() or K.SEARCH_MAX
  if left < K.LIVE_SEARCH_RESERVE then return false, "budget" end
  local okK, key = pcall(A.MakeItemKey, id)
  if not okK or not key then return false, "noapi" end
  R.token = R.token + 1
  local tok = R.token
  R.checking = { id = id, key = key, token = tok }
  R.phase, R.why, R.extra = "checking", nil, nil
  Changed()
  local function Call(fn, ...)
    if I.AHAsLive then return I.AHAsLive(fn, ...) end
    return pcall(fn, ...)
  end
  local ok = Call(A.SendSearchQuery, key, { { sortOrder = 0, reverseSort = false } }, false)
  if not ok then R.checking = nil; return false, "noapi" end
  local gen = R.gen
  ns.After(PAGE_TIMEOUT, function()
    if R.gen ~= gen or not R.checking or R.checking.token ~= tok then return end
    local rec = I.ReadSearchResults and I.ReadSearchResults(id, key) or { rows = {} }
    Finish(id, rec.rows)
  end)
  return true
end

local function OnSearch(id)
  local c = R.checking
  if not c or R.phase ~= "checking" or c.id ~= id then return end
  local rec = I.ReadSearchResults and I.ReadSearchResults(id, c.key) or { rows = {} }
  Finish(id, rec.rows)
end

Tick = function()
  if not R.on then return end
  if R.phase == "checking" then return end
  if not HasAPI() then return Pause("noapi") end
  local why, extra = Blocker()
  if why then
    Pause(why, extra)
    if why ~= "ahclosed" then Arm(1) end
    return
  end
  local posts = Bag("resetPosts") or {}
  local ids = Ids(posts)
  if #ids == 0 then
    local armed = Bag("resetArmed")
    Pause(FreshArmed(armed) > 0 and "waiting" or "none")
    Arm(GAP)
    return
  end
  R.cursor = (R.cursor % #ids) + 1
  local ok, fail = SendOne(ids[R.cursor])
  if not ok then
    Pause(fail or "noapi")
    Arm(GAP)
  end
end

ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", function(_, itemID) OnSearch(tonumber(itemID)) end)
ns.RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", function(_, key)
  OnSearch(type(key) == "table" and tonumber(key.itemID) or tonumber(key))
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW", function()
  if R.on then ns.After(1, function() if R.on then Arm(0) end end) end
end)
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
  if not R.on then return end
  R.gen = R.gen + 1
  R.armed, R.checking = false, nil
  R.token = R.token + 1
  R.phase, R.why, R.extra = "paused", "ahclosed", nil
  Changed()
end)
if ns.On then
  ns.On("DB_READY", function()
    if Tools.Setting("liveReset") and HasAPI() then R.on = true; R.phase = "paused"; R.why = "ahclosed" end
  end)
end

function Tools.ResetLiveSet(on)
  on = on and true or false
  if on and not HasAPI() then return I.Fail("noapi") end
  if Tools.Setting("liveReset") ~= on then Tools.Setting("liveReset", on) end
  if on == R.on then return { ok = true, on = on } end
  R.on = on
  R.gen = R.gen + 1
  R.armed, R.checking = false, nil
  R.token = R.token + 1
  if on then
    R.phase, R.why = "paused", nil
    Arm(0)
  else
    R.phase, R.why, R.extra = "off", nil, nil
  end
  Changed()
  return { ok = true, on = on }
end

function Tools.ResetLiveState()
  local posts = Bag("resetPosts")
  local armed = Bag("resetArmed")
  local text
  if not R.on then text = "off"
  elseif R.phase == "checking" then text = "checking " .. I.Name(R.checking and R.checking.id or 0)
  elseif R.phase == "resting" then text = "watching " .. Count(posts) .. " reset" .. (Count(posts) == 1 and "" or "s")
  elseif R.phase == "paused" then
    text = WHY[R.why or ""] or "waiting"
    if R.why == "foreign" then text = string.format(text, R.extra or "another request") end
  else text = R.phase end
  return { on = R.on, phase = R.phase, why = R.why, whyText = text, posts = Count(posts), armed = FreshArmed(armed),
           checking = R.checking and R.checking.id or nil }
end

I.Slash("resetlive", function(rest)
  local w = string.lower((rest or ""):match("^%s*(%S*)") or "")
  if w == "on" or w == "off" then
    local r = Tools.ResetLiveSet(w == "on")
    if not r.ok then ns.Print(r.reason) return end
  end
  local s = Tools.ResetLiveState()
  ns.Print(string.format("Reset live: %s. %d post%s being watched. /dm resetlive on|off",
    s.whyText, s.posts, s.posts == 1 and "" or "s"))
end, "resetlive on|off - after you reset a market and post it, say when someone lists cheaper")
