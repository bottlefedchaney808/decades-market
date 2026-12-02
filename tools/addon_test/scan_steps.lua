-- scan_steps.lua -- scenarios for the 2.1.0 scanner, own price store, price source,
-- depth ladder, sell-through estimate, /dm scantest, vendor + ledger records.
-- Returns a table scenario-name -> function. Loaded by harness.lua with its helpers in X.
local X = ...
local H, G, CFG, SC, SRC = X.H, X.G, X.CFG, X.SC, X.SRC
local step, skip, check, eq, near, has, chatSince, ser, report = X.step, X.skip, X.check, X.eq, X.near, X.has, X.chatSince, X.ser, X.report
local dumpNow = X.dumpNow

-- ============================================================ display layer
-- Helpers shared by the display steps (also used by both_auto).
local function visible_texts()
  local out = {}
  for _, w in ipairs(H.widgets) do
    if w.__.type == "FontString" and w:IsVisible() then
      local t = w:GetText()
      if t and t ~= "" then out[#out + 1] = H.stripColor(t) end
    end
  end
  return table.concat(out, "\n")
end

local function find_widgets(pred)
  local out = {}
  for _, w in ipairs(H.widgets) do if pred(w) then out[#out + 1] = w end end
  return out
end

local function no_window_error(mark)
  local c = chatSince(mark)
  check(not has(c, "Window error"), "the window reported an error: " .. c)
end

-- the pieces of an arrow that are drawn: { width, y-from-top, height } each
local function arrow_pieces(a)
  local out = {}
  for _, t in ipairs(a.pieces) do
    if t:IsShown() then
      local p = t.__.points[1]
      out[#out + 1] = { t.__.w, -p[5], t.__.h }
    end
  end
  return out
end

local function tooltip_lines(id)
  local tip = G.GameTooltip
  tip:SetOwner(G.UIParent, "ANCHOR_RIGHT")
  tip:SetItemByID(id)
  local out = {}
  for i, l in ipairs(tip.__.lines) do
    out[i] = H.stripColor((l.left or "") .. " | " .. (l.right or ""))
  end
  return out
end

local function card_steps(ns, who)
  -- the card painted for an item: sections, headings and the empty states in words
  local UI = ns.UI
  return function(id)
    local mark = #H.chat
    UI.ShowItem(id)
    H.advance(0.3)
    no_window_error(mark)
    local t = visible_texts()
    __write(CFG.out_dir .. "/card_" .. tostring(id) .. ".txt", t)   -- what the card shows, for reading
    return t
  end
end


local M = {}

local function items_from_src(filter, scale)
  local list = {}
  for k, e in pairs(SRC.prices) do
    local id = tonumber(k)
    if id and type(e.p) == "number" and e.p > 0 then list[#list + 1] = { id = id, m = e.p, q = e.q or 1 } end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  if filter then
    local out = {}
    for i, it in ipairs(list) do if filter(i, it) then out[#out + 1] = it end end
    list = out
  end
  if scale then for _, it in ipairs(list) do it.m = scale(it) end end
  return list
end

-- hours come from mocked clock reads (a few seconds of timer jitter per scan), so compare loosely
local function approx(a, b, msg, tol)
  tol = tol or 0.01
  if type(a) ~= "number" or math.abs(a - b) > tol * math.max(1, math.abs(b)) then
    error((msg or "approx") .. ": expected about " .. tostring(b) .. ", got " .. tostring(a), 2)
  end
end

local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

local function realmItems()
  local root = rawget(G, "DecadesMarketPrices")
  if not root then return nil end
  local rec = root.realms and root.realms[H.player.realm]
  return rec and rec.items, rec
end

local function arr_eq(a, b, what)
  if #a ~= #b then error(what .. ": length " .. #a .. " vs expected " .. #b, 2) end
  for i = 1, #a do if a[i] ~= b[i] then error(what .. "[" .. i .. "]: " .. tostring(a[i]) .. " vs expected " .. tostring(b[i]), 2) end end
end

-- scan lifecycle markers by SCAN_STATE phase
local function watch_states(ns)
  H.scan_marks = {}
  ns.On("SCAN_STATE", function(phase)
    if H.scan_marks and not H.scan_marks[phase] then H.scan_marks[phase] = H.clock.t end
  end)
  H.progress = { n = 0 }
  ns.On("SCAN_PROGRESS", function(read, total, phase)
    H.progress.n = H.progress.n + 1; H.progress.read, H.progress.total, H.progress.phase = read, total, phase
  end)
end

-- start a scan and run mocked time until it ends
local function run_scan(ns, force, limit)
  H.scan_marks = {}
  H.progress.n = 0
  local t0 = H.clock.t
  local ok, why = ns.Scan.Start(force)
  local waited = 0
  while ok and ns.Scan.IsRunning() and waited < (limit or 400) do H.advance(0.5); waited = waited + 0.5 end
  return ok, why, t0
end

local function verify_store(ns, per, label)
  local items = realmItems()
  check(items, "no price store")
  local day = ns.Data.ScanDay()
  local n = 0
  for id, p in pairs(per) do
    local e = items[tostring(id)]
    check(e, label .. ": item " .. id .. " missing from the store")
    eq(e.m, p.min, "m " .. id); eq(e.h[day], p.min, "h[day] " .. id)
    check(e.l[day] == nil, "l[day] must be omitted after a single scan")
    eq(e.a[day], p.qty, "a[day] " .. id); eq(e.n, p.n, "n " .. id); eq(e.mk, p.mk, "mk " .. id)
    local ld, lx = H.expected_ladder(p)
    arr_eq(e.ld, ld, "ladder " .. id); eq(e.lx, lx, "lx " .. id)
    check(tonumber(e.lt), "ladder time")
    n = n + 1
  end
  eq(count(items), n, label .. ": number of stored items")
  return n
end

local function sample_ids(per, step_)
  local ids = {}
  for id in pairs(per) do ids[#ids + 1] = id end
  table.sort(ids)
  local out = {}
  for i = 1, #ids, step_ or 400 do out[#out + 1] = ids[i] end
  out[#out + 1] = ids[#ids]
  return out, #ids
end

-- ============================================================ shared sub-scripts
local function check_data_from_own(ns, per, W)
  local D = ns.Data
  local ids, n = sample_ids(per)
  local day0 = ns.Data.ScanDay()
  for _, id in ipairs(ids) do
    local p = per[id]
    eq(D.Price(id), p.min, "Price " .. id)
    local st = D.Stats(id)
    check(st, "Stats " .. id)
    eq(st.price, p.min); eq(st.days, 1, "days"); eq(st.qty, p.qty, "qty"); eq(st.market, p.mk, "market"); eq(st.listings, p.n)
    eq(st.changePct, nil, "no change with one day"); eq(st.trend, "flat")
    eq(D.Market(id), p.mk); eq(D.Age(id), 0)
    local h = D.History(id)
    eq(#h, 1); eq(h[1].day, day0); eq(h[1].low, p.min); eq(h[1].high, p.min); eq(h[1].qty, p.qty)
    -- depth ladder vs the independent one
    local d = D.Depth(id)
    local ld = H.expected_ladder(p)
    eq(#d, #ld / 3, "depth levels " .. id)
    local cum = 0
    for i = 1, #d do
      eq(d[i].price, ld[i * 3 - 2]); eq(d[i].qty, ld[i * 3 - 1])
      cum = cum + d[i].qty
      eq(d[i].cum, cum, "cum")
      if i > 1 then check(d[i].price > d[i - 1].price, "ladder ascending") end
    end
    eq(d.total, p.qty, "depth total"); eq(d.auctions, p.n, "depth auctions"); eq(d.market, p.mk)
    -- 'how many units at or below price X' within the exact levels
    local k = math.min(3, #p.prices)
    local x = p.prices[k]
    local want = 0
    for j = 1, k do want = want + p.by[p.prices[j]].qty end
    local got, exact = D.UnitsAtOrBelow(id, x)
    eq(got, want, "UnitsAtOrBelow " .. id); eq(exact, true)
    eq(D.UnitsAtOrBelow(id, p.min - 1) or 0, 0, "nothing below the cheapest")
    -- no sell-through evidence from a single scan
    eq(D.SellRate(id), nil, "SellRate before a second scan")
    local hrs, grade = D.TimeToSell(id, p.min)
    eq(hrs, nil, "TimeToSell without evidence is nil"); eq(grade, "none")
  end
  eq(#D.Depth(987654321), 0, "unknown item: empty depth")
  local ix = D.Index()
  eq(ix.count, n, "Index.count"); eq(ix.fresh, n, "Index.fresh")
  local mv = D.LocalMovers(5)
  eq(#mv.up, 0); eq(#mv.down, 0)   -- one day of history: no movers
  local b = D.Bags()
  check(type(b.items) == "table")
end

local function vendor_steps(ns, withAuc)
  step("vendor prices recorded at merchants (unlimited stock only), Auctionator as fallback", function()
    local D = ns.Data
    local aucId, aucVal
    if withAuc then
      for k, v in pairs(G.AUCTIONATOR_VENDOR_PRICE_CACHE) do
        if tonumber(k) and type(v) == "number" then aucId, aucVal = tonumber(k), v break end
      end
      check(aucId, "fixture has a vendor cache entry")
      eq(D.VendorBuy(aucId), aucVal, "Auctionator's value is the fallback")
    end
    eq(D.VendorBuy(2589), withAuc and D.VendorBuy(2589) or nil)
    H.merchant = { { id = 2589, price = 500, stack = 5, avail = -1 }, { id = 2592, price = 90, stack = 1, avail = -1 },
                   { id = 2318, price = 1000, stack = 1, avail = 5 }, { id = 2319, price = 0, stack = 1, avail = -1 } }
    if aucId then H.merchant[#H.merchant + 1] = { id = aucId, price = aucVal + 777, stack = 1, avail = -1 } end
    H.fire_event("MERCHANT_SHOW")
    H.advance(0.1)
    eq(ns.db.vendor[2589], 100, "per-unit price = price / stack"); eq(ns.db.vendor[2592], 90)
    eq(ns.db.vendor[2318], nil, "limited stock is not recorded"); eq(ns.db.vendor[2319], nil, "no price -> not recorded")
    eq(D.VendorBuy(2589), 100); eq(D.VendorBuy(2592), 90); eq(D.VendorBuy(2318), withAuc and D.VendorBuy(2318) or nil)
    if aucId then
      eq(D.VendorBuy(aucId), aucVal + 777, "our merchant record wins over Auctionator's")
      local raw = D.RawVendorCache()
      eq(raw[tostring(aucId)], aucVal + 777, "dump vendor_prices carries the merchant value")
      check(raw["2589"] == 100, "dump vendor_prices carries new merchant items")
      local n = 0 for k in pairs(G.AUCTIONATOR_VENDOR_PRICE_CACHE) do if k ~= "__dbversion" then n = n + 1 end end
      check(count(raw) >= n, "Auctionator's other prices are kept")
    end
    -- the second read at +1.5s and a changed stock rule
    H.merchant[1].avail = 3
    H.advance(1.6)
    H.fire_event("MERCHANT_SHOW"); H.advance(0.1)
    eq(ns.db.vendor[2589], nil, "an item that stopped being unlimited is cleared (Auctionator's rule)")
    -- merchant APIs absent -> no error
    local saved = G.GetMerchantNumItems
    rawset(G, "GetMerchantNumItems", nil)
    H.fire_event("MERCHANT_SHOW"); H.advance(2)
    rawset(G, "GetMerchantNumItems", saved)
  end)
end

local function ledger_steps(ns, withAuc)
  step("ledger from owned auctions (baseline, new posts, sold, gone) + Auctionator history merged", function()
    local D = ns.Data
    local function auc(id, item, qty, total, status)
      return { itemKey = { itemLevel = 20, itemID = item, itemSuffix = 0, battlePetSpeciesID = 0 }, quantity = qty,
               timeLeftSeconds = 3600, buyoutAmount = total, status = status or 0, auctionID = id }
    end
    -- the addon asks for the owned list whenever the auction house opens (2.5.1), so an earlier step may already
    -- have taken an empty baseline: start this one from no ledger at all
    if ns.db.ledger then ns.db.ledger[H.player.realm] = nil end
    H.ah.owned = { auc(1001, 2589, 10, 1000), auc(1002, 2592, 1, 500), auc(1003, 2319, 4, 400) }
    H.fire_owned(); H.fire_owned(); H.advance(0.3)   -- events are debounced
    local L = ns.db.ledger[H.player.realm]
    eq(#L.posts, 0, "the first list is a baseline, not postings"); eq(count(L.active), 3)
    local changes = H.msgs.LEDGER_CHANGED or 0
    H.ah.owned[#H.ah.owned + 1] = auc(1004, 2589, 9, 87)     -- posted now: 9 at 87 each (an active row carries the UNIT price)
    H.ah.owned[#H.ah.owned + 1] = auc(1005, 2318, 1, 0)      -- no buyout: ignored
    H.fire_owned(); H.advance(0.3)
    eq(#L.posts, 1); local r = L.posts[1]
    eq(r.id, 2589); eq(r.price, 87, "unit price = buyoutAmount of an active auction, not divided by its quantity"); eq(r.quantity, 9); eq(r.state, "active"); eq(r.auctionID, 1004)
    check((H.msgs.LEDGER_CHANGED or 0) > changes, "LEDGER_CHANGED fired")
    -- a row written by an older version with the price divided by the quantity is put right while it is still listed
    r.price = 9
    H.fire_owned(); H.advance(0.3)
    eq(r.price, 87, "an active ledger row takes the house's unit price")
    -- 4 of the 9 sell: the client lists a SOLD row and the ACTIVE remainder under the same auctionID
    H.ah.owned[4].quantity = 5
    table.insert(H.ah.owned, 1, auc(1004, 2589, 4, 348, 1))
    H.fire_owned(); H.advance(0.3)
    eq(L.posts[1].state, "active", "a part sale leaves the rest active")
    table.remove(H.ah.owned, 1)
    H.ah.owned[4].quantity = 9
    H.ah.owned[4].status = 1                                   -- sold
    H.ah.owned[4].buyoutAmount = 783                           -- a sold row carries the whole payment
    H.fire_owned(); H.advance(0.3)
    eq(L.posts[1].state, "sold"); check(L.posts[1].soldAt, "soldAt"); eq(L.posts[1].price, 87, "the sale does not change the posted unit price")
    H.ah.owned[#H.ah.owned + 1] = auc(1006, 2319, 2, 300)
    H.fire_owned(); H.advance(0.3)
    eq(#L.posts, 2)
    table.remove(H.ah.owned, #H.ah.owned)                      -- cancelled or expired
    H.fire_owned(); H.advance(0.3)
    eq(L.posts[2].state, "gone", "disappeared from a full list -> gone")
    -- only a full list may mark things gone
    local savedFull = G.C_AuctionHouse.HasFullOwnedAuctionResults
    G.C_AuctionHouse.HasFullOwnedAuctionResults = function() return false end
    table.remove(H.ah.owned, 1); H.fire_owned(); H.advance(0.3)
    check(L.active[1001], 'an incomplete list must not clear active auctions')
    G.C_AuctionHouse.HasFullOwnedAuctionResults = savedFull
    -- reading helpers
    ns.Data.Invalidate()
    local posts = D.MyPosts(10)
    check(#posts >= 2, "MyPosts has the ledger rows")
    for i, p in ipairs(posts) do
      check(p.id and p.price and p.quantity and p.time ~= nil, "post fields")
      if i > 1 then check(posts[i - 1].time >= p.time, "newest first") end
    end
    local raw = D.RawPostingHistory()
    local rows = raw["2589"]
    check(type(rows) == "table" and #rows >= 1, "RawPostingHistory has item 2589")
    local found
    for _, row in ipairs(rows) do if row.price == 87 and row.quantity == 9 then found = row end end
    check(found, "ledger row present in the dump-shaped history")
    if withAuc then
      local aucRows, ledgerStart = 0, nil
      for _, row in ipairs(ns.db.ledger[H.player.realm].posts) do
        if not ledgerStart or row.time < ledgerStart then ledgerStart = row.time end
      end
      for k, list in pairs(G.AUCTIONATOR_POSTING_HISTORY) do
        if tonumber(k) then for _, row in ipairs(list) do if row.time < ledgerStart then aucRows = aucRows + 1 end end end
      end
      local merged = 0
      for k, list in pairs(raw) do if tonumber(k) then merged = merged + #list end end
      check(merged >= aucRows, "Auctionator's older postings are kept (" .. merged .. " vs " .. aucRows .. ")")
      check(raw["g:45000:522"], "variant-keyed Auctionator rows are mirrored")
    end
    ns.Dump.Run(true)
    local d = dumpNow()
    local has87 = false
    for _, row in ipairs(d.posting_history["2589"] or {}) do if row.price == 87 then has87 = true end end
    check(has87, "dump.posting_history carries the ledger row")
    eq(d.meta.posting_history_items >= 1, true)
  end)
end

-- ============================================================ own_only
function M.own_only()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  X.steps_slash()
  watch_states(ns)
  local items = items_from_src()
  local W, per
  H.advance(31)                       -- let a /dm scantest from the slash loop finish
  ns.db.scan.last = nil

  step("scan refused before anything is sent (AH closed)", function()
    local mark = #H.chat
    local calls = H.ah.calls
    check(H.slash("/dm scan"))
    check(has(chatSince(mark), "open the auction house first"), chatSince(mark))
    eq(H.ah.calls, calls, "ReplicateItems must not be called")
    eq(ns.db.scan.last, nil, "cooldown must not be consumed by a refusal")
    eq(ns.Scan.Status().phase, "idle")
  end)

  step("build the 240,670-row mock auction house", function()
    W = H.make_world(items, { rows = 240670 })
    per = H.expected_aggregate(W)
    H.set_world(W)
    eq(W.count, 240670)
    local bid, incomplete = 0, 0
    for i = 1, W.count do
      if W.buyouts[i] == 0 then bid = bid + 1 end
      if not W.complete[i] then incomplete = incomplete + 1 end
    end
    check(bid > 1000 and incomplete > 10000, "world must contain bid-only and incomplete rows")
    W.bid, W.incomplete = bid, incomplete
    return string.format("%d rows, %d items, %d bid-only, %d incomplete-on-first-read", W.count, count(per), bid, incomplete)
  end)

  step("scan: full replicate with event storm, batched reader, progress, no client stall", function()
    H.open_ah()
    local mark = #H.chat
    local priceChanged0, dumpDone0 = H.msgs.PRICES_CHANGED or 0, H.msgs.DUMP_DONE or 0
    -- a second click while one is starting must not start another
    H.scan_marks = {}
    local ok = ns.Scan.Start(false)
    check(ok, "scan did not start: " .. chatSince(mark))
    eq(H.ah.calls >= 1, true)
    local callsAfterFirst = H.ah.calls
    local m2 = #H.chat
    check(not ns.Scan.Start(false)); check(has(chatSince(m2), "already running"))
    eq(H.ah.calls, callsAfterFirst, "a second click sends nothing")
    local t0 = H.clock.t
    H.advance(24)
    eq(ns.Scan.Status().phase, "requested", "still waiting for the server at +24s")
    local waited = 0
    local sawReading, maxRead = false, 0
    while ns.Scan.IsRunning() and waited < 300 do
      H.advance(0.25); waited = waited + 0.25
      local st = ns.Scan.Status()
      if st.phase == "reading" then sawReading = true; maxRead = math.max(maxRead, st.read) end
    end
    check(sawReading, "never saw the reading phase"); check(maxRead > 0)
    eq(ns.Scan.Status().phase, "idle", "scan did not finish")
    -- the storm: every event fired, the handler unregistered itself after the first
    eq(H.ah.eventsFired, 28393, "event storm size")
    local reg = H.ev_reg.REPLICATE_ITEM_LIST_UPDATE
    check(not reg or next(reg) == nil, "scan frame must be unregistered after reacting once")
    check(H.progress.n >= 5, "progress messages: " .. H.progress.n)
    eq(H.progress.total, W.count)
    local st = ns.Scan.Status()
    local t = H.chat
    local text = chatSince(mark)
    check(has(text, "scan complete"), text)
    -- the report names what the window now shows (2.3.0): the store's items and days, the source, the history
    check(has(text, "My scans: ") and has(text, "1 recorded day") and has(text, "Showing ") and has(text, "second scan day"), "scan report connects to the window: " .. text)
    eq(H.msgs.PRICES_CHANGED, priceChanged0 + 1, "PRICES_CHANGED once")
    eq(H.msgs.DUMP_DONE or 0, dumpDone0, "2.7.0: no dump is built in the same breath as the scan")
    check(ns.Dump.IsStale(), "the scan marked the dump stale (built at logout)")
    ns.Dump.Flush()
    H.scan_summary = { reading = H.scan_marks.reading - t0, done = H.scan_marks.done - H.scan_marks.reading,
                       ticks = st.ticks, maxBatchMs = st.maxBatchMs, lastSeconds = st.lastSeconds }
    check(st.maxBatchMs < 8, "a batch used " .. tostring(st.maxBatchMs) .. " ms of modelled CPU")
    return string.format("server answer +%.0fs; read+commit %.1fs in %d ticks; worst batch %.1f ms modelled CPU",
      H.scan_summary.reading, H.scan_summary.done, st.ticks, st.maxBatchMs)
  end)

  step("scan: store contents equal the independent aggregate (min, qty, auctions, market, ladder)", function()
    local n = verify_store(ns, per, "first scan")
    local items_, rec = realmItems()
    local used = 0
    for _, pp in pairs(per) do used = used + pp.n end
    eq(rec.auctions, used, "rec.auctions = rows that were priced")
    check(W.count - W.bid - used < 100, "only a handful of non-bid rows may be unpriceable")
    check(rec.scanned > 0)
    local text = table.concat(H.chat, "\\n")
    return n .. " items verified"
  end)

  step("Data serves our own scan with Auctionator absent (Price, Stats, History, Depth, Market, Index)", function()
    check_data_from_own(ns, per, W)
    eq(ns.Data.AuctionatorInstalled(), false)
    local tbl, how = ns.Data.PriceTable()
    eq(how, "own")
  end)

  step("dump from an own scan: prices_from=own_scan, additive depth block, equals the store", function()
    local d = dumpNow()
    eq(d.meta.prices_from, "own_scan"); eq(d.meta.auctionator, 0)
    eq(d.meta.price_count, count(per))
    eq(d.meta.depth_items, count(per))
    local ids = sample_ids(per)
    local day = ns.Data.ScanDay()
    for _, id in ipairs(ids) do
      local p, rec = per[id], d.prices[id]
      check(rec, "price record " .. id)
      eq(rec.p, p.min); eq(rec.t, day); eq(rec.h, p.min); eq(rec.q, p.qty); check(rec.l == nil); eq(rec.e, 1)
      local dd = d.depth[id]
      check(dd, "depth record " .. id)
      local ld, lx = H.expected_ladder(p)
      arr_eq(dd.ld, ld, "dump ladder"); eq(dd.lx, lx); eq(dd.n, p.n); eq(dd.mk, p.mk); check(dd.t)
    end
    __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", d))
    local s1 = #ser("DecadesMarketDump", d)
    return string.format("dump file %.0f KB (with depth)", s1 / 1024)
  end)

  step("saved-variable size of the price store (~%d items, 1 day of history)", function()
    local s = ser("DecadesMarketPrices", G.DecadesMarketPrices)
    __write(CFG.out_dir .. "/prices_final.lua", s)
    H.size_one_scan = #s
    return string.format("DecadesMarketPrices = %.2f MB after one scan (%d bytes/item)", #s / 1048576, math.floor(#s / count(per)))
  end)

  step("cooldown: persisted, clear refusal, /dm scan force overrides, expires after 15 minutes", function()
    check(ns.db.scan.last and ns.db.scan.last > 0, "cooldown timestamp is saved in DecadesMarketDB")
    local calls = H.ah.calls
    local mark = #H.chat
    check(H.slash("/dm scan"))
    local text = chatSince(mark)
    check(has(text, "scan refused") and has(text, "allowed in"), text)
    eq(H.ah.calls, calls)
    local left = ns.Scan.CooldownLeft()
    check(left > 800 and left <= 900, "cooldown left " .. left)
    H.advance(600)
    check(ns.Scan.CooldownLeft() < 300 and ns.Scan.CooldownLeft() > 0)
    H.advance(301)
    eq(ns.Scan.CooldownLeft(), 0, "free again after 15 minutes")
    local savedLast = ns.db.scan.last
    ns.db.scan.last = time() - 10       -- recently scanned again
    local m3 = #H.chat
    H.slash("/dm scan force")
    check(has(chatSince(m3), "scan requested"), chatSince(m3))
    eq(H.ah.calls, calls + 1, "force sends the request")
    H.reset_delivery()
    ns.Scan.Cancel()
    H.advance(1)
    -- the answer to that cancelled request must not leak into the store
    ns.db.scan.last = nil
  end)

  step("second scan a day later: history, movers, and the pair is too far apart for sell-through", function()
    H.advance(86400)   -- the next scan-day
    local before = {}
    for i = 1, W.count do end
    -- prices of even ids rise 20%, odd ids fall 10%
    local W2 = H.make_world(items, { rows = 240670 })
    for i = 1, W2.count do
      local id = W2.ids[i]
      local f = (id % 2 == 0) and 12 or 9
      if W2.buyouts[i] > 0 then
        local unit = math.floor(W2.buyouts[i] / W2.counts[i])
        W2.buyouts[i] = math.floor(unit * f / 10) * W2.counts[i]
      end
    end
    local per2 = H.expected_aggregate(W2)
    H.set_world(W2)
    local ok = run_scan(ns, false)
    check(ok, "second scan did not start")
    eq(ns.Scan.Status().phase, "idle")
    local items_, rec = realmItems()
    local day = ns.Data.ScanDay()
    local checked = 0
    for id, p in pairs(per2) do
      local e = items_[tostring(id)]
      eq(e.m, p.min, "m after scan 2"); eq(e.h[day], p.min)
      local old = per[id]
      if old then
        local prevDay = day - 1
        eq(e.h[prevDay], old.min, "yesterday's h survives"); eq(e.a[prevDay], old.qty)
      end
      checked = checked + 1
    end
    -- movers vs independent: market price (mk) on both days, evidence floor of 10 units and 3
    -- auctions on both days
    local up, down, thin = 0, 0, 0
    for id, p in pairs(per2) do
      local old = per[id]
      if old and old.mk >= 50 and p.mk >= 50 then
        if p.qty >= 10 and old.qty >= 10 and p.n >= 3 and old.n >= 3 then
          if p.mk > old.mk then up = up + 1 elseif p.mk < old.mk then down = down + 1 end
        else
          thin = thin + 1
        end
      end
    end
    local ix = ns.Data.Index()
    eq(ix.up, up, "breadth up"); eq(ix.down, down, "breadth down"); eq(ix.thin, thin, "thin items are counted, not listed")
    check(up > 100 and down > 100, string.format("up=%d down=%d thin=%d", up, down, thin))
    local mv = ns.Data.LocalMovers(3)
    check(#mv.up == 3 and #mv.down == 3)
    for _, row in ipairs(mv.up) do
      local old = per[row.id]
      near(row.pct, (row.price - old.mk) / old.mk * 100, "mover pct"); eq(row.prev, old.mk); eq(row.basis, "market")
      check(row.qty >= 10 and row.prevQty >= 10, "evidence rides on the row")
    end
    for i = 2, 3 do check(mv.up[i].pct <= mv.up[i - 1].pct) end
    -- sell-through pair is > 12h apart: discarded, and the reason recorded
    eq(rec.pairs.far, count(per2), "every pair was too far apart")
    eq(rec.pairs.used, 0)
    check(rec.pairs.hoursSincePrev > 24, "hoursSincePrev " .. tostring(rec.pairs.hoursSincePrev))
    eq(rec.pairTotals.far, count(per2))
    local anyId = next(per2)
    eq(items_[tostring(anyId)].sr, nil, "no sell-through record from a discarded pair")
    eq(ns.Data.SellRate(anyId), nil)
    -- stats now see two days
    local st = ns.Data.Stats(anyId)
    eq(st.days, 2)
    check(st.changePct ~= nil)
    -- the store grew by one day of history
    local s = ser("DecadesMarketPrices", G.DecadesMarketPrices)
    __write(CFG.out_dir .. "/prices_final.lua", s)
    return string.format("2 days of history: %.2f MB", #s / 1048576)
  end)

  vendor_steps(ns, false)
  ledger_steps(ns, false)
  step("PLAYER_LOGOUT writes the saved variables", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db))
    __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", dumpNow()))
  end)
end

-- ============================================================ both present, auto source
function M.both_auto()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(true)
  watch_states(ns)
  local items = items_from_src(function(i) return i % 2 == 0 end, function(it) return it.m * 2 end)
  local W = H.make_world(items, { rows = 60000 })
  local per = H.expected_aggregate(W)
  H.set_world(W)
  local D = ns.Data
  local scanned, unscanned
  step("before any own scan: Auctionator is the source (store empty)", function()
    local _, how = D.PriceTable()
    eq(how, "db_mixin")
    ns.db.scan.last = nil
    H.advance(31)
    ns.db.scan.last = nil
  end)
  step("own scan in auto mode: merged table, our entry wins per item, Auctionator fills the rest", function()
    H.open_ah()
    local ok = run_scan(ns, false)
    check(ok)
    verify_store(ns, per, "both_auto")
    local tbl, how = D.PriceTable()
    eq(how, "merged")
    local nUnion = 0
    for k in pairs(tbl) do if tonumber(k) then nUnion = nUnion + 1 end end
    eq(nUnion, #H.price_ids, "union = every Auctionator item (all scanned items are in it)")
    for id in pairs(per) do scanned = scanned or id end
    for _, id in ipairs(H.price_ids) do if not per[id] then unscanned = id break end end
    check(scanned and unscanned)
    eq(D.Price(scanned), per[scanned].min, "scanned item: own price")
    check(D.Price(scanned) ~= H.db[tostring(scanned)].m, "own price differs from Auctionator's (test setup)")
    eq(D.Price(unscanned), H.db[tostring(unscanned)].m, "unscanned item: Auctionator's price")
    eq(#D.Depth(unscanned), 0, "Auctionator-only item has no ladder")
    check(#D.Depth(scanned) > 0)
    eq(D.Index().count, nUnion)
    local st = D.Stats(unscanned)
    check(st and st.days >= 1)
    -- history of a scanned item: own day on top of nothing (own entry replaces the whole entry)
    -- (2.2.0: Auctionator's earlier days are carried over as imported history, our day stays on top)
    local hs = D.History(scanned)
    check(#hs > 1, "carried-over history")
    check(not hs[#hs].imported and hs[#hs].low == per[scanned].min, "the newest day is our own scan")
  end)
  step("priceSource setting: own / auctionator / auto, dump prices_from follows, bigger-dump rule holds", function()
    local nOwn = count(per)
    ns.db.settings.priceSource = "own"
    ns.Fire("SETTINGS_CHANGED", "priceSource")
    local _, how = D.PriceTable(); eq(how, "own")
    eq(D.Price(unscanned), nil, "own: Auctionator ignored"); eq(D.Price(scanned), per[scanned].min)
    eq(D.Index().count, nOwn)
    -- the 4,866-item dump from login is bigger than this own-only harvest: it must be kept
    local before = dumpNow()
    local mark = #H.chat
    ns.Dump.Run(true)
    check(dumpNow() == before, "a smaller own-only harvest must not clobber the bigger good dump")
    check(has(chatSince(mark), "kept the previous larger price set"))
    rawset(G, "DecadesMarketDump", nil); ns.Dump.state.lastRun = 0
    ns.Dump.Run(true)
    eq(dumpNow().meta.prices_from, "own_scan"); eq(dumpNow().meta.price_count, nOwn)
    ns.db.settings.priceSource = "auctionator"
    ns.Fire("SETTINGS_CHANGED", "priceSource")
    eq(D.Price(scanned), H.db[tostring(scanned)].m, "auctionator: our scan ignored")
    eq(#D.Depth(scanned), 0, "auctionator source has no ladder")
    rawset(G, "DecadesMarketDump", nil)
    ns.Dump.Run(true)
    eq(dumpNow().meta.prices_from, "db_table"); check(dumpNow().depth == nil, "no depth block from Auctionator data")
    ns.db.settings.priceSource = "bogus"       -- unknown values mean auto
    ns.Fire("SETTINGS_CHANGED", "priceSource")
    local _, how3 = D.PriceTable(); eq(how3, "merged")
    ns.db.settings.priceSource = "auto"
    ns.Fire("SETTINGS_CHANGED", "priceSource")
    rawset(G, "DecadesMarketDump", nil)
    ns.Dump.Run(true)
    local d = dumpNow()
    eq(d.meta.prices_from, "merged_scan")
    local nUnion = D.Index().count
    eq(d.meta.price_count >= nUnion, true)
    eq(d.meta.depth_items, nOwn)
    check(d.depth[scanned] and not d.depth[unscanned])
    __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", d))
  end)
  step("tooltip/window-facing reads follow the source (Stats of both kinds)", function()
    local a, b = D.Stats(scanned), D.Stats(unscanned)
    check(a and b)
    eq(a.price, per[scanned].min); eq(b.price, H.db[tostring(unscanned)].m)
    check(a.market ~= nil and b.market == nil, "market price only on own data")
  end)
  step("auto source: the entry seen more recently wins, ours on a tie", function()
    local items = realmItems()
    local key = tostring(unscanned)
    local aucE = H.db[key]
    local aucLatest = D.LatestDay(aucE)
    local aucM = aucE.m
    check(aucLatest, "Auctionator entry has a day")
    local function own(m, day)
      items[key] = { m = m, h = { [day] = m }, l = {}, a = { [day] = 5 } }
      D.Invalidate()
    end
    own(777, aucLatest - 1)
    eq(D.Price(unscanned), aucM, "Auctionator saw it more recently: its entry is used")
    local _, how = D.PriceTable(); eq(how, "merged")
    eq(D.LatestDay(D.PriceTable()[key]), aucLatest)
    own(778, aucLatest)
    eq(D.Price(unscanned), 778, "same day: ours")
    own(779, aucLatest + 1)
    eq(D.Price(unscanned), 779, "ours is more recent")
    own(780, aucLatest - 3)
    eq(D.Price(unscanned), aucM, "Auctionator is days newer than our old entry")
    -- an entry without a readable day cannot win on recency: ours is kept
    items[key] = { m = 781 }
    D.Invalidate()
    eq(D.Price(unscanned), 781, "no day on our side: ours")
    -- the other direction for a scanned item (ours is from today, Auctionator's is older or equal)
    eq(D.Price(scanned), per[scanned].min, "scanned item keeps our entry")
    items[key] = nil
    D.Invalidate()
    eq(D.Price(unscanned), aucM, "removed again: Auctionator fills in")
  end)
  step("history carry-over: Auctionator's earlier days count for an item our scanner has only just priced", function()
    local items = realmItems()
    local pick
    for _, id in ipairs(H.price_ids) do
      local rows = H.plan[id]
      if not per[id] and #rows >= 6 and rows[#rows].day == H.today and id % 13 ~= 0 then pick = id break end
    end
    check(pick, "a fixture item with weeks of Auctionator history")
    local key = tostring(pick)
    local aucE = H.db[key]
    local aucLatest = D.LatestDay(aucE)
    local aucDays = {}
    for _, d in ipairs(H.plan[pick]) do aucDays[d.day] = d end
    local own1 = H.plan[pick][#H.plan[pick] - 1].day   -- a day Auctionator also recorded: ours must win there
    -- our scanner has priced it once today (the very first own record), and once on a day Auctionator knows
    items[key] = nil
    ns.Store.SetPrice(items, key, 555, 25, own1, 560, 4)
    ns.Store.SetPrice(items, key, 777, 20, aucLatest, 790, 5)
    D.Invalidate()
    local before = ser("e", items[key])
    local hs = D.History(pick, 30)
    check(#hs > 2, "weeks of history, not one day: " .. #hs)
    local imported, own = 0, 0
    for _, r in ipairs(hs) do
      if r.imported then imported = imported + 1 else own = own + 1 end
      if r.day == aucLatest then eq(r.low, 777, "our own day is never replaced"); check(not r.imported) end
      if r.day == own1 then eq(r.low, 555); check(not r.imported, "our day stays ours") end
      if r.imported then
        local a = aucDays[r.day]
        eq(r.low, a.low, "imported low"); eq(r.high, a.high, "imported high"); eq(r.qty, a.qty, "imported quantity")
        eq(r.mkt, nil, "imported days carry no market price"); eq(r.listings, nil)
      end
    end
    eq(own, 2); check(imported >= 3, "imported days: " .. imported)
    eq(ser("e", items[key]), before, "our store was not written: the merge is a read-time view")
    eq(items[key].imp, nil, "no import marker in the store")
    local tr = D.Trend(pick)
    check(tr.n >= 4 and tr.dir ~= "none", "the trend word has history again: n=" .. tr.n .. " " .. tr.word)
    eq(tr.basis, "min", "imported days have no market price: minimum basis"); check(tr.imported >= 3)
    local ch = D.Changes(pick)
    local anyFrame = false
    for i = 1, 4 do if ch[i].pct then anyFrame = true end end
    check(anyFrame, "the 1/3/7/14-day changes see the imported days")
    local m = D.Momentum(pick)
    check(m.evidence.imported and m.evidence.imported >= 3, "momentum counts imported days (and says so)")
    -- source setting "own" (2.3.0): our prices only, but Auctionator's earlier days still count as history, marked imported
    ns.db.settings.priceSource = "own"; ns.Fire("SETTINGS_CHANGED", "priceSource")
    local ho = D.History(pick, 30)
    check(#ho > 2, "own: our two days plus the imported ones: " .. #ho)
    local ownN, impN = 0, 0
    for _, r in ipairs(ho) do if r.imported then impN = impN + 1 else ownN = ownN + 1 end end
    eq(ownN, 2, "own: our two days are not imported"); check(impN >= 3, "own: imported days are marked")
    eq(D.Price(pick), 777, "own: the price is still ours")
    check(D.Trend(pick).dir ~= "none" and D.Trend(pick).imported >= 3, "own: the trend has history again, and says part of it is imported")
    eq(ser("e", items[key]), before, "own: our store is still not written")
    ns.db.settings.priceSource = "auto"; ns.Fire("SETTINGS_CHANGED", "priceSource")
    check(#D.History(pick, 30) > 2, "auto again")
    -- Auctionator newer than ours: its whole entry is used (as before), nothing of ours is merged in
    items[key] = nil
    ns.Store.SetPrice(items, key, 111, 20, aucLatest - 3, 111, 5)
    D.Invalidate()
    eq(D.Price(pick), aucE.m, "Auctionator saw it more recently: its entry")
    items[key] = nil
    D.Invalidate()
  end)
  local paintCard = card_steps(ns)
  step("card for an item priced ONLY from Auctionator: designed empty states, trend from its history", function()
    local t = paintCard(unscanned)
    check(has(t, "from Auctionator"), "source named")
    check(has(t, "No order book for this item"), "book empty state")
    check(not has(t, "cheapest first") and not has(t, "TOTAL UP TO HERE"), "no empty chart headings above the empty state")
    check(has(t, "keeps only the lowest price"), "why")
    check(has(t, "Time to sell needs your own scans"), "time-to-sell empty state")
    check(not has(t, "Cancelled listings"), "no estimate sentence")
    eq(D.SellPlan(unscanned).state, "nodepth"); eq(#D.SellPlan(unscanned).rows, 0)
    for _, h in ipairs({ "PRICE CHANGE", "WHERE THE PRICE SITS", "14-DAY PRICE", "STATS", "ORDER BOOK", "TIME TO SELL", "PRICE SOURCE" }) do
      check(has(t, h), "heading " .. h)
    end
    local tr = D.Trend(unscanned)
    if tr and tr.dir ~= "none" then check(has(t, tr.word), "trend word " .. tr.word) end
    check(has(t, "1 DAY") and has(t, "14 DAYS"), "timeframes present")
    check(has(t, "Auctionator keeps only the lowest price per day"), "price source note")
  end)
  step("card for an own-scanned item after ONE scan: book drawn, 'needs a few scans'", function()
    local t = paintCard(scanned)
    check(has(t, "units for sale, cheapest first") and not has(t, "No order book"), "the book is drawn")
    check(has(t, "Needs a few scans a few hours apart"), "what is needed")
    check(has(t, "Your own scans"), "source named")
    eq(D.SellPlan(scanned).state, "noevidence")
  end)
  vendor_steps(ns, true)
  ledger_steps(ns, true)
  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db))
    __write(CFG.out_dir .. "/prices_final.lua", ser("DecadesMarketPrices", G.DecadesMarketPrices))
  end)
end

-- ============================================================ equivalence with an Auctionator-sourced dump
function M.equiv()
  local ns = X.ns()
  X.steps_core()
  watch_states(ns)
  -- (ids that the Auctionator fixture ages by 3-5 days are left out: the dump would record their older day)
  local items = items_from_src(function(i, it) return i % 3 == 0 and it.id % 17 ~= 0 and it.id % 19 ~= 0 and it.id % 23 ~= 0 end)
  local W = H.make_world(items, { rows = 40000 })
  local per = H.expected_aggregate(W)
  H.set_world(W)
  step("own-scan dump and Auctionator-sourced dump of the same data give the same price rows", function()
    H.logged_in = true
    -- Auctionator holds exactly what its own scan would store for these rows
    local fake = { prices = {} }
    local today = ns.Data.ScanDay0 and H.today
    for id, p in pairs(per) do fake.prices[id] = { p = p.min, t = H.today, h = p.min, q = p.qty, e = 1 } end
    X.Fx.install_auctionator(H, fake)
    H.fire_event("PLAYER_LOGIN")
    H.advance(1)
    H.open_ah()
    local ok = run_scan(ns, false)
    check(ok)
    verify_store(ns, per, "equiv")
    ns.db.settings.priceSource = "auctionator"; ns.Fire("SETTINGS_CHANGED", "priceSource")
    rawset(G, "DecadesMarketDump", nil); ns.Dump.state.lastRun = 0
    ns.Dump.Run(true)
    local da = dumpNow()
    eq(da.meta.prices_from, "db_table"); eq(da.meta.price_count, count(per))
    __write(CFG.out_dir .. "/dump_auc.lua", ser("DecadesMarketDump", da))
    ns.db.settings.priceSource = "own"; ns.Fire("SETTINGS_CHANGED", "priceSource")
    rawset(G, "DecadesMarketDump", nil)
    ns.Dump.Run(true)
    local do_ = dumpNow()
    eq(do_.meta.prices_from, "own_scan"); eq(do_.meta.price_count, count(per))
    __write(CFG.out_dir .. "/dump_own.lua", ser("DecadesMarketDump", do_))
    for id, rec in pairs(da.prices) do
      local o = do_.prices[id]
      check(o, "own dump lacks " .. id)
      for _, k in ipairs({ "p", "e", "t", "h", "l", "q" }) do eq(o[k], rec[k], "prices[" .. id .. "]." .. k) end
    end
    eq(count(do_.prices), count(da.prices))
    __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", do_))
  end)
end

-- ============================================================ failures
function M.scan_failures()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  watch_states(ns)
  local items = items_from_src(function(i) return i % 5 == 0 end)
  local W = H.make_world(items, { rows = 30000 })
  H.set_world(W)
  local function reset() ns.db.scan.last = nil; H.reset_delivery(); H.advance(31) ns.db.scan.last = nil end
  reset()
  local function storeEmpty() local it = realmItems() return it == nil or next(it) == nil end

  step("auction house closes while waiting for the server", function()
    H.open_ah()
    local mark = #H.chat
    check(ns.Scan.Start(false))
    H.advance(5)
    H.close_ah()
    check(has(chatSince(mark), "the auction house closed"), chatSince(mark))
    eq(ns.Scan.Status().phase, "idle")
    check(ns.Scan.CooldownLeft() > 0, "the request was sent, so the limit still counts")
    H.advance(30)   -- the late answer arrives into nothing
    check(storeEmpty(), "nothing may be saved")
    eq(ns.Scan.Status().phase, "idle")
  end)
  step("auction house closes mid-read: reader stops, nothing saved", function()
    reset(); H.open_ah()
    check(ns.Scan.Start(false))
    H.advance(25.1)
    local st = ns.Scan.Status()
    eq(st.phase, "reading"); check(st.read >= 0 and st.read < st.total)
    local mark = #H.chat
    H.close_ah()
    local text = chatSince(mark)
    check(has(text, "the auction house closed") and has(text, "of"), text)
    local readAtClose = ns.Scan.Status().read
    H.advance(30)
    eq(ns.Scan.Status().read, readAtClose, "reader ticker was cancelled")
    check(storeEmpty())
    check(H.pending_timers() >= 0)
  end)
  step("auction house closes while the scan is saving: the save finishes", function()
    reset(); H.open_ah()
    local per = H.expected_aggregate(W)
    local expect = count(per)
    check(expect > 600, "need more than one commit chunk, got " .. tostring(expect))
    check(ns.Scan.Start(false))
    local guard = 0
    while ns.Scan.Status().phase ~= "committing" and ns.Scan.IsRunning() and guard < 8000 do
      H.advance(0.03); guard = guard + 1
    end
    eq(ns.Scan.Status().phase, "committing", "scan did not reach the save")
    H.advance(0.03) -- one commit chunk
    local mid = realmItems()
    local midN = mid and count(mid) or 0
    check(midN > 0 and midN < expect, "one chunk wrote " .. midN .. " of " .. expect)
    local cmark = #H.chat
    check(H.slash("/dm scan cancel"))
    local ctext = chatSince(cmark)
    check(has(ctext, "already saving"), ctext)
    check(not has(ctext, "no scan is running"), ctext)
    eq(ns.Scan.Status().phase, "committing", "cancel during a save must not abort it")
    local mark = #H.chat
    H.close_ah()
    eq(ns.Scan.Status().phase, "committing", "closing the house must not abort a save")
    check(not has(chatSince(mark), "Nothing was saved"), chatSince(mark))
    guard = 0
    while ns.Scan.IsRunning() and guard < 8000 do H.advance(0.03); guard = guard + 1 end
    eq(ns.Scan.Status().phase, "idle")
    eq(count(realmItems()), expect, "every item from the scan is in the store")
    -- later steps in this scenario still expect an empty book
    local _, rec = realmItems()
    if rec then rec.items, rec.scanned, rec.auctions = {}, 0, 0 end
  end)
  step("server never answers: gives up after 120s with a plain message", function()
    reset(); H.ah.mode = "silent"; H.open_ah()
    local mark = #H.chat
    check(ns.Scan.Start(false))
    H.advance(119)
    eq(ns.Scan.Status().phase, "requested")
    H.advance(2)
    eq(ns.Scan.Status().phase, "idle")
    check(has(chatSince(mark), "did not answer within 120 seconds"), chatSince(mark))
    check(storeEmpty())
    H.ah.mode = "answer"
  end)
  step("ReplicateItems raises: reported, nothing consumed", function()
    reset(); H.open_ah()
    H.ah.raise = "boom from the client"
    local mark = #H.chat
    ns.db.scan.last = nil
    check(not ns.Scan.Start(false))
    check(has(chatSince(mark), "scan request failed") and has(chatSince(mark), "boom"), chatSince(mark))
    eq(ns.db.scan.last, nil, "a request that never left must not start the cooldown")
    H.ah.raise = nil
  end)
  step("auction house busy (throttled) and API missing are refused without sending", function()
    reset(); H.open_ah()
    local calls = H.ah.calls
    H.ah.throttleReady = false
    local mark = #H.chat
    check(not ns.Scan.Start(false)); check(has(chatSince(mark), "busy"))
    H.ah.throttleReady = true
    local savedAH = G.C_AuctionHouse
    rawset(G, "C_AuctionHouse", nil)
    mark = #H.chat
    check(not ns.Scan.Start(false)); check(has(chatSince(mark), "no auction-house replicate API"))
    rawset(G, "C_AuctionHouse", savedAH)
    eq(H.ah.calls, calls)
  end)
  step("error while reading a row: scan aborts cleanly, nothing saved", function()
    reset(); H.open_ah()
    H.ah.failAt = 1200
    local mark = #H.chat
    local nerr = #ns.errors
    check(ns.Scan.Start(false))
    H.advance(60)
    check(#ns.errors == nerr + 1 and has(ns.errors[#ns.errors], "mock: GetReplicateItemInfo failed"), "the failure is logged")
    ns.errors[#ns.errors] = nil      -- expected, do not fail the step on it
    eq(ns.Scan.Status().phase, "idle")
    check(has(chatSince(mark), "error while reading"), chatSince(mark))
    check(storeEmpty())
    H.ah.failAt = nil
  end)
  step("a scan that works after all that: saved, summary line, dump", function()
    reset(); H.open_ah()
    local ok = run_scan(ns, false)
    check(ok)
    local per = H.expected_aggregate(W)
    verify_store(ns, per, "after failures")
    ns.Dump.Flush()
    eq(dumpNow().meta.prices_from, "own_scan")
  end)
  step("scantest raising is reported and refunds the cooldown", function()
    reset()
    H.ah.raise = "client says no"
    local mark = #H.chat
    ns.db.scan.last = nil
    check(not ns.Scan.Test())
    local text = chatSince(mark)
    check(has(text, "scantest verdict") and has(text, "raised") and has(text, "client says no"), text)
    eq(ns.db.scan.last, nil)
    local t = ns.db.scan.lastTest
    check(t and t.raised and has(t.verdict, "REFUSED LOCALLY"), "saved verdict")
    H.ah.raise = nil
  end)
  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db))
  end)
end

-- ============================================================ /dm scantest
local function scantest_common(answers)
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  watch_states(ns)
  local items = items_from_src(function(i) return i % 4 == 0 end)
  local W = H.make_world(items, { rows = 30000 })
  H.set_world(W)
  H.advance(31); ns.db.scan.last = nil
  H.ah.answersClosed = answers
  step(answers and "scantest, auction house closed, server answers: verdict + processed as a normal scan"
        or "scantest, auction house closed, server silent: plain verdict after 30s", function()
    eq(H.ah.open, false)
    eq(ns.Scan.Status().auctionHouseOpen, false)
    local mark = #H.chat
    check(H.slash("/dm scantest"))
    local text = chatSince(mark)
    check(has(text, "called ReplicateItems()") and has(text, "closed"), text)
    eq(H.ah.calls >= 1, true)
    -- shares the cooldown and the running state: cannot be spammed
    local m2 = #H.chat
    H.slash("/dm scantest")
    check(has(chatSince(m2), "already running"))
    if answers then
      H.advance(26)
      local t = ns.db.scan.lastTest
      check(t, "outcome saved in DecadesMarketDB")
      check(has(t.verdict, "ANSWERED"), tostring(t.verdict))
      check(t.events >= 1 and t.afterRows == W.count and (t.beforeRows or 0) == 0 and t.called == true, "record fields")
      check(has(chatSince(mark), "Processing it as a normal scan"))
      local waited = 0
      while ns.Scan.IsRunning() and waited < 200 do H.advance(0.5); waited = waited + 0.5 end
      local per = H.expected_aggregate(W)
      verify_store(ns, per, "scantest scan")
      check(has(chatSince(mark), "scan complete"))
    else
      H.advance(29)
      eq(ns.Scan.Status().phase, "requested")
      H.advance(2)
      eq(ns.Scan.Status().phase, "idle")
      local t = ns.db.scan.lastTest
      check(t and has(t.verdict, "SILENT"), tostring(t and t.verdict))
      eq(t.events, 0); eq(t.beforeRows, 0); eq(t.afterRows, 0); eq(t.called, true); eq(t.returned, "nothing")
      local text2 = chatSince(mark)
      check(has(text2, "scantest verdict: SILENT") and has(text2, "0 REPLICATE_ITEM_LIST_UPDATE") and has(text2, "read 0 before and 0 after"), text2)
      local it = realmItems()
      check(it == nil or next(it) == nil, "nothing saved when silent")
    end
    -- shared cooldown
    local m3 = #H.chat
    H.slash("/dm scantest")
    check(has(chatSince(m3), "scan refused") and has(chatSince(m3), "allowed in"), chatSince(m3))
    local m4 = #H.chat
    H.open_ah(); H.slash("/dm scan")
    check(has(chatSince(m4), "scan refused"), "normal scan shares the cooldown")
    -- the record is part of the saved variables
    local tests = ns.db.scan.tests
    eq(#tests, 1)
  end)
  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db))
    if rawget(G, "DecadesMarketPrices") then __write(CFG.out_dir .. "/prices_final.lua", ser("DecadesMarketPrices", G.DecadesMarketPrices)) end
  end)
end
function M.scantest_answer() scantest_common(true) end
function M.scantest_silent() scantest_common(false) end

-- ============================================================ sell-through over a scripted sequence
-- worlds are hand-written: one row per price level, so the true sold / expired /
-- cancelled units are known exactly.
local function world_from(spec)
  local W = { ids = {}, counts = {}, buyouts = {}, tls = {}, complete = {}, count = 0 }
  for id, levels in pairs(spec) do
    for _, lv in ipairs(levels) do
      -- two rows per level (qty split) so the aggregation has to merge them
      local q = lv[2]
      local parts = (q >= 2) and { math.floor(q / 2), q - math.floor(q / 2) } or { q }
      for _, c in ipairs(parts) do
        W.count = W.count + 1
        local n = W.count
        W.ids[n], W.counts[n], W.buyouts[n], W.tls[n], W.complete[n] = id, c, lv[1] * c, lv[3], true
      end
    end
  end
  return W
end

function M.sellthrough()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  watch_states(ns)
  local D = ns.Data
  H.advance(31); ns.db.scan.last = nil
  local A, B, C_, Dd = 5001, 5002, 5003, 5004
  local worlds = {}
  worlds[1] = {
    [A] = { { 100, 10, 3 }, { 101, 5, 3 }, { 105, 8, 3 }, { 110, 20, 3 }, { 120, 15, 3 }, { 130, 30, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 40, 3 } },
    [B] = { { 200, 10, 1 }, { 205, 10, 3 } },
    [C_] = { { 1000, 10, 3 } },
    [Dd] = { { 300, 10, 0 } },
  }
  worlds[2] = {   -- 2h later
    [A] = { { 100, 4, 3 }, { 105, 8, 3 }, { 110, 15, 3 }, { 120, 25, 3 }, { 130, 30, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 30, 3 } },
    [B] = { { 205, 10, 3 } },                        -- the Medium-band level at 200 is gone: expired, not sold
    [C_] = { { 1000, 10, 3 } },
    [Dd] = { { 301, 10, 3 } },                       -- everything at 300 was about to expire
  }
  worlds[3] = {   -- 14h after that: too far apart, far bigger changes that must be ignored
    [A] = { { 100, 4, 3 }, { 105, 8, 3 }, { 110, 15, 3 }, { 120, 25, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 30, 3 } },
    [B] = { { 205, 1, 3 } },
    [C_] = { { 1000, 1, 3 } },
    [Dd] = { { 301, 10, 3 } },
  }
  worlds[4] = {   -- 3h after scan 3
    [A] = { { 100, 1, 3 }, { 105, 2, 3 }, { 110, 15, 3 }, { 120, 25, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 30, 3 } },
    [B] = { { 205, 1, 3 } },
    [C_] = { { 1000, 1, 3 } },
    [Dd] = { { 301, 10, 3 } },
  }
  worlds[5] = {   -- only 3 minutes later (forced): too close
    [A] = { { 100, 1, 3 } },
  }
  local function do_scan(n, gapHours, force)
    H.advance(gapHours * 3600)
    local W = world_from(worlds[n])
    H.set_world(W)
    H.open_ah()
    local ok = run_scan(ns, force)
    check(ok, "scan " .. n .. " did not start")
    eq(ns.Scan.Status().phase, "idle")
    return W
  end
  local function items_()
    local it, rec = realmItems()
    return it, rec
  end
  local function sellOf(id)
    local it = items_()
    return it[tostring(id)].sr
  end
  H.ah.storm = 50
  H.ah.delay = 2

  step("scan 1: ladders recorded, no sell-through yet", function()
    local W = do_scan(1, 0)
    local it, rec = items_()
    local e = it[tostring(A)]
    -- ladder for A: 8 exact levels (100..150) + bucket 5 (160) -> 9 levels
    local ld = e.ld
    eq(#ld, 27); eq(e.lx, 8)
    arr_eq({ ld[1], ld[2], ld[3] }, { 100, 10, 3 }, "level 1")
    arr_eq({ ld[22], ld[23], ld[24] }, { 150, 12, 3 }, "level 8")
    arr_eq({ ld[25], ld[26], ld[27] }, { 160, 40, 3 }, "bucket beyond +50%")
    eq(e.n, 18, "auctions = rows (two per level)")
    eq(rec.pairs.noprev, 4); eq(rec.pairs.used, 0)
    eq(D.SellRate(A), nil); eq(it[tostring(A)].sr, nil)
    -- depth and 'units at or below' against the script
    local d = D.Depth(A)
    eq(#d, 9); eq(d.total, 146, "10+5+8+20+15+30+6+12+40"); eq(d[9].bucket, true); eq(d[8].bucket, false)
    eq(select(1, D.UnitsAtOrBelow(A, 110)), 43, "10+5+8+20")
    eq(D.UnitsAtOrBelow(A, 99), 0, 'nothing listed at or below 99')
  end)

  step("scan 2 (+2h): sold units counted per bucket, expired/untestable levels not counted", function()
    do_scan(2, 2)
    local it, rec = items_()
    local sr = sellOf(A)
    check(sr, "A has sell-through")
    -- hand-derived: bucket1 (100,101): (10-4)+(5-0)=11; bucket2 (105,110): 0+5; bucket3 (120): new listings only -> 0;
    -- bucket4 (130,140,150): 0; bucket5 (160): 40-30=10
    local want = { 11, 5, 0, 0, 10 }
    for b = 1, 5 do
      near(sr.s[b], want[b], "A sold bucket " .. b); approx(sr.h[b], 2, "A hours bucket " .. b); eq(sr.c[b], 1, "A pairs bucket " .. b)
    end
    eq(sr.n, 1)
    -- B: level 200 (Medium band) vanished but could have expired within 2h -> untestable; 205 unchanged
    local srB = sellOf(B)
    check(srB, "B has a record (bucket 2 was testable)")
    for b = 1, 5 do near(srB.s[b], 0, "B sold bucket " .. b) end
    near(srB.h[1], 0, "B bucket 1 had no testable units"); approx(srB.h[2], 2, "B bucket 2 observed")
    -- C: unchanged
    for b = 1, 5 do near(sellOf(C_).s[b], 0) end
    -- D: only a Short-band level existed: nothing testable, no record, counted as 'expiring'
    eq(it[tostring(Dd)].sr, nil, "D: nothing testable")
    eq(rec.pairs.used, 3); eq(rec.pairs.expiring, 1); eq(rec.pairs.far, 0)
    approx(rec.pairs.hoursSincePrev, 2, "hours between scans")
    -- one pair is not enough to quote a time
    local hrs, grade, info = D.TimeToSell(A, 105)
    eq(hrs, nil); eq(grade, "none"); check(has(info.reason, "not enough"), info.reason)
    local sr1 = D.SellRate(A)
    eq(sr1.grade, "none"); eq(sr1.pairs, 1)
    approx(sr1.buckets[1].rate, 11 / 2, "bucket 1 rate (units/hour)")
    approx(sr1.buckets[5].rate, 10 / 2, "bucket 5 rate")
  end)

  step("scan 3 (+14h): too far apart, discarded and recorded; ladders still advance", function()
    local before = {}
    for b = 1, 5 do before[b] = sellOf(A).s[b] end
    do_scan(3, 14)
    local it, rec = items_()
    for b = 1, 5 do near(sellOf(A).s[b], before[b], "A unchanged by a discarded pair " .. b) end
    eq(rec.pairs.far, 4, "all four items too far apart"); eq(rec.pairs.used, 0)
    approx(rec.pairs.hoursSincePrev, 14, "14h gap recorded")
    eq(rec.pairTotals.far, 4); eq(rec.pairTotals.used, 3)
    eq(sellOf(A).n, 1)
    eq(#it[tostring(A)].ld, 21, "ladder reflects the latest scan (7 levels)")
  end)

  step("scan 4 (+3h): second usable pair, decay applied, grade 'low', time-to-sell computed", function()
    do_scan(4, 3)
    local it, rec = items_()
    eq(rec.pairs.used, 4, 'all four items had a usable pair')
    local sr = sellOf(A)
    -- previous ladder = scan 3. bucket1: 100 4->1 sold 3; bucket2: 105 8->2 sold 6, 110 same; b3: 120 same; b4: 140,150 same; b5: 160 same.
    local want_new = { 3, 6, 0, 0, 0 }
    local want_old = { 11, 5, 0, 0, 10 }
    for b = 1, 5 do
      near(sr.s[b], want_old[b] * 0.95 + want_new[b], "A sold bucket " .. b)
      approx(sr.h[b], 2 * 0.95 + 3, "A hours bucket " .. b)
      eq(sr.c[b], 2, "pairs bucket " .. b)
    end
    eq(sr.n, 2)
    local rate = D.SellRate(A)
    eq(rate.grade, "low"); eq(rate.pairs, 2)
    approx(rate.hours, 2 * 0.95 + 3, "evidence hours")
    -- TimeToSell(105): units at or below 105 in the latest ladder = 1 + 2; rate = bucket1 + bucket2
    local r1 = sr.s[1] / sr.h[1]
    local r2 = sr.s[2] / sr.h[2]
    approx(r1, (11 * 0.95 + 3) / (2 * 0.95 + 3), "bucket 1 rate", 0.01)
    local hrs, grade, info = D.TimeToSell(A, 105)
    eq(grade, "low"); eq(info.queue, 3); eq(info.bucket, 2)
    near(hrs, 3 / (r1 + r2), "TimeToSell(A, 105) hours")
    -- a price in the cheapest bucket uses only that bucket's rate
    local h1, g1, i1 = D.TimeToSell(A, 100)
    near(h1, 1 / r1, "TimeToSell(A, 100)"); eq(i1.queue, 1)
    -- an undercut price (below the cheapest) still waits for one unit's worth
    local h0 = D.TimeToSell(A, 90)
    near(h0, 1 / r1, "below the cheapest: one unit's wait")
    -- a price far above (bucket 5) adds every bucket's rate and the whole queue
    local h5, _, i5 = D.TimeToSell(A, 200)
    eq(i5.bucket, 5)
    local r5 = sr.s[5] / sr.h[5]
    near(h5, i5.queue / (r1 + r2 + 0 + 0 + r5), "TimeToSell(A, 200)")
    -- C had two pairs but no sale was ever seen: no estimate, with the reason
    local hc, gc, ic = D.TimeToSell(C_, 1000)
    eq(hc, nil); check(has(ic.reason, "no sales observed"), ic.reason)
    -- B: one unit left, one bucket observed, no sales
    local hb = D.TimeToSell(B, 205)
    eq(hb, nil)
    -- unknown item / no price
    eq(D.TimeToSell(987654321, 100), nil); eq(D.TimeToSell(A, nil), nil); eq(D.SellRate(987654321), nil)
    -- grade thresholds
    eq(D.SellGrade(8, 24, 30), "good"); eq(D.SellGrade(4, 8, 10), "fair"); eq(D.SellGrade(2, 2, 3), "low"); eq(D.SellGrade(1, 100, 100), "none")
  end)

  step("scan 5 (+3 min, forced): too close, discarded and recorded", function()
    local before = sellOf(A).n
    do_scan(5, 0.05, true)
    local it, rec = items_()
    eq(rec.pairs.near, 1, "A compared too soon"); eq(rec.pairs.used, 0)
    eq(sellOf(A).n, before)
    return string.format("pair totals: %s", (function()
      local t = {}
      for k, v in pairs(rec.pairTotals) do t[#t + 1] = k .. "=" .. v end
      table.sort(t) return table.concat(t, " ")
    end)())
  end)

  step("saved variables stay small per item (ladder + sell-through)", function()
    local s = ser("DecadesMarketPrices", G.DecadesMarketPrices)
    __write(CFG.out_dir .. "/prices_final.lua", s)
    __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db))
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/dump_final.lua", ser("DecadesMarketDump", dumpNow()))
    return #s .. " bytes for 4 items"
  end)
end


function M.display()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  watch_states(ns)
  local D, UI = ns.Data, ns.UI
  H.advance(31); ns.db.scan.last = nil
  local A, B, C_, Dd, E, F, G9 = 5001, 5002, 5003, 5004, 5005, 5006, 5009
  local worlds = {}
  worlds[1] = {
    [A] = { { 100, 10, 3 }, { 101, 5, 3 }, { 105, 8, 3 }, { 110, 20, 3 }, { 120, 15, 3 }, { 130, 30, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 40, 3 } },
    [B] = { { 200, 10, 1 }, { 205, 10, 3 } },
    [C_] = { { 1000, 10, 3 } },
    [Dd] = { { 300, 10, 0 } },
  }
  worlds[2] = {
    [A] = { { 100, 4, 3 }, { 105, 8, 3 }, { 110, 15, 3 }, { 120, 25, 3 }, { 130, 30, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 30, 3 } },
    [B] = { { 205, 10, 3 } },
    [C_] = { { 1000, 10, 3 } },
    [Dd] = { { 301, 10, 3 } },
  }
  worlds[3] = {
    [A] = { { 100, 4, 3 }, { 105, 8, 3 }, { 110, 15, 3 }, { 120, 25, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 30, 3 } },
    [B] = { { 205, 1, 3 } },
    [C_] = { { 1000, 1, 3 } },
    [Dd] = { { 301, 10, 3 } },
  }
  worlds[4] = {   -- 3h after scan 3; E is seen for the first time: a ladder, no pair yet
    [A] = { { 100, 1, 3 }, { 105, 2, 3 }, { 110, 15, 3 }, { 120, 25, 3 }, { 140, 6, 3 }, { 150, 12, 3 }, { 160, 30, 3 } },
    [B] = { { 205, 1, 3 } },
    [C_] = { { 1000, 1, 3 } },
    [Dd] = { { 301, 10, 3 } },
    [E] = { { 50, 6, 3 }, { 52, 4, 3 }, { 60, 9, 3 } },
    [F] = { { 100, 3, 3 }, { 101, 3, 3 }, { 102, 3, 3 }, { 103, 3, 3 }, { 104, 3, 3 }, { 105, 3, 3 }, { 106, 3, 3 }, { 107, 3, 3 },
            { 115, 5, 3 }, { 135, 4, 3 }, { 200, 2, 3 } },
  }
  local function do_scan(n, gapHours)
    H.advance(gapHours * 3600)
    H.set_world(world_from(worlds[n]))
    H.open_ah()
    local ok = run_scan(ns, false)
    check(ok, "scan " .. n .. " did not start")
  end
  H.ah.storm = 50
  H.ah.delay = 2
  -- the client knows these items (names, sell prices) except C_ and E
  for _, id in ipairs({ A, B, Dd }) do H.item_cache[id] = true end
  H.item_sell = { [A] = 500, [B] = 20, [Dd] = 0 }

  step("four scans: A has depth and sell-through evidence, E depth only, C two pairs and no sale", function()
    do_scan(1, 0); do_scan(2, 2); do_scan(3, 14); do_scan(4, 3)
    local d = D.Depth(A)
    check(#d >= 7, "A depth")
    check(D.SellRate(A) and D.SellRate(A).pairs == 2, "A has two usable pairs")
    eq(D.SellRate(E), nil, "E has no sell-through evidence")
    check(#D.Depth(E) == 3, "E depth")
    local df = D.Depth(F)
    eq(#df, 11, "F: 8 exact levels and 3 buckets"); eq(df.exact, 8)
  end)

  -- ---------------------------------------------------------------- classification
  step("Data.Classify: scripted histories (one point, two points, gaps, every strength, bottoming, topping)", function()
    local function days(lows, highs)
      local t = {}
      for i, v in ipairs(lows) do t[i] = { day = 100 + i * 2, low = v, high = (highs and highs[i]) or v } end -- every other day: gaps
      return t
    end
    local C = D.Classify
    local function expect(name, lows, price, dir, strength, word, highs)
      local r = C(days(lows, highs), price)
      eq(r.dir, dir, name .. " dir"); eq(r.strength, strength, name .. " strength"); eq(r.word, word, name .. " word")
      return r
    end
    local r = expect("empty", {}, 100, "none", 0, "Not enough history")
    eq(r.n, 0)
    expect("one point", { 100 }, 100, "none", 0, "Not enough history")
    r = expect("two points", { 100, 130 }, 130, "none", 0, "Not enough history")
    check(r.lo == 100 and r.hi == 130, "range is still reported with two points")
    eq(C(nil, 100).word, "Not enough history"); eq(C({}, nil).dir, "none"); eq(C(days({ 100, 100, 100 }), 0).dir, "none", "price 0")
    expect("flat", { 100, 100, 100, 100 }, 100, "flat", 0, "Flat")
    expect("flat within 3%", { 100, 100, 100, 100 }, 102.9, "flat", 0, "Flat")
    r = expect("drifting up", { 100, 100, 100, 100 }, 105, "up", 1, "Drifting up"); near(r.pct, 5, "pct")
    expect("rising", { 100, 100, 100, 100 }, 112, "up", 2, "Rising")
    expect("spiking", { 100, 100, 100, 100 }, 130, "up", 3, "Spiking")
    expect("drifting down", { 100, 100, 100, 100 }, 95, "down", 1, "Drifting down")
    expect("falling", { 100, 100, 100, 100 }, 88, "down", 2, "Falling")
    expect("crashing", { 100, 100, 100, 100 }, 70, "down", 3, "Crashing")
    expect("exactly 3%", { 100, 100, 100 }, 103, "up", 1, "Drifting up")
    expect("exactly 8%", { 100, 100, 100 }, 108, "up", 2, "Rising")
    expect("exactly 20%", { 100, 100, 100 }, 120, "up", 3, "Spiking")
    expect("three points are enough", { 100, 100, 112 }, 112, "up", 2, "Rising")
    -- bottoming: one earlier day reached 130, the price now sits on the floor and is not falling
    r = expect("bottoming", { 100, 100, 100, 100 }, 101, "flat", 0, "Bottoming", { 130, 100, 100, 100 })
    check(r.pos < 0.2 and r.spread >= 0.1, "bottoming needs a low place in a wide range")
    -- topping: one earlier day dipped to 90, the price is at the top of the range and not rising
    r = expect("topping", { 90, 100, 100, 100 }, 99, "flat", 0, "Topping")
    check(r.pos > 0.8)
    -- a falling price at the floor is falling, not bottoming; a rising one at the top is rising
    expect("falling at the floor", { 120, 110, 100, 90 }, 91, "down", 2, "Falling")
    r = expect("falling slowly at the floor", { 100, 100, 100, 100, 100 }, 94, "down", 1, "Drifting down", { 130, 100, 100, 100, 100 })
    expect("rising at the top stays rising", { 80, 100, 100, 100 }, 110, "up", 2, "Rising")
    -- a narrow range never talks about bottoms and tops
    expect("narrow range", { 100, 101, 100, 100 }, 100, "flat", 0, "Flat")
  end)

  step("Data.ChangesFor: 'N days ago' is the latest recorded day minus N, nearest earlier day within a tolerance", function()
    local function mk(list) local t = {} for i, p in ipairs(list) do t[i] = { day = p[1], low = p[2], high = p[2] } end return t end
    local CF = D.ChangesFor
    local function pcts(rows) local o = {} for i, r in ipairs(rows) do o[i] = r.pct end return o end
    -- every day recorded: exact days
    local r = CF(mk({ { 86, 50 }, { 90, 80 }, { 93, 100 }, { 95, 120 }, { 96, 130 }, { 97, 140 }, { 99, 160 }, { 100, 200 } }), 100, 200)
    near(r[1].pct, (200 - 160) / 160 * 100, "1d (day 99)"); eq(r[1].span, 1)
    near(r[2].pct, (200 - 140) / 140 * 100, "3d (day 97)")
    near(r[3].pct, (200 - 100) / 100 * 100, "7d (day 93)")
    near(r[4].pct, (200 - 50) / 50 * 100, "14d (day 86)")
    -- gaps: day 99 missing -> no 1-day value (tolerance 0); day 97 missing -> day 96 stands in (tolerance 1)
    r = CF(mk({ { 80, 10 }, { 92, 100 }, { 96, 130 }, { 98, 150 }, { 100, 200 } }), 100, 200)
    eq(r[1].pct, nil, "1d: day 99 was not scanned and nothing may stand in"); eq(r[1].refDay, nil)
    near(r[2].pct, (200 - 130) / 130 * 100, "3d: day 97 missing, day 96 within tolerance 1"); eq(r[2].span, 4, "span is reported")
    near(r[3].pct, (200 - 100) / 100 * 100, "7d: day 93 missing, day 92 within tolerance 2")
    eq(r[4].pct, nil, "14d: day 86 missing and nothing within 3 days (day 80 is too far)")
    -- tolerance edges: 3d allows 1 day earlier, not 2; 7d allows 2, not 3; 14d allows 3, not 4
    eq(CF(mk({ { 95, 100 }, { 100, 200 } }), 100, 200)[2].pct, nil, "3d: day 95 is 2 days before the target")
    check(CF(mk({ { 96, 100 }, { 100, 200 } }), 100, 200)[2].pct ~= nil, "3d: day 96 is 1 day before")
    eq(CF(mk({ { 90, 100 }, { 100, 200 } }), 100, 200)[3].pct, nil, "7d: day 90 is 3 days before the target")
    check(CF(mk({ { 91, 100 }, { 100, 200 } }), 100, 200)[3].pct ~= nil, "7d: day 91 is 2 days before")
    eq(CF(mk({ { 82, 100 }, { 100, 200 } }), 100, 200)[4].pct, nil, "14d: day 82 is 4 days before")
    check(CF(mk({ { 83, 100 }, { 100, 200 } }), 100, 200)[4].pct ~= nil, "14d: day 83 is 3 days before")
    -- a LATER day never stands in
    eq(CF(mk({ { 99, 150 }, { 100, 200 } }), 100, 200)[2].pct, nil, "3d: only day 99 exists, which is after the target")
    -- one point, no history, no price
    for _, rr in ipairs(CF(mk({ { 100, 200 } }), 100, 200)) do eq(rr.pct, nil, "one point -> no value") end
    for _, rr in ipairs(CF({}, nil, nil)) do eq(rr.pct, nil) end
    eq(#CF({}, nil, nil), 4)
    eq(r[1].days, 1); eq(r[2].days, 3); eq(r[3].days, 7); eq(r[4].days, 14)
  end)

  -- ---------------------------------------------------------------- history on A + the synthetic items
  local latest
  local function putItem(id, m, offs)
    local it = realmItems()
    local e = { m = m, h = {}, l = {}, a = {} }
    for off, v in pairs(offs) do e.h[latest - off] = v end
    it[tostring(id)] = e
  end
  step("history for A with gaps: trend, timeframes and range come from the same days", function()
    local it = realmItems()
    local e = it[tostring(A)]
    latest = D.LatestDay(e)
    check(latest, "A has a latest day")
    for off, v in pairs({ [1] = 95, [2] = 90, [4] = 88, [7] = 80, [9] = 70 }) do e.h[latest - off] = v end
    D.Invalidate()
    eq(D.Price(A), 100)
    local tr = D.Trend(A)
    check(tr, "Trend(A)")
    eq(tr.n, 6, "six recorded days (gaps at 3, 5, 6, 8)")
    eq(tr.dir, "up"); eq(tr.strength, 2); eq(tr.word, "Rising")
    near(tr.pct, (100 - (70 + 80 + 88 + 90 + 95) / 5) / ((70 + 80 + 88 + 90 + 95) / 5) * 100, "pct = price vs the average of the earlier days")
    near(D.Stats(A).changePct, tr.pct, "the arrow and the list's percentage are the same number")
    local ch = D.Changes(A)
    near(ch[1].pct, 5 / 95 * 100, "1 day"); near(ch[2].pct, 12 / 88 * 100, "3 days -> day 4 stands in"); eq(ch[2].span, 4)
    near(ch[3].pct, 25, "7 days"); eq(ch[4].pct, nil, "14 days: history does not reach back")
    local rg = D.Range(A)
    eq(rg.lo, 70); eq(rg.hi, 100); eq(rg.price, 100); near(rg.pos, 1, "at the top of its range"); near(rg.avg, (70 + 80 + 88 + 90 + 95 + 100) / 6)
    eq(D.Trend(987654321), nil); eq(D.Range(987654321), nil)
    eq(D.Changes(987654321)[1].pct, nil)
  end)

  -- ---------------------------------------------------------------- shared components
  step("trend arrow component: shapes, direction, reset on every Set, faded when old", function()
    local parent = G.CreateFrame("Frame", nil, G.UIParent)
    local a = UI.NewArrow(parent)
    local function set(dir, strength, age) a:Set({ dir = dir, strength = strength, age = age }) return arrow_pieces(a) end
    local p3 = set("up", 3); eq(#p3, 9, "spiking up: two heads and a shaft"); eq(a.kind, "up3")
    local p2 = set("up", 2); eq(#p2, 5, "moving up: one head and a shaft"); eq(a.kind, "up2")
    local p1 = set("up", 1); eq(#p1, 3, "drifting up: a small head"); eq(a.kind, "up1")
    eq(p2[1][1], 1); eq(p2[1][2], 2, "up: the tip is at the top"); eq(p2[4][1], 7); eq(p2[5][2], 6, "up: shaft below the head")
    local d2 = set("down", 2)
    eq(#d2, 5); eq(d2[1][1], 1); eq(d2[1][2], 11, "down: the tip is at the bottom"); eq(d2[4][2], 8); eq(d2[5][2], 2, "down: shaft above the head")
    eq(#set("down", 3), 9); eq(#set("down", 1), 3)
    local fl = set("flat", 0); eq(#fl, 1); eq(fl[1][1], 9); eq(a.kind, "flat")
    local none = set("none", 0); eq(#none, 1); eq(none[1][1], 5); eq(a.kind, "none")
    a:Set(nil); eq(#arrow_pieces(a), 1); eq(a.kind, "none")
    set("up", 3, 5); near(a:GetAlpha(), 0.5, "an old price fades the arrow")
    set("up", 3, 1); near(a:GetAlpha(), 1, "alpha is reset by the next Set")
    set("up", 3); set("flat", 0); eq(#arrow_pieces(a), 1, "no leftover pieces from the previous Set")
    -- every real classification renders without error
    for _, tr in ipairs({ D.Classify({ { day = 1, low = 1, high = 1 } }, 1), D.Trend(A) }) do a:Set(tr) end
  end)

  step("range bar component: marker at the price, average tick, compact and full", function()
    local parent = G.CreateFrame("Frame", nil, G.UIParent)
    local compact = UI.NewRange(parent, 44, true)
    local full = UI.NewRange(parent, 300, false)
    local info = { lo = 100, hi = 200, avg = 120, price = 150, pos = 0.5, n = 8 }
    compact:Set(info)
    check(compact.mark:IsShown() and compact.avg:IsShown(), "marker and average shown")
    eq(compact.mark.__.points[1][4], math.floor(0.5 * (44 - 3) + 0.5), "marker x at the middle of the track")
    compact:Set({ lo = 100, hi = 200, avg = 120, price = 100, pos = 0, n = 8 }); eq(compact.mark.__.points[1][4], 0, "at the low end")
    compact:Set({ lo = 100, hi = 200, avg = 120, price = 200, pos = 1, n = 8 }); eq(compact.mark.__.points[1][4], 41, "at the high end")
    compact:Set(nil); check(not compact.mark:IsShown() and not compact.avg:IsShown(), "reset by Set(nil)")
    compact:Set({ lo = 100, hi = 100, flat = true, price = 100, n = 5 }); check(not compact.mark:IsShown(), "a single-price range draws no marker")
    full:Set({ lo = 100, hi = 200, avg = 120, price = 105, pos = 0.05, n = 8 })
    check(has(H.stripColor(full.caption:GetText()), "Cheap right now"), "caption: " .. full.caption:GetText())
    check(has(H.stripColor(full.loTxt:GetText()), "low ") and has(H.stripColor(full.hiTxt:GetText()), "high "), "low / high labels")
    full:Set({ lo = 100, hi = 200, avg = 120, price = 195, pos = 0.95, n = 8 })
    check(has(H.stripColor(full.caption:GetText()), "Expensive right now"), "caption high")
    full:Set({ lo = 100, hi = 200, avg = 120, price = 150, pos = 0.5, n = 8 })
    check(has(H.stripColor(full.caption:GetText()), "Middle"), "caption middle")
    full:Set({ lo = 100, hi = 200, avg = 120, price = 150, pos = 0.5, n = 1 })
    check(has(H.stripColor(full.caption:GetText()), "needs two or more scan days") and not full.mark:IsShown(), "one day: designed empty state")
    full:Set(nil); check(has(H.stripColor(full.caption:GetText()), "No range yet") and full.loTxt:GetText() == "", "no data")
  end)

  -- ---------------------------------------------------------------- categories
  step("categories: grouping by item class with uncached ids, lazy slices, stale result while rebuilding", function()
    -- the grouping rule itself
    local cases = { { 7, 9, "herbs" }, { 7, 7, "ore" }, { 7, 5, "cloth" }, { 7, 6, "leather" }, { 7, 12, "enchanting" }, { 7, 8, "cooking" },
      { 7, 11, "tradeother" }, { 7, 0, "tradeother" }, { 3, 2, "gems" }, { 0, 5, "cooking" }, { 0, 1, "consumables" }, { 2, 3, "gear" },
      { 4, 1, "gear" }, { 9, 1, "other" }, { 15, 0, "other" }, { nil, nil, "unknown" } }
    for _, c in ipairs(cases) do eq(D.CategoryOf(c[1], c[2]), c[3], "CategoryOf(" .. tostring(c[1]) .. "," .. tostring(c[2]) .. ")") end
    -- 2.22.1 reset tabs. CategoryOf is unchanged (meat stays "cooking" on the Pulse map).
    local scope = {
      { 0, 1, 13444, "consumables" }, -- Major Mana Potion
      { 0, 1, 13446, "consumables" }, -- Major Healing Potion
      { 0, 2, 9155, "consumables" },  -- Arcane Elixir
      { 0, 3, 13512, "consumables" }, -- Flask of Supreme Power
      { 0, 5, 159, "consumables" },   -- food and drink
      { 0, 4, 4425, "consumables" },  -- scroll
      { 0, 8, 12404, "consumables" }, -- Dense Sharpening Stone, filed as "other"
      { 7, 12, 20746, "consumables" }, -- Lesser Wizard Oil, filed as enchanting
      { 0, 8, 6529, "other" },        -- Shiny Bauble
      { 0, 8, 6532, "other" },        -- Bright Baubles
      { 0, 14, 6533, "other" },       -- Aquadynamic Fish Attractor
      { 15, 1, 17029, "other" },      -- Sacred Candle
      { 15, 1, 17028, "other" },      -- Holy Candle
      { 0, 0, 4358, "other" },        -- Rough Dynamite
      { 0, 7, 14530, "other" },       -- bandage: not a potion
      { 7, 8, 2672, "materials" },    -- Stringy Wolf Meat, a cooking material
      { 7, 9, 2447, "materials" },    -- Peacebloom
      { 7, 11, 3371, "materials" },   -- Empty Vial
      { 3, 0, 1206, "materials" },    -- gem
      { 12, 0, 5051, "materials" },   -- Dig Rat, a cooking reagent the client calls a quest item
      { 2, 7, 1, "gear" },            -- sword
      { 4, 1, 2, "gear" },            -- cloth
      { 4, 0, 3, "gear" },            -- ring, neck, trinket
      { 2, 14, 2901, "other" },       -- Mining Pick
      { 2, 14, 7005, "other" },       -- Skinning Knife
      { 2, 20, 6256, "other" },       -- Fishing Pole
      { 7, 1, 10498, "other" },       -- Gyromatic Micro-Adjustor, a tool filed as a part
      { nil, nil, nil, "other" },
    }
    for _, c in ipairs(scope) do
      eq(D.ResetScope(c[1], c[2], c[3]), c[4], "ResetScope(" .. tostring(c[1]) .. "," .. tostring(c[2]) .. "," .. tostring(c[3]) .. ")")
    end
    H.item_class = { [A] = { 2, 1 }, [B] = { 7, 5 }, [C_] = { 3, 0 }, [Dd] = { 0, 1 }, [E] = false, [6201] = false, [F] = { 3, 2 } }
    for k = 1, 4 do H.item_class[6000 + k] = { 7, 9 } end
    for k = 1, 3 do H.item_class[6100 + k] = { 7, 5 } end
    local herbRatio = { [5] = 1.0, [4] = 1.02, [3] = 1.04, [2] = 1.08, [1] = 1.14, [0] = 1.25 }
    local clothRatio = { [5] = 1.0, [4] = 0.98, [3] = 0.95, [2] = 0.90, [1] = 0.80, [0] = 0.70 }
    for k = 1, 4 do
      local offs = {}
      for off, r in pairs(herbRatio) do offs[off] = math.floor(1000 * k * r + 0.5) end
      putItem(6000 + k, offs[0], offs)
    end
    for k = 1, 3 do
      local offs = {}
      for off, r in pairs(clothRatio) do offs[off] = math.floor(1000 * k * r + 0.5) end
      putItem(6100 + k, offs[0], offs)
    end
    putItem(6201, 700, { [0] = 700 })       -- unknown class, one day
    D.Invalidate()
    -- lazy: a small slice per call, finished after several calls
    local calls, r = 0, nil
    repeat
      r = D.Categories({ chunk = 3 })
      calls = calls + 1
      if not r.done then
        check(r.progress >= 0 and r.progress < 1, "progress while building")
        eq(r.stale, false, "nothing to show yet on the first build")
        eq(#r.list, 0)
      end
    until r.done or calls > 40
    check(r.done and calls >= 5, "built in slices: " .. calls .. " calls")
    local byKey = {}
    for _, c in ipairs(r.list) do byKey[c.key] = c end
    eq(byKey.herbs.count, 4); eq(byKey.cloth.count, 4, "three cloth items + B"); eq(byKey.gear.count, 1); eq(byKey.gems.count, 2, "C and F")
    eq(byKey.consumables.count, 1); eq(byKey.unknown.count, 2, "E and 6201: not known to the client -> uncategorised")
    eq(byKey.other, nil, "empty categories are left out"); eq(r.unknown, 2)
    -- order follows Data.CATEGORIES
    local pos = {}
    for i, def in ipairs(D.CATEGORIES) do pos[def[1]] = i end
    for i = 2, #r.list do check(pos[r.list[i - 1].key] < pos[r.list[i].key], "list order") end
    -- the index series: median of each item's price against its own first day (x100)
    local hs = byKey.herbs
    eq(#hs.series, 6); near(hs.series[1], 100, "first day"); near(hs.series[6], 125, "latest day")
    eq(hs.trend.dir, "up"); eq(hs.trend.word, "Rising"); near(hs.pct, (125 - 105.6) / 105.6 * 100, "category change")
    eq(#hs.spark, 6, "sparkline values: up to the last 7")
    local cs = byKey.cloth
    eq(cs.trend.dir, "down"); eq(cs.trend.word, "Crashing"); near(cs.pct, (70 - 92.6) / 92.6 * 100)
    eq(byKey.gear.trend.word, "Not enough history", "one item: too few samples for an index"); eq(byKey.gear.pct, nil)
    -- items of a category, biggest movers first
    local items = D.CategoryItems("cloth")
    eq(#items, 4)
    for i = 2, #items do
      local a, b = items[i - 1].pct, items[i].pct
      check(b == nil or (a and math.abs(a) >= math.abs(b)), "sorted by size of move")
    end
    eq(items[#items].id, B, "the smallest mover (B, two days) sorts last")
    eq(#D.CategoryItems("nonsense"), 0); eq(#D.CategoryItems("herbs", 2), 2, "limit")
    -- same result in one go
    D.Invalidate()
    local all = D.Categories({ all = true })
    check(all.done, "all=true finishes at once")
    eq(#all.list, #r.list)
    -- while a rebuild runs the old list is served, flagged stale
    D.Invalidate()
    local mid = D.Categories({ chunk = 2 })
    eq(mid.done, false); eq(mid.stale, true, "stale list during rebuild"); eq(#mid.list, #all.list)
    D.Categories({ all = true })
    -- an id the client did not know is asked again later
    H.item_class[E] = { 7, 12 }
    D.Invalidate()
    eq(D.Categories({ all = true }).unknown, 2, "still cached as unknown within the retry window")
    H.advance(125)
    D.Invalidate()
    local again = D.Categories({ all = true })
    eq(again.unknown, 1, "E is classified on the retry")
    local ench = false
    for _, c in ipairs(again.list) do if c.key == "enchanting" and c.count == 1 then ench = true end end
    check(ench, "E is now Enchanting")
  end)

  step("Pulse tab: category tiles with arrows, words and sparklines; click shows the category's items", function()
    local mark = #H.chat
    UI.Show("pulse")
    H.advance(0.3)
    local btn = find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "Categories" end)[1]
    check(btn, "Categories switch")
    btn:Click()
    H.advance(2)   -- progressive repaints classify the rest
    no_window_error(mark)
    __write(CFG.out_dir .. "/pulse_categories.txt", visible_texts())
    local tiles = find_widgets(function(w) return w.Fill and w.key and w:IsVisible() end)
    local keys = {}
    for _, t in ipairs(tiles) do keys[t.key] = t end
    check(keys.herbs and keys.cloth and keys.gear and keys.gems and keys.consumables and keys.unknown and keys.enchanting, "tiles for each category")
    local t = visible_texts()
    check(has(t, "HERBS") and has(t, "Rising") and has(t, "Crashing") and has(t, "No change data"), "tile text")
    check(has(t, "4 items") and has(t, "1 item") and has(t, "2 items"), "item counts")
    check(has(t, "UNCATEGORISED"), "the uncategorised remainder is shown")
    check(has(t, "+18.4%") and has(t, "-24.4%"), "the change is printed on the tile")
    check(has(t, "CHANGE VS EARLIER DAYS") and has(t, "-10% or worse") and has(t, "+10% or better"), "legend")
    -- the colour follows the change: green for herbs, red for cloth, slate where there is no data
    local g, r, n = keys.herbs.fillColor, keys.cloth.fillColor, keys.gear.fillColor
    check(g[2] > g[1] and r[1] > r[2], "herbs green, cloth red")
    near(n[1], UI.HEAT.slate[1], "no data is the neutral slate")
    if keys.herbs.class == "large" then
      eq(keys.herbs.arrow.kind, "up2"); eq(#arrow_pieces(keys.herbs.arrow), 5)
    end
    if keys.cloth.class == "large" then eq(keys.cloth.arrow.kind, "down3") end
    -- click a tile
    keys.cloth:Click()
    H.advance(0.3)
    no_window_error(mark)
    t = visible_texts()
    -- the drill-down opens as a heatmap of the category's items (same scale), with a Map / List switch
    check(has(t, "Cloth") and has(t, "< Categories") and has(t, "Map") and has(t, "List"), "category view heading")
    local itemTiles = find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and type(w.key) == "number" end)
    local tileIds = {}
    for _, it in ipairs(itemTiles) do tileIds[it.key] = it end
    check(tileIds[6101] and tileIds[6102] and tileIds[6103] and tileIds[B], "the category's items are tiles")
    check(tileIds[6101].fillColor[1] > tileIds[6101].fillColor[2], "a falling item is red")
    find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "List" end)[1]:Click()
    H.advance(0.3)
    no_window_error(mark)
    t = visible_texts()
    check(has(t, "PRICE"), "the list view has its columns")
    check(#find_widgets(function(w) return w.Fill and type(w.key) == "number" and w:IsVisible() end) == 0, "no map tiles in the list view")
    local rows = find_widgets(function(w) return w.arrow and w.range and w.id and w:IsVisible() end)
    local ids = {}
    for _, r in ipairs(rows) do ids[r.id] = r end
    check(ids[6101] and ids[6102] and ids[6103] and ids[B], "the category's items are listed")
    eq(ids[6101].arrow.kind, D.Trend(6101).dir .. D.Trend(6101).strength, "row arrow = the shared classification")
    check(ids[6101].range.mark:IsShown(), "compact range bar in the row")
    eq(ids[B].arrow.kind, "none", "two recorded days: not enough history for an arrow")
    -- back to the grid, then to the overview
    find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "< Categories" end)[1]:Click()
    H.advance(0.3)
    check(has(visible_texts(), "HERBS"), "back to the grid")
    find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "Overview" end)[1]:Click()
    H.advance(0.3)
    check(has(visible_texts(), "BAG VALUE ON THE AH"), "overview again")
    no_window_error(mark)
  end)

  step("2.20.0 pulse filters: level, type, quality, demand and buy or sell, on every category", function()
    H.item_cache[5001] = true
    local face = D.ItemFace(5001, true)
    eq(face.ilvl, 60, "cached item level")
    eq(face.quality, 5001 % 6)
    eq(face.typeKey, "2:1", "weapon subclass is the type key")
    local gear = D.CategoryItems("gear", 20)
    eq(#gear, 1)
    eq(#D.FilterItems(gear, { level = "60" }), 1, "level 60+ keeps the weapon")
    eq(#D.FilterItems(gear, { level = "1" }), 0, "a low band drops it")
    eq(#D.FilterItems(gear, { type = "2:1" }), 1)
    eq(#D.FilterItems(gear, { type = "4:1" }), 0, "cloth armor is not this weapon")
    eq(#D.FilterItems(gear, { quality = tostring(5001 % 6) }), 1)
    local sr = D.SellRate(5001)
    local band = "none"
    if sr and (sr.grade == "good" or sr.grade == "fair") then band = "fast"
    elseif sr and sr.grade == "low" then band = "some" end
    eq(#D.FilterItems(gear, { demand = band }), 1, "the measured demand band keeps it")
    eq(#D.FilterItems(gear, { demand = (band == "fast" and "none" or "fast") }), 0, "another demand band drops it")
    local cloth = D.CategoryItems("cloth", 20)
    eq(#D.FilterItems(cloth, { level = "any" }), 4, "any level keeps a category that is not gear")
    eq(#D.FilterItems(cloth, { level = "60" }), 1, "only the cached cloth item has a level")
    eq(#D.FilterItems(cloth, { level = "1" }), 0, "that cached level is 60, and the rest are unknown")
    ns.db.watch = ns.db.watch or {}
    ns.db.watch[5001] = { below = 1000000000 }
    local sig = D.SignalSets()
    check(sig.buy[5001], "a watch the price has reached is a buy")
    local bought = D.FilterItems(gear, { signal = "buy" }, sig)
    eq(#bought, 1); eq(bought[1].buy, true)
    eq(#D.FilterItems(gear, { signal = "quiet" }, sig), 0)
    ns.db.watch[5001] = nil
    local mark = #H.chat
    UI.Show("pulse"); H.advance(0.2)
    local function labeled(tx)
      return find_widgets(function(w)
        return w.__.type == "Button" and w:IsVisible() and w.label and w.label:GetText() == tx
      end)[1]
    end
    labeled("Categories"):Click(); H.advance(1)
    local clothTile = find_widgets(function(w) return w.Fill and w.key == "cloth" and w:IsVisible() end)[1]
    check(clothTile, "cloth tile")
    clothTile:Click(); H.advance(0.3)
    no_window_error(mark)
    check(labeled("Level: any") and labeled("Type: any") and labeled("Quality: any") and labeled("Demand: any") and labeled("Signals: any"), "five filters on the drill")
    labeled("List"):Click(); H.advance(0.2)
    labeled("Level: any"):Click(); H.advance(0.2)
    check(labeled("Level: 1-19"), "level cycles")
    local rows = find_widgets(function(w) return w.arrow and w.range and w.id and w:IsVisible() end)
    eq(#rows, 0, "uncached cloth drops out of a level band")
    for _ = 1, 4 do
      local b = find_widgets(function(w)
        return w.__.type == "Button" and w:IsVisible() and w.label and (w.label:GetText() or ""):sub(1, 6) == "Level:"
      end)[1]
      b:Click()
    end
    H.advance(0.2)
    check(labeled("Level: any"), "level is back to any")
    rows = find_widgets(function(w) return w.arrow and w.range and w.id and w:IsVisible() end)
    check(#rows >= 4, "the cloth items are listed again")
    no_window_error(mark)
  end)


  -- ---------------------------------------------------------------- the heatmap
  step("heatmap: treemap layout is exact, in bounds, non-overlapping, deterministic and order independent", function()
    local W, Hh = 736, 322
    local function check_layout(entries, label)
      local rects = UI.Treemap(entries, 0, 0, W, Hh)
      local total, n = 0, 0
      for _, e in ipairs(entries) do if e.weight > 0 then total = total + e.weight; n = n + 1 end end
      eq(#rects, n, label .. ": one rectangle per positive weight")
      local sumArea = 0
      for i, r in ipairs(rects) do
        check(r.w > 0 and r.h > 0, label .. ": positive size")
        check(r.x >= -1e-9 and r.y >= -1e-9 and r.x + r.w <= W + 1e-6 and r.y + r.h <= Hh + 1e-6, label .. ": inside the area")
        check(math.abs(r.w * r.h - r.weight / total * W * Hh) < 1e-6 * W * Hh, label .. ": area proportional to weight")
        sumArea = sumArea + r.w * r.h
        for j = i + 1, #rects do
          local q = rects[j]
          local ox = math.min(r.x + r.w, q.x + q.w) - math.max(r.x, q.x)
          local oy = math.min(r.y + r.h, q.y + q.h) - math.max(r.y, q.y)
          check(ox <= 1e-6 or oy <= 1e-6, label .. ": tiles " .. tostring(r.key) .. " and " .. tostring(q.key) .. " overlap")
        end
      end
      check(math.abs(sumArea - W * Hh) < 1e-6 * W * Hh, label .. ": the tiles cover the whole area")
      return rects
    end
    local e1 = {}
    for i = 1, 12 do e1[i] = { key = "k" .. i, weight = (i * 7919 % 97) + 3 } end
    local r1 = check_layout(e1, "12 mixed weights")
    local r1b = UI.Treemap(e1, 0, 0, W, Hh)
    for i = 1, #r1 do eq(r1[i].key, r1b[i].key); near(r1[i].x, r1b[i].x); near(r1[i].w, r1b[i].w) end
    local rev = {}
    for i = #e1, 1, -1 do rev[#rev + 1] = e1[i] end
    local r2 = UI.Treemap(rev, 0, 0, W, Hh)
    local byKey = {}
    for _, r in ipairs(r1) do byKey[r.key] = r end
    for _, r in ipairs(r2) do near(r.x, byKey[r.key].x, "input order does not matter"); near(r.h, byKey[r.key].h) end
    -- skewed weights (one giant, many tiny), equal weights, one entry, zero and negative weights
    local sk = { { key = "big", weight = 1e6 } }
    for i = 1, 30 do sk[#sk + 1] = { key = i, weight = 1 + i } end
    check_layout(sk, "skewed")
    local eqw = {}
    for i = 1, 9 do eqw[i] = { key = i, weight = 5 } end
    check_layout(eqw, "equal")
    local one = check_layout({ { key = "only", weight = 3 } }, "single")
    near(one[1].w, W); near(one[1].h, Hh)
    local mixed = UI.Treemap({ { key = "a", weight = 4 }, { key = "z", weight = 0 }, { key = "n", weight = -2 }, { key = "b", weight = 4 } }, 0, 0, 100, 50)
    eq(#mixed, 2, "zero and negative weights get no tile")
    eq(#UI.Treemap({}, 0, 0, 10, 10), 0); eq(#UI.Treemap({ { key = 1, weight = 1 } }, 0, 0, 0, 10), 0, "no area, no tiles")
    -- offsets are honoured
    local off = UI.Treemap({ { key = 1, weight = 1 }, { key = 2, weight = 1 } }, 100, 40, 80, 20)
    for _, r in ipairs(off) do check(r.x >= 100 - 1e-9 and r.x + r.w <= 180 + 1e-6 and r.y >= 40 - 1e-9 and r.y + r.h <= 60 + 1e-6, "offset layout") end
  end)

  step("heatmap: colour scale saturates at the bound, is neutral at zero and for no data, text stays readable", function()
    local H_ = UI.HEAT
    local function same(c, ref, msg) near(c[1], ref[1], msg); near(c[2], ref[2], msg); near(c[3], ref[3], msg) end
    same(UI.HeatColor(0, 10), H_.slate, "zero is the neutral slate")
    same(UI.HeatColor(nil, 10), H_.slate, "no data is the neutral slate")
    same(UI.HeatColor(0.4, 10), H_.slate, "a move inside the dead zone reads as no change")
    same(UI.HeatColor(10, 10), H_.green, "+bound is the full green")
    same(UI.HeatColor(-10, 10), H_.red, "-bound is the full red")
    same(UI.HeatColor(250, 10), H_.green, "saturated: a huge outlier is no greener than +bound")
    same(UI.HeatColor(-9999, 10), H_.red, "... nor redder")
    same(UI.HeatColor(25, 25), H_.green, "item scale saturates at 25%")
    local prev
    for p = 0, 10, 1 do   -- monotonic: further from the slate the larger the move
      local c = UI.HeatColor(p, 10)
      local d = math.abs(c[2] - H_.slate[2]) + math.abs(c[1] - H_.slate[1])
      if prev then check(d >= prev - 1e-9, "monotonic at +" .. p) end
      prev = d
    end
    local c3, c7 = UI.HeatColor(3, 10), UI.HeatColor(7, 10)
    check(c3[2] > H_.slate[2] and c7[2] > c3[2], "green deepens with the move")
    check(UI.HeatColor(-3, 10)[1] > H_.slate[1], "red deepens with the move")
    -- contrast of the chosen text colour on every fill
    local worst = 99
    for _, bound in ipairs({ 10, 25 }) do
      for k = -60, 60 do
        local p = k * bound / 20
        local fill = UI.HeatColor(p, bound)
        local ratio = UI.Contrast(fill, UI.HeatTextColor(fill))
        if ratio < worst then worst = ratio end
        check(ratio >= 4.5, string.format("text contrast %.2f on %+.1f%% (bound %d)", ratio, p, bound))
      end
    end
    check(UI.Contrast({ 0, 0, 0 }, { 1, 1, 1 }) > 20.9, "contrast formula: black on white is 21")
    return string.format("worst text contrast %.2f:1", worst)
  end)

  step("heatmap: the painted category map is in bounds, non-overlapping, area-proportional and stable across repaints", function()
    local mark = #H.chat
    UI.Show("pulse"); H.advance(0.3)
    find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "Categories" end)[1]:Click()
    H.advance(2)
    no_window_error(mark)
    local function tiles()
      return find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and type(w.key) == "string" end)
    end
    local ts = tiles()
    check(#ts >= 7, "tiles: " .. #ts)
    local res = D.Categories({ all = true })
    local totalShare, byKey = 0, {}
    for _, c in ipairs(res.list) do byKey[c.key] = c; totalShare = totalShare + c.weight end
    local W, Hh = 736, 322
    local cellArea = 0
    for i, t in ipairs(ts) do
      local c = t.cell
      check(c.x >= 0 and c.y >= 0 and c.x + c.w <= W and c.y + c.h <= Hh, t.key .. " inside the heat area: " .. c.x .. "," .. c.y .. " " .. c.w .. "x" .. c.h)
      cellArea = cellArea + c.w * c.h
      local ideal = byKey[t.key].weight / totalShare * W * Hh
      check(math.abs(c.w * c.h - ideal) <= c.w + c.h + 2, string.format("%s area %d vs weight share %.0f", t.key, c.w * c.h, ideal))
      -- the frame sits one pixel inside its cell, so neighbours never touch
      eq(t.__.w, math.max(1, c.w - 2)); eq(t.__.h, math.max(1, c.h - 2))
      for j = i + 1, #ts do
        local q = ts[j].cell
        local ox = math.min(c.x + c.w, q.x + q.w) - math.max(c.x, q.x)
        local oy = math.min(c.y + c.h, q.y + q.h) - math.max(c.y, q.y)
        check(ox <= 0 or oy <= 0, t.key .. " and " .. ts[j].key .. " overlap")
      end
    end
    eq(cellArea, W * Hh, "the cells tile the whole heat area")
    check(byKey.gear.weight >= D.HEAT_MIN_SHARE - 1e-9, "weight floor")
    -- repaints do not move anything
    local before = {}
    for _, t in ipairs(ts) do before[t.key] = t.cell.x .. "," .. t.cell.y .. "," .. t.cell.w .. "," .. t.cell.h end
    for _ = 1, 3 do UI.Refresh(true); H.advance(0.2) end
    D.Invalidate(); UI.Refresh(true); H.advance(2)
    for _, t in ipairs(tiles()) do eq(t.cell.x .. "," .. t.cell.y .. "," .. t.cell.w .. "," .. t.cell.h, before[t.key], "tile " .. t.key .. " moved between repaints") end
    eq(#tiles(), #ts)
  end)

  step("heatmap: tiles degrade (colour only, name, name + change, everything) and are reset on every fill", function()
    local tile = find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and type(w.key) == "string" end)[1]
    check(tile, "a pooled tile")
    local function shown()
      local out = {}
      for _, f in ipairs({ tile.name, tile.pctText, tile.word, tile.foot }) do if f:IsShown() and f:GetText() ~= "" then out[#out + 1] = H.stripColor(f:GetText()) end end
      return table.concat(out, "|"), tile.arrow:IsShown(), tile.momTrack:IsShown()
    end
    local mom = { state = "building", word = "Building", score = 60, dir = "up" }
    local function spec(w, h, pct_)
      return { key = "herbs", rect = { x = 10, y = 10, w = w, h = h }, name = "Herbs", pct = pct_, bound = 10,
        trend = { dir = pct_ and (pct_ > 0 and "up" or "down") or "none", strength = 2, word = "Rising" }, mom = mom, spark = { 1, 2, 3 },
        foot = "Building up  -  4 items", tip = { "Herbs", "detail" } }
    end
    tile:Fill(spec(30, 14, 8))
    local t1 = shown(); eq(t1, "", "tiny: colour only"); eq(tile.class, "tiny")
    check(tile.fillColor[2] > tile.fillColor[1], "... and still green")
    tile:Fill(spec(60, 30, 8))
    t1 = shown(); eq(t1, "HERBS", "small: just the name"); eq(tile.class, "small")
    tile:Fill(spec(100, 60, 8))
    t1 = shown(); eq(t1, "HERBS|+8.0%", "medium: name and change"); eq(tile.class, "medium")
    local _, arrowShown, momShown = shown()
    check(not arrowShown and not momShown, "medium: no arrow, no momentum bar")
    tile:Fill(spec(200, 120, 8))
    t1, arrowShown, momShown = shown()
    check(has(t1, "HERBS") and has(t1, "+8.0%") and has(t1, "Rising") and has(t1, "Building up") and arrowShown and momShown, "large: " .. t1)
    check(tile.momFill:IsShown() and tile.momFill.__.w > 1, "momentum bar drawn to the right for upward force")
    check(tile.spark:IsShown(), "large and tall: sparkline")
    -- recycled: a smaller fill with no data leaves nothing of the previous one
    tile:Fill(spec(100, 60, nil))
    t1, arrowShown, momShown = shown()
    eq(t1, "HERBS|-", "no data: a dash, not the old percent")
    check(not arrowShown and not momShown and not tile.spark:IsShown(), "large-only parts hidden again")
    near(tile.fillColor[1], UI.HEAT.slate[1], "slate again")
    check(UI.Contrast(tile.fillColor, tile.textColor) >= 4.5, "readable")
    -- hover: gold edge and a tooltip, cleared on leave
    tile:Fill(spec(200, 120, 8))
    tile:GetScript("OnEnter")(tile)
    check(G.GameTooltip:IsShown() and #G.GameTooltip.__.lines >= 2, "hover shows the detail")
    tile:GetScript("OnLeave")(tile)
    check(not G.GameTooltip:IsShown(), "hover ends")
    tile:Clear()
    check(not tile:IsShown() and tile.key == nil, "cleared tile is hidden")
    UI.Refresh(true); H.advance(0.3)
  end)

  -- ---------------------------------------------------------------- the item card
  local paintCard = card_steps(ns)
  step("card: depth AND sell-through evidence (sections, trend, timeframes, range, book, estimates)", function()
    local t = paintCard(A)
    for _, h in ipairs({ "PRICE CHANGE", "WHERE THE PRICE SITS", "14-DAY PRICE", "STATS", "ORDER BOOK", "TIME TO SELL", "PRICE SOURCE" }) do
      check(has(t, h), "heading " .. h)
    end
    check(has(t, "Rising"), "trend word in the header and the strip")
    for _, l in ipairs({ "1 DAY", "3 DAYS", "7 DAYS", "14 DAYS" }) do check(has(t, l), l) end
    check(has(t, "no history that far"), "the 14-day placeholder")
    check(has(t, "vs 4d earlier"), "the 3-day value says which day stood in")
    check(has(t, "Expensive right now"), "range caption for a price at the top of its range")
    check(has(t, "low ") and has(t, "high "), "range labels")
    -- order book: levels cheapest first with cumulative totals, market marked, buckets labelled
    check(has(t, "units for sale, cheapest first"), "order book note")
    local d = D.Depth(A)
    check(has(t, tostring(d[#d].cum)), "the last cumulative total is shown: " .. d[#d].cum)
    check(not has(t, "Faded rows are buckets"), "A has only exact levels")
    check(has(t, "Gold edge: market price"), "market price marked")
    -- time to sell
    local plan = D.SellPlan(A)
    eq(plan.state, "ok")
    check(#plan.rows >= 4 and #plan.rows <= 5, "price points: " .. #plan.rows)
    eq(plan.rows[1].key, "undercut"); check(plan.rows[1].price < plan.cheapest); eq(plan.rows[2].price, plan.cheapest)
    for i = 2, #plan.rows do check(plan.rows[i].price > plan.rows[i - 1].price, "ascending, no duplicates") end
    for _, p in ipairs(plan.rows) do check(p.eta and (has(p.eta, "about") or has(p.eta, "day") or has(p.eta, "hour")), "phrased as an estimate: " .. tostring(p.eta)) end
    check(has(t, "Undercut") and has(t, "Match"), "price point labels")
    check(has(t, "low confidence"), "confidence grade")
    check(has(t, "Based on 2 scan pairs over about 5 hours"), "what the estimate rests on")
    check(has(t, "Cancelled listings count as sales"), "the cancelled-listings caveat")
    check(not has(t, "Needs a few scans"), "no 'needs scans' message when there is an estimate")
  end)

  step("card: bucketed tail levels are shown as buckets (F)", function()
    local t = paintCard(F)
    check(has(t, "from ") and has(t, "to +25%") and has(t, "to +50%") and has(t, "beyond +50%"), "bucket rows are labelled as buckets, not exact prices")
    check(has(t, "Faded rows are buckets"), "footnote on buckets")
    local d = D.Depth(F)
    check(has(t, tostring(d.total)), "total units " .. d.total)
    check(has(t, "units in 11 auctions") or has(t, "auctions"), "totals line")
  end)

  step("card: depth but NO sell-through evidence (E) shows what is needed", function()
    local t = paintCard(E)
    check(has(t, "ORDER BOOK") and has(t, "units for sale, cheapest first"), "the book is drawn")
    check(has(t, "scanned "), "scan age")
    eq(D.SellPlan(E).state, "noevidence")
    check(has(t, "Needs a few scans a few hours apart"), "what is needed")
    check(has(t, "no usable scan pair"), "what exists so far")
    check(has(t, "not yet"), "estimates show a muted 'not yet'")
    check(not has(t, "Cancelled listings count as sales"), "no evidence sentence without evidence")
    check(not has(t, "Based on"), "no 'based on' sentence")
    check(has(t, "Not enough history"), "one day of history: the word says so")
    check(has(t, "no history that far"), "timeframes show placeholders")
    check(has(t, "needs two or more scan days"), "range bar empty state")
    -- C: pairs but no sale observed
    t = paintCard(C_)
    check(has(t, "Needs a few scans a few hours apart"), "C message")
    check(has(t, "2 usable scan pairs"), "C: pairs so far")
    check(has(t, "no sale at these prices"), "C: no sale seen")
  end)

  step("card scrolls inside its viewport: wheel moves the content, reset on a new item, thumb shown", function()
    paintCard(A)
    local card = G.DecadesMarketWindow
    local views = find_widgets(function(w) return w.__.type == "Frame" and w.__.scripts and w.__.scripts.OnMouseWheel and w:IsVisible() and w:GetHeight() == 326 end)
    check(#views >= 1, "a 326px viewport exists")
    local view = views[1]
    local content
    for _, w in ipairs(H.widgets) do if w.__.parent == view and w.__.type == "Frame" and w:GetHeight() > 700 then content = w end end
    check(content, "tall content frame inside the viewport")
    local function yOf() return content.__.points[#content.__.points][5] end
    eq(yOf(), 0, "starts at the top")
    view.__.scripts.OnMouseWheel(view, -1); eq(yOf(), 44, "one wheel turn")
    for _ = 1, 40 do view.__.scripts.OnMouseWheel(view, -1) end
    eq(yOf(), content:GetHeight() - 326, "stops at the end of the content")
    view.__.scripts.OnMouseWheel(view, 40); eq(yOf(), 0, "and at the top")
    view.__.scripts.OnMouseWheel(view, -2)
    paintCard(E); eq(yOf(), 0, "a new item starts at the top")
    local thumbs = find_widgets(function(w) return w.__.type == "Button" and w.fill and w:IsVisible() and w:GetHeight() < 326 and w:GetWidth() == 5 end)
    check(#thumbs >= 1, "scroll thumb visible")
  end)

  -- ---------------------------------------------------------------- vendor sell price + tooltip
  step("vendor SELL price: C_Item.GetItemInfo return 11, merchant price kept apart, verdict hidden when unknown", function()
    eq(D.VendorSell(A), 500); eq(D.Vendor(A), 500, "Data.Vendor is what the vendor pays"); eq(D.VendorSell(B), 20)
    eq(D.VendorSell(Dd), nil, "cached but unsellable (0): no vendor price")
    local req0 = #H.item_requests
    eq(D.VendorSell(G9), nil, "not cached: unknown now"); eq(#H.item_requests, req0 + 1, "an uncached item is asked for")
    D.VendorSell(G9); eq(#H.item_requests, req0 + 1, "only once")
    eq(D.VendorSell(C_), nil, "C is not cached either")
    ns.db.vendor[C_] = 5000     -- what a merchant charges
    local st = D.Stats(C_)
    eq(st.vendor, nil, "the merchant's price is NOT the vendor sell price"); eq(st.vendorBuy, 5000); eq(D.VendorBuy(C_), 5000)
    local sa = D.Stats(A)
    eq(sa.vendor, 500); eq(sa.vendorBuy, nil)
    ns.db.settings.tooltip = true
    ns.db.settings.tooltipTrend = true
    local function verdict(id)
      local v
      for _, l in ipairs(tooltip_lines(id)) do
        if has(l, "Vendor it") or has(l, "Sell on AH") then v = l end
      end
      return v
    end
    local va = verdict(A)
    check(va and has(va, "Vendor it") and has(va, "vendor pays"), "A: the vendor pays 500 against an AH net of 95 -> Vendor it: " .. tostring(va))
    local vb = verdict(B)
    check(vb and has(vb, "Sell on AH") and has(vb, "vendor pays"), "B: AH net 194 against a vendor price of 20 -> Sell on AH: " .. tostring(vb))
    eq(verdict(C_), nil, "C: vendor price unknown -> no verdict, even though a merchant price is recorded")
    eq(verdict(Dd), nil, "unsellable -> no verdict")
    -- Bags: vendor-beats-AH item, and an item with an unknown vendor price
    H.bag_contents = { [0] = { n = 4, { id = A, count = 3 }, { id = C_, count = 2 }, { id = Dd, count = 1 } } }
    local bg = D.Bags()
    local byId = {}
    for _, it in ipairs(bg.items) do byId[it.id] = it end
    eq(byId[A].vendor, 500); eq(byId[A].best, "vendor"); eq(byId[A].value, 1500)
    eq(byId[C_].vendor, nil); eq(byId[C_].best, "ah", "no vendor price: only the AH side is known")
    local mark = #H.chat
    UI.Show("bags"); H.advance(0.3)
    no_window_error(mark)
    local t = visible_texts()
    check(has(t, "VENDOR") and has(t, "AH ?"), "the Bags tab marks the unknown vendor price instead of giving a verdict")
    check(has(t, "RANGE"), "range column on the Bags tab")
  end)

  step("tooltip: arrow and trend word ride on the existing trend line, no extra lines", function()
    ns.db.settings.tooltip = true; ns.db.settings.tooltipTrend = true
    local lines = tooltip_lines(A)
    local trendLines = {}
    for i, l in ipairs(lines) do if has(l, "Rising") then trendLines[#trendLines + 1] = i end end
    eq(#trendLines, 1, "exactly one line carries the word")
    local l = lines[trendLines[1]]
    check(has(l, "^^") and has(l, "%") and has(l, "range "), "arrow marks, change and range share the line: " .. l)
    -- the same item with the trend flag off: the verdict stays, the trend line goes
    ns.db.settings.tooltipTrend = false
    local off = tooltip_lines(A)
    ns.db.settings.tooltipTrend = true
    local on = tooltip_lines(A)
    local verdicts = 0
    for _, x in ipairs(on) do if has(x, "Vendor it") or has(x, "Sell on AH") then verdicts = verdicts + 1 end end
    eq(#on - #off, 1 + verdicts, "the trend flag adds exactly the trend line (plus the verdict)")
    -- a one-day item: no 'not enough history' text and still at most one trend line
    local e1 = tooltip_lines(E)
    for _, x in ipairs(e1) do check(not has(x, "Not enough history"), "no clutter for new items: " .. x) end
    -- a falling item
    local fl = tooltip_lines(6101)
    local found
    for _, x in ipairs(fl) do if has(x, "Crashing") then found = x end end
    check(found and has(found, "vvv"), "falling item: " .. table.concat(fl, " // "))
  end)

  step("rows are recycled: arrow and range bar are set or reset on every paint", function()
    H.bag_contents = { [0] = { n = 4, { id = 6001, count = 1 }, { id = C_, count = 1 } } }
    UI.Show("bags"); H.advance(0.3)
    local function rowFor(id) return find_widgets(function(w) return w.arrow and w.range and w.id == id and w:IsVisible() end)[1] end
    local r1 = rowFor(6001)
    check(r1, "row for 6001")
    eq(r1.arrow.kind, "up2"); check(r1.range.mark:IsShown(), "range marker for an item with history")
    -- the same row object is reused for the next paint with other contents
    H.bag_contents = { [0] = { n = 4, { id = C_, count = 1 } } }
    UI.Show("bags"); H.advance(0.3)
    local rb = rowFor(C_)
    eq(rb, r1, "the first row now holds C")
    eq(rb.arrow.kind, "none", "C has two days: the arrow shows 'not enough history', nothing left from 6001")
    check(not rb.range.mark:IsShown(), "range marker reset (C's price never moved)")
    check(not rowFor(6001), "6001 is gone from the list")
    -- a layout without arrows hides them
    UI.Show("ledger"); H.advance(0.3)
    UI.Show("watch"); H.advance(0.3)
    UI.Show("movers"); H.advance(0.3)
  end)

  X.steps_poke()

  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/db_final.lua", ser("DecadesMarketDB", ns.db))
    __write(CFG.out_dir .. "/prices_final.lua", ser("DecadesMarketPrices", G.DecadesMarketPrices))
  end)
end


-- ============================================================ market-price movers, evidence floor, momentum
function M.market_basis()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  local D, UI = ns.Data, ns.UI
  local items
  local today
  -- put(id, days): days = { {offset, min, qty, mk, listings}, ... } given oldest first; a day with
  -- mk == nil is a day recorded the old way (no market price, no auction count)
  local function put(id, days)
    local key = tostring(id)
    items[key] = nil
    for _, d in ipairs(days) do
      ns.Store.SetPrice(items, key, d[2], d[3], today - d[1], d[4], d[5])
    end
  end
  local function series(id, offs, minF, qty, mkF, n)
    local days = {}
    for _, off in ipairs(offs) do
      days[#days + 1] = { off, minF(off), qty, mkF and mkF(off) or nil, mkF and n or nil }
    end
    put(id, days)
  end
  local function ids_of(list) local o = {} for _, r in ipairs(list) do o[r.id] = r end return o end

  step("scripted store: bait listing, genuine move, evidence floor, old history", function()
    local rec = ns.Store.Realm(true)
    items = rec.items
    today = D.ScanDay()
    local flat = function() return 1000 end
    local W6 = { 5, 4, 3, 2, 1, 0 }
    -- 7001 BAIT: the market price never moves, the cheapest listing is a 60c bait today
    series(7001, W6, function(off) return off == 0 and 60 or 1000 end, 51, flat, 9)
    -- 7002 REAL: market and minimum both rise 30% on the last day
    series(7002, W6, function(off) return off == 0 and 1300 or 1000 end, 40, function(off) return off == 0 and 1300 or 1000 end, 6)
    -- evidence floor on units: 9 units today is out, exactly 10 is in
    put(7003, { { 1, 1000, 20, 1000, 5 }, { 0, 1300, 9, 1300, 5 } })
    put(7004, { { 1, 1000, 20, 1000, 5 }, { 0, 1300, 10, 1300, 5 } })
    -- ... on auctions: 2 listings today is out, 3 is in
    put(7005, { { 1, 1000, 30, 1000, 5 }, { 0, 1300, 30, 1300, 2 } })
    put(7006, { { 1, 1000, 30, 1000, 5 }, { 0, 1300, 30, 1300, 3 } })
    -- old history: days recorded before market prices existed (no k, no c) -> the minimum is used
    put(7007, { { 1, 1000, 20 }, { 0, 1300, 20, 1300, 5 } })
    -- unknown quantity on the previous day is no evidence
    put(7008, { { 1, 1000 }, { 0, 1300, 20, 1300, 5 } })
    -- market price recorded yesterday only: not comparable, the minimum is used
    put(7009, { { 1, 1000, 20, 1000, 5 }, { 0, 1300, 20 } })
    -- a genuine fall on the market price
    put(7010, { { 1, 1000, 20, 1000, 5 }, { 0, 700, 20, 700, 5 } })
    D.Invalidate()
    local mv = D.LocalMovers(100)
    local up, down = ids_of(mv.up), ids_of(mv.down)
    eq(up[7001], nil, "the bait listing is not a mover: the market price did not move")
    eq(down[7001], nil, "... in the other list either")
    check(D.Price(7001) == 60, "the card still shows the cheapest listing")
    check(up[7002] and up[7002].basis == "market", "genuine rise: market basis")
    near(up[7002].pct, 30, "pct on the market price"); eq(up[7002].prev, 1000); eq(up[7002].price, 1300)
    eq(up[7003], nil, "9 units: below the floor"); check(up[7004], "10 units: enough")
    eq(up[7005], nil, "2 auctions: below the floor"); check(up[7006], "3 auctions: enough")
    check(up[7007] and up[7007].basis == "min", "old history without market prices: falls back to the minimum")
    near(up[7007].pct, 30)
    eq(up[7008], nil, "unknown quantity: no evidence")
    check(up[7009] and up[7009].basis == "min", "market price on one day only: minimum on both")
    check(down[7010] and down[7010].basis == "market" and down[7010].pct < -29)
    local ix = D.Index()
    eq(ix.up, 5, "breadth up = 7002 7004 7006 7007 7009"); eq(ix.down, 1, "breadth down = 7010"); eq(ix.thin, 3, "7003 7005 7008 were too thin")
    -- the evidence rides on LocalMovers' rows
    eq(up[7002].qty, 40); eq(up[7002].prevQty, 40)
    return "bait item excluded; floors 10 units / 3 auctions on both days"
  end)

  step("what the old rule would have said about the bait (the minimum alone)", function()
    local e = items["7001"]
    local lowToday, highPrev = e.h[today], e.h[today - 1]
    near((lowToday - highPrev) / highPrev * 100, -94, "minimum-based change would be -94%")
    -- Stats / Trend follow the market price once 3+ recent days carry one
    local tr = D.Trend(7001)
    eq(tr.basis, "market"); eq(tr.dir, "flat", "trend on the market price: flat"); eq(tr.word, "Flat")
    local st = D.Stats(7001)
    eq(st.price, 60); eq(st.basis, "market"); near(st.changePct, 0, "the change beside the word is the market change")
    local ch = D.Changes(7001)
    eq(ch.basis, "market"); near(ch[1].pct, 0); near(ch[2].pct, 0)
    -- days recorded the old way keep the minimum basis
    eq(D.Trend(7007).basis, "min"); eq(D.Changes(7007).basis, "min")
  end)

  step("a market basis needs the latest 3 days to carry a market price, never mixes the two kinds", function()
    -- 4 old days (no k) then 2 with k: run of 2 -> minimum on every day
    local days = {}
    for _, off in ipairs({ 5, 4, 3, 2 }) do days[#days + 1] = { off, 1000, 20 } end
    days[#days + 1] = { 1, 1000, 20, 1000, 5 }; days[#days + 1] = { 0, 1100, 20, 1100, 5 }
    put(7020, days); D.Invalidate()
    eq(D.Trend(7020).basis, "min"); eq(D.BasisOf(7020, 3).basis, "min")
    -- one more scanned day: the run is 3, market basis over just those 3 days
    days = {}
    for _, off in ipairs({ 5, 4, 3 }) do days[#days + 1] = { off, 1000, 20 } end
    for _, off in ipairs({ 2, 1, 0 }) do days[#days + 1] = { off, 1000, 20, 1000, 5 } end
    put(7021, days); D.Invalidate()
    local b = D.BasisOf(7021, 3)
    eq(b.basis, "market"); eq(#b.days, 3, "only the days that have a market price")
    local ch = D.Changes(7021)
    eq(ch.basis, "market"); eq(ch[4].pct, nil, "14 days: the reference day has no market price, so no value (never mixed)")
    near(ch[1].pct, 0, "1 day: yesterday has a market price"); eq(ch[2].pct, nil, "3 days: day 3 days ago is an old-style day")
  end)

  -- ---------------------------------------------------------------- momentum, pure
  local function days_of(vals, qtys, startDay, stepDays)
    local t = {}
    for i, v in ipairs(vals) do
      t[i] = { day = (startDay or 100) + (i - 1) * (stepDays or 1), low = v, high = v, qty = qtys and qtys[i] or nil }
    end
    return t
  end
  step("Data.MomentumFor: accelerating, decelerating, reversing, flat", function()
    local MF = D.MomentumFor
    local r = MF(days_of({ 100, 102, 105, 112, 125 }))
    eq(r.state, "building"); eq(r.word, "Building"); eq(r.dir, "up"); eq(r.streak, 4); check(r.score >= 90 and r.score <= 100, "score " .. tostring(r.score))
    check(r.evidence.n == 5 and r.evidence.hasQty == false)
    r = MF(days_of({ 100, 110, 120, 124, 126 }))
    eq(r.state, "fading"); eq(r.dir, "up"); check(r.score > 0 and r.score < 60, "fading but still up: " .. r.score)
    r = MF(days_of({ 100, 110, 120, 115, 108 }))
    eq(r.state, "reversing"); eq(r.dir, "down"); eq(r.streak, 2); check(r.score <= -80, "reversal scores negative: " .. r.score)
    r = MF(days_of({ 100, 100, 101, 100, 100 }))
    eq(r.state, "quiet"); eq(r.word, "Quiet"); eq(r.streak, 0); check(math.abs(r.score) < 15, "flat is near zero: " .. r.score)
    r = MF(days_of({ 100, 105, 110, 115.5, 121 }))
    eq(r.state, "steady", "constant pace"); eq(r.dir, "up")
    r = MF(days_of({ 200, 190, 170, 140, 100 }))
    eq(r.state, "building"); eq(r.dir, "down"); check(r.score <= -90, "falling faster: " .. r.score)
    check(r.score >= -100 and r.score <= 100, "fixed scale")
    -- just starting: flat, flat, flat, then a move
    r = MF(days_of({ 100, 100, 100, 104, 110 }))
    eq(r.state, "building"); eq(r.dir, "up")
    -- a stall after a run
    r = MF(days_of({ 100, 110, 120, 120, 120 }))
    eq(r.state, "fading")
  end)
  step("Data.MomentumFor: too few days, gaps, stale runs", function()
    local MF = D.MomentumFor
    for n = 0, 3 do
      local vals = {}
      for i = 1, n do vals[i] = 100 + i * 10 end
      local r = MF(days_of(vals))
      eq(r.state, "none", n .. " days"); eq(r.score, nil, "no number, not a zero"); eq(r.word, "Not enough history"); eq(r.need, 4)
      check(r.reason and string.find(r.reason, "needs 4"), "the reason says what is needed")
    end
    eq(MF(nil).state, "none"); eq(MF({}).state, "none")
    -- gaps of up to 3 days are fine: days 1, 4, 7, 10
    local r = MF(days_of({ 100, 105, 112, 125 }, nil, 1, 3))
    eq(r.state, "building"); eq(r.evidence.n, 4); eq(r.evidence.span, 9)
    -- a gap of 6 days ends the run: only 3 recent days remain -> no verdict even with 6 recorded
    local t = days_of({ 100, 101, 102 }, nil, 1, 1)
    for i, v in ipairs({ 110, 120, 135 }) do t[#t + 1] = { day = 9 + i - 1, low = v, high = v } end
    r = MF(t)
    eq(r.state, "none"); eq(r.n, 3, "the contiguous run is 3 days"); check(r.reason)
    -- ... with a fourth recent day it counts, and only the run is used
    t[#t + 1] = { day = 12, low = 160, high = 160 }
    r = MF(t); eq(r.state, "building"); eq(r.evidence.n, 4, "the days before the gap are not used")
    -- zero or missing prices are skipped, not divided by
    r = MF({ { day = 1, low = 0 }, { day = 2, low = 100 }, { day = 3, low = 100 }, { day = 4 } })
    eq(r.state, "none")
  end)
  step("Data.MomentumFor: supply confirmation (quantity) changes the score only when quantity is known", function()
    local MF = D.MomentumFor
    local vals = { 100, 101, 102.5, 104.5, 107 }
    local plain = MF(days_of(vals))
    local thin = MF(days_of(vals, { 100, 100, 100, 80, 60 }))
    local grow = MF(days_of(vals, { 100, 100, 100, 120, 160 }))
    eq(plain.state, "building"); eq(thin.state, "building"); eq(grow.state, "building", "quantity never changes the state word")
    check(plain.evidence.hasQty == false and thin.evidence.hasQty == true, "evidence says which")
    check(thin.score > plain.score, "price up while listings thin is stronger: " .. thin.score .. " vs " .. plain.score)
    check(grow.score < plain.score, "price up into growing supply is weaker: " .. grow.score .. " vs " .. plain.score)
    check(thin.evidence.qtyChange < 0 and grow.evidence.qtyChange > 0)
    -- the same on the way down: falling price with growing listings is a stronger fall
    local dn = { 107, 104.5, 102.5, 101, 100 }
    local dplain, dgrow = MF(days_of(dn)), MF(days_of(dn, { 60, 80, 100, 120, 160 }))
    check(dgrow.score < dplain.score, "falling into growing supply scores lower: " .. dgrow.score .. " vs " .. dplain.score)
    -- partial quantity data (missing at the end of the recent window) is ignored, not guessed
    local part = MF(days_of(vals, { 100, 100, 100, 80, nil }))
    eq(part.evidence.hasQty, false); eq(part.score, plain.score)
    -- the requirement of recorded days is the same with and without quantity
    eq(MF(days_of({ 100, 110, 120 }, { 5, 4, 3 })).state, "none")
    check(MF(days_of({ 100, 110, 120, 130 })).state ~= "none" and MF(days_of({ 100, 110, 120, 130 }, { 5, 4, 3, 2 })).state ~= "none")
  end)
  step("Data.MomentumText: one plain sentence", function()
    local MF, T = D.MomentumFor, D.MomentumText
    local t = T(MF(days_of({ 100, 102, 105, 112, 125 }, { 100, 100, 100, 90, 60 })))
    eq(t, "Up 4 scan-days running and speeding up, while listings are thinning.")
    t = T(MF(days_of({ 100, 102, 105, 112, 125 })))
    eq(t, "Up 4 scan-days running and speeding up.", "no quantity: no supply clause")
    check(string.find(T(MF(days_of({ 100, 110, 120, 124, 126 }))), "slowing down", 1, true))
    check(string.find(T(MF(days_of({ 100, 110, 120, 115, 108 }))), "turning around", 1, true))
    check(string.find(T(MF(days_of({ 100, 100, 101, 100, 100 }))), "nothing is building", 1, true))
    check(string.find(T(MF(days_of({ 100, 110 }))), "No momentum yet", 1, true))
    check(string.find(T(nil), "No momentum yet", 1, true))
    check(string.find(T(MF(days_of({ 107, 104.5, 102.5, 101, 100 }, { 60, 80, 100, 120, 160 }))), "listings pile up", 1, true))
  end)

  step("Data.Momentum(id): same basis as the trend, stale and missing items", function()
    local W = { 6, 5, 4, 3, 2, 1, 0 }
    local px = { [6] = 1000, [5] = 1000, [4] = 1000, [3] = 1010, [2] = 1030, [1] = 1080, [0] = 1200 }
    series(7030, W, function(off) return px[off] end, 40, function(off) return px[off] end, 6)
    D.Invalidate()
    local m = D.Momentum(7030)
    eq(m.state, "building"); eq(m.dir, "up"); eq(m.basis, "market"); check(m.score > 50, "score " .. m.score)
    check(m.streak >= 4)
    eq(D.Momentum(987654321), nil)
    -- bait item: momentum is measured on the market price, so it is quiet
    eq(D.Momentum(7001).state, "quiet"); eq(D.Momentum(7001).basis, "market")
    -- 2 recorded days: not enough
    eq(D.Momentum(7003).state, "none")
    -- a series last scanned 5 days ago is stale
    local vals = { 100, 104, 110, 120 }
    local days = {}
    for i, v in ipairs(vals) do days[#days + 1] = { 9 - i, v, 30, v, 5 } end
    put(7031, days); D.Invalidate()   -- offsets 8, 7, 6, 5: the last day is 5 scan-days old
    local s = D.Momentum(7031)
    eq(s.state, "none"); check(s.reason and string.find(s.reason, "last scanned"), "stale: " .. tostring(s.reason))
  end)

  step("Movers by momentum: sorted by force, 'just starting' keeps only Building moves", function()
    D.Invalidate()
    local all = D.MomentumMovers(50, "momentum")
    local prev
    for i, r in ipairs(all.up) do
      local sc = r.mom and r.mom.score
      if prev and sc then check(sc <= prev, "gainers by descending momentum") end
      if sc then prev = sc else prev = nil end
    end
    local start = D.MomentumMovers(50, "start")
    for _, r in ipairs(start.up) do eq(r.mom.state, "building"); eq(r.mom.dir, "up") end
    local seen = ids_of(start.up)
    check(seen[7002], "7002 flat for days and then a jump: just starting")
    eq(seen[7004], nil, "two recorded days: no momentum, so it is not 'just starting'")
    -- the size sort still has everything
    check(ids_of(D.MomentumMovers(50, "size").up)[7004], "size mode keeps rows without momentum")
    eq(#D.MomentumMovers(1, "size").up, 1, "limit")
  end)

  -- ---------------------------------------------------------------- display
  step("momentum meter component: centre zero, grows to the side of the sign, reset on every Set", function()
    local parent = G.CreateFrame("Frame", nil, G.UIParent)
    local m = UI.NewMomentum(parent, 30, true)
    local function w() return m.fill:IsShown() and m.fill.__.w or 0 end
    m:Set({ state = "building", score = 100 }); eq(w(), 15, "full scale = half the bar"); eq(m.kind, "up15")
    check(m.fill.__.points[1][1] == "TOPLEFT" and m.fill.__.points[1][4] == 15, "growing right of the centre")
    m:Set({ state = "building", score = -50 }); eq(m.kind, "down8"); eq(m.fill.__.points[1][1], "TOPRIGHT", "growing left of the centre")
    m:Set({ state = "fading", score = 20 }); near(m:GetAlpha(), 0.55, "a fading move is drawn fainter")
    m:Set({ state = "steady", score = 20 }); near(m:GetAlpha(), 1, "alpha reset by the next Set")
    m:Set({ state = "none" }); check(not m.fill:IsShown(), "no history draws no fill"); eq(m.kind, "none")
    m:Set({ state = "quiet", score = 0 }); check(not m.fill:IsShown(), "score 0 draws no fill")
    m:Set({ state = "building", score = 3 }); eq(w(), 1, "a small non-zero score is at least one pixel")
    m:Set(nil); check(not m.fill:IsShown())
    local full = UI.NewMomentum(parent, 260, false)
    full:Set({ state = "building", score = 40 }); eq(full.fill.__.w, 52)
  end)
  step("item card: momentum meter, state word, sentence and evidence under the price change", function()
    local mark = #H.chat
    UI.ShowItem(7030); H.advance(0.3)
    no_window_error(mark)
    local t = visible_texts()
    check(has(t, "MOMENTUM"), "heading")
    check(has(t, "Building"), "state word")
    check(has(t, "scan-days running and speeding up"), "the sentence")
    check(has(t, "measured on market price"), "what it rests on")
    check(has(t, "listed quantity included"), "quantity named")
    local card = find_widgets(function(w) return w.kind and w.track and w.fill and not w.compact and w.w == 260 end)[1]
    check(card and card.fill:IsShown(), "the meter is filled")
    UI.ShowItem(7003); H.advance(0.3)
    t = visible_texts()
    check(has(t, "No momentum yet"), "too few days: the card says so, in words")
    check(has(t, "No reading"), "no state word")
    UI.ShowItem(7030); H.advance(0.3)
    check(has(visible_texts(), "Building"), "repaint after the empty state resets everything")
  end)
  step("Movers tab: momentum cue per row, sort and 'just starting' buttons, rows recycled cleanly", function()
    UI.Show("movers"); H.advance(0.3)
    local function rowFor(id) return find_widgets(function(w) return w.mom and w.arrow and w.id == id and w:IsVisible() end)[1] end
    local r = rowFor(7002)
    check(r, "row for 7002 in gainers")
    check(r.mom:IsShown() and r.mom.kind ~= "none", "a cue on a row with history: " .. tostring(r.mom.kind))
    local r4 = rowFor(7004)
    check(r4 and r4.mom:IsShown() and r4.mom.kind == "none" and not r4.mom.fill:IsShown(), "two days: the cue is empty, not stale")
    local function button(label) return find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == label and w:IsVisible() end)[1] end
    local b = button("Just starting")
    check(b, "button present in the live view"); b:Click(); H.advance(0.3)
    check(rowFor(7002), "7002 is just starting")
    check(not rowFor(7004), "7004 has no momentum: filtered out")
    for _, w in ipairs(find_widgets(function(w) return w.mom and w.arrow and w:IsVisible() and w.id end)) do
      local m = D.Momentum(w.id)
      check(m and m.state == "building", "only Building rows are listed: " .. w.id)
    end
    button("Momentum"):Click(); H.advance(0.3)
    check(rowFor(7004), "all rows again, ordered by momentum")
    button("Biggest move"):Click(); H.advance(0.3)
    check(rowFor(7002) and rowFor(7004))
    UI.Show("pulse"); H.advance(0.3); UI.Show("movers"); H.advance(0.3)
  end)

  step("board percentages: old log-return boards are converted, big moves print as multiples", function()
    eq(D.FormatPct(45.25), "+45.3%"); eq(D.FormatPct(-97.8), "-97.8%"); eq(D.FormatPct(29900), "x300"); eq(D.FormatPct(999), "+999.0%")
    eq(D.FormatPct(1e7), ">x9999"); eq(D.FormatPct(nil), "-")
    near(D.BoardPct({ ret_kind = "pct" }, { ret_pct = -97.8 }), -97.8)
    check(math.abs(D.BoardPct({}, { ret_pct = 570.4 }) / 29900 - 1) < 0.01, "an old board's log return converts: a 300-fold rise is +29,900%")
    check(math.abs(D.BoardPct({}, { ret_pct = -460.5 }) + 99) < 0.1, "... and a fall to about 1% of the price stays above -100")
    eq(D.BoardPct({}, { ret_pct = "x" }), nil)
    G.DecadesMarketBoard = { generatedAt = 5, ret_kind = "pct", movers = { up = { { i = 7002, ret_pct = 29900 } }, down = { { i = 7010, ret_pct = -99 } } },
      breaks = {}, flips = {}, squeeze = {}, drain = {}, crafts = {} }
    D.Invalidate()
    eq(D.Signals(7002)[1].text, "Mover x300"); eq(D.Signals(7010)[1].text, "Mover -99.0%")
    G.DecadesMarketBoard = { generatedAt = 6, movers = { up = { { i = 7002, ret_pct = 570.4 } }, down = {} },
      breaks = {}, flips = {}, squeeze = {}, drain = {}, crafts = {} }
    eq(D.Signals(7002)[1].text, "Mover x300", "the same board in the old (log) shape")
    UI.Show("movers"); H.advance(0.3)
    local mark = #H.chat
    local pipe = find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "Pipeline" and w:IsVisible() end)[1]
    check(pipe, "pipeline button"); pipe:Click(); H.advance(0.3)
    no_window_error(mark)
    check(has(visible_texts(), "x300") or has(visible_texts(), "x299"), "the row prints a multiple, not a six-digit percent")
    check(not has(visible_texts(), "29900") and not has(visible_texts(), "29,9"), "no six-digit percent")
    local live = find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "Live" and w:IsVisible() end)[1]
    live:Click(); H.advance(0.3)
    G.DecadesMarketBoard = nil
  end)
  X.steps_poke()
  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/prices_final.lua", ser("DecadesMarketPrices", G.DecadesMarketPrices))
  end)
end

-- ============================================================ the owner's real saved data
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

function M.real_store()
  local ns = X.ns()
  local R, why = load_real()
  if not R then
    skip("real saved store", why)
    return
  end
  local realm = H.player.realm
  local rec = R.prices.realms[realm]
  local D, UI = ns.Data, ns.UI
  local function count_keys(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end
  local function btn(label) return find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == label and w:IsVisible() end)[1] end
  local ev = {}   -- evidence lines, written to real_store_evidence.txt
  local function note(s_) ev[#ev + 1] = s_ end

  -- Everything below is derived from the fixture, never from what the owner's data held on the day this was
  -- written (one scan, 5,161 items, one recorded day): the owner keeps scanning, so the files grow.
  local function commas_(n) local s_ = string.format("%d", n) local k repeat s_, k = s_:gsub("^(-?%d+)(%d%d%d)", "%1,%2") until k == 0 return s_ end
  local function dayKeys(sub, into) if type(sub) == "table" then for k in pairs(sub) do local d = tonumber(k) if d then into[math.floor(d)] = true end end end return into end
  local function aucOf(id) return R.auc[tostring(id)] or R.auc[id] end
  -- what the saved scan state says, captured before the addon touches anything
  local saved = { items = R.db.scan.lastItems, rows = R.db.scan.lastRows }
  local ownDaySet, ownDayN, ownLatest = {}, 0, nil
  for _, e in pairs(rec.items) do if type(e) == "table" then dayKeys(e.h, ownDaySet) end end
  for d in pairs(ownDaySet) do ownDayN = ownDayN + 1; if not ownLatest or d > ownLatest then ownLatest = d end end
  local ownHistoryLen = {}            -- id -> recorded days in the saved store, before the run
  for k, e in pairs(rec.items) do ownHistoryLen[k] = count_keys(e.h or {}) end
  local aucDaySet, aucLatest = {}, nil
  for _, e in pairs(R.auc) do if type(e) == "table" and type(e.h) == "table" then dayKeys(e.h, aucDaySet) end end
  for d in pairs(aucDaySet) do if not aucLatest or d > aucLatest then aucLatest = d end end
  -- the days Auctionator lends an item under "My scans only": its positive h/l days that we lack, up to our latest, inside the window
  local WINDOW = 14
  local function importable(id, today)
    local mine, theirs = rec.items[tostring(id)], aucOf(id)
    if type(mine) ~= "table" or type(theirs) ~= "table" then return 0, 0 end
    local have, latest = dayKeys(mine.l, dayKeys(mine.h, {})), nil
    for d in pairs(have) do if not latest or d > latest then latest = d end end
    local add, ownWin = 0, 0
    for d in pairs(have) do if d > today - WINDOW then ownWin = ownWin + 1 end end
    local cand = dayKeys(theirs.l, dayKeys(theirs.h, {}))
    local function dv(sub, d) return type(sub) == "table" and (sub[d] or sub[tostring(d)]) or nil end
    for d in pairs(cand) do
      local top = dv(theirs.h, d) or dv(theirs.l, d)
      if latest and d <= latest and not have[d] and type(top) == "number" and top > 0 and d > today - WINDOW then add = add + 1 end
    end
    return add, ownWin
  end
  -- the item every per-item step looks at: 15115 while it still qualifies (it did when this was written), otherwise the
  -- lowest id with at least 3 window days Auctionator can lend. Chosen at boot, once the clock is known.
  local ID

  step("boot with the owner's saved variables (store, settings, scan state) and Auctionator's real table", function()
    check(rec and next(rec.items), "the real store has no record for " .. realm)
    rawset(G, "DecadesMarketDB", R.db)
    rawset(G, "DecadesMarketPrices", R.prices)
    G.Auctionator.Database.db = R.auc
    H.db = R.auc
    H.clock.t = R.db.scan.lastDone + 900          -- a little after the real scan finished
    -- give the ids a class, deterministically, so the categories have something to group
    H.item_class = setmetatable({}, { __index = function(t, id)
      local k = id % 13
      local c = ({ [0] = { 7, 9 }, { 7, 7 }, { 7, 5 }, { 7, 6 }, { 7, 12 }, { 0, 5 }, { 0, 1 }, { 3, 0 }, { 2, 1 }, { 4, 2 }, { 7, 11 }, { 9, 0 }, { 7, 8 } })[k]
      return c
    end })
    H.fire_event("ADDON_LOADED", "DecadesMarket")
    H.logged_in = true
    H.fire_event("PLAYER_LOGIN")
    H.advance(1)
    eq(ns.db, R.db)
    eq(ns.db.settings.priceSource, "auto", "the owner's setting before the experiment")
    local n = count_keys(rec.items)
    check(n >= 1000, "the real store holds thousands of items: " .. n)
    for k in pairs(rec.items) do check(type(k) == "string", "store keys are digit strings") break end
    check(type(saved.items) == "number" and saved.items > 0 and saved.items <= n, "the saved scan state carries an item count")
    check(type(saved.rows) == "number" and saved.rows >= saved.items, "and a row count")
    eq(ns.db.scan.lastItems, saved.items, "booting and logging in leave the scan report as saved")
    eq(ns.db.scan.lastRows, saved.rows)
    -- the per-item steps' subject
    local today = D.ScanDay()
    local function ok_(id) local add = importable(id, today) return add >= 3 end
    if rec.items["15115"] and ok_(15115) then ID = 15115
    else
      local best
      for k in pairs(rec.items) do local id = tonumber(k) if id and (not best or id < best) and ok_(id) then best = id end end
      ID = best
    end
    check(ID, "the fixture holds an item with at least 3 days Auctionator can lend (needed by the own-mode history steps)")
    note("subject item " .. tostring(ID) .. "; own recorded days " .. ownDayN .. "; Auctionator days " .. count_keys(aucDaySet))
  end)

  local function setSource(src)
    ns.db.settings.priceSource = src
    ns.Fire("SETTINGS_CHANGED", "priceSource")
  end

  step("source summary: what each source holds (items, recorded days, last scan), straight from the real tables", function()
    setSource("auto")
    local S = D.SourceSummary()
    eq(S.own.items, count_keys(rec.items), "own items")
    eq(S.own.days, ownDayN, "recorded days = the distinct days in the saved store")
    check(S.own.lastScan and S.own.lastScan > 0, "last scan time")
    eq(S.own.lastItems, saved.items, "the scan report's item count is the saved scan state's")
    check(S.own.inLatest and S.own.inLatest <= S.own.items, "items the latest scan itself saw")
    local aN = 0 for _, e in pairs(R.auc) do if type(e) == "table" and type(e.h) == "table" then aN = aN + 1 end end
    eq(S.auctionator.items, aN, "Auctionator items")
    check(S.auctionator.days >= 4, "Auctionator holds several recorded days: " .. S.auctionator.days)
    eq(S.auctionator.lastAge, aucLatest and math.max(0, D.ScanDay() - aucLatest) or nil, "Auctionator's newest day, as old as the fixture says")
    local T = D.SourceText()
    note("SETTINGS LINES (auto):\n  " .. T.own .. "\n  " .. T.auctionator .. "\n  " .. T.showing .. "\n  " .. (T.history or ""))
    check(has(T.own, "My scans:") and has(T.own, commas_(ownDayN) .. (ownDayN == 1 and " recorded day" or " recorded days")), T.own)
    check(has(T.own, "last scanned"), T.own)
    check(has(T.auctionator, "Auctionator:") and has(T.auctionator, "recorded days")
      and has(T.auctionator, "newest " .. ((S.auctionator.lastAge == 0 and "today") or (S.auctionator.lastAge == 1 and "1 day ago") or (S.auctionator.lastAge .. " days ago"))), T.auctionator)
    check(has(T.showing, "from your scans") and has(T.showing, "from Auctionator"), T.showing)
    check(has(T.history, "imported from Auctionator"), "auto: " .. T.history)
  end)

  step("the Settings tab: three plain choices, a line per source, the one in use is marked, clicking one switches the data", function()
    UI.Show("settings"); H.advance(0.3)
    local t = visible_texts()
    __write(CFG.out_dir .. "/settings_auto.txt", t)
    for _, label in ipairs({ "My scans + Auctionator", "My scans only", "Auctionator only" }) do check(btn(label), "button " .. label) end
    check(has(t, "PRICE SOURCE") and has(t, "My scans: ") and has(t, "Auctionator: ") and has(t, "Showing "), "the lines beside the control")
    check(btn("My scans + Auctionator").active and not btn("My scans only").active, "auto is marked")
    btn("My scans only"):Click(); H.advance(0.3)
    eq(ns.db.settings.priceSource, "own")
    t = visible_texts()
    __write(CFG.out_dir .. "/settings_own.txt", t)
    check(btn("My scans only").active and not btn("My scans + Auctionator").active, "own is marked")
    check(has(t, "from your scans only") and has(t, "imported from Auctionator"), "the line says what is shown and that history is imported")
    btn("Auctionator only"):Click(); H.advance(0.3)
    t = visible_texts()
    check(has(t, "from Auctionator only") and has(t, "your own scans are ignored"), "Auctionator only")
    btn("My scans + Auctionator"):Click(); H.advance(0.3)
    eq(ns.db.settings.priceSource, "auto")
  end)

  -- what each tab, the card, the tooltip and the strip give under each source
  local seen = {}
  local function probe(src)
    setSource(src)
    local r = { src = src }
    local _, how = D.PriceTable(); r.how = how
    local idx = D.Index()
    r.count, r.fresh, r.up, r.down, r.history, r.thin = idx.count, idx.fresh, idx.up, idx.down, idx.history, idx.thin
    local mv = D.LocalMovers(60); r.mUp, r.mDown = #mv.up, #mv.down
    local tr = D.Trend(ID); r.trend, r.n, r.basis, r.imported = tr and tr.word, tr and tr.n, tr and tr.basis, tr and tr.imported
    r.hist = #D.History(ID, 30)
    local mo = D.Momentum(ID); r.mom = mo and mo.word
    local cats = D.Categories({ all = true })
    r.cats, r.catsWithPct = #cats.list, 0
    for _, c in ipairs(cats.list) do if c.pct then r.catsWithPct = r.catsWithPct + 1 end end
    UI.Show("movers"); H.advance(0.3)
    r.moversTab = visible_texts()
    UI.Show("pulse"); H.advance(0.3)
    r.pulseTab = visible_texts()
    UI.ShowItem(ID); H.advance(0.3)
    r.card = visible_texts()
    r.tip = table.concat(tooltip_lines(ID), " // ")
    seen[src] = r
    note(string.format("[%s] table=%s items=%d today=%d movers up/down=%d/%d breadth up/down=%d/%d withHistory=%d thin=%d | item %d trend=%s n=%d basis=%s imported=%s history=%d momentum=%s | categories=%d (%d coloured)",
      src, r.how, r.count, r.fresh, r.mUp, r.mDown, r.up, r.down, r.history, r.thin, ID, tostring(r.trend), r.n or 0, tostring(r.basis), tostring(r.imported), r.hist, tostring(r.mom), r.cats, r.catsWithPct))
    return r
  end

  step("auto: populated (the owner's earlier observation)", function()
    local r = probe("auto")
    eq(r.how, "merged")
    check(r.count > count_keys(rec.items) - 1, "the union of both tables")
    check(r.mUp > 0 and r.mDown > 0 and r.history > 1000, "movers and history exist")
    check(r.trend ~= "Not enough history" and r.n >= 4, "trend has days: " .. r.n)
    check(not has(r.moversTab, "Nothing to compare yet"), "no empty-state sentence")
  end)

  step("own: not empty any more. Auctionator's earlier days stand in as marked history; prices stay ours", function()
    local r = probe("own")
    eq(r.how, "own")
    eq(r.count, count_keys(rec.items), "only the items our scanner priced")
    check(r.mUp > 0 and r.mDown > 0, "movers exist in own mode: " .. r.mUp .. "/" .. r.mDown)
    check(r.history > 1000, "items with an earlier day to compare: " .. r.history)
    local addExp, ownWin = importable(ID, D.ScanDay())
    check(r.trend ~= "Not enough history" and r.n >= 3, "trend from the item's history: " .. tostring(r.trend) .. " n=" .. tostring(r.n))
    if r.basis == "min" then
      eq(r.imported, addExp, "the imported days are exactly the ones Auctionator lends and we lack")
      eq(r.n, ownWin + addExp, "trend days = our window days + the imported ones")
    else
      eq(r.basis, "market"); eq(r.imported, 0, "a market-price series is our own days only")
    end
    check(r.hist >= r.n, "the history lists at least the days the trend is read from")
    if r.basis == "min" and r.hist <= WINDOW then eq(r.hist, r.n, "on the minimum-price basis, within the window, history = the days the trend is read from") end
    check(r.catsWithPct > 0, "categories have a change to colour by")
    eq(D.Price(ID), rec.items[tostring(ID)].m, "the price is ours, not Auctionator's")
    check(not has(r.moversTab, "Nothing to compare yet"), "no empty-state sentence when there is history")
    check(has(r.card, "from your own scans"), "card names the source")
    if r.imported > 0 then check(has(r.card, "Auctionator's earlier prices, imported"), "card says part of the history is imported") end
    check(has(r.tip, r.trend), "the tooltip carries the trend word the data layer gives (" .. tostring(r.trend) .. "): " .. r.tip)
    check(has(r.pulseTab, "% up"), "pulse strip breadth")
    -- the store itself was never written
    for k, e in pairs(rec.items) do check(e.imp == nil, "no import marker in the saved store: " .. k) break end
    eq(count_keys(R.prices.realms[realm].items[tostring(ID)].h), ownHistoryLen[tostring(ID)], "the item's recorded days in the saved store are as they were: imports are a view")
  end)

  step("auctionator: its own table, as before", function()
    local r = probe("auctionator")
    eq(r.how, "db_mixin")
    check(r.count >= 1000, "all of Auctionator's priced items: " .. r.count)
    -- movers compare the newest snapshot with the one about a day before it: only meaningful while Auctionator's newest day is recent
    if aucLatest and D.ScanDay() - aucLatest <= 1 then check(r.mUp > 0, "movers") end
    check(has(r.card, "from Auctionator"), "card names the source")
  end)

  step("a source change shows the new source at once: no stale category list, no stale summary", function()
    setSource("auto")
    local a = D.Categories({ all = true })
    check(a.done)
    setSource("own")
    local b = D.Categories({ chunk = 0 })
    eq(b.stale, false, "the old source's categories are not shown as stale")
    eq(#b.list, 0)
    local n = 0
    for _, c in ipairs(D.Categories({ all = true }).list) do n = n + c.count end
    eq(n, count_keys(rec.items), "categories rebuilt from the new source")
    check(D.SourceSummary().active.from == "own")
    setSource("auto")
    eq(D.SourceSummary().active.from, "both")
  end)

  -- The store as a brand-new install would hold it: the fixture cut down to its latest recorded day (every per-day table
  -- keeps only that day; items the latest scan did not record drop out). Built from the fixture, so it is one day
  -- whether the owner has scanned once or for weeks.
  local function oneDayItems()
    local out = {}
    for k, e in pairs(rec.items) do
      local keep, any = {}, false
      for name, v in pairs(e) do
        if type(v) == "table" and (name == "h" or name == "l" or name == "a" or name == "c" or name == "k") then
          local sub = {}
          for d, x in pairs(v) do if tonumber(d) and math.floor(tonumber(d)) == ownLatest then sub[d] = x; if name == "h" then any = true end end end
          keep[name] = sub
        else
          keep[name] = v
        end
      end
      if any then out[k] = keep end
    end
    return out
  end

  step("brand-new store (no Auctionator, one recorded day): says so in words, never looks broken", function()
    local saveA, saveDB = G.Auctionator, rawget(G, "AUCTIONATOR_PRICE_DATABASE")
    local fullItems = rec.items
    local function restore()
      rec.items = fullItems
      rawset(G, "Auctionator", saveA)
      rawset(G, "AUCTIONATOR_PRICE_DATABASE", saveDB)
      setSource("auto"); D.Invalidate()
    end
    local one = oneDayItems()
    local nOne = count_keys(one)
    check(nOne > 0, "the latest day holds items")
    rec.items = one
    rawset(G, "Auctionator", nil)
    rawset(G, "AUCTIONATOR_PRICE_DATABASE", nil)
    local okRun, errRun = xpcall(function()
    setSource("own")
    H.advance(301); D.Invalidate()
    local idx = D.Index()
    eq(idx.history, 0, "nothing has an earlier day"); eq(idx.up + idx.down, 0)
    check(idx.count == nOne, "prices are all there")
    local S = D.SourceSummary()
    eq(S.active.depth, 1); eq(S.auctionator.installed, false)
    local T = D.SourceText()
    check(has(T.history, "second scan day"), T.history)
    check(has(T.auctionator, "not installed"), T.auctionator)
    check(has(D.MoversEmptyText(), "second scan day"), D.MoversEmptyText())
    UI.Show("movers"); H.advance(0.3)
    local t = visible_texts()
    check(has(t, "Nothing to compare yet") and has(t, "second scan day"), "Movers tab explains: " .. t:sub(-500))
    check(btn("Pipeline"), "the Pipeline control is still there")
    UI.Show("pulse"); H.advance(0.3)
    t = visible_texts()
    check(has(t, "needs a 2nd scan day"), "breadth in the strip says what it waits for")
    check(has(t, "starts with the 2nd scan day"), "the breadth tile says it too")
    check(has(t, "Scan ") and has(t, "ago: " .. commas_(saved.items) .. " items"), "the strip reports what the last scan produced")
    UI.Show("settings"); H.advance(0.3)
    t = visible_texts()
    check(has(t, "Auctionator: not installed") and has(t, "start with the second scan day"), "settings line")
    -- the heatmap: neutral tiles sized by weight, and the sentence that explains it
    UI.Show("pulse"); H.advance(0.3)
    btn("Categories"):Click(); H.advance(2)
    t = visible_texts()
    __write(CFG.out_dir .. "/heat_thin.txt", t)
    check(has(t, "Colour arrives with the second day of scans"), "thin-data sentence")
    check(not has(t, string.format("-%d%% or worse", UI.HEAT.catBound)), "no colour scale while there is nothing to colour by")
    local tiles = find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and type(w.key) == "string" end)
    check(#tiles >= 8, "tiles: " .. #tiles)
    local area = 0
    for _, tl in ipairs(tiles) do
      near(tl.fillColor[1], UI.HEAT.slate[1], "neutral tile " .. tl.key); near(tl.fillColor[2], UI.HEAT.slate[2])
      area = area + tl.cell.w * tl.cell.h
    end
    eq(area, 736 * 322, "sized by weight, filling the area")
    -- the same on an item map
    tiles[1]:Click(); H.advance(0.5)
    t = visible_texts()
    check(has(t, "Colour arrives with the second day of scans"), "item map explains it as well")
    end, function(e) return e end)
    restore()                       -- always, so a failure here cannot cascade into the steps after it
    if not okRun then error(errRun, 0) end
  end)

  step("heatmap on the real data: categories sized by listed value, coloured by change, drill-down, list switch, stable repaints", function()
    for _, src in ipairs({ "own", "auto" }) do
      setSource(src); H.advance(301); D.Invalidate()
      UI.Show("pulse"); H.advance(0.3)
      if btn("Categories") then btn("Categories"):Click() end
      H.advance(3)
      local t = visible_texts()
      local b_ = UI.HEAT.catBound
    check(has(t, string.format("-%d%% or worse", b_)) and has(t, string.format("+%d%% or better", b_)), src .. ": the legend shows the scale (+-" .. b_ .. "%)")
      local tiles = find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and type(w.key) == "string" end)
      check(#tiles >= 10, src .. ": tiles " .. #tiles)
      local res = D.Categories({ all = true })
      local tot, byKey, area = 0, {}, 0
      for _, c in ipairs(res.list) do byKey[c.key] = c; tot = tot + c.weight end
      local layout = {}
      for _, tl in ipairs(tiles) do
        local c = tl.cell
        check(c.x >= 0 and c.y >= 0 and c.x + c.w <= 736 and c.y + c.h <= 322, "in bounds")
        local ideal = byKey[tl.key].weight / tot * 736 * 322
        check(math.abs(c.w * c.h - ideal) <= c.w + c.h + 2, src .. " " .. tl.key .. " area")
        area = area + c.w * c.h
        layout[#layout + 1] = string.format("%-12s %4dx%-4d at %3d,%-3d  %-9s pct=%s class=%s fill=%.2f,%.2f,%.2f", tl.key, c.w, c.h, c.x, c.y, byKey[tl.key].label,
          byKey[tl.key].pct and string.format("%+.1f", byKey[tl.key].pct) or "-", tl.class, tl.fillColor[1], tl.fillColor[2], tl.fillColor[3])
      end
      eq(area, 736 * 322)
      -- no single absurd price owns the map (the real Auctionator table holds an item at 10,000,000 gold)
      local biggest = 0
      for _, tl in ipairs(tiles) do biggest = math.max(biggest, tl.cell.w * tl.cell.h) end
      check(biggest < 0.45 * 736 * 322, src .. ": the largest tile takes " .. string.format("%.0f%%", 100 * biggest / (736 * 322)))
      check(res.valueCap and res.valueCap > 0, "a weight cap was applied")
      table.sort(layout)
      note("HEATMAP (" .. src .. "):\n  " .. table.concat(layout, "\n  "))
      -- stable
      local before = {}
      for _, tl in ipairs(tiles) do before[tl.key] = tl.cell.x .. "," .. tl.cell.y .. "," .. tl.cell.w .. "," .. tl.cell.h end
      UI.Refresh(true); H.advance(0.3); D.Invalidate(); UI.Refresh(true); H.advance(3)
      for _, tl in ipairs(find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and type(w.key) == "string" end)) do
        eq(tl.cell.x .. "," .. tl.cell.y .. "," .. tl.cell.w .. "," .. tl.cell.h, before[tl.key], src .. " tile moved: " .. tl.key)
      end
      -- drill into the biggest category: a heatmap of its items, same scale, then the list
      local big = tiles[1]
      for _, tl in ipairs(tiles) do if tl.cell.w * tl.cell.h > big.cell.w * big.cell.h then big = tl end end
      big:Click(); H.advance(0.5)
      local items = find_widgets(function(w) return w.Fill and w.key and w:IsVisible() and (type(w.key) == "number" or w.key == "rest") end)
      check(#items >= 20 and #items <= UI.HEAT.MAX_ITEM_TILES + 1, src .. ": item tiles " .. #items)
      local heat = D.CategoryHeat(big.key, UI.HEAT.MAX_ITEM_TILES)
      local totW = 0
      for _, it in ipairs(heat.items) do totW = totW + it.weight end
      if heat.rest then totW = totW + heat.rest.weight end
      local itemArea = 0
      for _, tl in ipairs(items) do
        local c = tl.cell
        check(c.x >= 0 and c.y >= 0 and c.x + c.w <= 736 and c.y + c.h <= 322 - 28, "item tile in bounds")
        itemArea = itemArea + c.w * c.h
      end
      eq(itemArea, 736 * (322 - 28), "item cells tile the area")
      if heat.rest then check(find_widgets(function(w) return w.key == "rest" and w:IsVisible() end)[1], "aggregate tile for the rest") end
      check(has(visible_texts(), "Map") and has(visible_texts(), "List"), "Map / List switch")
      btn("List"):Click(); H.advance(0.5)
      check(#find_widgets(function(w) return w.arrow and w.range and w.id and w:IsVisible() end) > 5, "the list view has rows")
      btn("Map"):Click(); H.advance(0.5)
      check(#find_widgets(function(w) return w.Fill and type(w.key) == "number" and w:IsVisible() end) >= 20, "map again")
      find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == "< Categories" end)[1]:Click(); H.advance(0.3)
    end
  end)

  step("the scan report connects to what the window shows", function()
    local mark = #H.chat
    ns.Scan.ReportShown()
    local c = chatSince(mark)
    note("SCAN REPORT LINES:\n  " .. string.gsub(c, "\n", "\n  "))
    check(has(c, "My scans: ") and has(c, "recorded") and has(c, "Showing "), c)
    -- the store's items stamped by the newest scan (lt = the time of the last scan that saw the item)
    local maxLt, inLatest = 0, 0
    for _, e in pairs(rec.items) do local lt = tonumber(e.lt) if lt and lt > maxLt then maxLt = lt end end
    for _, e in pairs(rec.items) do if tonumber(e.lt) == maxLt then inLatest = inLatest + 1 end end
    if inLatest < count_keys(rec.items) then
      check(has(c, commas_(inLatest) .. " seen by this scan"), "the store keeps items the latest scan did not see, and the report says how many it did: " .. c)
    else
      check(not has(c, "seen by this scan"), "nothing to qualify when the latest scan saw every item: " .. c)
    end
    UI.Show("pulse"); H.advance(0.3)
    check(has(visible_texts(), "ago: " .. commas_(saved.items) .. " items"), "the strip: " .. visible_texts():sub(1, 300))
  end)

  step("the item card for the owner's item, under own, tells the truth about its history", function()
    setSource("own")
    UI.ShowItem(ID); H.advance(0.3)
    local t = visible_texts()
    __write(CFG.out_dir .. "/card_own_" .. ID .. ".txt", t)
    check(has(t, "from your own scans"), "source")
    check(not has(t, "1 recorded day so far"), "no false 'one day' with imported days")
    if seen.own.imported and seen.own.imported > 0 then check(has(t, "imported"), "marked") end
  end)

  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
    __write(CFG.out_dir .. "/real_store_evidence.txt", table.concat(ev, "\n"))
  end)
end

-- ============================================================ the board the addon carries (BoardData.lua)
function M.board()
  local ns = X.ns()
  X.steps_core()
  X.steps_login(false)
  local D, UI = ns.Data, ns.UI
  local function btn(label) return find_widgets(function(w) return w.__.type == "Button" and w.label and w.label:GetText() == label and w:IsVisible() end)[1] end
  local function load_bundle()
    local src = __read(CFG.addon_dir .. "/BoardData.lua")
    check(src, "addon/DecadesMarket/BoardData.lua exists (the repo carries a generated copy)")
    local f, err = load(src, "@BoardData.lua", "t")
    check(f, tostring(err))
    f("DecadesMarket", ns)
    D.Invalidate()
  end
  local function clear()
    rawset(G, "DecadesMarketBoard", nil)
    ns.BundledBoard = nil
    D.Invalidate()
  end
  local bundledAt

  step("the toc lists BoardData.lua after Core.lua and before the files that read the board", function()
    local toc = __read(CFG.addon_dir .. "/DecadesMarket.toc")
    local order = {}
    for line in string.gmatch(toc, "[^\r\n]+") do
      if not string.find(line, "^%s*##") and string.find(line, "%S") then order[#order + 1] = (string.gsub(line, "%s+$", "")) end
    end
    local pos = {}
    for i, f in ipairs(order) do pos[f] = i end
    check(pos["BoardData.lua"], "BoardData.lua is in the toc")
    check(pos["Core.lua"] < pos["BoardData.lua"], "after Core.lua (the namespace exists)")
    for _, reader in ipairs({ "Data.lua", "Tooltip.lua", "UI.lua" }) do check(pos["BoardData.lua"] < pos[reader], "before " .. reader) end
    check(__exists(CFG.addon_dir .. "/BoardData.lua"), "the file is in the addon folder")
  end)

  step("no board anywhere: nothing raises, the Pipeline control stays visible, disabled, and says why and what makes a board", function()
    clear()
    eq(D.Board(), nil); eq(D.BoardState().board, nil); eq(#D.Signals(2589), 0)
    local mark = #H.chat
    UI.Show("movers"); H.advance(0.3)
    no_window_error(mark)
    local pipe = btn("Pipeline")
    check(pipe, "the control is still on screen")
    check(pipe.disabled == true, "... but disabled")
    check(btn("Live"), "Live is there too")
    local t = visible_texts()
    check(has(t, "no board yet") and has(t, "BoardData.lua"), "a line beside it says what is missing: " .. t:sub(-300))
    -- clicking it changes nothing
    pipe:Click(); H.advance(0.3)
    check(btn("Biggest move") and not btn("Flips"), "still the live view")
    -- hovering explains
    pipe:GetScript("OnEnter")(pipe)
    local lines = {}
    for _, l in ipairs(G.GameTooltip.__.lines) do lines[#lines + 1] = l.left or "" end
    local tip = table.concat(lines, " ")
    check(has(tip, "no analysis board") and has(tip, "wowd.py") and has(tip, "BoardData.lua") and has(tip, "/reload"), "tooltip: " .. tip)
    pipe:GetScript("OnLeave")(pipe)
    check(not G.GameTooltip:IsShown())
    -- the tooltip signals simply have nothing to say
    eq(#D.Signals(5001), 0)
  end)

  step("the board the addon carries: loaded without any other addon, it is the board, and the control wakes up", function()
    clear()
    load_bundle()
    local b = ns.BundledBoard
    check(type(b) == "table" and b.version == 1 and type(b.index) == "table" and type(b.movers) == "table", "bundled board shape")
    eq(b.ret_kind, "pct", "true percentages")
    bundledAt = tonumber(b.generatedAt)
    check(bundledAt and bundledAt > 1.7e9, "generatedAt")
    check(G.DecadesMarketBoard == b, "no board existed: published as the global too")
    eq(D.Board(), b)
    local st = D.BoardState()
    eq(st.source, "bundled"); eq(st.generatedAt, bundledAt)
    local mark = #H.chat
    UI.Show("movers"); H.advance(0.3)
    local pipe = btn("Pipeline")
    check(pipe and not pipe.disabled, "enabled")
    pipe:Click(); H.advance(0.3)
    no_window_error(mark)
    local t = visible_texts()
    check(has(t, "Pipeline board generated") and has(t, "carried by this addon"), "the view says where the board is from")
    check(btn("Flips") and btn("Squeeze"), "the board views")
    btn("Live"):Click(); H.advance(0.3)
    -- signals from it reach item tooltips
    local row = b.movers.up[1] or b.movers.down[1]
    check(row, "the bundled board has movers")
    local sig = D.Signals(row.i)
    check(#sig >= 1 and has(sig[1].text, "Mover"), "signal for the board's top mover")
  end)

  step("another addon's NEWER board wins, and loading ours does not clobber it", function()
    clear()
    local theirs = { version = 1, generatedAt = bundledAt + 500, realm = "theirs", movers = { up = {}, down = {} }, index = {} }
    rawset(G, "DecadesMarketBoard", theirs)
    load_bundle()
    check(G.DecadesMarketBoard == theirs, "the newer global board is left alone")
    check(ns.BundledBoard and ns.BundledBoard ~= theirs, "ours is still kept in the addon's namespace")
    eq(D.Board(), theirs); eq(D.BoardState().source, "global")
  end)

  step("another addon's OLDER board loses: ours takes over, at load time and at read time", function()
    clear()
    local theirs = { version = 1, generatedAt = bundledAt - 500, realm = "theirs", movers = { up = {}, down = {} }, index = {} }
    rawset(G, "DecadesMarketBoard", theirs)
    load_bundle()
    check(G.DecadesMarketBoard == ns.BundledBoard, "the global now holds the newer, bundled board")
    eq(D.Board(), ns.BundledBoard)
    -- the other addon defines its (older) board AFTER we loaded: reads still take the newer one
    local late = { version = 1, generatedAt = bundledAt - 100, realm = "late", movers = { up = {}, down = {} }, index = {} }
    rawset(G, "DecadesMarketBoard", late)
    D.Invalidate()
    eq(D.Board(), ns.BundledBoard, "read-time choice: newer generatedAt wins")
    eq(D.BoardState().source, "bundled")
    -- and when it is newer at read time, it wins
    late.generatedAt = bundledAt + 10
    eq(D.Board(), late); eq(D.BoardState().source, "global")
    -- equal stamps: the global (the same data, and the other addon's own copy)
    late.generatedAt = bundledAt
    eq(D.Board(), late)
  end)

  step("a board with no generatedAt never beats one that has it; a malformed global is ignored", function()
    clear()
    load_bundle()
    rawset(G, "DecadesMarketBoard", { version = 1, movers = {} })
    eq(D.Board(), ns.BundledBoard, "no stamp = oldest")
    rawset(G, "DecadesMarketBoard", "garbage")
    eq(D.Board(), ns.BundledBoard, "not a table: ignored")
    rawset(G, "DecadesMarketBoard", nil)
    ns.BundledBoard = "garbage"
    eq(D.Board(), nil, "a malformed bundled board is no board")
    UI.Show("movers"); H.advance(0.3)
    check(btn("Pipeline") and btn("Pipeline").disabled, "and the control says so")
  end)

  step("PLAYER_LOGOUT", function()
    H.fire_event("PLAYER_LOGOUT")
  end)
end


-- trading tools scenarios (tools, tools_real): tools_steps.lua
do
  local src = __read(CFG.harness_dir .. "/tools_steps.lua")
  local f = src and load(src, "@tools_steps.lua", "t")
  if f then for k, v in pairs(f(X)) do M[k] = v end end
end

return M
