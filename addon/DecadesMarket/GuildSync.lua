-- GuildSync.lua -- 2.16.0. The guild addon and this one already share a client: its saved
-- variables are the channel (DecadesGuildOpsCache, DecadesGuildOpsSettings), the same way
-- Bridge.lua reads its price file. This keeps three lists together.
--
--   Guild needs   officer list "guild_need" (a count, or 1 when the need is open-ended) and
--                 "bank_target" (the stock target). A send need wins when both name an item.
--                 They become the shopping list "Guild needs", and they are watched.
--   Watch         market.watch and our watchlist. An item on either side is on both.
--                 Taking one off does not take it off the other: each side keeps what it added.
--   Buy list      market.buyList. Their own lines (any source but "dm") become the shopping
--                 list "Buy list". Our shopping lists, including Guild needs, are written back
--                 as source "dm" so their Buy next can buy them. Their other sources are left
--                 as they are. The Buy panel is unchanged.
--
-- Their buy list is re-read when the saved table changes (MarketBuy.lua). Their watch list
-- already re-reads. Nothing here posts a guild need: that list is council-only and is not ours
-- to add to.
local ADDON, ns = ...
local Tools = ns.Tools
local I = Tools.I

local NEEDS = "Guild needs"
local BUY = "Buy list"
local DM = "dm"
local BUSY = false

local function whole(v, least)
  v = tonumber(v)
  if v == nil or v ~= v or v ~= math.floor(v) or v < (least or 0) or v > 100000 then return nil end
  return v
end

local function settings()
  local s = rawget(_G, "DecadesGuildOpsSettings")
  return type(s) == "table" and s or nil
end

local function cache()
  local c = rawget(_G, "DecadesGuildOpsCache")
  return type(c) == "table" and c or nil
end

local function priceOf(id)
  local p = ns.Data and ns.Data.Price and ns.Data.Price(id)
  if whole(p, 1) then return whole(p, 1) end
  local book = I.Book and I.Book(id)
  if type(book) == "table" and whole(book.market, 1) then return whole(book.market, 1) end
  if type(book) == "table" and whole(book.cheapest, 1) then return whole(book.cheapest, 1) end
  return nil
end

-- id -> { qty, kind } from the officer lists. A deleted entry is skipped. A send need beats a bank target.
local function readNeeds()
  local c = cache()
  local lists = c and c.officerLists
  local out = {}
  if type(lists) ~= "table" then return out end
  local function take(section, kind, field)
    local block = lists[section]
    if type(block) ~= "table" then return end
    for _, guild in pairs(block) do
      if type(guild) == "table" then
        for _, e in pairs(guild) do
          if type(e) == "table" and e.del ~= true then
            local id = whole(e.name, 1)
            local qty = kind == "send" and (whole(e.n, 1) or 1) or whole(e[field], 1)
            if id and qty then
              local cur = out[id]
              if not cur or (kind == "send" and cur.kind ~= "send") then
                out[id] = { qty = qty, kind = kind }
              elseif cur.kind == kind and qty > cur.qty then
                cur.qty = qty
              end
            end
          end
        end
      end
    end
  end
  take("bank_target", "bank", "target")
  take("guild_need", "send", "n")
  return out
end

local function marketOf(root)
  if type(root) ~= "table" then return nil end
  if type(root.market) ~= "table" then root.market = {} end
  return root.market
end

-- Where their watch and buy list are saved: the character's market table when it already has
-- the value, otherwise the account-wide one. Their Settings:Get reads the character first.
local function watchMarket(s)
  local guid
  pcall(function() if type(UnitGUID) == "function" then guid = UnitGUID("player") end end)
  local own = guid and type(s.chars) == "table" and s.chars[guid]
  if type(own) == "table" and type(own.market) == "table" and type(own.market.watch) == "table" then
    return own.market
  end
  return marketOf(s.global)
end

local function buyMarket(s)
  local guid
  pcall(function() if type(UnitGUID) == "function" then guid = UnitGUID("player") end end)
  local own = guid and type(s.chars) == "table" and s.chars[guid]
  if type(own) == "table" and type(own.market) == "table" and type(own.market.buyList) == "table" then
    return own.market
  end
  return marketOf(s.global)
end

local function readWatch(market)
  local set = {}
  local arr = type(market) == "table" and market.watch or nil
  if type(arr) ~= "table" then return set end
  for _, rec in ipairs(arr) do
    local id = type(rec) == "table" and whole(rec.id, 1) or nil
    if id then set[id] = whole(rec.at, 0) or 0 end
  end
  return set
end

local function lists()
  local st = I.State()
  return st and st.lists or nil
end

local function findItem(list, id)
  if not list then return nil end
  for _, it in ipairs(list.items) do
    if it.id == id then return it end
  end
end

local function stamp(name, id, src)
  local list = lists() and lists()[name]
  local it = findItem(list, id)
  if it then it.src = src end
end

-- Puts the line on the named list. Keeps a cap the player already set. qty follows the source.
local function ensure(name, id, qty, maxp, src)
  qty = whole(qty, 1)
  if not qty then return false end
  local L = lists()
  if not L then return false end
  local it = findItem(L[name], id)
  local cap = it and whole(it.max, 1) or nil
  if not cap then cap = whole(maxp, 1) or priceOf(id) end
  if not cap then return false end
  if not L[name] then
    local made = Tools.ListCreate(name)
    if not made or not made.ok then return false end
  end
  if it and it.qty == qty and it.max == cap and it.src == src then return true end
  local r = Tools.ListSet(name, id, qty, cap)
  if not r or not r.ok then return false end
  stamp(name, id, src)
  return true
end

local function dropMissing(name, src, keep)
  local list = lists() and lists()[name]
  if not list then return 0 end
  local gone = {}
  for _, it in ipairs(list.items) do
    if it.src == src and not keep[it.id] then gone[#gone + 1] = it.id end
  end
  for _, id in ipairs(gone) do Tools.ListRemove(name, id) end
  return #gone
end

local function watchOurs()
  local set = {}
  if not (ns.db and type(ns.db.watch) == "table") then return set end
  for id, e in pairs(ns.db.watch) do
    id = whole(id, 1)
    if id and type(e) == "table" then set[id] = e end
  end
  return set
end

-- Our shopping lines that should show on their buy list. The "Buy list" mirror is theirs already.
local function shopWant()
  local want = {}
  local L = lists()
  if not L then return want end
  for name, list in pairs(L) do
    if name ~= BUY and type(list) == "table" and type(list.items) == "table" then
      for _, it in ipairs(list.items) do
        local id, qty, maxp = whole(it.id, 1), whole(it.qty, 1), whole(it.max, 1)
        if id and qty and maxp then
          local w = want[id]
          if not w then want[id] = { qty = qty, max = maxp }
          else w.qty, w.max = math.min(100000, w.qty + qty), math.max(w.max, maxp) end
        end
      end
    end
  end
  return want
end

local function otherSources(src)
  local n, other = 0, false
  if type(src) ~= "table" then return 0, false end
  for k, v in pairs(src) do
    v = whole(v, 1)
    if v and k ~= DM then n, other = n + v, true
    elseif v and k == DM then n = n end
  end
  return n, other
end

local function buySig(lines)
  local parts = {}
  for _, line in ipairs(lines or {}) do
    local bits = {}
    if type(line.src) == "table" then
      for k, v in pairs(line.src) do bits[#bits + 1] = tostring(k) .. "=" .. tostring(v) end
    end
    table.sort(bits)
    parts[#parts + 1] = table.concat({ tostring(line.id), table.concat(bits, ","), tostring(line.qty), tostring(line.max), tostring(line.exp) }, ":")
  end
  table.sort(parts)
  return table.concat(parts, "|")
end

local function mergeBuy(market, want)
  if type(market) ~= "table" then return 0 end
  local list = market.buyList
  if type(list) ~= "table" then list = { v = 1, lines = {}, recipes = {} } end
  if type(list.lines) ~= "table" then list.lines = {} end
  local oldSig = buySig(list.lines)
  local byId = {}
  for _, line in ipairs(list.lines) do
    local id = type(line) == "table" and whole(line.id, 1) or nil
    if id then byId[id] = line end
  end
  for id, w in pairs(want) do
    local line = byId[id]
    if not line then
      if #list.lines < 60 then
        line = { id = id, src = { [DM] = w.qty }, exp = w.max, qty = w.qty, max = w.max, at = time() }
        list.lines[#list.lines + 1] = line
        byId[id] = line
      end
    elseif type(line) == "table" then
      if type(line.src) ~= "table" then line.src = {} end
      line.src[DM] = w.qty
      if not whole(line.exp, 1) then line.exp = w.max end
      if not whole(line.max, 1) then line.max = w.max end
      local _, other = otherSources(line.src)
      if not other then line.qty = w.qty end
    end
  end
  local kept = {}
  for _, line in ipairs(list.lines) do
    local id = type(line) == "table" and whole(line.id, 1) or nil
    if type(line) == "table" and type(line.src) == "table" and id and not want[id] then line.src[DM] = nil end
    if type(line) == "table" and type(line.src) == "table" and next(line.src) then kept[#kept + 1] = line end
  end
  if buySig(kept) == oldSig then return 0 end
  market.buyList = { v = list.v or 1, lines = kept, recipes = type(list.recipes) == "table" and list.recipes or {},
    pending = list.pending, deals = list.deals, raise = list.raise }
  return #kept
end

local function pullBuy(market)
  local list = type(market) == "table" and market.buyList or nil
  local keep = {}
  local n = 0
  if type(list) == "table" and type(list.lines) == "table" then
    for _, line in ipairs(list.lines) do
      local id = type(line) == "table" and whole(line.id, 1) or nil
      local qty = id and otherSources(line.src) or 0
      if id and qty > 0 then
        local cap = whole(line.max, 1) or whole(line.exp, 1) or priceOf(id)
        if ensure(BUY, id, qty, cap, "guildbuy") then keep[id], n = true, n + 1 end
      end
    end
  end
  dropMissing(BUY, "guildbuy", keep)
  return n
end

local function unionWatch(market, needs)
  if type(market) ~= "table" or not (ns.db and type(ns.db.watch) == "table") then return 0 end
  local theirs = readWatch(market)
  local added = 0
  for id in pairs(needs) do
    if not ns.Watch.Has(id) then
      if ns.Watch.Add(id) then
        local e = ns.db.watch[id]
        if e then e.sync = "guild" end
        added = added + 1
      end
    end
  end
  for id in pairs(theirs) do
    if not ns.Watch.Has(id) then
      if ns.Watch.Add(id) then
        local e = ns.db.watch[id]
        if e then e.sync = "guild" end
        added = added + 1
      end
    end
  end
  local ids, have = {}, {}
  for id in pairs(watchOurs()) do ids[#ids + 1] = id; have[id] = true end
  table.sort(ids)
  local same = true
  local arr = type(market.watch) == "table" and market.watch or {}
  if #arr ~= #ids then same = false end
  for i, id in ipairs(ids) do
    local rec = arr[i]
    if type(rec) ~= "table" or whole(rec.id, 1) ~= id then same = false end
  end
  for id in pairs(theirs) do if not have[id] then same = false end end
  if same then return added end
  local out = {}
  for _, id in ipairs(ids) do
    local e = ns.db.watch[id]
    out[#out + 1] = { id = id, at = (type(e) == "table" and whole(e.added, 0)) or theirs[id] or time() }
  end
  market.watch = out
  return added
end

local function snapshot(needs, want)
  local db = ns.db
  if type(db) ~= "table" then return end
  if type(db.bridge) ~= "table" then db.bridge = {} end
  local watch = {}
  for id, e in pairs(watchOurs()) do
    watch[#watch + 1] = { id = id, below = e.below, above = e.above }
  end
  table.sort(watch, function(a, b) return a.id < b.id end)
  local shop = {}
  for id, w in pairs(want) do shop[#shop + 1] = { id = id, qty = w.qty, max = w.max } end
  table.sort(shop, function(a, b) return a.id < b.id end)
  local needRows = {}
  for id, n in pairs(needs) do needRows[#needRows + 1] = { id = id, qty = n.qty, kind = n.kind } end
  table.sort(needRows, function(a, b) return a.id < b.id end)
  db.bridge.lists = { at = time(), watch = watch, shop = shop, needs = needRows }
end

-- Tools.GuildSync() -> { ok, needs, watched, buy }. Safe to call when the guild addon is not loaded:
-- nothing of ours is removed. Called on login, after a list or watch change, and on a timer.
function Tools.GuildSync()
  if BUSY then return { ok = true, skipped = true } end
  BUSY = true
  local result = { ok = true, needs = 0, watched = 0, buy = 0 }
  local ok, err = pcall(function()
    local needs = readNeeds()
    local keep = {}
    for id, n in pairs(needs) do
      if ensure(NEEDS, id, n.qty, nil, "guild") then keep[id], result.needs = true, result.needs + 1 end
    end
    dropMissing(NEEDS, "guild", keep)
    local s = settings()
    if s and type(s.global) ~= "table" then s.global = {} end
    if s then
      local wm = watchMarket(s)
      if wm then result.watched = unionWatch(wm, needs) end
      local want = shopWant()
      local bm = buyMarket(s)
      if bm then
        mergeBuy(bm, want)
        result.buy = pullBuy(bm)
      end
      snapshot(needs, want)
    else
      snapshot(needs, shopWant())
    end
  end)
  BUSY = false
  if not ok then
    ns.Fail("guild sync", err)
    return { ok = false, reason = tostring(err) }
  end
  return result
end

I.Slash("sync", function()
  local r = Tools.GuildSync()
  if not r or not r.ok then
    ns.Print("Guild sync failed" .. (r and r.reason and (": " .. r.reason) or "."))
    return
  end
  ns.Print(string.format("Guild sync: %d guild need(s) on the shopping list, %d watch(es) added, %d of their buy-list line(s) here.",
    r.needs or 0, r.watched or 0, r.buy or 0))
end, "sync - guild needs, the watchlist and the buy list")

ns.RegisterEvent("TOOLS_CHANGED", function() Tools.GuildSync() end)
ns.RegisterEvent("WATCH_CHANGED", function() Tools.GuildSync() end)
ns.RegisterEvent("PLAYER_LOGIN", function() ns.After(2, function() Tools.GuildSync() end) end)
if C_Timer and C_Timer.NewTicker then
  pcall(C_Timer.NewTicker, 30, function() Tools.GuildSync() end)
end
