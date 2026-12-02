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
    for _, key in ipairs({ "sniper", "post", "postlist", "undercut", "craft", "sellers", "reset", "enchanting", "portfolio", "lists", "farm", "books" }) do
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
    for _, s in ipairs({ "snipe", "post", "undercut", "craft", "sellers", "reset", "enchanting", "portfolio", "list" }) do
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
    local byLevel = {}
    for _, c in ipairs(row.levels) do byLevel[c.level] = c end
    eq(byLevel[2].levelQty, 1); eq(byLevel[2].units, 3)
    eq(byLevel[3].levelQty, 1); eq(byLevel[3].units, 4); eq(byLevel[3].lastClearedPrice, 70)
    local only = T.ResetBuyLine(9001, byLevel[3], "level")
    eq(only.id, 9001); eq(only.qty, 1); eq(only.max, 70); eq(only.min, 70)
    local thru = T.ResetBuyLine(9001, byLevel[3], "through")
    eq(thru.qty, 4); eq(thru.max, 70); eq(thru.min, nil)
    eq(T.ResetBuyLine(9001, byLevel[3], "nope").min, nil, "anything but level is the cumulative buy")
    eq(T.ResetBuyLine(nil, byLevel[3], "level"), nil)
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
    local vol = ns.Data.Volume(9001)
    check(vol and vol.source == "scan" and math.abs(vol.perDay - 9) < 0.01, "9001 sells about 9 a day, got " .. tostring(vol and vol.perDay))
    eq(ns.Data.VolumeText(9001), "9.0/d")
    eq(ns.Data.Volume(9003).perDay, nil, "no measured sales is not a volume")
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
    H.item_class = H.item_class or {}
    H.item_class[9001] = { 4, 0 }
    H.item_class[9003] = { 0, 0 }
    local pages = { "pulse", "sniper", "reset", "enchanting", "invest", "flips", "lists", "sell", "bags", "auctions", "craft", "portfolio", "books", "watch", "movers", "settings" }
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
    for _, label in ipairs({ "Sniper", "Resets", "Enchanting", "Invest", "Vendor flips", "Shopping lists", "Post", "Bags", "My auctions", "Craft profit", "Portfolio", "Books", "Watchlist" }) do
      check(has(rail, label), "rail shows " .. label)
    end
    UI.Show("bags"); H.advance(0.2)
    local bags = texts()
    for _, bit in ipairs({ "RANGE", "AH ?", "VENDOR", "BOUND" }) do
      check(has(bags, bit), "bags page shows " .. bit)
    end
    UI.Show("reset"); H.advance(0.2)
    local moving = texts()
    check(not string.find(moving, "UNPROVEN", 1, true), "moving drops items with no measured sales: " .. moving:sub(1, 400))
    check(has(moving, "VOL") and has(moving, "/d"), "reset rows show units a day: " .. moving:sub(1, 400))
    local function clickHelp(ref)
      for _, w in ipairs(H.widgets) do
        if w.__.type == "Button" and w:IsVisible() and w.helpRef == ref then w:Click(); return true end
      end
    end
    check(clickHelp("reset:scope_materials"), "materials tab")
    H.advance(0.2)
    local function rowVisible(id)
      for _, w in ipairs(H.widgets) do
        if w.id == id and w.__.type == "Button" and w:IsVisible() then return true end
      end
    end
    check(not rowVisible(9001), "armor stays off the materials tab")
    check(clickHelp("reset:scope_gear"), "gear tab")
    H.advance(0.2)
    check(rowVisible(9001), "9001 is gear")
    check(has(texts(), "Item level"), "gear has an item-level sort")
    check(clickHelp("reset:scope_all"), "all tab")
    check(clickHelp("reset:demand_any"), "any evidence")
    H.advance(0.2)
    local rt = texts()
    local backedAt = string.find(rt, "EVIDENCE-BACKED", 1, true)
    local unprovenAt = string.find(rt, "UNPROVEN", 1, true)
    check(backedAt and unprovenAt and backedAt < unprovenAt, "any evidence leads with evidence: " .. rt:sub(1, 500))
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
    check(has(dt, "Only") and has(dt, "Up to"), "each clear-to level can be bought")
    help_ok("reset detail")
    local onlyB, upB
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w:GetParent() and w:GetParent().cand and w:GetParent().cand.level == 3 then
        if w.helpRef == "reset:only" then onlyB = w elseif w.helpRef == "reset:upto" then upB = w end
      end
    end
    check(onlyB and upB, "Only and Up to sit on level 3")
    onlyB:Click()
    local bs = T.BuyState()
    check(bs and bs.source == "reset" and bs.lines[1].qty == 1 and bs.lines[1].max == 70 and bs.lines[1].min == 70, "Only buys that price")
    upB:Click()
    bs = T.BuyState()
    check(bs and bs.lines[1].qty == 4 and bs.lines[1].max == 70 and bs.lines[1].min == nil, "Up to buys this level and every cheaper one")
    ns.UI.HideBuy()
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

  step("the Enchanting page lists gear listed under its disenchant", function()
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
    local missing = T.New()
    eq(missing.ok, false, missing.reason or "new without tables")
    eq(missing.reasonKey, "nosources")
    local took = ns.Disenchant.Take({
      bands = "2,a,56,60,10,0|2,w,56,60,30,0",
      tables = {
        [10] = "14344,5000,50,1,1,1|16203,20000,300,1,2,0|16204,75000,1120,1,2,0",
        [30] = "16204,100000,1000,1,1,0",
      },
      none = "9122",
    })
    eq(took, true, "the fixture bands load")
    H.item_class = H.item_class or {}
    H.item_class[9104] = { 4, 1 }
    H.item_class[9103] = { 4, 1 }
    H.item_class[9110] = { 4, 1 }
    H.item_class[9116] = { 2, 14 }
    H.item_class[9122] = { 4, 1 }
    for _, id in ipairs({ 9104, 9103, 9110, 9116, 9122, 14344, 16203, 16204 }) do H.item_cache[id] = true end
    env.build(9104, { levels = { { 200, 1 } } })
    env.build(9103, { levels = { { 10, 1 } } })
    env.build(9110, { levels = { { 50000, 1 } } })
    env.build(9116, { levels = { { 10, 1 } } })
    env.build(9122, { levels = { { 10, 1 } } })
    env.build(14344, { levels = { { 10000, 5 } } })
    env.build(16203, { levels = { { 1000, 5 } } })
    env.build(16204, { levels = { { 100, 20 } } })
    env.commit(0.5)
    local r = T.New({ sort = "gain" })
    check(r.ok, r.reason or "new")
    local by = idset(r.rows)
    check(by[9104], "a cheap uncommon piece qualifies")
    check(not by[9110], "a listing above the dust does not")
    check(not by[9116], "a mining pick is not gear")
    check(not by[9122], "an item that never disenchants does not")
    check(not by[9103], "a common piece does not")
    eq(by[9104].buy, 200)
    check(by[9104].into > 800 and by[9104].into < 900, "expected sale after the cut, got " .. tostring(by[9104].into))
    eq(by[9104].gain, by[9104].into - by[9104].buy)
    eq(by[9104].dust, 16204)
    local deal = ns.Disenchant.Lines(9104)
    eq(#deal, 2, "a deal gets two tooltip lines")
    check(has(deal[1][1], "Disenchants into") and not has(deal[1][1], "News"), "the first line names the yield")
    eq(deal[2][1], "Under that")
    local dear = ns.Disenchant.Lines(9110)
    eq(#dear, 1, "a piece above the dust gets the yield only")
    eq(ns.Disenchant.Lines(9116), nil)
    eq(ns.Disenchant.Lines(9103), nil)
    local mark = #H.chat
    UI.Show("enchanting"); H.advance(0.2)
    eq(UI.state.tab, "enchanting")
    local page = texts()
    check(has(page, "Enchanting") and not has(page, "New"), "the page is named Enchanting")
    check(has(page, "9104") and not has(page, "9110") and not has(page, "9116"), "the list shows the deal: " .. page:sub(1, 500))
    local opened = say("/dm enchanting")
    eq(UI.state.tab, "enchanting", opened)
    say("/dm open enchanting")
    eq(UI.state.tab, "enchanting")
    check(not has(chatSince(mark), "Window error"), "new page error")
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
    H.advance(3)
    r = T.SellersLookup(7302); check(r.ok, r.reason); H.advance(2)
    s = T.Sellers(7302)
    eq(s.cheapEnd.oneSeller, "yes"); eq(s.cheapEnd.owner, "Eve"); near(s.topShareMin, 0.75); eq(s.top.name, "Fay"); eq(s.concentrated, true)
    -- item lookups
    H.advance(3)
    r = T.SellersLookup(7303); check(r.ok); H.advance(2)
    s = T.Sellers(7303); eq(s.kind, "item"); eq(s.units, 2); eq(s.cheapEnd.oneSeller, "yes", "one unit is the cheapest 15%: one seller"); eq(s.cheapEnd.owner, "Gus")
    -- incomplete answer: exactly one extra request, and only then
    H.advance(3)
    r = T.SellersLookup(7305); check(r.ok); H.advance(1.6)
    eq(calls.more, 1, "one 'more results' request"); eq(T.SellersState().pending, true)
    H.advance(1.2)
    eq(T.SellersState().pending, false); eq(T.Sellers(7305).complete, true)
    -- no answer: times out, the lookup is released
    H.advance(3)
    local before = calls.search
    r = T.SellersLookup(7304); check(r.ok); eq(calls.search, before + 1)
    H.advance(21)
    eq(T.SellersState().pending, false); eq(T.Sellers(7304).reasonKey, "nodata")
    -- scan running blocks it
    H.advance(3)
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
    H.advance(3)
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
    H.close_ah(); H.advance(3)
    local AHG = G.C_AuctionHouse
    local q0 = H.ah.ownedQueries
    eq(T.I.RequestOwned(), false, "nothing is asked with the auction house closed"); eq(T.RefreshOwned(0), false)
    H.advance(2); eq(H.ah.ownedQueries, q0)
    H.ah.owned = {}
    H.open_ah(); H.advance(2)
    eq(H.ah.ownedQueries, q0 + 1, "opening the auction house asks for your auctions, once")
    -- a post is followed by a request, and several posts in a row do not flood the house
    H.advance(3)
    local q1 = H.ah.ownedQueries
    H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 1); H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 2); H.fire_event("AUCTION_HOUSE_AUCTION_CREATED", 3)
    H.advance(2)
    eq(H.ah.ownedQueries, q1 + 1, "three posts, one request so far")
    H.advance(3)
    check(H.ah.ownedQueries <= q1 + 2, "and at most one more behind it")
    -- never during a scan, never while throttled: it waits
    H.advance(3)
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
    H.advance(3)
    local q3 = H.ah.ownedQueries
    r = T.CancelNow(7801, { confirmed = true })
    eq(r.ok, false); eq(r.reasonKey, "notloaded"); reasons_ok(ns, r)
    eq(#H.ah.cancels, 0, "nothing is sent for an auction the house has not loaded")
    H.advance(1)
    eq(H.ah.ownedQueries, q3 + 1, "and the list is asked for")
    AHG.GetNumOwnedAuctions, AHG.HasFullOwnedAuctionResults = saveNum, saveFull
    H.advance(3)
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
    H.advance(3)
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
    eq(c.action, "search"); check(has(c.sentence, "All 5 cost"), c.sentence or "")
    check(c.all and c.all.units == 5 and c.all.cost == 650 and c.all.top == 130, "the all-levels price of what is left")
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
    -- 2.7.1: a quote dearer than the search but within the cap is HELD, and the button says how far it moved
    eq(m.cancel, cancel0, "a drifted quote within the cap is held"); c = T.BuyCheck()
    eq(c.action, "confirm"); eq(c.cost, 750); check(has(c.label, "+15.4%"), c.label or "")
    check(has(c.sentence, "moved since the search"), c.sentence or "")
    -- a Confirm for a revision other than the one on screen is refused; the house re-quoting a held price updates it
    eq(T.BuyStep(c.rev + 1).reasonKey, "quotechanged"); eq(m.confirm, 1)
    H.fire_event("COMMODITY_PRICE_UPDATED", 160, 800)
    local c2 = T.BuyCheck(); eq(c2.cost, 800, "a re-quote replaces the held price"); eq(c2.rev, c.rev + 1)
    eq(T.BuyStep(c2.rev).reasonKey, "quotechanged", "too soon after the price changed"); eq(m.confirm, 1)
    H.fire_event("COMMODITY_PRICE_UPDATED", 300, 1500)
    eq(T.BuyCheck().action ~= "confirm", true, "a re-quote over the cap lets the price go"); eq(m.cancel, cancel0 + 1)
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

    -- 2.7.1 Buy all (the silk case): 200 wanted at a cap of 189, only 60 listed under it. The panel prices all
    -- 200 across levels; one click asks for all of them; the line's cap is not changed.
    book[8806] = { kind = "commodity", rows = { { 175, 60 }, { 199, 100 }, { 200, 5000 } } }
    T.BuyStart({ lines = { { id = 8806, qty = 200, max = 189 } } }); H.advance(2.5)
    c = T.BuyCheck()
    eq(c.action, "buy"); eq(c.qty, 60); eq(c.cost, 10500)
    check(c.all and c.all.units == 200 and c.all.cost == 60 * 175 + 100 * 199 + 40 * 200 and c.all.top == 200, "all 200 across levels")
    check(has(c.sentence, "Only 60 of 200") and has(c.sentence, "Buy all"), c.sentence or "")
    local start0, confirm0 = m.start, m.confirm
    ns.UI.PaintBuy()
    local allBtn
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "buy:all" and w.label then allBtn = w end
    end
    check(allBtn ~= nil, "the panel shows Buy all")
    check(has(allBtn.label:GetText(), "All 200"), allBtn.label:GetText())
    allBtn:Click(); eq(m.start, start0 + 1, "one click asks the price of all 200")
    H.advance(1)
    c = T.BuyCheck(); eq(c.action, "confirm"); eq(c.qty, 200); eq(c.cost, 38400)
    eq(T.BuyState().lines[1].max, 189, "Buy all leaves the line's cap alone")
    eq(T.BuyStep(c.rev).reasonKey, "quotechanged", "a click 0.5s after the quote arrived is not a confirm"); eq(m.confirm, confirm0)
    H.advance(0.5)
    r = T.BuyStep(c.rev); check(r.ok and r.sent, r.reason); eq(m.confirm, confirm0 + 1)
    H.advance(1)
    eq(T.BuyState().lines[1].bought, 200); eq(T.BuyCheck().action, "done")
    -- a Buy all quote over its budget (the search's total + 2%) is let go
    book[8806] = { kind = "commodity", rows = { { 175, 60 }, { 199, 5000 } } }
    T.BuyStart({ lines = { { id = 8806, qty = 100, max = 189 } } }); H.advance(2.5)
    c = T.BuyCheck(); check(c.all and c.all.cost == 60 * 175 + 40 * 199, "all 100")
    book[8806].rows[1][2] = 0; table.remove(book[8806].rows, 1)   -- the cheap units sell before the quote
    local cancel1 = m.cancel
    T.BuyAll(); H.advance(1)
    eq(T.BuyCheck().action ~= "confirm", true, "over the budget: not offered"); eq(m.cancel, cancel1 + 1)
    check(has(T.BuyState().lines[1].note or "", "the search allowed for"), T.BuyState().lines[1].note or "")
    H.advance(3)
    -- a level holding some of our own units: the others at that price are still bought
    book[8807] = { kind = "commodity", rows = { { 100, 10, true }, { 150, 50 } } }
    local saveInfo = AH.GetCommoditySearchResultInfo
    AH.GetCommoditySearchResultInfo = function(id, i)
      local x = saveInfo(id, i)
      if id == 8807 and i == 1 then x.numOwnerItems = 4 end
      return x
    end
    T.BuyStart({ lines = { { id = 8807, qty = 8, max = 120 } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "buy"); eq(c.qty, 6, "10 at the level, 4 of them ours"); eq(c.cost, 600)
    AH.GetCommoditySearchResultInfo = saveInfo
    T.BuyClear()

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

    -- 2.7.2: the answers TradeSkillMaster waits for on this client end a buyout without the gold having to leave first
    local answers = { { "BIDS_UPDATED" }, { "CHAT_MSG_SYSTEM", G.ERR_AUCTION_BID_PLACED },
                      { "AUCTION_HOUSE_SHOW_NOTIFICATION", G.Enum.AuctionHouseNotification.AuctionWon }, { "AUCTION_CANCELED" } }
    for n, ans in ipairs(answers) do
      local id = 8820 + n
      book[id] = { kind = "item", rows = { { 3000, 1 } } }
      T.BuyStart({ lines = { { id = id, qty = 1, max = 4000 } } }); H.advance(2.5)
      c = T.BuyCheck(); eq(c.action, "bid", ans[1])
      m.bidSilent = true
      local money1 = H.player.money
      T.BuyStep(); H.advance(0.5)
      eq(I.BuyBusy(), true, "waiting for " .. ans[1])
      if ans[1] == "AUCTION_CANCELED" then
        H.fire_event("AUCTION_CANCELED", 777)   -- one of our own auctions sold meanwhile: not the answer
        eq(I.BuyBusy(), true, "another auction's AUCTION_CANCELED is not the answer")
        H.fire_event("AUCTION_CANCELED", c.auction)
      else
        H.fire_event(ans[1], ans[2])
      end
      m.bidSilent = false
      eq(I.BuyBusy(), false, ans[1] .. " ends the buyout"); eq(T.BuyState().lines[1].bought, 1, ans[1] .. " counts it")
      eq(H.player.money, money1)
      H.advance(1)
    end
    -- the house's refusal line ends a buyout at once, without the grace wait; another error line still waits
    book[8830] = { kind = "item", rows = { { 3000, 1 }, { 3100, 1 } } }
    T.BuyStart({ lines = { { id = 8830, qty = 1, max = 4000 } } }); H.advance(2.5)
    m.bidSilent = true
    T.BuyStep(); H.advance(0.3)
    H.fire_event("UI_ERROR_MESSAGE", 0, G.ERR_ITEM_NOT_FOUND)
    m.bidSilent = false
    eq(I.BuyBusy(), false, "a refusal line ends the buyout at once")
    s = T.BuyState(); eq(s.lines[1].bought, 0); check(has(s.lines[1].note or "", "refused"), s.lines[1].note or "")
    H.advance(3)
    T.BuyClear()

    -- 2.7.2: a held commodity price lasts as long as the house says (GetQuoteDurationRemaining), less a second
    book[8831] = { kind = "commodity", rows = { { 100, 50 } } }
    local houseLeft = 10
    AH.GetQuoteDurationRemaining = function() return houseLeft end
    local cancelQ = m.cancel
    T.BuyStart({ lines = { { id = 8831, qty = 5, max = 200 } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "buy"); T.BuyStep(); H.advance(1)
    c = T.BuyCheck(); eq(c.action, "confirm"); check(has(c.sentence, "holds this price for 8s more"), c.sentence or "")
    check(T.BuyState().quote.houseLeft == 10, "the state carries what the house said")
    H.advance(7); eq(T.BuyCheck().action, "confirm", "still held before the house's time runs out"); eq(m.cancel, cancelQ)
    H.advance(2); eq(m.cancel, cancelQ + 1, "let go a second before the house's hold ends, not after 30s")
    -- a re-quote that comes with a fresh hold time moves the expiry
    H.advance(3)
    c = T.BuyCheck(); if c.action == "search" then T.BuyStep(); H.advance(2.5) end
    T.BuyStep(); H.advance(1); eq(T.BuyCheck().action, "confirm")
    H.advance(3)
    H.fire_event("COMMODITY_PRICE_UPDATED", 100, 500)
    H.advance(5); eq(T.BuyCheck().action, "confirm", "a re-quote with a fresh hold time is held longer"); eq(m.cancel, cancelQ + 1)
    H.advance(5); eq(m.cancel, cancelQ + 2, "and let go when that runs out")
    -- a house that says more than BUY_QUOTE_KEEP_MAX is held no longer than that
    houseLeft = 600
    H.advance(3)
    c = T.BuyCheck(); if c.action == "search" then T.BuyStep(); H.advance(2.5) end
    T.BuyStep(); H.advance(1); eq(T.BuyCheck().action, "confirm")
    H.advance(58); eq(T.BuyCheck().action, "confirm"); H.advance(2); eq(m.cancel, cancelQ + 3, "never held past 60s")
    AH.GetQuoteDurationRemaining = nil
    H.advance(3)
    T.BuyClear()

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
    H.advance(0.5)   -- the Confirm guard: a person reads the price first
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
    T.BuyPanelShown(true)
    -- 2.14.0: a floor keeps one price level. Cheaper rows, our own rows, other versions, gold and Confirm still hold.
    book[8840] = { kind = "commodity", rows = { { 100, 10 }, { 115, 12, true }, { 115, 8 }, { 130, 20 } } }
    T.BuyStart({ lines = { { id = 8840, qty = 8, max = 115, min = 115 } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "buy"); eq(c.qty, 8, "the other sellers at 115, not the cheaper 10 and not ours"); eq(c.cost, 115 * 8)
    check(has(c.sentence, "Only listings at"), c.sentence or "")
    local cancelF = m.cancel
    local confirmF = m.confirm
    T.BuyStep(); H.advance(1)
    eq(m.confirm, confirmF, "a quote filled from cheaper listings is not a confirm")
    eq(m.cancel, cancelF + 1, "that quote is let go")
    check(has(T.BuyState().lines[1].note or "", "cheaper listings"), T.BuyState().lines[1].note or "")
    book[8841] = { kind = "commodity", rows = { { 115, 8 }, { 130, 40 } } }
    T.BuyStart({ lines = { { id = 8841, qty = 8, max = 115, min = 115 } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "buy"); eq(c.qty, 8); eq(c.cost, 920)
    local goldF = H.player.money
    H.player.money = 100
    eq(T.BuyCheck().reasonKey, "nogold")
    H.player.money = goldF
    confirmF = m.confirm
    T.BuyStep(); H.advance(1)
    c = T.BuyCheck(); eq(c.action, "confirm"); eq(c.cost, 920); eq(m.confirm, confirmF, "Confirm is still a second click")
    eq(T.BuyStep(c.rev).reasonKey, "quotechanged", "the guard still refuses an immediate confirm")
    H.advance(0.7)
    c = T.BuyCheck(); eq(c.action, "confirm")
    T.BuyStep(c.rev); H.advance(1)
    eq(T.BuyState().lines[1].bought, 8)
    book[8843] = { kind = "item", rows = { { 3000, 1 }, { 5000, 1 }, { 5000, 1, true } } }
    T.BuyStart({ lines = { { id = 8843, qty = 1, max = 5000, min = 5000 } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "bid"); eq(c.auction, 88432, "the 5000 that is not ours, not the cheaper 3000"); eq(c.cost, 5000)
    book[8842] = { kind = "item", rows = { { 3000, 1, false, ring(8842, 12751, "Monkey") }, { 5000, 1, false, ring(8842, 12723, "Boar") }, { 4000, 1, false, ring(8842, 12723, "Boar") } } }
    T.BuyStart({ lines = { { id = 8842, qty = 1, max = 5000, min = 5000, vkey = "12723", vname = "Ring of the Boar" } } }); H.advance(2.5)
    c = T.BuyCheck(); eq(c.action, "bid"); eq(c.auction, 88422, "the Boar at 5000, not the cheaper Boar and not the Monkey")
    T.BuyClear(); ns.UI.HideBuy()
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

  step("2.8.0 farming: a list from Polestar's sources, Farm opens its guide, no Polestar no harm", function()
    env.wipe()
    env.build(8901, { levels = { { 5000, 20 } }, listings = 10 })    -- a boar drop
    env.build(8902, { levels = { { 300, 100 } }, listings = 20 })    -- a herb
    env.build(8903, { levels = { { 9000, 5 } }, listings = 5 })      -- sold by a vendor only
    env.build(8904, { levels = { { 20000, 5 } }, listings = 5 })     -- dropped by a mob far above us
    env.commit()
    -- without Polestar every farming call refuses with a reason, and the page and the card still paint
    eq(T.FarmCheck().reasonKey, "nopolestar"); eq(T.FarmList().reasonKey, "nopolestar")
    reasons_ok(ns, T.Farm(8901)); reasons_ok(ns, T.FarmSources(8901))
    ns.UI.Show("farm"); H.advance(0.3)
    ns.UI.ShowItem(8901); H.advance(0.2)
    eq(#ns.errors, 0, "no errors without Polestar: " .. table.concat(ns.errors, "; "))
    ns.UI.Hide()

    local guides, lookupOn, guideFail, tabs = {}, true, nil, {}
    local codex = { [8901] = { sources = { { type = "vendor" }, { type = "drop" } } }, [8902] = { sources = { { type = "object" } } },
                    [8903] = { sources = { { type = "vendor" } } }, [8904] = { sources = { { type = "drop" } } } }
    local src = {
      [8901] = { { type = "vendor", label = "Trader", effort = 0, available = true, guideable = true },
                 { type = "drop", label = "Boar", zone = "Elwynn Forest", chance = 25, effort = 120, available = true, guideable = true } },
      [8902] = { { type = "object", label = "Peacebloom", zone = "Teldrassil", chance = 50, effort = 240, available = true, guideable = true } },
      [8903] = { { type = "vendor", label = "Trader", effort = 0, available = true, guideable = true } },
      [8904] = { { type = "drop", label = "Ogre", zone = "Arathi Highlands", chance = 50, effort = 60, available = false, whyText = "Level 40", guideable = true } },
    }
    rawset(G, "Polestar", {
      Get = function(k) if k == "lookup.enabled" then return lookupOn end end,
      Codex = { Item = function(id) return codex[id] end },
      Lookup = {
        Sources = function(kind, id) check(kind == "item", "Sources kind"); return src[id] or {} end,
        Guide = function(kind, id, index)
          if guideFail == "raise" then error("boom") end
          if guideFail then return nil, guideFail end
          guides[#guides + 1] = { id = id, index = index }
          local gid, open = "lookup/item/" .. id, false
          for _, t in ipairs(tabs) do if t == gid then open = true end end
          if not open then tabs[#tabs + 1] = gid end
          return gid
        end,
      },
      Engine = {
        TabLiveSteps = function() local out = {} for i, t in ipairs(tabs) do out[i] = { guide = { id = t } } end return out end,
        CloseTab = function(i, quiet) check(quiet == true, "a farm tab is closed quietly"); table.remove(tabs, i) end,
      },
    })
    eq(T.FarmCheck().ok, true)
    local r = T.FarmList()
    check(r.ok, r.reason)
    H.advance(1)
    r = T.FarmList()
    eq(r.working, false, "read in the background")
    eq(#r.rows, 2, "the boar drop and the herb; never the vendor item, nor a mob out of reach")
    eq(r.rows[1].id, 8901); eq(r.rows[1].src.label, "Boar", "the farm source, not the vendor Polestar lists first")
    eq(math.floor(r.rows[1].units + 0.5), 30, "3600 / 120s"); eq(r.rows[1].gold, r.rows[1].net * r.rows[1].units)
    eq(r.rows[2].id, 8902)
    local g = T.FarmList({ kind = "object" }); eq(#g.rows, 1); eq(g.rows[1].id, 8902, "gathering only")
    local all = T.FarmList({ reach = false }); eq(#all.rows, 3); eq(all.rows[1].id, 8904, "out of reach is listed when asked")
    eq(all.rows[1].src.available, false)
    local fs_ = T.FarmSources(8901); eq(#fs_.rows, 1); eq(fs_.rows[1].label, "Boar")
    -- Farm: the guide to the best farm source, by its place in Polestar's own ranking
    local f = T.Farm(8901); check(f.ok, f.reason); eq(guides[#guides].id, 8901); eq(guides[#guides].index, 2)
    f = T.Farm(8901, { type = "drop", label = "Boar", zone = "Elwynn Forest" }); eq(guides[#guides].index, 2, "a picked source")
    f = T.Farm(8903); check(f.ok, f.reason); eq(guides[#guides].index, nil, "no farm source: Polestar's own best source")
    f = T.Farm(8904); eq(guides[#guides].index, nil, "an unreachable farm source is not forced on the guide")
    -- 2.8.1: one farm tab. The last one this addon opened goes when a guide to another item opens; the player's own
    -- tabs (a leveling guide, a lookup they opened themselves) are never touched
    for k in pairs(tabs) do tabs[k] = nil end
    tabs[1], tabs[2] = "guides/leveling", "lookup/item/7777"
    T.Farm(8901); T.Farm(8902)
    seq(tabs, { "guides/leveling", "lookup/item/7777", "lookup/item/8902" }, "the farm tab replaced, the player's tabs kept")
    T.Farm(8902); eq(#tabs, 3, "the same item: Polestar reloads it in its own tab")
    table.remove(tabs, 3)   -- the player closed it
    T.Farm(8901)
    seq(tabs, { "guides/leveling", "lookup/item/7777", "lookup/item/8901" }, "a farm tab the player closed is not looked for")
    local n0 = #guides
    guideFail = "tabs"; eq(T.Farm(8901).reasonKey, "farmtabs")
    guideFail = "nosource"; eq(T.Farm(8901).reasonKey, "nofarm")
    guideFail = "missing"; eq(T.Farm(8901).reasonKey, "nocodex")
    guideFail = "raise"; eq(T.Farm(8901).reasonKey, "farmerror")
    guideFail = nil
    lookupOn = false
    eq(T.Farm(8901).reasonKey, "farmoff"); eq(T.FarmList().reasonKey, "farmoff"); eq(#guides, n0, "nothing asked of Polestar while its Lookup is off")
    lookupOn = true
    -- the page lists the rows; the card's Farm button and the page's Farm button open guides
    ns.UI.Show("farm"); H.advance(0.3)
    local bits = {}
    for _, w in ipairs(H.widgets) do
      if w.__.type == "FontString" and w:IsVisible() then
        local tx = w:GetText()
        if tx and tx ~= "" then bits[#bits + 1] = H.stripColor(tx) end
      end
    end
    local page = table.concat(bits, "\n")
    check(has(page, "Boar") and has(page, "Peacebloom") and has(page, "worth farming"), "the Farming page shows the rows: " .. page:sub(1, 300))
    ns.UI.ShowItem(8902); H.advance(0.2)
    local clicked = 0
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "farm:farm" and not w.disabled then w:Click(); clicked = clicked + 1 end
    end
    check(clicked >= 1, "a Farm button is on screen"); eq(#guides, n0 + clicked, "each Farm click opens a guide")
    ns.UI.Hide()
    check(has(say("/dm farm"), "Boar"), "/dm farm lists the best items")
    say("/dm farm 8902"); eq(guides[#guides].id, 8902, "/dm farm <item> opens its guide")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
    rawset(G, "Polestar", nil)
  end)

  step("2.8.1 /dm perf: frame times, the game's profiler for Polestar and us, runs kept and compared", function()
    local A = G.C_AddOns
    local savedNum, savedInfo = A.GetNumAddOns, A.GetAddOnInfo
    local names = { "Polestar", "Polestar_Nav", "DecadesMarket", "Auctionator" }
    A.GetNumAddOns = function() return #names end
    A.GetAddOnInfo = function(i) return names[i] end
    H.addons_loaded.Polestar, H.addons_loaded.Polestar_Nav, H.addons_loaded.DecadesMarket = true, true, true
    local cost, over = { Polestar = 1.5, Polestar_Nav = 0.5, DecadesMarket = 0.2 }, { Polestar = 10 }
    G.Enum.AddOnProfilerMetric = { RecentAverageTime = 1, CountTimeOver10Ms = 2, CountTimeOver50Ms = 3 }
    rawset(G, "C_AddOnProfiler", {
      GetAddOnMetric = function(name, m) if m == 1 then return cost[name] or 0 elseif m == 2 then return over[name] or 0 end return 0 end,
      GetOverallMetric = function(m) return m == 1 and 2.5 or 0 end,
      GetApplicationMetric = function(m) return m == 1 and 12 or 0 end,
    })
    rawset(G, "UpdateAddOnMemoryUsage", function() end)
    rawset(G, "GetAddOnMemoryUsage", function(name) return name == "Polestar" and 80 * 1024 or 1024 end)
    say("/dm perf clear")
    check(has(say("/dm perf stop"), "No perf run"), "stop with nothing running says so")
    local w0 = #H.widgets
    check(has(say("/dm perf start before"), "started"), "a run starts")
    eq(T.PerfStart().reasonKey, "perfrunning"); reasons_ok(ns, T.PerfStart())
    local drv
    for i = w0 + 1, #H.widgets do
      local w = H.widgets[i]
      if w.__.scripts and w.__.scripts.OnUpdate then drv = w end
    end
    check(drv, "the frame timer")
    local function frames(n, sec) for _ = 1, n do drv.__.scripts.OnUpdate(drv, sec) end end
    local function play(seconds, hitches)
      frames(3, 1)   -- the first frames carry the memory read and are not counted
      for _ = 1, seconds do frames(60, 1 / 60); H.advance(1) end
      frames(hitches, 0.06)
    end
    play(60, 2)
    over.Polestar = 14
    local r = T.PerfStop("asked")
    check(r.fps > 55 and r.fps < 62, "about 60 frames a second, got " .. tostring(r.fps))
    eq(r.hitch, 2); eq(r.big, 0); eq(r.worst, 60)
    check(math.abs(r.polestar.avg - 2.0) < 0.01, "Polestar's parts together: 1.5 + 0.5 ms a frame, got " .. tostring(r.polestar.avg))
    eq(r.polestar.o10, 4, "frames over 10 ms during the run, not since login")
    check(math.abs(r.polestar.mem - 81) < 0.01, "Polestar's memory, MB")
    local mine
    for _, a in ipairs(r.addons) do if a.name == "DecadesMarket" then mine = a end end
    check(mine and math.abs(mine.avg - 0.2) < 0.01, "this addon's own share")
    -- an "after" run with Polestar lighter, then the comparison
    cost.Polestar = 0.7
    say("/dm perf start after")
    for i = w0 + 1, #H.widgets do local w = H.widgets[i]; if w.__.scripts and w.__.scripts.OnUpdate then drv = w end end
    play(60, 0)
    local out = say("/dm perf stop")
    check(has(out, "Polestar (all parts)") and has(out, "hitches"), "the summary: " .. out)
    out = say("/dm perf report")
    check(has(out, "Polestar ms a frame") and has(out, "better"), "the comparison: " .. out)
    eq(#T.PerfRuns(), 2); check(has(say("/dm perf list"), "#2"), "the kept runs")
    -- without the game's profiler: frame times and memory only
    rawset(G, "C_AddOnProfiler", nil)
    check(has(say("/dm perf start plain"), "frame times and memory only"), "said at the start")
    play(10, 0)
    out = say("/dm perf stop")
    check(has(out, "not available"), "and in the summary: " .. out)
    say("/dm perf clear"); eq(#T.PerfRuns(), 0)
    A.GetNumAddOns, A.GetAddOnInfo = savedNum, savedInfo
    H.addons_loaded.Polestar, H.addons_loaded.Polestar_Nav = nil, nil
    G.Enum.AddOnProfilerMetric = nil
    rawset(G, "UpdateAddOnMemoryUsage", nil); rawset(G, "GetAddOnMemoryUsage", nil)
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.9.0 TSM items 4-6
  step("2.9.0 every auction-house request: foreign requests hold the gates, the search budget, 5s timeouts, sold notices", function()
    env.wipe()
    local I, K = T.I, T.K
    local AH = G.C_AuctionHouse
    local NAMES = { "MakeItemKey", "SendSearchQuery", "GetNumCommoditySearchResults", "GetCommoditySearchResultInfo", "HasFullCommoditySearchResults",
      "GetNumItemSearchResults", "GetItemSearchResultInfo", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "CancelCommoditiesPurchase",
      "PlaceBid", "PostItem", "QueryOwnedAuctions", "RequestMoreCommoditySearchResults" }
    local saved = {}
    for _, k in ipairs(NAMES) do saved[k] = AH[k] end
    local m = { search = 0, owned = 0, answer = true }
    AH.MakeItemKey = function(id) return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end
    AH.SendSearchQuery = function(key)
      m.search = m.search + 1
      if m.answer then C_Timer.After(0.2, function() H.fire_event("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID) end) end
    end
    AH.GetNumCommoditySearchResults = function() return m.answer and 1 or 0 end
    AH.GetCommoditySearchResultInfo = function() return { unitPrice = 100, quantity = 5, auctionID = 901, containsOwnerItem = false, owners = {}, totalNumberOfOwners = 1 } end
    AH.HasFullCommoditySearchResults = function() return true end
    AH.GetNumItemSearchResults = function() return 0 end
    AH.GetItemSearchResultInfo = function() return nil end
    AH.StartCommoditiesPurchase = function() end
    AH.ConfirmCommoditiesPurchase = function() end
    AH.CancelCommoditiesPurchase = function() end
    AH.PlaceBid = function() end
    AH.PostItem = function() end
    AH.RequestMoreCommoditySearchResults = nil
    local ownedOrig = AH.QueryOwnedAuctions
    AH.QueryOwnedAuctions = function(...) m.owned = m.owned + 1; if ownedOrig then return ownedOrig(...) end end
    I.AHWatchInstall()
    I.AHWatchReset()
    check(I.AHHooked() >= 8, "the requests are hooked: " .. tostring(I.AHHooked()))
    H.ah.throttleReady = true
    H.player.money = 10000000
    T.BuyPanelShown(false)
    H.open_ah(); H.advance(4)
    T.BuyStart({ title = "watch", lines = { { id = 8811, qty = 5, max = 200 } } })

    -- our own calls never hold our gates
    AH.PostItem()
    eq(I.ForeignPending(), nil, "our own request is not foreign")
    eq(T.BuyCheck().action, "search")

    -- another addon's PostItem holds every gate for FOREIGN_WAIT seconds, and is named
    G.SetTestStack("Interface/AddOns/Auctionator/Source/Selling/Post.lua:88: in function 'Post'\nInterface/AddOns/Auctionator/Source/x.lua:3: in function")
    AH.PostItem()
    G.SetTestStack()
    local f = I.ForeignPending()
    check(f and f.who == "Auctionator" and f.api == "PostItem", "the foreign request and its addon")
    local c = T.BuyCheck()
    eq(c.reasonKey, "foreign"); check(has(c.reason, "Auctionator"), c.reason); reasons_ok(ns, c)
    eq(T.SellersCanLookup(8811).reasonKey, "foreign", "no seller lookup meanwhile")
    eq(T.CancelCheck(1, { confirmed = true }).reasonKey, "foreign", "no cancel meanwhile")
    local okScan, why = ns.Scan.Start(true); eq(okScan, false); eq(why, "foreign", "no scan meanwhile")
    check(has(say("/dm ahwatch"), "Auctionator"), "/dm ahwatch names it")
    -- an answer frees the gates at once
    H.fire_event("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED")
    eq(I.ForeignPending(), nil, "answered")
    -- unanswered, it ages out
    G.SetTestStack("Interface/AddOns/Blizzard_AuctionHouseUI/Shared/Blizzard_AuctionHouseFrame.lua:12: in function")
    AH.PostItem()
    G.SetTestStack()
    eq(I.WhoText(I.ForeignPending().who), "the game's auction-house frame")
    -- the watchdog names whose request got no reply
    H.fire_event("AUCTION_HOUSE_THROTTLED_MESSAGE_SENT")
    H.advance(K.FOREIGN_WAIT + 0.5)
    eq(I.ForeignPending(), nil, "a foreign request only holds the gates for a few seconds")
    eq(T.BuyCheck().action, "search")
    H.advance(15)
    local stuck = I.HouseStuck()
    check(stuck and has(stuck.what or "", "game's auction-house frame's PostItem"), "the stuck request is named: " .. tostring(stuck and stuck.what))
    H.fire_event("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED")
    eq(I.HouseStuck(), nil)

    -- the search budget: anyone's searches count; at SEARCH_MAX the next one waits for the window to move
    I.AHWatchReset()
    m.answer = false
    for _ = 1, K.SEARCH_MAX - 1 do AH.SendSearchQuery({ itemID = 1 }) end
    eq((I.SearchBudget()), 1)
    H.advance(10)
    AH.SendSearchQuery({ itemID = 1 })
    local left, wait = I.SearchBudget()
    eq(left, 0); check(wait > 49 and wait <= 50, "the next slot frees when the oldest search is a minute old: " .. wait)
    c = T.BuyCheck()
    eq(c.reasonKey, "searchlimit", "the Buy panel does not search"); reasons_ok(ns, c)
    eq(T.BuyStep().reasonKey, "searchlimit"); eq(m.search, K.SEARCH_MAX, "and sends nothing")
    H.advance(10)
    eq(T.SellersCanLookup(8811).reasonKey, "searchlimit", "nor the seller lookup")
    H.advance(41)
    check((I.SearchBudget()) > 0, "the window moved")
    eq(T.BuyCheck().action, "search")

    -- a search unanswered times out after BUY_SEARCH_TIMEOUT (5s), and a database-error line gives it 1s more
    eq(K.BUY_SEARCH_TIMEOUT, 5); eq(K.SELLER_TIMEOUT, 5)
    local r = T.BuyStep(); check(r.ok and r.sent, r.reason)
    H.advance(4.8); check(T.BuyState().flight, "still waiting at 4.8s")
    H.advance(0.4); eq(T.BuyState().flight, nil, "given up at 5s, not 15")
    r = T.BuyStep(); check(r.ok and r.sent, r.reason)
    H.advance(3)
    H.fire_event("UI_ERROR_MESSAGE", 0, G.ERR_AUCTION_DATABASE_ERROR)
    H.advance(2.5); check(T.BuyState().flight, "a database error is not a failure: still waiting at 5.5s")
    H.advance(0.7); eq(T.BuyState().flight, nil, "given up at 6s")
    H.advance(3)
    r = T.SellersLookup(8811); check(r.ok and r.pending, r.reason)
    H.advance(4.8); eq(T.SellersState().pending, true)
    H.advance(0.4); eq(T.SellersState().pending, false, "the seller lookup gives up at 5s")
    -- a search that is answered is read normally
    m.answer = true
    H.advance(3)
    r = T.BuyStep(); check(r.ok and r.sent, r.reason)
    H.advance(1)
    eq(T.BuyCheck().action, "buy", "the answer arrived")

    -- a cancel in flight holds the Buy panel (its AUCTION_CANCELED would read as a buyout's answer), and the reverse
    I.MarkCancelSent(987001)
    eq(T.BuyCheck().reasonKey, "cancelling"); reasons_ok(ns, T.BuyCheck())
    H.fire_event("AUCTION_CANCELED", 987001)
    check(T.BuyCheck().ok, "the cancel's answer frees it")
    I.MarkCancelSent(987002)
    H.advance(K.CANCEL_PENDING_SECONDS + 1)
    check(T.BuyCheck().ok, "an unconfirmed cancel stops holding it after CANCEL_PENDING_SECONDS")

    -- sold notices: one owned-auctions request per burst, a chat line only with /dm notices on
    H.advance(5)
    local o0 = m.owned
    local N = G.Enum.AuctionHouseNotification
    local mark = #H.chat
    for _ = 1, 4 do H.fire_event("AUCTION_HOUSE_SHOW_NOTIFICATION", N.AuctionSold, "Linen Cloth") end
    H.advance(K.NOTICE_GAP + 0.5)
    eq(m.owned - o0, 1, "a burst of sold notices asks for your auctions once")
    check(not has(H.stripColor(chatSince(mark)), "Sold: Linen Cloth"), "no chat line by default")
    check(has(say("/dm notices on"), "on"), "notices turned on")
    eq(T.Setting("auctionNotices"), true)
    mark = #H.chat
    H.fire_event("AUCTION_HOUSE_SHOW_NOTIFICATION", N.AuctionExpired, "Copper Ore")
    check(has(H.stripColor(chatSince(mark)), "Expired: Copper Ore"), "the chat line once turned on")
    say("/dm notices off")
    eq(T.Setting("auctionNotices"), false)
    H.advance(K.OWNED_QUERY_GAP + 2)

    T.BuyClear()
    for _, k in ipairs(NAMES) do AH[k] = saved[k] end
    H.close_ah(); H.advance(1)
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.10.0 Live Sniper
  step("2.10.0 Live Sniper: browse sweeps, a confirm search, live rows, stands aside, auto scan, closed house", function()
    local UI = ns.UI
    env.wipe()
    local I, K = T.I, T.K
    local AH = G.C_AuctionHouse
    local NAMES = { "MakeItemKey", "SendSearchQuery", "GetNumCommoditySearchResults", "GetCommoditySearchResultInfo", "HasFullCommoditySearchResults",
      "GetNumItemSearchResults", "GetItemSearchResultInfo", "SendBrowseQuery", "GetBrowseResults", "HasFullBrowseResults", "RequestMoreBrowseResults" }
    local saved = {}
    for _, k in ipairs(NAMES) do saved[k] = AH[k] end
    local days = { { 1, 10000, 160 }, { 2, 10000, 160 }, { 3, 10000, 160 } }
    -- 8003: nothing cheap in the scan (so the scan's Sniper list has no row for it), market 10000, buy up to 7600
    env.build(8003, { hist = days, listings = 12, sr = sr(3, 10, 5),
      levels = { { 10000, 30 }, { 10100, 30 }, { 10200, 30 }, { 10300, 30 }, { 10400, 30 } } })
    env.build(8010, { hist = days, listings = 12, levels = { { 1000, 10 }, { 1010, 10 }, { 1020, 10 } } })
    env.commit(0.5)
    ns.db.scan = ns.db.scan or {}
    ns.db.scan.last = time()   -- the 15 minute limit is running: no automatic scan yet
    eq(#T.Sniper().rows, 0, "the scan shows no snipe")

    local m = { browse = 0, more = 0, search = 0, delay = 0.1, cheap = false, page = 0 }
    local function key(id) return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end
    local shown = {}
    AH.MakeItemKey = key
    AH.SendBrowseQuery = function(q)
      m.browse = m.browse + 1; m.page = 1; m.query = q
      shown = { { itemKey = key(8010), minPrice = 1000, totalQuantity = 30 } }
      C_Timer.After(m.delay, function() H.fire_event("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED") end)
    end
    AH.RequestMoreBrowseResults = function()
      m.more = m.more + 1; m.page = 2
      shown[#shown + 1] = { itemKey = key(8003), minPrice = m.floor8003 or (m.cheap and 6000 or 10000), totalQuantity = 159 }
      C_Timer.After(m.delay, function() H.fire_event("AUCTION_HOUSE_BROWSE_RESULTS_ADDED") end)
    end
    AH.GetBrowseResults = function() return shown end
    AH.HasFullBrowseResults = function() return m.page >= 2 end
    AH.SendSearchQuery = function(k)
      m.search = m.search + 1; m.searched = k.itemID
      C_Timer.After(0.1, function() H.fire_event("COMMODITY_SEARCH_RESULTS_UPDATED", k.itemID) end)
    end
    local book
    book = { { unitPrice = 6000, quantity = 5, auctionID = 1 }, { unitPrice = 6500, quantity = 4, auctionID = 2 }, { unitPrice = 10000, quantity = 30, auctionID = 3 } }
    AH.GetNumCommoditySearchResults = function(id) return id == 8003 and #(m.book or book) or 0 end
    AH.GetCommoditySearchResultInfo = function(id, i) return (m.book or book)[i] end
    AH.HasFullCommoditySearchResults = function() return true end
    AH.GetNumItemSearchResults = function() return 0 end
    I.AHWatchInstall(); I.AHWatchReset()
    H.ah.throttleReady = true
    T.BuyPanelShown(false)
    T.BuyClear()

    -- closed house: on, but nothing is sent
    eq(T.LiveState().on, false)
    local r = T.LiveSet(true); check(r.ok, "turned on")
    eq(T.Setting("liveSniper"), true, "kept in the settings")
    H.advance(2)
    eq(m.browse, 0, "nothing is sent with the house closed")
    eq(T.LiveState().why, "ahclosed")

    -- open: one sweep of two pages, an empty search, sorted by price
    local s0 = #H.sounds
    H.open_ah(); H.advance(1.05)
    eq(m.browse, 1, "the house opened: a sweep")
    eq(m.query.searchString, ""); check(m.query.sorts and m.query.sorts[1], "sorted")
    -- while the browse request waits, the other gates wait for it too
    local f = I.ForeignPending()
    check(f and f.live and f.api == "SendBrowseQuery", "our sweep holds the gates while it waits")
    eq(I.WhoText(f.who), "Live Sniper's sweep")
    T.BuyStart({ title = "x", lines = { { id = 8010, qty = 1, max = 2000 } } })
    local c = T.BuyCheck(); eq(c.reasonKey, "foreign", "the Buy panel waits for the sweep"); reasons_ok(ns, c)
    T.BuyClear()
    H.advance(0.5)
    eq(m.more, 1, "the second page was asked for")
    H.advance(1)
    eq(m.search, 0, "2.11.1: the first sweep only records each item's floor")
    eq(#T.LiveRows(), 0)
    -- new listings land under 8003's floor of 10000
    m.cheap = true
    H.advance(K.LIVE_REST + 1)
    eq(m.search, 1, "8003 just hit under its floor and its buy-up-to price: one confirm search"); eq(m.searched, 8003)
    H.advance(0.5)
    local rows = T.LiveRows()
    eq(#rows, 1, "one live row")
    local x = rows[1]
    eq(x.id, 8003); eq(x.units, 9); eq(x.cost, 56000); eq(x.maxBuy, 7600); eq(x.profit, 29500); eq(x.live, true); eq(x.kind, "commodity")
    check(#H.sounds > s0, "a sound for the new row")
    check(x.flashUntil and x.flashUntil > GetTime(), "highlighted")
    local st = T.LiveState()
    check(st.last and st.last.complete and st.last.pages == 2 and st.last.results == 2, "the sweep's numbers")
    eq(x.oldFloor, 10000, "the row remembers the floor it landed under")
    check(has(H.stripColor(say("/dm live")), "Live Sniper"), "/dm live says the state")

    -- the next sweep sees the same price: no new search, the row stays
    H.advance(K.LIVE_REST + 1.5)
    check(m.browse >= 2, "rested, then swept again: " .. m.browse)
    eq(m.search, 1, "an unchanged price is not searched again")
    eq(#T.LiveRows(), 1)
    -- the cheap listing is gone: the next complete sweep drops the row
    m.cheap = false
    H.advance(K.LIVE_REST + 1.5)
    eq(#T.LiveRows(), 0, "gone from the house, gone from the page")

    -- 2.11.1 a snipe, not a reset: a floor that is already cheap is not a live row, a small undercut of it is not
    -- either (resale is capped at the old floor), and a real new low buys only the new listing
    m.floor8003 = 6000
    m.book = { { unitPrice = 6000, quantity = 5, auctionID = 1 }, { unitPrice = 6500, quantity = 4, auctionID = 2 }, { unitPrice = 10000, quantity = 30, auctionID = 3 } }
    local s1 = m.search
    H.advance(K.LIVE_REST + 1.5)   -- 6000 lands under 10000: a hit again
    eq(m.search, s1 + 1); eq(#T.LiveRows(), 1)
    m.cheap = false; m.floor8003 = 10000
    H.advance(K.LIVE_REST + 1.5)   -- bought out
    eq(#T.LiveRows(), 0)
    -- the cheap lot was there before Live looked: switch off and on, so the first sweep sees 6000 as the floor
    T.LiveSet(false); m.floor8003 = 6000; T.LiveSet(true)
    H.advance(K.LIVE_REST + 2.5)
    local s2 = m.search
    H.advance(K.LIVE_REST + 1.5)
    eq(m.search, s2, "an already cheap floor is not searched"); eq(#T.LiveRows(), 0, "and not shown: that is a reset")
    m.floor8003 = 5900
    m.book = { { unitPrice = 5900, quantity = 2, auctionID = 4 }, { unitPrice = 6000, quantity = 5, auctionID = 1 }, { unitPrice = 6500, quantity = 4, auctionID = 2 } }
    H.advance(K.LIVE_REST + 1.5)
    eq(m.search, s2, "1c under a cheap floor: resale is the old floor, not worth a search"); eq(#T.LiveRows(), 0)
    m.floor8003 = 3000
    m.book = { { unitPrice = 3000, quantity = 2, auctionID = 5 }, { unitPrice = 5900, quantity = 2, auctionID = 4 }, { unitPrice = 6000, quantity = 5, auctionID = 1 } }
    H.advance(K.LIVE_REST + 1.5)
    eq(m.search, s2 + 1, "a real new low is searched")
    local y = T.LiveRows()[1]
    check(y, "a live row for the new low")
    if y then
      eq(y.units, 2, "only the listing that just hit, not the lot under the market price")
      eq(y.cost, 6000); eq(y.oldFloor, 5900); eq(y.resaleUnit, math.floor(5900 * K.AH_CUT)); check(y.maxBuy < 5900, "buy-up-to under the old floor")
    end
    m.floor8003 = 10000; H.advance(K.LIVE_REST + 1.5)   -- back to the old floor for the rest of the step
    m.floor8003, m.book = nil, nil

    -- the Buy panel with a line to buy: Live waits, and sends nothing
    m.cheap = true
    T.BuyPanelShown(true)
    T.BuyStart({ title = "y", lines = { { id = 8010, qty = 1, max = 1 } } })
    H.advance(0.6)
    local before = m.browse
    H.advance(K.LIVE_REST + 2)
    eq(T.LiveState().why, "buypanel"); eq(m.browse, before, "no sweep while the Buy panel has something to buy")
    T.BuyClear(); T.BuyPanelShown(false)
    H.advance(K.LIVE_REST + 2)
    check(m.browse > before, "sweeps again once the panel is done")

    -- the page paints live rows on top with the LIVE flag
    H.advance(K.LIVE_REST + 2)
    UI.Show("sniper"); H.advance(0.2)
    local P = UI.PageOf("sniper")
    check(P and P.rows and P.rows[1] and P.rows[1].live, "the live row is first on the page")
    check(P.live.label:GetText() == "Live: on", "the button says on")

    -- the 15 minute limit runs out: a scan starts by itself, quietly
    local mark = #H.chat
    ns.db.scan.last = time() - 16 * 60
    H.advance(K.LIVE_REST + 2)
    check(ns.Scan.IsRunning(), "an automatic scan started")
    check(not has(H.stripColor(chatSince(mark)), "scan requested"), "quietly")
    eq(T.LiveState().why, "scanning")
    ns.Scan.Cancel()
    ns.db.scan.last = time()

    -- a browse request nobody answers: a 5s wait, then a back-off, then it tries again
    m.delay = 1000
    H.advance(K.LIVE_REST + 2)
    local b1 = m.browse
    H.advance(K.LIVE_PAGE_TIMEOUT + 0.5)
    check(T.LiveState().lastError, "the silence is named")
    m.delay = 0.1
    H.advance(8)
    check(m.browse > b1, "tried again after the back-off")

    -- the house closes: it stops at once and waits
    H.close_ah(); H.advance(1)
    local b2 = m.browse
    H.advance(10)
    eq(m.browse, b2, "nothing sent with the house closed"); eq(T.LiveState().why, "ahclosed")
    T.LiveSet(false)
    eq(T.LiveState().on, false); eq(T.Setting("liveSniper"), false); eq(#T.LiveRows(), 0)
    UI.Hide()
    for _, k in ipairs(NAMES) do AH[k] = saved[k] end
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.11.0 Decades bridge
  step("2.11.0 Decades bridge: outbox and acks, inbox prices and board, Decades' own inbox, guild channel, scan etiquette", function()
    local B = ns.Bridge
    check(B and B.Accept and B.FillOutbox and B.GuildTable, "Bridge loaded")
    B.Reset()
    env.wipe()
    local days = { { 1, 10000, 160 }, { 2, 10000, 160 }, { 3, 10000, 160 } }
    env.build(8003, { hist = days, listings = 12, levels = { { 10000, 30 }, { 10100, 30 }, { 10200, 30 } } })
    env.build(8010, { hist = days, listings = 12, levels = { { 1000, 10 }, { 1010, 10 }, { 1020, 10 } } })
    env.commit(0.5)
    local sent = {}
    local savedChat, savedGuild = rawget(G, "C_ChatInfo"), rawget(G, "IsInGuild")
    rawset(G, "C_ChatInfo", { RegisterAddonMessagePrefix = function() return true end,
      SendAddonMessage = function(p, m, ch) sent[#sent + 1] = { p = p, m = m, ch = ch } end })
    rawset(G, "IsInGuild", function() return true end)
    ns.db.bridge = nil

    -- outbox: a header at the scan, the summary at logout
    ns.Fire("SCAN_STATE", "done")
    local ob = ns.db.bridge.outbox
    eq(#ob.records, 1); eq(ob.records[1].seq, 1); eq(ob.records[1].kind, "scan")
    check(has(ob.records[1].id, "scan:"), "record id " .. tostring(ob.records[1].id))
    check(type(ob.records[1].scanner) == "string" and has(ob.records[1].scanner, "-"), "scanner is Name-Realm: " .. tostring(ob.records[1].scanner))
    check(has(tostring(ob.installId), "dm-"), "install id")
    eq(ob.records[1].items, nil, "the summary waits for logout")
    B.FillOutbox()
    local r1 = ob.records[1]
    check(r1.items and (r1.count or 0) >= 1, "summary filled at logout")
    for id, s in pairs(r1.items) do
      local e = ns.Store.Items()[tostring(id)]
      eq(s.mk, e.mk); eq(s.m, e.m); check(type(s.ld) == "table" and s.ld ~= e.ld, "the ladder is a copy")
    end
    -- a second scan: the first record keeps its header only
    env.commit(0.2)
    ns.Fire("SCAN_STATE", "done")
    B.FillOutbox()
    eq(#ob.records, 2); eq(ob.records[1].items, nil); eq(ob.records[1].superseded, true); check(ob.records[2].items, "the newest carries the book")
    -- acknowledgements: a wrong id is refused, the right one prunes up to its seq
    local mine = B.InstallId()
    B.Accept({ format = 1, generatedAt = time() - 20, acks = { [mine] = { seq = 1, id = "scan:elsewhere:1" } } }, "file")
    eq(#ob.records, 2, "a mismatched acknowledgement removes nothing"); check(ns.db.bridge.ackRefused, "and says why")
    B.Accept({ format = 1, generatedAt = time() - 19, acks = { [mine] = { seq = 9, id = "x" } } }, "file")
    eq(#ob.records, 2, "an acknowledgement past our last record is refused")
    B.Accept({ format = 1, generatedAt = time() - 18, acks = { [mine] = { seq = 1, id = ob.records[1].id }, ["someone-else"] = { seq = 2, id = "y" } } }, "file")
    eq(#ob.records, 1, "acknowledged records leave"); eq(ob.acked.seq, 1); eq(ns.db.bridge.ackRefused, nil)

    -- inbox: the guild's pooled prices join the auto merge; ours win a tie; the board competes by generatedAt
    local realm = ns.Util.RealmKey()
    local today = ns.Data.ScanDay()
    local pooled = {}
    local e20 = ns.Store.SetPrice(pooled, "8020", 5000, 40, today, 5200, 9); e20.n, e20.mk = 9, 5200
    e20.ld, e20.lx = ns.Store.BuildLadder({ P = { 5000, 5200 }, Q = { 10, 30 }, T = { 3, 3 }, min = 5000, qty = 40, n = 9, tailq = 0, tailt = 3 })
    local e03 = ns.Store.SetPrice(pooled, "8003", 1, 1, today, 2, 2); e03.mk = 2
    local bb = {}
    for k, v in pairs(ns.BundledBoard or ns.Data.Board() or { version = 1 }) do bb[k] = v end
    bb.generatedAt = time()
    local ok = B.Accept({ format = 1, generatedAt = time() - 5, board = bb, realms = { [realm] = { generatedAt = time() - 5, newestScan = time() - 60,
      lastCompleteScan = time() - 60, scans = 4, scanners = 3, items = pooled } } }, "file")
    check(ok, "the inbox is taken")
    local tbl, how = ns.Data.PriceTable()
    eq(how, "merged")
    check(tbl["8020"] and tbl["8020"].mk == 5200, "an item only the guild scanned is priced")
    check(T.I.Book(8020), "and has an order book")
    eq(tbl["8003"].mk, ns.Store.Items()["8003"].mk, "our own entry wins a tie")
    eq(ns.Data.BoardState().source, "decades", "the newer board wins")
    local info = B.InboxInfo()
    eq(info.scanners, 3); eq(info.items, 2); eq(info.src, "file")
    check(not B.Accept({ format = 1, generatedAt = time() - 100, board = bb }, "decades"), "an older inbox is ignored")
    check(not B.Accept({ format = 2, generatedAt = time() }, "file"), "a newer format is refused")
    check(B.lastRefusal, "and named")
    -- "My scans only" never uses them
    ns.db.settings.priceSource = "own"; ns.Data.ForgetMerge()
    check(not ns.Data.PriceTable()["8020"], "own source: no guild prices")
    ns.db.settings.priceSource = nil; ns.Data.ForgetMerge()

    -- the guild's last complete scan is a minute old and ours is older: the automatic scan may wait
    local who = B.GuildScanFresh()
    eq(who, "the guild's pooled scans")

    -- Decades' own inbox, read when its data addon loads (before Decades takes the global)
    B.Reset()
    rawset(G, "DecadesGuildOpsInbox", { format = 2, generatedAt = time(), acks = {}, datasets = { schedule = { version = 1 },
      market_prices = { version = 1, generatedAt = time(), realms = { [realm] = { scanners = 2, items = pooled } } } } })
    H.fire_event("ADDON_LOADED", "DecadesGuildOps_Data")
    rawset(G, "DecadesGuildOpsInbox", nil)
    check(B.InboxInfo() and B.InboxInfo().src == "decades" and B.InboxInfo().scanners == 2, "read from the Decades inbox")
    check(ns.Data.PriceTable()["8020"], "and priced from it")

    -- guild channel: a scan shares S1 and the moved prices, paced, every message under 255 bytes
    sent = {}
    rawget(G, "C_ChatInfo").SendAddonMessage = function(p, m, ch) sent[#sent + 1] = { p = p, m = m, ch = ch } end
    ns.db.bridge.shared = {}   -- the scans above already shared these prices
    ns.Fire("SCAN_STATE", "done")
    H.advance(5)
    check(#sent >= 2, "sent: " .. #sent)
    eq(sent[1].p, "DecadesMkt"); eq(sent[1].ch, "GUILD"); check(has(sent[1].m, "S1|"), sent[1].m)
    local all = ""
    for _, x in ipairs(sent) do check(#x.m <= 255, "message size " .. #x.m); all = all .. x.m end
    check(has(all, "P1|") and has(all, "8003,"), "the moved prices: " .. all)
    -- nothing moved since: the next scan sends only its S1
    sent = {}
    ns.Fire("SCAN_STATE", "done"); H.advance(5)
    eq(#sent, 1, "unchanged prices are not sent again")
    -- off: nothing at all
    say("/dm decades share off"); sent = {}
    ns.Fire("SCAN_STATE", "done"); H.advance(3)
    eq(#sent, 0, "sharing off sends nothing")
    say("/dm decades share on")

    -- receiving: a guildmate's scan and prices; junk and our own messages are ignored
    local t0 = time() - 30
    H.fire_event("CHAT_MSG_ADDON", "DecadesMkt", "S1|" .. t0 .. "|5300|200000", "GUILD", "Bob-Realm")
    H.fire_event("CHAT_MSG_ADDON", "DecadesMkt", "P1|" .. t0 .. "|8003,7000,7100;8004,999999999999999,1;", "GUILD", "Bob-Realm")
    H.fire_event("CHAT_MSG_ADDON", "DecadesMkt", "P1|notanumber|8003,1,1;", "GUILD", "Eve-Realm")
    H.fire_event("CHAT_MSG_ADDON", "DecadesMkt", "P1|" .. t0 .. "|8010,1,1;", "GUILD", B.Scanner())
    H.fire_event("CHAT_MSG_ADDON", "DecadesMkt", "P1|" .. t0 .. "|8010,2,2;", "WHISPER", "Eve-Realm")
    local n = B.GuildNote(8003)
    check(n and n.mk == 7100 and n.m == 7000 and n.by == "Bob-Realm", "Bob's price is noted")
    eq(B.GuildNote(8004), nil, "an absurd number is not a price")
    eq(B.GuildNote(8010), nil, "our own message and a whisper are ignored")
    local g = B.GuildInfo()
    check(g.refused >= 1 and g.scanners == 1, "junk counted as refused")
    local who2, age = B.GuildScanFresh()
    eq(who2, "Bob-Realm"); check(age and age < 60, "Bob scanned half a minute ago")
    local out = H.stripColor(say("/dm decades"))
    check(has(out, "Outbox on") and has(out, "Guild channel on") and has(out, "Bob-Realm"), out)

    rawset(G, "C_ChatInfo", savedChat); rawset(G, "IsInGuild", savedGuild)
    B.Reset(); ns.Data.ForgetMerge(); ns.Fire("PRICES_CHANGED")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.12.0 Decades GuildOps v0.3.0-beta.1
  step("2.12.0 Decades GuildOps: its order book read (plain, compressed, multi-part), O1 round trip, the Post line, its price file behind its gate, a spoiled quote", function()
    local B, DB = ns.Bridge, ns.DecadesBook
    check(DB and DB.OnAddon and B.NoteOwned and B.FromDecadesMarket, "DecadesBook loaded")
    B.Reset()
    local LS = rawget(G, "LibStub")
    local AS, LD, LSer = LS("AceSerializer-3.0"), LS("LibDeflate"), LS("LibSerialize")
    check(AS and LD and LSer, "the bundled libraries load")
    local okR, rv = LSer:Deserialize(LSer:Serialize({ v = 1, t = "x", f = { o = "1:2:3:4" } }))
    check(okR and type(rv) == "table" and rv.v == 1, "LibSerialize round trip")
    -- LibDeflate is written for WoW's Lua 5.1 and does not inflate correctly under this test VM's Lua 5.3 (it hands
    -- back a few bytes). When that is so, a pass-through codec stands in for it here, so the compressed path's own
    -- plumbing (the z mark, the frame, LibSerialize, the size cap) is still tested; the game runs the real one.
    local LDsaved
    do
      local raw = string.rep("hello deflate 12345 ", 20)
      local okD, back = pcall(function() return LD:DecompressDeflate(LD:CompressDeflate(raw)) end)
      if not (okD and back == raw) then
        LDsaved = { LD.CompressDeflate, LD.DecompressDeflate, LD.EncodeForWoWAddonChannel, LD.DecodeForWoWAddonChannel }
        LD.CompressDeflate = function(_, str) return "D" .. str end
        LD.DecompressDeflate = function(_, str) if str:sub(1, 1) ~= "D" then return nil end return str:sub(2), 0 end
        LD.EncodeForWoWAddonChannel = function(_, str) return str end
        LD.DecodeForWoWAddonChannel = function(_, str) return str end
        report("LibDeflate under the test VM", "INFO", "it does not inflate under fengari's Lua 5.3; a pass-through codec tests the compressed path's plumbing")
      end
    end
    local now = time()
    local function frame(body) return #body .. ":0badc0de:" .. body end
    local function plain(env) return frame(AS:Serialize(env)) end
    local function packed(env)
      return "z" .. frame(LD:EncodeForWoWAddonChannel(LD:CompressDeflate(LSer:Serialize(env), { level = 1 })))
    end
    -- AceComm's split, as Decades' Wire.Split does it
    local function split(text)
      if #text <= 255 and not text:match("^[\001-\009]") then return { text } end
      local parts, pos = { "\001" .. text:sub(1, 254) }, 255
      while pos + 254 <= #text do parts[#parts + 1] = "\002" .. text:sub(pos, pos + 253); pos = pos + 254 end
      parts[#parts + 1] = "\003" .. text:sub(pos)
      return parts
    end
    local function deliver(text, sender, channel)
      for _, p in ipairs(split(text)) do H.fire_event("CHAT_MSG_ADDON", "DecadesGO", p, channel or "GUILD", sender) end
    end
    local function ord(o) return { v = 1, t = "mkt_ord", id = "msg:0123456789abcdef", seq = 7, at = now, f = { o = o, l = 0 } } end

    -- one small plain message
    deliver(plain(ord("8801:500:20:3600;8802:90:5:7200")), "Ann-Realm")
    local b = DB.ForItem(8801)
    check(b and b.members == 1 and b.units == 20 and b.low == 500 and b.decades == 1, "Ann's order is read")
    -- a long one (40 orders): plain goes in several parts, compressed in one
    local many = {}
    for i = 1, 40 do many[i] = string.format("%d:%d:%d:%d", 9000 + i, 1000 + i, 3, 3600 + i) end
    local long = plain(ord(table.concat(many, ";")))
    check(#split(long) >= 3, "a 40-order plain message takes several parts: " .. #split(long))
    deliver(long, "Cat-Realm")
    check(DB.ForItem(9040) and DB.ForItem(9001).units == 3, "the multi-part message is read")
    local envZ, whyZ = DB.DecodeEnvelope(packed(ord("8801:450:10:3600")))
    check(envZ and envZ.t == "mkt_ord", "a compressed envelope decodes: " .. tostring(whyZ))
    deliver(packed(ord("8801:450:10:3600")), "Dan-Realm")
    b = DB.ForItem(8801)
    check(b and b.members == 2 and b.units == 30 and b.low == 450, "the compressed message is read")
    -- a holder's new set replaces the old; an empty set removes them
    deliver(plain(ord("8802:95:1:3600")), "Ann-Realm")
    eq(DB.ForItem(8801).members, 1, "Ann no longer lists 8801")
    deliver(plain(ord("")), "Dan-Realm")
    eq(DB.ForItem(8801), nil, "Dan lists nothing now")
    -- what is not read: another type, junk, a whisper, ourselves, a broken frame, a lost middle part
    local info0 = DB.Info()
    deliver(plain({ v = 1, t = "level_up", id = "x", seq = 1, at = now, f = { o = "8803:1:1:60" } }), "Eve-Realm")
    deliver(plain(ord("8803:1:1:60;<script>")), "Eve-Realm")
    deliver(plain(ord("8803:1:1:999999")), "Eve-Realm")
    deliver(plain(ord("8803:5:1:60")), "Eve-Realm", "WHISPER")
    deliver(plain(ord("8803:5:1:60")), B.Scanner())
    deliver("12:0badc0de:short", "Eve-Realm")
    local parts = split(long)
    H.fire_event("CHAT_MSG_ADDON", "DecadesGO", parts[1], "GUILD", "Fay-Realm")
    H.fire_event("CHAT_MSG_ADDON", "DecadesGO", parts[#parts], "GUILD", "Fay-Realm")
    local info = DB.Info()
    eq(DB.ForItem(8803), nil, "none of those became an order")
    check(info.refused > info0.refused, "junk counted as refused")
    eq(DB.ForItem(9001).members, 1, "a message with a lost part is not read")
    check(info.libs, "libraries found")

    -- our own listings: O1 out, and back in as a guildmate's
    local sent = {}
    local savedChat, savedGuild = rawget(G, "C_ChatInfo"), rawget(G, "IsInGuild")
    rawset(G, "C_ChatInfo", { RegisterAddonMessagePrefix = function() return true end,
      SendAddonMessage = function(p, m, ch) sent[#sent + 1] = { p = p, m = m, ch = ch } end })
    rawset(G, "IsInGuild", function() return true end)
    local owned = {}
    for i = 1, 25 do owned[i] = { auctionID = i, id = 7000 + i, quantity = 2, unit = 1500 + i, sold = false, left = 40000 } end
    owned[26] = { auctionID = 99, id = 7099, quantity = 1, unit = 10, sold = true }
    B.NoteOwned(owned)
    eq(#B.OwnOrders(), 25, "the sold row is not an order")
    H.advance(40)
    check(#sent >= 3, "25 orders go in several O1 messages: " .. #sent)
    for _, x in ipairs(sent) do
      eq(x.p, "DecadesMkt"); eq(x.ch, "GUILD"); check(#x.m <= 250, "O1 size " .. #x.m); check(has(x.m, "O1|"), x.m)
    end
    for _, x in ipairs(sent) do H.fire_event("CHAT_MSG_ADDON", "DecadesMkt", x.m, "GUILD", "Gus-Realm") end
    b = DB.ForItem(7001)
    check(b and b.standalone == 1 and b.low == 1501 and b.units == 2, "Gus's O1 lands in the book")
    check(DB.ForItem(7025), "and every part of it")
    -- unchanged: nothing more is said; changed: one more set after the gap
    local n0 = #sent
    B.NoteOwned(owned); H.advance(40)
    eq(#sent, n0, "an unchanged set is not sent again")
    B.NoteOwned({ { auctionID = 1, id = 7001, quantity = 2, unit = 1501, sold = false, left = 40000 } }); H.advance(40)
    eq(#sent, n0 + 1, "the new set goes as one message")
    -- the same guildmate heard from Decades too counts once, Decades' set first
    deliver(plain(ord("7001:1400:4:3600")), "Gus-Realm")
    b = DB.ForItem(7001)
    check(b.members == 1 and b.decades == 1 and b.units == 4 and b.low == 1400, "one guildmate, Decades' set")

    -- the Post page's line
    local line, under = DB.PostLine(7001, 1300)
    check(line and has(line, "1 guild member lists this") and under, tostring(line))
    line, under = DB.PostLine(7001, 2000)
    check(line and not under, "at or above the guild's lowest: no warning")
    eq(DB.PostLine(123456), nil)

    -- Decades' price file: only with Market access AND the policy accepted
    local realm = ns.Util.RealmKey()
    local file = { format = 1, generatedAt = now - 30, scannedAt = now - 60,
      items = { [8850] = "1200,1100,40,6,25,1,10,0,0,0,1,2,0;1100:10/1200:30", [8851] = "garbage" } }
    local function load(features, policy)
      B.Reset()
      rawset(G, "DecadesGuildOpsInbox", { format = 2, generatedAt = now, datasets = { access = features and { at = now, features = features } or nil } })
      H.fire_event("ADDON_LOADED", "DecadesGuildOps_Data")
      rawset(G, "DecadesGuildOpsInbox", nil)
      rawset(G, "DecadesGuildOpsSettings", { global = { market = { policy = policy } } })
      rawset(G, "DecadesGuildOpsMarket", file)
      H.fire_event("ADDON_LOADED", "DecadesGuildOps_Market")
      rawset(G, "DecadesGuildOpsMarket", nil)
      rawset(G, "DecadesGuildOpsSettings", nil)
      H.advance(6)   -- the file is read in the background, a slice at a time
      ns.Data.ForgetMerge()
      return (B.MarketFileInfo())
    end
    eq(load(nil, { version = 1, acceptedAt = now - 100 }).state, "noaccess", "no access dataset")
    eq(load({ "guild" }, { version = 1, acceptedAt = now - 100 }).state, "noaccess", "access without market")
    eq(load({ "market" }, nil).state, "nopolicy", "the policy not accepted")
    eq(load({ "market" }, { version = 0, acceptedAt = now }).state, "nopolicy", "an empty acceptance")
    check(not ns.Data.PriceTable() or not ns.Data.PriceTable()["8850"], "nothing priced from it meanwhile")
    local mf = load({ "market", "market.crafting" }, { version = 1, acceptedAt = now - 100 })
    eq(mf.state, "used"); eq(mf.items, 1, "the malformed row is left out")
    local tbl = ns.Data.PriceTable()
    local e = tbl and tbl["8850"]
    check(e and e.m == 1100 and e.mk == 1200 and e.n == 6, "priced from Decades' file: " .. tostring(e and e.m))
    check(type(e.ld) == "table" and e.ld[1] == 1100 and e.ld[2] == 10, "with its book")
    eq(B.InboxInfo().src, "decades-market")
    check(has(H.stripColor(say("/dm decades")), "Decades price file (DecadesGuildOps_Market): used: 1 items"), "/dm decades reports it")
    load({ "market" }, nil)
    check(has(H.stripColor(say("/dm decades")), "Market Policy is not accepted"), "and why not")

    -- a search by anyone while a quote is open spoils it
    local I = T.I
    local AH = G.C_AuctionHouse
    local savedSearch = AH.SendSearchQuery
    AH.SendSearchQuery = function() end
    I.AHWatchInstall()
    I.AHWatchReset()
    local since = GetTime()
    H.advance(0.5)
    eq(I.QuoteSpoiledBy(since), nil, "no search yet")
    G.SetTestStack("Interface/AddOns/DecadesGuildOps/Features/MarketScan.lua:700: in function 'Send'\nInterface/AddOns/DecadesGuildOps/Core/x.lua:3: in function")
    AH.SendSearchQuery({ itemID = 8801 }, {}, false)
    G.SetTestStack()
    local sp = I.QuoteSpoiledBy(since)
    check(sp and sp.who == "DecadesGuildOps", "Decades' search is seen: " .. tostring(sp and sp.who))
    eq(I.WhoText(sp.who), "Decades GuildOps")
    H.advance(1)
    eq(I.QuoteSpoiledBy(GetTime()), nil, "a quote asked for after it is not spoiled")
    AH.SendSearchQuery = savedSearch
    I.AHWatchReset()

    if LDsaved then LD.CompressDeflate, LD.DecompressDeflate, LD.EncodeForWoWAddonChannel, LD.DecodeForWoWAddonChannel = (table.unpack or unpack)(LDsaved) end
    rawset(G, "C_ChatInfo", savedChat); rawset(G, "IsInGuild", savedGuild)
    B.Reset(); ns.Data.ForgetMerge(); ns.Fire("PRICES_CHANGED")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  -- ---------------------------------------------------------------- 2.12.1 the price file, in either load order
  step("2.12.1 Decades price file: judged whenever the inbox arrives, kept out of every dump, and the real file reads", function()
    local B = ns.Bridge
    local now = time()
    local policy = { version = 1, acceptedAt = now - 100 }
    local file = { format = 1, generatedAt = now - 30, scannedAt = now - 60, house = 113,
      items = { [8850] = "1200,1100,40,6,25,1,10,0,0,0,1,2,0;1100:10/1200:30" } }
    local function inboxLoads(features)
      rawset(G, "DecadesGuildOpsInbox", { format = 2, generatedAt = now, datasets = { access = features and { at = now, features = features } or nil } })
      H.fire_event("ADDON_LOADED", "DecadesGuildOps_Data")
      rawset(G, "DecadesGuildOpsInbox", nil)
      H.advance(6)
    end
    local function marketLoads(f)
      rawset(G, "DecadesGuildOpsMarket", f)
      H.fire_event("ADDON_LOADED", "DecadesGuildOps_Market")
      rawset(G, "DecadesGuildOpsMarket", nil)
      H.advance(6)
    end
    rawset(G, "DecadesGuildOpsSettings", { global = { market = { policy = policy } } })

    -- the price file first, the inbox after: held, then judged
    B.Reset()
    marketLoads(file)
    eq((B.MarketFileInfo()).state, "waiting", "the file waits for the inbox")
    check(has(say("/dm decades"), "waiting for the Decades inbox"), "and /dm decades says so")
    local mf = B.MarketFileInfo()
    inboxLoads({ "market" })
    mf = B.MarketFileInfo()
    eq(mf.state, "used", "judged once the inbox arrives"); eq(mf.house, 113, "its auction house is kept")
    check(has(say("/dm decades"), "auction house 113"), "and shown")
    -- first, but the inbox then says no access
    B.Reset()
    marketLoads(file)
    inboxLoads({ "guild" })
    eq((B.MarketFileInfo()).state, "noaccess", "no access once the inbox says so")
    -- the other order, and an inbox that arrives twice does not bring the file back
    B.Reset()
    inboxLoads({ "market" }); marketLoads(file)
    eq((B.MarketFileInfo()).state, "used")
    -- Reset, then the policy missing when the held file is judged
    B.Reset()
    rawset(G, "DecadesGuildOpsSettings", nil)
    marketLoads(file); inboxLoads({ "market" })
    eq((B.MarketFileInfo()).state, "nopolicy", "the policy is checked at judging time too")

    -- the history and sales: only behind Decades' trend gate
    file.history = { [8850] = "0,1200,1100,40,3|1,1250,1150,38,5|2,1300,1200,30,4|3,1350,1250,25,6" }
    local day0 = math.floor((file.scannedAt - ns.Data.ScanDay0()) / 86400)
    local function with(features, policyBlock, pol)
      B.Reset()
      rawset(G, "DecadesGuildOpsSettings", pol and { global = { market = { policy = pol } } } or nil)
      rawset(G, "DecadesGuildOpsInbox", { format = 2, generatedAt = now, datasets = { access = { at = now, features = features, policy = policyBlock } } })
      H.fire_event("ADDON_LOADED", "DecadesGuildOps_Data"); rawset(G, "DecadesGuildOpsInbox", nil)
      marketLoads(file)
      ns.Data.ForgetMerge()
      return ns.Data.PriceTable()
    end
    local tb = with({ "market" }, nil, policy)
    local e1 = tb and tb["8850"]
    check(e1 and e1.m == 1100 and e1.l and e1.l[day0 - 1] == nil, "")
    check(B.MarketFileInfo().history, "history read: no policy block, policy accepted")
    local ent = ns.Data.PriceTable()["8850"]
    local dbg = {}
    for k, v in pairs(ent.a or {}) do dbg[#dbg + 1] = "a" .. tostring(k) .. "=" .. tostring(v) end
    for k, v in pairs(ent.h or {}) do dbg[#dbg + 1] = "h" .. tostring(k) .. "=" .. tostring(v) end
    check(ent.a and ent.a[day0 - 3] == 25 and ent.h[day0 - 2] == 1200, "the earlier days are in the entry; day0=" .. day0 .. " " .. table.concat(dbg, ","))
    eq(B.SoldPerDay(8850), 2.5, "sold a day from the file")
    check(has(say("/dm decades"), "with its price history and sales"), "/dm decades says so")
    -- an app that sends a policy block lists market.trends while in good standing
    with({ "market" }, { version = 1, accepted = true }, policy)
    check(not B.MarketFileInfo().history and B.SoldPerDay(8850) == nil, "suspended (no market.trends): current prices only")
    check(ns.Data.PriceTable()["8850"].a[day0 - 3] == nil, "and no earlier days")
    with({ "market", "market.trends" }, { version = 1, accepted = true }, policy)
    check(B.MarketFileInfo().history, "market.trends held: history read")
    -- and none of it reaches the dump or a share
    H.slash("/dmdump"); H.advance(10)
    local dump2 = rawget(G, "DecadesMarketDump")
    check(dump2.prices[8850] == nil and dump2.prices["8850"] == nil, "history never reaches the dump")
    -- tooltip line
    B.Reset(); rawset(G, "DecadesGuildOpsSettings", { global = { market = { policy = policy } } })
    inboxLoads({ "market" }); marketLoads(file)

    -- gated prices stay in the game: the table the dump reads leaves them out
    B.Reset()
    rawset(G, "DecadesGuildOpsSettings", { global = { market = { policy = policy } } })
    inboxLoads({ "market" }); marketLoads(file)
    ns.Data.ForgetMerge()
    local shown = ns.Data.PriceTable()
    check(shown and shown["8850"] and shown["8850"].m == 1100, "shown in game")
    local ungated = ns.Data.PriceTable(true)
    check(not (ungated and ungated["8850"]), "but not in the ungated table")
    check(ns.Data.PriceTable()["8850"], "and the in-game table is unchanged by asking")
    H.slash("/dmdump"); H.advance(10)
    local dump = rawget(G, "DecadesMarketDump")
    check(type(dump) == "table" and type(dump.prices) == "table", "a dump was written")
    check(dump.prices[8850] == nil and dump.prices["8850"] == nil, "Decades' gated price never reaches the dump")
    local b = ns.db and ns.db.bridge
    check(not (b and b.shared and b.shared["8850"]), "and is not queued to share on the guild channel")

    -- the owner's real file, when this PC has it: every row reads, and the cost is reported
    local path = "C:/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns/DecadesGuildOps_Market/Data.lua"
    local text = __exists(path) and __read(path) or nil
    if not text then
      skip("real Decades price file", "not on this PC")
    else
      local env = {}
      local chunk, err = load(text, "=DecadesGuildOps_Market/Data.lua", "t", env)
      check(chunk, "the real file parses: " .. tostring(err))
      chunk()
      local data = env.DecadesGuildOpsMarket
      check(type(data) == "table" and data.format == 1 and type(data.items) == "table", "the real file's shape")
      local total, bad, withLow = 0, 0, 0
      for id, str in pairs(data.items) do
        total = total + 1
        local mk, low, qty, n, book = B.DecodeMarketItem(str)
        if mk == nil and low == nil and qty == nil then
          -- tracked, not listed now: an empty head is fine
          if not str:match("^,,") then bad = bad + 1 end
        end
        if low then withLow = withLow + 1 end
      end
      check(total > 1000, "the real file has items: " .. total)
      eq(bad, 0, "every real item string decodes")
      B.Reset()
      inboxLoads({ "market" })
      local t0 = __now()
      marketLoads(data)
      local ms = __now() - t0
      local info = B.MarketFileInfo()
      eq(info.state, "used", "the real file is used"); check(info.items and info.items > 1000, "items priced: " .. tostring(info.items))
      local slices = math.ceil(total / 250)
      report("real Decades price file", "INFO", string.format("%d item strings, %d with a price, %d priced in %.0f ms under the test VM = %.0f ms a slice over %d slices (house %s)", total, withLow, info.items or 0, ms, ms / slices, slices, tostring(data.house)))
      ns.Data.ForgetMerge()
      local tbl = ns.Data.PriceTable()
      -- a spot check against the strings themselves
      local checked = 0
      for id, str in pairs(data.items) do
        local mk, low, qty, n = B.DecodeMarketItem(str)
        local e = tbl and tbl[tostring(id)]
        if low and low > 0 and e then
          check(e.m == low, "item " .. id .. ": price " .. tostring(e.m) .. " should be " .. tostring(low))
          checked = checked + 1
          if checked >= 200 then break end
        end
      end
      check(checked > 0, "spot-checked against the file: " .. checked)
    end

    rawset(G, "DecadesGuildOpsSettings", nil)
    B.Reset(); ns.Data.ForgetMerge(); ns.Fire("PRICES_CHANGED")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("2.12.2 never post under a guildmate: the guard, the Post options and the Smart price", function()
    local DB, I = ns.DecadesBook, T.I
    DB.Reset()
    local now = time()
    local function lv(...) local out = {} for i, p in ipairs({ ... }) do out[i] = { price = p, qty = 2, cum = 2 * i } end return out end
    local book = { id = 7001, levels = lv(100, 120, 140) }
    local function guard(p) local r, g = I.GuildGuard(book, p) return r, g end
    eq(guard(119), 119, "no guildmate listing: nothing moves")
    DB.Put("decades", "Ann-Realm", { { item = 7001, unit = 120, qty = 3, expiresAt = now + 3600 } })
    local r, g = guard(119); eq(r, 121, "under a guildmate's level: one copper above it"); eq(g, 120)
    eq(guard(120), 121, "a tie goes behind it")
    eq(guard(110), 121, "between a level and the guild's: still behind the guildmate it sits under")
    eq(guard(130), 130, "already above the guildmate: unchanged")
    eq(guard(99), 99, "under a level that is not the guild's: unchanged")
    -- a second guildmate one copper above: stack behind both
    book.levels = lv(100, 120, 121, 140)
    DB.Put("standalone", "Bob-Realm", { { item = 7001, unit = 121, qty = 1, expiresAt = now + 3600 } })
    eq(guard(119), 122, "behind consecutive guild levels")
    -- an order no live level holds moves nothing (a stale advertised price never drags a post upward)
    book.levels = lv(100, 130)
    eq(guard(99), 99, "no live level at the guild's price")
    eq(guard(125), 125)
    DB.Reset()
    eq(guard(119), 119, "nothing heard: nothing moves")
    -- through the real advisors: a guildmate at the cheapest level (1000) keeps the quick undercut off it
    env.wipe()
    local days = { { 1, 1100, 70 }, { 2, 1100, 70 }, { 3, 1100, 70 } }
    env.build(8201, { hist = days, levels = { { 1000, 3 }, { 1010, 5 }, { 1100, 10 }, { 1300, 20 }, { 1500, 30 } }, sr = sr(4, 10, 5) })
    env.commit(0.5)
    local before = T.Post(8201, { count = 2 })
    eq(before.options[1].price, 990, "without a guildmate the quick undercut is 990")
    DB.Put("decades", "Ann-Realm", { { item = 8201, unit = 1000, qty = 2, expiresAt = now + 3600 } })
    ns.Fire("GUILD_BOOK_CHANGED")   -- the cached advice is dropped
    local after = T.Post(8201, { count = 2 })
    eq(after.options[1].price, 1001, "with one at 1000 it goes one copper above")
    check(has(after.options[1].label, "above a guildmate") and after.options[1].guild == 1000, "and says so")
    local sm = T.SmartPrice(8201, { count = 2 })
    check(sm.ok and sm.price >= 1001, "the Smart price is never under the guildmate: " .. tostring(sm.price))
    DB.Reset(); ns.Fire("GUILD_BOOK_CHANGED")
    eq(T.Post(8201, { count = 2 }).options[1].price, 990, "and back to 990 when the guildmate's order is gone")
    ns.Fire("GUILD_BOOK_CHANGED")
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("empty store: every tool reports why", function()
    ns.Store.Wipe()
    for _, r in ipairs({ T.Sniper(), T.Reset(), T.Craft(), T.Portfolio() }) do
      eq(r.ok, false); reasons_ok(ns, r)
    end
    check(has(say("/dm reset"), "Needs a scan"))
  end)

  -- 2.12.4: the saved file is one Lua chunk with at most 262143 distinct constants (see Budget.lua)
  step("2.15.0 invest: a steady rise is a buy, a leap is not, Buy still confirms", function()
    -- The empty-store step replaces the saved file, so the env captured at login no longer is this realm.
    local rec = ns.Store.Realm(true)
    env.rec, env.items, env.today = rec, rec.items, ns.Data.ScanDay()
    env.wipe()
    local p, rise = 100000, {}
    for i = 6, 1, -1 do
      rise[#rise + 1] = { i, math.floor(p), 80 - (6 - i) * 4 }
      p = p * 1.04
    end
    env.build(9101, { hist = rise, levels = { { 126500, 30 }, { 130000, 20 } }, listings = 12, sr = sr(10, 40, 6) })
    local flat = {}
    for i = 6, 1, -1 do flat[#flat + 1] = { i, 50000, 40 } end
    env.build(9102, { hist = flat, levels = { { 200000, 10 } }, listings = 4 })
    env.commit(0.5)
    local r = T.Invest()
    check(r.ok, r.reason or "invest")
    local by = idset(r.rows)
    local call = by[9101]
    check(call, "steady rise is a call, not absent")
    eq(call.verdict, "organic", "verdict " .. tostring(call.verdict) .. " support " .. tostring(call.support))
    check(call.worth and call.qty >= 1 and call.cap >= 126500, "a buy under the cap: qty " .. tostring(call.qty) .. " cap " .. tostring(call.cap))
    check(call.gain >= 10000, "gain " .. tostring(call.gain))
    check(not by[9102], "a leap is not a buy")
    local bad = idset(r.setups)
    check(bad[9102] and (bad[9102].verdict == "pump" or bad[9102].verdict == "jump"), "leap verdict " .. tostring(bad[9102] and bad[9102].verdict))
    local line = T.InvestBuyLine(call)
    eq(line.id, 9101); eq(line.qty, call.qty); eq(line.max, call.cap); eq(line.min, nil, "invest does not set a floor")
    eq(T.InvestBuyLine(bad[9102]), nil)
    local out = say("/dm invest")
    check(has(out, "Invest:"), out)
    ns.UI.Show("invest"); H.advance(0.2)
    local row
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.id == 9101 and w.item and w.item.verdict == "organic" then row = w end
    end
    check(row, "invest row")
    row:Click()
    H.advance(0.2)
    local buy
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "buy:open" and w.label and w.label:GetText() == "Buy" then buy = w end
    end
    check(buy, "Buy on the invest detail")
    buy:Click()
    local s = T.BuyState()
    check(s and s.source == "invest" and s.lines[1].id == 9101 and s.lines[1].qty == call.qty and s.lines[1].max == call.cap and s.lines[1].min == nil, "the panel got the invest line")
    ns.UI.HideBuy()
    ns.UI.Hide()
  end)

  step("2.16.0 guild sync: needs, watch and the buy list", function()
    local rec = ns.Store.Realm(true)
    env.rec, env.items, env.today = rec, rec.items, ns.Data.ScanDay()
    env.wipe()
    env.build(9201, { levels = { { 50000, 20 } }, listings = 4 })
    env.build(9202, { levels = { { 80000, 10 } }, listings = 4 })
    env.commit(0.5)
    rawset(G, "DecadesGuildOpsCache", { officerLists = {
      guild_need = { g = { ["9201"] = { name = "9201", to = "Fivehr", n = 4, at = 1 },
        ["9209"] = { name = "9209", to = "X", del = true, at = 1 } } },
      bank_target = { g = { ["9202"] = { name = "9202", target = 6, at = 1 },
        ["9201"] = { name = "9201", target = 99, at = 1 } } },
    } })
    rawset(G, "DecadesGuildOpsSettings", { schema = 1, global = { market = {
      watch = { { id = 9202, at = 5 } },
      buyList = { v = 1, lines = { { id = 9204, src = { i = 3 }, exp = 1000, qty = 3, max = 1500, at = 1 } }, recipes = {} },
    } }, chars = {} })
    ns.Watch.Add(9203, 1000)
    T.ListCreate("Ore")
    T.ListSet("Ore", 9203, 2, 30000)
    local r = T.GuildSync()
    check(r and r.ok, r and r.reason or "sync")
    local L = ns.db.tools.lists
    local function item(name, id)
      local list = L[name]
      if not list then return nil end
      for _, it in ipairs(list.items) do if it.id == id then return it end end
    end
    local a = item("Guild needs", 9201)
    check(a and a.qty == 4 and a.max == 50000 and a.src == "guild", "send need qty " .. tostring(a and a.qty) .. " max " .. tostring(a and a.max))
    local b = item("Guild needs", 9202)
    check(b and b.qty == 6 and b.max == 80000 and b.src == "guild", "bank target qty " .. tostring(b and b.qty))
    check(not item("Guild needs", 9209), "a deleted need is not listed")
    check(ns.Watch.Has(9201) and ns.Watch.Has(9202) and ns.Watch.Has(9203), "the three watches")
    eq(ns.db.watch[9203].below, 1000, "our threshold stays")
    local wset = {}
    for _, row in ipairs(G.DecadesGuildOpsSettings.global.market.watch) do wset[row.id] = true end
    check(wset[9201] and wset[9202] and wset[9203], "their watch has ours and the needs")
    local function src(id, key)
      for _, line in ipairs(G.DecadesGuildOpsSettings.global.market.buyList.lines) do
        if line.id == id and type(line.src) == "table" then return line.src[key] end
      end
    end
    eq(src(9201, "dm"), 4, "the need is on their buy list")
    eq(src(9203, "dm"), 2, "our shopping line is on their buy list")
    eq(src(9204, "i"), 3, "their own line stays")
    local bought = item("Buy list", 9204)
    check(bought and bought.qty == 3 and bought.max == 1500 and bought.src == "guildbuy", "their line is a shopping line")
    local nLines = #G.DecadesGuildOpsSettings.global.market.buyList.lines
    T.GuildSync()
    eq(#G.DecadesGuildOpsSettings.global.market.buyList.lines, nLines, "a second sync does not duplicate")
    G.DecadesGuildOpsCache.officerLists.guild_need.g["9201"].del = true
    G.DecadesGuildOpsCache.officerLists.bank_target.g["9201"].del = true
    T.GuildSync()
    check(not item("Guild needs", 9201), "a stopped need leaves the list")
    check(src(9201, "dm") == nil, "and leaves their buy list")
    local out = say("/dm sync")
    check(has(out, "Guild sync:"), out)
    rawset(G, "DecadesGuildOpsCache", nil)
    rawset(G, "DecadesGuildOpsSettings", nil)
  end)

  step("2.17.0 reset live watch and cancel all undercut", function()
    local rec = ns.Store.Realm(true)
    env.rec, env.items, env.today = rec, rec.items, ns.Data.ScanDay()
    T.ResetLiveSet(false)
    eq(T.ResetLiveNotePost(9301, 5000, 4), false, "a post with no reset buy is not watched")
    eq(T.ResetLiveNoteBuy(9301), true)
    local saved = ns.db.tools
    local realm = ns.Util.RealmKey()
    saved.resetArmed[realm][9401] = time() - 7 * 3600
    eq(T.ResetLiveNotePost(9401, 100, 1), false, "a reset buy older than six hours is not watched")
    eq(T.ResetLiveNotePost(9301, 5000, 4), true)
    local s = T.ResetLiveState()
    eq(s.posts, 1, "one defended post")
    eq(s.armed, 0, "the buy is no longer waiting")
    local mark = #H.chat
    eq(T.ResetLiveConsider(9301, { { p = 4000, q = 2 } }), false, "off: no alert")
    eq(chatSince(mark), "")
    local on = T.ResetLiveSet(true)
    eq(on.ok, true); eq(on.on, true); eq(T.Setting("liveReset"), true)
    mark = #H.chat
    eq(T.ResetLiveConsider(9301, { { p = 4000, q = 2, mine = false } }), true)
    check(has(chatSince(mark), "Reset undercut"), chatSince(mark))
    mark = #H.chat
    eq(T.ResetLiveConsider(9301, { { p = 4000, q = 2 } }), false, "the same price is not said twice")
    eq(chatSince(mark), "")
    eq(T.ResetLiveConsider(9301, { { p = 1000, q = 1, mine = true }, { p = 5000, q = 1 } }), false, "our own listing and the posted price are not an undercut")
    eq(T.ResetLiveConsider(9301, { { p = 3000, q = 1 } }), true, "a new cheaper price is said")
    eq(T.ResetLiveSet(false).on, false)
    eq(T.Setting("liveReset"), false)
    eq(T.ResetLiveNotePost(9301, 4500, 4), true, "a later post of a defended item updates the floor")
    T.ResetLiveSet(true)
    eq(T.ResetLiveConsider(9301, { { p = 4400, q = 1 } }), true)
    T.ResetLiveSet(false)

    env.wipe()
    rec = ns.Store.Realm(true)
    env.rec, env.items, env.today = rec, rec.items, ns.Data.ScanDay()
    H.ah.cancels = {}
    H.ah.cancelRaise = nil
    H.ah_cancel_info(false)
    H.open_ah(); H.advance(0.5)
    env.build(9301, { listings = 8, levels = { { 800, 4 }, { 1000, 5 } } })
    env.build(9302, { listings = 8, levels = { { 700, 3 }, { 1000, 5 } } })
    env.build(9303, { listings = 8, levels = { { 1000, 5 }, { 1100, 4 } } })
    env.commit(0.5)
    own_auctions({
      { id = 9301, q = 2, unit = 1000, aid = 8801 },
      { id = 9302, q = 1, unit = 1000, aid = 8802 },
      { id = 9303, q = 1, unit = 1000, aid = 8803 },
    })
    T.Invalidate()
    local u = T.Undercuts()
    eq(#u.rows, 2, "two undercut, the one at the cheapest stays")
    local r = T.CancelUndercut()
    eq(r.ok, false); eq(r.reasonKey, "confirm"); reasons_ok(ns, r)
    check(has(r.reason, "2"), r.reason)
    check(has(r.reason, "mail"), r.reason)
    eq(#H.ah.cancels, 0, "the first click sends nothing")
    r = T.CancelUndercut({ confirmed = true })
    eq(r.ok, true)
    eq(#H.ah.cancels, 1, "the first undercut auction is sent")
    H.advance(1)
    eq(#H.ah.cancels, 2, "the second follows")
    local seen = {}
    for _, c in ipairs(H.ah.cancels) do seen[c.auctionID] = true end
    check(seen[8801] and seen[8802] and not seen[8803], "only the undercut auctions")
    H.close_ah()
  end)

  step("2.18.0 watch one reset: a second item replaces the first, your auction is the floor", function()
    T.ResetLiveSet(false)
    eq(T.ResetLiveWatch(nil).reasonKey, "noitem")
    local w = T.ResetLiveWatch(9305, 8000)
    eq(w.ok, true); eq(w.watching, true); eq(w.unit, 8000)
    eq(T.Setting("liveReset"), true)
    local s = T.ResetLiveState()
    eq(s.focus, 9305); eq(s.posts, 1); eq(s.unit, 8000); eq(s.on, true)
    local mark = #H.chat
    eq(T.ResetLiveConsider(9305, { { p = 7000, q = 1 } }), true)
    check(has(chatSince(mark), "Reset undercut"), chatSince(mark))
    w = T.ResetLiveWatch(9306, 9000)
    eq(w.watching, true); eq(w.unit, 9000)
    s = T.ResetLiveState()
    eq(s.focus, 9306); eq(s.posts, 1, "only the item you just picked")
    eq(T.ResetLiveConsider(9305, { { p = 1000, q = 1 } }), false, "the previous item is no longer watched")
    eq(T.ResetLiveConsider(9306, { { p = 8000, q = 1 } }), true)
    eq(T.ResetLiveWatch(9306).watching, false, "clicking the same item stops the watch")
    ns.db.tools.owned = { t = time(), list = { { a = 1, i = 9307, q = 2, u = 6500, s = 0 } } }
    w = T.ResetLiveWatch(9307, 9000)
    eq(w.watching, true); eq(w.unit, 6500, "your own auction is the price that is defended")
    eq(T.ResetLiveConsider(9307, { { p = 6400, q = 1 } }), true)
    mark = #H.chat
    eq(T.ResetLiveConsider(9307, { { p = 6600, q = 1 } }), false, "a listing above your auction is not an undercut")
    eq(chatSince(mark), "")
    local said = say("/dm resetlive")
    check(has(said, "Watching"), said)
    T.ResetLiveSet(false)
    eq(T.Setting("liveReset"), false)
  end)

  step("2.13.0 books: the Decades Bookkeeper's rows, totals by kind, sales matched by name, page, tooltip, slash", function()
    local Bk = ns.Books
    check(Bk and Bk.Report and Bk.Sorted and Bk.TipStats and Bk.Lines, "ns.Books API")
    local API = G.DecadesMarketAPI
    check(type(API) == "table" and type(API.BooksChanged) == "function" and type(API.ShowBooks) == "function", "the global the bookkeeper calls")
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
    local function tipText(id)
      local tip = G.GameTooltip
      tip:SetOwner(G.UIParent, "ANCHOR_RIGHT")
      tip:SetItemByID(id)
      local out = {}
      for _, l in ipairs(tip.__.lines or {}) do
        if type(l) == "string" then out[#out + 1] = l
        elseif type(l) == "table" then for _, v in pairs(l) do if type(v) == "string" then out[#out + 1] = v end end end
      end
      return H.stripColor(table.concat(out, "\n"))
    end

    -- without the bookkeeper: a refusal with a sentence; the page, the API and the slash still work
    rawset(G, "decades_bookeeper", nil)
    local r = Bk.Report("month", "all")
    eq(r.ok, false); eq(r.reasonKey, "nobooks"); check(type(r.reason) == "string" and #r.reason > 20, "a sentence")
    local mark = #H.chat
    API.ShowBooks(); H.advance(0.2)
    eq(ns.UI.state.tab, "books", "DecadesMarketAPI.ShowBooks opens the page")
    check(not has(chatSince(mark), "Window error"), "books page without the bookkeeper: " .. chatSince(mark))
    check(has(texts(), "Needs the Decades Bookkeeper addon"), "the page says what is missing")
    check(has(say("/dm books month"), "not loaded"), "the slash says the bookkeeper is missing")
    ns.UI.Hide()

    env.wipe()
    env.build(8501, { levels = { { 5000, 10 } }, listings = 10 })
    env.build(8502, { levels = { { 200, 50 } }, listings = 20 })
    env.commit()
    local now = time()
    local me = { character = "Tester", realm = "Test Realm" }
    local alt = { character = "Alt", realm = "Test Realm" }
    local L1 = "|cff1eff00|Hitem:8501::::::::60:::::|h[Test Item 8501]|h|r"
    local L2 = "|cff1eff00|Hitem:8502::::::::60:::::|h[Test Item 8502]|h|r"
    local rows = {
      Invoices = {
        -- a sale's mail carries money, not the item: no link; its name is matched to the post below
        { invoiceType = "seller", itemName = "Test Item 8501", playerName = "Buyer", value = 20000, count = 2, deposit = 300, consignment = 1000, time = now - 3600, source = me },
        { invoiceType = "seller", itemName = "Test Item 8501", playerName = "Buyer", value = 10000, count = 1, deposit = 150, consignment = 500, time = now - 40 * 86400, source = me },
        { invoiceType = "buyer", itemName = "Test Item 8502", playerName = "Seller", value = 4000, count = 20, deposit = 0, consignment = 0, time = now - 7200, source = alt, itemLink = L2 },
        { invoiceType = "seller", itemName = "Mystery Thing", value = 777, count = 1, deposit = 0, consignment = 39, time = now - 100, source = { character = "Tester" } },
      },
      Posting = { { itemName = "Test Item 8501", buyout = 10000, count = 3, deposit = 450, time = now - 86400, itemLink = L1, source = me } },
      Failures = { { failedType = "expired", itemName = "Test Item 8501", count = 1, time = now - 600, itemLink = L1, source = me } },
      Vendoring = {
        { vendorType = "sell", itemName = "Junk", count = 4, unitPrice = 25, time = now - 50, source = me },
        { vendorType = "purchase", itemName = "Thread", count = 2, unitPrice = 10, time = now - 50, source = alt },
      },
      VendorRepairs = { { money = 1234, time = now - 30, source = me } },
      Trades = { { moneyIn = 500, moneyOut = 0, time = now - 20, source = alt } },
    }
    local LINK = 7 * 86400
    local bk = { State = { MinTimeLoaded = now - 10 * 86400, Source = me }, Constants = { LINK_INTERVAL = LINK }, Archiving = {}, loadCalls = 0 }
    rawset(G, "decades_bookeeper", bk)
    rawset(G, "decades_bookeeper_ARCHIVE_TIMES", { 1 })
    bk.Archiving.GetRange = function(from, section)
      local out = {}
      for _, row in ipairs(rows[section] or {}) do out[#out + 1] = row end
      table.sort(out, function(a, b) return a.time > b.time end)
      return out
    end
    bk.Archiving.IsLoadedUpTo = function(t) return bk.State.MinTimeLoaded <= t end
    bk.Archiving.LoadUpTo = function(t, cb)
      bk.loadCalls = bk.loadCalls + 1
      t = t - LINK
      if bk.State.MinTimeLoaded <= t then if cb then cb() end return end
      bk.pending = function() bk.State.MinTimeLoaded = t; if cb then cb() end end
    end
    -- still starting: its archive is not open yet
    eq(Bk.Report("month", "all").reasonKey, "booksloading", "before the bookkeeper opened its archive")
    bk.State.Archive = {}
    API.BooksChanged({})

    r = Bk.Report("month", "all")
    check(r.ok and r.loading, "the older stores are opened first")
    Bk.Report("month", "all"); Bk.Report("month", "all")
    eq(bk.loadCalls, 1, "one LoadUpTo while they open, however often the page repaints")
    bk.pending()
    r = Bk.Report("month", "all")
    check(r.ok and not r.loading, "a report once they are open")
    eq(r.inc, 20638, "in"); eq(r.out, 5704, "out"); eq(r.net, 14934, "net")
    local a = r.byId[8501]
    check(a, "the sale's name was matched to the posted item's link")
    eq(a.sold, 2); eq(a.income, 19300, "value + deposit - cut"); eq(a.posted, 3); eq(a.deposits, 450); eq(a.expired, 1)
    eq(a.profit, 18850, "income - spent - deposits"); near(a.rate, 2 / 3, "sold out of finished")
    eq(a.lastSoldUnit, 10000)
    eq(r.byId[8502].bought, 20); eq(r.byId[8502].spent, 4000)
    local mystery
    for _, it in ipairs(r.items) do if it.name == "Mystery Thing" then mystery = it end end
    check(mystery and mystery.id == nil and mystery.income == 738, "a name nothing knows keeps a row of its own")
    local cats = {}
    for _, c in ipairs(r.cats) do cats[c.key] = c end
    eq(cats.ah.inc, 20038); eq(cats.ah.out, 4450, "purchases + deposits"); eq(cats.vendor.inc, 100); eq(cats.vendor.out, 20)
    eq(cats.repairs.out, 1234); eq(cats.trades.inc, 500)
    eq(Bk.Sorted(r, "profit")[1].id, 8501); eq(Bk.Sorted(r, "spent")[1].id, 8502)
    eq(rows.Invoices[1].income, nil, "the bookkeeper's rows are only read")

    local rm = Bk.Report("month", "me")
    eq(rm.inc, 20138, "this character's in (a row without a realm still counts)"); eq(rm.out, 1684, "this character's out")
    eq(rm.byId[8502], nil, "the alt's purchase is not this character's")

    r = Bk.Report("all", "all")
    check(r.loading, "all time opens every store first"); bk.pending()
    r = Bk.Report("all", "all")
    eq(r.byId[8501].sold, 3); eq(r.byId[8501].income, 28950, "the 40-day-old sale is in all time")

    -- a new row: the bookkeeper calls the API, the cache and the tooltip follow
    rows.Invoices[#rows.Invoices + 1] = { invoiceType = "seller", itemName = "Test Item 8501", value = 5000, count = 1, deposit = 150,
      consignment = 250, time = now - 5, source = me }
    API.BooksChanged({ Invoices = { rows.Invoices[#rows.Invoices] } })
    eq(Bk.Report("month", "all").byId[8501].sold, 3, "a new sale counts at once")
    H.advance(3)
    local ts = Bk.TipStats(8501)
    check(ts and ts.sold == 3, "the tooltip's 30 days were rebuilt after the change")
    ns.db.settings.tooltip = true
    local tip = tipText(8501)
    check(has(tip, "You sold (30 days)") and has(tip, "3 sold"), "the tooltip shows your sales, even for an item without a scanned price: " .. tip)
    check(has(tipText(8502), "You bought (30 days)"), "and your purchases")
    check(has(say("/dm books tooltip off"), "off"), "tooltip off")
    check(not has(tipText(8501), "You sold"), "no line when off")
    say("/dm books tooltip on")

    -- the page
    mark = #H.chat
    say("/dm books"); H.advance(0.2)
    eq(ns.UI.state.tab, "books", "/dm books opens the page")
    local page = texts()
    check(not has(chatSince(mark), "Window error"), "books page: " .. chatSince(mark))
    for _, bit in ipairs({ "item 8501", "Mystery Thing", "Auction house", "Repairs", "PROFIT", "Auctions: 4 sold", "+2g 37s" }) do
      check(has(page, bit), "the page shows " .. bit .. ": " .. string.gsub(tostring(page:match("Last 30 days.*") or page:sub(-500)), "\n", " | "):sub(1, 900))
    end
    local clicked = 0
    for _, w in ipairs(H.widgets) do
      if w.__.type == "Button" and w:IsVisible() and w.helpRef == "books:scope" then w:Click(); clicked = clicked + 1 end
    end
    eq(clicked, 1, "the characters button"); H.advance(0.2)
    eq(ns.UI.TK.uiState("books").scope, "me")
    check(has(texts(), "Tester"), "this character's books name it")
    ns.UI.TK.uiState("books").scope = nil
    ns.UI.Hide()

    local out = say("/dm books month")
    check(has(out, "Books, last 30 days") and has(out, "Auctions: 4 sold"), "/dm books month: " .. out)
    check(has(say("/dm books week me"), "(Tester)"), "/dm books week me")

    rawset(G, "decades_bookeeper", nil); rawset(G, "decades_bookeeper_ARCHIVE_TIMES", nil)
    API.BooksChanged({})
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
  end)

  step("budget: counts distinct constants, rounds sell-through, trims least valuable first at logout", function()
    local B = ns.Budget
    check(B and B.Count and B.Trim and B.RoundAll, "ns.Budget API")
    eq(B.LIMIT, 262143)
    -- keys a b c, strings x, numbers 1 2 3; the array part of {1,2,3} has no keys
    eq(B.Count({ { a = 1, b = "x", c = { 1, 2, 3 } } }), 7, "constants counted once, array keys free")
    eq(B.Count({ { 5, 5, 5 }, { 5 } }), 1, "the same number in two tables is one constant")

    -- a store whose every item carries a unique float rate and a version with its own
    local e0 = env_setup(ns)
    e0.wipe()
    local today = ns.Data.ScanDay()
    for i = 1, 120 do
      local en = e0.build(900000 + i, { listings = 6, levels = { { 1000 + i, 3 }, { 1100 + i, 9 } },
        hist = { { 1, 1000 + i, 5 }, { 2, 1001 + i, 5 }, { 30, 1002 + i, 5 } } })
      en.sr = { n = 3, s = { i + 0.123456789, i * 0.37, 0, 0, 0 }, h = { i * 1.7311, 0.5551 * i, 0, 0, 0 }, c = { 1, 1, 0, 0, 0 } }
      en.vr = { ["b1"] = { m = 5000 + i, h = { [today] = 5000 + i }, a = { [today] = 2 }, lt = time(), nm = "Ring " .. i,
        sr = { n = 1, s = { i * 0.071, 0, 0, 0, 0 }, h = { i * 0.093, 0, 0, 0, 0 }, c = { 1, 0, 0, 0, 0 } } } }
    end
    local before = B.Count({ DecadesMarketDB, DecadesMarketPrices })

    -- rounding alone: numbers become 2 decimals, nothing else moves
    local changed = B.RoundAll()
    check(changed > 0, "RoundAll changed something")
    local it = e0.items["900007"]
    near(it.sr.s[1], 7.12, "rounded to two decimals")
    eq(it.m, 1007, "prices untouched")
    eq(B.RoundAll(), 0, "idempotent")
    local afterRound = B.Count({ DecadesMarketDB, DecadesMarketPrices })
    check(afterRound < before, "rounding cut the count: " .. before .. " -> " .. afterRound)

    -- under the thresholds nothing is trimmed at logout
    H.fire_event("PLAYER_LOGOUT")
    check(ns.db.budget and not ns.db.budget.trimmed, "nothing trimmed under WARN_AT")
    check(e0.items["900007"].vr, "versions kept")

    -- over them: trimmed, least valuable first, until under TARGET
    B.WARN_AT, B.TARGET = afterRound - 50, afterRound - 120
    H.fire_event("PLAYER_LOGOUT")
    local b = ns.db.budget
    check(b and b.trimmed, "trimmed at logout")
    check(b.trimmed.after <= B.TARGET, "under the target: " .. tostring(b.trimmed.after) .. " <= " .. B.TARGET)
    check(math.abs(b.trimmed.after - B.Count({ DecadesMarketDB, DecadesMarketPrices })) <= 20, "reported count is the real one (give or take the note itself)")
    check(e0.items["900007"] and e0.items["900007"].h, "the items themselves survive a light trim")
    -- the login after says so once
    local mark = #H.chat
    H.fire_event("PLAYER_LOGIN")
    H.advance(9)
    check(has(chatSince(mark), "over the game's file limit"), "the next login says it trimmed")
    check(not ns.db.budget.trimmed, "and says it only once")
    B.WARN_AT, B.TARGET = 215000, 190000
    eq(#ns.errors, 0, "no ns errors: " .. table.concat(ns.errors, "; "))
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
    for _, key in ipairs({ "pulse", "sniper", "flips", "lists", "sell", "bags", "auctions", "ledger", "craft", "farm", "portfolio", "books", "watch", "movers", "settings", "enchanting", "reset" }) do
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
