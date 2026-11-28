-- ToolsPerf.lua -- 2.8.1: /dm perf, a before-and-after meter for how smoothly the game runs, and how much of it
-- Polestar and this addon take.
--
--   /dm perf start [label]   start a run (label: "before", "no routes", ...); it stops by itself after 30 minutes
--   /dm perf stop            end the run, print its summary and keep it (the last 10 runs, DecadesMarketDB.tools.perfRuns)
--   /dm perf report [a] [b]  two kept runs side by side (default: the last two), with the change
--   /dm perf list | clear    the kept runs | forget them
--
-- What a run measures:
--   * every frame's time, from this addon's own OnUpdate (an unnamed frame, one addition per frame): frames a second,
--     the share of frames slower than 33 ms (under 30 a second), hitches of 50 ms and 100 ms or more, the worst frame;
--   * every SAMPLE_EVERY seconds, the game's own addon profiler (C_AddOnProfiler, the source Polestar's /polestar perf
--     reads too) when the client has it on: each loaded Polestar addon's and this addon's recent average milliseconds
--     a frame, all addons together and the whole game, and how many frames each took over 10 and 50 ms during the run;
--   * at the start and the end, the memory each of them holds (UpdateAddOnMemoryUsage, which itself takes a moment:
--     it runs before the frame timing starts and after it stops) and all addons' Lua memory together.
-- Nothing personal is kept: no names, realm or position, only the zone's name for the label.
-- A fair comparison: the same activity, in the same place, for about the same time (10 minutes or more).
local ADDON, ns = ...
local Tools = ns.Tools
local I = Tools.I

local floor, max = math.floor, math.max
local format = string.format

local RUN_MAX = 10
local SAMPLE_EVERY = 5
local AUTO_STOP = 1800
local SKIP_FRAMES = 3          -- the first frames after the start carry the memory read
local SLOW_MS, HITCH_MS, BIG_MS = 33.4, 50, 100

local run = nil
local driver = nil

local function Now() return (type(GetTime) == "function" and GetTime()) or time() end

local function Profiler()
  local P, E = rawget(_G, "C_AddOnProfiler"), rawget(_G, "Enum")
  local M = type(E) == "table" and E.AddOnProfilerMetric or nil
  if type(P) ~= "table" or type(M) ~= "table" or type(P.GetAddOnMetric) ~= "function" then return nil end
  if type(P.IsEnabled) == "function" then
    local ok, on = pcall(P.IsEnabled)
    if ok and on == false then return nil end
  end
  return P, M
end

local function IsLoaded(name)
  local A = rawget(_G, "C_AddOns")
  local f = (type(A) == "table" and A.IsAddOnLoaded) or rawget(_G, "IsAddOnLoaded")
  if type(f) ~= "function" then return false end
  local ok, r = pcall(f, name)
  return ok and r and true or false
end

-- the loaded addons a run watches: every Polestar part, and this one
local function Watched()
  local out = {}
  local A = rawget(_G, "C_AddOns")
  local num = (type(A) == "table" and A.GetNumAddOns) or rawget(_G, "GetNumAddOns")
  local info = (type(A) == "table" and A.GetAddOnInfo) or rawget(_G, "GetAddOnInfo")
  local n = 0
  if type(num) == "function" then
    local ok, v = pcall(num)
    n = ok and tonumber(v) or 0
  end
  for i = 1, n do
    local ok, name = pcall(info, i)
    if ok and type(name) == "string" and (name:find("^Polestar") or name == ADDON) and IsLoaded(name) then out[#out + 1] = name end
  end
  local mine = false
  for _, x in ipairs(out) do if x == ADDON then mine = true end end
  if not mine then out[#out + 1] = ADDON end
  return out
end

local function Memory(names)
  local out = {}
  local upd, get = rawget(_G, "UpdateAddOnMemoryUsage"), rawget(_G, "GetAddOnMemoryUsage")
  if type(upd) == "function" and type(get) == "function" and pcall(upd) then
    for _, name in ipairs(names) do
      local ok, kb = pcall(get, name)
      if ok and tonumber(kb) then out[name] = tonumber(kb) end
    end
  end
  local ok, all = pcall(collectgarbage, "count")
  out["*lua"] = ok and tonumber(all) or nil
  return out
end

-- one source's profiler figures now: recent average ms a frame, and the frame counts over 10 and 50 ms
local function Figures(get, M)
  local function one(metric)
    if metric == nil then return nil end
    local ok, v = pcall(get, metric)
    return ok and tonumber(v) or nil
  end
  local avg = one(M.RecentAverageTime)
  if avg == nil then return nil end
  return { avg = avg, o10 = one(M.CountTimeOver10Ms), o50 = one(M.CountTimeOver50Ms) }
end

local function Sample()
  if not run then return end
  local P, M = Profiler()
  if not P then return end
  run.samples = run.samples + 1
  local function take(key, get)
    local f = Figures(get, M)
    if not f then return end
    run.base[key] = run.base[key] or f
    run.last[key] = f
    run.sum[key] = (run.sum[key] or 0) + f.avg
    run.n[key] = (run.n[key] or 0) + 1
  end
  for _, name in ipairs(run.names) do take(name, function(m) return P.GetAddOnMetric(name, m) end) end
  if type(P.GetOverallMetric) == "function" then take("*all", P.GetOverallMetric) end
  if type(P.GetApplicationMetric) == "function" then take("*game", P.GetApplicationMetric) end
end

local function OnFrame(_, elapsed)
  local r = run
  if not r then return end
  r.seen = r.seen + 1
  if r.seen <= SKIP_FRAMES then return end
  local ms = (tonumber(elapsed) or 0) * 1000
  r.frames, r.secs = r.frames + 1, r.secs + (tonumber(elapsed) or 0)
  if ms >= SLOW_MS then r.slow = r.slow + 1 end
  if ms >= HITCH_MS then r.hitch = r.hitch + 1 end
  if ms >= BIG_MS then r.big = r.big + 1 end
  if ms > r.worst then r.worst = ms end
  local now = Now()
  if now - r.lastSample >= SAMPLE_EVERY then
    r.lastSample = now
    Sample()
  end
  if now - r.t0 >= AUTO_STOP then Tools.PerfStop("30 minutes") end
end

local function Zone()
  local f = rawget(_G, "GetRealZoneText")
  if type(f) ~= "function" then return nil end
  local ok, z = pcall(f)
  return ok and type(z) == "string" and z ~= "" and z or nil
end

-- Tools.PerfStart(label) -> { ok } | Fail("perfrunning")
function Tools.PerfStart(label)
  if run then return I.Fail("perfrunning") end
  local names = Watched()
  local mem = Memory(names)
  run = { label = (label and label ~= "") and label or ("run " .. date("%H:%M")), names = names, memStart = mem,
          t0 = Now(), started = time(), lastSample = Now(), seen = 0, frames = 0, secs = 0, slow = 0, hitch = 0, big = 0,
          worst = 0, samples = 0, base = {}, last = {}, sum = {}, n = {}, zone = Zone(), profiler = Profiler() ~= nil }
  Sample()
  if not driver then
    driver = CreateFrame("Frame")
    driver:SetScript("OnUpdate", OnFrame)
  end
  driver:Show()
  return { ok = true, label = run.label, profiler = run.profiler, names = names }
end

local function Summary(r, memEnd)
  local res = { label = r.label, at = r.started, secs = floor(r.secs + 0.5), zone = r.zone, profiler = r.profiler,
                fps = r.secs > 0 and r.frames / r.secs or nil, slowPct = r.frames > 0 and r.slow / r.frames * 100 or nil,
                hitch = r.hitch, big = r.big, worst = floor(r.worst + 0.5), addons = {} }
  local mins = max(r.secs / 60, 1 / 60)
  res.hitchMin = r.hitch / mins
  local function fig(key)
    local b, l, n = r.base[key], r.last[key], r.n[key]
    if not (l and n and n > 0) then return nil end
    return { avg = r.sum[key] / n, o10 = (l.o10 and b.o10) and (l.o10 - b.o10) or nil, o50 = (l.o50 and b.o50) and (l.o50 - b.o50) or nil }
  end
  local ps = { avg = 0, o10 = 0, o50 = 0, mem = 0, any = false }
  for _, name in ipairs(r.names) do
    local f = fig(name) or {}
    f.name, f.mem = name, memEnd[name] and memEnd[name] / 1024 or nil
    res.addons[#res.addons + 1] = f
    if name:find("^Polestar") then
      ps.any = true
      ps.avg = ps.avg + (f.avg or 0)
      ps.o10 = ps.o10 + (f.o10 or 0)
      ps.o50 = ps.o50 + (f.o50 or 0)
      ps.mem = ps.mem + (f.mem or 0)
    end
  end
  res.polestar = ps.any and ps or nil
  res.all, res.game = fig("*all"), fig("*game")
  res.luaMB = memEnd["*lua"] and memEnd["*lua"] / 1024 or nil
  return res
end

local function Store(res)
  local st = I.State()
  if not st then return end
  st.perfRuns = type(st.perfRuns) == "table" and st.perfRuns or {}
  local list = st.perfRuns
  list[#list + 1] = res
  while #list > RUN_MAX do table.remove(list, 1) end
end

local function Runs()
  local st = I.State()
  return st and type(st.perfRuns) == "table" and st.perfRuns or {}
end
Tools.PerfRuns = Runs

local function ms(v) return v and format("%.2f ms", v) or "-" end
local function num(v, f) return v and format(f or "%d", v) or "-" end
local function mb(v) return v and format("%.1f MB", v) or "-" end

local function Lines(res)
  local out = {}
  out[#out + 1] = format("Perf run \"%s\": %d:%02d%s", res.label, floor(res.secs / 60), res.secs % 60, res.zone and (" in " .. res.zone) or "")
  out[#out + 1] = format("  frames: %s a second, %s slower than 33 ms, %d hitches of 50 ms+ (%.1f a minute), %d of 100 ms+, worst %d ms",
    num(res.fps, "%.1f"), res.slowPct and format("%.1f%%", res.slowPct) or "-", res.hitch, res.hitchMin or 0, res.big, res.worst)
  if res.polestar then
    out[#out + 1] = format("  Polestar (all parts): %s a frame, %s frames over 10 ms, %s over 50 ms, %s held",
      ms(res.polestar.avg), num(res.polestar.o10), num(res.polestar.o50), mb(res.polestar.mem))
  end
  for _, a in ipairs(res.addons) do
    if a.name == ADDON or (a.avg and a.avg >= 0.05) or (a.mem and a.mem >= 1) then
      out[#out + 1] = format("    %s: %s a frame, %s over 10 ms, %s", a.name, ms(a.avg), num(a.o10), mb(a.mem))
    end
  end
  if res.all then out[#out + 1] = format("  all addons: %s a frame, %s frames over 10 ms", ms(res.all.avg), num(res.all.o10)) end
  if res.game then out[#out + 1] = format("  whole game: %s a frame", ms(res.game.avg)) end
  if res.luaMB then out[#out + 1] = format("  all addons' Lua memory: %s", mb(res.luaMB)) end
  if not res.profiler then out[#out + 1] = "  (the game's addon profiler is not available on this client: only frame times and memory were measured)" end
  return out
end
Tools.PerfLines = Lines

-- Tools.PerfStop(why) -> the run's summary (kept) | Fail("perfidle")
function Tools.PerfStop(why)
  if not run then return I.Fail("perfidle") end
  Sample()
  if driver then driver:Hide() end
  local r = run
  run = nil
  local res = Summary(r, Memory(r.names))
  res.stopped = why
  Store(res)
  return res
end

function Tools.PerfRunning() return run ~= nil, run and (Now() - run.t0) or nil, run and run.label or nil end

-- Tools.PerfCompare(a, b) -> lines: kept runs a and b (1 = oldest kept; default the last two) side by side
function Tools.PerfCompare(a, b)
  local list = Runs()
  if #list < 2 then return { "Keep two runs first: /dm perf start before ... /dm perf stop, change one thing, then the same again." } end
  a, b = tonumber(a) or (#list - 1), tonumber(b) or #list
  local A, B = list[a], list[b]
  if not (A and B) then return { format("There are %d kept runs (1 to %d).", #list, #list) } end
  local out = { format("Perf: #%d \"%s\" (%d min) against #%d \"%s\" (%d min)", a, A.label, floor(A.secs / 60), b, B.label, floor(B.secs / 60)) }
  local function row(name, x, y, f, lowerBetter)
    if x == nil and y == nil then return end
    local change = ""
    if x and y and x ~= 0 then
      local pct = (y - x) / math.abs(x) * 100
      local better = (lowerBetter and pct < 0) or (not lowerBetter and pct > 0)
      change = format("  %+.0f%%%s", pct, math.abs(pct) < 5 and "" or (better and " better" or " worse"))
    end
    out[#out + 1] = format("  %-26s %12s  ->  %-12s%s", name, x and format(f, x) or "-", y and format(f, y) or "-", change)
  end
  row("frames a second", A.fps, B.fps, "%.1f", false)
  row("slower than 33 ms (%)", A.slowPct, B.slowPct, "%.1f", true)
  row("hitches 50 ms+ a minute", A.hitchMin, B.hitchMin, "%.2f", true)
  row("worst frame (ms)", A.worst, B.worst, "%d", true)
  local pa, pb = A.polestar or {}, B.polestar or {}
  row("Polestar ms a frame", pa.avg, pb.avg, "%.2f", true)
  row("Polestar frames over 10 ms", pa.o10, pb.o10, "%d", true)
  row("Polestar memory (MB)", pa.mem, pb.mem, "%.1f", true)
  local function mine(r) for _, x in ipairs(r.addons or {}) do if x.name == ADDON then return x end end return {} end
  local ma, mb_ = mine(A), mine(B)
  row(ADDON .. " ms a frame", ma.avg, mb_.avg, "%.2f", true)
  row("all addons ms a frame", A.all and A.all.avg, B.all and B.all.avg, "%.2f", true)
  row("all addons' memory (MB)", A.luaMB, B.luaMB, "%.1f", true)
  if math.abs((A.secs or 0) - (B.secs or 0)) > 0.5 * max(A.secs or 0, B.secs or 0) then
    out[#out + 1] = "  (the two runs differ a lot in length: the frame counts over 10 ms are not comparable)"
  end
  return out
end

I.Slash("perf", function(rest)
  rest = rest or ""
  local word, tail = rest:match("^%s*(%S*)%s*(.-)%s*$")
  word = string.lower(word or "")
  if word == "start" then
    local r = Tools.PerfStart(tail)
    if not r.ok then ns.Print(r.reason) return end
    ns.Print(format("Perf run \"%s\" started%s. Play as you normally would; /dm perf stop when done (it stops by itself after 30 minutes).",
      r.label, r.profiler and "" or " (frame times and memory only: the game's addon profiler is not available)"))
  elseif word == "stop" then
    local r = Tools.PerfStop("asked")
    if r.ok == false then ns.Print(r.reason) return end
    for _, l in ipairs(Lines(r)) do ns.Print(l) end
    if #Runs() >= 2 then ns.Print("/dm perf report compares it with the run before.") end
  elseif word == "report" then
    local a, b = tail:match("^(%d+)%s+(%d+)$")
    for _, l in ipairs(Tools.PerfCompare(a, b)) do ns.Print(l) end
  elseif word == "list" then
    local list = Runs()
    if #list == 0 then ns.Print("No perf runs kept yet: /dm perf start <label>.") return end
    for i, r in ipairs(list) do
      ns.Print(format("  #%d %s  \"%s\"  %d min, %s a second, %.2f hitches a minute%s", i, date("%m-%d %H:%M", r.at), r.label,
        floor((r.secs or 0) / 60), r.fps and format("%.1f", r.fps) or "-", r.hitchMin or 0,
        r.polestar and format(", Polestar %.2f ms a frame", r.polestar.avg or 0) or ""))
    end
  elseif word == "clear" then
    local st = I.State()
    if st then st.perfRuns = {} end
    ns.Print("Perf runs forgotten.")
  else
    local on, secs, label = Tools.PerfRunning()
    if on then ns.Print(format("Perf run \"%s\" running for %d:%02d. /dm perf stop to end it.", label, floor(secs / 60), floor(secs) % 60)) end
    ns.Print("/dm perf start [label] | stop | report [a b] | list | clear  -  a before-and-after meter: frame times, hitches, and Polestar's and this addon's share")
  end
end, "perf start [label] | stop | report | list | clear - measure frame times and Polestar's and this addon's cost, before and after a change")
