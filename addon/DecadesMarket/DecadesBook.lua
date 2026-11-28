-- DecadesBook.lua -- 2.12.0: what guildmates have listed, heard from Decades GuildOps and from other copies of this addon.
--
-- Decades GuildOps v0.3.0-beta.1 (Features/MarketOrders.lua) has every member's client post its own active auctions
-- on GUILD as one "mkt_ord" message, so members do not post under each other. This file LISTENS to those messages; it
-- never sends on Decades' prefix. Decades' envelope carries the sending character's own message counter (seq), which
-- every receiver remembers per character (Comms/Replay.lua). A second sender for the same character could make that
-- character's real Decades messages look stale to the whole guild, so we stay off that channel.
--
-- Our own listings go out on our own prefix instead (Bridge.lua, "O1"), in the same order string, and land in this
-- same book. Decades does not read them yet; the handoff (HANDOFF_DECADES_ORDERS.md) asks it to.
--
-- Wire (read from the installed addon, Comms/Wire.lua and Comms/Envelope.lua):
--   parts      AceComm-3.0's split: "\001" first, "\002" middle, "\003" last, "\004" escapes a single part
--   frame      "<len>:<8 hex checksum>:<body>"     (we check the length; the checksum is Decades' own hash)
--   plain      body = AceSerializer-3.0 of { v = 1, t, id, seq, at, f }
--   compressed "z" .. frame, the body LibDeflate:EncodeForWoWAddonChannel(CompressDeflate(LibSerialize(env)))
--   mkt_ord    f = { o = "item:unit:qty:secondsLeft;...", l = 0|1 } (at most 40 orders, 1200 bytes)
-- The libraries come from LibStub: Decades' own copies when it is loaded, else the ones in our Libs folder.
--
-- Privacy (Decades' rule, the guild master's): no name is kept or shown. A holder is an opaque key, a hash of the
-- sender with a salt drawn at each login; the book lives in memory only and is never saved.
--
-- DecadesBook.ForItem(id)        { members, units, low, high, decades, standalone } or nil
-- DecadesBook.Put(src, sender, orders)   replace one holder's set (src "decades" | "standalone"); {} removes it
-- DecadesBook.ParseOrders(text, now)     { { item, unit, qty, expiresAt } } or nil
-- DecadesBook.EncodeOrders(orders, now)  the order string, soonest to end dropped past MAX_ORDERS
-- DecadesBook.DecodeEnvelope(text)       env, or nil and why
-- DecadesBook.Info()                     counters for /dm decades
local ADDON, ns = ...

local Book = {}
ns.DecadesBook = Book

local PREFIX = "DecadesGO"
local TYPE = "mkt_ord"
Book.PREFIX, Book.TYPE = PREFIX, TYPE
Book.MAX_ORDERS = 40
Book.TEXT_MAX = 1200
Book.MAX_LEFT = 48 * 3600
local RAW_MAX = 4096        -- the most framed text a message may be (16 parts)
local PARTS_MAX = 16
local PART_WAIT = 10        -- seconds a half-received message waits for its next part
local INFLATED_MAX = 32768
local HOLDERS_MAX = 400

local holders = {}          -- [key] = { decades = { orders, at } | nil, standalone = { orders, at } | nil }
local nHolders = 0
local partial = {}          -- [sender] = { parts = {}, bytes, at }
local stats = { heard = 0, taken = 0, refused = 0, lastAt = nil, lastWhy = nil, standalone = 0 }
local salt = nil

local function Now() return time() end
local function GNow() return (type(GetTime) == "function" and GetTime()) or 0 end

local function whole(v, least) return type(v) == "number" and v == v and v % 1 == 0 and v >= (least or 0) end

-- ---------------------------------------------------------------- orders
function Book.ParseOrders(text, now)
  if type(text) ~= "string" or #text > Book.TEXT_MAX or not text:match("^[%d:;]*$") then return nil end
  now = now or Now()
  local out = {}
  for part in text:gmatch("[^;]+") do
    if #out >= Book.MAX_ORDERS then break end
    local item, unit, qty, left = part:match("^(%d+):(%d+):(%d+):(%d+)$")
    item, unit, qty, left = tonumber(item), tonumber(unit), tonumber(qty), tonumber(left)
    if item and item >= 1 and unit >= 1 and qty >= 1 and left >= 1 and left <= Book.MAX_LEFT and unit < 1e11 and qty < 1e6 then
      out[#out + 1] = { item = item, unit = unit, qty = qty, expiresAt = now + left }
    end
  end
  return out
end

function Book.EncodeOrders(orders, now)
  now = now or Now()
  local list = {}
  for _, o in ipairs(orders or {}) do
    local left = whole(o.expiresAt) and o.expiresAt - now or nil
    if whole(o.item, 1) and whole(o.unit, 1) and whole(o.qty, 1) and left and left > 0 then
      list[#list + 1] = { o.item, o.unit, o.qty, math.min(left, Book.MAX_LEFT) }
    end
  end
  table.sort(list, function(a, b)
    if a[4] ~= b[4] then return a[4] > b[4] end
    if a[1] ~= b[1] then return a[1] < b[1] end
    return a[2] < b[2]
  end)
  local parts = {}
  for i = 1, math.min(#list, Book.MAX_ORDERS) do parts[i] = table.concat(list[i], ":") end
  return table.concat(parts, ";")
end

-- ---------------------------------------------------------------- holders
local function Key(sender)
  if not salt then salt = tostring(math.random(1, 0x7fffffff)) .. ":" .. tostring(Now()) end
  -- two small polynomial hashes over the salted name (every step stays far under 2^53, exact in WoW's Lua);
  -- only ever compared, never shown
  local h1, h2 = 7, 11
  local s = salt .. "|" .. string.lower(sender)
  for i = 1, #s do
    local b = s:byte(i)
    h1 = (h1 * 31 + b) % 16777213
    h2 = (h2 * 37 + b) % 16777199
  end
  return string.format("%06x%06x", h1, h2)
end

local function Prune(now)
  for key, h in pairs(holders) do
    for _, src in ipairs({ "decades", "standalone" }) do
      local set = h[src]
      if set then
        local kept = {}
        for _, o in ipairs(set.orders) do if o.expiresAt > now then kept[#kept + 1] = o end end
        set.orders = kept
        if #kept == 0 then h[src] = nil end
      end
    end
    if not h.decades and not h.standalone then holders[key] = nil; nHolders = nHolders - 1 end
  end
end

function Book.Put(src, sender, orders)
  if (src ~= "decades" and src ~= "standalone") or type(sender) ~= "string" or sender == "" or type(orders) ~= "table" then return false end
  Prune(Now())
  local key = Key(sender)
  local h = holders[key]
  if not h then
    if #orders == 0 then return true end
    if nHolders >= HOLDERS_MAX then return false end
    h = {}
    holders[key] = h
    nHolders = nHolders + 1
  end
  h[src] = #orders > 0 and { orders = orders, at = Now() } or nil
  if not h.decades and not h.standalone then holders[key] = nil; nHolders = nHolders - 1 end
  if ns.Fire then ns.Fire("GUILD_BOOK_CHANGED") end
  return true
end

-- what guildmates list of one item: a holder heard from both Decades and our channel counts once (Decades' set wins)
function Book.ForItem(id)
  id = tonumber(id)
  if not id then return nil end
  local now = Now()
  local members, units, low, high, nd, ns_ = 0, 0, nil, nil, 0, 0
  for _, h in pairs(holders) do
    local set, src = h.decades, "decades"
    if not set then set, src = h.standalone, "standalone" end
    local mine = false
    if set then
      for _, o in ipairs(set.orders) do
        if o.item == id and o.expiresAt > now then
          mine = true
          units = units + o.qty
          if not low or o.unit < low then low = o.unit end
          if not high or o.unit > high then high = o.unit end
        end
      end
    end
    if mine then
      members = members + 1
      if src == "decades" then nd = nd + 1 else ns_ = ns_ + 1 end
    end
  end
  if members == 0 then return nil end
  return { members = members, units = units, low = low, high = high, decades = nd, standalone = ns_ }
end

-- what guildmates list of one item by unit price: { [unit] = units }, a holder counted once (Decades' set first), or nil
function Book.GuildLevels(id)
  id = tonumber(id)
  if not id then return nil end
  local now = Now()
  local out, any = {}, false
  for _, h in pairs(holders) do
    local set = h.decades or h.standalone
    if set then
      for _, o in ipairs(set.orders) do
        if o.item == id and o.expiresAt > now then
          out[o.unit] = (out[o.unit] or 0) + o.qty
          any = true
        end
      end
    end
  end
  return any and out or nil
end

-- the Post page's line for an item at a price (nil when no guildmate lists it)
function Book.PostLine(id, price)
  local b = Book.ForItem(id)
  if not b then return nil end
  local money = (ns.Util and ns.Util.FormatMoney) or function(c) return tostring(c) .. "c" end
  local range = b.low == b.high and money(b.low) or (money(b.low) .. " to " .. money(b.high))
  local text = string.format("%d guild member%s list%s this: %d unit%s at %s.", b.members, b.members == 1 and "" or "s",
    b.members == 1 and "s" or "", b.units, b.units == 1 and "" or "s", range)
  local under = type(price) == "number" and price > 0 and price < b.low
  if under then text = text .. " Your price is below a guildmate's listing." end
  return text, under, b
end

-- ---------------------------------------------------------------- decoding
local function Lib(name)
  local LS = rawget(_G, "LibStub")
  if type(LS) ~= "table" and type(LS) ~= "function" then return nil end
  local ok, lib = pcall(LS, name, true)
  return ok and lib or nil
end

local function Unframe(text)
  if type(text) ~= "string" or #text > RAW_MAX then return nil, "oversize" end
  local len, body = text:match("^(%d%d?%d?%d?%d?):%x%x%x%x%x%x%x%x:(.*)$")
  if not len then return nil, "frame" end
  if tonumber(len) ~= #body then return nil, "length" end
  return body
end

function Book.DecodeEnvelope(text)
  if type(text) ~= "string" or text == "" then return nil, "empty" end
  local env
  if text:sub(1, 1) == "z" then
    local body, why = Unframe(text:sub(2))
    if not body then return nil, why end
    local LD, LSer = Lib("LibDeflate"), Lib("LibSerialize")
    if not (LD and LSer) then return nil, "nolib" end
    local ok, raw = pcall(function()
      local packed = LD:DecodeForWoWAddonChannel(body)
      return packed and LD:DecompressDeflate(packed) or nil
    end)
    if not ok or type(raw) ~= "string" then return nil, "inflate" end
    if #raw > INFLATED_MAX then return nil, "oversize" end
    local ok2, good, value = pcall(LSer.Deserialize, LSer, raw)
    if not (ok2 and good) then return nil, "deserialize" end
    env = value
  else
    local body, why = Unframe(text)
    if not body then return nil, why end
    local AS = Lib("AceSerializer-3.0")
    if not AS then return nil, "nolib" end
    local ok, good, value = pcall(AS.Deserialize, AS, body)
    if not (ok and good) then return nil, "deserialize" end
    env = value
  end
  if type(env) ~= "table" or env.v ~= 1 or type(env.t) ~= "string" or type(env.f) ~= "table" then return nil, "envelope" end
  return env
end

local function Refuse(why) stats.refused = stats.refused + 1; stats.lastWhy = why end

local function IsMe(sender)
  local B = ns.Bridge
  return B and B.IsMe and B.IsMe(sender) or false
end

local function Take(text, sender)
  local env, why = Book.DecodeEnvelope(text)
  if not env then Refuse(why) return end
  if env.t ~= TYPE then return end   -- one of Decades' other messages: not ours to read
  stats.heard = stats.heard + 1
  local orders = Book.ParseOrders(env.f.o, Now())
  if not orders then Refuse("orders") return end
  if Book.Put("decades", sender, orders) then stats.taken = stats.taken + 1; stats.lastAt = Now() end
end

-- one addon message on Decades' prefix (AceComm's parts, reassembled here)
function Book.OnAddon(prefix, text, channel, sender)
  if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" or type(sender) ~= "string" then return end
  if IsMe(sender) then return end
  local c = text:sub(1, 1)
  local g = GNow()
  if c == "\001" then
    partial[sender] = { parts = { text:sub(2) }, bytes = #text - 1, at = g }
  elseif c == "\002" or c == "\003" then
    local p = partial[sender]
    if not p or g - p.at > PART_WAIT then partial[sender] = nil; return end
    p.parts[#p.parts + 1] = text:sub(2)
    p.bytes, p.at = p.bytes + #text - 1, g
    if #p.parts > PARTS_MAX or p.bytes > RAW_MAX then partial[sender] = nil; Refuse("oversize") return end
    if c == "\003" then
      partial[sender] = nil
      local ok, err = pcall(Take, table.concat(p.parts), sender)
      if not ok then Refuse("error"); if ns.Fail then ns.Fail("decades book", err) end end
    end
  else
    if c == "\004" then text = text:sub(2) end
    local ok, err = pcall(Take, text, sender)
    if not ok then Refuse("error"); if ns.Fail then ns.Fail("decades book", err) end end
  end
end

function Book.Info()
  local now = Now()
  Prune(now)
  local orders, nd, nsa = 0, 0, 0
  for _, h in pairs(holders) do
    if h.decades then nd = nd + 1; orders = orders + #h.decades.orders end
    if h.standalone then nsa = nsa + 1; if not h.decades then orders = orders + #h.standalone.orders end end
  end
  return { heard = stats.heard, taken = stats.taken, refused = stats.refused, lastAt = stats.lastAt, lastWhy = stats.lastWhy,
           decades = nd, standalone = nsa, orders = orders,
           libs = (Lib("AceSerializer-3.0") and Lib("LibDeflate") and Lib("LibSerialize")) and true or false }
end

function Book.Reset()
  holders, nHolders, partial = {}, 0, {}
  stats = { heard = 0, taken = 0, refused = 0, standalone = 0 }
end

-- ---------------------------------------------------------------- wiring
local function RegisterPrefix()
  local c = rawget(_G, "C_ChatInfo")
  if type(c) == "table" and type(c.RegisterAddonMessagePrefix) == "function" then pcall(c.RegisterAddonMessagePrefix, PREFIX) end
end
RegisterPrefix()
ns.On("DB_READY", RegisterPrefix)
ns.RegisterEvent("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
  if prefix == PREFIX then Book.OnAddon(prefix, text, channel, sender) end
end)
-- expired orders: ForItem skips them; Info and each new message prune them
