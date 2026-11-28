-- DecadesMarket.lua  -- dump Auctionator market data into our own SavedVariables.
-- Plain Lua 5.1, no libs. Auctionator is a hard dependency (## Dependencies).
-- Verified against the installed Auctionator 343 (Interface: 16001, WoW Forever):
--   Auctionator.API.v1.GetAuctionPriceByItemID(callerID, itemID)    -> copper | nil
--   Auctionator.API.v1.IsAuctionDataExactByItemID(callerID, itemID)  -> boolean
--   Auctionator.API.v1.GetAuctionAgeByItemID(callerID, itemID)       -> days | nil
--   Auctionator.API.v1.GetVendorPriceByItemID(callerID, itemID)      -> copper | nil
-- This Auctionator has no Atr*-prefixed globals; callerID is just our addon name.
-- See DUMP_SPEC.md for the DecadesMarketDump table layout.

local ADDON = "DecadesMarket"
local CALLER = "DecadesMarket"
local DUMP_VERSION = 2
local THROTTLE_SECONDS = 600
local LOGIN_DELAY, RETRY_DELAY = 8, 45
local ID_PROBE_CAP = 300000
local ID_PROBE_BATCH = 400
local PRICE_CAP = 250000
local HISTORY_CAP = 6000
local KNOWN_RECIPE_CAP = 6000
local BAG_ITEM_CAP = 800
local FALLBACK_SCAN_DAY0 = 1577836800 -- 2020-01-01T00:00:00Z
-- ProfCatalogForever profession spellIDs (Decades catalog, build 1.60.1.x).
local PROFESSION_SPELLS = { 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393 }

local S = { running = false, source = "none", prices = 0, history = 0, vendor = 0,
            lastRun = 0, error = nil, dbRealmKey = nil }
local pending = nil -- in-flight itemID probe, flushed on logout

local function Print(msg)
  if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Decades Market|r " .. tostring(msg))
  end
end

local function ScanDay0()
  local c = Auctionator and Auctionator.Constants and Auctionator.Constants.SCAN_DAY_0
  if type(c) ~= "number" or c <= 0 then c = FALLBACK_SCAN_DAY0 end
  return c
end

local function ScanDay() return math.floor((time() - ScanDay0()) / 86400) end

local function APIv1()
  local a = Auctionator
  if a and a.API and a.API.v1 then return a.API.v1 end
  return nil
end

-- Read-only lookup of the current realm price table. Calls no Auctionator code:
-- the live database mixin table first, else the deserialized realm entry inside
-- the AUCTIONATOR_PRICE_DATABASE saved variable (other realms stay CBOR strings,
-- so the first table-valued key is the live one).
local function FindPriceTable()
  local ok, tbl, how, realmKey = pcall(function()
    local a = Auctionator
    if a and a.Database and type(a.Database.db) == "table" then
      return a.Database.db, "db_mixin", tostring((a.State and a.State.CurrentRealm) or "unknown")
    end
    local pd = AUCTIONATOR_PRICE_DATABASE
    if type(pd) == "table" then
      for key, val in pairs(pd) do
        if key ~= "__dbversion" and type(val) == "table" then
          return val, "realm_savedvar", tostring(key)
        end
      end
    end
    return nil
  end)
  if not ok then return nil, "error", nil end
  return tbl, how, realmKey
end

local function LatestDay(entry)
  local best = nil
  for _, name in ipairs({ "h", "l", "a" }) do
    local sub = entry[name]
    if type(sub) == "table" then
      for day, _ in pairs(sub) do
        local d = tonumber(day)
        if d then
          d = math.floor(d)
          if best == nil or d > best then best = d end
        end
      end
    end
  end
  return best
end

local function DayValue(sub, day)
  if type(sub) ~= "table" or day == nil then return nil end
  local v = sub[day]
  if v == nil then v = sub[tostring(day)] end -- day keys are strings or numbers
  return (type(v) == "number") and v or nil
end

-- Primary harvest: walk every key the realm price table holds. Keys are the
-- bare itemID (string), or a variant key such as "g:45000:522" / "p:1234".
local function HarvestFromTable(tbl, out)
  local count = 0
  for key, entry in pairs(tbl) do
    if type(entry) == "table" then
      local price = tonumber(entry.m)
      if price and price > 0 then
        local day = LatestDay(entry)
        local rec = { p = price, e = 1 }
        if day then
          rec.t = day
          local hi, lo, qty = DayValue(entry.h, day), DayValue(entry.l, day), DayValue(entry.a, day)
          if hi then rec.h = hi end
          if lo then rec.l = lo end
          if qty then rec.q = qty end
        end
        local itemKey
        if type(key) == "number" then
          itemKey = key
        elseif type(key) == "string" then
          if string.find(key, "^%d+$") then itemKey = tonumber(key)
          elseif string.find(key, "^%a+:%d") then itemKey = key end
        end
        if itemKey then
          out[itemKey] = rec
          count = count + 1
          if count >= PRICE_CAP then break end
        end
      end
    end
  end
  return count
end

-- Fallback harvest: ask the public API about plausible itemIDs, batched on a
-- timer so the client never freezes. Reaches only items keyed by the bare
-- itemID; variant keys stay invisible. onFinish(mode, count) fires once.
local function HarvestByProbe(out, onFinish)
  local v1 = APIv1()
  if not v1 or not C_Timer or not C_Timer.NewTicker then
    onFinish("none", 0)
    return nil
  end
  local nextID, found = 1, 0
  local ticker
  ticker = C_Timer.NewTicker(0.01, function()
    for _ = 1, ID_PROBE_BATCH do
      if nextID > ID_PROBE_CAP then break end
      local id = nextID
      nextID = nextID + 1
      local ok, price = pcall(v1.GetAuctionPriceByItemID, CALLER, id)
      if ok and type(price) == "number" and price > 0 then
        local rec = { p = price, e = 1, t = ScanDay() }
        local okAge, age = pcall(v1.GetAuctionAgeByItemID, CALLER, id)
        if okAge and type(age) == "number" then rec.t = ScanDay() - math.floor(age) end
        out[id] = rec
        found = found + 1
        if found >= PRICE_CAP then break end
      end
    end
    if nextID > ID_PROBE_CAP or found >= PRICE_CAP then
      ticker:Cancel()
      onFinish("id_probe", found)
    end
  end)
  return ticker
end

local function CopyPostingHistory(src)
  local out, items = {}, 0
  if type(src) ~= "table" then return out, 0 end
  for key, list in pairs(src) do
    if items >= HISTORY_CAP then break end
    if key ~= "__dbversion" and type(list) == "table" and #list > 0 then
      local rows = {}
      for i = 1, #list do
        local e = list[i]
        local price = type(e) == "table" and tonumber(e.price) or nil
        if price then
          local row = { price = price }
          local qty, when, bid = tonumber(e.quantity), tonumber(e.time), tonumber(e.bidPrice)
          if qty then row.quantity = qty end
          if when then row.time = when end
          if bid then row.bidPrice = bid end
          rows[#rows + 1] = row
        end
      end
      if #rows > 0 then out[tostring(key)] = rows; items = items + 1 end
    end
  end
  return out, items
end

local function CopyVendorPrices(src)
  local out, items = {}, 0
  if type(src) ~= "table" then return out, 0 end
  for key, value in pairs(src) do
    if items >= PRICE_CAP then break end
    local v = (key ~= "__dbversion") and tonumber(value) or nil
    if v then out[tostring(key)] = v; items = items + 1 end
  end
  return out, items
end

-- ---------------------------------------------------------------- crafting (v2)
-- Everything defensive: unknown client APIs must degrade to api="none", never error.

local function IsSpellKnownID(spellID)
  local ok, res = pcall(function()
    if C_Spell and C_Spell.IsSpellKnown then return C_Spell.IsSpellKnown(spellID) end
    if C_SpellBook and C_SpellBook.IsSpellKnown then return C_SpellBook.IsSpellKnown(spellID) end
    if type(IsSpellKnown) == "function" then return IsSpellKnown(spellID) end
    return nil
  end)
  return ok and res == true
end

local function HarvestProfessions(list)
  local n = 0
  for _, sp in ipairs(PROFESSION_SPELLS) do
    if IsSpellKnownID(sp) then list[#list + 1] = sp; n = n + 1 end
  end
  return n
end

-- ---------------------------------------------------------------- diagnostics
-- api="none" told us nothing about WHY every harvest path came back empty.
-- This records the client's actual API surface so one dump is enough to fix it.
local DIAG_PATHS = {
  "C_TradeSkillUI.GetAllRecipeIDs",
  "C_TradeSkillUI.GetRecipeInfo",
  "C_TradeSkillUI.GetTradeSkillLineIDs",
  "C_TradeSkillUI.GetCraftingSpellIDsForSkillLine",
  "C_TradeSkillUI.OpenTradeSkill",
  "C_SpellBook.GetSpellBookSkillLineCount",
  "C_SpellBook.GetSpellBookSkillLineInfo",
  "C_SpellBook.GetSpellBookItemInfo",
  "C_SpellBook.IsSpellKnown",
  "C_Spell.IsSpellKnown",
  "C_PlayerSkills.GetPlayerSkillLineIDsByType",
  "GetNumSpellTabs",
  "GetSpellTabInfo",
  "GetSpellBookItemInfo",
  "GetSpellBookItemName",
  "GetSpellBookItemRank",
  "IsSpellKnown",
  "GetProfessions",
  "GetNumSkillLines",
  "GetSkillLineInfo",
  "GetTradeSkillSkill",
  "GetTradeSkillItemLink",
}

local function ResolveApi(path)
  local cur = _G
  for part in path:gmatch("[^%.]+") do
    if type(cur) ~= "table" and type(cur) ~= "userdata" then return nil end
    cur = cur[part]
    if cur == nil then return nil end
  end
  return cur
end

local function CollectDiag()
  local d = { apis = {}, probes = {} }

  local okB, build = pcall(function() return type(GetBuildInfo) == "function" and GetBuildInfo() or nil end)
  if okB and build then d.build = tostring(build) end

  local have, missing = 0, 0
  for _, path in ipairs(DIAG_PATHS) do
    if type(ResolveApi(path)) == "function" then
      have = have + 1
    else
      missing = missing + 1
      -- only record what is absent; the list stays small in SavedVariables
      d.apis[#d.apis + 1] = path
    end
  end
  d.api_have = have
  d.api_missing = missing

  local okP, p1, p2, p3, p4 = pcall(function()
    if type(GetProfessions) == "function" then return GetProfessions() end
  end)
  if okP then
    local found = {}
    for _, v in ipairs({ p1, p2, p3, p4 }) do
      if type(v) == "number" and v > 0 then found[#found + 1] = tostring(v) end
    end
    d.probes.GetProfessions = (#found > 0) and table.concat(found, ",") or "none"
  else
    d.probes.GetProfessions = "error"
  end

  local okT, tabs = pcall(function()
    return type(GetNumSpellTabs) == "function" and GetNumSpellTabs() or nil
  end)
  if okT then d.probes.spellTabs = tostring(tabs) end

  local okS, lines = pcall(function()
    return (C_SpellBook and C_SpellBook.GetSpellBookSkillLineCount)
      and C_SpellBook.GetSpellBookSkillLineCount() or nil
  end)
  if okS then d.probes.skillLines = tostring(lines) end

  local okR, recs = pcall(function()
    return (C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs)
      and C_TradeSkillUI.GetAllRecipeIDs(false, false, false) or nil
  end)
  if okR and type(recs) == "table" then d.probes.allRecipeIDs = tostring(#recs) end

  local knownProf = 0
  for _, sp in ipairs(PROFESSION_SPELLS) do
    if IsSpellKnownID(sp) then knownProf = knownProf + 1 end
  end
  d.probes.knownProfessionSpells = tostring(knownProf) .. "/" .. tostring(#PROFESSION_SPELLS)

  -- Old clients (no spell IDs, no C_* namespaces) only expose skill lines by
  -- name. This both dates the API era and proves whether the character has any
  -- profession at all, which api="none" alone could not distinguish.
  local okSL, names = pcall(function()
    if type(GetNumSkillLines) ~= "function" or type(GetSkillLineInfo) ~= "function" then return nil end
    local out = {}
    local n = GetNumSkillLines() or 0
    for i = 1, n do
      local nm = select(1, GetSkillLineInfo(i))
      if nm then out[#out + 1] = nm end
    end
    return table.concat(out, ",")
  end)
  if okSL and names and names ~= "" then d.probes.skillLineNames = names end

  return d
end


-- Prefer the modern recipe API; GetRecipeInfo.isOwned filters unlearned ones.
local function HarvestKnownRetail(list)
  local ids = nil
  local ok, res = pcall(function()
    if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
      return C_TradeSkillUI.GetAllRecipeIDs(false, false, false)
    end
    return nil
  end)
  if ok and type(res) == "table" and #res > 0 then ids = res end
  if not ids then return nil end
  local n, filtered = 0, 0
  for i = 1, #ids do
    if n >= KNOWN_RECIPE_CAP then break end
    local spellID = tonumber(ids[i])
    if spellID then
      local owned, sawInfo = nil, false
      local ok2, info = pcall(function()
        if C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo then
          return C_TradeSkillUI.GetRecipeInfo(spellID)
        end
        return nil
      end)
      if ok2 and type(info) == "table" then
        sawInfo = true
        owned = (info.isOwned ~= false) and (info.known ~= false)
      end
      -- unfiltered lists would poison the per-char board: skip them entirely
      if sawInfo and owned then list[#list + 1] = spellID; n = n + 1 end
      if sawInfo then filtered = filtered + 1 end
    end
  end
  if filtered == 0 then return nil end -- GetAllRecipeIDs existed but no ownership info
  return n
end

-- Classic fallback: raw spellbook spellIDs; pipeline intersects with the recipe
-- catalog, so unrelated spells are harmless noise.
local function HarvestSpellbook(list)
  local n = 0
  local ok = pcall(function()
    local tabs = GetNumSpellTabs and GetNumSpellTabs() or 0
    for tab = 1, tabs do
      local offset, num = nil, nil
      if type(GetSpellTabInfo) == "function" then
        offset, num = select(3, GetSpellTabInfo(tab))
      end
      if offset and num then
        for slot = 1, num do
          if n >= KNOWN_RECIPE_CAP then return end
          local spellID = nil
          local okI, info = pcall(function()
            if type(GetSpellBookItemInfo) == "function" then
              local _, _, _, _, id = GetSpellBookItemInfo(slot, tab)
              return id
            end
            return nil
          end)
          if okI then spellID = tonumber(info) end
          if spellID and spellID > 0 then
            n = n + 1
            list[#list + 1] = spellID
          end
        end
      end
    end
  end)
  return ok and n or 0
end

-- Modern fallback (Forever/Midnight removed the legacy spellbook globals):
-- walk C_SpellBook skill lines and collect every spellID on the spell bank.
local function HarvestSpellbookModern(list)
  local n = 0
  local ok = pcall(function()
    if not (C_SpellBook and C_SpellBook.GetSpellBookSkillLineCount) then return end
    local lines = C_SpellBook.GetSpellBookSkillLineCount() or 0
    local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Spell) or "spell"
    for i = 1, lines do
      local offset, num = nil, nil
      local okL, ln, r2, r3, r4 = pcall(C_SpellBook.GetSpellBookSkillLineInfo, i)
      if okL then
        if type(ln) == "table" then
          offset, num = tonumber(ln.offset), tonumber(ln.numSpells)
        elseif type(ln) == "string" then -- legacy shape: name, icon, offset, num
          offset, num = tonumber(r3), tonumber(r4)
        elseif tonumber(ln) then -- offset-first shape
          offset, num = tonumber(ln), tonumber(r2)
        end
      end
      if offset and num then
        for j = offset + 1, offset + num do
          if n >= KNOWN_RECIPE_CAP then return end
          local sid = nil
          local okI, it, i2, i3, i4, i5 = pcall(C_SpellBook.GetSpellBookItemInfo, j, bank)
          if okI then
            if type(it) == "table" then sid = tonumber(it.spellID) or tonumber(it.spellId) end
            if not sid then
              for _, cand in ipairs({ it, i2, i3, i4, i5 }) do
                local c = tonumber(cand)
                if c and c > 0 then sid = c break end
              end
            end
          end
          if sid and sid > 0 then
            n = n + 1
            list[#list + 1] = sid
          end
        end
      end
    end
  end)
  return ok and n or 0
end

local function HarvestCrafting(craft)
  local api = "none"
  local nProf = HarvestProfessions(craft.professions)
  local n = HarvestKnownRetail(craft.known)
  if n then
    api = "retail_recipes"
  else
    craft.known = {}
    local nBook = HarvestSpellbookModern(craft.spellbook)
    if nBook > 0 then
      api = (nProf > 0) and "spellbook_modern" or "spellbook_modern_noprof"
    else
      craft.spellbook = {}
      local nOld = HarvestSpellbook(craft.spellbook)
      if nOld > 0 then api = (nProf > 0) and "spellbook_classic" or "spellbook" end
    end
  end
  craft.api = api
  return nProf
end

local function HarvestBags(bags)
  local seen, count = {}, 0
  for bag = 0, 4 do
    local okN, numSlots = pcall(function()
      if C_Container and C_Container.GetContainerNumSlots then
        return C_Container.GetContainerNumSlots(bag)
      end
      if type(GetContainerNumSlots) == "function" then return GetContainerNumSlots(bag) end
      return 0
    end)
    if okN and type(numSlots) == "number" then
      for slot = 1, numSlots do
        if count >= BAG_ITEM_CAP then return count end
        local okI, itemID = pcall(function()
          if C_Container and C_Container.GetContainerItemID then
            return C_Container.GetContainerItemID(bag, slot)
          end
          if type(GetContainerItemID) == "function" then return GetContainerItemID(bag, slot) end
          return nil
        end)
        local id = okI and tonumber(itemID) or nil
        if id and id > 0 then
          if seen[id] == nil then
            count = count + 1
            bags[id] = 0
          end
          seen[id] = (seen[id] or 0) + 1 -- piles, not stack size
          bags[id] = seen[id]           -- write into the dump (was: only counted)
        end
      end
    end
  end
  return count
end

local function NewDump(force, realmKey)
  local meta = {
    version = DUMP_VERSION, when = time(), source = "DecadesMarket",
    addon_version = "1.4.0", realm = "unknown", faction = "unknown",
    region = "unknown", character = "unknown",
    db_realm_key = tostring(realmKey or "unknown"), scan_day0 = ScanDay0(),
    probe_id_cap = ID_PROBE_CAP, auctionator = APIv1() and 1 or 0,
  }
  if force then meta.forced = 1 end
  pcall(function()
    if type(GetRealmName) == "function" then meta.realm = GetRealmName() or "unknown" end
    if type(UnitFactionGroup) == "function" then meta.faction = UnitFactionGroup("player") or "unknown" end
    if type(GetLocale) == "function" then meta.region = GetLocale() or "unknown" end
    if type(UnitName) == "function" then meta.character = UnitName("player") or "unknown" end
  end)
  return { meta = meta, prices = {}, posting_history = {}, vendor_prices = {},
           craft = { api = "none", professions = {}, known = {}, spellbook = {} },
           bags = {} }
end

-- Never let a failed harvest clobber a bigger, good earlier dump.
local function CommitDump(dump, mode, priceCount)
  local old = DecadesMarketDump
  local keepOld = old and type(old.prices) == "table" and next(old.prices) ~= nil
    and (tonumber(old.meta and old.meta.price_count) or 0) > priceCount
  if not keepOld then
    dump.meta.prices_from, dump.meta.price_count = mode, priceCount
    DecadesMarketDump = dump
  end
  S.history = dump.meta.posting_history_items or S.history
  S.vendor = dump.meta.vendor_price_items or S.vendor
  S.source, S.prices, S.lastRun = mode, priceCount, dump.meta.when
  Print(string.format("dump: %d prices (%s), %d posting-history items, %d vendor prices",
    priceCount, mode, dump.meta.posting_history_items or 0, dump.meta.vendor_price_items or 0))
  if keepOld then Print("kept the previous larger price set") end
end

local function FinishDump(dump, mode, priceCount)
  pending = nil
  CommitDump(dump, mode, priceCount)
  S.running = false
end

local function RunDump(force)
  if S.running then Print("dump already in progress") return end
  local lastRun = S.lastRun
  if lastRun == 0 and DecadesMarketDump and DecadesMarketDump.meta
     and (tonumber(DecadesMarketDump.meta.price_count) or 0) > 0 then
    lastRun = tonumber(DecadesMarketDump.meta.when) or 0
  end
  if not force and lastRun > 0 and (time() - lastRun) < THROTTLE_SECONDS then
    Print(string.format("skipped, last dump %d min ago (force with /dmdump)",
      math.floor((time() - lastRun) / 60)))
    return
  end

  local ok, err = pcall(function()
    S.running = true
    local tbl, how, realmKey = FindPriceTable()
    S.dbRealmKey = realmKey
    local dump = NewDump(force, realmKey)
    local priceCount, mode = 0, "none"
    if tbl then
      priceCount = HarvestFromTable(tbl, dump.prices)
      if priceCount > 0 then mode = (how == "db_mixin") and "db_table" or "realm_savedvar" end
    end
    dump.posting_history, dump.meta.posting_history_items = CopyPostingHistory(AUCTIONATOR_POSTING_HISTORY)
    dump.vendor_prices, dump.meta.vendor_price_items = CopyVendorPrices(AUCTIONATOR_VENDOR_PRICE_CACHE)
    local okCraft, nProf = pcall(HarvestCrafting, dump.craft)
    if okCraft then
      dump.meta.craft_professions = nProf
      dump.meta.craft_known = #dump.craft.known
      dump.meta.craft_spellbook = #dump.craft.spellbook
    else
      dump.craft = { api = "error", professions = {}, known = {}, spellbook = {} }
    end
    local okBags, nBags = pcall(HarvestBags, dump.bags)
    dump.meta.bag_items = (okBags and type(nBags) == "number") and nBags or 0
    local okD, diagTbl = pcall(CollectDiag)
    dump.meta.diag = okD and diagTbl or { error = "collectdiag threw" }
    dump.meta.prices_from, dump.meta.price_count = mode, priceCount

    if priceCount > 0 then
      FinishDump(dump, mode, priceCount)
      return
    end
    Print("no price table visible yet, probing itemIDs (a few seconds)...")
    local out = {}
    pending = { dump = dump, out = out }
    pending.ticker = HarvestByProbe(out, function(probeMode, probeCount)
      if probeCount > 0 then dump.prices = out end
      FinishDump(dump, probeMode, probeCount)
    end)
  end)

  if not ok then
    S.running, S.error = false, tostring(err)
    Print("dump error: " .. S.error)
  end
end

-- Flush a half-finished probe so logout still persists what we found.
local function FlushPending()
  local p = pending
  if not p then return end
  if p.ticker then p.ticker:Cancel() end
  pending = nil
  local count = 0
  for _ in pairs(p.out) do count = count + 1 end
  if count > 0 then p.dump.prices = p.out end
  CommitDump(p.dump, "partial_id_probe", count)
end

local function Status()
  Print("Auctionator API: " .. (APIv1() and "present" or "MISSING")
    .. " | db realm key: " .. tostring(S.dbRealmKey or "unknown")
    .. " | prices_from: " .. S.source)
  Print(string.format("last dump: %s | prices: %d | history: %d | vendor: %d",
    (S.lastRun > 0 and date("%Y-%m-%d %H:%M:%S", S.lastRun)) or "never", S.prices, S.history, S.vendor))
  local d = DecadesMarketDump
  if d and d.craft then
    Print(string.format("craft: api=%s prof=%s known=%s spellbook=%s bags=%s",
      tostring(d.craft.api), tostring((d.meta and d.meta.craft_professions) or "?"),
      tostring(d.craft.known and #d.craft.known or "?"),
      tostring(d.craft.spellbook and #d.craft.spellbook or "?"),
      tostring((d.meta and d.meta.bag_items) or "?")))
  end
  if d and d.meta then
    Print(string.format("saved set: %s realm=%s faction=%s prices=%s from=%s",
      tostring(date("%Y-%m-%d %H:%M", tonumber(d.meta.when) or 0)), tostring(d.meta.realm),
      tostring(d.meta.faction), tostring(d.meta.price_count), tostring(d.meta.prices_from)))
  else
    Print("saved set: none yet")
  end
  if S.error then Print("last error: " .. tostring(S.error)) end
end

SLASH_DMDUMP1 = "/dmdump"
SLASH_DECADESMARKET1 = "/decadesmarket"
SlashCmdList["DMDUMP"] = function(arg)
  if type(arg) == "string" and string.lower(arg) == "status" then Status() else RunDump(true) end
end
SlashCmdList["DECADESMARKET"] = function() Status() end

local frame = CreateFrame("Frame", ADDON .. "Frame", UIParent)
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:SetScript("OnEvent", function(self, event)
  if event == "PLAYER_LOGIN" then
    local function scheduled() RunDump(false) end
    if C_Timer and C_Timer.After then
      C_Timer.After(LOGIN_DELAY, scheduled)
      C_Timer.After(RETRY_DELAY, scheduled)
    else
      scheduled()
    end
  elseif event == "PLAYER_LOGOUT" then
    FlushPending()
  end
end)
