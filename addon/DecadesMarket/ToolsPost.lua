-- ToolsPost.lua -- posting and cancelling. The only places in the addon that create or cancel an auction.
--
-- Tools.PostInfo(id)            what the auction house will take of an item in your bags, read live
-- Tools.PostCheck(id, opts)     whether a post with these numbers can go, and why not
-- Tools.PostNow(id, opts)       posts. Must be called from a button click: the client only accepts a post
--                               from a hardware event. One call posts one item (all the quantity asked for).
-- Tools.CancelCheck(auctionID)  whether this owned auction can be cancelled, and what it costs
-- Tools.CancelNow(auctionID, opts) cancels. Same rule as a post: one call, from a button click.
-- Tools.LastPost(id)            the ledger's newest row for the item (what you asked last time and what became of it)
--
-- Evidence for the calls (Auctionator 346, Source_ModernAH\Tabs\Selling\Mixins\SaleItem.lua, and the Blizzard
-- sell frame): commodities post with C_AuctionHouse.PostCommodity(itemLocation, duration, quantity, unitPrice),
-- everything else with C_AuctionHouse.PostItem(itemLocation, duration, quantity, bid, buyout) where buyout is per
-- item; duration is the index 1..3. A true return means the post needs confirming: AuctionHouseFrame shows
-- the AUCTION_HOUSE_POST_WARNING dialog, whose Accept calls the sell frame's ConfirmPost with the arguments
-- CachePendingPost stored. An item with quantity > 1 is a multisell. See "a sell in flight" below for both,
-- and for how a stuck one is released (CancelSell).
-- GetItemCommodityStatus(location) == 2 is a commodity; GetAvailablePostCount(location) is how many the house
-- will take from the bags; CalculateCommodityDeposit(itemID, duration, quantity) /
-- CalculateItemDeposit(location, duration, quantity) give the deposit. NOT proven here: which event reports a
-- refused post on this client, so a refusal is only known when the call itself raises; the game prints its own
-- error line in that case.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local floor = math.floor

local function AH() return rawget(_G, "C_AuctionHouse") end

local function AuctionHouseOpen()
  local st
  if ns.Scan and ns.Scan.Status then
    local ok, s = pcall(ns.Scan.Status)
    if ok and type(s) == "table" then st = s.auctionHouseOpen end
  end
  if st ~= nil then return st and true or false end
  local f = rawget(_G, "AuctionHouseFrame")
  if type(f) == "table" and f.IsShown then
    local ok, shown = pcall(f.IsShown, f)
    return ok and shown and true or false
  end
  return false
end
I.AuctionHouseOpen = AuctionHouseOpen

-- unbound bag slots holding the item: { { bag, slot, count } }, total
local function Slots(id)
  local out, total = {}, 0
  local C = rawget(_G, "C_Container")
  if type(C) ~= "table" or not C.GetContainerNumSlots then return out, 0 end
  for bag = 0, 4 do
    local okN, n = pcall(C.GetContainerNumSlots, bag)
    if okN and type(n) == "number" then
      for slot = 1, n do
        local okI, item = pcall(C.GetContainerItemID, bag, slot)
        if okI and tonumber(item) == id then
          local count, bound, locked = 1, false, false
          pcall(function()
            local info = C.GetContainerItemInfo(bag, slot)
            if type(info) == "table" then
              count = tonumber(info.stackCount) or 1
              bound = info.isBound == true
              locked = info.isLocked == true
            end
          end)
          if not bound and not locked then
            out[#out + 1] = { bag = bag, slot = slot, count = count }
            total = total + count
          end
        end
      end
    end
  end
  return out, total
end

local function LocationOf(s)
  local IL = rawget(_G, "ItemLocation")
  if type(IL) ~= "table" or type(IL.CreateFromBagAndSlot) ~= "function" then return nil end
  local ok, loc = pcall(IL.CreateFromBagAndSlot, IL, s.bag, s.slot)
  if ok and loc ~= nil then return loc end
  return nil
end

-- Tools.PostInfo(id) -> { ok, reason, reasonKey, id, inBags (unbound units), available (units the house will take),
--   commodity (true|false), location, ready (the house is not throttled) }
function Tools.PostInfo(id)
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  local A = AH()
  if type(A) ~= "table" or type(A.PostItem) ~= "function" or type(A.PostCommodity) ~= "function"
    or type(rawget(_G, "ItemLocation")) ~= "table" then
    return I.Fail("noapi")
  end
  local slots, total = Slots(id)
  if #slots == 0 then return I.Fail(I.BoundOnly(id) and "bound" or "nobagitem") end
  local loc = LocationOf(slots[1])
  if not loc then return I.Fail("noapi") end
  local r = { ok = true, id = id, inBags = total, available = total, commodity = false, location = loc, ready = true }
  if type(A.IsSellItemValid) == "function" then
    local ok, valid = pcall(A.IsSellItemValid, loc, false)
    if ok and valid == false then return I.Fail("cantsell") end
  end
  if type(A.GetItemCommodityStatus) == "function" then
    local ok, st = pcall(A.GetItemCommodityStatus, loc)
    local E = rawget(_G, "Enum")
    local ICS = type(E) == "table" and type(E.ItemCommodityStatus) == "table" and E.ItemCommodityStatus or nil
    local commodity = ICS and ICS.Commodity or 2
    local item = ICS and ICS.Item or 1
    if ok then
      r.commodityStatus = st
      -- "not known yet" (0) would send a commodity through PostItem: wait until the game knows which it is
      if st ~= commodity and st ~= item then return I.Fail("notready") end
      r.commodity = (st == commodity)
    end
  end
  -- the house's own count of what it will take (identical items across the bags); never more than we can see
  if type(A.GetAvailablePostCount) == "function" then
    local ok, n = pcall(A.GetAvailablePostCount, loc)
    if ok and type(n) == "number" and n > 0 then r.available = math.min(n, total) end
  end
  -- 2.5.5: an item that is not a commodity, posted with quantity > 1, is a multisell. On this server every
  -- multisell on record hung the house (Flint and Tinder x5: AUCTION_MULTISELL_START, then nothing, throttle
  -- not ready until a reload). A single post never did. So an item posts one unit per click.
  if not r.commodity and r.available > 1 then r.available, r.onePerPost = 1, true end
  if type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok then r.ready = ready and true or false end
  end
  return r
end

local function DepositFor(info, duration, qty)
  local A = AH()
  local value
  pcall(function()
    if info.commodity and type(A.CalculateCommodityDeposit) == "function" then
      value = A.CalculateCommodityDeposit(info.id, duration, qty)
    elseif not info.commodity and type(A.CalculateItemDeposit) == "function" then
      value = A.CalculateItemDeposit(info.location, duration, qty)
    end
  end)
  if type(value) == "number" and value >= 0 then return floor(value), true end
  return nil, false
end

-- Tools.PostCheck(id, opts) -> { ok, reason, reasonKey, confirm (sentence, when a second click is wanted),
--   id, price, qty, duration, durationLabel, deposit (nil when the client cannot say), depositExact, total, net,
--   commodity, available, info }
-- opts = { price (unit, copper), qty, duration (1..3), confirmed (true on the second click) }. Sends nothing.
function Tools.PostCheck(id, opts)
  opts = opts or {}
  local info = Tools.PostInfo(id)
  if not info.ok then return info end
  if not AuctionHouseOpen() then return I.Fail("ahclosed") end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return I.Fail("scanning") end
  if I.SellBusy and I.SellBusy() then return I.Fail("posting") end
  if I.BuyBusy and I.BuyBusy() then return I.Fail("buying") end
  if not info.ready then return I.Fail((I.HouseStuck and I.HouseStuck()) and "stuck" or "throttled") end
  local ff = I.ForeignFail and I.ForeignFail()
  if ff then return ff end
  local price = tonumber(opts.price)
  if not price or price < 1 or price ~= floor(price) then return I.Fail("badprice") end
  if not info.commodity and price < K.ITEM_MIN_BUYOUT then
    return I.Fail("itemfloor", string.format("(%s asked)", I.Money(price)))
  end
  -- Suggested rows follow the guild rule. A typed price (key "manual") is the player's, and is not moved.
  local guildFrom
  if type(opts.key) == "string" and opts.key ~= "manual" and I.GuildGuard then
    local gbook = I.Book(info.id)
    if gbook then
      local gp, gAt = I.GuildGuard(gbook, price)
      if gAt and type(gp) == "number" and gp > price then price, guildFrom = gp, gAt end
    end
  end
  local qty = tonumber(opts.qty)
  if not qty or qty < 1 or qty ~= floor(qty) or qty > info.available then
    return I.Fail("badqty", info.onePerPost and string.format("(this item does not stack: it posts one per click; you have %d)", info.inBags)
      or string.format("(you can post up to %d)", info.available))
  end
  local durs = I.Durations()
  local d = durs[tonumber(opts.duration) or #durs]
  if not d then d = durs[#durs] end
  local deposit, exact = DepositFor(info, d.idx, qty)
  local money = I.Money_Available()
  if deposit and money and money < deposit then
    return I.Fail("nomoney", string.format("(the deposit is %s)", I.Money(deposit)))
  end
  local r = { ok = true, id = info.id, price = price, qty = qty, duration = d.idx, durationLabel = d.label,
              deposit = deposit, depositExact = exact, total = price * qty, net = I.Cut(price) * qty,
              commodity = info.commodity, available = info.available, info = info }
  if not opts.confirmed then
    local vendorUnit = ns.Data.VendorSell(info.id)
    local book = I.Book(info.id)
    if guildFrom then
      r.confirm = string.format("Raised to %s, one copper above a guildmate's listing at %s. Click Post again to post that.",
        I.Money(price), I.Money(guildFrom))
    elseif vendorUnit and vendorUnit >= I.Cut(price) then
      r.confirm = string.format("A vendor pays %s each, more than this auction would net (%s). Click Post again to post anyway.", I.Money(vendorUnit), I.Money(I.Cut(price)))
    elseif book and book.market and price < book.market * K.POST_CONFIRM_LOW then
      r.confirm = string.format("%s is under half the market price (%s). Click Post again if that is what you mean.", I.Money(price), I.Money(book.market))
    end
  end
  return r
end

-- ---------------------------------------------------------------- a sell in flight (2.5.4)
-- Blizzard's own sell frame (wow-ui-source live, Blizzard_AuctionHouseItemSellFrame.lua) is the model:
--   * PostItem / PostCommodity returning true is the normal accepted post; it caches the arguments
--     (CachePendingPost) so the AUCTION_HOUSE_POST_WARNING dialog's Accept can confirm them. That dialog is
--     shown by AuctionHouseFrame itself, whatever tab is open.
--   * An ITEM (not a commodity) posted with quantity > 1 is a MULTISELL: the client posts one auction at a
--     time (AUCTION_MULTISELL_START, _UPDATE(numPosted, total), _FAILURE). Until it finishes the house refuses
--     every other post ("the auction house is busy"). Blizzard's frame calls C_AuctionHouse.CancelSell() when
--     the sell frame hides or its progress bar's Cancel is clicked. We post from our own page, so nobody did,
--     and a multisell that stalled left the house busy for every addon until logout.
-- So: one "sell in flight" state, set by every post we send (and by a multisell anyone else starts). While it
-- is set we send no other auction-house request. It ends when every auction is created, on multisell
-- finish / failure, on a post error, or when the house closes (we call CancelSell then). When nothing has
-- happened for STALL_SECONDS the Post button turns into Release, which calls CancelSell. We never cancel on
-- a timer by ourselves: that would cut a slow but healthy multisell short.
local STALL_SECONDS = 8
local sell = nil        -- { id, qty, expected, created, posted, total, t0, last, warning, external, token }
local sellToken = 0
local posting = false   -- true during our own PostItem / PostCommodity call
local eventsTraced, registeredMS, registeredWarn = false, nil, nil
local warnedDuring = false

local function Now() return (type(GetTime) == "function" and GetTime()) or time() end

-- a small trace in the saved variables, so a stuck post can be read afterwards (/dm posttrace)
local function Trace(e, a, b)
  pcall(function()
    local db = ns.db
    if type(db) ~= "table" then return end
    db.postTrace = type(db.postTrace) == "table" and db.postTrace or {}
    local T = db.postTrace
    local ready
    local A = AH()
    if type(A) == "table" and type(A.IsThrottledMessageSystemReady) == "function" then
      local ok, r = pcall(A.IsThrottledMessageSystemReady)
      if ok then ready = r and 1 or 0 end
    end
    local g = type(GetTime) == "function" and math.floor(GetTime() * 100 + 0.5) / 100 or nil
    T[#T + 1] = { t = time(), g = g, e = e, a = a ~= nil and tostring(a) or nil, b = b ~= nil and tostring(b) or nil, r = ready }
    while #T > 1000 do table.remove(T, 1) end
  end)
end
I.PostTrace = Trace

-- ---------------------------------------------------------------- the stuck house (2.7.0)
-- Seen live 2026-11-14 (postTrace): PostItem for one auction went out (THROTTLED_MESSAGE_SENT) and the server
-- never answered: no RESPONSE_RECEIVED, no created, no error. From then on every request was QUEUED and then
-- DROPPED, CancelSell did not free it, and neither did /reload: the client keeps waiting for that answer until
-- the character logs out. The addon cannot clear that. What it does: notice it (a request unanswered for
-- STUCK_SECONDS, or a request dropped while nothing of ours is out), say plainly what is stuck and that only a
-- logout to the character screen clears it, and record what was sent (/dm posttrace).
local STUCK_SECONDS = 15
local inFlight = nil     -- { g = GetTime at SENT, what = the action that sent it, token }
local lastAction = nil   -- { what, g }: the last request our code made (post, buy, search, cancel, scan)
local stuck = nil        -- { since, what, why }
local flightToken = 0

local function GNow() return (type(GetTime) == "function" and GetTime()) or 0 end

-- what our code just asked the house for, so an unanswered request can be named
function I.NoteRequest(what)
  lastAction = { what = tostring(what), g = GNow() }
end

function I.HouseStuck() return stuck end

local function SayStuck()
  if not stuck then return end
  ns.Print("|cffff6060The auction house stopped answering.|r " .. (stuck.what and ("The last request (" .. stuck.what .. ") got no reply. ") or "")
    .. "The game now holds every auction-house request until you LOG OUT to the character screen and back in; /reload does not clear it. "
    .. "Check My auctions and your mailbox after that: the last post may or may not have gone through.")
end

local function MarkStuck(why)
  if stuck then return end
  stuck = { since = GNow(), what = inFlight and inFlight.what or (lastAction and lastAction.what) or nil, why = why }
  Trace("STUCK", why, stuck.what)
  SayStuck()
  if ns.Fire then ns.Fire("TOOLS_CHANGED", "post") end
end

ns.RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", function()
  flightToken = flightToken + 1
  local my = flightToken
  local what = (lastAction and GNow() - lastAction.g < 2) and lastAction.what or nil
  -- 2.9.0: AHWatch saw every call, so a request that is not ours is named with its caller
  local last = I.LastAHCall and I.LastAHCall()
  if last and GNow() - last.g < 2 and not last.ours and last.who ~= nil then
    what = I.WhoText(last.who) .. "'s " .. last.api
  elseif not what and last and GNow() - last.g < 2 then
    what = last.api
  end
  what = what or "a request from the game's own frame or another addon"
  inFlight = { g = GNow(), what = what, token = my }
  ns.After(STUCK_SECONDS, function()
    if inFlight and inFlight.token == my then
      MarkStuck(string.format("no reply in %ds", STUCK_SECONDS))
    end
  end)
end)
ns.RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", function()
  if inFlight then
    local dt = GNow() - inFlight.g
    if dt > 3 then Trace("slow reply", string.format("%.1fs", dt), inFlight.what) end
  end
  inFlight = nil
  if stuck then Trace("unstuck", "a reply arrived"); stuck = nil; ns.Print("The auction house is answering again.") end
end)
ns.RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", function()
  -- dropped with nothing of ours out: the client is still waiting on a request from before (even a /reload ago)
  if not stuck then MarkStuck(inFlight and "dropped behind an unanswered request" or "dropped: the client is waiting on an earlier request") end
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW", function()
  if stuck then ns.After(1, SayStuck) end
end)

local function WarningShown()
  local f = rawget(_G, "StaticPopup_Visible")
  if type(f) ~= "function" then return false end
  local ok, v = pcall(f, "AUCTION_HOUSE_POST_WARNING")
  return ok and v and true or false
end

local function EndSell(why)
  if not sell then return end
  Trace("end", why, string.format("%d/%s", sell.created, tostring(sell.expected)))
  sell = nil
  Tools.Invalidate()
  I.Changed("post")
  -- the owned-auctions request that waited for the post
  if I.RequestOwned then ns.After(0.5, I.RequestOwned) end
end

local function Watch(token)
  ns.After(2, function()
    if not sell or sell.token ~= token then return end
    I.Changed("post")   -- repaint, so a stall turns the button into Release
    Watch(token)
  end)
end

local function BeginSell(fields)
  sellToken = sellToken + 1
  sell = fields
  sell.token, sell.created, sell.t0, sell.last = sellToken, 0, Now(), Now()
  Watch(sellToken)
end

-- true while a post (ours or another addon's multisell) is going through: send no other request
function I.SellBusy() return sell ~= nil end
I.ClientPostPending = I.SellBusy   -- the 2.5.3 name

-- Tools.SellState() -> nil | { id, qty, created, expected, posted, total, warning, external, stalled, idle }
function Tools.SellState()
  if not sell then return nil end
  local idle = Now() - sell.last
  local warning = sell.warning and WarningShown()
  return { id = sell.id, qty = sell.qty, created = sell.created, expected = sell.expected, posted = sell.posted,
           total = sell.total, warning = warning, external = sell.external,
           stalled = (idle >= STALL_SECONDS) and not warning, idle = idle }
end

-- Tools.ReleaseSell(why) -> true when CancelSell was called. Frees a house left busy by a post that stopped
-- half way. Safe with nothing in flight: then it only asks the client to drop any half-started sell.
function Tools.ReleaseSell(why)
  if WarningShown() then
    -- the game's own confirmation is up: its Accept or Cancel is the way out, never hide it
    Trace("release refused", why, "dialog shown")
    return false, "dialog"
  end
  local A = AH()
  local called = false
  if type(A) == "table" and type(A.CancelSell) == "function" then
    Trace("cancelsell call", why)
    called = pcall(A.CancelSell)
  end
  pcall(function()
    local f = rawget(_G, "AuctionHouseFrame")
    -- a late Accept on a dialog must not repost what was released
    for _, k in ipairs({ "ItemSellFrame", "CommoditiesSellFrame" }) do
      local s = f and f[k]
      if type(s) == "table" then s.pendingPost = nil end
    end
    local mp = rawget(_G, "AuctionHouseMultisellProgressFrame")
    if type(mp) == "table" and mp.Hide then mp:Hide() end
  end)
  Trace("release", why, called)
  if sell then EndSell("release") else Tools.Invalidate(); I.Changed("post") end
  return called
end

local function RememberForDialog(info, c)
  pcall(function()
    local f = rawget(_G, "AuctionHouseFrame")
    local sell = f and (info.commodity and f.CommoditiesSellFrame or f.ItemSellFrame)
    if sell and sell.CachePendingPost then
      if info.commodity then sell:CachePendingPost(info.location, c.duration, c.qty, c.price)
      else sell:CachePendingPost(info.location, c.duration, c.qty, nil, c.price) end
    end
  end)
end

-- Tools.PostNow(id, opts) -> PostCheck's table; ok == true and posted == true means the post was submitted.
--   pending == true means the client is holding it for the game's Accept dialog. That dialog is what
--   confirms it. A wanted second click comes back as ok == false, reasonKey "confirm", with the sentence
--   in reason. opts.key names the option used (for the log).
-- The price a suggested row will send once the guild book is applied. A typed price is unchanged.
-- Does not ask the auction house; the Post page uses it to keep the box in step before the click.
function Tools.GuardPostPrice(id, price, key)
  price = tonumber(price)
  if not price then return nil end
  if key == "manual" or not I.GuildGuard then return price end
  local book = I.Book(id)
  if not book then return price end
  local gp = I.GuildGuard(book, price)
  return (type(gp) == "number") and gp or price
end

function Tools.PostNow(id, opts)
  opts = opts or {}
  local c = Tools.PostCheck(id, opts)
  if not c.ok then
    Trace("post refused", tostring(id) .. " x" .. tostring(opts.qty), c.reasonKey)
    return c
  end
  if c.confirm then
    local f = I.Fail("confirm")
    f.reason, f.confirm, f.price = c.confirm, c.confirm, c.price
    return f
  end
  local info = c.info
  local ok, ret
  -- an item posted with quantity > 1 becomes that many auctions, created one at a time (a multisell)
  local expected = info.commodity and 1 or c.qty
  BeginSell({ id = c.id, qty = c.qty, price = c.price, expected = expected, bagsBefore = info.inBags, bagsLow = info.inBags })
  posting, warnedDuring = true, false
  local link
  pcall(function()
    if info.location and C_Item and C_Item.GetItemLink then link = C_Item.GetItemLink(info.location) end
  end)
  I.NoteRequest(string.format("post %s x%d at %s, %s", I.Name(c.id), c.qty, I.Money(c.price), info.commodity and "commodity" or "item"))
  Trace("post detail", link or tostring(c.id), string.format("dur=%s deposit=%s money=%s", tostring(c.duration), tostring(c.deposit),
    tostring(type(GetMoney) == "function" and GetMoney() or "?")))
  if info.commodity then
    ok, ret = pcall(AH().PostCommodity, info.location, c.duration, c.qty, c.price)
  else
    ok, ret = pcall(AH().PostItem, info.location, c.duration, c.qty, nil, c.price)
  end
  posting = false
  Trace("post", string.format("%d x%d @%d d%d %s status=%s bags=%d", c.id, c.qty, c.price, c.duration, info.commodity and "commodity" or "item",
    tostring(info.commodityStatus), info.inBags or -1), ok and tostring(ret) or ("raised: " .. tostring(ret)))
  if not eventsTraced then
    eventsTraced = true
    Trace("events", "multisell=" .. tostring(registeredMS), "warning=" .. tostring(registeredWarn))
  end
  if not ok then
    -- the client raised (not an addon fault): say what it said, post nothing
    EndSell("raised")
    return I.Fail("posterror", "(" .. tostring(ret) .. ")")
  end
  if ret then
    -- a true return is the client's "this needs confirming" (Auctionator: "the AH requires confirmation");
    -- Blizzard's sell frame then keeps the arguments for the warning dialog's Accept. So do we.
    RememberForDialog(info, c)
    if sell then sell.warning = true end
  end
  c.info = nil
  if warnedDuring or (sell and sell.warning) then
    -- the game's confirmation dialog is up; its Accept finishes the post
    c.pending = true
    c.reason = "The auction house asks you to confirm this post: accept the game's dialog (or press Release if it is gone)."
    ns.Print(c.reason)
    Tools.Invalidate()
    I.Changed("post")
    return c
  end
  c.posted = true
  c.multisell = expected > 1
  local st = I.State()
  if st then
    local logT = I.Sub(st.postLog, I.Realm())
    local book = I.Book(c.id)
    logT[#logT + 1] = { t = time(), i = c.id, q = c.qty, u = c.price, d = c.duration, k = opts.key,
                        mk = book and book.market or nil, ch = book and book.cheapest or nil, dep = c.deposit }
    while #logT > K.POST_LOG_MAX do table.remove(logT, 1) end
  end
  if Tools.ResetLiveNotePost then Tools.ResetLiveNotePost(c.id, c.price, c.qty) end
  ns.Print(string.format("Post sent: %d x %s at %s each for %s (%s after the cut if it all sells%s).", c.qty, I.Name(c.id), I.Money(c.price), c.durationLabel,
    I.Money(c.net), c.deposit and (", deposit " .. I.Money(c.deposit)) or ""))
  if c.multisell then
    ns.Print(string.format("The house lists these as %d separate auctions, one at a time. Wait for it to finish before posting again.", expected))
  end
  Tools.Invalidate()
  I.Changed("post")
  return c
end

-- Tools.PostLog(limit) -> the newest posts made through the Post page, newest first
function Tools.PostLog(limit)
  local st = I.State()
  local out = {}
  local logT = st and st.postLog and st.postLog[I.Realm()] or nil
  if type(logT) ~= "table" then return out end
  for i = #logT, math.max(1, #logT - (limit or 50) + 1), -1 do out[#out + 1] = logT[i] end
  return out
end

-- ---------------------------------------------------------------- cancel
-- A cancel is accepted only from a hardware event, the same rule as a post. The deposit is not returned.
-- The items come back through the mailbox, not the bags. CanCancelAuction and GetCancelCost are optional
-- on this client: used when present, ignored when missing or when they raise.
-- A partly sold commodity auction is listed twice or more under ONE auctionID: a sold row per sale and the
-- active row for what is left. The active row is the one a cancel is about; only when there is none is it "sold".
local function OwnedRow(auctionID)
  local list, src = I.Owned()
  if not list then return nil, "noowned" end
  auctionID = tonumber(auctionID)
  if not auctionID then return nil, "noauction", src end
  local sold
  for _, a in ipairs(list) do
    if a.a == auctionID then
      if a.s ~= 1 then return a, nil, src end
      sold = true
    end
  end
  return nil, sold and "sold" or "noauction", src
end

local function CancelSentence(cost)
  if cost and cost > 0 then
    return string.format("Cancelling loses the deposit, and it also costs %s. The items come back by mail, not into your bags. Click again to cancel.", I.Money(cost))
  end
  return "Cancelling loses the deposit. The items come back by mail, not into your bags. Click again to cancel."
end

-- Tools.CancelCheck(auctionID, opts) -> { ok, reason, reasonKey, confirm (sentence, until opts.confirmed),
--   auctionID, id, quantity, unit, cost (copper the client reports, or nil) }. Sends nothing.
function Tools.CancelCheck(auctionID, opts)
  opts = opts or {}
  local A = AH()
  if type(A) ~= "table" or type(A.CancelAuction) ~= "function" then return I.Fail("noapi") end
  if not AuctionHouseOpen() then return I.Fail("ahclosed") end
  if ns.Scan and ns.Scan.IsRunning and ns.Scan.IsRunning() then return I.Fail("scanning") end
  if I.SellBusy() then return I.Fail("posting") end
  if I.BuyBusy and I.BuyBusy() then return I.Fail("buying") end
  if type(A.IsThrottledMessageSystemReady) == "function" then
    local ok, ready = pcall(A.IsThrottledMessageSystemReady)
    if ok and not ready then return I.Fail("throttled") end
  end
  local ff = I.ForeignFail and I.ForeignFail()
  if ff then return ff end
  local row, why, src = OwnedRow(auctionID)
  if not row then
    if why == "noowned" and I.RequestOwned then I.RequestOwned() end
    return I.Fail(why)
  end
  -- the house refuses a cancel for an auction it has not loaded in this visit: a list read from the saved
  -- variables or the ledger is good enough to show, not to cancel from
  if src ~= "live" then
    if I.RequestOwned then I.RequestOwned() end
    return I.Fail("notloaded")
  end
  if type(A.CanCancelAuction) == "function" then
    local ok, can = pcall(A.CanCancelAuction, row.a)
    if ok and can == false then
      if I.RequestOwned then I.RequestOwned() end
      return I.Fail("notloaded")
    end
  end
  local cost
  if type(A.GetCancelCost) == "function" then
    local ok, v = pcall(A.GetCancelCost, row.a)
    if ok and type(v) == "number" and v >= 0 then cost = floor(v) end
  end
  if cost and cost > 0 then
    local money = I.Money_Available()
    if money and money < cost then
      return I.Fail("nomoney", string.format("(the cancel fee is %s)", I.Money(cost)))
    end
  end
  local r = { ok = true, auctionID = row.a, id = row.i, quantity = row.q, unit = row.u, cost = cost }
  if not opts.confirmed then r.confirm = CancelSentence(cost) end
  return r
end

-- Tools.CancelNow(auctionID, opts) -> CancelCheck's table. ok == true means CancelAuction was called
--   (cancelled = true). The first click comes back as ok == false, reasonKey "confirm", with the cost
--   sentence in reason. opts.confirmed does the cancel.
function Tools.CancelNow(auctionID, opts)
  opts = opts or {}
  local c = Tools.CancelCheck(auctionID, opts)
  if not c.ok then return c end
  if c.confirm then
    local f = I.Fail("confirm")
    f.reason, f.confirm = c.confirm, c.confirm
    f.auctionID, f.id = c.auctionID, c.id
    return f
  end
  local A = AH()
  local ok, ret = pcall(A.CancelAuction, c.auctionID)
  if not ok then
    return I.Fail("cancelerror", "(" .. tostring(ret) .. ")")
  end
  c.cancelled = true
  if I.MarkCancelSent then I.MarkCancelSent(c.auctionID) end
  local st = I.State()
  if st then
    local logT = I.Sub(st.cancelLog, I.Realm())
    logT[#logT + 1] = { t = time(), a = c.auctionID, i = c.id, q = c.quantity, u = c.unit, cost = c.cost }
    while #logT > K.CANCEL_LOG_MAX do table.remove(logT, 1) end
  end
  ns.Print(string.format("Cancel sent: %d x %s. The deposit is not returned; the items come back by mail.", c.quantity or 1, I.Name(c.id)))
  Tools.Invalidate()
  I.Changed("cancel")
  return c
end

-- Tools.CancelUndercut(opts) -> cancel every undercut auction, through CancelCheck.
--   The first click (no opts.confirmed) states how many and what the fees add up to, and sends nothing.
--   The second click sends them one at a time. Each send still runs CancelCheck. A hard refusal stops the rest.
local cancelAllGen = 0
function Tools.CancelUndercut(opts)
  opts = opts or {}
  local u = Tools.Undercuts()
  if type(u) ~= "table" or not u.ok then return u end
  local ids = {}
  for _, x in ipairs(u.rows or {}) do
    if x.state == "undercut" and x.auctionID then ids[#ids + 1] = x.auctionID end
  end
  if #ids == 0 then
    return { ok = true, count = 0, note = u.note or "None of your auctions is undercut." }
  end
  if not opts.confirmed then
    local n, cost, fail = 0, 0, nil
    for _, id in ipairs(ids) do
      local c = Tools.CancelCheck(id)
      if c.ok and c.confirm then
        n = n + 1
        cost = cost + (c.cost or 0)
      else
        fail = c
        break
      end
    end
    if fail then return fail end
    local sentence
    if cost > 0 then
      sentence = string.format("Cancel %d undercut auction%s. The fees add up to %s. The deposits are not returned, and the items come back by mail. Click again to cancel them.",
        n, n == 1 and "" or "s", I.Money(cost))
    else
      sentence = string.format("Cancel %d undercut auction%s. The deposits are not returned, and the items come back by mail. Click again to cancel them.",
        n, n == 1 and "" or "s")
    end
    local f = I.Fail("confirm")
    f.reason, f.confirm, f.count, f.cost = sentence, sentence, n, cost
    return f
  end
  local first = Tools.CancelNow(ids[1], { confirmed = true })
  if not first.ok then return first end
  cancelAllGen = cancelAllGen + 1
  local gen, i, sent = cancelAllGen, 2, 1
  local function step(tries)
    if gen ~= cancelAllGen then return end
    if i > #ids then
      if sent > 1 then
        ns.Print(string.format("Cancel all: %d undercut auctions sent. The items come back by mail.", sent))
      end
      I.Changed("cancel")
      return
    end
    local c = Tools.CancelNow(ids[i], { confirmed = true })
    if c.ok then
      sent, i = sent + 1, i + 1
      ns.After(0.35, function() step(0) end)
      return
    end
    local k = c.reasonKey
    if (k == "throttled" or k == "cancelling" or k == "posting" or k == "buying" or k == "scanning") and (tries or 0) < 8 then
      ns.After(0.5, function() step((tries or 0) + 1) end)
      return
    end
    cancelAllGen = cancelAllGen + 1
    if c.reason then ns.Print("Cancel all stopped: " .. c.reason) end
    I.Changed("cancel")
  end
  if #ids > 1 then ns.After(0.35, function() step(0) end) end
  return { ok = true, started = #ids, sent = 1, auctionID = first.auctionID }
end

-- Tools.CancelLog(limit) -> the newest cancels made from My auctions, newest first
function Tools.CancelLog(limit)
  local st = I.State()
  local out = {}
  local logT = st and st.cancelLog and st.cancelLog[I.Realm()] or nil
  if type(logT) ~= "table" then return out end
  for i = #logT, math.max(1, #logT - (limit or 50) + 1), -1 do out[#out + 1] = logT[i] end
  return out
end

-- Tools.LastPost(id) -> { price, quantity, time, state = "active"|"sold"|"gone" } | nil : the newest ledger row
function Tools.LastPost(id)
  id = ns.Util.ItemID(id)
  if not id then return nil end
  local ok, posts = pcall(ns.Data.MyPosts, 400)
  if not ok or type(posts) ~= "table" then return nil end
  local best
  for _, p in ipairs(posts) do
    if p.id == id and (not best or (p.time or 0) > (best.time or 0)) then best = p end
  end
  return best
end

-- the bags change when a post goes through: drop the cached answers that count them.
-- A confirmation the default dialog finished also lands here. A multisell fires one per auction: the sell
-- ends with the last one, not the first.
ns.RegisterEvent("AUCTION_HOUSE_AUCTION_CREATED", function(_, auctionID)
  if sell then
    sell.created, sell.last, sell.warning = sell.created + 1, Now(), false
    Trace("created", auctionID, string.format("%d/%s", sell.created, tostring(sell.expected)))
    -- a post the game's own dialog confirmed never reaches the log line above; the price was kept on sell
    if sell.id and sell.price and Tools.ResetLiveNotePost then Tools.ResetLiveNotePost(sell.id, sell.price, sell.qty) end
    if sell.expected and sell.created >= sell.expected then EndSell("created") end
  end
  Tools.Invalidate()
  I.Changed("post")
end)

-- a third way to know a post went through, whatever events this client sends: the bags lost the units
ns.RegisterEvent("BAG_UPDATE_DELAYED", function()
  if not sell or sell.external or not sell.id or not sell.bagsBefore then return end
  local _, now = Slots(sell.id)
  if now < (sell.bagsLow or sell.bagsBefore) then sell.bagsLow, sell.last = now, Now() end   -- progress
  if now <= sell.bagsBefore - sell.qty then EndSell("bags") end
end)

registeredMS = ns.RegisterEvent("AUCTION_MULTISELL_START", function(_, total)
  Trace("multisell start", total)
  if not sell then
    -- another addon or the default frame started it: still a reason to keep our requests back
    BeginSell({ external = true, expected = tonumber(total) })
  end
  sell.multisell, sell.last = true, Now()
  I.Changed("post")
end)

ns.RegisterEvent("AUCTION_MULTISELL_UPDATE", function(_, numPosted, total)
  numPosted, total = tonumber(numPosted), tonumber(total)
  Trace("multisell update", numPosted, total)
  if not sell then return end
  sell.posted, sell.total, sell.last = numPosted, total, Now()
  if numPosted and total and numPosted >= total then EndSell("multisell done") else I.Changed("post") end
end)

ns.RegisterEvent("AUCTION_MULTISELL_FAILURE", function()
  Trace("multisell failure")
  if sell then
    ns.Print("The auction house stopped part way through that post. What was not listed is still in your bags.")
    EndSell("multisell failure")
  end
end)

registeredWarn = ns.RegisterEvent("AUCTION_HOUSE_POST_WARNING", function()
  Trace("post warning")
  if posting then warnedDuring = true end
  if sell then sell.warning, sell.last = true, Now() end
  I.Changed("post")
end)

ns.RegisterEvent("AUCTION_HOUSE_POST_ERROR", function()
  Trace("post error")
  if sell then EndSell("post error") end
end)

-- leaving the house ends whatever is in flight. Blizzard's sell frame calls CancelSell when it hides with a
-- multisell running; we do the same for ours, so the next visit does not start out busy.
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
  if sell then
    Trace("closed", sell.external and "external" or "ours")
    if not sell.external then
      local A = AH()
      if type(A) == "table" and type(A.CancelSell) == "function" then Trace("cancelsell call", "closed"); pcall(A.CancelSell) end
    end
    EndSell("closed")
  end
end)

-- what the client says while posting: the throttle, error lines, and the auction house opening and closing
for _, ev in ipairs({ "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" }) do
  ns.RegisterEvent(ev, function(e)
    if sell or AuctionHouseOpen() then Trace((e:gsub("AUCTION_HOUSE_THROTTLED_", "throttle "))) end
  end)
end
ns.RegisterEvent("UI_ERROR_MESSAGE", function(_, errType, msg)
  if sell or AuctionHouseOpen() then Trace("ui error", msg, errType) end
end)
ns.RegisterEvent("AUCTION_HOUSE_SHOW", function() Trace("ah open") end)
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function() Trace("ah closed") end)
ns.RegisterEvent("PLAYER_LOGIN", function() Trace("load", ns.VERSION) end)

-- /dm unstick : frees a house a post left busy (CancelSell). /dm posttrace : the last post events.
I.Slash("unstick", function()
  local called, why = Tools.ReleaseSell("slash")
  if why == "dialog" then
    ns.Print("The auction house's confirmation dialog is open: click Accept or Cancel on it.")
    return
  end
  ns.Print((called and "Asked the game to drop the unfinished post. " or "")
    .. "If the auction house still says it is busy, log out to the character screen and back in: on 2026-11-14 a /reload did not clear it.")
end, "unstick - free the auction house when a post left it busy")

I.Slash("posttrace", function()
  local T = ns.db and ns.db.postTrace
  if type(T) ~= "table" or #T == 0 then ns.Print("No post events recorded yet."); return end
  ns.Print("Last post events (oldest first):")
  for i = math.max(1, #T - 24), #T do
    local x = T[i]
    ns.Print(string.format("%s %s  %s  %s  %s  ready=%s", date("%H:%M:%S", x.t), x.g and string.format("(%.2f)", x.g) or "", x.e, x.a or "", x.b or "", tostring(x.r)))
  end
end, "posttrace - the last post events, for a stuck post")

ns.RegisterEvent("AUCTION_CANCELED", function()
  Tools.Invalidate()
  I.Changed("cancel")
end)
