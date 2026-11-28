-- ToolsFarm.lua -- 2.8.0: farming. What is worth farming, from your scan's prices and Polestar's sources, and a
-- Polestar guide that walks you to the spot.
--
-- Polestar (an optional addon; interface 16001) knows where every item comes from: its Codex (the load-on-demand
-- addon Polestar_Codex) lists the NPCs that drop it with the chance, and the objects (herbs, veins, chests) that hold
-- it. Polestar.Lookup.Sources("item", id[, direct]) ranks those sources for this character, with an EFFORT
-- estimate in seconds per unit (drops: 100 / chance kills x Polestar's seconds per kill for that mob level against
-- yours, elites x3, a rare's respawn, a dungeon run per kill; objects: 100 / chance x 120s to find the next spawn).
-- Polestar.Lookup.Guide("item", id[, index]) builds a guide tab to one source (the index-th row of that ranking) and
-- opens it, with its arrow and walking route. Nothing of Polestar's code is copied here; it is called, existence-
-- checked and pcall-guarded, and every part of this file degrades to a refusal when Polestar is absent.
--
--   Tools.FarmCheck() -> { ok } | Fail("nopolestar" | "farmoff"): whether a guide can be asked for. Loads nothing.
--   Tools.Farm(id, pick) -> { ok, guideId, index } | Fail: opens Polestar's guide to the item's best farm source
--     (a drop or an object this character can reach), or to `pick` ({ type, label, zone }, a row of FarmSources);
--     without a farm source, to Polestar's own best source (a vendor or a quest). From a click only.
--   Tools.FarmSources(id) -> { ok, rows = { { type, label, zone, chance, effort, travel, available, why, dungeon,
--     guideable, units (per hour), gold (net per hour at the market price) } }, price, net } | Fail
--   Tools.FarmList(opts) -> { ok, rows = { { id, price, net, units, gold, perDay, grade, src (the row's best farm
--     source), sources (how many farm sources it has) } }, total, read, candidates, working, phase, note } | Fail
--     opts.kind = "all" | "drop" | "object"; opts.reach (default true): only sources this character can reach (the
--     mob is not more than 5 levels above, the dungeon's level is met); opts.dungeons (default false): include drops
--     inside dungeons and raids.
--
-- The list is read in the background, time-budgeted (FARM_BUDGET_MS per frame), and only while it is being looked at:
-- first every priced item is checked against the Codex for a drop or object source at all, then the sources of
-- those are ranked, dearest items first. The result is kept for FARM_RECHECK seconds or until your level changes.
-- The first look loads Polestar_Codex (a large data addon): one short pause, once per session.
-- Rates are Polestar's estimates, not measurements: a drop can come in stacks, other players take spawns, and the
-- market only takes so many units a day (SELLS / DAY).
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local floor, min, max = math.floor, math.min, math.max

local FARM_TYPES = { drop = true, object = true }

local function PS()
  local P = rawget(_G, "Polestar")
  if type(P) == "table" and type(P.Lookup) == "table" then return P end
  return nil
end
local function Clock()
  if type(debugprofilestop) == "function" then return debugprofilestop() end
  return ((type(GetTime) == "function" and GetTime()) or 0) * 1000
end
local function Now() return (type(GetTime) == "function" and GetTime()) or time() end
local function Level()
  local l
  pcall(function() if type(UnitLevel) == "function" then l = UnitLevel("player") end end)
  return tonumber(l) or 0
end

-- ---------------------------------------------------------------- Polestar
function Tools.FarmCheck()
  local P = PS()
  if not P or type(P.Lookup.Sources) ~= "function" or type(P.Lookup.Guide) ~= "function" then return I.Fail("nopolestar") end
  if type(P.Get) == "function" then
    local ok, on = pcall(P.Get, "lookup.enabled")
    if ok and not on then return I.Fail("farmoff") end
  end
  return { ok = true }
end

local function Sources(id, direct)
  local P = PS()
  if not P or type(P.Lookup.Sources) ~= "function" then return nil end
  local ok, list = pcall(P.Lookup.Sources, "item", id, direct)
  if not ok or type(list) ~= "table" then return nil end
  return list
end

-- a Polestar ranking -> its farm rows (drops and objects with an effort), best first: reachable, then most per hour
local function FarmRows(list)
  local out = {}
  for i, r in ipairs(list) do
    local effort = type(r) == "table" and tonumber(r.effort) or nil
    if effort and effort > 0 and FARM_TYPES[r.type] then
      out[#out + 1] = {
        type = r.type, label = type(r.label) == "string" and r.label or "?", zone = type(r.zone) == "string" and r.zone or nil,
        chance = tonumber(r.chance), effort = effort, travel = tonumber(r.travel),
        available = r.available and true or false, why = type(r.whyText) == "string" and r.whyText or nil,
        guideable = r.guideable and true or false, dungeon = r.instance ~= nil or nil,
        units = 3600 / effort, index = i,
      }
    end
  end
  table.sort(out, function(a, b)
    if a.available ~= b.available then return a.available end
    if a.units ~= b.units then return a.units > b.units end
    return a.index < b.index
  end)
  return out
end

local function Want(r, opts)
  local kind = opts.kind or "all"
  if kind ~= "all" and r.type ~= kind then return false end
  if opts.reach ~= false and not r.available then return false end
  if not opts.dungeons and r.dungeon then return false end
  return true
end

local function PriceOf(id)
  local p = ns.Data.Price(id)
  p = tonumber(p)
  if not p or p <= 0 then return nil end
  return p, I.Cut(p)
end

function Tools.FarmSources(id)
  id = tonumber(id)
  if not id then return I.Fail("noitem") end
  local c = Tools.FarmCheck()
  if not c.ok then return c end
  local list = Sources(id, true)
  if not list then return I.Fail("farmerror") end
  local rows = FarmRows(list)
  local price, net = PriceOf(id)
  for _, r in ipairs(rows) do r.gold = net and net * r.units or nil end
  return { ok = true, rows = rows, price = price, net = net }
end

-- what Lookup.Guide answers when it builds nothing -> our reason key
local GUIDE_ERR = { disabled = "farmoff", missing = "nocodex", unavailable = "nocodex", empty = "nocodex",
                    nosource = "nofarm", noguide = "nofarm", unknown = "nofarm", mount = "nofarm", tabs = "farmtabs" }

-- 2.8.1: one farm tab, not one per click. Polestar re-checks EVERY open guide tab on every update (Core/Engine.lua,
-- evaluate: up to 10 times a second, on XP, loot, money, quest-log events), so tabs left open cost the player
-- frames. Before a guide to another item opens, the farm tab this addon opened last (DecadesMarketDB.tools.farmGuide)
-- is closed. A guide to the same item Polestar reloads in its own tab itself (Lookup/Guide.lua, openTab). Only that
-- one tab is ever touched: a lookup tab the player opened is left alone.
local function GuideIdOf(P, id)
  local f = P.Lookup.GuideId
  if type(f) == "function" then
    local ok, gid = pcall(f, "item", id)
    if ok and type(gid) == "string" then return gid end
  end
  return "lookup/item/" .. tostring(id)
end

local function CloseOurFarmTab(P, nextId)
  local st = I.State()
  local prev = st and st.farmGuide
  if type(prev) ~= "string" or prev == nextId or not prev:find("^lookup/") then return false end
  local E = P.Engine
  if type(E) ~= "table" or type(E.TabLiveSteps) ~= "function" or type(E.CloseTab) ~= "function" then return false end
  local ok, list = pcall(E.TabLiveSteps)
  if not ok or type(list) ~= "table" then return false end
  for i, t in ipairs(list) do
    if type(t) == "table" and type(t.guide) == "table" and t.guide.id == prev then
      local closed = pcall(E.CloseTab, i, true)
      if closed then st.farmGuide = nil end
      return closed
    end
  end
  st.farmGuide = nil   -- the player closed it already
  return false
end

function Tools.Farm(id, pick)
  local c = Tools.FarmCheck()
  if not c.ok then return c end
  id = tonumber(id)
  if not id then return I.Fail("noitem") end
  local P = PS()
  -- Polestar builds its guide from its own route-ranked list (Sources without `direct`): find the source in that one
  local index
  local list = Sources(id, nil)
  if list then
    if type(pick) == "table" then
      for i, r in ipairs(list) do
        if type(r) == "table" and r.type == pick.type and r.label == pick.label and r.zone == pick.zone and r.guideable then index = i break end
      end
    end
    if not index then
      for _, r in ipairs(FarmRows(list)) do
        if r.available and r.guideable then index = r.index break end
      end
    end
  end
  CloseOurFarmTab(P, GuideIdOf(P, id))
  local ok, gid, err = pcall(P.Lookup.Guide, "item", id, index)
  if not ok then return I.Fail("farmerror", "(" .. tostring(gid) .. ")") end
  if not gid then
    local key = GUIDE_ERR[err] or "farmerror"
    return I.Fail(key, key == "farmerror" and err and ("(" .. tostring(err) .. ")") or nil)
  end
  local st = I.State()
  if st then st.farmGuide = type(gid) == "string" and gid or nil end
  local row = index and list and list[index]
  ns.Print(string.format("Polestar guide opened: %s%s.", I.Name(id),
    (type(row) == "table" and type(row.label) == "string") and (" from " .. row.label .. (row.zone and (", " .. row.zone) or "")) or ""))
  return { ok = true, guideId = gid, index = index }
end

-- ---------------------------------------------------------------- the background read
local farmed = {}      -- id -> { t, level, rows = FarmRows } (session only)
local job = { phase = 0, running = false, asked = 0, ids = {}, i = 1, cands = {}, j = 1, level = 0, t = 0, lastFire = 0 }

local function HasFarmSource(P, id)
  local C = P.Codex
  if type(C) ~= "table" or type(C.Item) ~= "function" then return true end   -- no prefilter: let Sources decide
  local ok, rec = pcall(C.Item, id)
  if not ok or type(rec) ~= "table" or type(rec.sources) ~= "table" then return false end
  for _, s in ipairs(rec.sources) do
    if type(s) == "table" and FARM_TYPES[s.type] then return true end
  end
  return false
end

local function Restart()
  job.ids, job.i, job.cands, job.j = {}, 1, {}, 1
  local tbl = ns.Data.PriceTable()
  if type(tbl) == "table" then
    for k in pairs(tbl) do
      local id = tonumber(k)
      if id and id > 0 and id == floor(id) then
        local p = PriceOf(id)
        if p and p >= K.FARM_MIN_PRICE then job.ids[#job.ids + 1] = id end
      end
    end
  end
  table.sort(job.ids)
  job.phase, job.level, job.t = 1, Level(), time()
end

local Step
Step = function()
  job.timer = false
  if not job.running then return end
  if Now() - job.asked > K.FARM_IDLE then job.running = false; return end   -- nobody is looking: stop until asked
  local P = PS()
  if not P then job.running = false; return end
  local t0 = Clock()
  while job.running and Clock() - t0 < K.FARM_BUDGET_MS do
    if job.phase == 1 then
      local id = job.ids[job.i]
      if not id then
        -- the dearest items first, so the useful rows arrive early
        local price = {}
        for _, x in ipairs(job.cands) do price[x] = PriceOf(x) or 0 end
        table.sort(job.cands, function(a, b) if price[a] ~= price[b] then return price[a] > price[b] end return a < b end)
        while #job.cands > K.FARM_CANDIDATES do job.cands[#job.cands] = nil end
        job.phase = 2
      else
        job.i = job.i + 1
        if HasFarmSource(P, id) then job.cands[#job.cands + 1] = id end
      end
    elseif job.phase == 2 then
      local id = job.cands[job.j]
      if not id then
        job.phase, job.running = 3, false
      else
        job.j = job.j + 1
        local f = farmed[id]
        if not (f and f.level == job.level and time() - f.t < K.FARM_RECHECK) then
          local list = Sources(id, true)
          farmed[id] = { t = time(), level = job.level, rows = list and FarmRows(list) or {} }
        end
      end
    else
      job.running = false
    end
  end
  if Now() - job.lastFire > 0.5 or not job.running then
    job.lastFire = Now()
    if ns.Fire then ns.Fire("TOOLS_CHANGED", "farm") end
  end
  if job.running then
    job.timer = true
    ns.After(0, Step)
  end
end

local function Kick()
  job.asked = Now()
  local stale = job.phase == 0 or job.level ~= Level() or (job.phase == 3 and time() - job.t > K.FARM_RECHECK)
  if stale then Restart() end
  if job.phase ~= 3 and not job.running then
    job.running = true
    if not job.timer then job.timer = true; ns.After(0, Step) end
  end
end

-- after a scan the prices (and so the candidates) change: read again on the next look
if ns.On then ns.On("PRICES_CHANGED", function() if job.phase == 3 then job.phase = 0 end end) end

function Tools.FarmList(opts)
  opts = opts or {}
  if not ns.Data.PriceTable() then return I.Fail("noscan") end
  local c = Tools.FarmCheck()
  if not c.ok then return c end
  Kick()
  local rows = {}
  for _, id in ipairs(job.cands) do
    local f = farmed[id]
    if f and #f.rows > 0 then
      local best, n = nil, 0
      for _, r in ipairs(f.rows) do
        if Want(r, opts) then
          n = n + 1
          if not best then best = r end
        end
      end
      local price, net = PriceOf(id)
      if best and net then
        local row = { id = id, price = price, net = net, units = best.units, gold = net * best.units, src = best, sources = n, grade = "none" }
        local _, grade, info = ns.Data.TimeToSell(id, price)
        row.grade = grade or "none"
        if info and info.rate and info.rate > 0 and row.grade ~= "none" then row.perDay = info.rate * 24 end
        rows[#rows + 1] = row
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.gold ~= b.gold then return a.gold > b.gold end
    return a.id < b.id
  end)
  local total = #rows
  local limit = opts.limit or K.FARM_LIST_MAX
  while #rows > limit do rows[#rows] = nil end
  local read = job.phase == 3 and #job.cands or (job.phase == 2 and job.j - 1 or 0)
  local r = { ok = true, rows = rows, total = total, read = read, candidates = #job.cands, checked = job.i - 1,
              priced = #job.ids, working = job.phase ~= 3, phase = job.phase }
  if total == 0 then
    if job.phase ~= 3 then
      r.note = "Reading Polestar's sources for your priced items; rows appear as they are read."
    else
      r.note = string.format("None of the %d priced items with a drop or gathering source passes these filters.", #job.cands)
    end
  end
  return r
end

-- ---------------------------------------------------------------- /dm farm
I.Slash("farm", function(rest)
  rest = rest or ""
  if rest:match("^%s*$") then
    local r = Tools.FarmList()
    if not r.ok then ns.Print(r.reason) return end
    if r.working then ns.Print("Still reading Polestar's sources; open /dm open farm to watch the list fill.") end
    if #r.rows == 0 then ns.Print(r.note or "Nothing to farm yet.") return end
    for i = 1, min(8, #r.rows) do
      local x = r.rows[i]
      ns.Print(string.format("  %s  ~%s an hour (%.0f an hour from %s%s)", I.Name(x.id), I.Money(floor(x.gold)), x.units,
        x.src.label, x.src.zone and (", " .. x.src.zone) or ""))
    end
    return
  end
  local id = I.ParseItem(rest)
  if not id then
    if not (I.SayMatches and I.SayMatches(rest)) then ns.Print("usage: /dm farm [item]") end
    return
  end
  local r = Tools.Farm(id)
  if not r.ok then ns.Print(r.reason) end
end, "farm [item] - the best items to farm, or a Polestar guide to where an item drops")
