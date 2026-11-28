-- tools_steps.lua -- scenarios for the trading tools (ns.Tools: Tools*.lua).
-- Returns a table scenario-name -> function; merged into scan_steps' table by one line at its end.
--   tools        scripted order books where the right answer is known by construction, for every tool
--   tools_real   the owner's real saved store: nothing errors, outputs are plausible in size; writes the
--                text of every /dm subcommand to _out\tools_real\
local X = ...
local H, G, CFG, SC = X.H, X.G, X.CFG, X.SC
local step, skip, check, eq, near, has, chatSince, report = X.step, X.skip, X.check, X.eq, X.near, X.has, X.chatSince, X.report

local M = {}

local function ids_of(rows)
  local o = {}
  for _, r in ipairs(rows) do o[#o + 1] = r.id end
  return o
end
local function idset(rows)
  local o = {}
  for _, r in ipairs(rows) do o[r.id] = r end
  return o
end
local function seq(a, b, msg)
  if #a ~= #b then error((msg or "seq") .. ": length " .. #a .. " vs " .. #b .. " (" .. table.concat(a, ",") .. " / " .. table.concat(b, ",") .. ")", 2) end
  for i = 1, #a do if a[i] ~= b[i] then error((msg or "seq") .. ": item " .. i .. " is " .. tostring(a[i]) .. ", expected " .. tostring(b[i]), 2) end end
end
local function count(text, pat)
  local n, pos = 0, 1
  while true do
    local a, b = string.find(text, pat, pos, true)
    if not a then return n end
    n, pos = n + 1, b + 1
  end
end

-- ============================================================ scripted world
local function env_setup(ns)
  local rec = ns.Store.Realm(true)
  local e = { ns = ns, rec = rec, items = rec.items, today = ns.Data.ScanDay() }
  -- build(id, spec): spec.levels = { {price, qty}, ... } cheapest first; spec.hist = { {daysAgo, low, qty}, ... };
  -- spec.listings (auctions), spec.sr (sell-through record), spec.vendor (what a vendor pays), spec.ageH
  function e.build(id, spec)
    local key = tostring(id)
    e.items[key] = nil
    for _, h in ipairs(spec.hist or {}) do ns.Store.SetPrice(e.items, key, h[2], h[3], e.today - h[1], nil, nil) end
    local P, Q, T, qty = {}, {}, {}, 0
    for i, l in ipairs(spec.levels) do P[i], Q[i], T[i] = l[1], l[2], 3; qty = qty + l[2] end
    local a = { P = P, Q = Q, T = T, min = P[1], qty = qty, n = spec.listings or (#P * 2), tailq = 0, tailt = 3 }
    local mkt = ns.Scan.MarketPrice(a)
    local en = ns.Store.SetPrice(e.items, key, a.min, qty, e.today, mkt, a.n)
    en.n, en.mk = a.n, mkt
    en.ld, en.lx = ns.Store.BuildLadder(a)
    en.lt = time() - (spec.ageH or 1) * 3600
    en.sr = spec.sr
    if spec.vendor then H.item_cache[id] = true; H.item_sell[id] = spec.vendor end
    return en
  end
  function e.wipe() for k in pairs(e.items) do e.items[k] = nil end end
  function e.commit(ageH)   -- a scan "just finished"
    rec.scanned = time() - (ageH or 0.5) * 3600
    rec.auctions = 1000
    ns.Fire("PRICES_CHANGED")
  end
  return e
end

local function sr(sold, hours, pairs_)   -- the same value in every bucket
  local s, h, c = {}, {}, {}
  for b = 1, 5 do s[b], h[b], c[b] = sold, hours, pairs_ end
  return { s = s, h = h, c = c, n = pairs_ }
end

local function say(cmd)
  local mark = #H.chat
  H.slash(cmd)
  return H.stripColor(chatSince(mark))
end

local function reasons_ok(ns, r)
  if r and r.ok == false then
    check(r.reasonKey and ns.Tools.REASONS[r.reasonKey], "a refusal must carry a known reasonKey, got " .. tostring(r.reasonKey))
    check(type(r.reason) == "string" and #r.reason > 5, "a refusal must carry a sentence")
  end
end

-- ============================================================ scripted scenarios
function M.tools()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  local T
  local env

  step("ns.Tools loaded: API, help text, reasons, saved defaults merged", function()
    T = ns.Tools
    check(T, "ns.Tools missing")
    for _, f in ipairs({ "Sniper", "Post", "PostList", "Undercuts", "Craft", "SellersLookup", "Sellers", "Reset", "ResetWatch", "Portfolio",
      "PortfolioRecord", "Shopping", "ShoppingAll", "ListSet", "ListRemove", "ListCreate", "ListDelete", "ListNames", "RegisterRecipeProvider",
      "RecipeSources", "Invalidate", "Setting", "Status", "SniperLines", "ResetLines", "PostLines", "UndercutLines", "CraftLines", "SellersLines", "PortfolioLines", "ShoppingLines" }) do
      check(type(T[f]) == "function", "Tools." .. f .. " missing")
    end
    check(ns.db.tools and ns.db.tools.lists and ns.db.tools.settings.resetMode == "standard", "saved defaults")
    -- every tool has help; every reason named in the help exists; actions carry the same fields
    for _, key in ipairs({ "sniper", "post", "postlist", "undercut", "craft", "sellers", "reset", "portfolio", "lists" }) do
      local h = T.HELP[key]
      check(h and h.title and h.text and #h.text > 80, "help for " .. key)
      for rk in pairs(h.unavailable or {}) do check(T.REASONS[rk] == h.unavailable[rk], "help reason " .. rk) end
      for ak, a in pairs(h.actions or {}) do
        check(a.title and a.text and #a.text > 40, "help action " .. key .. "." .. ak)
        for rk in pairs(a.unavailable or {}) do check(T.REASONS[rk], "action reason " .. rk) end
      end
    end
    check(has(T.HELP.sellers.actions.lookup.text, "one search request"), "the seller lookup help says what it costs")
    check(T.HELP.reset.actions.watch, "reset watch help")
    env = env_setup(ns)
    local subs = say("/dm help")
    for _, s in ipairs({ "snipe", "post", "undercut", "craft", "sellers", "reset", "portfolio", "list" }) do
      check(has(subs, "/dm " .. s), "/dm " .. s .. " not registered")
    end
  end)

  step("empty-state reasons before any scan", function()
    local r = T.Sniper(); eq(r.ok, false); eq(r.reasonKey, "noscan"); reasons_ok(ns, r)
    r = T.Reset(); eq(r.reasonKey, "noscan")
    r = T.Craft(); check(r.reasonKey == "noscan" or r.reasonKey == "norecipes", "craft: " .. tostring(r.reasonKey))
    r = T.Undercuts(); check(r.ok == false); reasons_ok(ns, r)
    r = T.Portfolio(); eq(r.reasonKey, "noscan")
    r = T.Sellers(1234); eq(r.reasonKey, "nodata")
    r = T.Post(8101); check(r.ok == false); reasons_ok(ns, r)
    eq(T.Post("junk").reasonKey, "noitem")
    local out = say("/dm snipe"); check(has(out, "Needs a scan"), "snipe slash says why: " .. out)
  end)

  -- ---------------------------------------------------------------- sniper
  step("sniper: trap-free list, ordering, numbers", function()
    env.wipe()
    local days = { { 1, 10000, 160 }, { 2, 10000, 160 }, { 3, 10000, 160 } }
    -- 8003 genuine: 5@6000 and 4@6500 under the threshold, market 10000
    env.build(8003, { hist = days, listings = 12, sr = sr(3, 10, 5),
      levels = { { 6000, 5 }, { 6500, 4 }, { 10000, 30 }, { 10100, 30 }, { 10200, 30 }, { 10300, 30 }, { 10400, 30 } } })
    -- 8004 spiked market price (30000 now, 10000 typical): resale is capped at 15000
    env.build(8004, { hist = days, listings = 12,
      levels = { { 5000, 6 }, { 5100, 4 }, { 30000, 30 }, { 30100, 30 }, { 30200, 30 }, { 30300, 30 } } })
    -- 8005 vendor pays more than the auction house would net: vendor is the exit
    env.build(8005, { hist = days, listings = 8, vendor = 1200,
      levels = { { 500, 5 }, { 1000, 30 }, { 1010, 10 }, { 1020, 10 } } })
    -- 8007 thin book: 2 listings, market price is one listing's opinion
    env.build(8007, { hist = days, listings = 2, levels = { { 100, 1 }, { 1000, 9 } } })
    -- 8008 bait: one unit at 100 in a healthy 1000 market: the profit of one unit is below the floor
    env.build(8008, { hist = days, listings = 10, levels = { { 100, 1 }, { 1000, 10 }, { 1010, 10 }, { 1020, 10 }, { 1030, 10 }, { 1040, 10 } } })
    -- 8009 no history (one scan-day only)
    env.build(8009, { listings = 12, levels = { { 6000, 5 }, { 6500, 4 }, { 10000, 30 }, { 10100, 30 }, { 10200, 30 }, { 10300, 30 }, { 10400, 30 } } })
    -- 8010 nothing cheap
    env.build(8010, { hist = days, listings = 12, levels = { { 1000, 10 }, { 1010, 10 }, { 1020, 10 } } })
    env.commit(0.5)
    local r = T.Sniper()
    check(r.ok, "sniper failed: " .. tostring(r.reason))
    seq(ids_of(r.rows), { 8004, 8003, 8005 }, "sniper rows by profit")
    local by = idset(r.rows)
    local a = by[8003]
    eq(a.units, 9); eq(a.cost, 56000); eq(a.maxBuy, 7600); eq(a.market, 10000); eq(a.ref, 10000); eq(a.exit, "ah")
    eq(a.resaleUnit, 9500); eq(a.net, 85500); eq(a.profit, 29500); near(a.roi, 29500 / 56000)
    eq(a.sellGrade, "fair"); near(a.sellHours, 38 / 1.5, "hours = (30 queued + 8 more of ours) / 1.5 per hour")
    check(a.sellEta and not a.slow)
    local b = by[8004]
    eq(b.refClamped, true); eq(b.ref, 15000); eq(b.units, 10); eq(b.profit, 10 * 14250 - 50400)
    local c = by[8005]
    eq(c.exit, "vendor"); eq(c.units, 5); eq(c.resaleUnit, 1200); eq(c.profit, 3500); eq(c.sellHours, nil)
    check(r.excluded.thin >= 1 and r.excluded.history >= 1 and r.excluded.unprofitable >= 1, "excluded counters " .. r.excluded.thin .. "/" .. r.excluded.history .. "/" .. r.excluded.unprofitable)
    check(not by[8007] and not by[8008] and not by[8009] and not by[8010], "traps must not trigger")
    check(T.Sniper() == r, "cached until the data changes")
    local lines = T.SniperLines(r)
    check(#lines >= 3, "text version")
  end)

  step("sniper: cache invalidates on PRICES_CHANGED; stale scan refuses; budget trims", function()
    local r1 = T.Sniper()
    env.commit(0.5)
    local r2 = T.Sniper()
    check(r1 ~= r2, "recomputed after PRICES_CHANGED")
    local small = T.Sniper({ maxSpend = 30000 })
    local row = idset(small.rows)[8003]
    check(row and row.cost <= 30000 and row.units == 5, "budget trims to the cheapest level: " .. tostring(row and row.units))
    env.commit(13)
    local st = T.Sniper()
    eq(st.ok, false); eq(st.reasonKey, "stale"); reasons_ok(ns, st)
    env.commit(0.5)
    check(T.Sniper().ok)
    local out = say("/dm snipe"); check(has(out, "Sniper:") and has(out, "VENDOR it"), out)
  end)

  -- ---------------------------------------------------------------- posting advisor
  step("posting advisor: options, queue, vendor alternative, recommendation", function()
    env.wipe()
    local days = { { 1, 1100, 70 }, { 2, 1100, 70 }, { 3, 1100, 70 } }
    local book = { { 1000, 3 }, { 1010, 5 }, { 1100, 10 }, { 1300, 20 }, { 1500, 30 } }
    env.build(8101, { hist = days, levels = book, sr = sr(4, 10, 5) })
    env.build(8102, { hist = days, levels = book, sr = sr(4, 10, 5), vendor = 2000 })
    env.build(8103, { hist = days, levels = book })
    env.commit(0.5)
    local p = T.Post(8101, { count = 2 })
    check(p.ok, p.reason)
    eq(p.count, 2); eq(p.cheapest, 1000); eq(p.market, 1100)
    local prices, ahead = {}, {}
    for i, o in ipairs(p.options) do prices[i], ahead[i] = o.price, o.ahead end
    seq(prices, { 990, 1100, 1210, 1375 }, "option prices"); seq(ahead, { 0, 18, 18, 38 }, "queue ahead")
    eq(p.options[1].netTotal, 940 * 2); eq(p.options[1].key, "undercut")
    for _, o in ipairs(p.options) do check(o.hours and o.grade ~= "none", "time estimate with evidence: " .. o.key) end
    local keys = {}
    for _, o in ipairs(p.options) do keys[o.key] = true end
    check(keys[p.recommended], "recommended is one of the options: " .. tostring(p.recommended))
    check(#p.reason > 20 and has(p.reason, "net"), p.reason)
    check(p.vendor == nil, "no vendor price known")
    -- vendor pays more than the quickest auction
    local v = T.Post(8102, { count = 2 })
    eq(v.recommended, "vendor"); eq(v.vendor.total, 4000); check(has(v.reason, "Vendor it"), v.reason)
    check(v.options[1].vsVendor < 0, "options show the gap to the vendor")
    -- no sell-through evidence: no invented numbers
    local n = T.Post(8103, { count = 1 })
    for _, o in ipairs(n.options) do eq(o.hours, nil); eq(o.grade, "none"); check(has(o.confidence, "no estimate")) end
    check(has(n.reason, "no sell-through evidence"), n.reason)
    check(T.Post(99999).ok == false and T.Post(99999).reasonKey == "nobook")
  end)

  step("post list for bags: ranked, vendor items apart, unscanned items counted", function()
    H.bag_contents[0] = { n = 4, { id = 8101, count = 2 }, { id = 8102, count = 3 }, { id = 8103, count = 1 }, { id = 8999, count = 1 } }
    H.fire_event("BAG_UPDATE_DELAYED")
    T.Invalidate()
    local r = T.PostList()
    check(r.ok, r.reason)
    eq(#r.rows, 2); eq(#r.vendorRows, 1); eq(r.vendorRows[1].id, 8102); eq(r.skipped, 1)
    check(r.rows[1].netTotal >= r.rows[2].netTotal, "ranked by value")
    check(r.rows[1].id == 8101, "two units of 8101 outrank one of 8103")
    local out = say("/dm post"); check(has(out, "Post these"), out)
    out = say("/dm post item:8101 2"); check(has(out, "Undercut") and has(out, "vendor") == false, out)
    H.bag_contents[0] = nil
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    eq(T.PostList().reasonKey, "nobags")
  end)

  -- ---------------------------------------------------------------- undercut
  step("undercut: appears, is told once, clears, appears again", function()
    env.wipe()
    local days = { { 1, 1000, 20 }, { 2, 1000, 20 } }
    local function own(list)
      H.ah.owned = {}
      for i, a in ipairs(list) do
        H.ah.owned[i] = { itemKey = { itemID = a.id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }, quantity = a.q, buyoutAmount = a.unit,
                          status = 0, auctionID = a.aid, timeLeftSeconds = 40000 }
      end
      H.fire_owned(); H.advance(1)
    end
    own({ { id = 8201, q = 2, unit = 1000, aid = 5001 } })
    local before = #H.chat
    env.build(8201, { hist = days, levels = { { 900, 4 }, { 1000, 2 }, { 1100, 10 } } })
    env.commit(0.2)
    local r = T.Undercuts()
    check(r.ok, r.reason); eq(r.ownedSource, "live"); eq(#r.rows, 1)
    local x = r.rows[1]
    eq(x.cheapest, 900); eq(x.by, 100); near(x.byPct, 0.1); eq(x.unitsBelow, 4); eq(x.unit, 1000); eq(x.suggest, 891); eq(x.auctionID, 5001)
    eq(count(chatSince(before), "Undercut:"), 1, "one chat line for the new undercut")
    -- the same data again (a second scan, nothing changed): silent
    local mark = #H.chat
    env.commit(0.1)
    eq(count(chatSince(mark), "Undercut:"), 0, "not repeated while unchanged")
    -- the undercutter is gone: clears
    env.build(8201, { hist = days, levels = { { 1000, 2 }, { 1100, 10 } } })
    env.commit(0.1)
    eq(#T.Undercuts().rows, 0); check(has(T.Undercuts().note, "None of your auctions is undercut"))
    -- and comes back lower: a new alert
    mark = #H.chat
    env.build(8201, { hist = days, levels = { { 950, 1 }, { 1000, 2 }, { 1100, 10 } } })
    env.commit(0.1)
    eq(#T.Undercuts().rows, 1); eq(count(chatSince(mark), "Undercut:"), 1, "re-armed after clearing")
    -- a lower price from the same undercutter is a change worth a new line
    mark = #H.chat
    env.build(8201, { hist = days, levels = { { 940, 1 }, { 1000, 2 }, { 1100, 10 } } })
    env.commit(0.1)
    eq(count(chatSince(mark), "Undercut:"), 1, "the undercut deepened")
    -- own units below you are not an undercut: 5002 (1200) sits above your own 5001 (1000)
    own({ { id = 8201, q = 2, unit = 1000, aid = 5001 }, { id = 8201, q = 1, unit = 1200, aid = 5002 } })
    env.build(8201, { hist = days, levels = { { 1000, 2 }, { 1200, 1 }, { 1500, 5 } } })
    env.commit(0.1)
    eq(#T.Undercuts().rows, 0, "your own cheaper auction does not undercut you")
    local out = say("/dm undercut"); check(has(out, "None of your auctions is undercut"), out)
  end)

  step("undercut: needs the auctions to be known; old scan does not alert", function()
    H.ah.owned = {}
    ns.db.tools.owned = { t = 0, list = {} }
    ns.db.ledger[ns.Util.RealmKey()] = nil
    -- the AH reports 0 auctions but is not "full": unknown, not "none"
    local save = G.C_AuctionHouse.HasFullOwnedAuctionResults
    G.C_AuctionHouse.HasFullOwnedAuctionResults = function() return false end
    T.Invalidate()
    local r = T.Undercuts()
    eq(r.ok, false); eq(r.reasonKey, "noowned"); reasons_ok(ns, r)
    G.C_AuctionHouse.HasFullOwnedAuctionResults = save
    -- old scan: computed, but no chat alert
    H.ah.owned = { { itemKey = { itemID = 8201 }, quantity = 1, buyoutAmount = 1000, status = 0, auctionID = 6001, timeLeftSeconds = 100 } }
    H.fire_owned(); H.advance(1)
    env.build(8201, { levels = { { 900, 4 }, { 1000, 1 } } })
    local mark = #H.chat
    env.commit(8)
    eq(count(chatSince(mark), "Undercut:"), 0, "a scan older than 6h does not alert")
    eq(#T.Undercuts().rows, 1)
    H.ah.owned = {}; H.fire_owned(); H.advance(1)
  end)

  -- ---------------------------------------------------------------- shopping lists
  step("shopping list: partly fillable under its caps, one total, one line when it changes", function()
    env.wipe()
    env.build(8301, { levels = { { 100, 4 }, { 110, 3 }, { 130, 20 } } })
    env.build(8302, { levels = { { 100, 6 } } })
    check(T.ListCreate("Mats").ok)
    check(T.ListSet("Mats", 8301, 10, 120).ok); check(T.ListSet("Mats", 8302, 5, 50).ok); check(T.ListSet("Mats", 8399, 3, 500).ok)
    check(not T.ListSet("Mats", "junk", 1, 1).ok and T.ListSet("Mats", "junk", 1, 1).reasonKey == "noitem")
    local mark = #H.chat
    env.commit(0.2)
    local r = T.Shopping("Mats")
    check(r.ok, r.reason)
    local by = idset(r.lines)
    eq(by[8301].state, "buy"); eq(by[8301].buy, 7); eq(by[8301].available, 7); eq(by[8301].cost, 400 + 330); eq(by[8301].short, 3)
    near(by[8301].avgUnit, 730 / 7)
    eq(by[8302].state, "none under cap"); eq(by[8302].buy, 0); eq(by[8302].cheapest, 100)
    eq(by[8399].state, "no data"); check(by[8399].reason and #by[8399].reason > 5)
    eq(r.total, 730); eq(r.buyLines, 1); eq(r.buyUnits, 7); eq(r.wantedUnits, 18)
    eq(count(chatSince(mark), "Shopping list 'Mats'"), 1, "one buy-now line")
    mark = #H.chat
    env.commit(0.1)
    eq(count(chatSince(mark), "Shopping list 'Mats'"), 0, "silent while unchanged")
    env.build(8301, { levels = { { 100, 2 }, { 110, 3 }, { 130, 20 } } })
    mark = #H.chat
    env.commit(0.1)
    eq(T.Shopping("Mats").total, 200 + 330); eq(count(chatSince(mark), "Shopping list 'Mats'"), 1, "changed: a new line")
    eq(T.ShoppingAll().total, 530)
    eq(T.Shopping("nope").reasonKey, "nolist")
    -- slash round trip
    say("/dm list new Herbs")
    local out = say("/dm list add Herbs item:8302 3 1g"); check(has(out, "up to"), out)
    out = say("/dm list show Mats"); check(has(out, "buy 5/10") or has(out, "buy 2/10"), out)
    out = say("/dm list remove Herbs item:8302"); check(has(out, "removed"), out)
    check(T.ListDelete("Herbs").ok); eq(#T.ListNames(), 1)
    check(T.ListRemove("Mats", 8399).ok)
  end)

  -- ---------------------------------------------------------------- reset finder
  step("reset finder: pays / fails once resupply is modelled / only aggressive shows it / deep book ignored", function()
    env.wipe()
    local book = { { 60, 2 }, { 65, 1 }, { 70, 1 }, { 300, 20 }, { 310, 20 }, { 320, 20 } }
    local lows = { { 4, 290 }, { 3, 295 }, { 2, 300 }, { 1, 300 } }
    local function hist(qtyFor)
      local h = {}
      for _, d in ipairs(lows) do h[#h + 1] = { d[1], d[2], qtyFor(d[1]) } end
      return h
    end
    -- 9001 PAYS: steady supply, fair evidence
    env.build(9001, { hist = hist(function() return 64 end), levels = book, sr = sr(3, 40, 5) })
    -- 9002 FAILS: looks as good on paper, but the listed quantity grew from 4 to 64 in a day and sales are rare
    env.build(9002, { hist = hist(function() return 4 end), levels = book, sr = sr(1, 40, 5), vendor = 100 })
    -- 9003 AGGRESSIVE ONLY: same book, one day of history, no sell-through evidence
    env.build(9003, { hist = { { 1, 300, 64 } }, levels = book })
    -- 9004 DEEP: thousands of units, not a thin book
    env.build(9004, { hist = hist(function() return 6000 end), levels = { { 100, 1000 }, { 105, 1000 }, { 110, 1000 }, { 300, 3000 } }, sr = sr(30, 40, 9) })
    env.commit(0.5)

    local std = T.Reset({ mode = "standard" })
    check(std.ok, std.reason)
    seq(ids_of(std.rows), { 9001 }, "standard view")
    local row = std.rows[1]
    local best, bestRoi = row.best, row.bestRoi
    eq(best.level, 3); eq(best.units, 4); eq(best.cost, 255); eq(best.relist, 291); eq(best.netUnit, 276); eq(best.profitFull, 4 * 276 - 255)
    eq(best.queueAhead, 0); eq(best.soldFraction, 1); eq(best.soldModeled, true); near(best.hoursToSell, 4 / 0.375)
    near(best.profitExpected, best.profitFull, "everything sells before the floor is undercut")
    eq(bestRoi.level, 2, "the best return on gold is a smaller clear"); check(bestRoi.roi > best.roi)
    check(best.profitStress < best.profitExpected and best.profitStress > 0, "stress case is lower but still positive")
    check(best.breakEvenFraction and best.breakEvenFraction < 0.2, "break-even fraction " .. tostring(best.breakEvenFraction))
    check(best.risk.points <= 3 and #best.risk.reasons >= 1, "risk reasons present")
    check(#row.levels >= 2, "every clear-to level is evaluated: " .. #row.levels)
    eq(std.topProfit, 9001); eq(std.topRoi, 9001)
    check(std.skipped.mode >= 2, "the failing and the no-evidence items are hidden in this view")
    -- deep book never examined, never flagged
    for _, v in ipairs({ "conservative", "standard", "aggressive" }) do
      check(not idset(T.Reset({ mode = v }).rows)[9004], "deep book flagged in " .. v)
    end

    local agg = T.Reset({ mode = "aggressive" })
    local by = idset(agg.rows)
    check(by[9001] and by[9002] and by[9003], "aggressive shows all three: " .. table.concat(ids_of(agg.rows), ","))
    local f = by[9002].best
    check(f.profitFull > 600, "9002 looks good on paper")
    check(f.profitExpected < 0, "9002 loses money once resupply and the deposit are modelled: " .. f.profitExpected)
    check(f.soldFraction < 0.2 and f.deposit > 0, "mostly unsold before the undercut, deposit at risk")
    eq(f.risk.grade, "extreme"); check(has(table.concat(f.risk.reasons, " | "), "new supply"), "supply named in the reasons")
    local g = by[9003].best
    eq(g.soldModeled, false); eq(g.soldFraction, 0.7, "aggressive assumption without evidence"); check(g.relist >= 300, "aggressive re-list is the full supported price (no factor)")
    check(g.risk.points >= 4 and (g.risk.grade == "high" or g.risk.grade == "extreme"), "graded " .. g.risk.grade)
    check(by[9001].best.relist >= 300, "aggressive 9001 re-lists at the supported price")
    local con = T.Reset({ mode = "conservative" })
    seq(ids_of(con.rows), { 9001 }, "conservative view")
    eq(con.rows[1].best.relist, 270, "conservative assumes a lower re-list")
    -- computed the same in every view: same units and cost for the same level
    eq(con.rows[1].best.level, std.rows[1].best.level)
    -- budget: fits the gold the player has
    local poor = T.Reset({ mode = "standard", budget = 200 })
    eq(poor.rows[1].best.level, 2, "budget 200 only affords the first two levels")
    local broke = T.Reset({ mode = "standard", budget = 100 })
    eq(#broke.rows, 0); check(broke.skipped.overBudget >= 1 and has(broke.note, "over budget"), broke.note)
    local rich = T.Reset({ mode = "standard" })
    eq(rich.budget, 123456789, "default budget is the player's gold")
    -- watch hook
    local w = T.ResetWatch(9001, best)
    check(w.ok, w.reason); eq(w.price, 290); eq(ns.db.watch[9001].below, 290); eq(ns.db.tools.resetWatch[9001].price, 290)
    -- setting selects the default view
    eq(T.Setting("resetMode"), "standard")
    T.Setting("resetMode", "aggressive")
    check(#T.Reset().rows >= 3, "default view follows the setting")
    T.Setting("resetMode", "standard")
    local out = say("/dm reset conservative"); check(has(out, "Reset finder (conservative"), out)
    check(has(out, "because:"), "risk reasons printed")
    -- evidence leads: a backed clear stays ahead of an unproven one, whatever the raw profit says
    eq(by[9001].rank.evidence, "backed", "9001 is backed by sell-through")
    eq(by[9003].rank.evidence, "unproven", "9003 has no measured sales")
    local function order(key)
      local ids = {}
      for _, r in ipairs(T.ResetSort(agg.rows, key)) do ids[#ids + 1] = r.id end
      return ids
    end
    local ev = order("evidence")
    local pos = {}
    for i, id in ipairs(ev) do pos[id] = i end
    check(pos[9001] < pos[9003], "evidence sort puts backed 9001 ahead of unproven 9003: " .. table.concat(ev, ","))
    local saw
    for _, r in ipairs(T.ResetSort(agg.rows, "evidence")) do
      if r.rank.evidence == "unproven" then saw = true
      else check(not saw, "an unproven row is ahead of " .. r.rank.evidence .. " item " .. r.id) end
    end
    local fullRows = T.ResetSort(agg.rows, "full")
    eq(#fullRows, #agg.rows, "the raw profit sort hides nothing")
    for i = 2, #fullRows do
      check(fullRows[i - 1].best.profitFull >= fullRows[i].best.profitFull, "full sort is raw profit if all sells")
    end
    T.Setting("resetMode", "standard")
  end)

  -- ---------------------------------------------------------------- the window
  step("window: every tool page paints, aliases hold, soulbound is not posted", function()
    local UI = ns.UI
    local function texts()
      local out = {}
      for _, w in ipairs(H.widgets) do
        if w.__.type == "FontString" and w:IsVisible() then
          local tx = w:GetText()
          if tx and tx ~= "" then out[#out + 1] = H.stripColor(tx) end
        end
      end
      return table.concat(out, "\n")
    end
    local function noerr(mark, where)
      local c = chatSince(mark)
      check(not has(c, "Window error"), where .. " window error: " .. c)
    end
    local function help_ok(where)
      for _, w in ipairs(H.widgets) do
        if w.__.type == "Button" and w:IsVisible() and w.label then
          local tx = w.label:GetText()
          if tx and tx ~= "" then
            check(type(w.helpRef) == "string" and w.helpRef ~= "", where .. " button '" .. H.stripColor(tx) .. "' has no help")
          end
        end
      end
    end
    -- a vendor that beats the auction house, an unknown vendor, and one soulbound stack
    H.item_sell[9002] = 100000
    H.item_cache[8999] = true
    H.bag_contents[0] = { n = 3, { id = 9001, count = 2 }, { id = 9002, count = 1 }, { id = 8999, count = 1, bound = true } }
    H.fire_event("BAG_UPDATE_DELAYED")
    T.Invalidate()
    local bound = T.Post(8999)
    eq(bound.ok, false); eq(bound.reasonKey, "bound"); reasons_ok(ns, bound)
    local pl = T.PostList()
    check(pl.ok, pl.reason or "post list")
    local posted = {}
    for _, r in ipairs(pl.rows or {}) do posted[r.id] = true end
    for _, r in ipairs(pl.vendorRows or {}) do posted[r.id] = true end
    check(not posted[8999], "a soulbound item is not in the posting list")
    check((pl.bound or 0) >= 1, "the list counts the soulbound item it skipped")
    local free = T.Post(9001)
    check(free.ok, free.reason or "9001 can be posted")

    T.Setting("resetMode", "aggressive")
    local pages = { "pulse", "sniper", "reset", "flips", "lists", "sell", "bags", "auctions", "craft", "portfolio", "watch", "movers", "settings" }
    for _, key in ipairs(pages) do
      local mark = #H.chat
      UI.Show(key); H.advance(0.2)
      eq(UI.state.tab, key, "opened " .. key)
      noerr(mark, key)
      help_ok(key)
    end
    local mark = #H.chat
    UI.Show("ledger"); H.advance(0.2)
    eq(UI.state.tab, "auctions", "/dm ledger still opens My auctions")
    noerr(mark, "ledger")
    UI.Show("snipe"); eq(UI.state.tab, "sniper")
    UI.Show("post"); eq(UI.state.tab, "sell")
    UI.Show("undercuts"); eq(UI.state.tab, "auctions")
    UI.Show("shopping"); eq(UI.state.tab, "lists")
    UI.Show("resets"); eq(UI.state.tab, "reset")
    local rail = texts()
    for _, label in ipairs({ "Sniper", "Resets", "Vendor flips", "Shopping lists", "Post", "Bags", "My auctions", "Craft profit", "Portfolio", "Watchlist" }) do
      check(has(rail, label), "rail shows " .. label)
    end
    UI.Show("bags"); H.advance(0.2)
    local bags = texts()
    for _, bit in ipairs({ "RANGE", "AH ?", "VENDOR", "BOUND" }) do
      check(has(bags, bit), "bags page shows " .. bit)
    end
    UI.Show("reset"); H.advance(0.2)
    local rt = texts()
    local backedAt = string.find(rt, "EVIDENCE-BACKED", 1, true)
    local unprovenAt = string.find(rt, "UNPROVEN", 1, true)
    check(backedAt and unprovenAt and backedAt < unprovenAt, "the reset list leads with evidence: " .. rt:sub(1, 500))
    local row
    for _, w in ipairs(H.widgets) do
      if w.id == 9001 and w.__.type == "Button" and w.name and w:IsVisible() then row = w end
    end
    check(row, "reset row for 9001")
    mark = #H.chat
    row:Click()
    H.advance(0.2)
    noerr(mark, "reset detail")
    local dt = texts()
    check(has(dt, "Watch this reset") and has(dt, "IF ALL SELLS") and has(dt, "EXPECTED"), "reset detail: " .. dt:sub(1, 500))
    help_ok("reset detail")
    mark = #H.chat
    UI.ShowItem(9001); H.advance(0.2)
    noerr(mark, "item card")
    local card = texts()
    check(has(card, "POSTING ADVICE") and has(card, "SELLERS") and has(card, "RECIPES") and has(card, "SHOPPING LIST"), "card sections: " .. card:sub(1, 600))
    check(has(card, "RESET"), "card names the reset")
    help_ok("item card")
    local badges = UI.Badges()
    check(type(badges.auctions) == "number" and type(badges.lists) == "number" and type(badges.watch) == "number", "rail badges are counts")
    T.Setting("resetMode", "standard")
    H.bag_contents[0] = nil
    H.fire_event("BAG_UPDATE_DELAYED")
    T.Invalidate()
    UI.Hide()
  end)

  -- ---------------------------------------------------------------- craft profit
  step("craft: provider interface, catalog route, profitable now, incomplete recipes, thin books", function()
    env.wipe()
    rawset(G, "IsPlayerSpell", function(id) return id == 2149 end)
    local srcs = T.RecipeSources()
    local names = {}
    for _, s in ipairs(srcs) do names[s.name] = s end
    check(names.catalog and names.catalog.recipes > 2000, "generated catalog provider present")
    check(names.decades and names.decades.recipes == 0, "the Decades global is not exposed, so that provider is inactive")
    -- catalog recipe 2149: out 2302 x1 from 2318 x2 + 2320 x1
    env.build(2318, { levels = { { 100, 10 }, { 110, 10 }, { 120, 10 } } })
    env.build(2320, { levels = { { 70, 10 }, { 80, 10 } } })
    env.build(2302, { levels = { { 1000, 4 }, { 1100, 4 }, { 1200, 4 } } })   -- market 1000
    -- a custom provider (what an integrator would register)
    local prov = { Version = "test",
      Recipes = function() return { 7001, 7002, 7003, 7004 } end,
      Get = function(id)
        local t = {
          [7001] = { out = 7101, outQty = 1, reagents = { { id = 7201, qty = 2 }, { id = 7202, qty = 1 } }, profession = 171, professionName = "Alchemy", known = true },
          [7002] = { out = 7102, outQty = 2, reagents = { { id = 7201, qty = 2 } }, profession = 171, professionName = "Alchemy", known = false },
          [7003] = { out = 7101, outQty = 1, reagents = { { id = 7299, qty = 1 } }, profession = 171 },
          [7004] = { out = 7104, outQty = 1, reagents = { { id = 7201, qty = 1 } }, profession = 171, known = true },
        }
        return t[id]
      end }
    check(T.RegisterRecipeProvider("test", prov, 5))
    check(not T.RegisterRecipeProvider("bad", { Recipes = 1 }), "a malformed provider is refused")
    env.build(7201, { levels = { { 100, 10 }, { 100, 10 } } })
    ns.db.vendor[7202] = 50                                                  -- vendor-only reagent
    env.build(7101, { listings = 6, levels = { { 2000, 3 }, { 2100, 3 } } })  -- sells at 2000
    env.build(7102, { listings = 6, levels = { { 100, 3 }, { 110, 3 } } })    -- 2 x 100 sells for far less than the 200 of reagents
    env.build(7104, { listings = 2, levels = { { 5000, 1 }, { 5100, 1 } } })  -- profitable on paper, thin book
    env.commit(0.5)
    local r = T.Craft()
    check(r.ok, r.reason)
    local by = idset(r.rows)
    local a = by[7001]
    check(a, "7001 listed")
    eq(a.cost, 250, "2 x 100 from the book + 1 vendor reagent at 50"); eq(a.salePrice, 2000); eq(a.net, 1900); eq(a.profit, 1650)
    eq(a.profitableNow, true); eq(a.known, true); eq(a.source, "test"); eq(a.reagents[2].source, "vendor"); eq(a.reagents[1].source, "ah")
    local b = by[7002]
    eq(b.net, 2 * 95, "two units of 100 sell for 95 each after the cut"); check(b.profit < 0 and not b.profitableNow, "loss-making")
    check(not by[7003] and r.incomplete >= 1, "recipe with an unpriced reagent is counted, not listed")
    local th = by[7004]
    eq(th.flags.thin, true); eq(th.profitableNow, false); check(th.profit > 1000, "thin book is flagged, not 'profitable now'")
    -- catalog route with known detection
    local c = by[2149]
    check(c, "catalog recipe 2149 priced")
    eq(c.source, "catalog"); eq(c.known, true); eq(c.cost, 2 * 100 + 70); eq(c.salePrice, 1000); eq(c.profit, 950 - 270)
    eq(c.professionName, "Leatherworking")
    check(r.rows[1].profitableNow, "profitable-now rows come first")
    -- filters
    local known = T.Craft({ known = true })
    for _, x in ipairs(known.rows) do eq(x.known, true) end
    check(idset(known.rows)[7001] and idset(known.rows)[2149] and not idset(known.rows)[7002])
    local alch = T.Craft({ profession = "alchemy" })
    for _, x in ipairs(alch.rows) do eq(x.professionName, "Alchemy") end
    check(#T.RecipesFor(2302) >= 1 and T.Recipe(2149).out == 2302)
    T.UnregisterRecipeProvider("test")
    check(not idset(T.Craft().rows)[7001], "unregistered provider's recipes are gone")
    local out = say("/dm craft"); check(has(out, "Craft profit:"), out)
  end)

  step("craft: live trade-skill window route (observed recipes)", function()
    local TS = G.C_TradeSkillUI
    TS.GetRecipeSchematic = function(id)
      if id == 99999 then
        return { outputItemID = 7101, quantityMin = 1, reagentSlotSchematics = {
          { reagentType = 1, quantityRequired = 3, reagents = { { itemID = 7201 } } },
          { reagentType = 2, quantityRequired = 1, reagents = { { itemID = 7202 } } } } }   -- optional reagent: not a cost
      end
      return { outputItemID = 2302, quantityMin = 1, reagentSlotSchematics = { { reagentType = 1, quantityRequired = 5, reagents = { { itemID = 2318 } } } } }
    end
    TS.GetRecipeInfo = function(id) return { learned = (id == 99999) } end
    local n = T.ObserveTradeSkill()
    eq(n, 4, "H.recipes lists four recipes")
    local r = T.Recipe(99999)
    check(r and r.source == "observed" and r.known == true and #r.reagents == 1 and r.reagents[1].qty == 3, "observed recipe merged")
    eq(T.Recipe(2149).source, "catalog", "catalog wins over an observation of the same recipe")
    -- the event path is debounced
    H.fire_event("TRADE_SKILL_SHOW"); H.fire_event("TRADE_SKILL_LIST_UPDATE"); H.advance(3)
    check(ns.db.tools.recipes[99999], "saved for later sessions")
    TS.GetRecipeSchematic = nil; TS.GetRecipeInfo = nil
    ns.db.tools.recipes = {}; T.Invalidate()
  end)

  -- ---------------------------------------------------------------- seller view
  step("seller view: gating, exactly one request, analysis, memory", function()
    local AH = G.C_AuctionHouse
    local calls = { search = 0, more = 0, keys = 0 }
    local script = {}   -- itemID -> { full =, rows = {...}, kind = }
    AH.MakeItemKey = function(id) calls.keys = calls.keys + 1; return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end
    AH.SendSearchQuery = function(key, sorts, sep)
      calls.search = calls.search + 1
      calls.last = { key = key, sorts = sorts, sep = sep }
      local s = script[key.itemID]
      if s and s.answer ~= false then
        C_Timer.After(1.5, function()
          s.delivered = true
          if s.kind == "item" then H.fire_event("ITEM_SEARCH_RESULTS_UPDATED", key) else H.fire_event("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID) end
        end)
      end
    end
    AH.RequestMoreCommoditySearchResults = function(id)
      calls.more = calls.more + 1
      local s = script[id]
      C_Timer.After(1, function() s.full = true; H.fire_event("COMMODITY_SEARCH_RESULTS_ADDED", id) end)
    end
    AH.GetNumCommoditySearchResults = function(id) local s = script[id]; return (s and s.kind ~= "item" and s.delivered) and #s.rows or 0 end
    AH.GetCommoditySearchResultInfo = function(id, i)
      local r = script[id].rows[i]
      return { unitPrice = r[1], quantity = r[2], owners = r[3], totalNumberOfOwners = r[4], auctionID = 1000 + i, containsOwnerItem = false, timeLeftSeconds = 5000 }
    end
    AH.HasFullCommoditySearchResults = function(id) return script[id].full ~= false end
    AH.GetNumItemSearchResults = function(key) local s = script[key.itemID]; return (s and s.kind == "item" and s.delivered) and #s.rows or 0 end
    AH.GetItemSearchResultInfo = function(key, i)
      local r = script[key.itemID].rows[i]
      return { buyoutAmount = r[1], quantity = r[2], owners = r[3], totalNumberOfOwners = r[4], auctionID = 2000 + i, itemKey = key }
    end
    AH.HasFullItemSearchResults = function(key) return script[key.itemID].full ~= false end
    -- 7301: commodity; the cheap end is shared; one anonymous seller holds 72%
    script[7301] = { kind = "commodity", rows = { { 100, 50, { "Alice" }, 1 }, { 110, 30, { "Bob" }, 1 }, { 120, 200, { "Alice", "Cara", "Dan" }, 5 }, { 150, 720, {}, 1 } } }
    -- 7302: the cheap end belongs to one seller; another holds most of the book
    script[7302] = { kind = "commodity", rows = { { 100, 60, { "Eve" }, 1 }, { 105, 40, { "Eve" }, 1 }, { 200, 300, { "Fay" }, 1 } } }
    -- 7303: a non-commodity item; incomplete first answer, one "more" request
    script[7303] = { kind = "item", full = true, rows = { { 5000, 1, { "Gus" }, 1 }, { 5100, 1, { "Hal" }, 1 } } }
    -- 7304: the server never answers
    script[7304] = { kind = "commodity", answer = false, rows = {} }
    -- 7305: incomplete commodity answer, completed by one "more" request
    script[7305] = { kind = "commodity", full = false, rows = { { 10, 100, { "Ivy" }, 1 }, { 12, 100, { "Jon" }, 1 } } }

    -- gating, nothing sent
    local r = T.SellersLookup(7301); eq(r.ok, false); eq(r.reasonKey, "ahclosed"); reasons_ok(ns, r); eq(calls.search, 0)
    H.open_ah()
    H.ah.throttleReady = false
    r = T.SellersLookup(7301); eq(r.reasonKey, "throttled"); eq(calls.search, 0)
    H.ah.throttleReady = true
    check(T.SellersCanLookup(7301).ok and calls.search == 0, "the pre-check sends nothing")
    -- the lookup
    r = T.SellersLookup(7301)
    check(r.ok and r.pending, "lookup accepted")
    eq(calls.search, 1); eq(calls.last.key.itemID, 7301); eq(calls.last.sep, false); eq(calls.last.sorts[1].sortOrder, 0)
    eq(T.SellersLookup(7302).reasonKey, "pending", "one lookup at a time"); eq(calls.search, 1)
    check(T.SellersState().pending and T.SellersState().id == 7301)
    H.advance(2)
    eq(T.SellersState().pending, false); eq(calls.search, 1, "no further request was needed"); eq(calls.more, 0)
    local s = T.Sellers(7301)
    check(s.ok, s.reason)
    eq(s.units, 1000); eq(s.kind, "commodity"); eq(s.complete, true); check(s.fresh)
    eq(s.sellers[1].named, false); eq(s.sellers[1].soleUnits, 720); near(s.topShareMin, 0.72); eq(s.concentrated, true)
    local alice
    for _, x in ipairs(s.sellers) do if x.name == "Alice" then alice = x end end
    eq(alice.soleUnits, 50); eq(alice.sharedUnits, 200); near(alice.shareMax, 0.25); eq(s.ownersAtLeast >= 5, true)
    eq(s.cheapEnd.oneSeller, "no", "a shared price row at the cheap end"); eq(s.cheapEnd.units, 280)
    local mem = ns.db.tools.sellers[ns.Util.RealmKey()]["7301"]
    check(mem and mem.t <= time() and mem.t > time() - 10 and #mem.rows == 4, "remembered with a timestamp")
    check(T.SellersFor(7301, 3600), "a fresh lookup is offered to other tools")
    -- min gap between lookups
    H.advance(6)
    r = T.SellersLookup(7302); check(r.ok, r.reason); H.advance(2)
    s = T.Sellers(7302)
    eq(s.cheapEnd.oneSeller, "yes"); eq(s.cheapEnd.owner, "Eve"); near(s.topShareMin, 0.75); eq(s.top.name, "Fay"); eq(s.concentrated, true)
    -- item lookups
    H.advance(6)
    r = T.SellersLookup(7303); check(r.ok); H.advance(2)
    s = T.Sellers(7303); eq(s.kind, "item"); eq(s.units, 2); eq(s.cheapEnd.oneSeller, "yes", "one unit is the cheapest 15%: one seller"); eq(s.cheapEnd.owner, "Gus")
    -- incomplete answer: exactly one extra request, and only then
    H.advance(6)
    r = T.SellersLookup(7305); check(r.ok); H.advance(1.6)
    eq(calls.more, 1, "one 'more results' request"); eq(T.SellersState().pending, true)
    H.advance(1.2)
    eq(T.SellersState().pending, false); eq(T.Sellers(7305).complete, true)
    -- no answer: times out, the lookup is released
    H.advance(6)
    local before = calls.search
    r = T.SellersLookup(7304); check(r.ok); eq(calls.search, before + 1)
    H.advance(21)
    eq(T.SellersState().pending, false); eq(T.Sellers(7304).reasonKey, "nodata")
    -- scan running blocks it
    H.advance(6)
    local scanning = ns.Scan.IsRunning
    ns.Scan.IsRunning = function() return true end
    eq(T.SellersLookup(7301).reasonKey, "scanning")
    ns.Scan.IsRunning = scanning
    -- events nobody asked for are ignored
    H.fire_event("COMMODITY_SEARCH_RESULTS_UPDATED", 7302)
    local out = say("/dm sellers item:7301"); check(has(out, "CONCENTRATED") and has(out, "Alice"), out)
    out = say("/dm sellers item:7301 lookup"); check(has(out, "sent"), out)
    H.advance(2)
    -- missing API: refused with a reason, never an error
    local keep = AH.SendSearchQuery
    AH.SendSearchQuery = nil
    H.advance(6)
    eq(T.SellersLookup(7301).reasonKey, "noapi")
    AH.SendSearchQuery = keep
    H.close_ah()
  end)

  -- ---------------------------------------------------------------- portfolio
  step("portfolio: bags + auctions + gold over time, realised results from the ledger", function()
    env.wipe()
    ns.db.tools.portfolio[ns.Util.RealmKey()] = {}
    env.build(8401, { levels = { { 1000, 10 }, { 1100, 10 } } })      -- bags: 10 x 1000 market 1000 -> 950 after the cut... best exit
    env.build(8402, { levels = { { 500, 10 }, { 600, 10 } } })
    H.bag_contents[0] = { n = 2, { id = 8401, count = 5 }, { id = 8402, count = 2 } }
    H.fire_event("BAG_UPDATE_DELAYED")
    H.ah.owned = { { itemKey = { itemID = 8402 }, quantity = 4, buyoutAmount = 600, status = 0, auctionID = 7001, timeLeftSeconds = 100 },
                   { itemKey = { itemID = 8402 }, quantity = 1, buyoutAmount = 700, status = 1, auctionID = 7002, timeLeftSeconds = 100 } }
    H.fire_owned(); H.advance(1)
    local L = ns.db.ledger[ns.Util.RealmKey()]
    L.posts = {
      { id = 8402, price = 600, quantity = 4, time = time() - 86400, auctionID = 7001, state = "active" },
      { id = 8402, price = 700, quantity = 1, time = time() - 86400, auctionID = 7002, state = "sold" },
      { id = 8401, price = 1000, quantity = 3, time = time() - 3 * 86400, auctionID = 7003, state = "sold" },
      { id = 8401, price = 1000, quantity = 2, time = time() - 3 * 86400, auctionID = 7004, state = "gone" },
      { id = 8401, price = 900, quantity = 5, time = time() - 40 * 86400, auctionID = 7005, state = "sold" },
    }
    env.commit(0.5)
    eq(#ns.db.tools.portfolio[ns.Util.RealmKey()], 1, "the refresh recorded the first point")
    local r = T.Portfolio()
    check(r.ok, r.reason)
    eq(r.now.gold, 123456789)
    eq(r.now.auc, 570 * 4, "active auction at its ask (600) after the cut"); eq(r.now.sold, 665); eq(r.now.nAuc, 1)
    eq(r.now.bag, r.now.bagAh, "no vendor prices known: best exit is the auction house")
    check(r.now.bag == 5 * 950 + 2 * 475, "bag value after the cut: " .. r.now.bag)
    eq(r.now.total, r.now.gold + r.now.bag + r.now.auc + r.now.sold)
    local all, d30 = r.realised.all, r.realised.d30
    eq(all.posted, 5); eq(all.sold, 3); eq(all.soldUnits, 9); eq(all.gone, 1); eq(all.active, 1)
    eq(d30.posted, 4); eq(d30.soldUnits, 4); eq(d30.soldNet, 665 + 3 * 950); near(d30.sellRate, 4 / 6)
    check(r.change == nil and r.changeReason == T.REASONS.twodays, "one point only: 'needs two scan-days'")
    -- a day later: change vs the earlier point, and the hourly gap is respected
    eq(T.PortfolioRecord(false), nil, "no second point within the hour")
    H.advance(25 * 3600)
    env.commit(0.5)    -- the hook records it by itself
    eq(#ns.db.tools.portfolio[ns.Util.RealmKey()], 2, "recorded on the refresh")
    local r2 = T.Portfolio()
    check(r2.change and r2.change.d1, "change vs a day ago")
    local pts = ns.db.tools.portfolio[ns.Util.RealmKey()]
    eq(r2.change.d1.delta, 0, string.format("first %d/%d/%d/%d second %d/%d/%d/%d", pts[1].gold, pts[1].bag, pts[1].auc, pts[1].sold, pts[2].gold, pts[2].bag, pts[2].auc, pts[2].sold))
    check(has(table.concat(T.PortfolioLines(r2), "\n"), "Portfolio:"))
    local out = say("/dm portfolio"); check(has(out, "ledger (30d)"), out)
    H.bag_contents[0] = nil; H.ah.owned = {}
  end)

  -- ---------------------------------------------------------------- 2.4.0: smart price, weekday pattern, posting, vendor flips
  local function own_auctions(list)
    H.ah.owned = {}
    for i, a in ipairs(list) do
      H.ah.owned[i] = { itemKey = { itemID = a.id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }, quantity = a.q, buyoutAmount = a.unit,
                        status = 0, auctionID = a.aid, timeLeftSeconds = 40000 }
    end
    H.fire_owned(); H.advance(1)
  end
  local function factor(s, key)
    for _, f in ipairs(s.factors) do if f.key == key then return f end end
  end

  step("2.4.0 API: smart price, season, posting, flips, their help and reasons", function()
    for _, f in ipairs({ "SmartPrice", "SmartList", "SmartLines", "Season", "SeasonLines", "PostInfo", "PostCheck", "PostNow", "PostLog", "LastPost",
      "VendorFlips", "VendorFlipLines" }) do
      check(type(T[f]) == "function", "Tools." .. f .. " missing")
    end
    for _, key in ipairs({ "sell", "flips" }) do
      local h = T.HELP[key]
      check(h and h.title and h.text and #h.text > 80, "help for " .. key)
      for rk in pairs(h.unavailable or {}) do check(T.REASONS[rk] == h.unavailable[rk], "help reason " .. rk) end
      for ak, a in pairs(h.actions or {}) do
        check(a.title and a.text and #a.text > 40, "help action " .. key .. "." .. ak)
        for rk in pairs(a.unavailable or {}) do check(T.REASONS[rk], "action reason " .. rk) end
      end
      for ck, c in pairs(h.columns or {}) do check(c.title and c.text and #c.text > 30, "help column " .. key .. "." .. ck) end
    end
    check(has(T.HELP.sell.actions.post.text, "deposit"), "the post help says what it costs")
    local subs = say("/dm help")
    for _, s in ipairs({ "smart", "season", "flips" }) do check(has(subs, "/dm " .. s), "/dm " .. s .. " not registered") end
    env.today = ns.Data.ScanDay()   -- the clock moved a day in the portfolio step: build from the real today
    local d = T.I.Durations()
    eq(#d, 3); eq(d[1].hours, 2); eq(d[3].hours, 24); eq(d[3].idx, 3)   -- build 16001: 2 / 8 / 24 hours
  end)

  step("smart price: tight book undercuts, bait is skipped, a tie is never posted", function()
    env.wipe()
    H.ah.owned = {}; ns.db.tools.owned = { t = 0, list = {} }
    local flat = { { 1, 1000, 30 }, { 2, 1000, 30 }, { 3, 1000, 30 } }
    env.build(8501, { hist = flat, listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(8504, { listings = 10, levels = { { 500, 1 }, { 1000, 10 }, { 1010, 10 }, { 1020, 30 } } })
    env.commit(0.5)
    local a = T.SmartPrice(8501, { count = 3 })
    check(a.ok, a.reason)
    eq(a.price, 990, "1% under the cheapest listing"); eq(a.anchor, 990); eq(a.adj, 0); eq(a.action, "post")
    eq(a.qty, 3); eq(a.duration, 3, "no estimate: the longest auction"); eq(a.option.ahead, 0)
    eq(a.options[1].key, "smart"); eq(#a.options, 5, "the smart row and the four plain ones")
    eq(a.option.netTotal, 940 * 3)
    check(has(a.anchorWhy, "tight"), a.anchorWhy)
    check(has(a.reason, "Smart"), a.reason)
    -- bait: one unit at half the market price is not the anchor, and the market price itself is not tied
    local b = T.SmartPrice(8504, { count = 2 })
    check(b.ok, b.reason)
    eq(b.market, 1000); check(b.baitBelow, "bait flagged")
    eq(b.anchor, 1000, "the anchor is the market price"); eq(b.price, 990, "just under the market level, not on it")
    eq(b.option.ahead, 1, "only the bait unit is ahead")
    check(has(b.anchorWhy, "bait"), b.anchorWhy)
    eq(T.SmartPrice("junk").reasonKey, "noitem"); eq(T.SmartPrice(99999).reasonKey, "nobook")
    local out = say("/dm smart item:8501 3"); check(has(out, "Smart price") and has(out, "Anchor"), out)
  end)

  step("smart price: a climb lifts the price and suggests holding; a fall drops it within the cap", function()
    env.wipe()
    -- 8502 climbs ~3.9% a day at a steady pace; listed quantity unchanged
    env.build(8502, { hist = { { 4, 1000, 30 }, { 3, 1040, 30 }, { 2, 1080, 30 }, { 1, 1120, 30 } }, listings = 10,
      levels = { { 1165, 5 }, { 1190, 5 }, { 1200, 20 } } })
    -- 8503 falls ~4.7% a day
    env.build(8503, { hist = { { 4, 1200, 30 }, { 3, 1150, 30 }, { 2, 1100, 30 }, { 1, 1050, 30 } }, listings = 10,
      levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    -- 8505: the same fall, and a vendor who pays 925
    env.build(8505, { hist = { { 4, 1200, 30 }, { 3, 1150, 30 }, { 2, 1100, 30 }, { 1, 1050, 30 } }, listings = 10, vendor = 925,
      levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    -- 8506: a vendor who pays more than the quickest auction nets
    env.build(8506, { listings = 10, vendor = 2000, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.commit(0.5)
    local up = T.SmartPrice(8502, { count = 1 })
    check(up.ok, up.reason)
    local f = factor(up, "momentum")
    check(f and f.pct > 0.015 and f.pct <= T.K.SMART_DRIFT_CAP, "momentum factor: " .. tostring(f and f.pct))
    eq(up.anchor, 1154); check(up.target > 1165, "target above the cheapest: " .. up.target)
    eq(up.price, 1179, "snapped to just under the next listing (1190)")
    check(factor(up, "snap"), "the snap is named")
    eq(up.action, "hold"); check(has(up.hold, "holding"), up.hold)
    check(up.adj <= T.K.SMART_MAX_UP, "capped")
    local down = T.SmartPrice(8503, { count = 1 })
    check(down.ok, down.reason)
    f = factor(down, "momentum")
    check(f and f.pct < 0, "falling: a negative factor")
    check(down.price < 990 and down.price >= math.floor(990 * (1 - T.K.SMART_MAX_DOWN)), "below the plain undercut, inside the cap: " .. down.price)
    check(down.urgent and has(down.urgent, "sooner"), "urgency sentence")
    eq(down.action, "post", "a falling price is never a hold")
    -- the vendor floor: the falling price would net less than the vendor pays
    local fl = T.SmartPrice(8505, { count = 1 })
    check(fl.ok, fl.reason)
    eq(fl.price, math.floor(925 / 0.95) + 1, "raised to the vendor floor"); check(factor(fl, "floor"), "the floor is named")
    check(math.floor(fl.price * 0.95) >= 925, "the floor beats the vendor after the cut")
    local v = T.SmartPrice(8506, { count = 1 })
    eq(v.action, "vendor"); check(has(v.reason, "Vendor it"), v.reason)
  end)

  step("smart price: never undercuts your own cheapest auction", function()
    env.wipe()
    env.build(8507, { listings = 10, levels = { { 1000, 2 }, { 1010, 5 }, { 1020, 20 } } })
    own_auctions({ { id = 8507, q = 2, unit = 1000, aid = 5101 } })
    env.commit(0.5)
    local s = T.SmartPrice(8507, { count = 1 })
    check(s.ok, s.reason)
    eq(s.price, 1000, "matches your own listing"); check(factor(s, "own"), "the reason is named")
    H.ah.owned = {}; ns.db.tools.owned = { t = 0, list = {} }
    H.fire_owned(); H.advance(1); T.Invalidate()
    eq(T.SmartPrice(8507, { count = 1 }).price, 990, "without your own auction it is a plain undercut")
  end)

  step("smart price with sell-through evidence: sits where buyers reach, suggests quantity and duration", function()
    env.wipe()
    local flat = { { 1, 1000, 24 }, { 2, 1000, 24 }, { 3, 1000, 24 } }
    -- every bucket sells 0.4 units an hour: near the market that is 4.8 units in half a 24h auction
    env.build(8508, { hist = flat, listings = 10, sr = sr(4, 10, 5), levels = { { 1000, 2 }, { 1050, 2 }, { 1100, 20 } } })
    env.commit(0.5)
    -- 8509: the same book selling five times as fast
    env.build(8509, { hist = flat, listings = 10, sr = sr(20, 10, 5), levels = { { 1000, 2 }, { 1050, 2 }, { 1100, 20 } } })
    env.commit(0.5)
    local s = T.SmartPrice(8508, { count = 1 })
    check(s.ok, s.reason)
    -- the market price is 1050 (+5%: two bands, 0.8 an hour), so 9.6 units are reached in half a 24h auction:
    -- the 4 units under 1100 are, the 24 at and under it are not
    eq(s.anchor, 1089, "just under the third level: the 4 units ahead are reached in time")
    eq(s.price, 1089); eq(s.option.ahead, 4)
    near(s.option.hours, 5, "4 units ahead at 0.8 an hour")
    eq(s.durationHours, 24, "8h is not twice the 5h estimate"); eq(s.duration, 3)
    eq(s.qty, 1); check(s.qtyWhy == nil)
    check(has(s.anchorWhy, "Buyers have been taking"), s.anchorWhy)
    local fast = T.SmartPrice(8509, { count = 1 })
    eq(fast.price, 1089); near(fast.option.hours, 1)
    eq(fast.durationHours, 2, "the shortest auction with twice the estimate"); eq(fast.duration, 1)
    check(has(fast.durationWhy, "smaller deposit"), fast.durationWhy)
    check(s.confidence == "good" or s.confidence == "fair", s.confidence)
    -- forty units are more than the market takes: first in line, and post fewer
    local big = T.SmartPrice(8508, { count = 40 })
    eq(big.price, 990); eq(big.qty, 9, "0.4 an hour for 24 hours, nothing ahead")
    check(big.qtyWhy and has(big.qtyWhy, "expire"), tostring(big.qtyWhy))
  end)

  step("weekday pattern: silent under two weeks, then finds the planted weekday and prices it in", function()
    env.wipe()
    local wd = T.I.WeekdayOf
    local today = ns.Data.ScanDay()
    local star = wd(today + 1)   -- tomorrow's weekday runs 10% above the others
    check(star ~= nil, "weekday of a scan-day")
    local function plant(days)
      env.wipe()
      for k = 1, 24 do
        local hist = {}
        for ago = days, 1, -1 do
          hist[#hist + 1] = { ago, (wd(today - ago) == star) and 1100 or 1000, 30 }
        end
        env.build(8600 + k, { hist = hist, listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
      end
      env.commit(0.5)
    end
    plant(8)
    local s = T.Season()
    check(s.ok, "season answers"); eq(s.grade, "none", "one full week is not a pattern"); check(has(s.note, "needs 2"), s.note)
    check(has(say("/dm season"), "No weekday pattern yet"), "the slash says so")
    local one = T.SmartPrice(8601, { count = 1 })
    check(one.ok and factor(one, "weekday") == nil, "no weekday factor without a pattern")
    plant(20)
    s = T.Season()
    eq(s.weeks, 3); eq(s.grade, "fair"); eq(s.best, star, "the planted weekday is the best one")
    near(s.f[star], math.exp(math.log(1.1) * 6 / 7) - 1, "its size against the week's average")
    check(not s.flat and s.spread > 0.08, "spread " .. tostring(s.spread))
    eq(s.today, wd(today))
    local out = say("/dm season"); check(has(out, "Weekday pattern") and has(out, T.WEEKDAYS[star]), out)
    local sm = T.SmartPrice(8601, { count = 1 })
    check(sm.ok, sm.reason)
    local f = factor(sm, "weekday")
    check(f and f.pct > 0 and f.pct <= T.K.SMART_WEEKDAY_CAP, "weekday factor: " .. tostring(f and f.pct))
    check(has(f.text, T.WEEKDAYS[star]), f.text)
    eq(sm.action, "hold"); check(has(sm.hold, T.WEEKDAYS[star]), sm.hold)
    check(sm.price > 990, "priced above the plain undercut: " .. sm.price)
    -- a flat market has no pattern to act on
    env.wipe()
    for k = 1, 24 do
      local hist = {}
      for ago = 20, 1, -1 do hist[#hist + 1] = { ago, 1000, 30 } end
      env.build(8600 + k, { hist = hist, listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    end
    env.commit(0.5)
    s = T.Season()
    check(s.flat, "flat prices: no pattern"); check(factor(T.SmartPrice(8601, { count = 1 }), "weekday") == nil, "and no factor")
  end)

  step("posting: refusals by name, one call per post, the right call for the item kind, guards ask twice", function()
    env.wipe()
    H.ah_deposits(true)
    H.ah.posts = {}; H.ah.commodity = { [8701] = true }
    env.build(8701, { listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(8702, { listings = 10, vendor = 2000, levels = { { 5000, 5 }, { 5100, 5 }, { 5200, 20 } } })
    env.commit(0.5)
    H.item_cache[8799] = true
    H.bag_contents[0] = { n = 4, { id = 8701, count = 6 }, { id = 8701, count = 4 }, { id = 8702, count = 1 }, { id = 8799, count = 1, bound = true } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    local good = { price = 990, qty = 4, duration = 3, key = "smart" }
    -- the auction house is closed
    local r = T.PostCheck(8701, good); eq(r.ok, false); eq(r.reasonKey, "ahclosed"); reasons_ok(ns, r)
    eq(T.PostNow(8701, good).reasonKey, "ahclosed"); eq(#H.ah.posts, 0, "nothing was sent")
    H.open_ah(); H.advance(0.5)
    local info = T.PostInfo(8701)
    check(info.ok, info.reason); eq(info.commodity, true); eq(info.inBags, 10); eq(info.available, 10)
    eq(T.PostInfo(8702).commodity, false)
    eq(T.PostInfo(8799).reasonKey, "bound"); eq(T.PostInfo(8123).reasonKey, "nobagitem"); eq(T.PostInfo("x").reasonKey, "noitem")
    eq(T.PostCheck(8701, { price = 990, qty = 11 }).reasonKey, "badqty")
    eq(T.PostCheck(8701, { price = 0, qty = 1 }).reasonKey, "badprice")
    eq(T.PostCheck(8701, { price = 99.5, qty = 1 }).reasonKey, "badprice")
    local money = H.player.money
    H.player.money = 5
    r = T.PostCheck(8701, good); eq(r.reasonKey, "nomoney"); check(has(r.reason, "deposit"), r.reason)
    H.player.money = money
    H.ah.throttleReady = false
    eq(T.PostCheck(8701, good).reasonKey, "throttled")
    H.ah.throttleReady = true
    for _, x in ipairs({ T.PostCheck(8701, { price = 0, qty = 1 }), T.PostCheck(8701, { price = 990, qty = 99 }), T.PostInfo(8123) }) do reasons_ok(ns, x) end
    -- a clean post: a commodity goes through PostCommodity with the unit price
    r = T.PostCheck(8701, good)
    check(r.ok, r.reason); eq(r.deposit, 10 * 3 * 4); eq(r.total, 3960); eq(r.net, 940 * 4); eq(r.durationLabel, "24h"); check(r.confirm == nil)
    eq(#H.ah.posts, 0, "a check sends nothing")
    local mark = #H.chat
    r = T.PostNow(8701, good)
    check(r.ok and r.posted, r.reason or "posted")
    eq(#H.ah.posts, 1)
    local p = H.ah.posts[1]
    eq(p.kind, "commodity"); eq(p.id, 8701); eq(p.qty, 4); eq(p.price, 990); eq(p.duration, 3)
    check(has(H.stripColor(chatSince(mark)), "Post sent: 4 x"), "chat line")
    H.advance(1)
    eq(T.PostInfo(8701).available, 6, "the bags lost what was posted")
    local logT = T.PostLog(5)
    eq(#logT, 1); eq(logT[1].i, 8701); eq(logT[1].q, 4); eq(logT[1].u, 990); eq(logT[1].k, "smart"); eq(logT[1].mk, 1000)
    -- a price under half the market asks twice
    r = T.PostNow(8701, { price = 100, qty = 1, duration = 3 })
    eq(r.ok, false); eq(r.reasonKey, "confirm"); check(has(r.reason, "half the market"), r.reason); eq(#H.ah.posts, 1, "not posted yet")
    r = T.PostNow(8701, { price = 100, qty = 1, duration = 3, confirmed = true })
    check(r.ok, r.reason); eq(#H.ah.posts, 2); eq(H.ah.posts[2].price, 100)
    H.advance(1)
    -- an item (not a commodity) goes through PostItem with the buyout and no bid; below the vendor asks twice
    r = T.PostNow(8702, { price = 1500, qty = 1, duration = 1 })
    eq(r.reasonKey, "confirm"); check(has(r.reason, "vendor"), r.reason); eq(#H.ah.posts, 2)
    r = T.PostNow(8702, { price = 5000, qty = 1, duration = 1 })
    check(r.ok, r.reason); eq(#H.ah.posts, 3)
    p = H.ah.posts[3]
    eq(p.kind, "item"); eq(p.price, 5000); eq(p.bid, nil); eq(p.duration, 1); eq(r.deposit, 25)
    H.advance(1)
    eq(T.PostInfo(8702).reasonKey, "nobagitem", "the item left the bags")
    -- the client raises: the reason says so and nothing is logged
    H.ah.postRaise = "mock refusal"
    r = T.PostNow(8701, { price = 990, qty = 1, duration = 3 })
    eq(r.ok, false); eq(r.reasonKey, "posterror"); check(has(r.reason, "mock refusal"), r.reason); reasons_ok(ns, r)
    H.ah.postRaise = nil
    eq(#T.PostLog(10), 3)
    -- a client without the post calls
    local save = G.C_AuctionHouse.PostCommodity
    G.C_AuctionHouse.PostCommodity = nil
    eq(T.PostInfo(8701).reasonKey, "noapi")
    G.C_AuctionHouse.PostCommodity = save
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("a post the client wants confirmed is left for the game dialog, which is what finishes it", function()
    env.wipe()
    H.ah_deposits(true)
    H.ah.posts = {}; H.ah.commodity = { [8701] = true }
    H.ah.postPending = true
    H.ah.awaiting = nil
    H.ah.confirms = 0
    H.ah.frameConfirms = 0
    H.ah.cached = 0
    H.ah.hiddenPopups = {}
    H.ah.throttleReady = true
    rawset(G, "StaticPopup_Hide", function(which)
      H.ah.hiddenPopups[#H.ah.hiddenPopups + 1] = which
    end)
    env.build(8701, { listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(8702, { listings = 10, levels = { { 5000, 5 }, { 5100, 5 }, { 5200, 20 } } })
    env.commit(0.5)
    H.bag_contents[0] = { n = 4, { id = 8701, count = 8 }, { id = 8702, count = 2 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    H.open_ah(); H.advance(0.5)
    local beforeOwned = H.ah.ownedQueries or 0
    local mark = #H.chat
    local r = T.PostNow(8701, { price = 990, qty = 3, duration = 3, confirmed = true })
    check(r.ok and r.pending, "the post is waiting on the game dialog: " .. tostring(r.reason))
    eq(r.posted, nil)
    check(has(r.reason, "accept"), r.reason)
    check(not has(chatSince(mark), "Post sent"), "must not say the post was sent")
    eq(H.ah.confirms or 0, 0, "ConfirmPost is the dialog's click, not this one")
    eq(#H.ah.posts, 0, "nothing is listed until the dialog is accepted")
    eq(H.ah.throttleReady, false, "the house stays busy until the dialog is accepted")
    eq(H.ah.cached or 0, 1, "the sell frame must hold the post for the dialog")
    check(G.AuctionHouseFrame.CommoditiesSellFrame.pendingPost ~= nil, "pending post was cleared")
    eq(#H.ah.hiddenPopups, 0, "the confirmation dialog must stay up")
    eq(H.ah.ownedQueries or 0, beforeOwned, "no other auction-house request while it is waiting")
    -- the game dialog's Accept calls the sell frame, which confirms with the cached arguments
    G.AuctionHouseFrame.CommoditiesSellFrame:ConfirmPost()
    eq(H.ah.frameConfirms, 1)
    eq(H.ah.confirms, 1)
    eq(#H.ah.posts, 1)
    eq(H.ah.posts[1].kind, "commodity"); eq(H.ah.posts[1].qty, 3); eq(H.ah.posts[1].price, 990)
    eq(H.ah.awaiting, nil)
    eq(H.ah.throttleReady, true, "accepting the dialog frees the house")
    H.advance(1)
    eq(T.PostInfo(8701).available, 5, "the confirmed quantity left the bags")
    check(T.PostCheck(8701, { price = 990, qty = 1, duration = 3 }).ok, "a later post is not stuck on busy")
    -- 2.7.0: a single item is never posted under 1s (the server ignored a 98c post and locked the house)
    H.ah.commodity[8702] = nil
    local fl = T.PostCheck(8702, { price = 98, qty = 1, duration = 1, confirmed = true })
    eq(fl.reasonKey, "itemfloor", "98c for a single item is refused"); reasons_ok(ns, fl)
    eq(#H.ah.posts, 1, "nothing was sent")
    check(T.PostCheck(8702, { price = 100, qty = 1, duration = 1, confirmed = true }).ok, "1s is fine")
    check(T.PostCheck(8701, { price = 50, qty = 1, duration = 3, confirmed = true }).ok, "a commodity may go under 1s")
    -- 2.7.0: a request the server never answers is named, and the refusals say what clears it
    local m0 = #H.chat
    H.fire_event("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT")
    H.advance(16)
    local said = H.stripColor(chatSince(m0))
    check(has(said, "stopped answering") and has(said, "LOG OUT"), "the player is told: " .. said)
    check(T.I.HouseStuck(), "stuck is noted")
    H.ah.throttleReady = false
    eq(T.PostCheck(8702, { price = 5000, qty = 1, duration = 1 }).reasonKey, "stuck", "post refusals name it")
    H.fire_event("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED")
    H.ah.throttleReady = true
    check(not T.I.HouseStuck(), "a reply clears it")
    -- an item uses the item sell frame the same way
    H.ah.commodity[8702] = nil
    mark = #H.chat
    r = T.PostNow(8702, { price = 5000, qty = 1, duration = 1, confirmed = true })
    check(r.ok and r.pending, r.reason)
    eq(r.posted, nil)
    eq(H.ah.confirms, 1, "still not confirmed by the addon")
    eq(H.ah.throttleReady, false)
    check(G.AuctionHouseFrame.ItemSellFrame.pendingPost ~= nil, "item pending post was cleared")
    G.AuctionHouseFrame.ItemSellFrame:ConfirmPost()
    eq(H.ah.confirms, 2)
    eq(#H.ah.posts, 2)
    eq(H.ah.posts[2].kind, "item"); eq(H.ah.posts[2].bid, nil); eq(H.ah.posts[2].price, 5000)
    eq(H.ah.throttleReady, true)
    eq(#H.ah.hiddenPopups, 0)
    check(not has(chatSince(mark), "Post sent"), "must not say the item post was sent")
    H.ah.postPending = false
    H.ah_deposits(false); H.ah.commodity = {}
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("post page: lists the bags with advice, the Post button posts once and waits for the bags", function()
    local UI = ns.UI
    local function texts()
      local out = {}
      for _, w in ipairs(H.widgets) do
        if w.__.type == "FontString" and w:IsVisible() then
          local tx = w:GetText()
          if tx and tx ~= "" then out[#out + 1] = H.stripColor(tx) end
        end
      end
      return table.concat(out, "\n")
    end
    local function btn(ref)   -- by its help reference: the rail has a "Post" entry too
      for _, w in ipairs(H.widgets) do
        if w.__.type == "Button" and w:IsVisible() and w.helpRef == ref and w.label and (w.label:GetText() or "") ~= "" then return w end
      end
    end
    H.bag_contents[0] = { n = 4, { id = 8701, count = 5 }, { id = 8999, count = 2 } }
    H.ah.commodity = { [8701] = true }   -- a stack posts as a commodity on this client (2.5.5: an item posts one per click)
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    local list = T.SmartList()
    check(list.ok, list.reason); eq(#list.rows, 1); eq(list.rows[1].id, 8701); eq(#list.skipped, 1, "an unscanned item is listed apart")
    local mark = #H.chat
    UI.ShowSell(8701); H.advance(0.3)
    eq(UI.state.tab, "sell")
    local c = chatSince(mark); check(not has(c, "Window error"), "post page error: " .. c)
    local t = texts()
    for _, bit in ipairs({ "ADVICE", "SMART", "UNIT PRICE", "DURATION", "Anchor", "Auction house open", "you keep", "NO BOOK", "24h" }) do
      check(has(t, bit), "post page shows " .. bit .. ": " .. t:sub(1, 400))
    end
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.label then
        local tx = w.label:GetText()
        if tx and tx ~= "" then check(type(w.helpRef) == "string" and w.helpRef ~= "", "post page button '" .. H.stripColor(tx) .. "' has no help") end
      end
    end
    local post = btn("sell:post")
    check(post and not post.disabled, "the Post button is live")
    local before = #H.ah.posts
    post:Click()
    eq(#H.ah.posts, before + 1, "one click, one post")
    local p = H.ah.posts[#H.ah.posts]
    eq(p.id, 8701); eq(p.qty, 5); eq(p.price, 990, "the smart price")
    post:Click()
    eq(#H.ah.posts, before + 1, "a second click while the bags catch up posts nothing")
    H.advance(3)
    c = chatSince(mark); check(not has(c, "Window error"), "post page error after posting: " .. c)
    eq(T.PostInfo(8701).reasonKey, "nobagitem")
    -- with the auction house closed the button is off and says why
    H.bag_contents[0] = { n = 4, { id = 8701, count = 3 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    H.close_ah(); H.advance(3)
    UI.ShowSell(8701); H.advance(0.3)
    post = btn("sell:post")
    check(post and post.disabled and post.whyKey == "ahclosed", "closed: the button is off with the reason")
    check(has(texts(), "Open the auction house to post"), "and the header says so")
    post:Click(); eq(#H.ah.posts, before + 1, "a disabled button posts nothing")
    UI.Hide()
    H.bag_contents[0] = nil
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    H.ah_deposits(false); H.ah.commodity = {}
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("vendor flips: margin after the cut, thin outliers and small margins left out, evidence ranks first", function()
    env.wipe()
    local savedVendor = ns.db.vendor
    local savedCache = rawget(G, "AUCTIONATOR_VENDOR_PRICE_CACHE")
    -- nothing known: says so
    ns.db.vendor = {}
    rawset(G, "AUCTIONATOR_VENDOR_PRICE_CACHE", nil)
    env.build(8801, { listings = 10, levels = { { 300, 5 }, { 310, 5 }, { 320, 20 } } })
    env.build(8802, { listings = 10, levels = { { 110, 5 }, { 112, 5 }, { 115, 20 } } })
    env.build(8803, { listings = 1, levels = { { 100000, 1 } } })
    env.build(8804, { listings = 10, sr = sr(4, 10, 5), levels = { { 200, 5 }, { 210, 5 }, { 220, 20 } } })
    env.commit(0.5)
    local r = T.VendorFlips()
    eq(r.ok, false); eq(r.reasonKey, "novendor"); reasons_ok(ns, r)
    ns.db.vendor = { [8801] = 100, [8802] = 100, [8803] = 10, [8804] = 100, [8805] = 100 }
    T.Invalidate()
    r = T.VendorFlips()
    check(r.ok, r.reason)
    eq(r.known, 5); eq(r.priced, 4, "8805 is not on the auction house")
    local by = idset(r.rows)
    check(by[8801] and by[8804], "the two real flips are listed")
    check(not by[8802], "a 3 copper margin is left out"); eq(r.excluded.margin, 1)
    check(not by[8803], "one hopeful listing at 10,000x is left out"); eq(r.excluded.outlier, 1)
    local x = by[8801]
    eq(x.buy, 100); eq(x.sell, 297); eq(x.net, 282); eq(x.profit, 182); near(x.roi, 1.82); eq(x.units, 30); check(x.perDay == nil)
    local y = by[8804]
    eq(y.sell, 198); eq(y.profit, 88); check(y.perDay and y.dayProfit, "sell-through evidence gives a daily figure")
    eq(r.rows[1].id, 8804, "evidence-backed first, although its margin is smaller")
    eq(T.VendorFlips({ sort = "profit" }).rows[1].id, 8801)
    eq(T.VendorFlips({ sort = "roi" }).rows[1].id, 8801)
    local out = say("/dm flips"); check(has(out, "Vendor flips: 2 of 5"), out)
    local UI = ns.UI
    local mark = #H.chat
    UI.Show("flips"); H.advance(0.3)
    eq(UI.state.tab, "flips")
    UI.Show("vendor"); eq(UI.state.tab, "flips", "alias")
    check(not has(chatSince(mark), "Window error"), "flips page error: " .. chatSince(mark))
    UI.Hide()
    ns.db.vendor = savedVendor
    rawset(G, "AUCTIONATOR_VENDOR_PRICE_CACHE", savedCache)
    T.Invalidate()
  end)

  step("cancel: refusals by name, a confirm step, one call, and the row leaves My auctions", function()
    env.wipe()
    H.ah.cancels = {}
    H.ah.cancelRaise = nil
    H.ah_cancel_info(false)
    local money = H.player.money
    local realm = ns.Util.RealmKey()
    local savedLedger = ns.db.ledger[realm]
    local saveCan = G.C_AuctionHouse.HasFullOwnedAuctionResults
    local saveCancel = G.C_AuctionHouse.CancelAuction
    G.C_AuctionHouse.CancelAuction = nil
    local r = T.CancelCheck(7701)
    eq(r.ok, false); eq(r.reasonKey, "noapi"); reasons_ok(ns, r)
    eq(T.CancelNow(7701).reasonKey, "noapi"); eq(#H.ah.cancels, 0, "a missing API sends nothing")
    G.C_AuctionHouse.CancelAuction = saveCancel
    eq(T.CancelNow(7701).reasonKey, "ahclosed"); eq(#H.ah.cancels, 0)
    H.open_ah(); H.advance(0.5)
    local wasRunning = ns.Scan.IsRunning
    ns.Scan.IsRunning = function() return true end
    eq(T.CancelCheck(7701).reasonKey, "scanning")
    ns.Scan.IsRunning = wasRunning
    H.ah.throttleReady = false
    eq(T.CancelCheck(7701).reasonKey, "throttled")
    H.ah.throttleReady = true
    H.ah.owned = {}
    ns.db.tools.owned = { t = 0, list = {} }
    ns.db.ledger[realm] = nil
    G.C_AuctionHouse.HasFullOwnedAuctionResults = function() return false end
    T.Invalidate()
    r = T.CancelCheck(7701); eq(r.reasonKey, "noowned"); reasons_ok(ns, r)
    G.C_AuctionHouse.HasFullOwnedAuctionResults = saveCan
    ns.db.ledger[realm] = savedLedger
    env.build(250301, { listings = 10, levels = { { 900, 4 }, { 1000, 5 }, { 1100, 10 } } })
    env.build(250302, { listings = 10, levels = { { 1000, 5 }, { 1100, 10 } } })
    env.commit(0.5)
    own_auctions({ { id = 250301, q = 2, unit = 1000, aid = 7701 }, { id = 250302, q = 1, unit = 1000, aid = 7702 } })
    eq(T.CancelCheck(999999).reasonKey, "noauction")
    H.ah.owned[2].status = 1
    H.fire_owned(); H.advance(1)
    eq(T.CancelCheck(7702).reasonKey, "sold"); reasons_ok(ns, T.CancelCheck(7702))
    H.ah.owned[2].status = 0
    H.fire_owned(); H.advance(1)
    H.ah_cancel_info(true, 150)
    G.C_AuctionHouse.CanCancelAuction = function() return false end
    eq(T.CancelCheck(7701).reasonKey, "notloaded", "the house has not loaded it: say so, do not call it gone"); eq(#H.ah.cancels, 0)
    reasons_ok(ns, T.CancelCheck(7701))
    H.ah_cancel_info(false)
    r = T.CancelCheck(7701)
    check(r.ok and r.confirm, r.reason or "confirm sentence")
    check(has(r.confirm, "deposit") and has(r.confirm, "mail"), r.confirm)
    eq(#H.ah.cancels, 0, "a check sends nothing")
    r = T.CancelNow(7701)
    eq(r.ok, false); eq(r.reasonKey, "confirm"); reasons_ok(ns, r)
    check(has(r.reason, "deposit") and has(r.reason, "mail"), r.reason)
    eq(#H.ah.cancels, 0, "the first click does not cancel")
    H.ah_cancel_info(true, 150)
    r = T.CancelNow(7701)
    eq(r.reasonKey, "confirm")
    check(has(H.stripColor(r.reason), "1s 50c"), r.reason)
    check(has(r.reason, "deposit") and has(r.reason, "mail"), r.reason)
    eq(#H.ah.cancels, 0)
    H.player.money = 0
    r = T.CancelNow(7701, { confirmed = true }); eq(r.reasonKey, "nomoney"); reasons_ok(ns, r)
    eq(#H.ah.cancels, 0, "not enough gold sends nothing")
    H.player.money = money
    H.ah_cancel_info(false)
    H.ah.cancelRaise = "mock cancel"
    r = T.CancelNow(7702, { confirmed = true })
    eq(r.reasonKey, "cancelerror"); check(has(r.reason, "mock cancel"), r.reason); reasons_ok(ns, r)
    H.ah.cancelRaise = nil
    eq(#H.ah.cancels, 0); eq(#T.CancelLog(10), 0, "a refused cancel is not logged")
    -- the page: post opens the Post page; two clicks cancel, and the row goes
    local UI = ns.UI
    local function texts()
      local out = {}
      for _, w in ipairs(H.widgets) do
        if w.__.type == "FontString" and w:IsVisible() then
          local tx = w:GetText()
          if tx and tx ~= "" then out[#out + 1] = H.stripColor(tx) end
        end
      end
      return table.concat(out, "\n")
    end
    local function rowBtn(ref, aid)
      for _, w in ipairs(H.widgets) do
        if w.__.type == "Button" and w:IsVisible() and w.helpRef == ref then
          local p = w:GetParent()
          if p and p.item and p.item.auctionID == aid then return w end
        end
      end
    end
    local mark = #H.chat
    UI.Show("auctions"); H.advance(0.3)
    eq(UI.state.tab, "auctions")
    check(not has(chatSince(mark), "Window error"), "auctions page: " .. chatSince(mark))
    local post = rowBtn("undercut:repost", 7701)
    check(post and H.stripColor(post.label:GetText()) == "repost", "the repost button")
    -- something else is in the bags; the auctioned item is not. The page must land on the auctioned item.
    H.bag_contents[0] = { n = 4, { id = 250302, count = 1 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    post:Click(); H.advance(0.3)
    eq(UI.state.tab, "sell", "repost opens the Post page")
    eq(UI.TK.uiState("sell").sel, 250301, "on the item of that auction, not the first item in the bags")
    check(has(texts(), "None of this is in your bags"), "and says why it cannot be posted yet: " .. texts():sub(1, 600))
    local postBtn
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "sell:post" then postBtn = w end
    end
    check(postBtn and postBtn.disabled, "Post is off while none of it is held")
    local sent = #H.ah.posts
    postBtn:Click(); eq(#H.ah.posts, sent, "and posts nothing")
    -- the mail is collected: the same page switches on
    H.bag_contents[0] = { n = 4, { id = 250302, count = 1 }, { id = 250301, count = 2 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate(); H.advance(0.5)
    eq(UI.TK.uiState("sell").sel, 250301, "still on that item once it is in the bags")
    check(not has(texts(), "None of this is in your bags"), "the notice is gone")
    check(postBtn and not postBtn.disabled, "Post is on")
    H.bag_contents[0] = nil
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    check(not has(chatSince(mark), "Window error"), "post page from the row: " .. chatSince(mark))
    UI.Show("auctions"); H.advance(0.3)
    local x = rowBtn("undercut:cancel", 7701)
    check(x and H.stripColor(x.label:GetText()) == "x", "the cancel button starts as x")
    x:Click(); H.advance(0.2)
    eq(#H.ah.cancels, 0, "the first row click arms it")
    check(has(texts(), "deposit") and has(texts(), "mail"), "the footer states the cost: " .. texts():sub(1, 400))
    x = rowBtn("undercut:cancel", 7701)
    check(x and H.stripColor(x.label:GetText()) == "yes", "the second click is armed")
    x:Click(); H.advance(1)
    eq(#H.ah.cancels, 1, "one click, one cancel"); eq(H.ah.cancels[1].auctionID, 7701)
    check(rowBtn("undercut:cancel", 7701) == nil, "the cancelled row has left the list")
    check(not has(chatSince(mark), "Window error"), "after cancel: " .. chatSince(mark))
    r = T.CancelNow(7701, { confirmed = true })
    eq(r.reasonKey, "noauction"); eq(#H.ah.cancels, 1, "a second cancel is refused")
    local logT = T.CancelLog(5)
    eq(#logT, 1); eq(logT[1].a, 7701); eq(logT[1].i, 250301); eq(logT[1].q, 2)
    local u = T.Undercuts()
    check(u.ok, u.reason)
    for _, row in ipairs(u.all or {}) do check(row.auctionID ~= 7701, "undercuts no longer lists it") end
    UI.Hide()
    local st = UI.TK.uiState("auctions")
    st.cancelArm, st.cancelNote = nil, nil
    H.player.money = money
    H.ah_cancel_info(false)
    H.ah.cancelRaise = nil
    H.close_ah()
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("owned auctions: asked for on open, post and cancel; a cancel needs the live list; a part-sold auction still cancels", function()
    env.wipe()
    H.ah.cancels = {}
    H.ah.cancelRaise = nil
    H.ah_cancel_info(false)
    H.close_ah(); H.advance(6)
    local AHG = G.C_AuctionHouse
    local q0 = H.ah.ownedQueries
    eq(T.I.RequestOwned(), false, "nothing is asked with the auction house closed"); eq(T.RefreshOwned(0), false)
    H.advance(2); eq(H.ah.ownedQueries, q0)
    H.ah.owned = {}
    H.open_ah(); H.advance(2)
    eq(H.ah.ownedQueries, q0 + 1, "opening the auction house asks for your auctions, once")
    -- a post is followed by a request, and several posts in a row do not flood the house
    H.advance(6)
    local q1 = H.ah.ownedQueries
    H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 1); H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 2); H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 3)
    H.advance(2)
    eq(H.ah.ownedQueries, q1 + 1, "three posts, one request so far")
    H.advance(6)
    check(H.ah.ownedQueries <= q1 + 2, "and at most one more behind it")
    -- never during a scan, never while throttled: it waits
    H.advance(6)
    local q2 = H.ah.ownedQueries
    H.ah.throttleReady = false
    eq(T.I.RequestOwned(), true); H.advance(3)
    eq(H.ah.ownedQueries, q2, "held back while the house is throttled")
    H.ah.throttleReady = true
    H.advance(3)
    eq(H.ah.ownedQueries, q2 + 1, "sent when it is ready again")
    -- the unit price: an ACTIVE row carries the price of one unit, a SOLD row the whole payment, and a part-sold
    -- auction is listed under one auctionID for both
    env.build(250401, { listings = 10, levels = { { 8, 40 }, { 10, 50 }, { 12, 100 } } })
    env.commit(0.5)
    H.ah.owned = {
      { itemKey = { itemID = 250401 }, quantity = 6, buyoutAmount = 60, status = 1, auctionID = 7801, timeLeftSeconds = 900 },
      { itemKey = { itemID = 250401 }, quantity = 27, buyoutAmount = 10, status = 0, auctionID = 7801, timeLeftSeconds = 40000 },
    }
    H.fire_owned(); H.advance(1)
    local u = T.Undercuts(); check(u.ok, u.reason)
    local mine, soldRow
    for _, row in ipairs(u.all) do
      if row.auctionID == 7801 and row.state == "sold" then soldRow = row elseif row.auctionID == 7801 then mine = row end
    end
    check(mine and soldRow, "both parts are listed")
    eq(mine.unit, 10, "27 units at 10c each, not 10c for the lot"); eq(mine.quantity, 27)
    eq(mine.state, "undercut"); eq(mine.cheapest, 8)
    eq(soldRow.unit, 10, "the sold part: 60c for 6 is 10c each")
    local r = T.CancelCheck(7801)
    check(r.ok, "the part still listed can be cancelled: " .. tostring(r.reason)); eq(r.quantity, 27)
    -- a list that is only remembered (the house has not handed it over in this visit) is not cancelled from
    local saveNum, saveFull = AHG.GetNumOwnedAuctions, AHG.HasFullOwnedAuctionResults
    AHG.GetNumOwnedAuctions = function() return 0 end
    AHG.HasFullOwnedAuctionResults = function() return false end
    H.advance(6)
    local q3 = H.ah.ownedQueries
    r = T.CancelNow(7801, { confirmed = true })
    eq(r.ok, false); eq(r.reasonKey, "notloaded"); reasons_ok(ns, r)
    eq(#H.ah.cancels, 0, "nothing is sent for an auction the house has not loaded")
    H.advance(1)
    eq(H.ah.ownedQueries, q3 + 1, "and the list is asked for")
    AHG.GetNumOwnedAuctions, AHG.HasFullOwnedAuctionResults = saveNum, saveFull
    H.advance(6)
    local q4 = H.ah.ownedQueries
    r = T.CancelNow(7801, { confirmed = true })
    check(r.ok and r.cancelled, "live list: the cancel goes out: " .. tostring(r.reason))
    eq(#H.ah.cancels, 1); eq(H.ah.cancels[1].auctionID, 7801)
    -- hidden at once, before the house has said anything
    T.Invalidate()
    u = T.Undercuts()
    for _, row in ipairs(u.all or {}) do check(not (row.auctionID == 7801 and row.state ~= "sold"), "the cancelled part has left the list") end
    eq(T.CancelNow(7801, { confirmed = true }).ok, false, "a second click cannot cancel it again"); eq(#H.ah.cancels, 1)
    H.advance(3)
    check(H.ah.ownedQueries > q4, "the cancel is followed by a fresh request")
    -- the My auctions page asks by itself when its list is old
    H.ah.owned = {}
    H.fire_owned(); H.advance(1)
    ns.db.tools.owned.t = time() - 600
    H.advance(6)
    local q5 = H.ah.ownedQueries
    local UI = ns.UI
    local mark = #H.chat
    UI.Show("auctions"); H.advance(2)
    check(H.ah.ownedQueries > q5, "showing My auctions with an old list asks for a new one")
    local q6 = H.ah.ownedQueries
    UI.Refresh(true); H.advance(2); UI.Refresh(true); H.advance(2)
    eq(H.ah.ownedQueries, q6, "a fresh list is not asked for again on every repaint")
    check(not has(chatSince(mark), "Window error"), "auctions page: " .. chatSince(mark))
    UI.Hide()
    H.close_ah()
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("crafting flips: a vendor pays more than the materials cost, and the count of paying crafts follows the book", function()
    env.wipe()
    H.ah.owned = {}; ns.db.tools.owned = { t = 0, list = {} }
    local recipes = {
      [2509201] = { out = 250601, outQty = 1, known = true, professionName = "Testcraft", reagents = { { id = 250611, qty = 2 } } },
      [2509202] = { out = 250602, outQty = 2, known = false, professionName = "Testcraft", reagents = { { id = 250612, qty = 1 } } },
      [2509203] = { out = 250603, outQty = 1, reagents = { { id = 250611, qty = 1 } } },
      [2509204] = { out = 250604, outQty = 1, reagents = { { id = 250612, qty = 1 } } },
      [2509205] = { out = 250605, outQty = 1, reagents = { { id = 250613, qty = 5 } } },
      [2509206] = { out = 250606, outQty = 1, reagents = { { id = 250614, qty = 1 } } },
      [2509207] = { out = 250607, outQty = 1, professionName = "Othercraft", reagents = { { id = 250615, qty = 1 } } },
      [2509208] = { out = 250608, outQty = 1, reagents = { { id = 250616, qty = 1 } } },
    }
    local prov = { Version = "cflip",
      Recipes = function() local ids = {} for id in pairs(recipes) do ids[#ids + 1] = id end return ids end,
      Get = function(id) return recipes[id] end }
    check(T.RegisterRecipeProvider("cflip", prov, 5))
    local function sells(id, price) H.item_cache[id] = true; H.item_sell[id] = price end
    sells(250601, 100); sells(250602, 50); sells(250603, 10); sells(250605, 500); sells(250606, 100); sells(250607, 100); sells(250608, 100)
    H.item_cache[250604] = nil; H.item_sell[250604] = nil                    -- its vendor price has not arrived
    ns.db.vendor[250612] = 30                                               -- a merchant sells this one
    ns.db.vendor[250616] = 40
    env.build(250611, { listings = 10, levels = { { 20, 10 }, { 30, 10 }, { 60, 10 }, { 70, 100 } } })
    env.build(250613, { listings = 2, levels = { { 10, 3 } } })
    env.build(250615, { listings = 2, levels = { { 50, 4 } } })
    env.build(250616, { listings = 5, levels = { { 20, 3 }, { 90, 50 } } })
    env.build(250601, { listings = 10, levels = { { 300, 5 }, { 310, 5 } } })  -- the auction house would pay more for it
    env.commit(0.5)
    local r = T.CraftFlips()
    check(r.ok, r.reason)
    local by = {}
    for _, row in ipairs(r.rows) do by[row.id] = row end
    local a = by[2509201]
    check(a, "the plain flip is listed")
    eq(a.cost, 40); eq(a.value, 100); eq(a.profit, 60); near(a.roi, 1.5)
    eq(a.crafts, 10, "5 crafts at 20c a unit, 5 at 30c; at 60c a unit a craft costs 120c against 100c"); check(not a.more and not a.unlimited)
    eq(a.spend, 500); eq(a.total, 500)
    eq(a.mats[1].need, 20); eq(a.mats[1].ah, 20); eq(a.mats[1].ahMax, 30, "the highest price worth paying"); eq(a.mats[1].vendor, 0)
    check(a.ahBetter, "flagged: the auction house nets more than the vendor"); eq(a.known, true)
    local b = by[2509202]
    check(b, "merchant-only materials")
    eq(b.cost, 30); eq(b.value, 100, "2 made, 50c each"); eq(b.profit, 70)
    check(b.unlimited and b.more, "a merchant never runs out"); eq(b.crafts, T.K.CFLIP_MAX_CRAFTS)
    eq(b.mats[1].ah, 0); eq(b.mats[1].vendorPrice, 30)
    check(not by[2509203], "materials above the vendor's price: not listed")
    check(not by[2509204], "no vendor price yet: not listed"); check(r.loading >= 1, "and counted as loading")
    check(not by[2509206], "a material without any price: not listed"); check(r.incomplete >= 1)
    local e = by[2509205]
    check(e and e.approx and e.crafts == nil and e.total == nil, "too few exact listings for one craft: listed, marked, not counted")
    check(e.mats[1].ah == 3 and e.mats[1].estimated == 2, "3 exact units, 2 estimated")
    local g = by[2509207]
    check(g, "a short book"); eq(g.crafts, 4); check(g.more and not g.unlimited, "the count stopped at the end of the listings, not at the price")
    eq(g.total, 200)
    local h = by[2509208]
    check(h and h.unlimited, "cheap listings first, then the merchant for ever")
    eq(h.cost, 20); eq(h.mats[1].ah, 3); eq(h.mats[1].ahMax, 20, "the 90c listings are never bought: the merchant is cheaper")
    eq(h.mats[1].vendor, T.K.CFLIP_MAX_CRAFTS - 3)
    -- order: total first (the unlimited ones lead), then the others
    check(r.rows[1].unlimited, "by total profit the unlimited recipes lead")
    local pr = T.CraftFlips({ sort = "profit" })
    check(pr.rows[1].profit >= pr.rows[2].profit, "by profit a craft")
    local ro = T.CraftFlips({ sort = "roi" })
    check(ro.rows[1].roi >= ro.rows[2].roi, "by return")
    local kn = T.CraftFlips({ known = true })
    eq(#kn.rows, 1); eq(kn.rows[1].id, 2509201, "known only")
    local pf = T.CraftFlips({ profession = "othercraft" })
    eq(#pf.rows, 1); eq(pf.rows[1].id, 2509207, "by profession name")
    -- the vendor price arrives: the recipe appears without a new scan
    sells(250604, 90)
    r = T.CraftFlips()
    by = {}
    for _, row in ipairs(r.rows) do by[row.id] = row end
    check(by[2509204] and by[2509204].profit == 60, "listed once its vendor price is known")
    local out = say("/dm craftflip"); check(has(out, "Crafting flips:"), out)
    out = say("/dm craftflip known"); check(has(out, "[known]"), out)
    -- the page
    local UI = ns.UI
    local function texts()
      local t = {}
      for _, w in ipairs(H.widgets) do
        if w.__.type == "FontString" and w:IsVisible() then
          local tx = w:GetText()
          if tx and tx ~= "" then t[#t + 1] = H.stripColor(tx) end
        end
      end
      return table.concat(t, "\n")
    end
    local function btn(ref)
      for _, w in ipairs(H.widgets) do
        if w.__.type == "Button" and w:IsVisible() and w.helpRef == ref then return w end
      end
    end
    local mark = #H.chat
    local st = UI.TK.uiState("flips")
    st.view, st.csel, st.cknown, st.cprof, st.csort = nil, nil, nil, nil, nil
    UI.Show("flips"); H.advance(0.3)
    eq(UI.state.tab, "flips")
    check(btn("flips:sort_day") and not btn("flips:csort_total"), "the vendor view shows its own sort buttons")
    local toCraft = btn("flips:view_craft")
    check(toCraft, "the Craft to vendor button")
    toCraft:Click(); H.advance(0.3)
    eq(st.view, "craft")
    check(btn("flips:csort_total") and btn("flips:cknown") and btn("flips:cprof") and not btn("flips:sort_day"), "the craft view shows its own controls")
    local tx = texts()
    check(has(tx, "MATERIALS") and has(tx, "VENDOR PAYS") and has(tx, "CRAFTS"), "craft columns: " .. tx:sub(1, 300))
    check(has(tx, "no limit"), "an unlimited recipe says so")
    check(has(tx, "from a vendor at"), "the first row's shopping line names the merchant: " .. tx:sub(-700))
    st.csel = 2509201
    UI.Refresh(true); H.advance(0.3)
    tx = texts()
    check(has(tx, "Buy for 10 crafts"), "the shopping line counts the crafts: " .. tx:sub(-700))
    check(has(tx, "20 at auction up to 30c"), "and gives the units and the highest price to pay: " .. tx:sub(-700))
    check(has(tx, "The auction house would net more"), "and says when the auction house is the better outlet")
    btn("flips:cknown"):Click(); H.advance(0.3)
    tx = texts()
    check(has(tx, "1 recipe pay"), "known only narrows the page: " .. tx:sub(1, 300))
    btn("flips:cknown"):Click(); H.advance(0.3)
    btn("flips:view_vendor"):Click(); H.advance(0.3)
    eq(st.view, "vendor"); check(btn("flips:sort_day") and not btn("flips:cknown"), "back on the vendor view")
    UI.ShowCraftFlips(); H.advance(0.3)
    eq(st.view, "craft")
    check(not has(chatSince(mark), "Window error"), "flips page: " .. chatSince(mark))
    UI.Hide()
    st.view, st.csel = nil, nil
    ns.db.vendor[250612], ns.db.vendor[250616] = nil, nil
    T.UnregisterRecipeProvider("cflip")
    T.Invalidate()
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("craft floor: exact materials raise the smart price, an estimate does not, a deep loss is only named", function()
    env.wipe()
    H.ah.owned = {}; ns.db.tools.owned = { t = 0, list = {} }
    local prov = { Version = "craftfloor",
      Recipes = function() return { 2509101, 2509102, 2509103, 2509104, 2509105, 2509106 } end,
      Get = function(id)
        local t = {
          [2509101] = { out = 250201, outQty = 1, reagents = { { id = 250211, qty = 1 } } },
          [2509102] = { out = 250202, outQty = 1, reagents = { { id = 250212, qty = 10 } } },
          [2509103] = { out = 250203, outQty = 1, reagents = { { id = 250213, qty = 1 } } },
          [2509104] = { out = 250203, outQty = 2, reagents = { { id = 250214, qty = 1 } } },
          [2509105] = { out = 250204, outQty = 1, reagents = { { id = 250215, qty = 1 } } },
          [2509106] = { out = 250205, outQty = 1, reagents = { { id = 250216, qty = 1 } } },
        }
        return t[id]
      end }
    check(T.RegisterRecipeProvider("craftfloor", prov, 5))
    ns.db.vendor[250211] = 950
    ns.db.vendor[250213] = 300
    ns.db.vendor[250214] = 400
    ns.db.vendor[250215] = 500
    ns.db.vendor[250216] = 1045
    env.build(250212, { levels = { { 100, 2 } } })
    env.build(250201, { listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(250202, { listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(250203, { listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(250204, { listings = 10, levels = { { 400, 5 }, { 410, 5 }, { 420, 20 } } })
    env.build(250205, { hist = { { 4, 1200, 30 }, { 3, 1150, 30 }, { 2, 1100, 30 }, { 1, 1050, 30 } }, listings = 10, vendor = 925,
      levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.commit(0.5)
    local up = T.SmartPrice(250201, { count = 1 })
    check(up.ok, up.reason)
    local be = math.floor(950 / 0.95) + 1
    eq(up.craftCost, 950); eq(up.price, be, "raised to the materials break-even")
    local f = factor(up, "craft")
    check(f, "the craft factor is named")
    check(has(H.stripColor(f.text), "9s 50c"), f.text)
    check(math.floor(up.price * 0.95) >= 950, "the raised price covers the materials after the cut")
    local ap = T.SmartPrice(250202, { count = 1 })
    eq(ap.price, 990, "an approximated material cost is not a floor"); eq(ap.craftCost, nil)
    check(factor(ap, "craft") == nil and ap.craftNote == nil, "no craft advice from an estimate")
    local cc = T.CraftCost(250202)
    check(cc.ok and cc.approx and cc.cost, "the cost is still reported, and marked approximate")
    local two = T.SmartPrice(250203, { count = 1 })
    eq(two.craftCost, 200, "400 copper for 2 units is 200 each, cheaper than the 300-copper recipe")
    eq(two.price, 990, "already above that break-even"); check(factor(two, "craft") == nil)
    eq(T.CraftCost(250203).recipe, 2509104)
    local loss = T.SmartPrice(250204, { count = 1 })
    check(loss.ok, loss.reason)
    eq(loss.craftCost, 500); eq(loss.price, 396, "not raised: break-even is over market + 25%")
    check(factor(loss, "craft") == nil, "no craft factor when the price is not raised")
    eq(loss.craftLoss, 500 - math.floor(loss.price * 0.95))
    check(has(loss.craftNote, "materials") and has(loss.craftNote, "farmed"), loss.craftNote)
    check(has(table.concat(T.SmartLines(loss), "\n"), "farmed"), "the slash lines include it")
    local both = T.SmartPrice(250205, { count = 1 })
    eq(both.price, math.floor(1045 / 0.95) + 1, "the craft floor lifts the vendor floor further")
    local seenFloor = false
    for _, fac in ipairs(both.factors) do
      if fac.key == "floor" then seenFloor = true end
      if fac.key == "craft" then check(seenFloor, "the vendor floor is applied before the craft floor") end
    end
    check(factor(both, "floor") and factor(both, "craft"), "both floors are named")
    H.bag_contents[0] = { n = 1, { id = 250204, count = 1 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    local UI = ns.UI
    local mark = #H.chat
    UI.ShowSell(250204); H.advance(0.3)
    check(not has(chatSince(mark), "Window error"), "post page: " .. chatSince(mark))
    local blob = {}
    for _, w in ipairs(H.widgets) do
      if w.__.type == "FontString" and w:IsVisible() then
        local tx = w:GetText()
        if tx and tx ~= "" then blob[#blob + 1] = H.stripColor(tx) end
      end
    end
    check(has(table.concat(blob, "\n"), "farmed"), "the Post page shows the materials note")
    UI.Hide()
    H.bag_contents[0] = nil
    H.fire_event("BAG_UPDATE_DELAYED")
    ns.db.vendor[250211], ns.db.vendor[250213], ns.db.vendor[250214], ns.db.vendor[250215], ns.db.vendor[250216] = nil, nil, nil, nil, nil
    T.UnregisterRecipeProvider("craftfloor")
    T.Invalidate()
    eq(T.CraftCost(250201).cost, nil, "the provider is gone")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("weekday pattern: 35 days, and four planted weeks grade good", function()
    env.wipe()
    env.today = ns.Data.ScanDay()
    eq(ns.Store.HISTORY_DAYS, 35)
    eq(T.K.SEASON_WINDOW_DAYS, 35)
    local wd = T.I.WeekdayOf
    local today = env.today
    local star = wd(today + 1)
    for k = 1, 24 do
      local hist = {}
      for ago = 28, 1, -1 do
        hist[#hist + 1] = { ago, (wd(today - ago) == star) and 1100 or 1000, 30 }
      end
      env.build(8600 + k, { hist = hist, listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    end
    env.commit(0.5)
    local s = T.Season()
    check(s.ok, s.note or s.reason)
    eq(s.weeks, 4, "five blocks, four of them full"); eq(s.grade, "good")
    eq(#ns.Data.History(8601), 14, "the window still draws 14 days")
    ns.Store.SetPrice(env.items, "250501", 100, 1, today - 40, nil, nil)
    ns.Store.SetPrice(env.items, "250501", 110, 1, today - 10, nil, nil)
    ns.Store.Prune(today)
    local e = env.items["250501"]
    check(e and e.h[today - 40] == nil, "a day older than 35 is pruned")
    eq(e.h[today - 10], 110, "a day inside 35 days is kept")
  end)

  step("deposit: the advisor uses the longest auction, and the smart row uses the one it suggests", function()
    H.ah_deposits(true)
    env.wipe()
    local flat = { { 1, 1000, 24 }, { 2, 1000, 24 }, { 3, 1000, 24 } }
    env.build(250401, { listings = 10, levels = { { 1000, 5 }, { 1010, 5 }, { 1020, 20 } } })
    env.build(250402, { hist = flat, listings = 10, sr = sr(20, 10, 5), levels = { { 1000, 2 }, { 1050, 2 }, { 1100, 20 } } })
    env.commit(0.5)
    local slow = T.SmartPrice(250401, { count = 2 })
    check(slow.ok, slow.reason)
    eq(slow.duration, 3, "no estimate: the longest auction")
    eq(slow.option.deposit, 10 * 3 * 2); eq(slow.option.depositExact, true)
    local fast = T.SmartPrice(250402, { count = 1 })
    eq(fast.duration, 1); eq(fast.durationHours, 2)
    eq(fast.option.deposit, 10 * 1 * 1, "the smart row's deposit is for the 2h auction it suggests")
    local post = T.Post(250402, { count = 1 })
    check(post.ok, post.reason)
    eq(post.options[1].deposit, 10 * 3 * 1, "the plain options keep the longest auction's deposit")
    H.ah_deposits(false)
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("2.5.5 posting: an item posts one per click (never a multisell); a sell in flight holds every other request; stall, Release, close", function()
    env.wipe()
    H.ah_deposits(true)
    H.ah.posts = {}; H.ah.commodity = {}
    H.ah.postPending = false
    H.ah.throttleReady = true
    H.ah.multisell = true
    H.ah.multisellStallAt = nil
    H.ah.busyRequests, H.ah.cancelSells = 0, 0
    env.build(8702, { listings = 10, levels = { { 5000, 5 }, { 5100, 5 }, { 5200, 20 } } })
    env.commit(0.5)
    H.bag_contents[0] = { n = 6, { id = 8702, count = 1 }, { id = 8702, count = 1 }, { id = 8702, count = 1 }, { id = 8702, count = 1 },
      { id = 8702, count = 1 }, { id = 8702, count = 1 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    H.open_ah(); H.advance(1)
    local info = T.PostInfo(8702)
    eq(info.inBags, 6); eq(info.available, 1, "an item posts one per click"); eq(info.onePerPost, true)
    -- an item the game does not know yet (status 0) is not posted at all
    local saveStatus = G.C_AuctionHouse.GetItemCommodityStatus
    G.C_AuctionHouse.GetItemCommodityStatus = function() return 0 end
    local nr = T.PostNow(8702, { price = 5000, qty = 1, duration = 3, confirmed = true })
    eq(nr.reasonKey, "notready"); reasons_ok(ns, nr); eq(#H.ah.posts, 0); eq(T.SellState(), nil)
    G.C_AuctionHouse.GetItemCommodityStatus = saveStatus
    -- quantity 5 is refused by name: it would be a multisell
    local r = T.PostNow(8702, { price = 5000, qty = 5, duration = 3, confirmed = true })
    eq(r.reasonKey, "badqty"); check(has(r.reason, "one per click"), r.reason); eq(#H.ah.posts, 0, "no multisell sent")
    -- one unit: in flight until it is created, nothing else sent meanwhile
    local owned0 = H.ah.ownedQueries or 0
    r = T.PostNow(8702, { price = 5000, qty = 1, duration = 3, confirmed = true })
    check(r.ok and r.posted, r.reason); eq(r.multisell, false)
    check(T.SellState() ~= nil, "a sell is in flight")
    eq(T.PostCheck(8702, { price = 5000, qty = 1, duration = 3 }).reasonKey, "posting", "no second post while it runs")
    eq(T.CancelCheck(1, { confirmed = true }).reasonKey, "posting")
    local okScan, why = ns.Scan.Start(true)
    eq(okScan, false); eq(why, "posting", "no scan while it runs")
    H.advance(1)
    eq(#H.ah.posts, 1); eq(T.SellState(), nil, "the sell ended with its auction")
    H.advance(4)
    check((H.ah.ownedQueries or 0) > owned0, "your auctions are asked for once it has finished")
    eq(T.PostInfo(8702).inBags, 5)
    check(T.PostCheck(8702, { price = 5000, qty = 1, duration = 3 }).ok, "the next click can post the next one")
    -- a multisell another addon starts holds our requests back; when it stalls the Post button reads Release
    local q0 = H.ah.ownedQueries or 0
    H.fire_event("AUCTION_MULTISELL_START", 3)
    check(T.SellState() ~= nil, "an external multisell is tracked")
    ns.Tools.I.RequestOwned(); H.advance(2)
    eq(H.ah.ownedQueries or 0, q0, "no owned request during another addon's multisell")
    H.advance(8)
    local st = T.SellState(); check(st and st.stalled, "stalled after 8 quiet seconds")
    eq(H.ah.cancelSells, 0, "never cancelled by a timer")
    local UI = ns.UI
    UI.ShowSell(8702); H.advance(0.3)
    local release
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "sell:post" and w.label then release = w end
    end
    check(release ~= nil, "post button")
    eq(release.label:GetText(), "Release"); eq(release.disabled, false, "Release is clickable")
    release:Click()
    eq(H.ah.cancelSells, 1, "Release calls CancelSell"); eq(T.SellState(), nil)
    H.advance(4)
    check((H.ah.ownedQueries or 0) > q0, "asked once it ended")
    -- closing the house with one in flight calls CancelSell
    H.fire_event("AUCTION_MULTISELL_START", 2)
    H.close_ah(); H.advance(0.2)
    eq(T.SellState(), nil)
    -- an external multisell is the other addon's to cancel
    eq(H.ah.cancelSells, 1)
    H.open_ah(); H.advance(1)
    r = T.PostNow(8702, { price = 5000, qty = 1, duration = 3, confirmed = true })
    check(r.ok, r.reason)
    H.ah.throttleReady = false   -- keep it in flight: nothing created yet
    local saveTake = H.ah.posts
    H.close_ah(); H.advance(0.2)
    eq(T.SellState(), nil)
    H.ah.throttleReady = true
    local tr = ns.db.postTrace
    check(type(tr) == "table" and #tr > 5, "the post trace is kept")
    local seen = {}
    for _, x in ipairs(tr) do seen[x.e] = true end
    check(seen["post refused"] and seen["ah open"] and seen["ah closed"] and seen["cancelsell call"], "trace covers refusals, open/close, CancelSell")
    eq(H.ah.busyRequests, 0, "nothing was sent into a busy house")
    H.ah.multisell = false
    H.ah_deposits(false); H.ah.commodity = {}
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.6.0 buying
  -- A strict mock of the buy calls, shaped after Auctionator 346's use of them on this client: a confirm needs a
  -- quote for the same item and quantity, a second purchase cannot start while one is held, and every request
  -- sent while a purchase is held is counted.
  step("2.6.0 buying: live search first, quote then confirm, one auction per click, caps, release, gates, packs", function()
    env.wipe()
    local AH = G.C_AuctionHouse
    local saved = {}
    for _, k in ipairs({ "MakeItemKey", "SendSearchQuery", "GetNumCommoditySearchResults", "GetCommoditySearchResultInfo", "HasFullCommoditySearchResults",
      "GetNumItemSearchResults", "GetItemSearchResultInfo", "HasFullItemSearchResults", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase",
      "CancelCommoditiesPurchase", "PlaceBid", "RequestMoreCommoditySearchResults" }) do saved[k] = AH[k] end
    local m = { search = 0, start = 0, confirm = 0, cancel = 0, bids = {}, busy = 0 }
    local book = {}       -- itemID -> { kind, rows = { { unit (or buyout), qty, mine } } }
    local purchase = nil  -- the commodity purchase the "server" holds
    AH.MakeItemKey = function(id) return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end
    AH.SendSearchQuery = function(key, sorts, sep)
      m.search = m.search + 1
      if purchase then m.busy = m.busy + 1 end
      check(type(sorts) == "table" and sep == false, "search arguments")
      local b = book[key.itemID]
      C_Timer.After(1, function()
        if b then b.delivered = true end
        if b and b.kind == "item" then H.fire_event("ITEM_SEARCH_RESULTS_UPDATED", key) else H.fire_event("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID) end
      end)
    end
    AH.GetNumCommoditySearchResults = function(id) local b = book[id]; return (b and b.kind == "commodity" and b.delivered) and #b.rows or 0 end
    AH.GetCommoditySearchResultInfo = function(id, i)
      local r = book[id].rows[i]
      return { unitPrice = r[1], quantity = r[2], auctionID = 500 + i, containsOwnerItem = r[3] or false, owners = {}, totalNumberOfOwners = 1 }
    end
    AH.HasFullCommoditySearchResults = function() return true end
    AH.GetNumItemSearchResults = function(key) local b = book[key.itemID]; return (b and b.kind == "item" and b.delivered) and #b.rows or 0 end
    AH.GetItemSearchResultInfo = function(key, i)
      local r = book[key.itemID].rows[i]
      return { buyoutAmount = r[1], quantity = r[2], auctionID = key.itemID * 10 + i, containsOwnerItem = r[3] or false, itemKey = key, owners = {},
               itemLink = r[4] }
    end
    AH.HasFullItemSearchResults = function() return true end
    local function take(id, qty)   -- the server sells the cheapest units of other sellers first
      local left, total = qty, 0
      for _, r in ipairs(book[id].rows) do
        if left == 0 then break end
        if not r[3] then local t = math.min(left, r[2]); total, left = total + t * r[1], left - t end
      end
      return left == 0 and total or nil
    end
    AH.StartCommoditiesPurchase = function(id, qty)
      m.start = m.start + 1
      if purchase then error("StartCommoditiesPurchase while another purchase is held", 2) end
      purchase = { id = id, qty = qty }
      C_Timer.After(0.5, function()
        if not purchase then return end
        if m.jump then for _, r in ipairs(book[id].rows) do if not r[3] then r[1] = r[1] * 3 end end end
        local total = take(id, qty)
        if not total then H.fire_event("COMMODITY_PRICE_UNAVAILABLE")
        else purchase.total = total; H.fire_event("COMMODITY_PRICE_UPDATED", math.ceil(total / qty), total) end
      end)
    end
    AH.ConfirmCommoditiesPurchase = function(id, qty)
      m.confirm = m.confirm + 1
      if not (purchase and purchase.total and purchase.id == id and purchase.qty == qty) then error("ConfirmCommoditiesPurchase without a matching quote", 2) end
      local p = purchase
      purchase = nil
      C_Timer.After(0.5, function()
        local left = p.qty
        for _, r in ipairs(book[p.id].rows) do
          if not r[3] and left > 0 then local t = math.min(left, r[2]); r[2], left = r[2] - t, left - t end
        end
        for k = #book[p.id].rows, 1, -1 do if book[p.id].rows[k][2] <= 0 then table.remove(book[p.id].rows, k) end end
        H.player.money = H.player.money - p.total
        H.fire_event("PLAYER_MONEY")
        H.fire_event("COMMODITY_PURCHASE_SUCCEEDED")
      end)
    end
    AH.CancelCommoditiesPurchase = function() m.cancel = m.cancel + 1; purchase = nil end
    AH.PlaceBid = function(auctionID, amount)
      m.bids[#m.bids + 1] = { a = auctionID, amt = amount }
      if m.bidSilent then return end
      C_Timer.After(0.5, function()
        if m.bidFail then H.fire_event("UI_ERROR_MESSAGE", 0, "That item is no longer available") return end
        H.player.money = H.player.money - amount
        H.fire_event("PLAYER_MONEY")
      end)
    end
    AH.RequestMoreCommoditySearchResults = nil
    H.ah.throttleReady = true
    H.player.money = 10000000
    H.close_ah(); H.advance(0.5)
    local I = T.I
    T.BuyPanelShown(true)   -- the automatic look-up runs only while the panel is on screen

    -- a commodity: 10 @100, 10 of our own @110 (never bought), 15 @115, 50 @130; cap 120, want 30
    book[8801] = { kind = "commodity", rows = { { 100, 10 }, { 110, 10, true }, { 115, 15 }, { 130, 50 } } }
    local r = T.BuyStart({ title = "test", lines = { { id = 8801, qty = 30, max = 120 } } })
    check(r.ok, r.reason)
    H.advance(1)
    eq(T.BuyCheck().reasonKey, "ahclosed"); reasons_ok(ns, T.BuyCheck()); eq(m.search, 0, "nothing sent with the house closed")
    H.open_ah(); H.advance(1.5)
    eq(m.search, 1, "the panel looks the line up by itself once the house is open")
    eq(T.BuyCheck().action, "wait")
    H.advance(1.5)
    local c = T.BuyCheck()
    eq(c.action, "buy"); eq(c.qty, 25, "only units at or under the cap, never our own"); eq(c.cost, 100 * 10 + 115 * 15)
    eq(m.start, 0, "looking is not buying")
    r = T.BuyStep()
    check(r.ok and r.sent, r.reason); eq(m.start, 1)
    check(I.BuyBusy(), "a purchase in progress")
    eq(T.SellersLookup(7301).reasonKey, "buying", "no seller lookup meanwhile")
    eq(T.CancelCheck(1, { confirmed = true }).reasonKey, "buying", "no cancel meanwhile")
    local okScan, why = ns.Scan.Start(true); eq(okScan, false); eq(why, "buying", "no scan meanwhile")
    eq(T.BuyStep().reasonKey, "buying", "a second click does not start a second purchase"); eq(m.start, 1)
    H.advance(1)
    c = T.BuyCheck()
    eq(c.action, "confirm"); eq(c.cost, 2725); eq(m.confirm, 0, "a quote is never confirmed by itself")
    H.advance(5); eq(m.confirm, 0)
    local money0 = H.player.money
    r = T.BuyStep(); check(r.ok and r.sent, r.reason); eq(m.confirm, 1)
    H.advance(1)
    eq(H.player.money, money0 - 2725)
    local s = T.BuyState()
    eq(s.lines[1].bought, 25); eq(s.lines[1].need, 5); eq(s.spent, 2725); eq(s.quote, nil, "nothing held after the purchase")
    local log = T.BuyLog(5)
    check(#log == 1 and log[1].q == 25 and log[1].c == 2725 and log[1].i == 8801, "the purchase is logged")
    H.advance(2.5)
    eq(m.search, 2, "searched again after buying")
    c = T.BuyCheck()
    eq(c.action, "search"); check(has(c.sentence, "cheapest is"), c.sentence or "")
    H.advance(10); eq(m.search, 2, "an empty answer is not asked again and again")
    eq(m.busy, 0, "nothing was searched while a purchase was held")

    -- the cap holds even when the house quotes more than the search showed
    T.BuySetLine(1, nil, 200)
    c = T.BuyCheck(); eq(c.action, "buy"); eq(c.qty, 5); eq(c.cost, 650)
    m.jump = true
    T.BuyStep(); H.advance(1)
    m.jump = false
    eq(T.BuyCheck().action ~= "confirm", true, "a quote over the cap is never offered")
    eq(m.cancel, 1, "and is let go"); eq(m.confirm, 1)
    check(has(T.BuyState().lines[1].note or "", "over your cap"), T.BuyState().lines[1].note or "")
    H.advance(3)
    check(has(T.BuyState().lines[1].note or "", "over your cap"), "the note outlives the automatic search that follows")
    -- a quote under the cap but above what the search showed (the cheap units sold meanwhile) is let go too
    book[8801] = { kind = "commodity", rows = { { 110, 10, true }, { 130, 50 } } }
    T.BuySearchNow(); H.advance(2)
    c = T.BuyCheck(); eq(c.action, "buy"); eq(c.cost, 650)
    local cancel0 = m.cancel
    book[8801].rows[2][1] = 150
    T.BuyStep(); H.advance(1)
    eq(m.cancel, cancel0 + 1, "a drifted quote is let go"); eq(m.confirm, 1)
    check(has(T.BuyState().lines[1].note or "", "moved since the search"), T.BuyState().lines[1].note or "")
    H.advance(3)
    m.cancel = cancel0
    -- a quote left alone is let go after BUY_QUOTE_KEEP seconds
    book[8801] = { kind = "commodity", rows = { { 110, 10, true }, { 130, 50 } } }
    c = T.BuyCheck()
    if c.action == "search" then T.BuyStep(); H.advance(2); c = T.BuyCheck() end
    eq(c.action, "buy")
    T.BuyStep(); H.advance(1)
    eq(T.BuyCheck().action, "confirm")
    H.advance(31)
    eq(m.cancel, 2, "an unconfirmed price is released"); eq(I.BuyBusy(), false)
    -- closing the house and hiding the panel both release a held price
    H.advance(2)
    c = T.BuyCheck(); if c.action == "search" then T.BuyStep(); H.advance(2) end
    T.BuyStep(); H.advance(1); eq(T.BuyCheck().action, "confirm")
    H.close_ah(); H.advance(0.2)
    eq(m.cancel, 3, "closing the house releases the price"); eq(I.BuyBusy(), false)
    H.open_ah(); H.advance(3)
    c = T.BuyCheck(); if c.action == "search" then T.BuyStep(); H.advance(2) end
    T.BuyStep(); H.advance(1); eq(T.BuyCheck().action, "confirm")
    ns.UI.ShowBuy(); H.advance(0.1)
    local f = G.DecadesMarketBuyFrame
    check(f and f:IsShown(), "the panel is shown")
    f:Hide(); f.__.scripts.OnHide(f)
    eq(m.cancel, 4, "hiding the panel releases the price")
    eq(T.BuyRelease("again"), false, "releasing twice sends nothing"); eq(m.cancel, 4)
    -- with the panel closed, opening the house sends nothing
    local search0 = m.search
    H.close_ah(); H.open_ah(); H.advance(4)
    eq(m.search, search0, "no automatic search while the panel is closed")
    ns.UI.ShowBuy(); H.advance(0.1)

    -- an item: one auction per click, cheapest first, never our own, never one already tried
    book[8802] = { kind = "item", rows = { { 5000, 1 }, { 4000, 1, true }, { 5200, 1 }, { 9000, 1 } } }
    T.BuyStart({ lines = { { id = 8802, qty = 2, max = 6000 } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "bid"); eq(c.auction, 88021); eq(c.cost, 5000)
    money0 = H.player.money
    T.BuyStep(); eq(#m.bids, 1); eq(m.bids[1].amt, 5000, "the buyout the search reported")
    eq(T.BuyStep().reasonKey, "buying"); eq(#m.bids, 1, "one auction per click, one at a time")
    eq(T.BuyStart({ lines = { { id = 8801 } } }).reasonKey, "buying", "no new basket while a purchase waits for its answer")
    eq(T.BuyClear().reasonKey, "buying")
    H.advance(1)
    eq(T.BuyState().lines[1].bought, 1); eq(H.player.money, money0 - 5000)
    c = T.BuyCheck(); eq(c.auction, 88023, "the next cheapest that is not ours")
    T.BuyStep(); H.advance(1)
    eq(T.BuyCheck().action, "done"); eq(#m.bids, 2)
    -- 2.7.0: a line for one version of an item buys only that version, never a cheaper other one
    local function ring(id, bonus, word) return "|cff1eff00|Hitem:" .. id .. "::::::::30:1482:::1:" .. bonus .. "::::::|h[Ring of the " .. word .. "]|h|r" end
    book[8805] = { kind = "item", rows = { { 3000, 1, false, ring(8805, 12751, "Monkey") }, { 5000, 1, false, ring(8805, 12723, "Boar") }, { 4500, 1, false, nil } } }
    T.BuyStart({ lines = { { id = 8805, qty = 1, max = 6000, vkey = "12723", vname = "Ring of the Boar" } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "bid"); eq(c.auction, 88052, "the Boar, not the cheaper Monkey nor an auction without a link"); eq(c.cost, 5000)
    check(has(c.sentence, "Ring of the Boar"), "the button says which version it buys: " .. tostring(c.sentence))
    eq(T.BuyState().lines[1].vname, "Ring of the Boar")
    T.BuyStep(); H.advance(1)
    eq(T.BuyState().lines[1].bought, 1); eq(T.BuyCheck().action, "done")
    book[8806] = { kind = "item", rows = { { 3000, 1, false, ring(8806, 12751, "Monkey") } } }
    T.BuyStart({ lines = { { id = 8806, qty = 1, max = 6000, vkey = "12723", vname = "Ring of the Boar" } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "search", "nothing to buy"); check(has(c.sentence, "other versions"), tostring(c.sentence))
    -- two versions of one item in one basket stay apart
    book[8807] = { kind = "item", rows = { { 3000, 1, false, ring(8807, 12751, "Monkey") }, { 5000, 1, false, ring(8807, 12723, "Boar") } } }
    T.BuyStart({ lines = { { id = 8807, qty = 1, max = 6000, vkey = "12723", vname = "Ring of the Boar" },
                          { id = 8807, qty = 1, max = 6000, vkey = "12751", vname = "Ring of the Monkey" } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.auction, 88072, "first line: the Boar")
    T.BuyStep(); H.advance(1)
    eq(T.BuyState().lines[1].bought, 1); eq(T.BuyState().lines[2].bought, 0, "the Monkey line is not counted as bought")
    H.advance(3)
    c = T.BuyCheck(); eq(c.line, 2)
    if c.action == "search" then T.BuyStep(); H.advance(2.5); c = T.BuyCheck() end
    eq(c.action, "bid"); eq(c.auction, 88071, "second line: the Monkey")
    T.BuyStep(); H.advance(1)
    eq(T.BuyCheck().action, "done")
    -- a refused buyout is not counted, and the next click goes to the next auction
    book[8803] = { kind = "item", rows = { { 3000, 1 }, { 3100, 1 } } }
    T.BuyStart({ lines = { { id = 8803, qty = 1, max = 4000 } } }); H.advance(2.5)
    m.bidFail = true
    T.BuyStep(); H.advance(1)
    eq(T.BuyState().lines[1].note, nil, "an error line alone does not end the buyout at once")
    H.advance(2)
    m.bidFail = false
    s = T.BuyState(); eq(s.lines[1].bought, 0); check(has(s.lines[1].note or "", "refused"), s.lines[1].note or "")
    H.advance(2.5)   -- a refusal searches the line again first
    eq(T.BuyCheck().auction, 88032, "the refused auction is not tried again, even when it is still listed")
    -- no answer at all: nothing counted, the line says to check the mailbox
    m.bidSilent = true
    T.BuyStep(); H.advance(21)
    m.bidSilent = false
    s = T.BuyState(); eq(s.lines[1].bought, 0); eq(s.lines[1].unknown, true); check(has(s.lines[1].note, "mailbox"), s.lines[1].note)
    eq(I.BuyBusy(), false)
    H.advance(3)
    c = T.BuyCheck(); eq(c.action, "ack", "an unanswered purchase must be looked at before buying more")
    check(has(T.BuyState().lines[1].note or "", "mailbox"), "the mailbox note is still there")
    local bids1 = #m.bids
    T.BuyStep(); eq(#m.bids, bids1, "the acknowledging click buys nothing")
    eq(T.BuyState().lines[1].unknown, nil)

    -- not enough gold: refused before anything is sent
    book[8804] = { kind = "item", rows = { { 3000, 1 } } }
    T.BuyStart({ lines = { { id = 8804, qty = 1, max = 4000 } } }); H.advance(2.5)
    local bids0 = #m.bids
    H.player.money = 100
    eq(T.BuyStep().reasonKey, "nogold"); eq(#m.bids, bids0); reasons_ok(ns, T.BuyCheck())
    H.player.money = 10000000

    -- a recipe basket: packs, bags, caps from the scan, merchant units
    env.build(8811, { levels = { { 100, 10 }, { 120, 10 }, { 200, 50 } } })
    env.build(8812, { levels = { { 50, 100 } } })
    env.commit(0.5)
    T.RegisterRecipeProvider("buytest", {
      Recipes = function() return { 77001 } end,
      Get = function() return { out = 8890, outQty = 2, reagents = { { id = 8811, qty = 3 }, { id = 8812, qty = 2 } } } end,
    }, 1)
    H.bag_contents[0] = { n = 1, { id = 8811, count = 4 } }
    H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()
    r = T.BuyStart({ recipe = 77001, packs = 2 }); check(r.ok, r.reason)
    s = T.BuyState()
    eq(s.packs, 2); eq(s.outQty, 2)
    eq(s.lines[1].total, 6); eq(s.lines[1].have, 4); eq(s.lines[1].qty, 2, "what the bags hold is not bought again")
    eq(s.lines[1].max, 105, "cap: the dearest listing the plan reaches, plus 5%")
    eq(s.lines[2].qty, 4); eq(s.lines[2].max, 53)
    T.BuySetPacks(5); s = T.BuyState()
    eq(s.lines[1].qty, 11); eq(s.lines[1].max, 126, "more packs reach dearer listings, and the cap follows")
    eq(s.lines[2].qty, 10)
    T.BuyUseBags(false); s = T.BuyState()
    eq(s.lines[1].qty, 15)
    T.BuySetLine(1, nil, 110); T.BuySetPacks(6); s = T.BuyState()
    eq(s.lines[1].max, 110, "a cap the player typed survives a change of packs")
    eq(T.BuySetPacks(0).packs, 1, "at least one pack")
    ns.db.vendor = ns.db.vendor or {}
    ns.db.vendor[8812] = 40
    T.Invalidate(); T.BuySetPacks(3); s = T.BuyState()
    eq(s.lines[2].qty, 0); eq(s.lines[2].vendor, 6); eq(s.lines[2].state, "vendor", "a merchant sells it cheaper: not bought at auction")
    ns.db.vendor[8812] = nil
    T.UnregisterRecipeProvider("buytest")
    H.bag_contents[0] = { n = 0 }; H.fire_event("BAG_UPDATE_DELAYED"); T.Invalidate()

    -- the panel: Sniper's Buy button fills a line, the main button does the step
    book[8801] = { kind = "commodity", rows = { { 100, 40 } } }
    ns.UI.BuyItem(8801, 12, 150, "panel test"); H.advance(2.5)
    local main
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "buy:main" and w.label then main = w end
    end
    check(main ~= nil, "the main button")
    check(has(main.label:GetText(), "Buy 12"), main.label:GetText())
    local start0 = m.start
    main:Click(); eq(m.start, start0 + 1, "the click starts the purchase")
    H.advance(1)
    check(has(main.label:GetText(), "Confirm"), main.label:GetText())
    main:Click(); H.advance(1)
    eq(T.BuyState().lines[1].bought, 12)
    ns.UI.HideBuy()
    -- Alt-click on a list row opens the panel with that page's numbers (a shopping list line: want and cap)
    T.ListCreate("buytest"); T.ListSet("buytest", 8801, 3, 140)
    local TKs = ns.UI.TK.uiState("lists"); TKs.sel = "buytest"
    ns.UI.Show("lists"); H.advance(0.3)
    local lrow
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.id == 8801 and w.item and w.item.want == 3 then lrow = w end
    end
    check(lrow ~= nil, "the shopping-list row")
    H.keys.alt = true
    lrow:Click("LeftButton")
    H.keys.alt = false
    s = T.BuyState()
    check(s and s.source == "lists" and s.lines[1].id == 8801 and s.lines[1].qty == 3 and s.lines[1].max == 140, "Alt-click carried the list's want and cap")
    check(G.DecadesMarketBuyFrame:IsShown(), "and showed the panel")
    T.ListDelete("buytest")
    ns.UI.HideBuy(); ns.UI.Hide()
    -- slash
    local out = say("/dm buy item:8801 7 2g")
    s = T.BuyState(); eq(s.lines[1].qty, 7); eq(s.lines[1].max, 20000)
    out = say("/dm buy log"); check(has(out, "Last purchases"), out)
    out = say("/dm buy cancel"); check(has(out, "Nothing is waiting") or has(out, "Let go"), out)
    T.BuyClear(); eq(T.BuyState(), nil)
    ns.UI.HideBuy()
    eq(m.busy, 0, "nothing was searched while a purchase was held")
    for k, v in pairs(saved) do AH[k] = v end
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("a refusal always names a known reason; nothing leaked; no errors", function()
    for _, r in ipairs({ T.Sellers(1), T.Shopping("zz"), T.Post(1), T.Post("x") }) do reasons_ok(ns, r) end
    local st = T.Status()
    check(st.hasStore, "status has a store")
    eq(st.resetMode, "standard", "reset view is back to standard")
    check(#st.recipeProviders >= 3, "recipe providers " .. tostring(st.recipeProviders and #st.recipeProviders))
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.7.0 item versions + search by name
  step("2.7.0 versions: link parsing, per-version store, Sniper per version, tooltip, name search, buy filter", function()
    local U, D = ns.Util, ns.Data
    -- the link shapes read from the owner's saved chat log
    local k1, n1 = U.VersionKey("|cff1eff00|Hitem:15269::::::::29:1482:::1:12723::::::|h[Massive Battle Axe of the Gorilla]|h|r")
    eq(k1, "12723"); eq(n1, "Massive Battle Axe of the Gorilla")
    eq((U.VersionKey("item:11765::::::::56:1490::1:1:12953:1:28:5238:::::")), "12953", "modifiers are not part of the version")
    eq((U.VersionKey("item:9479::::::::47:1484::1::1:28:5255:::::")), "", "no bonus IDs: the plain item")
    eq((U.VersionKey("item:9479::::::::50:1488::1::1:28:5255:::::")), "", "link level and spec do not make a version")
    eq((U.VersionKey("item:100:0:0:0:0:0:77:0:60:0:0:0:2:900:50")), "s77.50.900", "old suffix field + sorted bonus IDs")
    eq(U.VersionKey(nil), nil)
    eq(U.ItemString("|cff1eff00|Hitem:5::::::::1:2:::1:3::::::|h[x]|h|r"), "item:5::::::::1:2:::1:3::::::")

    -- a ring that comes as "of the Boar" (dear) and "of the Monkey" (cheap), plus a plain item
    local RING, PLAIN = 9101, 9102
    local BOAR = "|cff1eff00|Hitem:9101::::::::30:1482:::1:12723::::::|h[Test Ring of the Boar]|h|r"
    local MONKEY = "|cff1eff00|Hitem:9101::::::::30:1482:::1:12751::::::|h[Test Ring of the Monkey]|h|r"
    H.item_class = H.item_class or {}
    H.item_class[RING] = { 4, 0 }
    H.item_class[PLAIN] = { 7, 5 }
    local W = { ids = {}, counts = {}, buyouts = {}, tls = {}, complete = {}, links = {} }
    local function row(id, count, unit, link, complete)
      local n = #W.ids + 1
      W.ids[n], W.counts[n], W.buyouts[n], W.tls[n], W.complete[n], W.links[n] = id, count, unit * count, 3, complete ~= false, link
    end
    row(RING, 2, 5000, BOAR)                           -- the one cheap Boar
    for _ = 1, 10 do row(RING, 2, 10000, BOAR) end     -- the Boar market
    row(RING, 1, 1000, MONKEY); row(RING, 1, 1000, MONKEY)
    row(RING, 1, 12000, nil, false)                    -- item data not loaded: counts for the ring, no version
    for k = 1, 6 do row(PLAIN, 5, 300 + k, "|cffffffff|Hitem:9102::::::::30:1482::::::::|h[Plain Thing]|h|r") end
    W.count = #W.ids
    env.wipe()
    H.set_world(W)
    H.open_ah()
    local mark = #H.chat
    local ok = ns.Scan.Start(true)
    check(ok, "scan started")
    local waited = 0
    while ns.Scan.IsRunning() and waited < 200 do H.advance(0.5); waited = waited + 0.5 end
    check(not ns.Scan.IsRunning(), "scan finished")
    check(has(chatSince(mark), "1 items come in several versions") and has(chatSince(mark), "1 gear listings had no link"), chatSince(mark))

    local e = env.items[tostring(RING)]
    check(e and e.vr, "the ring is priced per version")
    eq(e.n, 14, "the item still counts every listing"); eq(e.m, 1000, "and its cheapest")
    local boar, monkey = e.vr["12723"], e.vr["12751"]
    check(boar and monkey, "both versions stored")
    eq(boar.m, 5000); eq(boar.n, 11); eq(boar.mk, 10000, "the Boar's own market price"); eq(boar.nm, "Test Ring of the Boar")
    eq(boar.lk, "item:9101::::::::30:1482:::1:12723::::::")
    eq(monkey.m, 1000); eq(monkey.n, 2)
    check(env.items[tostring(PLAIN)].vr == nil, "a plain item gets no versions")
    eq(env.items[tostring(PLAIN)].nm, "Item " .. PLAIN, "the name the house reported is kept")
    local vs = D.Versions(RING)
    eq(vs.current, 2); eq(vs.list[1].name, "Test Ring of the Boar", "dearest market first")

    -- history: three earlier days for the item and for the Boar alone (a store a few days old)
    local today = ns.Data.ScanDay()
    -- (written straight into the day tables: SetPrice would also move the live minimum)
    for d = 1, 3 do
      e.h[today - d], e.a[today - d] = 1000, 22
      boar.h[today - d], boar.a[today - d] = 10000, 22
    end
    ns.Fire("PRICES_CHANGED")
    local r = T.Sniper()
    check(r.ok, r.reason)
    local mine = {}
    for _, x in ipairs(r.rows) do if x.id == RING then mine[#mine + 1] = x end end
    eq(#mine, 1, "one row for the ring: the cheap Boar, never the blended book")
    eq(mine[1].vkey, "12723"); eq(mine[1].vname, "Test Ring of the Boar"); eq(mine[1].units, 2); eq(mine[1].cost, 10000)
    eq(mine[1].market, 10000, "priced against the Boar's market, not the Monkey's")
    check(has(table.concat(T.SniperLines(r, 50), "\n"), "Test Ring of the Boar"), "the slash list names the version")
    eq(mine[1].sellHours, nil, "no sell-through recorded for the Boar yet: no estimate")
    -- the version's own sell-through gives its row an estimate (2.7.0)
    boar.sr = sr(6, 20, 5)
    ns.Fire("PRICES_CHANGED")
    local rs = T.Sniper()
    local bRow
    for _, x in ipairs(rs.rows) do if x.id == RING then bRow = x end end
    check(bRow and bRow.sellHours and bRow.sellHours > 0, "a version row has a sell-time estimate from its own sales")
    check(bRow.sellGrade ~= "none", "with a grade")
    boar.sr = nil
    ns.Fire("PRICES_CHANGED")
    -- the gear-version minimum (adjustable on the Sniper page): 11 Boar listings pass 11, not 12
    local function boarRows(o)
      local rr = T.Sniper(o)
      local n = 0
      for _, x in ipairs(rr.rows) do if x.id == RING then n = n + 1 end end
      return n, rr
    end
    eq((boarRows({ verMin = 11 })), 1, "11 listings meet a minimum of 11")
    local n12, r12 = boarRows({ verMin = 12 })
    eq(n12, 0, "11 listings miss a minimum of 12"); check(r12.excluded.versionsThin >= 1, "counted as a thin version")
    local st = ns.UI.TK.uiState("sniper")
    st.vermin = 12
    ns.UI.Show("sniper"); H.advance(0.2)
    local shown = false
    for _, w in ipairs(H.widgets) do
      if w.__.type == "FontString" and w:IsVisible() and (w:GetText() or ""):find("Test Ring of the Boar", 1, true) then shown = true end
    end
    check(not shown, "the page uses the saved minimum")
    st.vermin = nil
    ns.UI.Hide()
    -- the window row shows the version's name and its hover tooltip the version's link
    ns.UI.Show("sniper"); H.advance(0.2)
    local seen = false
    for _, w in ipairs(H.widgets) do
      if w.__.type == "FontString" and w:IsVisible() and (w:GetText() or ""):find("Test Ring of the Boar", 1, true) then seen = true end
    end
    check(seen, "the Sniper page shows the version's name")
    ns.UI.Hide()

    -- tooltip: the hovered version's own price leads
    local tip = G.GameTooltip
    ns.db.settings.tooltip = true
    tip:SetOwner(G.UIParent, "ANCHOR_RIGHT"); tip:SetHyperlink(BOAR)
    local text = {}
    for _, l in ipairs(tip.__.lines) do text[#text + 1] = H.stripColor((l.left or "") .. " | " .. (l.right or "")) end
    text = table.concat(text, "\n")
    check(has(text, "This version"), "tooltip: " .. text)
    check(has(text, "11 listed of this version") and has(text, "2 versions listed"), "tooltip: " .. text)
    tip:SetOwner(G.UIParent, "ANCHOR_RIGHT"); tip:SetHyperlink("|cff1eff00|Hitem:9101::::::::30:1482:::1:99999::::::|h[Test Ring of the Owl]|h|r")
    text = {}
    for _, l in ipairs(tip.__.lines) do text[#text + 1] = H.stripColor((l.left or "") .. " | " .. (l.right or "")) end
    check(has(table.concat(text, "\n"), "not seen by your scans"), "an unseen version says so")

    -- search by name
    local m = D.FindItems("ring of the")
    eq(#m, 2, "both versions match a partial name")
    local id, key, matches = D.ResolveItem("test ring of the boar")
    eq(id, RING); eq(key, "12723")
    id, key, matches = D.ResolveItem("ring of")
    eq(id, nil, "ambiguous: nothing is guessed"); eq(#matches, 2)
    id = D.ResolveItem("item " .. PLAIN); eq(id, PLAIN, "an exact name opens it")
    eq(D.ResolveItem(tostring(PLAIN)), PLAIN, "an ID still works")
    local pid, rest, pkey = T.I.ParseItem("test ring of the boar 2 5g")
    eq(pid, RING); eq(rest, "2 5g"); eq(pkey, "12723")
    pid, rest = T.I.ParseItem("item:" .. PLAIN .. " 3")
    eq(pid, PLAIN); eq(rest, "3")
    local out = say("/dm buy ring of")
    check(has(out, "2 items match"), "an ambiguous name lists the candidates: " .. out)
  end)

  step("empty store: every tool reports why", function()
    ns.Store.Wipe()
    for _, r in ipairs({ T.Sniper(), T.Reset(), T.Craft(), T.Portfolio() }) do
      eq(r.ok, false); reasons_ok(ns, r)
    end
    check(has(say("/dm reset"), "Needs a scan"))
  end)
end

-- ============================================================ the owner's real saved store
local function load_real()
  if not CFG.real_dir or CFG.real_dir == "" then return nil, "real_fixture.py produced nothing (game saved variables not found)" end
  local dm = __read(CFG.real_dir .. "/real_dm.lua")
  local auc = __read(CFG.real_dir .. "/real_auc.lua")
  if not dm or not auc then return nil, "real fixture files missing" end
  local env = {}
  local f, err = load(dm, "@real_dm", "t", env)
  if not f then return nil, "cannot parse the real store: " .. tostring(err) end
  f()
  local af, aerr = load(auc, "@real_auc", "t", {})
  if not af then return nil, "cannot parse the real Auctionator table: " .. tostring(aerr) end
  return { db = env.DecadesMarketDB, prices = env.DecadesMarketPrices, auc = af() }
end

function M.tools_real()
  local ns = X.ns()
  X.steps_core()
  local R, why = load_real()
  if not R then skip("real saved store", why) return end
  local rec = R.prices.realms[H.player.realm]
  local T
  local function save(name, text) __write(CFG.out_dir .. "/" .. name .. ".txt", text) end
  step("boot with the owner's saved variables", function()
    check(rec and next(rec.items), "no real store for " .. H.player.realm)
    rawset(G, "DecadesMarketDB", R.db)
    rawset(G, "DecadesMarketPrices", R.prices)
    G.Auctionator.Database.db = R.auc
    H.db = R.auc
    H.clock.t = R.db.scan.lastDone + 900
    H.fire_event("ADDON_LOADED", "DecadesMarket")
    H.logged_in = true
    H.fire_event("PLAYER_LOGIN")
    H.advance(1)
    T = ns.Tools
    check(T and ns.db.tools, "tools state merged into the real settings")
    local n = 0
    for _ in pairs(rec.items) do n = n + 1 end
    report("real store size", "INFO", n .. " items")
  end)
  local function run(name, cmd, check_fn)
    step(name, function()
      local out = say(cmd)
      save("slash_" .. cmd:gsub("[^%w]", "_"), out)
      if check_fn then check_fn(out) end
      return (out:gsub("\n.*", ""))
    end)
  end
  step("sniper on the real store", function()
    local r = T.Sniper()
    check(r.ok, r.reason)
    report("sniper size", "INFO", string.format("%d rows (excluded thin %d, history %d, unprofitable %d)", r.total, r.excluded.thin, r.excluded.history, r.excluded.unprofitable))
    check(r.total <= 600, "plausible size")
    for _, x in ipairs(r.rows) do check(x.units > 0 and x.profit > 0 and x.cost > 0 and x.maxBuy < x.market, "row sanity " .. x.id) end
  end)
  step("reset finder on the real store, all three views", function()
    local sizes = {}
    for _, m in ipairs({ "conservative", "standard", "aggressive" }) do
      local r = T.Reset({ mode = m })
      check(r.ok, r.reason)
      sizes[#sizes + 1] = string.format("%s=%d of %d thin books (hidden by view %d, no workable level %d)", m, r.total, r.examined, r.skipped.mode, r.skipped.noCandidate)
      for _, row in ipairs(r.rows) do
        check(row.best and row.best.units > 0 and row.best.cost > 0 and row.best.relist > row.best.lastClearedPrice, "candidate sanity " .. row.id)
      end
      check(r.total <= r.examined)
    end
    report("reset sizes", "INFO", table.concat(sizes, "; "))
  end)
  step("craft, portfolio, post list, undercut, lists on the real store", function()
    local c = T.Craft()
    check(c.ok or c.reasonKey, "craft answered")
    if c.ok then report("craft size", "INFO", string.format("%d priced recipes, %d profitable now, %d skipped for missing prices", c.total, c.profitableNow, c.incomplete)) end
    local p = T.Portfolio(); check(p.ok, p.reason)
    local pl = T.PostList(); check(pl.ok or pl.reasonKey, "post list answered")
    local u = T.Undercuts(); check(u.ok or u.reasonKey, "undercut answered")
    check(T.ShoppingAll().ok)
  end)
  step("crafting flips on the real store: every recipe of the catalog priced against a vendor", function()
    -- the saved files carry no vendor sell prices (they come from the client's item data), so every product
    -- is given one here: this is a run over the full catalog and the real order books, not a claim about profit
    local cat = ns.RecipeCatalog
    local n = 0
    for _, rec in pairs(cat.recipes) do
      if not H.item_cache[rec[2]] then H.item_cache[rec[2]] = true; H.item_sell[rec[2]] = 2500; n = n + 1 end
    end
    T.Invalidate()
    local cf = T.CraftFlips({ limit = 5000 })
    check(cf.ok, cf.reason)
    eq(cf.loading, 0, "nothing left loading")
    check(cf.considered >= cat.count, "the whole catalog was looked at")
    for _, row in ipairs(cf.rows) do
      check(row.profit >= 1 and row.cost > 0, "a listed row pays")
      if row.crafts then
        check(row.crafts >= 1 and row.total >= row.profit - 1, "the total covers at least the first craft")
        check(row.unlimited or row.crafts < T.K.CFLIP_MAX_CRAFTS, "only unlimited rows reach the cap")
      end
    end
    report("crafting flips size", "INFO", string.format("%d recipes checked, %d without a material price, %d listed with a made-up 25s vendor price", cf.considered, cf.incomplete, cf.total))
  end)
  run("/dm craftflip", "/dm craftflip")
  run("/dm snipe", "/dm snipe", function(o) check(#o > 5) end)
  run("/dm post", "/dm post")
  run("/dm undercut", "/dm undercut")
  run("/dm craft", "/dm craft")
  run("/dm craft known", "/dm craft known")
  run("/dm reset", "/dm reset standard")
  run("/dm reset aggressive", "/dm reset aggressive")
  run("/dm portfolio", "/dm portfolio")
  run("/dm sellers", "/dm sellers item:2589")
  run("/dm list", "/dm list")
  run("/dm flips", "/dm flips")
  run("/dm season", "/dm season")
  run("/dm smart", "/dm smart item:2589")
  step("a scan-sized refresh with the real store stays quiet", function()
    ns.Fire("PRICES_CHANGED")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)
  step("profile: what leaving the auction house costs on the real store", function()
    -- fengari runs Lua far slower than the client, so only the split between the parts means anything
    local clock = function() return __now() / 1000 end
    local parts = {}
    local function timed(name, fn)
      local t0 = clock(); fn(); parts[#parts + 1] = string.format("%s %.0fms", name, (clock() - t0) * 1000)
    end
    ns.UI.Show("sniper"); H.advance(0.2)
    timed("dump", function() ns.Dump.Run(false, true) end)
    timed("PRICES_CHANGED", function() ns.Fire("PRICES_CHANGED") end)
    timed("repaint", function() ns.UI.Refresh(true) end)
    timed("Data.Index", function() ns.Data.Invalidate(); ns.Data.Index() end)
    timed("PriceTable", function() ns.Data.Invalidate(); ns.Data.PriceTable() end)
    timed("Sniper", function() ns.Tools.Invalidate(); ns.Tools.Sniper() end)
    timed("Portfolio", function() ns.Tools.Invalidate(); ns.Tools.PortfolioRecord(false) end)
    timed("Undercuts", function() ns.Tools.Invalidate(); ns.Tools.Undercuts() end)
    timed("Watch", function() ns.Watch.Check(true, false) end)
    -- 2.7.0: what closing the house costs now, with the window open (caches warm) and closed (caches cold),
    -- with the hourly snapshot due each time; and closing the /dm window
    local key = H.player.realm
    local function snapshotDue() local l = ns.db.snapshots and ns.db.snapshots[key]; if l and #l > 0 then l[#l].t = 0 end end
    ns.UI.Refresh(true)
    snapshotDue()
    timed("closeA", function() H.fire_event("AUCTION_HOUSE_CLOSED"); H.advance(2.5) end)
    timed("closeB", function() H.fire_event("AUCTION_HOUSE_CLOSED"); H.advance(2.5) end)
    timed("hideWin", function() ns.UI.Hide(); H.advance(0.2) end)
    ns.Data.Invalidate(); ns.Tools.Invalidate()
    snapshotDue()
    timed("closeC", function() H.fire_event("AUCTION_HOUSE_CLOSED"); H.advance(2.5) end)
    timed("logout", function() ns.Dump.Flush() end)
    -- closeA: window open, snapshot due; closeB: window open; hideWin: closing /dm; closeC: window closed, caches cold,
    -- snapshot due; logout: the dump at logout
    local tail = {}
    for i = #parts - 4, #parts do tail[#tail + 1] = parts[i] end
    report("ah close profile", "INFO", table.concat(tail, ", ") .. " || before: " .. table.concat(parts, ", ", 1, 2))
  end)
  step("every page of the window paints on the real store", function()
    local UI = ns.UI
    local mark = #H.chat
    for _, key in ipairs({ "pulse", "sniper", "flips", "lists", "sell", "bags", "auctions", "ledger", "craft", "portfolio", "watch", "movers", "settings", "reset" }) do
      UI.Show(key)
      H.advance(0.1)
      if key == "ledger" then eq(UI.state.tab, "auctions", "ledger opens My auctions") end
    end
    eq(UI.state.tab, "reset", "the last page opened is Resets")
    UI.ShowCraftFlips()
    H.advance(0.1)
    eq(UI.state.tab, "flips", "the craft-to-vendor view of Vendor flips")
    UI.TK.uiState("flips").view = nil
    UI.ShowItem(2589)
    H.advance(0.1)
    local c = chatSince(mark)
    check(not has(c, "Window error"), "real store window error: " .. c)
    local bits = {}
    for _, w in ipairs(H.widgets) do
      if w.__.type == "FontString" and w:IsVisible() then
        local tx = w:GetText()
        if tx and tx ~= "" then bits[#bits + 1] = H.stripColor(tx) end
      end
    end
    local card = table.concat(bits, "\n")
    check(has(card, "POSTING ADVICE") and has(card, "SELLERS"), "the real item card paints its trading sections")
    UI.Hide()
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)
end

return M
