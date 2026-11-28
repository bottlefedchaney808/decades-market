-- Bridge.lua -- 2.11.0: the standalone addon speaks the Decades contract itself.
--
-- The guild runs Decades (the DecadesGuildOps addon, its desktop app and server); a few members run this addon on
-- its own. Everything that crosses to Decades is built here, on our side of the boundary, so the standalone keeps
-- working whatever Decades ships. Three parts:
--
-- 1. OUTBOX (upload). After every complete scan a record is added to DecadesMarketDB.bridge.outbox:
--      outbox = { format = 1, installId = "dm-...", seq = n, records = { record } }
--      record = { seq, id = "scan:<realm>:<scanned>", kind = "scan", realm, faction, scanned, scanner = "Name-Realm",
--                 addon, auctions, items = { [itemID] = summary } | nil, superseded = true | nil }
--      summary = { m, mk, n, q, ld, lx, lt, vr = { [versionKey] = { m, mk, n, ld, lx, lt, nm } } | nil }
--    (the store's own fields: Store.lua and DUMP_SPEC.md). The store holds one book per realm, so only the newest
--    record of each realm carries `items`; they are filled once, at logout, the way the dump is (2.7.0: no hitch
--    in play). Older unacknowledged records keep their header and say superseded. The desktop app reads the
--    account file DecadesMarket.lua, sends what its server lacks, and acknowledges in its inbox.
--    Acknowledgement, the shape Decades already uses (DecadesGuildOps Core/Store.lua Prune):
--      acks = { [installId] = { seq = n, id = "<record id at seq n>" } }
--    applied only when record n is ours and has that id, so a rolled-back file never loses unsent scans.
--
-- 2. INBOX (download). Two places can deliver pooled guild prices and the board; the newer generatedAt wins:
--    a) our own load-on-demand data addon DecadesMarket_Data (the app writes it whole, like DecadesGuildOps_Data),
--       defining
--         DecadesMarketInbox = { format = 1, generatedAt, acks = {...}, board = <board v1> | nil,
--           realms = { [realm name] = { generatedAt, newestScan, lastCompleteScan, scans, scanners,
--                                       items = { [itemID string] = <store entry> } } } }
--    b) the Decades inbox itself: DecadesGuildOpsInbox.datasets.market_prices = { version = 1, generatedAt,
--       realms = (as above) } and datasets.market (the board), read at ADDON_LOADED of DecadesGuildOps_Data,
--       before Decades takes and clears that global; its acks are read too. Only inline datasets can be read here:
--       a dataset Decades receives in parts (DecadesGuildOpsInbox_Add) is assembled inside Decades only.
--    Pooled entries are in the store's own layout (Auctionator's, plus mk, n, ld, lx, lt, sr, vr), so Data.lua
--    merges them exactly like Auctionator's: per item the more recently seen entry wins, ours on a tie
--    ("auto" price source only; "My scans only" never uses them).
--
-- 3. GUILD CHANNEL (in game, no app needed). Addon messages on the guild channel, prefix "DecadesMkt":
--      "S1|<scanned>|<items>|<auctions>"      a complete scan was just made (scan etiquette)
--      "P1|<scanned>|<id>,<min>,<market>;..."  prices that moved at least 5% since we last shared them, at most
--                                               SHARE_MAX a scan, packed under 250 bytes a message, sent one
--                                               message every SEND_GAP seconds
--    A guildmate's scan younger than 15 minutes (heard here, or the inbox's lastCompleteScan) makes Live Sniper's
--    automatic scan wait, while our own last scan is under 12 hours old. Shared prices show on the tooltip when
--    they are newer than our own scan of the item. Anything received is checked and capped; nothing is executed.
--
-- 4. (2.12.0) DECADES GUILDOPS v0.3.0-beta.1 shipped its own Market. Two things here talk to it:
--    a) its price file: the load-on-demand addon DecadesGuildOps_Market (global DecadesGuildOpsMarket, items[id] = an
--       encoded string; Decades loads it at login and clears the global). The desktop app writes it only for members
--       Decades has given Market access, and Decades asks each one to accept its Market Policy. We read it only when
--       BOTH hold: the inbox's `access` dataset lists "market" and DecadesGuildOpsSettings.global.market.policy is an
--       accepted { version >= 1, acceptedAt }. Only the price, market price, count and book are used; it joins the
--       pooled guild prices above (source "decades-market").
--    b) its order book: DecadesBook.lua listens to Decades' "mkt_ord" messages (we never send on Decades' prefix).
--       Our own active auctions go out here instead, as
--         "O1|<sentAt>|<i>/<n>|item:unit:qty:secondsLeft;..."   (Decades' order string, split under 250 bytes; an
--                                                               empty set "O1|t|1/1|" says we list nothing now)
--       30 to 90 s after login, after the owned list changes (at most every 30 s), and every 15 min while we list.
--       What we hear in O1 joins the same book, so standalone users see each other and the Decades members.
--
-- /dm decades                      what was received, sent and acknowledged
-- /dm decades share on|off         the guild channel (on by default)
-- /dm decades outbox on|off        the outbox (on by default)
local ADDON, ns = ...

local Bridge = {}
ns.Bridge = Bridge

local FORMAT = 1
local HEADERS_MAX = 20
local DATA_ADDON = "DecadesMarket_Data"
local DECADES_DATA = "DecadesGuildOps_Data"
local PREFIX = "DecadesMkt"
local MSG_MAX = 250
local SEND_GAP = 1.2          -- seconds between our addon messages: the client allows a short burst, then about one a second
local SHARE_MAX = 120         -- prices one scan may share
local SHARE_MOVE = 0.05       -- a price is shared again when it moved this much since we last shared it
local SHARE_MIN_PRICE = 100   -- 1s: copper items are noise on the channel
local SCAN_FRESH = 15 * 60    -- a guildmate's scan younger than this makes the automatic scan wait
local OWN_STALE = 12 * 3600   -- ... unless our own scan is older than this (the Sniper's limit)
local NOTE_KEEP = 6 * 3600    -- shared prices older than this are forgotten
local NOTES_MAX = 6000
local PRICE_MAX = 1e11        -- copper; anything above is not a price
local DECADES_MARKET = "DecadesGuildOps_Market"
local ORDERS_GAP = 30         -- seconds between two O1 sends at least
local ORDERS_REFRESH = 15 * 60
local LISTING_HOURS = 24      -- an owned auction whose time left the client did not give

local function Now() return time() end
local function DB()
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.bridge) ~= "table" then db.bridge = {} end
  local b = db.bridge
  if type(b.settings) ~= "table" then b.settings = {} end
  if b.settings.share == nil then b.settings.share = true end
  if b.settings.outbox == nil then b.settings.outbox = true end
  if type(b.shared) ~= "table" then b.shared = {} end
  return b
end

local function PosInt(v) return type(v) == "number" and v == v and v >= 0 and v < PRICE_MAX and v % 1 == 0 end

-- ---------------------------------------------------------------- identity
function Bridge.Scanner()
  local name, realm
  pcall(function() if type(UnitName) == "function" then name = UnitName("player") end end)
  pcall(function()
    if type(GetNormalizedRealmName) == "function" then realm = GetNormalizedRealmName() end
    if (not realm or realm == "") and type(GetRealmName) == "function" then realm = (GetRealmName() or ""):gsub("[%s%-]", "") end
  end)
  if type(name) ~= "string" or name == "" then return nil end
  if type(realm) == "string" and realm ~= "" then return name .. "-" .. realm end
  return name
end

function Bridge.InstallId()
  local b = DB()
  if not b then return nil end
  if type(b.installId) ~= "string" then
    b.installId = string.format("dm-%08x%08x", math.random(0, 0x7fffffff), math.random(0, 0x7fffffff))
  end
  return b.installId
end

local function Faction()
  local f
  pcall(function() if type(UnitFactionGroup) == "function" then f = UnitFactionGroup("player") end end)
  return f
end

-- ---------------------------------------------------------------- 1. outbox
local function Outbox()
  local b = DB()
  if not b then return nil end
  if type(b.outbox) ~= "table" then b.outbox = { format = FORMAT, seq = 0, records = {} } end
  local ob = b.outbox
  ob.format, ob.installId = FORMAT, Bridge.InstallId()
  if type(ob.records) ~= "table" then ob.records = {} end
  ob.seq = tonumber(ob.seq) or 0
  return ob
end

local function OnScanDone()
  local b = DB()
  if not b or not b.settings.outbox then return end
  local rec, realm = ns.Store.Realm(false)
  if not rec or (tonumber(rec.scanned) or 0) <= 0 then return end
  local ob = Outbox()
  local id = "scan:" .. tostring(realm) .. ":" .. tostring(rec.scanned)
  local last = ob.records[#ob.records]
  if last and last.id == id then return end
  ob.seq = ob.seq + 1
  ob.records[#ob.records + 1] = { seq = ob.seq, id = id, kind = "scan", realm = realm, faction = Faction(), scanned = rec.scanned,
                                  scanner = Bridge.Scanner(), addon = ns.VERSION, auctions = rec.auctions }
  while #ob.records > HEADERS_MAX do
    table.remove(ob.records, 1)
    ob.dropped = (tonumber(ob.dropped) or 0) + 1
  end
end

local function Ladder(t) if type(t) ~= "table" then return nil end local o = {} for i = 1, #t do o[i] = t[i] end return o end

-- the newest scan of one realm, item by item: only items listed at that scan (their lt is the scan's read time)
local function Summary(items)
  local newest = 0
  for _, e in pairs(items) do if type(e) == "table" and (tonumber(e.lt) or 0) > newest then newest = e.lt end end
  if newest == 0 then return nil, 0 end
  local out, n = {}, 0
  for key, e in pairs(items) do
    local id = tonumber(key)
    if id and type(e) == "table" and e.lt == newest then
      local q
      if type(e.a) == "table" then
        local best
        for d, v in pairs(e.a) do d = tonumber(d) if d and (not best or d > best) then best, q = d, v end end
      end
      local s = { m = e.m, mk = e.mk, n = e.n, q = q, ld = Ladder(e.ld), lx = e.lx, lt = e.lt }
      if type(e.vr) == "table" then
        for vk, v in pairs(e.vr) do
          if type(v) == "table" and v.lt == newest then
            s.vr = s.vr or {}
            s.vr[vk] = { m = v.m, mk = v.mk, n = v.n, ld = Ladder(v.ld), lx = v.lx, lt = v.lt, nm = v.nm }
          end
        end
      end
      out[id] = s
      n = n + 1
    end
  end
  return out, n
end

-- at logout: the newest record of each realm takes its summary; older ones are headers only
function Bridge.FillOutbox()
  local b = DB()
  if not b then return 0 end
  local ob = b.outbox
  if type(ob) ~= "table" or type(ob.records) ~= "table" then return 0 end
  local root = rawget(_G, "DecadesMarketPrices")
  local realms = type(root) == "table" and type(root.realms) == "table" and root.realms or {}
  local newestOf = {}
  for i, r in ipairs(ob.records) do newestOf[r.realm or ""] = i end
  local filled = 0
  for i, r in ipairs(ob.records) do
    local store = realms[r.realm or ""]
    if newestOf[r.realm or ""] == i and type(store) == "table" and tonumber(store.scanned) == tonumber(r.scanned) and type(store.items) == "table" then
      if not r.items then
        r.items, r.count = Summary(store.items)
        filled = filled + 1
      end
      r.superseded = nil
    else
      r.items, r.count = nil, nil
      r.superseded = true
    end
  end
  return filled
end

-- acks = { [installId] = { seq, id } }: drop what the app has stored
local function ApplyAck(acks)
  local b = DB()
  if not b or type(acks) ~= "table" then return 0 end
  local ob = b.outbox
  local mine = Bridge.InstallId()
  local e = mine and acks[mine]
  if type(ob) ~= "table" or type(e) ~= "table" or not PosInt(tonumber(e.seq) or -1) or type(e.id) ~= "string" then return 0 end
  local seq = tonumber(e.seq)
  if seq < 1 or seq > (tonumber(ob.seq) or 0) then b.ackRefused = "seq out of range"; return 0 end
  local match = false
  for _, r in ipairs(ob.records) do if r.seq == seq then match = (r.id == e.id) end end
  if not match and not (type(ob.acked) == "table" and ob.acked.seq == seq and ob.acked.id == e.id) then
    b.ackRefused = "id does not match"
    return 0
  end
  local kept, removed = {}, 0
  for _, r in ipairs(ob.records) do
    if r.seq > seq then kept[#kept + 1] = r else removed = removed + 1 end
  end
  ob.records = kept
  ob.acked = { seq = seq, id = e.id, at = Now() }
  b.ackRefused = nil
  return removed
end

-- ---------------------------------------------------------------- 2. inbox
local inbox = nil      -- { src, generatedAt, realms, board }
local function ValidRealms(realms)
  if type(realms) ~= "table" then return nil end
  for _, r in pairs(realms) do if type(r) == "table" and type(r.items) == "table" then return realms end end
  return nil
end

local function Accept(env, src)
  if type(env) ~= "table" then return false end
  local fmt = tonumber(env.format) or tonumber(env.version)
  local gen = tonumber(env.generatedAt)
  if not fmt or fmt > FORMAT or not gen or gen <= 0 then
    Bridge.lastRefusal = string.format("%s: format %s / generatedAt %s not readable", src, tostring(env.format or env.version), tostring(env.generatedAt))
    return false
  end
  ApplyAck(env.acks)
  local realms = ValidRealms(env.realms)
  local board = type(env.board) == "table" and env.board or nil
  if not realms and not board then return false end
  if inbox and inbox.generatedAt >= gen then return false end
  inbox = { src = src, generatedAt = gen, realms = realms, board = board, at = Now() }
  if ns.Data and ns.Data.ForgetMerge then ns.Data.ForgetMerge() end
  ns.Fire("PRICES_CHANGED")
  return true
end
Bridge.Accept = Accept

local function FromDecades(g)
  if type(g) ~= "table" or type(g.datasets) ~= "table" then return false end
  if type(g.acks) == "table" then ApplyAck(g.acks) end
  local d = g.datasets
  local mp, board = d.market_prices, d.market
  if type(mp) ~= "table" and type(board) ~= "table" then return false end
  return Accept({ format = tonumber(type(mp) == "table" and mp.version) or 1,
                  generatedAt = (type(mp) == "table" and tonumber(mp.generatedAt)) or tonumber(g.generatedAt),
                  realms = type(mp) == "table" and mp.realms or nil, board = type(board) == "table" and board or nil }, "decades")
end

-- ---- 4a. Decades' price file (DecadesGuildOps_Market), behind Decades' own gate
local accessPolicy = false     -- the access dataset carries the app's `policy` block (the app derives market.trends)
local access = nil            -- the features the Decades inbox's `access` dataset lists ({ [key] = true }), nil unseen
local market = { state = "absent" } -- what became of the price file: absent | waiting | noaccess | nopolicy | format | used
-- Decades loads DecadesGuildOps_Market the first time it needs prices and DecadesGuildOps_Data (the inbox, with the
-- `access` dataset) at login: either may come first, and Decades clears both globals once it has taken them. A price
-- file that arrives before access is known is held here (only what we read, never the whole table) and judged when
-- the inbox arrives, so the order of the two loads can never lock a member out.
local pendingMarket = nil

local function NoteAccess(g)
  local d = type(g) == "table" and type(g.datasets) == "table" and g.datasets or nil
  if not d then return end
  local a = d.access
  local held = {}
  if type(a) == "table" and type(a.features) == "table" then
    for _, k in ipairs(a.features) do if type(k) == "string" then held[k] = true end end
  end
  access = held
  accessPolicy = type(a) == "table" and type(a.policy) == "table"
  if pendingMarket then
    local held_file = pendingMarket
    pendingMarket = nil
    local ok, err = pcall(Bridge.FromDecadesMarket, held_file)
    if not ok then ns.Fail("bridge decades market", err) end
  end
end
Bridge.NoteAccess = NoteAccess

function Bridge.PolicyAccepted()
  local s = rawget(_G, "DecadesGuildOpsSettings")
  local gl = type(s) == "table" and type(s.global) == "table" and s.global or nil
  local m = gl and type(gl.market) == "table" and gl.market or nil
  local p = m and m.policy
  if type(p) ~= "table" then return false end
  local v, at = tonumber(p.version), tonumber(p.acceptedAt)
  return (v and PosInt(v) and v >= 1 and at and PosInt(at) and at > 0) and true or false
end

-- Decades' trend gate (MarketAccessLogic.Trends): history and sales are what trends are made of, so they are read only
-- when the policy is accepted and the officers have not suspended the member (an app that sends a `policy` block
-- lists market.trends while the member is in good standing; one that sends none cannot suspend).
function Bridge.TrendsOpen()
  if not Bridge.PolicyAccepted() then return false end
  if accessPolicy then return (access and access["market.trends"]) and true or false end
  return true
end

-- the history string: "dayOffset,mk,low,qty,sold|..." (offset counted back from the file's day) -> records, newest
-- first, or {} when it is not that shape
function Bridge.DecodeMarketHistory(s)
  local out = {}
  if type(s) ~= "string" or s == "" or #s > 4000 then return out end
  for rec in s:gmatch("[^|]+") do
    local f = {}
    for v in (rec .. ","):gmatch("([^,]*),") do f[#f + 1] = v end
    if #f ~= 5 then return {} end
    local off = tonumber(f[1])
    if not off or off % 1 ~= 0 or off < 0 or off > 60 then return {} end
    out[#out + 1] = { off = off, mk = tonumber(f[2]), low = tonumber(f[3]), qty = tonumber(f[4]) }
  end
  table.sort(out, function(a, b) return a.off < b.off end)
  return out
end

-- one item string of the file: "mk,low,qty,n,sold,trend,pct,d1,d7,d30,mom,conf,thin;price:qty/price:qty..."
-- -> mk, low, qty, n, book ({ {price, qty} } ascending), or nil when it is not that shape
function Bridge.DecodeMarketItem(s)
  if type(s) ~= "string" or #s > 4000 then return nil end
  local head, bookText = s:match("^([^;]*);?(.*)$")
  if not head or bookText:find(";", 1, true) then return nil end
  local f = {}
  for v in (head .. ","):gmatch("([^,]*),") do f[#f + 1] = v end
  if #f ~= 13 then return nil end
  local function num(v) if v == "" then return nil end if not v:match("^%-?%d+$") then return false end return tonumber(v) end
  local mk, low, qty, n = num(f[1]), num(f[2]), num(f[3]), num(f[4])
  if mk == false or low == false or qty == false or n == false then return nil end
  local sold = num(f[5])
  if sold == false then sold = nil end
  local book = {}
  if bookText ~= "" then
    for pair in bookText:gmatch("[^/]+") do
      local p, q = pair:match("^(%d+):(%d+)$")
      if not p then return nil end
      book[#book + 1] = { tonumber(p), tonumber(q) }
    end
    table.sort(book, function(a, b) return a[1] < b[1] end)
  end
  return mk, low, qty, n, book, sold
end

local function Good(v) return type(v) == "number" and PosInt(v) and v > 0 end

-- The file holds about 7,000 items, each decoded and given a price ladder. Done in one go that is a hitch inside the
-- game's own load of the file, so it is read MARKET_SLICE items a turn, a turn every MARKET_GAP seconds (a second or
-- so in all, in the background); a newer file or a Reset (marketGen) drops a read still going.
local MARKET_SLICE, MARKET_GAP = 250, 0.05
local marketGen = 0

local function ReadMarket(data, done, withHistory)
  marketGen = marketGen + 1
  local gen = marketGen
  local at = tonumber(data.scannedAt) or tonumber(data.generatedAt) or Now()
  local day = math.floor((at - ns.Data.ScanDay0()) / 86400)
  local items, count = {}, 0
  local last = nil
  local function slice()
    if gen ~= marketGen then return end
    local n = 0
    while n < MARKET_SLICE do
      local id, str = next(data.items, last)
      if id == nil then done(items, count, at) return end
      last = id
      n = n + 1
      local key = tonumber(id) and tostring(tonumber(id)) or nil
      local mk, low, qty, nn, book, soldTenths = Bridge.DecodeMarketItem(str)
      if key and mk ~= nil and Good(low) then
        -- the days before today first, oldest to newest, so today's price is the one the entry ends on
        if withHistory and type(data.history) == "table" then
          local recs = Bridge.DecodeMarketHistory(data.history[tonumber(id)] or data.history[id])
          for i = #recs, 1, -1 do
            local r = recs[i]
            if r.off >= 1 and Good(r.low) then
              ns.Store.SetPrice(items, key, r.low, Good(r.qty) and r.qty or nil, day - r.off, Good(r.mk) and r.mk or nil, nil)
            end
          end
        end
        local e = ns.Store.SetPrice(items, key, low, Good(qty) and qty or nil, day, Good(mk) and mk or nil, (type(nn) == "number" and PosInt(nn)) and nn or nil)
        e.mk = Good(mk) and mk or nil
        e.n = (type(nn) == "number" and PosInt(nn)) and nn or nil
        e.lt = at
        if withHistory and soldTenths and soldTenths > 0 then e.sp = soldTenths / 10 end
        local P, Q, T = {}, {}, {}
        for _, lv in ipairs(book or {}) do
          if #P >= 40 then break end
          if Good(lv[1]) and Good(lv[2]) then P[#P + 1], Q[#Q + 1], T[#T + 1] = lv[1], lv[2], 3 end
        end
        if #P > 0 then
          e.ld, e.lx = ns.Store.BuildLadder({ P = P, Q = Q, T = T, min = P[1], qty = qty, n = nn, tailq = 0, tailt = 3 })
        end
        count = count + 1
      end
    end
    ns.After(MARKET_GAP, slice)
  end
  ns.After(MARKET_GAP, slice)
end

local function FromDecadesMarket(data)
  if type(data) ~= "table" then return false end
  if access == nil then
    -- the inbox has not been read yet: keep what we read and judge it then
    pendingMarket = { format = data.format, items = data.items, history = data.history, generatedAt = data.generatedAt, scannedAt = data.scannedAt, house = data.house }
    market = { state = "waiting" }
    return false
  end
  if not access.market then market = { state = "noaccess" } return false end
  if not Bridge.PolicyAccepted() then market = { state = "nopolicy" } return false end
  if data.format ~= 1 or type(data.items) ~= "table" then market = { state = "format", format = data.format } return false end
  local house, generatedAt = tonumber(data.house), tonumber(data.generatedAt)
  local withHistory = Bridge.TrendsOpen()
  market = { state = "reading", house = house }
  ReadMarket(data, function(items, count, at)
    if count == 0 then market = { state = "format", format = data.format } return end
    market = { state = "used", items = count, at = at, house = house, history = withHistory }
    Accept({ format = 1, generatedAt = generatedAt or at,
             realms = { [ns.Util.RealmKey()] = { generatedAt = at, newestScan = at, items = items } } }, "decades-market")
  end, withHistory)
  return true
end
Bridge.FromDecadesMarket = FromDecadesMarket
function Bridge.MarketFileInfo() return market, access end

local function LoadOwnData()
  local loader = (C_AddOns and C_AddOns.LoadAddOn) or rawget(_G, "LoadAddOn")
  local info = (C_AddOns and C_AddOns.GetAddOnInfo) or rawget(_G, "GetAddOnInfo")
  if type(rawget(_G, "DecadesMarketInbox")) ~= "table" and type(loader) == "function" and type(info) == "function" then
    local ok, name = pcall(info, DATA_ADDON)
    if ok and name then pcall(loader, DATA_ADDON) end
  end
  local g = rawget(_G, "DecadesMarketInbox")
  if type(g) == "table" then Accept(g, "file") end
end
Bridge.LoadOwnData = LoadOwnData

ns.RegisterEvent("ADDON_LOADED", function(_, name)
  if name == DECADES_DATA then
    NoteAccess(rawget(_G, "DecadesGuildOpsInbox"))
    FromDecades(rawget(_G, "DecadesGuildOpsInbox"))
  end
  -- this fires inside Decades' own LoadAddOn, before it clears the global
  if name == DECADES_MARKET then
    local ok, err = pcall(FromDecadesMarket, rawget(_G, "DecadesGuildOpsMarket"))
    if not ok then ns.Fail("bridge decades market", err) end
  end
  if name == DATA_ADDON and type(rawget(_G, "DecadesMarketInbox")) == "table" then Accept(rawget(_G, "DecadesMarketInbox"), "file") end
end)

function Bridge.GuildTable(ungated)
  if not inbox or not inbox.realms then return nil end
  -- the inbox is whole-file, newest wins: when it is Decades' gated price file there is nothing ungated in it
  if ungated and inbox.src == "decades-market" then return nil end
  local r = inbox.realms[ns.Util.RealmKey()]
  return type(r) == "table" and type(r.items) == "table" and next(r.items) ~= nil and r.items or nil
end
function Bridge.Board() return inbox and inbox.board or nil end
-- how many Decades' guild scans see sold a day, only from its price file
function Bridge.SoldPerDay(id)
  if not inbox or inbox.src ~= "decades-market" or not inbox.realms then return nil end
  local r = inbox.realms[ns.Util.RealmKey()]
  local e = type(r) == "table" and type(r.items) == "table" and r.items[tostring(tonumber(id) or "")] or nil
  local v = type(e) == "table" and tonumber(e.sp) or nil
  return v and v > 0 and v or nil
end

function Bridge.InboxInfo()
  if not inbox then return nil end
  local r = inbox.realms and inbox.realms[ns.Util.RealmKey()]
  local info = { src = inbox.src, generatedAt = inbox.generatedAt, ageH = (Now() - inbox.generatedAt) / 3600, board = inbox.board ~= nil }
  if type(r) == "table" then
    info.scanners, info.scans = tonumber(r.scanners), tonumber(r.scans)
    info.newestScan, info.lastCompleteScan = tonumber(r.newestScan), tonumber(r.lastCompleteScan)
    local n = 0
    if type(r.items) == "table" then for _ in pairs(r.items) do n = n + 1 end end
    info.items = n
  end
  return info
end

-- ---------------------------------------------------------------- 3. guild channel
local C = { queue = {}, pumping = false, scans = {}, notes = {}, nNotes = 0, sent = 0, heard = 0, refused = 0 }

local function Chat() local c = rawget(_G, "C_ChatInfo") return type(c) == "table" and c or nil end
local function InGuild()
  local ok, g = pcall(function() return type(IsInGuild) == "function" and IsInGuild() end)
  return ok and g and true or false
end

local function RegisterPrefix()
  local c = Chat()
  if c and type(c.RegisterAddonMessagePrefix) == "function" then pcall(c.RegisterAddonMessagePrefix, PREFIX) end
end
RegisterPrefix()

local function Pump()
  if C.pumping then return end
  local msg = table.remove(C.queue, 1)
  if not msg then return end
  local c = Chat()
  if c and type(c.SendAddonMessage) == "function" and InGuild() then
    local ok = pcall(c.SendAddonMessage, PREFIX, msg, "GUILD")
    if ok then C.sent = C.sent + 1 end
  end
  if #C.queue > 0 then
    C.pumping = true
    ns.After(SEND_GAP, function() C.pumping = false; Pump() end)
  end
end
local function Send(msg) C.queue[#C.queue + 1] = msg; Pump() end

local function Share()
  local b = DB()
  if not b or not b.settings.share or not InGuild() then return end
  local rec = ns.Store.Realm(false)
  if not rec or type(rec.items) ~= "table" then return end
  local newest, count = 0, 0
  for _, e in pairs(rec.items) do if type(e) == "table" and (tonumber(e.lt) or 0) > newest then newest = e.lt end end
  local moved = {}
  for key, e in pairs(rec.items) do
    local id = tonumber(key)
    if id and type(e) == "table" and e.lt == newest then
      count = count + 1
      local mk, m = tonumber(e.mk), tonumber(e.m)
      if mk and m and mk >= SHARE_MIN_PRICE and PosInt(mk) and PosInt(m) then
        local last = tonumber(b.shared[key])
        local move = last and last > 0 and math.abs(mk - last) / last or 1
        if move >= SHARE_MOVE then moved[#moved + 1] = { id = id, m = m, mk = mk, move = move } end
      end
    end
  end
  Send(string.format("S1|%d|%d|%d", rec.scanned or 0, count, rec.auctions or 0))
  table.sort(moved, function(a, x) if a.move ~= x.move then return a.move > x.move end return a.id < x.id end)
  local head = string.format("P1|%d|", rec.scanned or 0)
  local cur = head
  for i = 1, math.min(#moved, SHARE_MAX) do
    local x = moved[i]
    local part = string.format("%d,%d,%d;", x.id, x.m, x.mk)
    if #cur + #part > MSG_MAX then Send(cur); cur = head end
    cur = cur .. part
    b.shared[tostring(x.id)] = x.mk
  end
  if cur ~= head then Send(cur) end
end
Bridge.Share = Share

local function Me()
  local s = Bridge.Scanner()
  return s
end

local function SameSender(sender, me)
  if type(sender) ~= "string" or type(me) ~= "string" then return false end
  if sender == me then return true end
  local short = me:match("^([^%-]+)")
  return sender == short
end

function Bridge.IsMe(sender) return SameSender(sender, Me()) end

-- O1 parts of one sender, until the last arrives: [sender] = { t, n, got, parts = {} }
local orderParts = {}

local function ReceiveOrders(sender, t, rest)
  local i, n, body = rest:match("^(%d+)/(%d+)|([%d:;]*)$")
  i, n = tonumber(i), tonumber(n)
  if not i or not n or n < 1 or n > 8 or i < 1 or i > n then return false end
  local p = orderParts[sender]
  if not p or p.t ~= t then p = { t = t, n = n, got = 0, parts = {} }; orderParts[sender] = p end
  if p.n ~= n then orderParts[sender] = nil; return false end
  if not p.parts[i] then p.parts[i] = body; p.got = p.got + 1 end
  if p.got < n then return true end
  orderParts[sender] = nil
  local list = {}
  for k = 1, n do if p.parts[k] ~= "" then list[#list + 1] = p.parts[k] end end
  local orders = ns.DecadesBook and ns.DecadesBook.ParseOrders(table.concat(list, ";"), Now())
  if not orders then return false end
  ns.DecadesBook.Put("standalone", sender, orders)
  return true
end

local function Receive(text, sender)
  if type(text) ~= "string" or #text > 255 or type(sender) ~= "string" or SameSender(sender, Me()) then return end
  local kind, scanned, rest = text:match("^(%u%d)|(%d+)|(.*)$")
  scanned = tonumber(scanned)
  local now = Now()
  if not kind or not scanned or scanned > now + 300 or scanned < now - 86400 then C.refused = C.refused + 1 return end
  C.heard = C.heard + 1
  if kind == "S1" then
    local items, auctions = rest:match("^(%d+)|(%d+)$")
    C.scans[sender] = { scanned = scanned, items = tonumber(items), auctions = tonumber(auctions), heard = now }
  elseif kind == "O1" then
    if not ReceiveOrders(sender, scanned, rest) then C.refused = C.refused + 1 end
  elseif kind == "P1" then
    for id, m, mk in rest:gmatch("(%d+),(%d+),(%d+);") do
      id, m, mk = tonumber(id), tonumber(m), tonumber(mk)
      if id and PosInt(m) and PosInt(mk) and m > 0 and mk > 0 then
        local old = C.notes[id]
        if not old then
          if C.nNotes >= NOTES_MAX then break end
          C.nNotes = C.nNotes + 1
        end
        if not old or old.t <= scanned then C.notes[id] = { m = m, mk = mk, t = scanned, by = sender } end
      end
    end
  else
    C.refused = C.refused + 1
  end
end
Bridge.Receive = Receive

ns.RegisterEvent("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
  if prefix == PREFIX and channel == "GUILD" then Receive(text, sender) end
end)

-- ---- 4b. our own listings (O1)
-- Ledger.lua hands us each complete owned list: { auctionID, id, quantity, unit, sold, left }
function Bridge.NoteOwned(list)
  local b = DB()
  local me = Me()
  if not b or not me or type(list) ~= "table" then return end
  local now = Now()
  local orders = {}
  for _, a in ipairs(list) do
    if not a.sold and Good(a.unit) and Good(a.quantity) and tonumber(a.id) then
      local left = tonumber(a.left)
      if not left or left <= 0 then left = LISTING_HOURS * 3600 end
      orders[#orders + 1] = { item = tonumber(a.id), unit = a.unit, qty = a.quantity, expiresAt = now + math.floor(left) }
    end
  end
  if type(b.own) ~= "table" then b.own = {} end
  b.own[me] = { at = now, orders = orders }
  Bridge.ScheduleOrders(0)
end

local function OwnOrders()
  local b = DB()
  local me = Me()
  local rec = b and me and type(b.own) == "table" and b.own[me] or nil
  if type(rec) ~= "table" or type(rec.orders) ~= "table" then return {} end
  local now, kept = Now(), {}
  for _, o in ipairs(rec.orders) do if tonumber(o.expiresAt) and o.expiresAt > now then kept[#kept + 1] = o end end
  return kept
end
Bridge.OwnOrders = OwnOrders

-- what the set is, without the end times (each owned list recomputes them from the client's time left)
local function Signature(orders)
  local parts = {}
  for _, o in ipairs(orders) do parts[#parts + 1] = string.format("%d:%d:%d", o.item, o.unit, o.qty) end
  table.sort(parts)
  return table.concat(parts, ";")
end

-- the O1 messages for a set of orders, each under MSG_MAX
function Bridge.OrderMessages(orders, now)
  now = now or Now()
  local text = ns.DecadesBook.EncodeOrders(orders, now)
  local chunks, cur = {}, ""
  local room = MSG_MAX - #string.format("O1|%d|8/8|", now)
  for part in text:gmatch("[^;]+") do
    if cur ~= "" and #cur + 1 + #part > room then chunks[#chunks + 1] = cur; cur = "" end
    cur = (cur == "") and part or (cur .. ";" .. part)
  end
  if cur ~= "" or #chunks == 0 then chunks[#chunks + 1] = cur end
  while #chunks > 8 do table.remove(chunks) end
  local out = {}
  for i, c in ipairs(chunks) do out[i] = string.format("O1|%d|%d/%d|%s", now, i, #chunks, c) end
  return out
end

local orderState = { sentSig = nil, sentAt = 0, timer = false, sentEver = false, sends = 0 }

-- sends our set when it changed (force: whatever it is). Nothing is said while we have never listed anything.
function Bridge.SendOrders(force)
  local b = DB()
  if not b or not b.settings.share or not InGuild() then return false end
  local orders = OwnOrders()
  local sig = Signature(orders)
  if not force and sig == orderState.sentSig then return false end
  if #orders == 0 and not orderState.sentEver then orderState.sentSig = sig return false end
  local now = Now()
  for _, m in ipairs(Bridge.OrderMessages(orders, now)) do Send(m) end
  orderState.sentSig, orderState.sentAt = sig, now
  orderState.sentEver = orderState.sentEver or #orders > 0
  orderState.sends = orderState.sends + 1
  return true
end

function Bridge.ScheduleOrders(delay, force)
  if orderState.timer then return end
  local wait = math.max(delay or 0, ORDERS_GAP - (Now() - orderState.sentAt))
  orderState.timer = true
  ns.After(wait, function()
    orderState.timer = false
    local ok, err = pcall(Bridge.SendOrders, force)
    if not ok then ns.Fail("bridge orders", err) end
  end)
end

-- while we list something: say it again now and then, for guildmates who logged in since
function Bridge.RefreshOrders()
  if #OwnOrders() > 0 then pcall(Bridge.SendOrders, true) end
  ns.After(ORDERS_REFRESH, Bridge.RefreshOrders)
end

-- Bridge.GuildNote(id) -> { m, mk, t, by } when a guildmate shared a price newer than our own scan of the item
function Bridge.GuildNote(id)
  id = tonumber(id)
  local n = id and C.notes[id]
  if not n or Now() - n.t > NOTE_KEEP then return nil end
  local items = ns.Store.Items()
  local e = items and items[tostring(id)]
  if type(e) == "table" and (tonumber(e.lt) or 0) >= n.t then return nil end
  return n
end

-- Bridge.GuildScanFresh() -> who, ageSeconds when a guildmate's complete scan is under 15 minutes old and our own
-- scan is under 12 hours old (so an automatic scan can wait); nil otherwise
function Bridge.GuildScanFresh()
  local now = Now()
  local rec = ns.Store.Realm(false)
  local own = rec and tonumber(rec.scanned) or 0
  if own <= 0 or now - own > OWN_STALE then return nil end
  local bestWho, bestT
  for who, s in pairs(C.scans) do
    if s.scanned > own and (not bestT or s.scanned > bestT) then bestWho, bestT = who, s.scanned end
  end
  local info = Bridge.InboxInfo()
  local lc = info and info.lastCompleteScan
  if lc and lc > own and (not bestT or lc > bestT) then bestWho, bestT = "the guild's pooled scans", lc end
  if bestT and now - bestT < SCAN_FRESH then return bestWho, now - bestT end
  return nil
end

function Bridge.GuildInfo()
  local n = 0
  for _ in pairs(C.scans) do n = n + 1 end
  return { sent = C.sent, heard = C.heard, refused = C.refused, notes = C.nNotes, scanners = n, queued = #C.queue, scans = C.scans }
end

-- for the tests
function Bridge.Reset()
  inbox = nil
  access, accessPolicy, market, pendingMarket = nil, false, { state = "absent" }, nil
  marketGen = marketGen + 1
  orderParts = {}
  orderState = { sentSig = nil, sentAt = 0, timer = false, sentEver = false, sends = 0 }
  if ns.DecadesBook then ns.DecadesBook.Reset() end
  C.queue, C.pumping, C.scans, C.notes, C.nNotes, C.sent, C.heard, C.refused = {}, false, {}, {}, 0, 0, 0, 0
end

-- ---------------------------------------------------------------- wiring
ns.On("SCAN_STATE", function(phase)
  if phase ~= "done" then return end
  local ok, err = pcall(OnScanDone)
  if not ok then ns.Fail("bridge outbox", err) end
  ok, err = pcall(Share)
  if not ok then ns.Fail("bridge share", err) end
end)
ns.On("DB_READY", function()
  Bridge.InstallId()
  RegisterPrefix()
  local ok, err = pcall(LoadOwnData)
  if not ok then ns.Fail("bridge inbox", err) end
  -- Decades may have loaded its data addon before us: its inbox global is still there until it takes it
  if type(rawget(_G, "DecadesGuildOpsInbox")) == "table" then
    pcall(NoteAccess, rawget(_G, "DecadesGuildOpsInbox"))
    pcall(FromDecades, rawget(_G, "DecadesGuildOpsInbox"))
  end
  if type(rawget(_G, "DecadesGuildOpsMarket")) == "table" then pcall(FromDecadesMarket, rawget(_G, "DecadesGuildOpsMarket")) end
  Bridge.ScheduleOrders(30 + math.random() * 60, true)
  ns.After(ORDERS_REFRESH, Bridge.RefreshOrders)
end)
ns.RegisterEvent("PLAYER_LOGOUT", function()
  local b = DB()
  if not b or not b.settings.outbox then return end
  local ok, err = pcall(Bridge.FillOutbox)
  if not ok then ns.Fail("bridge outbox fill", err) end
end)

local function Ago(sec)
  sec = math.max(0, math.floor(sec or 0))
  if sec < 120 then return sec .. "s" end
  if sec < 7200 then return math.floor(sec / 60) .. "m" end
  return string.format("%.1fh", sec / 3600)
end

ns.RegisterSlash("decades", function(rest)
  local b = DB()
  if not b then ns.Print("Not ready yet.") return end
  local w1, w2 = string.lower(rest or ""):match("^%s*(%S*)%s*(%S*)")
  if (w1 == "share" or w1 == "outbox") and (w2 == "on" or w2 == "off") then b.settings[w1] = (w2 == "on") end
  local now = Now()
  local info = Bridge.InboxInfo()
  if info then
    ns.Print(string.format("Decades inbox (%s): generated %s ago%s%s.", info.src == "file" and DATA_ADDON or "the Decades inbox", Ago(now - info.generatedAt),
      info.items and string.format("; %d guild-priced items from %s scanner(s), newest scan %s ago", info.items, tostring(info.scanners or "?"),
        info.newestScan and Ago(now - info.newestScan) or "?") or "; no prices for this realm",
      info.board and "; carries a board" or ""))
  else
    ns.Print("Decades inbox: nothing received yet (the Decades app writes it" .. (Bridge.lastRefusal and ("; last refusal: " .. Bridge.lastRefusal) or "") .. ").")
  end
  local ob = b.outbox
  local pending = type(ob) == "table" and type(ob.records) == "table" and #ob.records or 0
  ns.Print(string.format("Outbox %s: %d scan record(s) waiting for the app%s%s. Install id %s.", b.settings.outbox and "on" or "off", pending,
    type(ob) == "table" and type(ob.acked) == "table" and string.format("; last acknowledged #%d %s ago", ob.acked.seq, Ago(now - (ob.acked.at or now))) or "",
    b.ackRefused and ("; an acknowledgement was refused: " .. b.ackRefused) or "", tostring(Bridge.InstallId())))
  local g = Bridge.GuildInfo()
  local who, age = Bridge.GuildScanFresh()
  ns.Print(string.format("Guild channel %s: %d message(s) sent, %d heard (%d refused), %d shared prices, %d guildmate scan(s) heard%s.",
    b.settings.share and "on" or "off", g.sent, g.heard, g.refused, g.notes, g.scanners,
    who and string.format("; %s scanned %s ago, so the automatic scan waits", who, Ago(age)) or ""))
  local mf = market
  local mtext = ({ absent = "not on this PC", waiting = "present; waiting for the Decades inbox to say whether this account has Market access", reading = "being read in the background", noaccess = "present, but Decades has not given this account Market access, so it is not read",
    nopolicy = "present, but the Decades Market Policy is not accepted on this account (accept it in Decades), so it is not read",
    format = "present in a format this version cannot read" })[mf.state]
  if mf.state == "used" then mtext = string.format("used: %d items, scanned %s ago%s", mf.items or 0, Ago(now - (mf.at or now)), mf.house and (", auction house " .. mf.house) or "") .. (mf.history and "; with its price history and sales" or "; current prices only (the history and sales need the policy and good standing)") end
  ns.Print("Decades price file (" .. DECADES_MARKET .. "): " .. tostring(mtext) .. ".")
  local bk = ns.DecadesBook and ns.DecadesBook.Info()
  if bk then
    ns.Print(string.format("Guild order book: %d Decades member(s) and %d Decades Market user(s) listing %d order(s); %d Decades order message(s) read, %d refused%s%s. We list %d order(s) (sent %d time(s)).",
      bk.decades, bk.standalone, bk.orders, bk.taken, bk.refused, bk.lastWhy and (" (last: " .. bk.lastWhy .. ")") or "",
      bk.libs and "" or "; the decoding libraries are missing", #OwnOrders(), orderState.sends))
  end
  ns.Print("/dm decades share on|off, /dm decades outbox on|off")
end, "decades [share|outbox on|off] - what this addon exchanges with the Decades app and the guild")
