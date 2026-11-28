-- Budget.lua -- keeps the saved file loadable (2.12.4).
--
-- The client reads each SavedVariables file as ONE Lua chunk, and a Lua 5.1 chunk holds at most 262143 distinct
-- constants (every distinct string and every distinct number, table keys included). Past that the whole file fails
-- to load ("constant table overflow"), the addon starts empty and the next logout overwrites the history.
-- DecadesMarketDB and DecadesMarketPrices share one file, so they share one budget.
--
-- Most constants came from sell-through rates (Store.lua: sr), decayed floats that were each a unique number.
-- 2.12.4 rounds them where they are made; this file is the safety net: at PLAYER_LOGOUT (registered last, so it runs
-- after Dump and Bridge have written) it counts the distinct constants and, only when the count is above
-- WARN_AT, removes the least valuable data until it is under TARGET. The next login says so in chat.
--
-- Trim order, cheapest loss first:
--   1 round every sr number to 2 decimals (idempotent; costs nothing a reader can see)
--   2 drop the per-version sell-through (vr[k].sr) and versions not listed for a week
--   3 cut per-version history to 14 days
--   4 cut all history to 21 days
--   5 drop the per-version table entirely
--   6 drop the items whose newest price is oldest, a tenth at a time
local ADDON, ns = ...

local Budget = {}
ns.Budget = Budget

Budget.LIMIT = 262143 -- 2^18 - 1, Lua 5.1 MAXARG_Bx
Budget.WARN_AT = 215000 -- above this at logout the data is trimmed
Budget.TARGET = 190000  -- and trimmed until it is under this (a test lowers both)

local function Round2(x) return math.floor(x * 100 + 0.5) / 100 end
Budget.Round2 = Round2

-- ---------------------------------------------------------------- counting
-- Distinct strings + distinct numbers over the given root tables. Array-part integer keys are written without a
-- key by the client and so are not constants. A table reachable twice is walked once (its constants are the same).
function Budget.Count(roots)
  local strs, nums, seen = {}, {}, {}
  local n = 0
  local stack = {}
  for _, r in ipairs(roots) do if type(r) == "table" then stack[#stack + 1] = r end end
  while #stack > 0 do
    local t = stack[#stack]
    stack[#stack] = nil
    if not seen[t] then
      seen[t] = true
      local len = #t
      for k, v in pairs(t) do
        local tk = type(k)
        if tk == "string" then
          if not strs[k] then strs[k] = true; n = n + 1 end
        elseif tk == "number" then
          if not (k >= 1 and k <= len and k == math.floor(k)) and not nums[k] then nums[k] = true; n = n + 1 end
        end
        local tv = type(v)
        if tv == "string" then
          if not strs[v] then strs[v] = true; n = n + 1 end
        elseif tv == "number" then
          if v == v and not nums[v] then nums[v] = true; n = n + 1 end
        elseif tv == "table" then
          stack[#stack + 1] = v
        end
      end
    end
  end
  return n
end

local function Roots()
  return { rawget(_G, "DecadesMarketDB"), rawget(_G, "DecadesMarketPrices") }
end

-- ---------------------------------------------------------------- trimming
local function EachItem(fn)
  local P = rawget(_G, "DecadesMarketPrices")
  if type(P) ~= "table" or type(P.realms) ~= "table" then return end
  for _, rec in pairs(P.realms) do
    if type(rec) == "table" and type(rec.items) == "table" then
      for key, e in pairs(rec.items) do
        if type(e) == "table" then fn(rec.items, key, e) end
      end
    end
  end
end

-- round the numbers of one sell-through record; returns how many it changed
local function RoundSr(sr)
  if type(sr) ~= "table" then return 0 end
  local changed = 0
  for _, name in ipairs({ "s", "h" }) do
    local a = sr[name]
    if type(a) == "table" then
      for i = 1, 5 do
        local v = a[i]
        if type(v) == "number" then
          local r = Round2(v)
          if r ~= v then a[i] = r; changed = changed + 1 end
        end
      end
    end
  end
  return changed
end

function Budget.RoundAll()
  local changed = 0
  EachItem(function(_, _, e)
    changed = changed + RoundSr(e.sr)
    if type(e.vr) == "table" then
      for _, ve in pairs(e.vr) do if type(ve) == "table" then changed = changed + RoundSr(ve.sr) end end
    end
  end)
  return changed
end

local function CutHistory(e, cutoff)
  for _, name in ipairs({ "h", "l", "a", "k", "c" }) do
    local sub = e[name]
    if type(sub) == "table" then
      for d in pairs(sub) do if (tonumber(d) or 0) <= cutoff then sub[d] = nil end end
    end
  end
  return type(e.h) == "table" and next(e.h) ~= nil
end

local function Newest(e)
  local best = 0
  if type(e.h) == "table" then
    for d in pairs(e.h) do local n = tonumber(d) or 0; if n > best then best = n end end
  end
  return best
end

local function Today()
  local ok, d = pcall(function() return ns.Data.ScanDay() end)
  return ok and tonumber(d) or 0
end

local STAGES = {
  { name = "rounded sell-through numbers", run = function() Budget.RoundAll() end },
  { name = "dropped per-version sell-through and stale versions", run = function()
    local weekAgo = time() - 7 * 86400
    EachItem(function(_, _, e)
      if type(e.vr) == "table" then
        for k, ve in pairs(e.vr) do
          if type(ve) ~= "table" or (tonumber(ve.lt) or 0) < weekAgo then e.vr[k] = nil else ve.sr = nil end
        end
        if next(e.vr) == nil then e.vr = nil end
      end
    end)
  end },
  { name = "cut per-version history to 14 days", run = function()
    local cutoff = Today() - 14
    EachItem(function(_, _, e)
      if type(e.vr) == "table" then
        for k, ve in pairs(e.vr) do
          if type(ve) ~= "table" or not CutHistory(ve, cutoff) then e.vr[k] = nil end
        end
        if next(e.vr) == nil then e.vr = nil end
      end
    end)
  end },
  { name = "cut history to 21 days", run = function()
    local cutoff = Today() - 21
    EachItem(function(items, key, e)
      if not CutHistory(e, cutoff) then items[key] = nil end
    end)
  end },
  { name = "dropped per-version prices", run = function()
    EachItem(function(_, _, e) e.vr = nil; e.vt = nil end)
  end },
}

-- last resort: forget the items not seen for longest, a tenth of each realm per round
local function DropOldest()
  local P = rawget(_G, "DecadesMarketPrices")
  if type(P) ~= "table" or type(P.realms) ~= "table" then return false end
  local did = false
  for _, rec in pairs(P.realms) do
    if type(rec) == "table" and type(rec.items) == "table" then
      local list = {}
      for key, e in pairs(rec.items) do list[#list + 1] = { key = key, d = type(e) == "table" and Newest(e) or 0 } end
      if #list > 0 then
        table.sort(list, function(a, b) return a.d < b.d end)
        for i = 1, math.max(1, math.floor(#list / 10)) do rec.items[list[i].key] = nil end
        did = true
      end
    end
  end
  return did
end

-- Trim until under TARGET. Returns before, after, and what was done.
function Budget.Trim()
  local before = Budget.Count(Roots())
  local after, done = before, {}
  for _, st in ipairs(STAGES) do
    if after <= Budget.TARGET then break end
    local ok, err = pcall(st.run)
    if not ok then ns.Fail("budget " .. st.name, err) end
    done[#done + 1] = st.name
    after = Budget.Count(Roots())
  end
  local rounds = 0
  while after > Budget.TARGET and rounds < 10 do
    rounds = rounds + 1
    if not DropOldest() then break end
    after = Budget.Count(Roots())
    if rounds == 1 then done[#done + 1] = "dropped the items not seen for longest" end
  end
  return before, after, done
end

-- ---------------------------------------------------------------- hooks
ns.RegisterEvent("PLAYER_LOGOUT", function()
  local db = ns.db
  local n = Budget.Count(Roots())
  if db then db.budget = { count = n, at = time() } end
  if n <= Budget.WARN_AT then return end
  local before, after, done = Budget.Trim()
  if db then
    db.budget = { count = after, at = time(), trimmed = { before = before, after = after, did = table.concat(done, "; ") } }
  end
end)

-- one-time rounding of what an older version saved, then a note about any trim the last logout made
ns.RegisterEvent("PLAYER_LOGIN", function()
  ns.After(8, function()
    local ok, changed = pcall(Budget.RoundAll)
    local db = ns.db
    local b = db and db.budget
    if b and b.trimmed then
      ns.Print(string.format("Saved data was over the game's file limit (%d of %d constants) and was trimmed to %d: %s.",
        b.trimmed.before, Budget.LIMIT, b.trimmed.after, b.trimmed.did))
      b.trimmed = nil
    end
  end)
end)

ns.RegisterSlash("budget", function()
  local n = Budget.Count(Roots())
  ns.Print(string.format("saved-file budget: %d of %d constants used (%.0f%%); trims start at %d.",
    n, Budget.LIMIT, 100 * n / Budget.LIMIT, Budget.WARN_AT))
end, "how close the saved file is to the game's load limit")
