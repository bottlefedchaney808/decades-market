-- ToolsPrice.lua -- the weekday pattern and the smart price.
--
-- Tools.Season() -> the market-wide weekday pattern of the last 35 days of recorded days.
-- Tools.SmartPrice(id, opts) -> one suggested unit price for an item you hold, with every reason
--   that moved it. Reads the last scan and the recorded history only; sends nothing.
--
-- How the smart price is made (the same text is in the README):
--   1. ANCHOR, read off the order book.
--        * With fair or good sell-through evidence: the highest price level buyers have been reaching within
--          half of the longest auction (so there is room to spare before it expires), never above market + 25%.
--        * Without it: just under the cheapest listing when the book is tight (the cheapest listing is
--          within 10% of the market price), else the market price (the cheap end is bait or a stray).
--   2. ADJUSTMENTS, each small, capped and listed: momentum (half of what the recent daily rate would
--      move the price while the auction waits) or, with only 3 recorded days, the trend; the place in
--      the 14-day range; listed supply thinning or piling up; a stronger or weaker weekday the auction
--      lives into. Together never more than +10% / -4%.
--   3. SNAP back onto the book: a level up to 3% above the target is worth sitting just under (same
--      queue, more gold); a target at or under the cheapest listing becomes a plain 1% undercut.
--   4. GUARDS: with sell-through evidence, stepped down until the estimate fits inside the longest
--      auction; never below your own cheapest auction when you are the cheapest; never where a vendor
--      would pay more; when a recipe's materials have an exact cost, never below what covers that cost
--      after the cut unless that price is more than 25% above the market.
-- Nothing here is a forecast. Each adjustment says what it saw and how much it moved the price.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local log, exp, floor, max, min, abs = math.log, math.exp, math.floor, math.max, math.min, math.abs

-- ================================================================ auction durations
-- The duration index the post calls take is 1, 2, 3 everywhere; what they last differs by client.
-- Builds 16000-19999 (this client; Auctionator's Source_Forever\Constants.lua) run 2 / 8 / 24 hours,
-- the others 12 / 24 / 48.
local durations
function I.Durations()
  if durations then return durations end
  local build
  pcall(function() build = select(4, GetBuildInfo()) end)
  build = tonumber(build) or 0
  if build >= 16000 and build < 20000 then
    durations = { { idx = 1, hours = 2, label = "2h" }, { idx = 2, hours = 8, label = "8h" }, { idx = 3, hours = 24, label = "24h" } }
  else
    durations = { { idx = 1, hours = 12, label = "12h" }, { idx = 2, hours = 24, label = "24h" }, { idx = 3, hours = 48, label = "48h" } }
  end
  return durations
end

-- ================================================================ weekday pattern
-- Tools.Season() -> {
--   ok, reason, reasonKey,
--   grade = "none"|"low"|"fair"|"good" (2 / 3 / 4 full weeks; our own store keeps 35 days, so "good" can come from our own scans), weeks, dates (recorded dates used), items (sampled),
--   f = { [0..6] = fraction against the week's average, 0 = Sunday } (nil for a weekday never recorded),
--   n = { [0..6] = weeks that weekday was recorded in },
--   today (weekday of the current scan-day), best, worst (weekdays), spread (best minus worst), flat (spread under 1%) }
-- Method. For every sampled item, each recorded day's low against the item's own average over the window
-- (in logs, clamped to +-50% so one bait listing cannot swing a date). A date's value is the mean of that
-- over the items recorded on it. Dates are grouped in 7-day blocks counted back from the latest recorded
-- date, and each date is measured against its own block's mean, so a market that is simply rising or
-- falling over the month does not look like a weekday effect. A weekday's figure is the mean over blocks.
-- It is market-wide on purpose: one item has three or four points per weekday in this window, the whole
-- market has thousands.
local NAMES = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
Tools.WEEKDAYS = NAMES

local function WeekdayOf(day)
  local w
  pcall(function() w = tonumber(date("%w", ns.Data.ScanDay0() + day * 86400 + 43200)) end)
  return w
end
I.WeekdayOf = WeekdayOf

local seasonCache = { key = nil, val = nil }

local function ComputeSeason()
  local tbl = ns.Data.PriceTable()
  if not tbl then return I.Fail("noscan") end
  local today = ns.Data.ScanDay()
  local first = today - K.SEASON_WINDOW_DAYS
  local sum, cnt = {}, {}
  local D, V = {}, {}
  local items = 0
  for _, e in pairs(tbl) do
    if type(e) == "table" and type(e.h) == "table" then
      local n, tot = 0, 0
      for dk, hv in pairs(e.h) do
        local d = tonumber(dk)
        if d and d > first and d <= today then
          d = floor(d)
          local v = ns.Data.DayValue(e.l, d) or tonumber(hv)
          if v and v > 0 then
            n = n + 1
            D[n], V[n] = d, log(v)
            tot = tot + V[n]
          end
        end
      end
      if n >= K.SEASON_MIN_ITEM_DAYS then
        local mean = tot / n
        for i = 1, n do
          local r = V[i] - mean
          if r > 0.5 then r = 0.5 elseif r < -0.5 then r = -0.5 end
          local d = D[i]
          sum[d] = (sum[d] or 0) + r
          cnt[d] = (cnt[d] or 0) + 1
        end
        items = items + 1
        if items >= K.SEASON_MAX_ITEMS then break end
      end
    end
  end
  local latest
  for d, c in pairs(cnt) do
    if c >= K.SEASON_MIN_ITEMS and (not latest or d > latest) then latest = d end
  end
  local out = { ok = true, grade = "none", weeks = 0, dates = 0, items = items, f = {}, n = {}, today = WeekdayOf(today) }
  if not latest then
    out.note = "No weekday pattern yet: it needs 2 full weeks of recorded scan days."
    return out
  end
  local wsum, wn = {}, {}
  for b = 0, floor(K.SEASON_WINDOW_DAYS / 7) - 1 do
    local vals, n, tot = {}, 0, 0
    for d = latest - 7 * b - 6, latest - 7 * b do
      if (cnt[d] or 0) >= K.SEASON_MIN_ITEMS then
        local v = sum[d] / cnt[d]
        vals[d] = v
        n, tot = n + 1, tot + v
      end
    end
    if n >= K.SEASON_MIN_BLOCK_DAYS then
      out.weeks = out.weeks + 1
      out.dates = out.dates + n
      local mean = tot / n
      for d, v in pairs(vals) do
        local w = WeekdayOf(d)
        if w then
          wsum[w] = (wsum[w] or 0) + (v - mean)
          wn[w] = (wn[w] or 0) + 1
        end
      end
    end
  end
  local best, worst
  for w = 0, 6 do
    out.n[w] = wn[w] or 0
    if wn[w] then
      out.f[w] = exp(wsum[w] / wn[w]) - 1
      if not best or out.f[w] > out.f[best] then best = w end
      if not worst or out.f[w] < out.f[worst] then worst = w end
    end
  end
  out.best, out.worst = best, worst
  out.spread = (best and worst) and (out.f[best] - out.f[worst]) or 0
  out.flat = out.spread < K.SEASON_FLAT
  out.grade = (out.weeks >= 4 and "good") or (out.weeks >= 3 and "fair") or (out.weeks >= 2 and "low") or "none"
  if out.grade == "none" then
    out.note = string.format("No weekday pattern yet: %d full week%s of recorded scan days, it needs 2.", out.weeks, out.weeks == 1 and "" or "s")
  elseif out.flat then
    out.note = "No weekday pattern worth acting on: the best and worst weekday are under 1% apart."
  end
  return out
end

function Tools.Season()
  local rec = ns.Store and ns.Store.Realm(false)
  -- not the tools cache: that is dropped on every owned-auction update, and a recompute is only due when prices change
  local stable = table.concat({ tostring(ns.Data.ScanDay()), tostring(rec and rec.scanned or 0), ns.Data.SourceSetting() }, ":")
  if seasonCache.key == stable and seasonCache.val then return seasonCache.val end
  local ok, val = pcall(ComputeSeason)
  if not ok then
    ns.Fail("season", val)
    val = { ok = true, grade = "none", weeks = 0, dates = 0, items = 0, f = {}, n = {}, note = "No weekday pattern (it could not be computed)." }
  end
  seasonCache.key, seasonCache.val = stable, val
  return val
end
ns.On("PRICES_CHANGED", function() seasonCache.key = nil end)
ns.On("SETTINGS_CHANGED", function() seasonCache.key = nil end)

function Tools.SeasonLines(s)
  if not s.ok then return { I.NotOk(s) } end
  if s.grade == "none" then return { s.note } end
  local out = { string.format("Weekday pattern, market-wide (%d weeks, %d recorded dates, %d items; %s evidence):", s.weeks, s.dates, s.items, s.grade) }
  local parts = {}
  for w = 0, 6 do
    parts[#parts + 1] = NAMES[w] .. " " .. (s.f[w] and string.format("%+.1f%%", s.f[w] * 100) or "-")
      .. (w == s.today and "*" or "")
  end
  out[#out + 1] = "  " .. table.concat(parts, "  ") .. "   (* today, against the week's average)"
  if s.note then out[#out + 1] = "  " .. s.note end
  return out
end

I.Slash("season", function()
  I.Say(Tools.SeasonLines(Tools.Season()))
end, "season - the market-wide weekday price pattern from your recorded scan days")

-- ================================================================ smart price
local CONF = { none = "no estimate (needs scans a few hours apart)", low = "low confidence", fair = "fair confidence", good = "good confidence" }

local function Undercut(price)
  return max(1, price - max(1, floor(price * K.UNDERCUT_PCT)))
end
I.Undercut = Undercut

-- one option row, the same shape Tools.Post gives
local function OptionAt(book, key, label, price, count, vendorUnit)
  local id = book.id
  local ahead, exact = I.UnitsAtOrBelow(book, price)
  if price < book.cheapest then ahead, exact = 0, true end
  local hours, grade = I.SellHours(id, price, ahead, count)
  local dep, depExact = I.Deposit(id, count)
  local netUnit = I.Cut(price)
  local o = { key = key, label = label, price = price, ahead = ahead, aheadExact = exact, hours = hours,
              grade = grade or "none", eta = I.Eta(hours), netUnit = netUnit, netTotal = netUnit * count,
              deposit = dep, depositExact = depExact }
  o.confidence = CONF[o.grade] or CONF.none
  if vendorUnit then o.vsVendor = o.netTotal - vendorUnit * count end
  return o
end

-- the player's own cheapest active auction of the item (unit price), if any
local function OwnCheapest(id)
  local list = I.Owned and I.Owned() or nil
  local best
  for _, a in ipairs(list or {}) do
    if a.i == id and a.s ~= 1 and a.u and (not best or a.u < best) then best = a.u end
  end
  return best
end

local function pctText(x) return string.format("%+.1f%%", x * 100) end

-- Tools.SmartPrice(id, opts) -> {
--   ok, reason, reasonKey,
--   id, count (units you hold and can post), cheapest, market, anchor, anchorWhy (sentence),
--   adj (the summed adjustment actually applied, a fraction), target (anchor moved by adj, before the snap),
--   price (the suggested unit price), option (the row for it, same shape as Tools.Post's options),
--   factors = { { key = "momentum"|"trend"|"range"|"supply"|"weekday"|"snap"|"own"|"floor"|"expiry"|"craft", pct (fraction or nil),
--                 text (one sentence) } } in the order they were applied,
--   notes = { sentences about signals that were looked at and did not move the price },
--   action = "post"|"hold"|"vendor", hold = sentence when action is "hold", urgent = sentence when the price is falling,
--   qty (suggested units to post), qtyWhy, duration (index 1..3), durationHours, durationWhy,
--   confidence = "low"|"fair"|"good", confidenceWhy,
--   options = the smart row followed by Tools.Post's rows, vendor = { unit, total } | nil,
--   evidence (Tools.Post's), thinBook, baitBelow, scanAgeH, reason (one line) }
-- opts.count: units to post (default: what is in your bags, else 1).
local function Smart(id, opts)
  local post = Tools.Post(id, opts)
  if not post.ok then return post end
  local book = I.Book(id)
  id = book.id
  local count = post.count
  local c = book.cheapest
  local mk = max(book.market or c, c)
  local vendorUnit = post.vendor and post.vendor.unit or nil
  local durs = I.Durations()
  local longest = durs[#durs]
  local factors, notes = {}, {}
  local r = { ok = true, id = id, count = count, cheapest = c, market = book.market, vendor = post.vendor,
              evidence = post.evidence, thinBook = post.thinBook, baitBelow = post.baitBelow, scanAgeH = post.scanAgeH,
              factors = factors, notes = notes, action = "post" }

  -- ---------------------------------------------------------------- 1. anchor
  local sr = ns.Data.SellRate(id)
  local hasRate = sr and sr.grade ~= "none"
  -- sitting above the cheapest listing on the strength of a sell rate needs fair evidence or better: the rate
  -- counts cancels as sales, and two scan pairs ("low") are too few to bet the queue on
  local trustRate = hasRate and (I.GradeRank[sr.grade] or 0) >= 2
  local anchor, anchorWhy
  if trustRate then
    -- how many units buyers have been taking near the market in half of the longest auction
    local _, _, info = ns.Data.TimeToSell(id, mk)
    local rate = info and info.rate or 0
    local reach = rate * longest.hours * K.SMART_TARGET_SHARE
    local cap = floor(mk * K.SMART_ANCHOR_MAX)
    local pick
    for i = 1, #book.levels do
      local lv = book.levels[i]
      if lv.bucket or lv.price > cap then break end
      local before = (i > 1) and book.levels[i - 1].cum or 0
      if before + count <= reach then pick = lv else break end
    end
    if pick and pick.price > c then
      anchor = Undercut(pick.price)
      anchorWhy = string.format("Buyers have been taking about %d units per %s near the market price, so a spot just under %s is reached with time to spare.",
        floor(rate * longest.hours + 0.5), longest.label, I.Money(pick.price))
    else
      anchor = Undercut(c)
      anchorWhy = "Sales near the market price are slow for what is listed, so the spot that sells is first in line: just under the cheapest listing."
    end
  elseif c >= mk * 0.9 and not post.baitBelow then
    anchor = Undercut(c)
    anchorWhy = "The book is tight (the cheapest listing is within 10% of the market price), so the spot that sells is first in line."
  else
    anchor = mk
    anchorWhy = post.baitBelow and "The cheapest listing is far under the market price and looks like bait, so the anchor is the market price."
      or "The cheap end of the book is thin, so the anchor is the market price (the price covering the cheapest 15% of listed quantity)."
  end
  r.anchor, r.anchorWhy = anchor, anchorWhy

  -- ---------------------------------------------------------------- 2. adjustments
  local adj = 0
  local function add(key, pct, text)
    if pct and pct ~= 0 then adj = adj + pct end
    factors[#factors + 1] = { key = key, pct = pct, text = text }
  end
  local trend = ns.Data.Trend(id)
  local mom = ns.Data.Momentum(id)
  local horizonDays = 1
  do
    local h = I.SellHours(id, anchor, nil, count)
    if h then horizonDays = max(0.25, min(2, h / 24)) end
  end
  local spiking = trend and trend.word == "Spiking"
  if mom and mom.state and mom.state ~= "none" and mom.evidence and mom.evidence.recent then
    local rate = mom.evidence.recent / 100          -- per day, signed
    local weight = (mom.state == "building" or mom.state == "steady") and 1 or ((mom.state == "quiet") and 0 or 0.5)
    local drift = rate * horizonDays * K.SMART_DRIFT_SHARE * weight
    if drift > K.SMART_DRIFT_CAP then drift = K.SMART_DRIFT_CAP elseif drift < -K.SMART_DRIFT_CAP then drift = -K.SMART_DRIFT_CAP end
    if spiking and drift > K.SMART_SPIKE_CAP then drift = K.SMART_SPIKE_CAP end
    if abs(drift) >= 0.002 then
      add("momentum", drift, string.format("Momentum %s: %s (about %+.1f%% a day lately)%s", pctText(drift), ns.Data.MomentumText(mom):gsub("%.$", ""),
        mom.evidence.recent, spiking and "; a spike is only chased a little." or "."))
    else
      notes[#notes + 1] = "Momentum: " .. ns.Data.MomentumText(mom)
    end
    if rate <= -0.01 and weight == 1 then
      r.urgent = string.format("Falling about %.1f%% a day and not slowing: sell sooner rather than later.", -mom.evidence.recent)
    end
  elseif trend and trend.dir and trend.dir ~= "none" and trend.strength and trend.strength > 0 then
    local step
    if trend.strength >= 3 then
      step = (trend.dir == "up") and 0 or -2 * K.SMART_TREND_STEP
    else
      step = K.SMART_TREND_STEP * trend.strength * (trend.dir == "up" and 1 or -1)
    end
    if step ~= 0 then
      add("trend", step, string.format("Trend %s: %s (%+.0f%% against its earlier days); momentum needs a 4th recorded day.", pctText(step), trend.word, trend.pct or 0))
    else
      notes[#notes + 1] = "Trend: " .. trend.word .. ". A spike is not chased."
    end
  else
    notes[#notes + 1] = (trend and trend.word == "Flat") and "Trend: flat." or "Trend and momentum: not enough recorded days yet (3 for a trend, 4 for momentum)."
  end
  if trend and trend.pos and trend.spread and trend.spread >= 0.10 and trend.n and trend.n >= 3 then
    if trend.pos <= 0.2 and trend.dir ~= "down" then
      add("range", K.SMART_RANGE_LOW_UP, string.format("Range %s: cheap right now, in the lowest fifth of its 14-day range and not falling.", pctText(K.SMART_RANGE_LOW_UP)))
    elseif trend.pos >= 0.8 and trend.dir ~= "up" then
      add("range", -K.SMART_RANGE_HIGH_DOWN, string.format("Range %s: expensive right now, in the top fifth of its 14-day range and not rising; a little is given to sell while it lasts.", pctText(-K.SMART_RANGE_HIGH_DOWN)))
    end
  end
  if mom and mom.evidence and mom.evidence.hasQty and mom.evidence.qtyChange then
    local q = mom.evidence.qtyChange
    if q <= -K.SMART_SUPPLY_MOVE then
      add("supply", K.SMART_SUPPLY, string.format("Supply %s: listed quantity is down %.0f%% over the recent days.", pctText(K.SMART_SUPPLY), -q))
    elseif q >= K.SMART_SUPPLY_MOVE then
      add("supply", -K.SMART_SUPPLY, string.format("Supply %s: listed quantity is up %.0f%% over the recent days.", pctText(-K.SMART_SUPPLY), q))
    end
  end
  local season = Tools.Season()
  r.season = season
  local holdDay
  if season.ok and season.grade ~= "none" and not season.flat and season.today and season.f[season.today] then
    local fToday = season.f[season.today]
    local nextW = (season.today + 1) % 7
    -- the auction lives into the next scan-day when it runs 24h or longer
    if longest.hours >= 24 and season.f[nextW] and season.n[nextW] >= 2 and season.n[season.today] >= 2 then
      local gap = season.f[nextW] - fToday
      local w = gap * K.SMART_WEEKDAY_SHARE
      if w > K.SMART_WEEKDAY_CAP then w = K.SMART_WEEKDAY_CAP elseif w < -K.SMART_WEEKDAY_CAP then w = -K.SMART_WEEKDAY_CAP end
      if abs(w) >= 0.003 then
        add("weekday", w, string.format("Weekday %s: across the market %s usually runs %s against %s (%d weeks of scans, %s evidence).", pctText(w),
          NAMES[nextW], pctText(gap), NAMES[season.today], season.weeks, season.grade))
      else
        notes[#notes + 1] = string.format("Weekday: %s and %s are about level across the market.", NAMES[season.today], NAMES[nextW])
      end
    end
    for k = 1, 3 do
      local w = (season.today + k) % 7
      if season.f[w] and season.n[w] >= 2 and season.f[w] - fToday >= K.SMART_HOLD_WEEKDAY
        and (not holdDay or season.f[w] > season.f[holdDay]) then holdDay = w end
    end
  else
    notes[#notes + 1] = "Weekday: " .. (season.note or "no pattern yet.")
  end
  if adj > K.SMART_MAX_UP then adj = K.SMART_MAX_UP elseif adj < -K.SMART_MAX_DOWN then adj = -K.SMART_MAX_DOWN end
  r.adj = adj
  local target = max(1, floor(anchor * (1 + adj) + 0.5))
  r.target = target

  -- ---------------------------------------------------------------- 3. snap onto the book
  local price = target
  if target >= c then
    -- sit just under the next level above the target when it is close: same queue, more gold
    for i = 1, #book.levels do
      local lv = book.levels[i]
      if lv.bucket then break end
      if lv.price > target then
        local under = Undercut(lv.price)
        if under > target and under <= target * (1 + K.SMART_SNAP) then
          price = under
          add("snap", nil, string.format("Book: moved up to just under the next listing at %s (same place in the queue).", I.Money(lv.price)))
        end
        break
      end
    end
    -- never tie a listing: a tie waits behind everything already there at that price
    for i = 1, #book.levels do
      local lv = book.levels[i]
      if lv.bucket or lv.price > price then break end
      if lv.price == price then price = Undercut(lv.price) break end
    end
  else
    price = min(target, Undercut(c))
  end

  -- ---------------------------------------------------------------- 4. guards
  if hasRate then
    local ahead = I.UnitsAtOrBelow(book, price)
    if price < c then ahead = 0 end
    local hours = I.SellHours(id, price, ahead, count)
    if hours and hours > longest.hours then
      local stepped
      for i = #book.levels, 1, -1 do
        local lv = book.levels[i]
        if not lv.bucket and lv.price < price then
          local p2 = Undercut(lv.price)
          local a2 = (i > 1) and book.levels[i - 1].cum or 0
          local h2 = I.SellHours(id, p2, a2, count)
          if h2 and h2 <= longest.hours then stepped = p2 break end
          if i == 1 then stepped = p2 end
        end
      end
      if stepped and stepped < price then
        price = stepped
        add("expiry", nil, string.format("Expiry: stepped down so the estimate fits inside one %s auction.", longest.label))
      end
    end
  end
  local own = OwnCheapest(id)
  if own and own <= c and price < own then
    price = own
    add("own", nil, string.format("Yours: you already hold the cheapest listing at %s, so this matches it instead of undercutting yourself.", I.Money(own)))
  end
  do
    local gp, gAt = I.GuildGuard(book, price)
    if gAt then
      price = gp
      add("guild", nil, string.format("Guild: raised to %s, one copper above a guildmate's listing at %s (Decades Market Policy: don't undercut).", I.Money(gp), I.Money(gAt)))
    end
  end
  if vendorUnit then
    local floorPrice = floor(vendorUnit / K.AH_CUT) + 1
    if post.recommended == "vendor" or floorPrice > mk * K.SMART_ANCHOR_MAX then
      r.action = "vendor"
    elseif price < floorPrice then
      price = floorPrice
      add("floor", nil, string.format("Floor: raised to %s, the lowest price that still beats the vendor (%s each) after the cut.", I.Money(floorPrice), I.Money(vendorUnit)))
    end
  end
  -- craft floor, after the vendor floor. An approximated material price is not a number to rest a floor on.
  if type(Tools.CraftCost) == "function" then
    local cc = Tools.CraftCost(id)
    if type(cc) == "table" and cc.ok and cc.cost and cc.cost > 0 and not cc.approx then
      r.craftCost = cc.cost
      local breakEven = floor(cc.cost / K.AH_CUT) + 1
      if breakEven > mk * K.SMART_ANCHOR_MAX then
        local loss = cc.cost - I.Cut(price)
        r.craftLoss = loss
        r.craftNote = string.format("The market is below what the materials cost today (%s each). At %s the sale is %s short of the materials per unit; the materials may have been farmed.",
          I.Money(cc.cost), I.Money(price), I.Money(max(0, loss)))
      elseif price < breakEven then
        price = breakEven
        add("craft", nil, string.format("Craft: raised to %s so the sale covers the materials (%s each) after the cut.", I.Money(breakEven), I.Money(cc.cost)))
      end
    end
  end
  if price < 1 then price = 1 end
  r.price = price
  local opt = OptionAt(book, "smart", "Smart", price, count, vendorUnit)
  r.option = opt

  -- ---------------------------------------------------------------- hold / quantity / duration / confidence
  if r.action ~= "vendor" then
    if mom and mom.dir == "up" and (mom.state == "building" or mom.state == "steady") and mom.evidence
      and (mom.evidence.recent or 0) >= K.SMART_HOLD_RATE and not spiking then
      r.action = "hold"
      r.hold = string.format("Consider holding: the price is climbing about %.1f%% a day and not slowing (%d scan-days running).", mom.evidence.recent, mom.streak or 0)
    elseif holdDay and season.grade ~= "low" and not r.urgent then
      r.action = "hold"
      r.hold = string.format("Consider holding until %s: across the market it usually runs %s against today (%d weeks of scans).", NAMES[holdDay],
        pctText(season.f[holdDay] - season.f[season.today]), season.weeks)
    end
  end
  r.qty = count
  if hasRate then
    local _, _, info = ns.Data.TimeToSell(id, price)
    local rate = info and info.rate or 0
    local room = floor(rate * longest.hours - opt.ahead)
    if rate > 0 and room >= 1 and count > room * K.SMART_QTY_SLACK then
      r.qty = room
      r.qtyWhy = string.format("Post about %d of your %d: the market has been taking about %d per %s at this price and %d are ahead of you; the rest would likely expire and lose its deposit.",
        room, count, floor(rate * longest.hours + 0.5), longest.label, opt.ahead)
    end
  end
  local pick = longest
  if opt.hours then
    for _, d in ipairs(durs) do
      if d.hours >= opt.hours * 2 then pick = d break end
    end
    r.durationWhy = (pick.idx == longest.idx) and string.format("%s: the longest, for an estimate of %s.", pick.label, opt.eta or "?")
      or string.format("%s: twice the estimated %s, and a smaller deposit than %s.", pick.label, opt.eta or "?", longest.label)
  else
    r.durationWhy = longest.label .. ": the longest, because there is no sell-time estimate yet."
  end
  r.duration, r.durationHours = pick.idx, pick.hours
  -- the smart row's deposit is for the duration just chosen, not the longest one the other rows use
  do
    local dep, exact = I.Deposit(id, count, pick.idx)
    opt.deposit, opt.depositExact = dep, exact
  end

  local pts, why = 0, {}
  if book.auctions >= K.POST_THIN_AUCTIONS then pts = pts + 1 else why[#why + 1] = "a thin book" end
  if mom and mom.state and mom.state ~= "none" then pts = pts + 1 else why[#why + 1] = "under 4 recorded days" end
  local g = I.GradeRank[post.evidence and post.evidence.grade or "none"] or 0
  if g >= 2 then pts = pts + 2 elseif g == 1 then pts = pts + 1 else why[#why + 1] = "no sell-through evidence" end
  if book.ageH and book.ageH <= 6 then pts = pts + 1 else why[#why + 1] = "a scan over 6 hours old" end
  r.confidence = (pts >= 5 and "good") or (pts >= 3 and "fair") or "low"   -- "good" needs all four, with fair sell-through evidence
  r.confidenceWhy = (#why > 0) and ("Held back by " .. table.concat(why, ", ") .. ".") or "A deep book, enough history, sell-through evidence and a fresh scan."

  -- options: the smart row first, then the plain ones
  r.options = { opt }
  for _, o in ipairs(post.options) do r.options[#r.options + 1] = o end

  if r.action == "vendor" then
    r.reason = post.reason
  else
    local bits = {}
    for _, f in ipairs(factors) do if f.pct and f.pct ~= 0 then bits[#bits + 1] = f.key .. " " .. pctText(f.pct) end end
    r.reason = string.format("Smart %s%s: %s after the cut, %s (%s confidence).", I.Money(price),
      (#bits > 0) and (" (" .. table.concat(bits, ", ") .. ")") or "", I.Money(opt.netTotal),
      opt.eta and ("sells in " .. opt.eta) or "no sell-time estimate", r.confidence)
  end
  return r
end

function Tools.SmartPrice(id, opts)
  opts = opts or {}
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  if I.BoundOnly(id) then return I.Fail("bound") end
  return I.Cached("smart:" .. id .. ":" .. tostring(opts.count), Smart, id, opts)
end

function Tools.SmartLines(r)
  if not r.ok then return { I.NotOk(r) } end
  local out = { string.format("Smart price for %d x %s (cheapest %s, market %s)", r.count, I.Name(r.id), I.Money(r.cheapest), r.market and I.Money(r.market) or "?") }
  out[#out + 1] = "  " .. r.reason
  out[#out + 1] = "  Anchor " .. I.Money(r.anchor) .. ": " .. r.anchorWhy
  for _, f in ipairs(r.factors) do out[#out + 1] = "  " .. f.text end
  for _, n in ipairs(r.notes) do out[#out + 1] = "  (" .. n .. ")" end
  if r.hold then out[#out + 1] = "  " .. r.hold end
  if r.urgent then out[#out + 1] = "  " .. r.urgent end
  if r.craftNote then out[#out + 1] = "  " .. r.craftNote end
  if r.qtyWhy then out[#out + 1] = "  " .. r.qtyWhy end
  out[#out + 1] = "  Duration " .. r.durationWhy .. " Confidence " .. r.confidence .. ": " .. r.confidenceWhy
  return out
end

-- Tools.SmartList() -> { ok, reason, rows = { { id, count, price, netTotal, action, eta, grade, confidence } } by netTotal,
--   skipped (bag items with no scanned book), bound, value (rows' netTotal summed) }: what the Post page lists.
local function SmartList()
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  local rows, skipped, value, any = {}, {}, 0, false
  for id, count in pairs(I.Bags()) do
    any = true
    local s = Tools.SmartPrice(id, { count = count })
    if s.ok then
      local row = { id = id, count = count, price = s.price, netTotal = s.option.netTotal, action = s.action,
                    eta = s.option.eta, grade = s.option.grade, confidence = s.confidence }
      if s.action == "vendor" then row.netTotal = s.vendor.total end
      rows[#rows + 1] = row
      value = value + row.netTotal
    else
      skipped[#skipped + 1] = { id = id, count = count, action = "nobook", netTotal = 0, why = s.reasonKey }
    end
  end
  local bound = I.BoundOnlyCount()
  if not any then
    local f = I.Fail(bound > 0 and "bound" or "nobags")
    f.bound = bound
    return f
  end
  table.sort(rows, function(a, b)
    if a.netTotal ~= b.netTotal then return a.netTotal > b.netTotal end
    return a.id < b.id
  end)
  table.sort(skipped, function(a, b) return a.id < b.id end)
  local r = { ok = true, rows = rows, skipped = skipped, bound = bound, value = value }
  if #rows == 0 then r.note = "None of the items in your bags has a scanned order book." end
  return r
end

function Tools.SmartList()
  return I.Cached("smartlist", SmartList)
end

I.Slash("smart", function(rest)
  local id, tail = I.ParseItem(rest)
  if not id then ns.Print("usage: /dm smart <item link or id> [quantity]") return end
  I.Say(Tools.SmartLines(Tools.SmartPrice(id, { count = tonumber(tail) })))
end, "smart <item> [qty] - the suggested posting price for an item, with every reason")
