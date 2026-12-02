-- Core.lua -- namespace, SavedVariables, message bus, event hub, slash router, Util.
-- Plain Lua 5.1, no libs. Every other file talks to this one through `ns`.
local ADDON, ns = ...
ns = ns or {}

ns.VERSION = "2.22.1"
ns.ADDON = ADDON or "DecadesMarket"

local PREFIX = "|cff33ff99Decades Market|r "

-- ---------------------------------------------------------------- print
function ns.Print(msg)
  if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. tostring(msg))
  end
end

-- Handler failures never reach the player as a Lua error popup. They are kept
-- in ns.errors (newest last, capped) and the first few are echoed to chat.
ns.errors = {}
local echoed = 0
local function Fail(where, err)
  local list = ns.errors
  list[#list + 1] = tostring(where) .. ": " .. tostring(err)
  if #list > 30 then table.remove(list, 1) end
  if echoed < 5 then
    echoed = echoed + 1
    ns.Print("|cffff6060error|r in " .. tostring(where) .. ": " .. tostring(err))
  end
end
ns.Fail = Fail

-- ---------------------------------------------------------------- message bus
local listeners = {}

function ns.On(msg, fn)
  if type(fn) ~= "function" then return end
  local list = listeners[msg]
  if not list then list = {}; listeners[msg] = list end
  list[#list + 1] = fn
end

function ns.Fire(msg, ...)
  local list = listeners[msg]
  if not list then return end
  -- iterate a copy so a handler registering another handler is safe
  local copy = {}
  for i = 1, #list do copy[i] = list[i] end
  for i = 1, #copy do
    local ok, err = pcall(copy[i], ...)
    if not ok then Fail("message " .. tostring(msg), err) end
  end
end

-- ---------------------------------------------------------------- game events
local eventFrame = CreateFrame("Frame", "DecadesMarketCoreFrame")
local handlers = {}
local registered = {}

eventFrame:SetScript("OnEvent", function(_, event, ...)
  local list = handlers[event]
  if not list then return end
  local copy = {}
  for i = 1, #list do copy[i] = list[i] end
  for i = 1, #copy do
    local ok, err = pcall(copy[i], event, ...)
    if not ok then Fail("event " .. tostring(event), err) end
  end
end)

function ns.RegisterEvent(event, fn)
  if type(event) ~= "string" or type(fn) ~= "function" then return false end
  local list = handlers[event]
  if not list then list = {}; handlers[event] = list end
  list[#list + 1] = fn
  if not registered[event] then
    -- an event name this client does not know raises; degrade instead of throwing
    local ok = pcall(eventFrame.RegisterEvent, eventFrame, event)
    registered[event] = ok and true or false
  end
  return registered[event]
end

-- ---------------------------------------------------------------- timers
function ns.After(seconds, fn)
  if type(fn) ~= "function" then return end
  local function safe()
    local ok, err = pcall(fn)
    if not ok then Fail("timer", err) end
  end
  if C_Timer and C_Timer.After then
    local ok = pcall(C_Timer.After, tonumber(seconds) or 0, safe)
    if ok then return end
  end
  safe()
end

-- ---------------------------------------------------------------- Util
local Util = {}
ns.Util = Util

local function Colored(hex, text) return "|cff" .. hex .. text .. "|r" end

function Util.FormatMoney(copper)
  local n = tonumber(copper)
  if not n then return "?" end
  local neg = n < 0
  if neg then n = -n end
  n = math.floor(n + 0.0001)
  local g = math.floor(n / 10000)
  local s = math.floor((n % 10000) / 100)
  local c = n % 100
  local parts = {}
  if g > 0 then parts[#parts + 1] = string.format("%d", g) .. Colored("ffd100", "g") end
  if g > 0 or s > 0 then parts[#parts + 1] = string.format("%d", s) .. Colored("c7c7cf", "s") end
  parts[#parts + 1] = string.format("%d", c) .. Colored("eda55f", "c")
  local out = table.concat(parts, " ")
  if neg and n > 0 then out = "-" .. out end
  return out
end

local MULT = { g = 10000, s = 100, c = 1 }

function Util.ParseMoney(text)
  if type(text) == "number" then
    if text < 0 then return nil end
    return math.floor(text * 10000 + 0.5)
  end
  if type(text) ~= "string" then return nil end
  local s = string.lower(text)
  s = string.gsub(s, "|c%x%x%x%x%x%x%x%x", "")
  s = string.gsub(s, "|r", "")
  s = string.gsub(s, ",", "")
  s = string.gsub(s, "^%s+", "")
  s = string.gsub(s, "%s+$", "")
  if s == "" then return nil end
  if string.find(s, "^%d*%.?%d+$") or string.find(s, "^%d+%.$") then
    local v = tonumber(s)
    if not v then return nil end
    return math.floor(v * 10000 + 0.5) -- bare number = gold
  end
  local total, pos, len = 0, 1, string.len(s)
  while pos <= len do
    local ws = string.match(s, "^%s*", pos)
    pos = pos + string.len(ws)
    if pos > len then break end
    local a, b, num, unit = string.find(s, "^([%d%.]+)%s*([gsc])", pos)
    if not a then return nil end
    local v = tonumber(num)
    if not v then return nil end
    total = total + v * MULT[unit]
    pos = b + 1
  end
  return math.floor(total + 0.5)
end

function Util.ItemID(x)
  if type(x) == "number" then
    if x > 0 and x == math.floor(x) then return x end
    return nil
  end
  if type(x) ~= "string" then return nil end
  local id = string.match(x, "item:(%d+)")
  if not id then id = string.match(x, "^%s*(%d+)%s*$") end
  id = tonumber(id)
  if id and id > 0 then return id end
  return nil
end

-- ---------------------------------------------------------------- item versions (2.7.0)
-- One itemID can be several items on the auction house: "Cruelian Ring of the Boar" and "... of the Hawk" share
-- an itemID and differ in their stats. On this client the "of the X" part travels as BONUS IDs in the item link,
-- not in the old suffix field (links read from the saved chat log, 2026-11-14):
--   item:15269::::::::29:1482:::1:12723::::::|h[Massive Battle Axe of the Gorilla]
--   item:15517::::::::29:1482:::1:12719::::::|h[Spiked Chain Wristbands of the Whale]
-- Fields after "item:" (1-based): 1 itemID, 2 enchant, 3-6 gems, 7 suffix, 8 unique, 9 link level, 10 spec,
-- 11 modifiers mask, 12 context, 13 number of bonus IDs, then the bonus IDs, then the modifiers. The version key
-- is the bonus IDs in ascending order joined with "." (plus "s<suffix>" when the old suffix field is set); link
-- level, spec, context and modifiers say who looked at the item, not what it is, and are left out.
-- Util.VersionKey(link) -> key or nil (no link), name in the link's brackets or nil. "" means the plain item.
local function splitColons(s)
  local out, pos = {}, 1
  while true do
    local c = string.find(s, ":", pos, true)
    if not c then out[#out + 1] = string.sub(s, pos); break end
    out[#out + 1] = string.sub(s, pos, c - 1)
    pos = c + 1
  end
  return out
end

function Util.VersionKey(link)
  if type(link) ~= "string" then return nil end
  local str = string.match(link, "item:([%-%d:]+)")
  if not str then return nil end
  local name = string.match(link, "|h%[(.-)%]|h")
  local f = splitColons(str)
  local parts = {}
  local suffix = tonumber(f[7])
  if suffix and suffix ~= 0 then parts[#parts + 1] = "s" .. suffix end
  local nb = tonumber(f[13]) or 0
  local bonus = {}
  for i = 1, math.min(nb, 16) do
    local b = tonumber(f[13 + i])
    if b then bonus[#bonus + 1] = b end
  end
  table.sort(bonus)
  for _, b in ipairs(bonus) do parts[#parts + 1] = tostring(b) end
  return table.concat(parts, "."), name
end

-- "item:..." string of a link (what GameTooltip:SetHyperlink takes), or nil
function Util.ItemString(link)
  if type(link) ~= "string" then return nil end
  return string.match(link, "(item:[%-%d:]+)")
end

local QUALITY_HEX = { [0] = "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee",
                      "ff8000", "e6cc80", "00ccff" }

-- name, link, quality, icon  (nil name = not cached yet; a load is requested once, then again
-- only after a short wait). Scrolling a list used to ask the client again for every visible
-- uncached row on every frame of the drag, which is what stuttered the auction house.
local itemInfoCache = {}
local ITEM_MISS_WAIT = 2

local function ItemNow()
  if type(GetTime) == "function" then return GetTime() end
  return time()
end

function Util.ItemInfo(id)
  id = Util.ItemID(id)
  if not id then return nil end
  local hit = itemInfoCache[id]
  local now = ItemNow()
  if hit then
    if hit.name then return hit.name, hit.link, hit.quality, hit.icon end
    if now - hit.at < ITEM_MISS_WAIT then return nil end
  end
  local name, link, quality, icon
  local ok = pcall(function()
    local getter = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if type(getter) == "function" then
      local r1, r2, r3, _, _, _, _, _, _, r10 = getter(id)
      if type(r1) == "table" then
        name, link, quality, icon = r1.itemName or r1.name, r1.itemLink or r1.link,
          r1.itemQuality or r1.quality, r1.itemTexture or r1.icon
      else
        name, link, quality, icon = r1, r2, r3, r10
      end
    end
    if not icon then
      if C_Item and C_Item.GetItemIconByID then icon = C_Item.GetItemIconByID(id)
      elseif type(GetItemIcon) == "function" then icon = GetItemIcon(id) end
    end
    if not name then
      if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
    end
  end)
  if not ok then return nil end
  if name then
    itemInfoCache[id] = { name = name, link = link, quality = quality, icon = icon }
  else
    itemInfoCache[id] = { at = now }
  end
  return name, link, quality, icon
end

-- the client finished a load: the next read may have the name, without asking again on a timer
ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(_, itemID)
  itemID = tonumber(itemID)
  local hit = itemID and itemInfoCache[itemID]
  if hit and not hit.name then itemInfoCache[itemID] = nil end
end)

function Util.ItemLabel(id)
  local name, _, quality = Util.ItemInfo(id)
  if not name then return "item " .. tostring(Util.ItemID(id) or id or "?") end
  local hex = QUALITY_HEX[tonumber(quality) or 1] or "ffffff"
  return Colored(hex, name)
end

function Util.Pct(n)
  n = tonumber(n)
  if not n then return "" end
  if n >= 999.5 then -- a real percentage that large reads as a multiple, never a six-digit percent
    local ratio = 1 + n / 100
    return Colored("4ade80", ratio >= 10000 and ">x9999" or string.format("x%.0f", ratio))
  end
  local txt = string.format("%.1f", math.abs(n))
  if txt == "0.0" then return Colored("9ca3af", "0.0%") end
  if n > 0 then return Colored("4ade80", "+" .. txt .. "%") end
  return Colored("f87171", "-" .. txt .. "%")
end

-- Added beyond the contract: realm key used for per-realm snapshots.
-- 2.8.2: seen live 2026-11-20, GetRealmName() returned "" for a whole session, and every price, ledger and log
-- went under "unknown", hiding the realm's history. When the client gives no name: the name this character's
-- server had last time (remembered by the server number in the player GUID), else the realm the per-character
-- dump recorded, else the store's only realm. "unknown" only when none of those answers.
local function ServerId()
  local g
  pcall(function() if type(UnitGUID) == "function" then g = UnitGUID("player") end end)
  return type(g) == "string" and g:match("^Player%-(%d+)%-") or nil
end
local function Named(r) return type(r) == "string" and r ~= "" and r ~= "unknown" end
function Util.RealmKey()
  local r
  pcall(function() if type(GetRealmName) == "function" then r = GetRealmName() end end)
  local sid = ServerId()
  local db = rawget(_G, "DecadesMarketDB")
  if Named(r) then
    if sid and type(db) == "table" then
      db.realmByServer = type(db.realmByServer) == "table" and db.realmByServer or {}
      db.realmByServer[sid] = r
    end
    return r
  end
  if sid and type(db) == "table" and type(db.realmByServer) == "table" and Named(db.realmByServer[sid]) then return db.realmByServer[sid] end
  local dump = rawget(_G, "DecadesMarketDump")
  local meta = type(dump) == "table" and type(dump.meta) == "table" and dump.meta or nil
  if meta and Named(meta.db_realm_key) then return meta.db_realm_key end
  if meta and Named(meta.realm) then return meta.realm end
  local P = rawget(_G, "DecadesMarketPrices")
  local only
  if type(P) == "table" and type(P.realms) == "table" then
    for k in pairs(P.realms) do
      if Named(k) then
        if only then only = nil break end
        only = k
      end
    end
  end
  return only or "unknown"
end

-- ---------------------------------------------------------------- SavedVariables
local DEFAULTS = {
  settings = {
    tooltip = true, tooltipTrend = true, tooltipSignal = true, tooltipStack = true,
    alerts = true, alertSound = true, autoDumpAH = true,
    priceSource = "auto", -- auto | own | auctionator
    minimap = { hide = false, angle = 215 },
    window = { point = "CENTER", x = 0, y = 0, tab = "pulse" },
  },
  watch = {},
  snapshots = {},
  scan = {},    -- last scan bookkeeping (cooldown is persisted here)
  vendor = {},  -- [itemID] = copper, recorded at merchants
  ledger = {},  -- [realmKey] = { posts = {...}, active = {...} }, fed by owned auctions
}

local function MergeDefaults(dst, src)
  for k, v in pairs(src) do
    if dst[k] == nil then
      if type(v) == "table" then
        dst[k] = {}
        MergeDefaults(dst[k], v)
      else
        dst[k] = v
      end
    elseif type(v) == "table" and type(dst[k]) == "table" then
      MergeDefaults(dst[k], v)
    end
  end
end

ns.db = nil
local dbReady = false

local function InitDB()
  if dbReady then return end
  if type(DecadesMarketDB) ~= "table" then DecadesMarketDB = {} end
  MergeDefaults(DecadesMarketDB, DEFAULTS)
  ns.db = DecadesMarketDB
  dbReady = true
  ns.Fire("DB_READY")
end

ns.RegisterEvent("ADDON_LOADED", function(_, name)
  if name == ns.ADDON then InitDB() end
end)
-- belt and braces: if ADDON_LOADED was missed, PLAYER_LOGIN still gets a DB.
-- Core's handler is registered first so DB_READY precedes other login work.
ns.RegisterEvent("PLAYER_LOGIN", function() InitDB() end)

-- ---------------------------------------------------------------- slash router
local subs = {}      -- lower-case sub -> fn
local helps = {}     -- ordered { sub =, text = }

function ns.RegisterSlash(sub, fn, help)
  if type(sub) ~= "string" or type(fn) ~= "function" then return end
  sub = string.lower(sub)
  if not subs[sub] then helps[#helps + 1] = { sub = sub } end
  subs[sub] = fn
  for i = 1, #helps do
    if helps[i].sub == sub then helps[i].text = help end
  end
end

local function PrintHelp()
  ns.Print("v" .. ns.VERSION .. " -- commands:")
  ns.Print("|cffffd100/dm|r  open or close the window")
  local sorted = {}
  for i = 1, #helps do sorted[i] = helps[i] end
  table.sort(sorted, function(a, b) return a.sub < b.sub end)
  for i = 1, #sorted do
    local h = sorted[i]
    ns.Print("|cffffd100/dm " .. h.sub .. "|r  " .. tostring(h.text or ""))
  end
end

ns.RegisterSlash("help", PrintHelp, "this list")

local function Route(msg)
  msg = type(msg) == "string" and msg or ""
  local sub, rest = string.match(msg, "^%s*(%S*)%s*(.-)%s*$")
  sub = string.lower(sub or "")
  rest = rest or ""
  if sub == "" then
    if ns.UI and type(ns.UI.Toggle) == "function" then
      local ok, err = pcall(ns.UI.Toggle)
      if not ok then Fail("/dm", err) end
    else
      PrintHelp()
    end
    return
  end
  local fn = subs[sub]
  if not fn then
    ns.Print("unknown command '" .. sub .. "'")
    PrintHelp()
    return
  end
  local ok, err = pcall(fn, rest)
  if not ok then Fail("/dm " .. sub, err) end
end

SLASH_DECADESMARKET1 = "/dm"
SLASH_DECADESMARKET2 = "/decadesmarket"
SlashCmdList["DECADESMARKET"] = Route
