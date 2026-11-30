-- ToolsInvest.lua -- what is rising for a reason, and what to buy and sit on.
--
-- The guild Market window has an Investments view. This is our own reading of the same job, from our scan:
-- a rise that looks like demand (steady steps, sales, listings thinning, not one seller's wall) against a
-- rise that looks set up (one leap, a wall, a spike nobody is buying). Short, medium and long are how long
-- the climb has already been going, not a raid calendar. Nothing here buys. Tools.InvestBuyLine is a basket
-- line for the Buy panel, which still runs BuyCheck and BuyStep.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local floor, min, max = math.floor, math.min, math.max

local MIN_RISE = 8          -- percent, on a day, 3 days, a week or two weeks
local MIN_PRICE = 50        -- copper
local MIN_GAIN = 10000      -- 1g after the cut and the deposit
local MIN_NET = 0.10
local SHARE = 0.25          -- of a day's sales
local CHASE = 1.03          -- never pay more than this over today's price
local CUT = 0.05
local STEP_UP, STEP_MAX, LEAP = 1.02, 1.5, 2
local DRAIN, FLOOD = 0.85, 1.5
local DAMP = 0.5
local HOLD = { short = 4, medium = 10, long = 21 }
local CAP_PCT = { short = 0.20, medium = 0.35, long = 0.50 }
local LIMIT, SETUP_MAX = 40, 10

local function pctOf(changes, i)
  local row = changes and changes[i]
  return row and tonumber(row.pct) or nil
end

local function dayPrice(d)
  if not d then return nil end
  local p = tonumber(d.mkt) or tonumber(d.low)
  if p and p > 0 then return p end
  return nil
end

local function median(list)
  if #list == 0 then return nil end
  table.sort(list)
  return list[floor((#list + 1) / 2)]
end

local function Judge(id)
  local book = I.Book(id)
  if not book or not book.market or book.market < MIN_PRICE or book.market < (book.cheapest or 0) then return nil end
  local changes = ns.Data.Changes(id)
  local d1, d3, d7, d14 = pctOf(changes, 1), pctOf(changes, 2), pctOf(changes, 3), pctOf(changes, 4)
  local rise = max(d1 or -1000, d3 or -1000, d7 or -1000, d14 or -1000)
  if rise < MIN_RISE then return nil end
  local hist = ns.Data.History(id, 8)
  local ups, leap, jumped = 0, false, false
  local from = max(2, #hist - 4)
  for i = from, #hist do
    local prev, cur = dayPrice(hist[i - 1]), dayPrice(hist[i])
    if prev and cur then
      local r = cur / prev
      if r >= STEP_UP then ups = ups + 1 end
      if r >= LEAP then leap = true end
      if r > STEP_MAX then jumped = true end
    end
  end
  local today = dayPrice(hist[#hist])
  local prevDay = dayPrice(hist[#hist - 1])
  if today and prevDay and book.market / prevDay >= LEAP then leap = true end
  if today and prevDay and book.market / prevDay > STEP_MAX then jumped = true end
  local sr = ns.Data.SellRate(id)
  local perDay = 0
  if sr and sr.buckets then
    local rate = 0
    for _, b in ipairs(sr.buckets) do if b.rate then rate = rate + b.rate end end
    perDay = rate * 24
  end
  local earlier = {}
  for i = 1, #hist - 1 do if tonumber(hist[i].qty) then earlier[#earlier + 1] = hist[i].qty end end
  local med = median(earlier)
  local draining = med and book.units <= med * DRAIN
  local flooding = med and book.units >= med * FLOOD
  local seller = Tools.SellersFor and Tools.SellersFor(id, K.SELLER_FRESH_H * 3600)
  local wall = seller and seller.topShareMin and seller.topShareMin >= K.SELLER_CONCENTRATED
  local signs, support = {}, 0
  local function sign(key, state, text)
    signs[#signs + 1] = { key = key, state = state, text = text }
    if state == "ok" then support = support + 1 end
  end
  if leap then sign("steps", "bad", "One step doubled the price.")
  elseif ups >= 3 then sign("steps", "ok", string.format("%d of the last steps were up, and none was a leap.", ups))
  elseif ups >= 1 then sign("steps", "mid", "The price is up, but not in several steps.")
  else sign("steps", "unknown", "Not enough day-to-day steps to see the shape.") end
  if d7 and d3 and d7 >= MIN_RISE and d3 >= 0 then sign("held", "ok", "The rise is still there over 3 days and over the week.")
  elseif d1 and d1 >= 20 and not (d7 and d7 >= MIN_RISE) then sign("held", "bad", "It jumped today and the week does not back it.")
  else sign("held", "mid", "The rise is real on one window and quiet on the others.") end
  if sr and (sr.grade == "fair" or sr.grade == "good") then sign("sales", "ok", string.format("Sell-through is %s.", sr.grade))
  elseif sr and sr.grade == "low" then sign("sales", "mid", "Only weak sell-through.")
  else sign("sales", "unknown", "No measured sales yet.") end
  if draining then sign("supply", "ok", "Listings are thinning while the price rises.")
  elseif flooding then sign("supply", "bad", "Listings are piling up into the rise.")
  else sign("supply", "mid", "Listed quantity is about where it was.") end
  if wall then sign("seller", "bad", "One seller holds enough of the book to have set the price.")
  elseif seller then sign("seller", "ok", "No one seller holds the book.")
  else sign("seller", "unknown", "Sellers have not been looked up. Nothing was searched for this.") end
  local verdict
  if leap or (jumped and flooding) then verdict = "pump"
  elseif wall then verdict = "wall"
  elseif jumped and support < 2 then verdict = "jump"
  elseif support >= 2 and not leap and not wall then verdict = "organic"
  else verdict = "unproven" end
  local timeline
  if verdict == "pump" or verdict == "wall" or verdict == "jump" then timeline = "none"
  elseif ups >= 4 and (d14 or 0) >= MIN_RISE then timeline = "long"
  elseif ups >= 3 or ((d7 or 0) >= MIN_RISE and (d3 or 0) >= 0) then timeline = "medium"
  else timeline = "short" end
  local hold = HOLD[timeline] or HOLD.short
  local capPct = CAP_PCT[timeline] or CAP_PCT.short
  local rate = 0
  if #hist >= 2 then
    local a, b = hist[max(1, #hist - 3)], hist[#hist]
    local pa, pb = dayPrice(a), dayPrice(b)
    local span = (b.day or 0) - (a.day or 0)
    if pa and pb and span > 0 then rate = (pb / pa - 1) / span end
  end
  local projected = max(0, rate * hold * DAMP)
  if projected < 0.05 then projected = max(0, (rise / 100) * DAMP) end
  projected = min(capPct, projected)
  local target = floor(book.market * (1 + projected))
  if target <= book.market then target = book.market + 1 end
  local cap = min(floor(book.market * CHASE), floor(target * (1 - CUT) / (1 + MIN_NET)))
  if cap < 1 then cap = 1 end
  local want = max(0, floor(perDay * SHARE + 0.5))
  if want < 1 then want = 1 end
  local qty, cost, under = 0, 0, 0
  for _, lv in ipairs(book.levels) do
    if lv.bucket or lv.price > cap then break end
    under = under + lv.qty
    local take = min(lv.qty, want - qty)
    if take > 0 then qty, cost = qty + take, cost + take * lv.price end
  end
  local deposit = 0
  if qty > 0 and I.Deposit then deposit = I.Deposit(id, qty) or 0 end
  local gain = floor(qty * target * (1 - CUT)) - cost - deposit
  local worth = qty > 0 and gain >= MIN_GAIN and cost > 0 and gain >= cost * MIN_NET
  local watch = qty == 0 and under == 0 and verdict == "organic"
  -- A pump, a wall or a jump is never a buy, even when the copper math would clear the floor.
  if verdict == "pump" or verdict == "wall" or verdict == "jump" then
    worth, watch, qty = false, false, 0
  end
  local conf
  if verdict ~= "organic" then conf = "guess"
  elseif support >= 4 then conf = "high"
  elseif support >= 3 then conf = "medium"
  else conf = "low" end
  local why = {}
  for _, s in ipairs(signs) do if s.state == "ok" or s.state == "bad" then why[#why + 1] = s.text end end
  if #why == 0 then why[1] = "The price is up, and that is all the scan can say." end
  return {
    id = id, price = book.market, cheapest = book.cheapest, rise = rise,
    day = d1, week = d7, timeline = timeline, verdict = verdict, conf = conf, support = support,
    cap = cap, qty = qty, cost = cost, gain = gain, target = target, perDay = perDay,
    worth = worth, watch = watch, signs = signs, why = why, ups = ups,
  }
end

local CONF_RANK = { high = 3, medium = 2, low = 1, guess = 0 }
local SOON = { short = 1, medium = 2, long = 3, none = 9 }

local function sortRows(rows, key)
  local function conf(r) return CONF_RANK[r.conf] or 0 end
  table.sort(rows, function(a, b)
    if key == "sure" then
      if conf(a) ~= conf(b) then return conf(a) > conf(b) end
    elseif key == "soon" then
      if SOON[a.timeline] ~= SOON[b.timeline] then return SOON[a.timeline] < SOON[b.timeline] end
    end
    if a.gain ~= b.gain then return a.gain > b.gain end
    return a.id < b.id
  end)
end

-- Tools.Invest(opts) -> { ok, rows, setups, counts, examined, note }
-- opts: timeline ("all"|"short"|"medium"|"long"), budget (copper per idea), sort ("gain"|"sure"|"soon"),
--       showUnproven (default false). setups are rises to leave alone.
function Tools.Invest(opts)
  opts = type(opts) == "table" and opts or {}
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  if si.ageH and si.ageH > K.SNIPE_MAX_SCAN_AGE_H then
    return I.Fail("stale", string.format("(last scan %.0f hours ago)", si.ageH))
  end
  local timeline = opts.timeline or "all"
  if timeline ~= "short" and timeline ~= "medium" and timeline ~= "long" then timeline = "all" end
  local sortKey = (opts.sort == "sure" or opts.sort == "soon") and opts.sort or "gain"
  local budget = tonumber(opts.budget)
  local showUnproven = opts.showUnproven and true or false
  local cacheKey = string.format("invest:%s:%s:%s:%s", timeline, tostring(budget), sortKey, tostring(showUnproven))
  return I.Cached(cacheKey, function()
    local tbl = ns.Data.PriceTable()
    if not tbl then return I.Fail("noscan") end
    local calls, setups, examined = {}, {}, 0
    local counts = { short = 0, medium = 0, long = 0 }
    for key, e in pairs(tbl) do
      local id = tonumber(key)
      local price = id and type(e) == "table" and (tonumber(e.mk) or tonumber(e.m))
      if id and price and price >= MIN_PRICE and type(e.ld) == "table" then
        examined = examined + 1
        local call = Judge(id)
        if call then
          if call.timeline == "short" or call.timeline == "medium" or call.timeline == "long" then
            counts[call.timeline] = counts[call.timeline] + 1
          end
          local keepTimeline = timeline == "all" or call.timeline == timeline
          local affordable = (budget == nil) or (call.cost or 0) <= budget or call.watch
          if call.verdict == "pump" or call.verdict == "wall" or call.verdict == "jump" then
            if #setups < SETUP_MAX then setups[#setups + 1] = call end
          elseif keepTimeline and affordable and (call.worth or call.watch) and (call.verdict == "organic" or (showUnproven and call.verdict == "unproven")) then
            calls[#calls + 1] = call
          end
        end
      end
    end
    sortRows(calls, sortKey)
    sortRows(setups, "gain")
    while #calls > LIMIT do table.remove(calls) end
    local res = { ok = true, rows = calls, setups = setups, counts = counts, examined = examined,
      timeline = timeline, sort = sortKey }
    if #calls == 0 and #setups == 0 then
      res.note = "Nothing is up enough to sit on. A rise needs about 8% and more than one sign that buyers want it."
    end
    return res
  end)
end

-- Tools.InvestBuyLine(call) -> { id, qty, max } for the Buy panel, or nil when the call is a watch or not a buy.
function Tools.InvestBuyLine(call)
  if type(call) ~= "table" or call.verdict ~= "organic" or not call.worth or not call.qty or call.qty < 1 or not call.cap then return nil end
  local id = ns.Util.ItemID(call.id)
  if not id then return nil end
  return { id = id, qty = floor(call.qty), max = floor(call.cap) }
end

function Tools.InvestLines(r, n)
  if not r or not r.ok then return { I.NotOk(r or I.Fail("noscan")) } end
  if #r.rows == 0 and #r.setups == 0 then return { r.note } end
  local out = { string.format("Invest: %d to buy, %d to leave alone (%d examined)", #r.rows, #r.setups, r.examined) }
  for i = 1, min(n or 8, #r.rows) do
    local x = r.rows[i]
    local buy = x.watch and "watch for a dip" or string.format("buy %d at or under %s", x.qty, I.Money(x.cap))
    out[#out + 1] = string.format("  %s  %s  %s -> %s, gain %s (%s)", I.Name(x.id), x.timeline, buy, I.Money(x.target), I.Money(x.gain), x.conf)
  end
  for i = 1, min(3, #r.setups) do
    local x = r.setups[i]
    out[#out + 1] = string.format("  leave %s (%s)", I.Name(x.id), x.verdict)
  end
  return out
end

I.Slash("invest", function()
  I.Say(Tools.InvestLines(Tools.Invest()))
end, "invest - what is rising for a reason, and what to sit on")
