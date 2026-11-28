-- ToolsPortfolio.lua -- value of bags and active auctions over time, plus realised results from the ledger.
--
-- The addon's existing snapshots (ns.db.snapshots[realm], written by Dump.lua) hold the market median, an
-- item count and the bag value. They do not hold active-auction value, gold or anything about sales, so this
-- file keeps its own series beside them, additively: ns.db.tools.portfolio[realm] = array (oldest first, capped) of
--   { t, bag (best exit per item, after the cut), bagAh (all on the auction house, after the cut), vendor (all to vendors),
--     auc (active auctions at your asking prices, after the cut), aucMkt (the same units at today's market price, after the cut),
--     nAuc, sold (sold, not yet collected, after the cut), gold, total = gold + bag + auc + sold }
-- One point per PORTFOLIO_GAP at most, taken whenever the addon refreshes (a scan, a dump) with a price store present.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local function Series()
  local st = I.State()
  if not st then return nil end
  return I.Sub(st.portfolio, I.Realm())
end

-- A point computed from the live data. nil + reasonKey when there is nothing to value.
local function Compute()
  if not I.ScanInfo().items then return nil, "noscan" end
  local bagsOk, bags = pcall(ns.Data.Bags)
  if not bagsOk or type(bags) ~= "table" then bags = { bestTotal = 0, ahTotal = 0, vendorTotal = 0 } end
  local auc, aucMkt, sold, n = 0, 0, 0, 0
  local list = I.Owned()
  for _, a in ipairs(list or {}) do
    if a.u then
      if a.s == 1 then
        sold = sold + I.Cut(a.u) * a.q
      else
        n = n + 1
        auc = auc + I.Cut(a.u) * a.q
        local book = I.Book(a.i)
        aucMkt = aucMkt + I.Cut(book and book.market or a.u) * a.q
      end
    end
  end
  local gold = I.Money_Available() or 0
  local pt = { t = time(), bag = bags.bestTotal or 0, bagAh = bags.ahTotal or 0, vendor = bags.vendorTotal or 0, auc = auc,
               aucMkt = aucMkt, nAuc = n, sold = sold, gold = gold }
  pt.total = gold + pt.bag + auc + sold
  return pt
end

-- Tools.PortfolioRecord(force) -> point | nil ; appends a point to the saved series (once per PORTFOLIO_GAP unless force)
function Tools.PortfolioRecord(force)
  local s = Series()
  if not s then return nil end
  local last = s[#s]
  if not force and last and time() - (last.t or 0) < K.PORTFOLIO_GAP then return nil end
  local pt = Compute()
  if not pt then return nil end
  s[#s + 1] = pt
  while #s > K.PORTFOLIO_CAP do table.remove(s, 1) end
  Tools.Invalidate()
  I.Changed("portfolio")
  return pt
end

I.hooks[#I.hooks + 1] = function(_, source)
  if source == "owned" then return end   -- prices may not be refreshed yet
  Tools.PortfolioRecord(false)
end

local function Realised(now)
  local L = ns.db and ns.db.ledger and ns.db.ledger[I.Realm()]
  local posts = L and L.posts or {}
  local function bucket(since)
    local b = { posted = 0, postedUnits = 0, postedValue = 0, sold = 0, soldUnits = 0, soldNet = 0, gone = 0, goneUnits = 0, active = 0, activeUnits = 0 }
    for _, p in ipairs(posts) do
      if not since or (p.time or 0) >= since then
        local q, v = p.quantity or 1, (p.price or 0) * (p.quantity or 1)
        b.posted, b.postedUnits, b.postedValue = b.posted + 1, b.postedUnits + q, b.postedValue + v
        if p.state == "sold" then b.sold, b.soldUnits, b.soldNet = b.sold + 1, b.soldUnits + q, b.soldNet + I.Cut(p.price or 0) * q
        elseif p.state == "gone" then b.gone, b.goneUnits = b.gone + 1, b.goneUnits + q
        else b.active, b.activeUnits = b.active + 1, b.activeUnits + q end
      end
    end
    local resolved = b.soldUnits + b.goneUnits
    b.sellRate = resolved > 0 and b.soldUnits / resolved or nil   -- "gone" mixes expired and cancelled
    return b
  end
  return { all = bucket(nil), d7 = bucket(now - 7 * 86400), d30 = bucket(now - 30 * 86400) }
end

-- Tools.Portfolio() -> {
--   ok, reason, reasonKey,
--   now = point (see the top of this file) computed from the live data,
--   series = saved points, oldest first,
--   change = { d1 = {delta, pct, since}, d7 = {...} } | nil, changeReason (text, "Needs two scan-days." when there is no older point),
--   realised = { all, d7, d30 } each { posted, postedUnits, postedValue, sold, soldUnits, soldNet (after the cut), gone, goneUnits,
--              active, activeUnits, sellRate (sold units / (sold + gone units), nil if none resolved) },
--   note }
-- "gone" auctions are expired or cancelled (the ledger cannot tell which). The ledger only holds auctions seen after it started.
local function Portfolio()
  local pt, why = Compute()
  if not pt then return I.Fail(why) end
  local s = Series() or {}
  local r = { ok = true, now = pt, series = s, rows = s, realised = Realised(pt.t) }
  local function since(age)
    local best
    for _, p in ipairs(s) do if pt.t - p.t >= age * 0.8 then best = p end end   -- latest point at least ~age old
    if best and best.total and best.total ~= 0 then
      return { delta = pt.total - best.total, pct = (pt.total - best.total) / best.total, since = best.t }
    end
  end
  r.change = { d1 = since(86400), d7 = since(7 * 86400) }
  if not r.change.d1 and not r.change.d7 then
    r.change = nil
    r.changeReason = Tools.REASONS.twodays
  end
  return r
end

function Tools.Portfolio()
  return I.Cached("portfolio", Portfolio)
end

function Tools.PortfolioLines(r)
  if not r.ok then return { I.NotOk(r) } end
  local p, re = r.now, r.realised
  local out = {
    string.format("Portfolio: %s total = gold %s + bags %s + auctions %s%s", I.Money(p.total), I.Money(p.gold), I.Money(p.bag), I.Money(p.auc),
      p.sold > 0 and (" + sold " .. I.Money(p.sold)) or ""),
    string.format("  bags if all posted %s, if all vendored %s; %d active auctions worth %s at market", I.Money(p.bagAh), I.Money(p.vendor), p.nAuc, I.Money(p.aucMkt)),
  }
  if r.change then
    for _, k in ipairs({ "d1", "d7" }) do
      local c = r.change[k]
      if c then out[#out + 1] = string.format("  %s: %s%s (%+.1f%%)", k == "d1" and "vs a day ago" or "vs a week ago", c.delta >= 0 and "+" or "-", I.Money(math.abs(c.delta)), c.pct * 100) end
    end
  else
    out[#out + 1] = "  " .. r.changeReason
  end
  out[#out + 1] = string.format("  ledger (30d): posted %d (%d units), sold %d (%d units, %s after the cut), gone %d, sell rate %s",
    re.d30.posted, re.d30.postedUnits, re.d30.sold, re.d30.soldUnits, I.Money(re.d30.soldNet), re.d30.gone, re.d30.sellRate and string.format("%.0f%%", re.d30.sellRate * 100) or "n/a")
  return out
end

I.Slash("portfolio", function(rest)
  if rest == "record" then Tools.PortfolioRecord(true) end
  I.Say(Tools.PortfolioLines(Tools.Portfolio()))
end, "portfolio - value of bags and auctions over time, realised results")
