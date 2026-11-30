-- ToolsBook.lua -- sniper list and reset finder. Both read the order books of the last own scan.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

-- ================================================================ sniper
-- Tools.Sniper(opts) -> {
--   ok, reason, reasonKey,
--   rows = { { id, units, cost, avgUnit, cheapest, maxBuy, market, ref, refClamped, exit = "ah"|"vendor",
--              resaleUnit (net per unit), net (total net), profit, roi, vendor, sellHours, sellGrade, sellEta,
--              slow, moreMaybe, days, auctions, bookUnits, vkey, vname, vlink (2.7.0: the row is one VERSION of
--              the item, "Cruelian Ring of the Boar") } } best profit first,
--   total (rows before the cap), excluded = { thin, history, unprofitable }, scanAgeH, scanned, note }
-- opts: minRoi (default K.SNIPE_MIN_ROI), minProfit, maxSpend (total copper per row), limit,
--       verMin (2.7.0: listings AND units one gear version needs, default K.SNIPE_VER_MIN_LISTINGS, 1-50).
-- Guards: books with fewer than SNIPE_MIN_AUCTIONS listings or SNIPE_MIN_UNITS units are skipped
-- (market price is one or two sellers); items with fewer than SNIPE_MIN_DAYS recorded days are
-- skipped; the resale price is the MARKET price (never the cheapest listing) and is capped at
-- SNIPE_SPIKE_CAP x the median day low; when a vendor pays more than the auction house nets, the
-- exit is the vendor and the row says so. The vendor exit is only evaluated for items that already
-- show a discount to market (it avoids loading item data for the whole store).
-- SnipeValue(id, book, ver, minRoi, verMin) -> v | nil, "thin"|"history"
--   v = { ref, clamped, exit = "ah"|"vendor", resaleNet (per unit), maxBuy, vendor, hist }
-- What one order book is worth to a sniper: the resale per unit and the highest unit price worth paying. Shared by
-- the Sniper list (the scanned listings) and Live Sniper (2.10.0: the listings seen live), so both use one rule.
local function SnipeValue(id, book, ver, minRoi, verMin)
  local minA, minU = K.SNIPE_MIN_AUCTIONS, K.SNIPE_MIN_UNITS
  if ver then minA, minU = verMin, verMin end
  if book.auctions < minA or book.units < minU then return nil, "thin" end
  local hist = I.Hist(id, ver and ver.key)
  if hist.n < K.SNIPE_MIN_DAYS then return nil, "history" end
  local ref, clamped = book.market, false
  if hist.medianLow and ref > hist.medianLow * K.SNIPE_SPIKE_CAP then
    ref, clamped = math.floor(hist.medianLow * K.SNIPE_SPIKE_CAP), true
  end
  local netAh = I.Cut(ref)
  local vendor = ns.Data.VendorSell(id)
  local exit, resaleNet = "ah", netAh
  if vendor and vendor >= netAh then exit, resaleNet = "vendor", vendor end
  return { ref = ref, clamped = clamped, exit = exit, resaleNet = resaleNet, maxBuy = math.floor(resaleNet / (1 + minRoi)),
           vendor = vendor, hist = hist }
end
I.SnipeValue = SnipeValue

local function Sniper(opts)
  opts = opts or {}
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  if si.ageH and si.ageH > K.SNIPE_MAX_SCAN_AGE_H then
    local r = I.Fail("stale", string.format("(last scan %.0f hours ago)", si.ageH))
    r.scanAgeH = si.ageH
    return r
  end
  local tbl = ns.Data.PriceTable()
  if not tbl then return I.Fail("noscan") end
  local minRoi = opts.minRoi or K.SNIPE_MIN_ROI
  local minProfit = opts.minProfit or K.SNIPE_MIN_PROFIT
  -- versions: cheap item versions still gathering their own scan-days (or not told apart by the last scan);
  -- versionsThin: cheap item versions with too few listings or units of their own to trust a market price
  local excluded = { thin = 0, history = 0, unprofitable = 0, versions = 0, versionsThin = 0 }
  local rows = {}
  local cutRoi = K.AH_CUT / (1 + minRoi)
  local verMin = math.max(1, math.min(50, math.floor(tonumber(opts.verMin) or K.SNIPE_VER_MIN_LISTINGS)))

  -- one order book: the item's, or (2.7.0) one version's of it
  local function evaluate(id, book, ver)
    local v, why = SnipeValue(id, book, ver, minRoi, verMin)
    if why == "thin" then
      excluded.thin = excluded.thin + 1
      if ver then excluded.versionsThin = excluded.versionsThin + 1 end
      return
    elseif why == "history" then
      excluded.history = excluded.history + 1
      if ver then excluded.versions = excluded.versions + 1 end
      return
    end
    local hist, ref, clamped, vendor, exit, resaleNet, maxBuy = v.hist, v.ref, v.clamped, v.vendor, v.exit, v.resaleNet, v.maxBuy
    local units, cost, more = I.Buyable(book, maxBuy, nil)
    if opts.maxSpend and cost > opts.maxSpend then
      -- trim to the budget, cheapest first
      units, cost = 0, 0
      for _, lv in ipairs(book.levels) do
        if lv.bucket or lv.price > maxBuy then break end
        local can = math.min(lv.qty, math.floor((opts.maxSpend - cost) / lv.price))
        if can <= 0 then break end
        units, cost = units + can, cost + can * lv.price
        if can < lv.qty then break end
      end
    end
    local profit = units * resaleNet - cost
    if units > 0 and profit >= minProfit and profit / units >= K.SNIPE_MIN_UNIT_PROFIT then
      local row = { id = id, units = units, cost = cost, avgUnit = cost / units, cheapest = book.cheapest,
                    maxBuy = maxBuy, market = book.market, ref = ref, refClamped = clamped, exit = exit,
                    resaleUnit = resaleNet, net = units * resaleNet, profit = profit, roi = profit / cost,
                    vendor = vendor, moreMaybe = more, days = hist.n, auctions = book.auctions,
                    bookUnits = book.units }
      if ver then row.vkey, row.vname, row.vlink = ver.key, ver.name, ver.link end
      if exit == "ah" then
        -- a version's estimate uses only that version's own sales and listings (2.7.0): the item's rate would
        -- count every version's sales
        local atRef = I.UnitsAtOrBelow(book, ref)
        local hours, grade = I.SellHours(id, ref, math.max(0, atRef - units), units, ver and ver.key)
        row.sellHours, row.sellGrade, row.sellEta = hours, grade, I.Eta(hours)
        row.slow = hours and hours > K.SNIPE_SLOW_HOURS or false
      end
      rows[#rows + 1] = row
    else
      excluded.unprofitable = excluded.unprofitable + 1
    end
  end

  for key, e in pairs(tbl) do
    if type(e) == "table" and e.ld and e.mk and e.m then
      local id = tonumber(key)
      -- an item that comes in versions is never judged on its blended book: a cheap "of the Monkey" is not a
      -- cheap "of the Eagle". Each version listed at the last scan is judged on its own book and history.
      local vers = id and ns.Data.Versions(id)
      if vers and vers.current == 0 then
        -- known to come in versions, but the last scan could not tell them apart: never the blended book
        excluded.versions = excluded.versions + 1
      elseif vers then
        for _, v in ipairs(vers.list) do
          local m, mk = v.min, tonumber(v.entry.mk)
          if v.current and m and mk and m > 0 and mk > 0 and m <= mk * cutRoi then
            local book = I.VersionBook(id, v.key)
            if book then evaluate(id, book, v) end
          end
        end
      else
        local mk, m = tonumber(e.mk), tonumber(e.m)
        -- cheap pre-filter: only listings that could clear the discount against the market price
        if mk and m and mk > 0 and m > 0 and m <= mk * cutRoi then
          local book = id and I.Book(id)
          if book then evaluate(id, book, nil) end
        end
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.profit ~= b.profit then return a.profit > b.profit end
    if a.id ~= b.id then return a.id < b.id end
    return tostring(a.vkey or "") < tostring(b.vkey or "")
  end)
  local total = #rows
  local limit = opts.limit or K.SNIPE_LIST_MAX
  while #rows > limit do rows[#rows] = nil end
  local r = { ok = true, rows = rows, total = total, excluded = excluded, scanAgeH = si.ageH, scanned = si.scanned }
  if total == 0 then
    r.note = string.format("Nothing is listed %d%% or more under its market price with enough depth and history (skipped: %d thin books, %d short histories).",
      math.floor((1 - K.AH_CUT / (1 + minRoi)) * 100 + 0.5), excluded.thin, excluded.history)
  end
  if excluded.versions > 0 then
    r.versionsNote = string.format("%d cheap item versions (\"... of the Boar\") wait for %d scan-days of their own prices.",
      excluded.versions, K.SNIPE_MIN_DAYS)
    if r.note then r.note = r.note .. " " .. r.versionsNote end
  end
  return r
end

function Tools.Sniper(opts)
  opts = opts or {}
  local key = string.format("sniper:%s:%s:%s:%s:%s", tostring(opts.minRoi), tostring(opts.minProfit), tostring(opts.maxSpend), tostring(opts.limit), tostring(opts.verMin))
  return I.Cached(key, Sniper, opts)
end

function Tools.SniperLines(r, n)
  if not r.ok then return { I.NotOk(r) } end
  local out = {}
  if #r.rows == 0 then out[1] = r.note; return out end
  out[1] = string.format("Sniper: %d candidates (scan %s old)", r.total, r.scanAgeH and string.format("%.1fh", r.scanAgeH) or "?")
  for i = 1, math.min(n or 8, #r.rows) do
    local x = r.rows[i]
    out[#out + 1] = string.format("  %s  buy %d for %s (max %s, mkt %s)  -> %s net, profit %s (%+.0f%%)%s%s", x.vname or I.Name(x.id), x.units,
      I.Money(x.cost), I.Money(x.maxBuy), I.Money(x.market), I.Money(x.net), I.Money(x.profit), x.roi * 100,
      x.exit == "vendor" and "  [VENDOR it]" or (x.sellEta and ("  sells ~" .. x.sellEta .. " (" .. x.sellGrade .. ")") or "  no sell-time evidence"),
      x.refClamped and "  [market looks spiked, capped]" or "")
  end
  return out
end

I.Slash("snipe", function()
  I.Say(Tools.SniperLines(Tools.Sniper()))
end, "snipe - listings well below market price from your last scan")

-- ================================================================ reset finder
-- Tools.Reset(opts) -> {
--   ok, reason, reasonKey, mode, budget,
--   rows = { item rows, best expected profit first }, total (rows before the limit), topProfit = itemID, topRoi = itemID,
--   examined (thin books looked at), skipped = { overBudget, noCandidate, mode },
--   note }
-- item row = { id, book = { units, auctions, market, cheapest }, history = { days, p75Low, supplyPerDay, supplyKnown },
--              evidence = { grade, pairs, hours }, levels = { candidate… }, best = candidate, bestRoi = candidate,
--              rank = { tier, evidence ("backed"|"partial"|"unproven"), weight, markup, sanity, score, suspect, why } }  (see RankRow)
-- candidate (one per "clear up to level j", every level evaluated) = {
--   level = j, units (everything up through this level), levelQty (units at this price only),
--   cost, avgUnit, lastClearedPrice, nextPrice,
--   relist (price used), relistCap = "history"|nil, queueAhead (units of the remaining book at or under relist),
--   netUnit (relist after cut), profitFull (everything sells at relist),
--   deposit, depositExact, soldFraction (expected share of the stock that sells before the floor is undercut),
--   soldModeled (false = assumed from the mode because there is no sell-through evidence),
--   hoursToSell, hoursToUndercut, supplyPerDay,
--   profitExpected (partial success + deposit lost on the unsold part), profitStress (half of that share sells),
--   breakEvenFraction (share that must sell at relist for zero profit, nil = never),
--   roi (expected / cost), roiFull,
--   risk = { points, grade = "low"|"medium"|"high"|"extreme", reasons = { text… } },
--   passes (clears the mode's filter), affordable (cost <= budget) }
-- opts: mode ("conservative"|"standard"|"aggressive", default the saved setting), budget (copper,
-- default the player's gold), limit. Modes change which candidates are shown and the assumed
-- re-list price (a factor on the supported price, and whether it is capped by history); every
-- candidate is computed the same way in all modes.
local GRADE_NAMES = { [0] = "none", "low", "fair", "good" }

local function RiskGrade(points)
  if points <= 1 then return "low" elseif points <= 3 then return "medium" elseif points <= 5 then return "high" end
  return "extreme"
end

local function RateUpTo(sr, b)
  local rate = 0
  if not sr then return 0 end
  for k = 1, b do
    local bk = sr.buckets[k]
    if bk and bk.rate then rate = rate + bk.rate end
  end
  return rate
end

local function EvaluateItem(id, book, mode, md, budget)
  local hist = I.Hist(id)
  local sr = ns.Data.SellRate(id)
  local levels = book.levels
  local maxJ = math.min(K.RESET_MAX_LEVELS, book.exact, #levels - 1)
  if maxJ < 1 then return nil end
  local gradeRank = sr and I.GradeRank[sr.grade] or 0
  local allRate = RateUpTo(sr, 5)
  local seller = Tools.SellersFor and Tools.SellersFor(id, K.SELLER_FRESH_H * 3600)
  local cands = {}
  local cumCost = 0
  for j = 1, maxJ do
    cumCost = cumCost + levels[j].price * levels[j].qty
    local N = levels[j].cum
    local remUnits = book.units - N
    if remUnits > 0 and N >= K.RESET_SANITY_MIN_UNITS then
      -- the market price of what is left (cheapest 15% of the remaining quantity)
      local target = math.max(1, math.ceil(remUnits * K.RESET_MARKET_FRACTION))
      local acc, mkRest = 0, levels[j + 1].price
      for i = j + 1, #levels do
        acc = acc + levels[i].qty
        mkRest = levels[i].price
        if acc >= target then break end
      end
      local raw, capped = mkRest, nil
      if md.histCap and hist.p75Low then
        local cap = hist.p75Low * md.histCap
        if cap < raw then raw, capped = cap, "history" end
      end
      local relist = math.floor(raw * md.relistFactor)
      local last = levels[j].price
      local netUnit = I.Cut(relist)
      local profitFull = N * netUnit - cumCost
      if relist > last and relist <= last * K.RESET_SANITY_MAX_MULT and profitFull >= K.RESET_SANITY_MIN_PROFIT then
        -- queue ahead of the re-listed stock: what remains and is priced at or under it
        local ahead = 0
        for i = j + 1, #levels do if levels[i].price <= relist then ahead = ahead + levels[i].qty end end
        local deposit, depExact = I.Deposit(id, N)
        -- demand at the re-list price, from the same buckets Data.TimeToSell uses
        local b = ns.Store.BucketOf(relist, levels[1].price)
        local rate = RateUpTo(sr, b)
        -- new supply: growth of the listed quantity between the last two scan-days, plus replacement of what sold
        local supplyKnown = hist.supplyPerDay ~= nil
        local supply = (supplyKnown and hist.supplyPerDay or K.RESET_DEFAULT_SUPPLY_PER_DAY * remUnits) + allRate * 24
        local tUndercut = (supply > 0) and (24 * K.RESET_UNDERCUT_SHARE * remUnits / supply) or nil
        local soldFrac, modeled, hoursSell
        if rate > 0 and gradeRank >= 1 then   -- a rate from a single scan pair is not evidence
          hoursSell = (ahead + N) / rate
          local sellsBefore = tUndercut and (rate * tUndercut) or (ahead + N)
          soldFrac = math.max(0, math.min(1, (sellsBefore - ahead) / N))
          modeled = true
        else
          soldFrac, modeled = md.noEvidenceSold, false
        end
        local netFall = I.Cut(last)         -- if undercut back down, the rest sells at the old floor
        local function expected(f)
          return N * (f * netUnit + (1 - f) * netFall) - cumCost - deposit * (1 - f)
        end
        local profitExpected = expected(soldFrac)
        local profitStress = expected(soldFrac / 2)
        local be
        if netUnit > netFall then
          be = (cumCost / N - netFall) / (netUnit - netFall)   -- deposit ignored (small, shown separately)
          if be < 0 then be = 0 elseif be > 1 then be = nil end
        end
        -- risk
        local pts, why = 0, {}
        local function add(n, text) pts = pts + n; why[#why + 1] = text end
        if gradeRank == 0 then add(3, "no sell-through evidence")
        elseif gradeRank == 1 then add(2, "weak sell-through evidence")
        elseif gradeRank == 2 then add(1, "fair sell-through evidence") end
        if hoursSell then
          if hoursSell > 72 then add(2, string.format("selling the stock would take about %s", I.Eta(hoursSell)))
          elseif hoursSell > 24 then add(1, string.format("selling the stock would take about %s", I.Eta(hoursSell))) end
        end
        if ahead > N * 3 then add(1, string.format("%d units are queued ahead at the re-list price", math.floor(ahead + 0.5))) end
        local growth = supplyKnown and (hist.supplyPerDay / remUnits) or 0
        if not supplyKnown then add(1, "no history of how fast new supply appears") end
        if growth >= 0.5 then add(2, string.format("new supply is large: the listed quantity grew by about %.0f%% of the remaining book per day", growth * 100))
        elseif growth >= 0.2 then add(1, string.format("new supply is meaningful: the listed quantity grew by about %.0f%% of the remaining book per day", growth * 100)) end
        if relist >= last * 3 then add(2, string.format("re-list is %.1fx the price you buy at", relist / last))
        elseif relist >= last * 2 then add(1, string.format("re-list is %.1fx the price you buy at", relist / last)) end
        if hist.n < 3 then add(1, "short price history (" .. hist.n .. " days)") end
        if capped then add(0, "re-list limited by the item's price history") end
        if seller and seller.topShareMin and seller.topShareMin >= K.SELLER_CONCENTRATED then
          add(1, string.format("one seller holds at least %.0f%% of the book and can refill it", seller.topShareMin * 100))
        end
        if soldFrac < 0.5 then add(1, string.format("only about %.0f%% of the stock is expected to sell before an undercut", soldFrac * 100)) end
        if pts == 0 then why[#why + 1] = "no risk factor found" end
        local c = {
          level = j, units = N, cost = cumCost, avgUnit = cumCost / N, lastClearedPrice = last,
          levelQty = levels[j].qty,
          nextPrice = levels[j + 1].price, relist = relist, relistCap = capped, queueAhead = ahead,
          netUnit = netUnit, profitFull = profitFull, deposit = deposit, depositExact = depExact,
          soldFraction = soldFrac, soldModeled = modeled, hoursToSell = hoursSell, hoursToUndercut = tUndercut,
          supplyPerDay = supply, supplyKnown = supplyKnown,
          profitExpected = profitExpected, profitStress = profitStress, breakEvenFraction = be,
          roi = profitExpected / cumCost, roiFull = profitFull / cumCost,
          risk = { points = pts, grade = RiskGrade(pts), reasons = why },
          affordable = (budget == nil) or cumCost <= budget,
        }
        -- the mode's filter
        local pass = book.units <= md.maxUnits and hist.n >= md.minDays and gradeRank >= md.minGrade
          and pts <= md.maxPoints and (hoursSell == nil or hoursSell <= K.RESET_FALLBACK_HOURS or md.maxPoints > 5)
        if pass then
          if md.needExpected then pass = profitExpected >= (md.minExpected or 0) and c.roi >= md.minRoi
          else pass = c.roiFull >= md.minRoi end
        end
        c.passes = pass
        cands[#cands + 1] = c
      end
    end
  end
  if #cands == 0 then return nil end
  local row = { id = id,
    book = { units = book.units, auctions = book.auctions, market = book.market, cheapest = book.cheapest },
    history = { days = hist.n, p75Low = hist.p75Low, supplyPerDay = hist.supplyPerDay, supplyKnown = hist.supplyPerDay ~= nil },
    evidence = { grade = sr and sr.grade or "none", pairs = sr and sr.pairs or 0, hours = sr and sr.hours or 0 },
    levels = cands }
  for _, c in ipairs(cands) do
    if c.passes and c.affordable then
      if not row.best or c.profitExpected > row.best.profitExpected then row.best = c end
      if not row.bestRoi or c.roi > row.bestRoi.roi then row.bestRoi = c end
    end
  end
  return row
end

-- ---------------------------------------------------------------- ranking
-- Every row of Tools.Reset carries row.rank so that a list can lead with what is backed by evidence instead of
-- with the biggest claimed number (which, with no evidence, is usually a stale listing far above the real price):
--   rank = { tier = 3|2|1, evidence = "backed"|"partial"|"unproven", weight, markup, sanity, score, suspect, why = { text… } }
--   tier       3 backed   : fair or good sell-through evidence for the item, a modelled sell share, and 3+ recorded days
--              2 partial  : some measured sell-through, but weak or on a short history
--              1 unproven : no measured sales; the share that sells is an assumption of the view
--   weight     RESET_RANK_WEIGHT[evidence grade]
--   markup     re-list price / the highest price you clear to
--   sanity     min(1, RESET_RANK_MARKUP / markup) * min(1, RESET_RANK_UNITS / units): 1 for an ordinary reset, small
--              for a huge re-list multiple or a huge clear
--   score      expected profit * weight * sanity
-- Tools.ResetSort(rows, "evidence") orders by tier, then score; the other keys are the raw orders.
local function RankRow(row)
  local c = row.best
  local grade = row.evidence.grade
  local rankG = I.GradeRank[grade] or 0
  local tier, word
  if c.soldModeled and rankG >= 2 and row.history.days >= 3 then tier, word = 3, "backed"
  elseif c.soldModeled then tier, word = 2, "partial"
  else tier, word = 1, "unproven" end
  local weight = K.RESET_RANK_WEIGHT[grade] or K.RESET_RANK_WEIGHT.none
  local markup = c.lastClearedPrice > 0 and c.relist / c.lastClearedPrice or 1
  local sanity = math.min(1, K.RESET_RANK_MARKUP / math.max(1, markup)) * math.min(1, K.RESET_RANK_UNITS / math.max(1, c.units))
  local why = {}
  if tier == 3 then
    why[1] = string.format("Backed: %s sell-through evidence (%d scan pairs over about %d hours) and %d recorded days.", grade, row.evidence.pairs, math.floor(row.evidence.hours + 0.5), row.history.days)
  elseif tier == 2 then
    why[1] = string.format("Partly backed: %s sell-through evidence, %d recorded days. The sell share is measured but weak.", grade == "none" and "weak" or grade, row.history.days)
  else
    why[1] = "Unproven: no measured sales for this item, so the share that sells is an assumption of the view, not a fact. The profit is on paper."
  end
  if markup > K.RESET_RANK_MARKUP then
    why[#why + 1] = string.format("The re-list price is %.1fx the highest price you clear to; ordinary resets are up to %dx. Ranked down accordingly.", markup, K.RESET_RANK_MARKUP)
  end
  if c.units > K.RESET_RANK_UNITS then
    why[#why + 1] = string.format("It clears %d units; real thin books are bought out in tens. Ranked down accordingly.", math.floor(c.units + 0.5))
  end
  return { tier = tier, evidence = word, weight = weight, markup = markup, sanity = sanity,
           score = c.profitExpected * weight * sanity, suspect = tier == 1 and sanity < 0.5, why = why }
end

Tools.RESET_SORTS = { "evidence", "expected", "full", "roi", "risk" }
local RISK_ORDER = { low = 1, medium = 2, high = 3, extreme = 4 }

-- Tools.ResetSort(rows, key) -> a NEW array in the order of key (default "evidence"). rows are Tools.Reset rows.
-- evidence : tier (backed, partial, unproven), then rank.score
-- expected : expected profit of the suggested depth, biggest first (what Tools.Reset returns)
-- full     : profit if everything sells
-- roi      : expected profit / cost
-- risk     : fewest risk points first, then expected profit
function Tools.ResetSort(rows, key)
  local out = {}
  for i, r in ipairs(rows or {}) do out[i] = r end
  local function tie(a, b) return a.id < b.id end
  local cmp
  if key == "expected" then
    cmp = function(a, b) if a.best.profitExpected ~= b.best.profitExpected then return a.best.profitExpected > b.best.profitExpected end return tie(a, b) end
  elseif key == "full" then
    cmp = function(a, b) if a.best.profitFull ~= b.best.profitFull then return a.best.profitFull > b.best.profitFull end return tie(a, b) end
  elseif key == "roi" then
    cmp = function(a, b) if a.best.roi ~= b.best.roi then return a.best.roi > b.best.roi end return tie(a, b) end
  elseif key == "risk" then
    cmp = function(a, b)
      if a.best.risk.points ~= b.best.risk.points then return a.best.risk.points < b.best.risk.points end
      if a.best.profitExpected ~= b.best.profitExpected then return a.best.profitExpected > b.best.profitExpected end
      return tie(a, b)
    end
  else
    cmp = function(a, b)
      if a.rank.tier ~= b.rank.tier then return a.rank.tier > b.rank.tier end
      if a.rank.score ~= b.rank.score then return a.rank.score > b.rank.score end
      return tie(a, b)
    end
  end
  table.sort(out, cmp)
  return out
end

local function Reset(opts)
  opts = opts or {}
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  if si.ageH and si.ageH > K.SNIPE_MAX_SCAN_AGE_H then
    return I.Fail("stale", string.format("(last scan %.0f hours ago)", si.ageH))
  end
  local tbl = ns.Data.PriceTable()
  if not tbl then return I.Fail("noscan") end
  local mode = opts.mode or Tools.Setting("resetMode") or "standard"
  local md = K.RESET_MODES[mode]
  if not md then mode = "standard"; md = K.RESET_MODES.standard end
  local budget = opts.budget
  if budget == nil then budget = I.Money_Available() end
  local rows = {}
  local examined, skipped = 0, { overBudget = 0, noCandidate = 0, mode = 0 }
  for key, e in pairs(tbl) do
    if type(e) == "table" and type(e.ld) == "table" and #e.ld >= 6 then
      local ld, units = e.ld, 0
      for i = 2, #ld, 3 do units = units + ld[i] end
      -- thin = fits the most permissive filter of any mode; the chosen mode narrows it later
      if units <= 1500 then
        local id = tonumber(key)
        local book = id and I.Book(id)
        if book and units <= md.maxUnits then
          examined = examined + 1
          local row = EvaluateItem(id, book, mode, md, budget)
          if not row then
            skipped.noCandidate = skipped.noCandidate + 1
          elseif row.best then
            rows[#rows + 1] = row
          else
            local anyAffordable = false
            for _, c in ipairs(row.levels) do if c.passes and not c.affordable then anyAffordable = true end end
            if anyAffordable then skipped.overBudget = skipped.overBudget + 1 else skipped.mode = skipped.mode + 1 end
          end
        end
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.best.profitExpected ~= b.best.profitExpected then return a.best.profitExpected > b.best.profitExpected end
    return a.id < b.id
  end)
  for _, row in ipairs(rows) do row.rank = RankRow(row) end
  local total = #rows
  local limit = opts.limit or K.RESET_LIST_MAX
  while #rows > limit do rows[#rows] = nil end
  local topProfit, topRoi
  for _, r in ipairs(rows) do
    if not topProfit or r.best.profitExpected > topProfit.best.profitExpected then topProfit = r end
    if not topRoi or r.bestRoi.roi > topRoi.bestRoi.roi then topRoi = r end
  end
  local res = { ok = true, mode = mode, budget = budget, rows = rows, total = total, examined = examined, skipped = skipped,
                topProfit = topProfit and topProfit.id, topRoi = topRoi and topRoi.id, scanAgeH = si.ageH }
  if total == 0 then
    res.note = string.format("No reset candidate in %s view (%d thin books examined; %d had no workable level, %d fit only another view, %d were over budget).",
      mode, examined, skipped.noCandidate, skipped.mode, skipped.overBudget)
  end
  return res
end

function Tools.Reset(opts)
  opts = opts or {}
  local mode = opts.mode or Tools.Setting("resetMode") or "standard"
  local key = string.format("reset:%s:%s:%s", mode, tostring(opts.budget), tostring(opts.limit))
  return I.Cached(key, Reset, opts)
end

-- Tools.ResetWatch(id, candidate) -> { ok, price } : puts the item on the watchlist with a
-- "below" alert one copper under the planned re-list price, which is what it would read if
-- someone undercut the new floor.
function Tools.ResetWatch(id, cand)
  id = ns.Util.ItemID(id)
  if not id or type(cand) ~= "table" or not cand.relist then return I.Fail("noitem") end
  if not (ns.Watch and ns.Watch.Add) then return I.Fail("nowatch") end
  local price = math.max(1, math.floor(cand.relist) - 1)
  local ok = ns.Watch.Add(id, price, nil)
  if not ok then return I.Fail("nowatch") end
  local st = I.State()
  if st then st.resetWatch[id] = { price = price, t = time() } end
  return { ok = true, price = price, rows = {} }
end

-- Tools.ResetBuyLine(id, candidate, how) -> one Buy-panel line, or nil.
-- how "level": the units at that price only (floor and cap are that price).
-- how "through": that price and every cheaper one (cap is that price, no floor).
-- The Buy panel still searches live and runs BuyCheck / BuyStep. Nothing is bought here.
function Tools.ResetBuyLine(id, cand, how)
  id = ns.Util.ItemID(id)
  if not id or type(cand) ~= "table" then return nil end
  local price = math.floor(tonumber(cand.lastClearedPrice) or 0)
  if price < 1 then return nil end
  local qty
  if how == "level" then
    qty = math.floor(tonumber(cand.levelQty) or 0)
    if qty < 1 then return nil end
    return { id = id, qty = qty, max = price, min = price }
  end
  qty = math.floor((tonumber(cand.units) or 0) + 0.5)
  if qty < 1 then return nil end
  return { id = id, qty = qty, max = price }
end

function Tools.ResetLines(r, n)
  if not r.ok then return { I.NotOk(r) } end
  if #r.rows == 0 then return { r.note } end
  local out = { string.format("Reset finder (%s, budget %s): %d candidates of %d thin books", r.mode, r.budget and I.Money(r.budget) or "unlimited", r.total, r.examined) }
  for i = 1, math.min(n or 6, #r.rows) do
    local x = r.rows[i]
    local c = x.best
    out[#out + 1] = string.format("  %s  clear %d units to level %d for %s -> re-list %s | profit %s if all sells, %s expected (%.0f%% sells before an undercut), %s stressed | roi %+.0f%% | risk %s",
      I.Name(x.id), math.floor(c.units + 0.5), c.level, I.Money(c.cost), I.Money(c.relist), I.Money(c.profitFull), I.Money(c.profitExpected),
      c.soldFraction * 100, I.Money(c.profitStress), c.roi * 100, c.risk.grade)
    out[#out + 1] = "      because: " .. table.concat(c.risk.reasons, "; ")
  end
  if r.topRoi and r.topRoi ~= r.topProfit then out[#out + 1] = "  best return on gold: " .. I.Name(r.topRoi) end
  return out
end

I.Slash("reset", function(rest)
  local word = rest:match("^(%a+)")
  if word == "conservative" or word == "standard" or word == "aggressive" then
    Tools.Setting("resetMode", word)
    ns.Print("reset view set to " .. word)
  end
  I.Say(Tools.ResetLines(Tools.Reset()))
end, "reset [conservative|standard|aggressive] - thin books worth clearing and re-listing (risky)")
