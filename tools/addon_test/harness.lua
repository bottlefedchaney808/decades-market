-- harness.lua -- runs inside fengari (Lua 5.3). One fresh state per scenario.
-- Provided by run.js: __read(path), __exists(path), __write(path, text),
-- __report(scenario, step, status, detail), __luaparse(path) -> errmsg|nil,
-- HARNESS = { repo=, addon_dir=, out_dir=, scenario=, dump_file=, legacy_file= }
local real_debug, real_os, real_load = debug, os, load
local CFG = HARNESS
local SC = CFG.scenario
local G = _G

local H = { G = G, registered_events = {}, addons_loaded = {}, lua_errors = {}, msgs = {},
            item_cache = {}, bag_contents = {}, player = {} }
H.keys = {}

local function report(step, status, detail) __report(SC, step, status, detail or "") end
function H.lua_error(where, err)
  H.lua_errors[#H.lua_errors + 1] = tostring(where) .. ": " .. tostring(err)
end

local function chunk(path, name, ...)
  local src = __read(path)
  if not src then error("missing file " .. path) end
  local f, err = real_load(src, "@" .. name, "t")
  if not f then error(err) end
  return f(...)
end

-- ------------------------------------------------------------ serializer (WoW SavedVariables style)
local function ser(name, value)
  local out = { name .. " = " }
  local function scalar(v)
    if type(v) == "number" then
      if v == math.floor(v) and math.abs(v) < 2 ^ 53 then return string.format("%d", v) end
      return string.format("%.14g", v)
    elseif type(v) == "boolean" then return tostring(v)
    else return (string.gsub(string.format("%q", v), "\\\n", "\\n")) end
  end
  local function walk(v, depth)
    if type(v) ~= "table" then out[#out + 1] = scalar(v) return end
    out[#out + 1] = "{\n"
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      if type(a) == type(b) then return a < b end
      return type(a) == "number"
    end)
    for _, k in ipairs(keys) do
      if type(k) == "number" then out[#out + 1] = "[" .. scalar(k) .. "] = "
      else out[#out + 1] = "[" .. scalar(tostring(k)) .. "] = " end
      walk(v[k], depth + 1)
      out[#out + 1] = ",\n"
    end
    out[#out + 1] = "}"
  end
  walk(value, 0)
  out[#out + 1] = "\n"
  return table.concat(out)
end

-- ------------------------------------------------------------ boot
local dump_src = __read(CFG.dump_file)
if not dump_src then error("fixture dump not found: " .. tostring(CFG.dump_file)) end

-- fixtures need the dump before the clock exists (today comes from the data)
local sandbox = {}
local okLoad, dumpFn = pcall(real_load, dump_src, "@fixture", "t", sandbox)
dumpFn()
local SRC = sandbox.DecadesMarketDump or sandbox.ZinkoMarketDump
local today = 0
for _, e in pairs(SRC.prices) do if type(e.t) == "number" and e.t > today then today = e.t end end

H.scan_day0 = 1577836800 + 5 * 3600
H.start_time = H.scan_day0 + today * 86400 + 40000
local meta = SRC.meta or {}
H.player = { name = "Zinko", realm = meta.realm or "CAMWOW US2 Realm 6 PvP", faction = "Horde", money = 123456789 }
H.today = today

H.dump_src = SRC
local Fx = chunk(CFG.harness_dir .. "/fixtures.lua", "fixtures.lua", H)
chunk(CFG.harness_dir .. "/wowstub.lua", "wowstub.lua", H)
chunk(CFG.harness_dir .. "/ahmock.lua", "ahmock.lua", H)

local NO_AUC = { no_auctionator = true, own_only = true, sellthrough = true, scantest_answer = true,
                 scantest_silent = true, scan_failures = true, equiv = true, display = true, market_basis = true, board = true, tools = true }
local wantAuc = not NO_AUC[SC]
local wantBoard = not (SC == "no_board" or SC == "no_auctionator" or SC == "sellthrough" or SC == "scan_failures"
                       or SC == "scantest_answer" or SC == "scantest_silent" or SC == "equiv" or SC == "display" or SC == "market_basis" or SC == "real_store" or SC == "board" or SC == "tools" or SC == "tools_real")
if wantAuc then Fx.install_auctionator(H, SRC) else H.price_ids = {}; H.plan = {}; H.db = {} end
if wantAuc then Fx.install_bags(H, SRC) else
  Fx.install_bags = nil
  H.bag_contents = { [0] = { n = 4, { id = 2589, count = 20 }, { id = 2592, count = 5 } } }
end
if wantBoard then chunk(CFG.repo .. "/decades/MarketBoard.lua", "MarketBoard.lua") end

-- items the "client" already has cached
for i, id in ipairs(H.price_ids) do if i % 2 == 0 then H.item_cache[id] = true end end
H.item_cache[2589] = true
-- what a vendor PAYS for a cached item (C_Item.GetItemInfo return 11): the old fixture's vendor
-- figure where there is one, so every bag verdict branch stays covered; 0 = cannot be sold
H.item_sell = {}
if wantAuc then
  for id in pairs(H.item_cache) do
    local v = rawget(H.G, "AUCTIONATOR_VENDOR_PRICE_CACHE") and H.G.AUCTIONATOR_VENDOR_PRICE_CACHE[tostring(id)]
    H.item_sell[id] = (type(v) == "number") and v or 0
  end
end
H.recipes = { 2149, 2152, 3115, 99999 }
H.recipe_known = { [2149] = true, [2152] = true, [3115] = true }
H.known_spells = { [164] = true, [171] = true }

H.lock_globals()

-- leak detector: anything the addon assigns as a plain global
local leaks = {}
local ALLOWED = { "^DecadesMarket", "^SLASH_DM", "^SLASH_DECADESMARKET", "^SlashCmdList$", "^LibStub$" } -- 2.12.0: the shared library stub (Libs\)
setmetatable(G, { __newindex = function(t, k, v)
  local ok = false
  if type(k) == "string" then
    for _, pat in ipairs(ALLOWED) do if string.find(k, pat) then ok = true end end
  end
  if not ok then leaks[#leaks + 1] = tostring(k) end
  rawset(t, k, v)
end })

-- ------------------------------------------------------------ step runner
local failures = 0
local function step(name, fn, ...)
  local nsErrs = H.ns and H.ns.errors
  local nsErr0 = nsErrs and #nsErrs or 0
  local luaErr0 = #H.lua_errors
  local ok, err = xpcall(fn, real_debug.traceback, ...)
  local problems = {}
  if not ok then problems[#problems + 1] = tostring(err) end
  for i = luaErr0 + 1, #H.lua_errors do problems[#problems + 1] = "lua error: " .. H.lua_errors[i] end
  if nsErrs then for i = nsErr0 + 1, #nsErrs do problems[#problems + 1] = "ns error: " .. nsErrs[i] end end
  if #problems > 0 then
    failures = failures + 1
    report(name, "FAIL", table.concat(problems, "\n"))
  else
    report(name, "PASS", type(err) == "string" and err or "")
  end
  return ok
end
local function skip(name, why) report(name, "SKIP", why) end
local function check(cond, msg) if not cond then error(msg, 2) end end
local function eq(a, b, msg)
  if a ~= b then error((msg or "eq") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end
local function near(a, b, msg)
  if type(a) ~= "number" or type(b) ~= "number" or math.abs(a - b) > 1e-6 then
    error((msg or "near") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
  end
end
local function chatSince(n) local out = {} for i = n + 1, #H.chat do out[#out + 1] = H.chat[i] end return table.concat(out, "\n") end
local function has(text, pat) return string.find(text, pat, 1, true) ~= nil end

-- ------------------------------------------------------------ load the addon (toc order)
local ns = {}
H.ns = ns
local toc = __read(CFG.addon_dir .. "/DecadesMarket.toc")
local files = {}
if SC == "legacy_1_4_0" then
  files = { CFG.legacy_file }
else
  for line in string.gmatch(toc or "", "[^\r\n]+") do
    if not string.find(line, "^%s*##") and string.find(line, "%S") then
      files[#files + 1] = (string.gsub(line, "%s+$", ""))
    end
  end
end

local loaded = {}
local ADDON = "DecadesMarket"
-- Scenarios that model "no board anywhere" run as if the addon's own board file (BoardData.lua) were not
-- installed; the board scenarios (scan_steps.lua M.board) choose per case what is installed.
local DROP_BUNDLE = not wantBoard or CFG.scenario == "board"
for _, f in ipairs(files) do
  local path = (SC == "legacy_1_4_0") and f or (CFG.addon_dir .. "/" .. f)
  local label = "load " .. (SC == "legacy_1_4_0" and "DecadesMarket.lua (1.4.0)" or f)
  if f == "BoardData.lua" and DROP_BUNDLE and SC ~= "legacy_1_4_0" then
    -- not loaded in this scenario
  elseif not __exists(path) then
    skip(label, "file not present yet")
  else
    step(label, function()
      local perr = __luaparse(path)
      if perr then error("Lua 5.1 syntax: " .. perr) end
      local src = __read(path)
      -- 5.3-only constructs that luaparse's 5.1 mode may let through
      -- third-party libraries (Libs\) are checked by luaparse only: their block comments hold URLs
      local lib = string.find(f, "^Libs[\\/]") ~= nil
      for ln, line in ipairs(lib and {} or (function() local t = {} for l in string.gmatch(src, "([^\n]*)\n?") do t[#t + 1] = l end return t end)()) do
        local code = string.gsub(line, "%-%-.*$", "")
        code = string.gsub(code, '"[^"]*"', '""')
        code = string.gsub(code, "'[^']*'", "''")
        if string.find(code, "//", 1, true) or string.find(code, "<<", 1, true) or string.find(code, ">>", 1, true)
            or string.find(code, "goto%s") or string.find(code, "::%a") then
          error(f .. ":" .. ln .. ": 5.3-only syntax: " .. line)
        end
      end
      local fn, e = real_load(src, "@" .. f, "t")
      if not fn then error(e) end
      fn(ADDON, ns)
      loaded[f] = true
    end)
  end
end

local function has_file(f) return loaded[f] == true end
local function bootOK() return ns.RegisterEvent ~= nil or SC == "legacy_1_4_0" end

-- count messages
if ns.On then
  for _, m in ipairs({ "DB_READY", "DUMP_DONE", "PRICES_CHANGED", "WATCH_CHANGED", "SETTINGS_CHANGED", "LEDGER_CHANGED" }) do
    ns.On(m, function(...) H.msgs[m] = (H.msgs[m] or 0) + 1; H.last_msg = { m, ... } end)
  end
end

-- ------------------------------------------------------------ dump helpers
local function dumpNow() return rawget(G, "DecadesMarketDump") end
local OLD_META_KEYS = { "version", "when", "source", "addon_version", "realm", "faction", "region", "character",
  "db_realm_key", "scan_day0", "probe_id_cap", "auctionator", "prices_from", "price_count",
  "posting_history_items", "vendor_price_items", "craft_professions", "craft_known", "craft_spellbook",
  "bag_items", "diag" }
local OLD_TOP_KEYS = { "meta", "prices", "posting_history", "vendor_prices", "craft", "bags" }

local function checkDumpShape(d, opts)
  check(type(d) == "table", "DecadesMarketDump is not a table")
  for _, k in ipairs(OLD_TOP_KEYS) do check(type(d[k]) == "table", "missing top-level key " .. k) end
  for _, k in ipairs(OLD_META_KEYS) do check(d.meta[k] ~= nil, "missing meta." .. k) end
  for _, k in ipairs({ "api", "professions", "known", "spellbook" }) do check(d.craft[k] ~= nil, "missing craft." .. k) end
  if SC ~= "legacy_1_4_0" then
    eq(d.meta.addon_version, "2.22.1", "meta.addon_version")
    check(type(d.bag_qty) == "table", "missing bag_qty")
    check(type(d.meta.money) == "number", "missing meta.money")
    eq(d.meta.money, H.player.money, "meta.money")
  end
  eq(d.meta.version, 2, "meta.version")
  eq(d.meta.source, "DecadesMarket")
  eq(d.meta.character, "Zinko")
  eq(d.meta.realm, H.player.realm)
  eq(d.meta.scan_day0, wantAuc and H.scan_day0 or 1577836800, "scan_day0 comes from Auctionator.Constants (fallback without it)")
  if opts and opts.expectPrices then
    local n = 0
    for k, e in pairs(d.prices) do
      n = n + 1
      check(type(e.p) == "number" and e.e == 1, "price record shape for " .. tostring(k))
    end
    eq(n, d.meta.price_count, "meta.price_count vs prices")
    -- spot check against the fixture db
    local checked = 0
    for _, id in ipairs(H.price_ids) do
      local rec = d.prices[id]
      local entry = H.db[tostring(id)]
      check(rec, "price missing for item " .. id)
      eq(rec.p, entry.m, "prices[" .. id .. "].p")
      local last = H.plan[id][#H.plan[id]]
      eq(rec.t, last.day, "prices[" .. id .. "].t")
      eq(rec.h, last.high, "prices[" .. id .. "].h")
      eq(rec.q, last.qty, "prices[" .. id .. "].q")
      if last.low < last.high then eq(rec.l, last.low, "prices[" .. id .. "].l") else check(rec.l == nil, "l must be omitted when equal to h") end
      checked = checked + 1
      if checked >= 400 then break end
    end
  end
end

-- ------------------------------------------------------------ scenarios
local IDS = {}
local function pickIds()
  local ids = H.price_ids
  local function find(pred, from)
    for i = from or 1, #ids do if pred(ids[i]) then return ids[i] end end
  end
  local list = {}
  local function add(v) if v then for _, x in ipairs(list) do if x == v then return end end list[#list + 1] = v end end
  add(ids[1]); add(ids[#ids]); add(ids[math.floor(#ids / 2)])
  add(find(function(i) return i % 17 == 0 end))   -- stale
  add(find(function(i) return i % 13 == 0 and i % 17 ~= 0 end)) -- single day
  add(find(function(i) return #H.plan[i] >= 10 end))
  add(find(function(i) return H.db[tostring(i)].m >= 1000000 end))
  add(find(function(i) return H.db[tostring(i)].m < 60 end))
  if DecadesMarketBoard then
    for _, row in ipairs(DecadesMarketBoard.movers.up) do if H.db[tostring(row.i)] then add(row.i) break end end
    for _, row in ipairs(DecadesMarketBoard.flips) do if H.db[tostring(row.i)] then add(row.i) break end end
  end
  return list
end

local function windowRows(id)
  local rows = H.plan[id]
  local out = {}
  for _, r in ipairs(rows) do if r.day > H.today - 14 then out[#out + 1] = r end end
  return out
end

local function expectedStats(id)
  local entry = H.db[tostring(id)]
  local m = entry.m
  if not (m and m > 0) then return nil end
  local rows = H.plan[id]
  local win = windowRows(id)
  local e = { price = m, days = #win, qty = rows[#rows].qty }
  local sum = 0
  for _, r in ipairs(win) do
    if not e.lo or r.low < e.lo then e.lo = r.low end
    if not e.hi or r.high > e.hi then e.hi = r.high end
    sum = sum + r.low
  end
  if #win > 0 then e.avg = sum / #win else e.lo, e.hi, e.avg = m, m, m end
  if #win >= 2 then
    local p = 0
    for i = 1, #win - 1 do p = p + win[i].low end
    p = p / (#win - 1)
    e.changePct = (m - p) / p * 100
  end
  e.trend = "flat"
  if e.changePct then
    if e.changePct >= 5 then e.trend = "up" elseif e.changePct <= -5 then e.trend = "down" end
  end
  e.age = H.today - rows[#rows].day
  return e
end

local function expectedMovers()
  local up, down, nUp, nDown = {}, {}, 0, 0
  for _, id in ipairs(H.price_ids) do
    local rows = H.plan[id]
    local m = H.db[tostring(id)].m
    if m > 0 and #rows >= 2 then
      local d1, d2 = rows[#rows], rows[#rows - 1]
      if H.today - d1.day <= 3 and d2.low >= 50 and m >= 50 and (d1.qty or 0) >= 10 and (d2.qty or 0) >= 10 then   -- evidence floor: 10 units on both days
        local pct = (m - d2.low) / d2.low * 100
        if pct > 0 then nUp = nUp + 1; up[#up + 1] = { id = id, price = m, prev = d2.low, pct = pct }
        elseif pct < 0 then nDown = nDown + 1; down[#down + 1] = { id = id, price = m, prev = d2.low, pct = pct } end
      end
    end
  end
  table.sort(up, function(a, b) if a.pct ~= b.pct then return a.pct > b.pct end return a.id < b.id end)
  table.sort(down, function(a, b) if a.pct ~= b.pct then return a.pct < b.pct end return a.id < b.id end)
  return up, down, nUp, nDown
end

local function sellOf(id)       -- the vendor sell price the client mock reports (nil = unknown / unsellable)
  if not H.item_cache[id] then return nil end
  local v = H.item_sell[id]
  if v == nil then v = 100 end
  return v > 0 and v or nil
end

local function expectedBags()
  local qty = {}
  for bag = 0, 4 do
    local b = H.bag_contents[bag]
    if b then for s = 1, b.n do if b[s] then qty[b[s].id] = (qty[b[s].id] or 0) + b[s].count end end end
  end
  local items, ah, vd, best = {}, 0, 0, 0
  for id, n in pairs(qty) do
    local e = H.db[tostring(id)]
    local price = e and e.m or nil
    local vendor = sellOf(id)
    local ahu = price and math.floor(price * 0.95) or nil
    local b, unit = "none", 0
    if ahu and (not vendor or ahu >= vendor) then b, unit = "ah", ahu elseif vendor then b, unit = "vendor", vendor end
    if ahu then ah = ah + ahu * n end
    if vendor then vd = vd + vendor * n end
    best = best + unit * n
    items[#items + 1] = { id = id, count = n, price = price, vendor = vendor, value = unit * n, best = b }
  end
  table.sort(items, function(a, b) if a.value ~= b.value then return a.value > b.value end return a.id < b.id end)
  return items, ah, vd, best
end

-- ============================================================ steps
local function steps_core()
  step("harness self-check: strict mocks reject what the client rejects", function()
    local f = CreateFrame("Frame", nil, UIParent)
    local fs = f:CreateFontString(nil, "OVERLAY")
    local tex = f:CreateTexture()
    local function bad(label, fn)
      if pcall(fn) then error("harness wrongly accepted: " .. label) end
    end
    bad("unknown method on a Frame", function() f:NoSuchMethod() end)
    bad("SetBackdrop on a frame without BackdropTemplate", function() f:SetBackdrop({}) end)
    bad("FontString:SetText with no font set", function() fs:SetText("x") end)
    bad("SetScript on a FontString", function() fs:SetScript("OnEnter", nil) end)
    bad("Texture:SetGradientAlpha (removed)", function() tex:SetGradientAlpha() end)
    bad("OnTooltipSetItem script (removed)", function() GameTooltip:SetScript("OnTooltipSetItem", function() end) end)
    bad("OnClick on a plain Frame", function() f:SetScript("OnClick", function() end) end)
    bad("unknown anchor", function() f:SetPoint("MIDDLE") end)
    bad("unknown frame type", function() CreateFrame("Bogus") end)
    bad("SetSize(nil, n)", function() f:SetSize(nil, 5) end)
    bad("C_Timer.After without callback", function() C_Timer.After(1) end)
    bad("legacy GetContainerNumSlots global", function() GetContainerNumSlots(0) end)
    bad("os global", function() os.time() end)
    bad("io global", function() io.open("x") end)
    bad("debug global", function() debug.traceback() end)
    bad("GameTooltip:AddLine(nil)", function() GameTooltip:AddLine(nil) end)
    CreateFrame("Frame", nil, UIParent, "BackdropTemplate"):SetBackdrop({})
    f:CreateFontString(nil, "OVERLAY", "GameFontNormal"):SetText("ok")
    check(rawget(G, "GetItemInfo") == nil and rawget(G, "IsSpellKnown") == nil, "legacy globals must stay absent")
  end)
  step("DB init + defaults (user values preserved)", function()
    -- the SV a previous session left behind: partial, with one overridden default
    rawset(G, "DecadesMarketDB", { settings = { tooltip = false, minimap = { angle = 90 } },
      watch = { [2589] = { below = 500, added = 1 } } })
    local n = H.fire_event("ADDON_LOADED", "SomeOtherAddon")
    check(ns.db == nil, "db must not initialise for another addon's ADDON_LOADED")
    n = H.fire_event("ADDON_LOADED", ADDON)
    check(n >= 1, "no ADDON_LOADED handler fired")
    check(ns.db == G.DecadesMarketDB, "ns.db is not the DecadesMarketDB table")
    local s = ns.db.settings
    eq(s.tooltip, false, "user setting kept"); eq(s.tooltipTrend, true); eq(s.tooltipSignal, true); eq(s.tooltipStack, true)
    eq(s.alerts, true); eq(s.alertSound, true); eq(s.autoDumpAH, true)
    eq(s.minimap.angle, 90, "nested user value kept"); eq(s.minimap.hide, false)
    eq(s.window.point, "CENTER"); eq(s.window.x, 0); eq(s.window.y, 0); eq(s.window.tab, "pulse")
    eq(ns.db.watch[2589].below, 500, "watch entry kept")
    check(type(ns.db.snapshots) == "table", "snapshots default")
    eq(H.msgs.DB_READY, 1, "DB_READY fired once")
    eq(ns.VERSION, "2.22.1")
  end)
end

local function steps_login(expectData)
  step("PLAYER_LOGIN schedules the throttled dump", function()
    H.logged_in = true
    H.fire_event("PLAYER_LOGIN")
    check(H.pending_timers() >= 2, "expected the 8s and 45s timers, saw " .. H.pending_timers())
    check(dumpNow() == nil, "dump must not run synchronously at login")
  end)
  step("login dump at +8s (not before)", function()
    H.advance(7.5)
    check(dumpNow() == nil, "dump ran before the 8s delay")
    local mark = #H.chat
    H.advance(0.6)
    local d = dumpNow()
    check(d, "no dump after 8s")
    checkDumpShape(d, { expectPrices = expectData })
    if expectData then
      eq(d.meta.prices_from, "db_table")
      eq(d.meta.auctionator, 1)
      check(d.meta.price_count >= #H.price_ids, "price_count lower than the numeric items in the db")
      check(d.meta.forced == nil, "login dump must not be marked forced")
      check(has(chatSince(mark), "dump: "), "no 'dump:' chat line")
      check(next(d.posting_history) ~= nil, "posting_history empty")
      check(next(d.vendor_prices) ~= nil, "vendor_prices empty")
      eq(d.craft.api, "retail_recipes", "craft.api")
      eq(#d.craft.known, 3, "ownership-filtered recipes")
      eq(#d.craft.professions, 2, "professions")
      eq(d.meta.craft_known, 3)
      check(d.meta.diag.api_have ~= nil and type(d.meta.diag.apis) == "table", "diag block")
      -- bags / bag_qty
      local piles, qty = 0, 0
      for id, n in pairs(d.bags) do piles = piles + 1; check(type(n) == "number" and n >= 1) end
      for id, n in pairs(d.bag_qty) do qty = qty + n; check(d.bags[id], "bag_qty id missing from bags") end
      eq(d.meta.bag_items, piles)
      local exItems = expectedBags()
      local totalQty = 0
      for _, it in ipairs(exItems) do totalQty = totalQty + it.count; eq(d.bag_qty[it.id], it.count, "bag_qty[" .. it.id .. "]") end
      eq(qty, totalQty, "bag_qty total")
      local piles3 = {}
      for bag = 0, 4 do local b = H.bag_contents[bag]; for sl = 1, b.n do if b[sl] then piles3[b[sl].id] = (piles3[b[sl].id] or 0) + 1 end end end
      for id, np in pairs(piles3) do eq(d.bags[id], np, "bags[" .. id .. "] counts piles, not quantity") end
      local a3 = H.price_ids[3]
      check(d.bags[a3] >= 3 and d.bag_qty[a3] > d.bags[a3], "split stack: bag_qty counts real quantity")
    else
      eq(d.meta.prices_from, "none"); eq(d.meta.auctionator, 0); eq(d.meta.price_count, 0)
    end
    eq(H.msgs.DUMP_DONE and H.msgs.DUMP_DONE >= 1, true, "DUMP_DONE fired")
    __write(CFG.out_dir .. "/dump_login.lua", ser("DecadesMarketDump", d))
  end)
  step("45s retry is throttled", function()
    local mark = #H.chat
    local before = dumpNow()
    H.advance(40)
    check(has(chatSince(mark), "skipped, last dump"), "expected throttle message, chat: " .. chatSince(mark))
    check(dumpNow() == before, "throttled run replaced the dump")
  end)
end

local function steps_slash()
  step("/dmdump forces a dump (meta.forced=1)", function()
    local before = H.msgs.DUMP_DONE or 0
    check(G.SlashCmdList["DMDUMP"], "SlashCmdList.DMDUMP missing")
    eq(rawget(G, "SLASH_DMDUMP1"), "/dmdump")
    check(H.slash("/dmdump"), "/dmdump not routed")
    local d = dumpNow()
    eq(d.meta.forced, 1, "meta.forced")
    eq(H.msgs.DUMP_DONE, before + 1, "DUMP_DONE")
  end)
  step("/dmdump status", function()
    local mark = #H.chat
    check(H.slash("/dmdump status"))
    local t = chatSince(mark)
    check(has(t, "Auctionator API:"), "status header"); check(has(t, "last dump:"), "last dump line")
    check(has(t, "craft: api="), "craft line"); check(has(t, "saved set:"), "saved set line")
    mark = #H.chat
    check(H.slash("/dmdump STATUS"), "case-insensitive status")
    check(has(chatSince(mark), "last dump:"))
  end)
  step("/dm and /decadesmarket routing", function()
    check(rawget(G, "SLASH_DECADESMARKET1") == "/dm" and rawget(G, "SLASH_DECADESMARKET2") == "/decadesmarket", "slash aliases")
    local mark = #H.chat
    check(H.slash("/dm"), "/dm")
    if not (ns.UI and ns.UI.Toggle) then check(has(chatSince(mark), "commands"), "no UI: /dm must print help") end
    check(H.slash("/decadesmarket"), "/decadesmarket")
    mark = #H.chat
    check(H.slash("/dm help"))
    local t = chatSince(mark)
    for _, sub in ipairs({ "help", "dump", "status" }) do check(has(t, "/dm " .. sub), "help lacks /dm " .. sub) end
    mark = #H.chat
    check(H.slash("/dm definitely-not-a-command"))
    check(has(chatSince(mark), "unknown command"), "unknown sub message")
  end)
  step("every /dm subcommand runs (with and without args)", function()
    local mark = #H.chat
    H.slash("/dm help")
    local subs = {}
    for _, line in ipairs((function() local t = {} for l in string.gmatch(chatSince(mark), "[^\n]+") do t[#t + 1] = l end return t end)()) do
      local s = string.match(line, "^Decades Market /dm (%S+)")
      if s then subs[#subs + 1] = s end
    end
    H.subs = subs
    local ran = {}
    local sample = { H.price_ids[2] or 2589, 2589 }
    for _, s in ipairs(subs) do
      H.slash("/dm " .. s)
      H.slash("/dm " .. s .. " " .. sample[1])
      H.slash("/dm " .. s .. " |cff1eff00|Hitem:" .. sample[2] .. "::::::::60:::::|h[X]|h|r below 5s above 12g50s")
      H.slash("/dm " .. s .. " garbage ~~ !!")
      ran[#ran + 1] = s
    end
    H.advance(1)
    return table.concat(ran, ", ")
  end)
end

local function steps_ah()
  step("AUCTION_HOUSE_CLOSED marks the dump stale; it is built at logout (2.7.0: the close hitch)", function()
    check(ns.db.settings.autoDumpAH == true)
    H.advance(61)
    local d0 = dumpNow()
    local pc0, dd0 = H.msgs.PRICES_CHANGED or 0, H.msgs.DUMP_DONE or 0
    local mark = #H.chat
    H.fire_event("AUCTION_HOUSE_CLOSED")
    H.advance(5)
    check(dumpNow() == d0, "closing the house must not build the dump")
    eq(H.msgs.PRICES_CHANGED or 0, pc0, "closing the house changes no price")
    eq(H.msgs.DUMP_DONE or 0, dd0, "no dump work on close")
    check(ns.Dump.IsStale(), "the dump is marked stale")
    -- login throttle (600s) is independent: a login-style run right now is skipped
    local mark2 = #H.chat
    ns.Dump.Run(false)
    check(has(chatSince(mark2), "skipped, last dump"), "login throttle still applies to non-forced runs")
    -- what logout does
    check(ns.Dump.Flush(), "the stale dump is built by the logout flush")
    local d1 = dumpNow()
    check(d1 ~= d0, "logout flush wrote a new dump")
    check(d1.meta.forced == nil, "the logout dump is not a forced dump")
    check(not has(chatSince(mark), "dump: "), "the logout dump is quiet in chat")
    eq(H.msgs.DUMP_DONE or 0, dd0, "the logout dump refreshes nothing on screen")
    check(not ns.Dump.IsStale(), "fresh after the flush")
    check(not ns.Dump.Flush(), "nothing to do when nothing changed")
    -- setting off
    ns.db.settings.autoDumpAH = false
    H.fire_event("AUCTION_HOUSE_CLOSED"); H.advance(3)
    check(not ns.Dump.IsStale(), "autoDumpAH=false: closing the house leaves the dump alone")
    ns.db.settings.autoDumpAH = true
  end)
  step("Auctionator scan-complete event raises PRICES_CHANGED", function()
    if not H.scan_complete then return "no Auctionator in this scenario" end
    local n = H.msgs.PRICES_CHANGED or 0
    H.scan_complete()
    eq(H.msgs.PRICES_CHANGED, n + 1)
  end)
  step("snapshots: hourly, newest last, cap 90", function()
    local key = H.player.realm
    local list = ns.db.snapshots[key]
    if not H.scan_complete then check(list == nil or #list == 0, "no snapshot without prices") return end
    check(list and #list >= 1, "no snapshot written")
    local n = #list
    local last = list[n]
    check(last.t and last.median and last.count and last.bagValue, "snapshot fields")
    eq(last.count, ns.Data.Index().count, "snapshot count")
    H.advance(61); ns.Dump.Run(true)
    eq(#ns.db.snapshots[key], n, "at most one snapshot per hour")
    H.advance(3601); ns.Dump.Run(true)
    eq(#ns.db.snapshots[key], n + 1, "snapshot after an hour")
    local fill = {}
    for i = 1, 95 do fill[i] = { t = 1000 + i, median = 1, count = 1, bagValue = 0 } end
    ns.db.snapshots[key] = fill
    H.advance(3601); ns.Dump.Run(true)
    eq(#ns.db.snapshots[key], 90, "cap")
    check(ns.db.snapshots[key][90].t > 2000, "newest last")
    eq(ns.db.snapshots[key][1].t, 1007, "oldest dropped")
  end)
end

local function steps_clobber_and_probe()
  step("a smaller harvest never clobbers a bigger good dump", function()
    local good = dumpNow()
    local goodCount = good.meta.price_count
    check(goodCount > 100, "precondition: a big dump exists")
    local auc = G.Auctionator
    local db, v1get = auc.Database, auc.API.v1.GetAuctionPriceByItemID
    auc.Database = nil                       -- table not visible: forces the probe path
    auc.API.v1.GetAuctionPriceByItemID = function(c, id) if id % 2 == 0 then return v1get(c, id) end end
    local mark = #H.chat
    ns.Dump.Run(true)
    check(has(chatSince(mark), "probing itemIDs"), "probe path not taken")
    check(ns.Dump.state.running, "probe should be running")
    H.advance(10)
    check(not ns.Dump.state.running, "probe never finished")
    auc.Database = db; auc.API.v1.GetAuctionPriceByItemID = v1get
    check(dumpNow() == good, "smaller probe result replaced the good dump")
    eq(dumpNow().meta.price_count, goodCount)
    check(has(chatSince(mark), "kept the previous larger price set"), "no 'kept' message")
    eq(ns.Dump.state.source, "id_probe")
  end)
end

local function steps_data(hasAuc)
  local function data() return ns.Data end
  step("Util: money / item id / pct", function()
    local U = ns.Util
    local function plain(s) return H.stripColor(s) end
    local f = { [0] = "0c", [5] = "5c", [100] = "1s 0c", [12345] = "1g 23s 45c", [10000] = "1g 0s 0c", [1250000] = "125g 0s 0c" }
    for c, want in pairs(f) do eq(plain(U.FormatMoney(c)), want, "FormatMoney(" .. c .. ")") end
    eq(plain(U.FormatMoney(-12345)), "-1g 23s 45c")
    eq(U.FormatMoney(1250000), "125|cffffd100g|r 0|cffc7c7cfs|r 0|cffeda55fc|r", "colored format")
    local p = { ["12g50s"] = 125000, ["12g"] = 120000, ["50s 20c"] = 5020, ["1.5g"] = 15000, ["3"] = 30000, ["2.5"] = 25000,
      ["1g2s3c"] = 10203, ["  7S "] = 700, ["99c"] = 99, ["1,000g"] = 10000000 }
    for s, want in pairs(p) do eq(U.ParseMoney(s), want, "ParseMoney('" .. s .. "')") end
    for _, bad in ipairs({ "", "abc", "g", "12x", "1.2.3g", "--5" }) do eq(U.ParseMoney(bad), nil, "ParseMoney('" .. bad .. "')") end
    eq(U.ParseMoney(nil), nil)
    eq(U.ItemID(1234), 1234); eq(U.ItemID("1234"), 1234); eq(U.ItemID(" 77 "), 77); eq(U.ItemID("item:555"), 555)
    eq(U.ItemID("|cff1eff00|Hitem:2589::::::::60:::::|h[Linen Cloth]|h|r"), 2589)
    eq(U.ItemID("nope"), nil); eq(U.ItemID(nil), nil); eq(U.ItemID(-4), nil); eq(U.ItemID(2.5), nil)
    check(has(U.Pct(12.34), "+12.3%") and has(U.Pct(12.34), "|cff"), "Pct up")
    check(has(U.Pct(-4), "-4.0%"), "Pct down"); check(has(U.Pct(0), "0.0%") and not has(U.Pct(0), "+"), "Pct zero")
    eq(U.Pct(nil), "")
    local n, l, q, ic = U.ItemInfo(2589)
    check(n == "Test Item 2589" and l and q and ic, "ItemInfo cached")
    local req0 = #H.item_requests
    local n2 = U.ItemInfo(1111111)
    eq(n2, nil, "uncached name"); check(#H.item_requests == req0 + 1, "uncached ItemInfo must request a load")
    U.ItemInfo(1111111); U.ItemLabel(1111111)
    eq(#H.item_requests, req0 + 1, "scrolling past an uncached item does not ask the client again")
    check(has(U.ItemLabel(2589), "Test Item 2589") and has(U.ItemLabel(2589), "|cff"), "ItemLabel cached")
    eq(U.ItemLabel(1111111), "item 1111111")
    eq(U.ItemInfo("garbage"), nil)
    check(U.RealmKey() == H.player.realm)
  end)

  step("Core: events, message bus and timers are pcall-isolated", function()
    local got = {}
    ns.On("TEST_MSG", function(a, b) got[#got + 1] = a .. b end)
    ns.On("TEST_MSG", function() error("boom") end)
    ns.On("TEST_MSG", function(a, b) got[#got + 1] = "third" end)
    local e0 = #ns.errors
    ns.Fire("TEST_MSG", "x", "y")
    eq(got[1], "xy"); eq(got[2], "third", "handler after a failing one still runs")
    eq(#ns.errors, e0 + 1, "failing handler recorded")
    ns.errors[#ns.errors] = nil -- expected, do not fail the step on it
    local hits = 0
    ns.RegisterEvent("PLAYER_MONEY", function() hits = hits + 1 end)
    ns.RegisterEvent("PLAYER_MONEY", function() hits = hits + 10 end)
    H.fire_event("PLAYER_MONEY")
    eq(hits, 11, "multiple handlers per event")
    eq(ns.RegisterEvent("not_an_event", function() end), false, "bad event names degrade, never throw")
    local ran = false
    ns.After(2, function() ran = true end)
    check(not ran); H.advance(2.1); check(ran, "ns.After")
    ns.After(0, function() error("timer boom") end)
    H.advance(0.1)
    eq(#ns.errors, e0 + 1 - 1 + 1 - 0, "timer failure recorded") ; ns.errors[#ns.errors] = nil
  end)

  if not hasAuc then
    step("Data without Auctionator degrades to nil / empty", function()
      local D = data()
      for _, id in ipairs({ 2589, 15347, 999 }) do
        eq(D.Price(id), nil); eq(D.VendorBuy(id), nil); eq(D.Age(id), nil); eq(D.Stats(id), nil)
        eq(#D.History(id), 0); eq(#D.History(id, 5), 0); eq(#D.Signals(id), 0)
      end
      eq(D.Price(nil), nil); eq(D.Price("junk"), nil); eq(#D.History(nil), 0); eq(D.Stats({}), nil)
      eq(D.Board(), nil)
      local mv = D.LocalMovers(5); eq(#mv.up, 0); eq(#mv.down, 0)
      local ix = D.Index(); eq(ix.count, 0); eq(ix.fresh, 0); eq(ix.median, 0); eq(ix.up, 0); eq(ix.down, 0)
      local b = D.Bags()
      -- no prices at all, but the vendor sell price comes from the client, not from Auctionator:
      -- 2589 (cached, sells for 100c) x20 is worth 2000c at a vendor; 2592 is not cached: unknown
      check(type(b.items) == "table" and b.ahTotal == 0 and b.vendorTotal == 2000 and b.bestTotal == 2000, "Bags totals")
      for _, it in ipairs(b.items) do
        if it.id == 2589 then eq(it.best, "vendor"); eq(it.value, 2000); eq(it.vendor, 100)
        else eq(it.best, "none"); eq(it.value, 0); eq(it.vendor, nil, "uncached item: no vendor price, no verdict") end
      end
      eq(D.Vendor(2589), 100, "vendor sell price without Auctionator"); eq(D.Vendor(2592), nil, "uncached: unknown")
      eq(#D.MyPosts(5), 0)
      check(type(D.Snapshots()) == "table")
      eq(D.Available(), false)
    end)
    return
  end

  local ids
  step("Data.Price / Vendor / Age on real item IDs", function()
    ids = pickIds()
    IDS = ids
    check(#ids >= 6, "not enough sample ids: " .. #ids)
    local D = data()
    for _, id in ipairs(ids) do
      eq(D.Price(id), H.db[tostring(id)].m, "Price(" .. id .. ")")
      eq(D.Price(tostring(id)), H.db[tostring(id)].m, "Price(string)")
      eq(D.Vendor(id), sellOf(id), "Vendor(" .. id .. ") is the vendor sell price")
      eq(D.VendorSell(id), sellOf(id), "VendorSell")
      eq(D.VendorBuy(id), G.AUCTIONATOR_VENDOR_PRICE_CACHE[tostring(id)], "VendorBuy(" .. id .. ") is the merchant price")
      eq(D.Age(id), H.today - H.plan[id][#H.plan[id]].day, "Age(" .. id .. ")")
    end
    eq(D.Price(987654321), nil); eq(D.Age(987654321), nil); eq(D.Price(0), nil); eq(D.Price(nil), nil)
    eq(D.Available(), true)
    -- vendor-only item
    if H.vendor_only_id then
      check(D.VendorBuy(H.vendor_only_id) ~= nil and D.Price(H.vendor_only_id) == nil, "vendor-only item")
    end
    local stale
    for _, id in ipairs(ids) do if id % 17 == 0 then stale = id end end
    if stale then check(D.Age(stale) >= 5, "stale item should be >= 5 days old") end
  end)
  step("Data.History", function()
    local D = data()
    for _, id in ipairs(ids) do
      local h = D.History(id)
      local rows = H.plan[id]
      local want = math.min(14, #rows)
      eq(#h, want, "History(" .. id .. ") length")
      for i = 1, #h do
        local r = rows[#rows - #h + i]
        eq(h[i].day, r.day, "day"); eq(h[i].low, r.low, "low"); eq(h[i].high, r.high, "high"); eq(h[i].qty, r.qty, "qty")
        check(h[i].low <= h[i].high, "low <= high")
        if i > 1 then check(h[i].day > h[i - 1].day, "oldest -> newest") end
      end
      local h3 = D.History(id, 3)
      eq(#h3, math.min(3, #rows)); eq(h3[#h3].day, rows[#rows].day, "newest entry last")
    end
    eq(#D.History(987654321), 0, "unknown item -> empty table")
    -- string day keys, a day with only `h`, and a day recorded in `a` only must all be handled
    local e = { m = 100, h = { ["2500"] = 120, [2501] = 110 }, l = { ["2500"] = 90 }, a = { ["2500"] = 4, ["2502"] = 9 } }
    H.db["424242"] = e
    local h = D.History(424242)
    eq(#h, 2, "days with a price"); eq(h[1].low, 90); eq(h[1].high, 120); eq(h[2].low, 110); eq(h[2].high, 110)
    H.db["424242"] = nil
  end)
  step("Data.Stats", function()
    local D = data()
    local seen = {}
    for _, id in ipairs(ids) do
      local s, e = D.Stats(id), expectedStats(id)
      check(s, "Stats(" .. id .. ") nil")
      eq(s.price, e.price, "price"); eq(s.days, e.days, "days"); near(s.lo, e.lo, "lo"); near(s.hi, e.hi, "hi")
      near(s.avg, e.avg, "avg"); eq(s.trend, e.trend, "trend " .. id); eq(s.qty, e.qty, "qty"); eq(s.age, e.age, "age")
      eq(s.vendor, sellOf(id), "vendor = what the vendor pays")
      eq(s.vendorBuy, G.AUCTIONATOR_VENDOR_PRICE_CACHE[tostring(id)], "vendorBuy = what the merchant charges")
      if e.changePct == nil then eq(s.changePct, nil, "changePct nil with <2 days") else near(s.changePct, e.changePct, "changePct") end
      check(s.lo <= s.avg + 1e-9 and s.avg <= s.hi + 1e-9 or s.days == 0, "lo <= avg <= hi")
      seen[s.trend] = true
    end
    eq(D.Stats(987654321), nil, "unpriced -> nil")
    -- an item with no recorded day in the window
    local stale
    for _, id in ipairs(ids) do if id % 17 == 0 then stale = id end end
    local trends = {}
    for k in pairs(seen) do trends[#trends + 1] = k end
    table.sort(trends)
    return "trends seen: " .. table.concat(trends, ",")
  end)
  step("Data.Signals / Board (shape from DecadesMarketBoard)", function()
    local D = data()
    local b = DecadesMarketBoard
    if not b then
      eq(D.Board(), nil); eq(#D.Signals(ids[1]), 0)
      return "no board loaded in this scenario"
    end
    check(D.Board() == b, "Board() returns the global")
    local want = 0
    local function cnt(t, f) for _, r in ipairs(t or {}) do if not f or f(r) then want = want + 1 end end end
    cnt(b.movers.up); cnt(b.movers.down); cnt(b.breaks.up); cnt(b.breaks.down)
    cnt(b.flips, function(r) return r.buy and r.sell end); cnt(b.squeeze); cnt(b.drain)
    cnt(b.crafts.top, function(r) return r.out end)
    local seenIds, kinds, total = {}, {}, 0
    local function probe(i) if not seenIds[i] then seenIds[i] = true; for _, s in ipairs(D.Signals(i)) do total = total + 1; kinds[s.kind] = (kinds[s.kind] or 0) + 1
        check(s.tone == "good" or s.tone == "bad" or s.tone == "info", "tone"); check(type(s.text) == "string" and #s.text > 0, "text") end end end
    for _, r in ipairs(b.movers.up) do probe(r.i) end; for _, r in ipairs(b.movers.down) do probe(r.i) end
    for _, r in ipairs(b.breaks.up) do probe(r.i) end; for _, r in ipairs(b.breaks.down) do probe(r.i) end
    for _, r in ipairs(b.flips) do probe(r.i) end; for _, r in ipairs(b.squeeze) do probe(r.i) end
    for _, r in ipairs(b.drain) do probe(r.i) end; for _, r in ipairs(b.crafts.top) do probe(r.out) end
    eq(total, want, "every board row maps to exactly one signal")
    for _, k in ipairs({ "mover", "break", "flip", "squeeze", "drain", "craft" }) do check(kinds[k], "no '" .. k .. "' signal produced") end
    local up = D.Signals(b.movers.up[1].i)
    local m
    for _, s in ipairs(up) do if s.kind == "mover" then m = s end end
    check(m and (string.find(m.text, "^Mover %+%d+%.%d%%$") or string.find(m.text, "^Mover x%d+$")) and m.tone == "good", "mover text: " .. tostring(m and m.text))
    local dn = D.Signals(b.movers.down[1].i)
    for _, s in ipairs(dn) do if s.kind == "mover" then check(string.find(s.text, "^Mover %-") and s.tone == "bad", "down mover") end end
    local fl = D.Signals(b.flips[1].i)
    for _, s in ipairs(fl) do if s.kind == "flip" then check(string.find(s.text, "^Flip: vendor ") and has(s.text, "AH"), "flip text: " .. s.text) end end
    eq(#D.Signals(987654321), 0); eq(#D.Signals(nil), 0)
    -- the index follows generatedAt / the table identity: swap the board and it must re-index
    local old = G.DecadesMarketBoard
    -- (2.3.0: the addon's own bundled board competes by generatedAt; park it so these stamps-of-1-and-2 boards are the only ones)
    local bundled = ns.BundledBoard
    ns.BundledBoard = nil
    G.DecadesMarketBoard = { generatedAt = 1, movers = { up = { { i = 777, ret_pct = 12.5 } }, down = {} }, breaks = {}, flips = {}, squeeze = {}, drain = {}, crafts = {} }
    eq(#D.Signals(777), 1); eq(#D.Signals(b.movers.up[1].i), 0, "old board rows gone")
    G.DecadesMarketBoard = { generatedAt = 2 }  -- hollow board: no sections at all must not throw
    eq(#D.Signals(777), 0)
    G.DecadesMarketBoard = old
    ns.BundledBoard = bundled
    eq(#D.Signals(b.movers.up[1].i) >= 1, true)
  end)
  step("Data.LocalMovers / Index vs independent computation", function()
    local D = data()
    local eu, ed, nUp, nDown = expectedMovers()
    check(#eu > 0 and #ed > 0, "fixture should produce movers both ways")
    local mv = D.LocalMovers(5)
    eq(#mv.up, math.min(5, #eu)); eq(#mv.down, math.min(5, #ed))
    for i = 1, #mv.up do
      eq(mv.up[i].id, eu[i].id, "up[" .. i .. "].id"); eq(mv.up[i].price, eu[i].price); eq(mv.up[i].prev, eu[i].prev); near(mv.up[i].pct, eu[i].pct)
      if i > 1 then check(mv.up[i].pct <= mv.up[i - 1].pct, "up sorted desc") end
    end
    for i = 1, #mv.down do
      eq(mv.down[i].id, ed[i].id, "down[" .. i .. "].id"); near(mv.down[i].pct, ed[i].pct)
      if i > 1 then check(mv.down[i].pct >= mv.down[i - 1].pct, "down sorted asc") end
    end
    -- no stale or sub-50c junk in the lists
    for _, row in ipairs(D.LocalMovers(10000).up) do
      check(row.price >= 50 and row.prev >= 50, "ignores items under 50 copper")
      check(H.today - H.plan[row.id][#H.plan[row.id]].day <= 3, "ignores items last seen more than 3 days ago")
    end
    eq(#D.LocalMovers(10000).up, nUp); eq(#D.LocalMovers(10000).down, nDown)
    eq(#D.LocalMovers(0).up, 0)
    local ix = D.Index()
    local fresh, prices = 0, {}
    for _, id in ipairs(H.price_ids) do
      local m = H.db[tostring(id)].m
      if m > 0 then prices[#prices + 1] = m; if H.plan[id][#H.plan[id]].day >= H.today then fresh = fresh + 1 end end
    end
    table.sort(prices)
    local med = (#prices % 2 == 1) and prices[(#prices + 1) / 2] or math.floor((prices[#prices / 2] + prices[#prices / 2 + 1]) / 2)
    eq(ix.count, #prices, "Index.count"); eq(ix.fresh, fresh, "Index.fresh"); eq(ix.median, med, "Index.median")
    eq(ix.up, nUp, "Index.up breadth"); eq(ix.down, nDown, "Index.down breadth")
    return string.format("count=%d fresh=%d median=%d up=%d down=%d", ix.count, ix.fresh, ix.median, ix.up, ix.down)
  end)
  step("Data cache: held until PRICES_CHANGED / DUMP_DONE", function()
    local D = data()
    local eu = expectedMovers()
    local top = eu[1].id
    local e = H.db[tostring(top)]
    local oldM = e.m
    local before = D.LocalMovers(3).up[1].id
    check(before == top)
    local ixBefore = D.Index().count
    e.m = oldM * 100 -- would change the result if the table were re-walked
    eq(D.LocalMovers(3).up[1].price, oldM, "served from cache")
    eq(D.Price(top), oldM * 100, "single lookups are always live")
    ns.Fire("PRICES_CHANGED")
    eq(D.LocalMovers(3).up[1].price, oldM * 100, "recomputed after PRICES_CHANGED")
    e.m = oldM
    D.LocalMovers(3)
    e.m = oldM * 2
    ns.Fire("DUMP_DONE", "db_table", 1)
    eq(D.LocalMovers(3).up[1].price, oldM * 2, "recomputed after DUMP_DONE")
    e.m = oldM; ns.Fire("PRICES_CHANGED")
    eq(D.LocalMovers(3).up[1].price, oldM)
    -- mutating a returned table must not corrupt the cache
    local a = D.LocalMovers(3); a.up[1].price = -1; a.up[1] = nil
    eq(D.LocalMovers(3).up[1].price, oldM, "returned rows are copies")
  end)
  step("Data.Bags vs independent computation", function()
    local D = data()
    local b = D.Bags()
    local items, ah, vd, best = expectedBags()
    eq(#b.items, #items, "bag item count")
    for i, it in ipairs(items) do
      local g = b.items[i]
      eq(g.id, it.id, "order[" .. i .. "]"); eq(g.count, it.count, "count"); eq(g.price, it.price, "price"); eq(g.vendor, it.vendor, "vendor")
      eq(g.value, it.value, "value"); eq(g.best, it.best, "best " .. it.id)
    end
    eq(b.ahTotal, ah, "ahTotal"); eq(b.vendorTotal, vd, "vendorTotal"); eq(b.bestTotal, best, "bestTotal")
    local kinds = {}
    for _, it in ipairs(b.items) do kinds[it.best] = true end
    check(kinds.ah and kinds.none, "expected both ah and none rows")
    check(not H.bag_overflow, "fixture bags overflowed")
    local split = H.price_ids[3]
    for _, it in ipairs(b.items) do if it.id == split then check(it.count == H.expect_split or it.count >= 2, "split stack summed") end end
    -- best == vendor when vendor beats price*0.95
    local vid
    for _, it in ipairs(b.items) do if it.vendor and it.price and it.vendor > math.floor(it.price * 0.95) then vid = it end end
    return vid and ("vendor-beats-AH item present: " .. vid.id) or "no vendor>AH item in the fixture bags"
  end)
  step("Data.MyPosts / Snapshots", function()
    local D = data()
    local p = D.MyPosts(5)
    eq(#p, 5)
    for i, r in ipairs(p) do
      check(r.id and r.price and r.quantity and r.time, "post fields")
      if i > 1 then check(p[i - 1].time >= r.time, "newest first") end
    end
    check(p[1].time >= H.start_time - 3600, "fresh postings come first")
    local all = D.MyPosts(100000)
    local want = 0
    for k, list in pairs(G.AUCTIONATOR_POSTING_HISTORY) do if tonumber(k) then want = want + #list end end
    eq(#all, want, "variant-keyed and __dbversion rows are skipped")
    eq(#D.MyPosts(0), 0)
    check(type(D.Snapshots()) == "table")
    local saved = ns.db
    ns.db = nil; eq(#D.Snapshots(), 0, "Snapshots tolerates a missing db"); ns.db = saved
  end)
end

local function steps_modules()
  -- B and C's modules are exercised through the contract API only
  if ns.Watch then
    step("Watch contract API", function()
      local W = ns.Watch
      local id = IDS[1] or 2589
      local n0 = H.msgs.WATCH_CHANGED or 0
      W.Add(id, 1, nil)
      check(W.Has(id), "Has after Add")
      check((H.msgs.WATCH_CHANGED or 0) > n0, "WATCH_CHANGED fired by Add")
      local l = W.List()
      local found
      for _, r in ipairs(l) do if r.id == id then found = r end end
      check(found, "List contains the item")
      local hits = W.Check(true)
      check(type(hits) == "number", "Check returns a number")
      W.Add(id, nil, 1)
      W.Add(id, nil, nil)
      W.Remove(id); check(not W.Has(id), "Remove")
      W.Add(id, 999999999, nil); W.Check(false); W.Remove(id)
    end)
  else skip("Watch contract API", "Watch.lua not present") end
  if ns.UI then
    step("UI contract API (every tab, item card, refresh, hide)", function()
      local UI = ns.UI
      for _, k in ipairs({ "pulse", "bags", "watch", "movers", "ledger", "settings" }) do
        UI.Show(k); H.advance(0.3)
        check(rawget(G, "DecadesMarketWindow"), "DecadesMarketWindow not created after Show('" .. k .. "')")
        check(G.DecadesMarketWindow:IsShown(), "window hidden after Show('" .. k .. "')")
        UI.Refresh()
      end
      UI.ShowItem(IDS[1] or 2589); H.advance(0.3)
      UI.ShowItem(987654321); UI.ShowItem(nil)
      UI.Hide(); check(not G.DecadesMarketWindow:IsShown(), "Hide")
      UI.Toggle(); check(G.DecadesMarketWindow:IsShown(), "Toggle opens")
      UI.Toggle(); check(not G.DecadesMarketWindow:IsShown(), "Toggle closes")
      UI.Show("nonexistent-tab")
      H.slash("/dm"); H.advance(0.1)
      UI.Hide()
      ns.Fire("PRICES_CHANGED"); ns.Fire("DUMP_DONE", "db_table", 1); ns.Fire("WATCH_CHANGED"); ns.Fire("SETTINGS_CHANGED", "tooltip")
      UI.Show("pulse"); H.advance(0.3)
      ns.Fire("PRICES_CHANGED"); ns.Fire("WATCH_CHANGED"); H.advance(0.3)
    end)
  else skip("UI contract API", "UI.lua not present") end
  if ns.Minimap then
    step("Minimap.Refresh with every setting shape", function()
      local s = ns.db.settings.minimap
      s.hide = false; s.angle = 0; ns.Minimap.Refresh()
      s.angle = 215; ns.Minimap.Refresh()
      s.angle = 720; ns.Minimap.Refresh()
      s.hide = true; ns.Minimap.Refresh()
      check(not (rawget(G, "DecadesMarketMinimapButton") and G.DecadesMarketMinimapButton:IsShown()), "hidden button still shown")
      s.hide = false; s.angle = 215; ns.Minimap.Refresh()
      check(rawget(G, "DecadesMarketMinimapButton"), "DecadesMarketMinimapButton not created")
      check(G.DecadesMarketMinimapButton:IsShown(), "button not shown")
    end)
  else skip("Minimap.Refresh", "Minimap.lua not present") end
end

local function steps_tooltip()
  if not (has_file("Tooltip.lua")) then skip("tooltip lines", "Tooltip.lua not present") return end
  step("tooltip: item hover adds lines (flags honoured live)", function()
    ns.db.settings.tooltip = true   -- the DB-init step left the user value (false) in place
    local ids = IDS
    local sample = {}
    for _, v in ipairs({ ids[1], ids[2], ids[3], ids[4], 987654321, H.price_ids[1], 2589 }) do sample[#sample + 1] = v end
    if #sample == 0 then sample = { 2589, 987654321 } end
    local function hover(id)
      local tip = G.GameTooltip
      tip:SetOwner(G.UIParent, "ANCHOR_RIGHT")
      tip:SetItemByID(id)
      return tip:NumLines()
    end
    local base = 1
    local lines = {}
    for _, id in ipairs(sample) do if id then lines[#lines + 1] = hover(id) end end
    local grew = false
    for _, n in ipairs(lines) do if n > base then grew = true end end
    check((H.tooltip_swallowed or 0) == 0, "the addon's tooltip hook swallowed an error (its pcall returned false) " .. tostring(H.tooltip_swallowed) .. " time(s)")
    if H.price_ids[1] then check(grew or #H.tooltip_postcalls == 0, "tooltip added no lines for priced items") end
    local s = ns.db.settings
    s.tooltip = false
    local n = hover(sample[1]); eq(n, 1, "tooltip=false must add nothing")
    s.tooltip = true; ns.Fire("SETTINGS_CHANGED", "tooltip")
    for _, k in ipairs({ "tooltipTrend", "tooltipSignal", "tooltipStack" }) do
      s[k] = false; ns.Fire("SETTINGS_CHANGED", k)
      hover(sample[1]); s[k] = true
    end
    G.GameTooltip:SetHyperlink("|cff1eff00|Hitem:" .. sample[1] .. "::::::::60:::::|h[X]|h|r")
    G.GameTooltip:SetBagItem(0, 1)
    G.GameTooltip:Hide()
    return "post calls registered: " .. #H.tooltip_postcalls .. ", lines on first item: " .. tostring(lines[1])
  end)
end

local function steps_poke()
  step("poke every widget script (clicks, hovers, edits, scrolls, updates)", function()
    local n, errs = 0, {}
    local function run(w, name, ...)
      local f = w.__.scripts and w.__.scripts[name]
      if not f then return end
      n = n + 1
      local ok, err = xpcall(f, real_debug.traceback, w, ...)
      if not ok then errs[#errs + 1] = (w.__.name or tostring(w)) .. ":" .. name .. " -> " .. tostring(err) end
    end
    local snapshot = {}
    for i, w in ipairs(H.widgets) do snapshot[i] = w end
    for _, w in ipairs(snapshot) do
      if w.__.isframe and w ~= G.UIParent then
        run(w, "OnShow"); run(w, "OnEnter"); run(w, "OnLeave"); run(w, "OnMouseDown", "LeftButton"); run(w, "OnMouseUp", "LeftButton")
        run(w, "OnDragStart"); run(w, "OnDragStop"); run(w, "OnMouseWheel", -1); run(w, "OnMouseWheel", 1)
        run(w, "OnSizeChanged", 100, 100)
        run(w, "OnUpdate", 0.5); run(w, "OnUpdate", 0.5)
        if w.__.type == "Button" or w.__.type == "CheckButton" then
          run(w, "PreClick", "LeftButton"); run(w, "OnClick", "LeftButton", false); run(w, "OnClick", "RightButton", false); run(w, "PostClick", "LeftButton")
          if w.__.type == "CheckButton" then w:SetChecked(not w:GetChecked()); run(w, "OnClick", "LeftButton", false) end
        elseif w.__.type == "EditBox" then
          for _, txt in ipairs({ "", "2589", "linen", "12g50s", "|cff1eff00|Hitem:2589::::::::60:::::|h[Linen Cloth]|h|r", "~!@#" }) do
            w:SetText(txt); run(w, "OnTextChanged", true); run(w, "OnEnterPressed")
          end
          run(w, "OnEscapePressed"); run(w, "OnEditFocusGained"); run(w, "OnEditFocusLost"); run(w, "OnTabPressed")
          w:SetText("")
        elseif w.__.type == "Slider" then
          local lo, hi = w:GetMinMaxValues()
          run(w, "OnValueChanged", lo, true); run(w, "OnValueChanged", hi, true); run(w, "OnValueChanged", (lo + hi) / 2, true)
        elseif w.__.type == "ScrollFrame" then
          run(w, "OnVerticalScroll", 10); run(w, "OnScrollRangeChanged", 0, 100)
        end
        run(w, "OnHide")
      end
    end
    H.advance(1)
    if #errs > 0 then error(#errs .. " script error(s):\n" .. table.concat(errs, "\n"), 0) end
    return n .. " script calls"
  end)
end

local function steps_logout()
  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    local d = dumpNow()
    check(d, "no dump at logout")
    __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", d))
    if ns.db then __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db)) end
  end)
end

local function steps_finish()
  step("no stray globals / named frames", function()
    if #leaks > 0 then error("globals assigned by the addon: " .. table.concat(leaks, ", "), 0) end
    local bad = {}
    for _, nm in ipairs(H.namedFrames) do
      if not (string.find(nm, "^DecadesMarket") or string.find(nm, "^GameTooltip") or nm == "UIParent" or nm == "WorldFrame"
          or nm == "Minimap" or nm == "ItemRefTooltip" or nm == "ShoppingTooltip1") then bad[#bad + 1] = nm end
    end
    if #bad > 0 then error("named frames outside the DecadesMarket* namespace: " .. table.concat(bad, ", "), 0) end
    local names = {}
    for _, nm in ipairs(H.namedFrames) do if string.find(nm, "^DecadesMarket") then names[#names + 1] = nm end end
    return "addon-named frames: " .. table.concat(names, ", ")
  end)
  local w = {}
  for k in pairs(H.warnings) do w[#w + 1] = k end
  table.sort(w)
  for _, msg in ipairs(w) do report("warning", "WARN", msg) end
  local evs = {}
  for k in pairs(H.registered_events) do evs[#evs + 1] = k end
  table.sort(evs)
  report("events registered", "INFO", table.concat(evs, ", "))
  report("subcommands", "INFO", table.concat(H.subs or {}, ", "))
end

-- ------------------------------------------------------------ scan / depth / sell-through steps
local X = { H = H, G = G, CFG = CFG, SC = SC, SRC = SRC, step = step, skip = skip, check = check, eq = eq, near = near,
            has = has, chatSince = chatSince, ser = ser, report = report, dumpNow = dumpNow, Fx = Fx,
            ns = function() return ns end, checkDumpShape = checkDumpShape, steps_core = steps_core, steps_login = steps_login,
            steps_finish = steps_finish, steps_slash = steps_slash, steps_poke = steps_poke, steps_tooltip = steps_tooltip,
            IDS = function() return IDS end, sellOf = sellOf }
local SCANSTEPS = chunk(CFG.harness_dir .. "/scan_steps.lua", "scan_steps.lua", X)

-- ------------------------------------------------------------ scenario scripts
if SC == "legacy_1_4_0" then
  step("legacy 1.4.0 login dump (regression reference)", function()
    H.logged_in = true
    H.fire_event("PLAYER_LOGIN")
    H.advance(8.6)
    local d = dumpNow()
    check(d, "legacy addon produced no dump")
    eq(d.meta.addon_version, "1.4.0")
    __write(CFG.out_dir .. "/dump_login.lua", ser("DecadesMarketDump", d))
  end)
elseif SC == "full" then
  if bootOK() then
    steps_core()
    steps_login(true)
    steps_slash()
    steps_ah()
    steps_data(true)
    steps_modules()
    steps_tooltip()
    steps_poke()
    steps_clobber_and_probe()
    steps_logout()
  end
  steps_finish()
elseif SC == "no_auctionator" or SC == "no_board" then
  if bootOK() then
    steps_core()
    steps_login(SC == "no_board")
    steps_slash()
    steps_ah()
    steps_data(SC == "no_board")
    steps_modules()
    steps_tooltip()
    steps_poke()
    steps_logout()
  end
  steps_finish()
elseif SCANSTEPS[SC] then
  if bootOK() then SCANSTEPS[SC]() end
  steps_finish()
elseif SC == "probe_flush" or SC == "probe_complete" then
  steps_core()
  local capIds = 0
  for _, id in ipairs(H.price_ids) do if id <= 300000 then capIds = capIds + 1 end end
  step("login with the price table hidden -> id probe fallback", function()
    H.logged_in = true
    G.Auctionator.Database = nil     -- API v1 still answers, but no table to walk
    H.fire_event("PLAYER_LOGIN")
    local mark = #H.chat
    H.advance(8.1)
    check(has(chatSince(mark), "probing itemIDs"), "probe not started; chat: " .. chatSince(mark))
    check(ns.Dump.state.running, "state.running during probe")
    check(dumpNow() == nil, "nothing committed yet")
  end)
  if SC == "probe_complete" then
    step("probe finishes: prices_from=id_probe, 45s retry throttled", function()
      H.advance(9)
      check(not ns.Dump.state.running, "probe did not finish")
      local d = dumpNow()
      check(d, "no dump after probe")
      eq(d.meta.prices_from, "id_probe"); eq(d.meta.price_count, capIds, "probe finds every bare itemID <= cap")
      checkDumpShape(d, {})
      local n = 0
      for id, rec in pairs(d.prices) do
        n = n + 1
        check(type(id) == "number" and rec.p and rec.e == 1 and rec.t, "probe record shape")
        eq(rec.p, H.db[tostring(id)].m, "probe price")
        eq(rec.t, H.plan[id][#H.plan[id]].day, "probe t = today - age")
      end
      eq(n, capIds)
      local mark = #H.chat
      H.advance(40)
      check(has(chatSince(mark), "skipped, last dump"), "45s retry must be throttled after a finished probe")
      __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", d))
    end)
  else
    step("logout mid-probe flushes a partial_id_probe dump", function()
      H.advance(1.0)
      check(ns.Dump.state.running, "probe should still be running")
      check(dumpNow() == nil, "nothing committed before logout")
      H.fire_event("PLAYER_LOGOUT")
      local d = dumpNow()
      check(d, "logout did not persist the partial probe")
      eq(d.meta.prices_from, "partial_id_probe")
      check(d.meta.price_count > 0 and d.meta.price_count < capIds, "partial count " .. tostring(d.meta.price_count) .. " vs " .. capIds)
      local n = 0
      for _ in pairs(d.prices) do n = n + 1 end
      eq(n, d.meta.price_count)
      checkDumpShape(d, {})
      local pending = H.pending_timers()
      H.advance(30)
      check(dumpNow() == d, "ticker was not cancelled at logout")
      __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", d))
    end)
  end
  steps_finish()
end

local summary = failures == 0 and "ok" or (failures .. " failed")
__report(SC, "__done", failures == 0 and "PASS" or "FAIL", summary)
