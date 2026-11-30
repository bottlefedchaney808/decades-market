-- AHWatch.lua -- 2.9.0: every auction-house request, ours or not.
--
-- The 2.7.0 watchdog could only name requests our own code had announced (I.NoteRequest); anything else was "a
-- request from the game's own frame or another addon". Here every C_AuctionHouse request is noticed with
-- hooksecurefunc, a POST-hook: it runs after the call returned, never blocks or changes it, and never taints it
-- (the functions are not replaced). The calling addon is read off the call stack (debugstack), the way
-- TradeSkillMaster 4.15.9 does it on this client; no addon path means the game's own auction-house frame.
--
-- I.AHCalls(n)          the last n hooked calls, newest last: { g, api, who, ours, answered }
-- I.LastAHCall()        the newest of them, or nil
-- I.ForeignPending()    { api, who, age } while a request from someone else is under K.FOREIGN_WAIT seconds old and
--                       not yet answered, else nil. The gates refuse with reason "foreign" then: two requests out at
--                       once is how the house got stuck before.
-- I.SearchBudget()      left, waitSeconds: searches (SendSearchQuery + SendSellSearchQuery, anyone's) left in the
--                       last K.SEARCH_WINDOW seconds out of K.SEARCH_MAX (TSM: 100 in 60s on this client), and when
--                       the next slot frees up
-- I.WhoText(who)        "Auctionator", "the game's auction-house frame", ...
-- /dm ahwatch           prints the last 20 calls
--
-- A request counts as answered on AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED or on its own answer event
-- (ANSWERS below; the same list TSM waits on), and every request is dropped when the house closes.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local function GNow() return (type(GetTime) == "function" and GetTime()) or 0 end

-- the requests, and the events that answer each. CancelCommoditiesPurchase gets no answer: it is logged, never pending.
local SEARCH = { "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED", "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED" }
local ANSWERS = {
  SendBrowseQuery = { "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_FAILURE" },
  RequestMoreBrowseResults = { "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_FAILURE" },
  SendSearchQuery = SEARCH,
  SendSellSearchQuery = SEARCH,
  RequestMoreCommoditySearchResults = SEARCH,
  RequestMoreItemSearchResults = SEARCH,
  -- never REPLICATE_ITEM_LIST_UPDATE: a full scan fires it ~28,000 times and the scanner unregisters it on purpose;
  -- a scan request counts as answered by RESPONSE_RECEIVED (or the house closing)
  ReplicateItems = {},
  QueryOwnedAuctions = { "OWNED_AUCTIONS_UPDATED" },
  QueryBids = { "BIDS_UPDATED" },
  PostItem = { "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_MULTISELL_FAILURE" },
  PostCommodity = { "AUCTION_HOUSE_AUCTION_CREATED" },
  CancelAuction = { "AUCTION_CANCELED" },
  PlaceBid = { "BIDS_UPDATED", "AUCTION_CANCELED", "AUCTION_HOUSE_PURCHASE_COMPLETED" },
  StartCommoditiesPurchase = { "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE" },
  ConfirmCommoditiesPurchase = { "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED" },
  CancelCommoditiesPurchase = false,
}
local ORDER = { "SendBrowseQuery", "RequestMoreBrowseResults", "SendSearchQuery", "SendSellSearchQuery",
                "RequestMoreCommoditySearchResults", "RequestMoreItemSearchResults", "ReplicateItems", "QueryOwnedAuctions",
                "QueryBids", "PostItem", "PostCommodity", "CancelAuction", "PlaceBid", "StartCommoditiesPurchase",
                "ConfirmCommoditiesPurchase", "CancelCommoditiesPurchase" }
local COUNTS_AS_SEARCH = { SendSearchQuery = true, SendSellSearchQuery = true }

local calls = {}      -- ring of the last K.AHWATCH_KEEP calls
local pending = nil   -- the newest request not yet answered (one of calls)
local searches = {}   -- GetTime of each search in the last K.SEARCH_WINDOW seconds, oldest first
local hooked = 0

-- the addon that made the call: the first "AddOns\<name>\" on the stack that is not this file.
-- nil when the client has no debugstack (unknown, never treated as foreign); "" for the game's own UI.
local function AddonFromStack()
  local ds = rawget(_G, "debugstack")
  if type(ds) ~= "function" then return nil end
  local ok, text = pcall(ds, 3, 30, 0)
  if not ok or type(text) ~= "string" then return nil end
  -- any line of ours (outside this file) makes it ours, even when it went through a Blizzard function; otherwise
  -- the first addon that is not Blizzard's; otherwise the game's own UI
  local first
  for line in text:gmatch("[^\n]+") do
    if not line:find("AHWatch%.lua") then
      local name = line:match("AddOns[\\/]([^\\/]+)[\\/]")
      if name == ADDON then return ADDON end
      if name and not first and not name:find("^Blizzard_") then first = name end
    end
  end
  return first or ""
end

function I.WhoText(who)
  if who == nil then return "an unknown caller" end
  if who == "" then return "the game's auction-house frame" end
  if who == ADDON then return "Decades Market" end
  if who == "live" then return "Live Sniper's sweep" end
  if who == "DecadesGuildOps" then return "Decades GuildOps" end
  return who
end

local function Trace(e, a, b) if I.PostTrace then I.PostTrace(e, a, b) end end

-- 2.10.0: Live Sniper's requests are ours, but they still hold the other gates (Buy, post, cancel, seller look-up,
-- scan) while they wait: I.AHAsLive(fn, ...) makes the call with this flag up, and the call is marked live.
local liveCalling = false
function I.AHAsLive(fn, ...)
  liveCalling = true
  local res = { pcall(fn, ...) }
  liveCalling = false
  return (table.unpack or unpack)(res)
end

local function OnCall(api)
  local who = AddonFromStack()
  local x = { g = GNow(), api = api, who = who, ours = (who == ADDON), live = liveCalling or nil }
  if x.live then x.who, x.ours = ADDON, true end
  calls[#calls + 1] = x
  while #calls > K.AHWATCH_KEEP do table.remove(calls, 1) end
  if ANSWERS[api] then pending = x end
  if COUNTS_AS_SEARCH[api] then searches[#searches + 1] = x.g end
  -- someone else's request goes into the post trace too, so a stuck house after it can be read back
  if who ~= nil and not x.ours then Trace("foreign " .. api, I.WhoText(who)) end
end

-- Install() hooks each call once. Run again, it hooks only a function that is not the one it hooked (the test
-- harness swaps fakes in; the game never does), so a call is never counted twice.
local hookedFn = {}
local function Install()
  local A = rawget(_G, "C_AuctionHouse")
  local hook = rawget(_G, "hooksecurefunc")
  if type(A) ~= "table" or type(hook) ~= "function" then return end
  for _, api in ipairs(ORDER) do
    if type(A[api]) == "function" and A[api] ~= hookedFn[api] then
      local ok = pcall(hook, A, api, function() OnCall(api) end)
      if ok then
        if not hookedFn[api] then hooked = hooked + 1 end
        hookedFn[api] = A[api]
      end
    end
  end
end
Install()
I.AHWatchInstall = Install
-- for the tests: forget what was seen
function I.AHWatchReset() calls, pending, searches = {}, nil, {} end

-- answers
local byEvent = {}
for api, evs in pairs(ANSWERS) do
  if evs then
    for _, e in ipairs(evs) do
      byEvent[e] = byEvent[e] or {}
      byEvent[e][api] = true
    end
  end
end
local function Answer(event)
  if pending and byEvent[event] and byEvent[event][pending.api] then
    pending.answered = GNow()
    pending = nil
  end
end
for e in pairs(byEvent) do ns.RegisterEvent(e, function(ev) Answer(ev) end) end
ns.RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", function()
  if pending then pending.answered = GNow(); pending = nil end
end)
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function() pending = nil end)

function I.AHCalls(n)
  n = n or #calls
  local out = {}
  for i = math.max(1, #calls - n + 1), #calls do out[#out + 1] = calls[i] end
  return out
end
function I.LastAHCall() return calls[#calls] end
function I.AHHooked() return hooked end

function I.ForeignPending()
  local p = pending
  if not p or p.who == nil or (p.ours and not p.live) then return nil end
  local age = GNow() - p.g
  if age >= K.FOREIGN_WAIT then return nil end
  return { api = p.api, who = p.live and "live" or p.who, age = age, live = p.live }
end

function I.SearchBudget()
  local now = GNow()
  while searches[1] and now - searches[1] >= K.SEARCH_WINDOW do table.remove(searches, 1) end
  local left = K.SEARCH_MAX - #searches
  if left > 0 then return left, 0 end
  -- the slot that frees first is the oldest of the last SEARCH_MAX
  local oldest = searches[#searches - K.SEARCH_MAX + 1] or searches[1]
  return 0, math.max(0, K.SEARCH_WINDOW - (now - oldest))
end

-- the reason a gate gives for someone else's waiting request, or nil
function I.ForeignFail()
  local f = I.ForeignPending()
  if not f then return nil end
  return I.Fail("foreign", string.format("(%s, %s, %.0fs ago)", I.WhoText(f.who), f.api, f.age))
end
function I.SearchLimitFail()
  local left, wait = I.SearchBudget()
  if left > 0 then return nil end
  return I.Fail("searchlimit", string.format("(next search in %ds)", math.ceil(wait)))
end

I.Slash("ahwatch", function()
  if hooked == 0 then ns.Print("The auction-house calls could not be watched on this client (no hooksecurefunc or C_AuctionHouse).") return end
  if #calls == 0 then ns.Print(string.format("No auction-house requests seen yet (%d calls watched).", hooked)) return end
  local now = GNow()
  ns.Print("Last auction-house requests (oldest first):")
  for _, x in ipairs(I.AHCalls(20)) do
    local state = x.answered and string.format("answered in %.1fs", x.answered - x.g)
      or (ANSWERS[x.api] == false and "no answer expected") or (x == pending and "WAITING") or "-"
    ns.Print(string.format("  %5.0fs ago  %-34s %-28s %s", now - x.g, x.api, I.WhoText(x.live and "live" or x.who), state))
  end
  local left, wait = I.SearchBudget()
  ns.Print(string.format("Searches left this minute: %d of %d%s.", left, K.SEARCH_MAX, left == 0 and string.format(" (next in %ds)", math.ceil(wait)) or ""))
end, "ahwatch - the last 20 auction-house requests, from this addon, other addons or the game's own frame")
