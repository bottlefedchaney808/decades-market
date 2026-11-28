-- ToolsFlips.lua -- vendor-to-auction flips, worked out in game from your own scan.
--
-- Tools.VendorFlips(opts) -> {
--   ok, reason, reasonKey,
--   rows = { { id, buy (what the merchant charges, per unit), sell (the price you would post at: 1% under the cheapest
--              listing, or the plain price when there is no scanned book), market, net (sell after the 5% cut),
--              profit (net - buy, per unit), roi (profit / buy), units (listed by others), auctions,
--              perDay (units the market takes per day near this price, nil without sell-through evidence), grade,
--              dayProfit (profit * perDay, nil without evidence), thin, noBook } },
--   known (vendor prices known), priced (of those, how many have an auction price), total (rows before the cap),
--   excluded = { margin, outlier }, scanAgeH, note }
-- opts.sort = "day" (default: rows with sell-through evidence first by profit per day weighted by how good that
--   evidence is, the rest by return),
--   "roi" or "profit"; opts.minRoi, opts.limit.
-- The vendor side is Data.VendorBuy: what a merchant CHARGES, recorded whenever a merchant window opens (unlimited
-- stock and a plain gold price only), with Auctionator's vendor cache as the fallback. The list can only hold items
-- whose vendor you have visited; `known` says how many that is. Reads the last scan only; sends nothing.
--
-- (The older "Flips" view under Movers > Pipeline shows the same idea from the desktop tools' board; this one needs
-- no board and follows your latest scan.)
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local function VendorIds()
  local ids, n = {}, 0
  local function take(t)
    if type(t) ~= "table" then return end
    for k in pairs(t) do
      local id = tonumber(k)
      if id and id > 0 and id == math.floor(id) and not ids[id] then ids[id] = true; n = n + 1 end
    end
  end
  take(ns.db and ns.db.vendor)
  take(ns.Data.AuctionatorVendorCache())
  return ids, n
end

local function Flips(opts)
  opts = opts or {}
  local si = I.ScanInfo()
  if not ns.Data.PriceTable() then return I.Fail("noscan") end
  local ids, known = VendorIds()
  if known == 0 then return I.Fail("novendor") end
  local minRoi = opts.minRoi or K.FLIP_MIN_ROI
  local rows, priced = {}, 0
  local excluded = { margin = 0, outlier = 0 }
  for id in pairs(ids) do
    local buy = ns.Data.VendorBuy(id)
    if buy then
      local book = I.Book(id)
      local sell, market, units, auctions, noBook
      if book then
        sell, market, units, auctions = I.Undercut(book.cheapest), book.market, book.units, book.auctions
      else
        local p = ns.Data.Price(id)
        if p then sell, market, units, auctions, noBook = p, nil, nil, nil, true end
      end
      if sell then
        priced = priced + 1
        local net = I.Cut(sell)
        local profit = net - buy
        local roi = profit / buy
        if profit < K.FLIP_MIN_UNIT_PROFIT or roi < minRoi then
          excluded.margin = excluded.margin + 1
        elseif sell > buy * K.FLIP_MAX_MULT and (auctions or 0) < K.FLIP_THIN_AUCTIONS then
          excluded.outlier = excluded.outlier + 1
        else
          local row = { id = id, buy = buy, sell = sell, market = market, net = net, profit = profit, roi = roi,
                        units = units, auctions = auctions, noBook = noBook or nil,
                        thin = (not noBook and (auctions or 0) < K.FLIP_THIN_AUCTIONS) or nil, grade = "none" }
          if book then
            local _, grade, info = ns.Data.TimeToSell(id, sell)
            row.grade = grade or "none"
            if info and info.rate and info.rate > 0 and row.grade ~= "none" then
              row.perDay = info.rate * 24
              row.dayProfit = profit * row.perDay
              -- ranking only: weak evidence counts for less (the same weights the reset finder uses)
              row.rank = row.dayProfit * (K.RESET_RANK_WEIGHT[row.grade] or 0.15)
            end
          end
          rows[#rows + 1] = row
        end
      end
    end
  end
  local sort = opts.sort or "day"
  table.sort(rows, function(a, b)
    if sort == "profit" then
      if a.profit ~= b.profit then return a.profit > b.profit end
    elseif sort == "roi" then
      if a.roi ~= b.roi then return a.roi > b.roi end
    else
      local da, db = a.rank, b.rank
      if (da ~= nil) ~= (db ~= nil) then return da ~= nil end
      if da and da ~= db then return da > db end
      if a.roi ~= b.roi then return a.roi > b.roi end
    end
    return a.id < b.id
  end)
  local total = #rows
  local limit = opts.limit or K.FLIP_LIST_MAX
  while #rows > limit do rows[#rows] = nil end
  local r = { ok = true, rows = rows, known = known, priced = priced, total = total, excluded = excluded,
              scanAgeH = si.ageH, sort = sort }
  if total == 0 then
    r.note = string.format("None of the %d vendor price%s the addon knows leaves %d%% after the cut right now (%d of them are on the auction house). Visit more vendors: their prices are recorded when the merchant window opens.",
      known, known == 1 and "" or "s", math.floor(minRoi * 100 + 0.5), priced)
  end
  return r
end

function Tools.VendorFlips(opts)
  opts = opts or {}
  local key = string.format("flips:%s:%s:%s", tostring(opts.sort), tostring(opts.minRoi), tostring(opts.limit))
  return I.Cached(key, Flips, opts)
end

function Tools.VendorFlipLines(r, n)
  if not r.ok then return { I.NotOk(r) } end
  if #r.rows == 0 then return { r.note } end
  local out = { string.format("Vendor flips: %d of %d known vendor prices pay (scan %s old)", r.total, r.known,
    r.scanAgeH and string.format("%.1fh", r.scanAgeH) or "?") }
  for i = 1, math.min(n or 8, #r.rows) do
    local x = r.rows[i]
    out[#out + 1] = string.format("  %s  vendor %s -> post %s, profit %s each (%+.0f%%)%s%s", I.Name(x.id), I.Money(x.buy), I.Money(x.sell),
      I.Money(x.profit), x.roi * 100,
      x.perDay and string.format("  ~%.0f a day sell (%s)", x.perDay, x.grade) or "  no sell-rate evidence",
      x.thin and "  [thin book]" or (x.noBook and "  [no book]" or ""))
  end
  return out
end

I.Slash("flips", function()
  I.Say(Tools.VendorFlipLines(Tools.VendorFlips()))
end, "flips - vendor items that sell for more on the auction house")
