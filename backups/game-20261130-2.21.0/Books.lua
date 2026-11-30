-- Books.lua -- 2.13.0: the gold you made and spent, read from the Decades Bookkeeper addon (decades_bookeeper,
-- a Journalator 172 recorder whose dependency is now Decades Market instead of Auctionator).
--
-- The bookkeeper records; this file only reads. Its rows live in its own SavedVariables file
-- (decades_bookeeper.lua, Archivist stores) and are NEVER copied into DecadesMarketDB, the dump, the outbox or
-- anything Budget.lua counts: DecadesMarket.lua already met the game's per-file constant limit once.
--
-- What the bookkeeper gives us (global `decades_bookeeper`, set up at its ADDON_LOADED, which comes after ours):
--   Archiving.GetRange(fromTime, section) -> rows, newest first, from every store overlapping [fromTime, now]
--   Archiving.LoadUpTo(minTime, doneFn)   opens older stores one per frame (each open decompresses a store)
--   Archiving.IsLoadedUpTo(minTime)
--   State.Source = { realm, character, faction } of this character
-- Row shapes (Source\Monitor\*.lua there):
--   Invoices  { invoiceType "seller"|"buyer", itemName, playerName, value (whole sale), count, deposit,
--               consignment (the house's cut), time, source, itemLink (buyer invoices only: a sale's mail
--               carries money, not the item) }
--   Posting   { itemName, buyout (unit), bid, count, deposit, time, itemLink, source }
--   Failures  { failedType "expired"|"cancelled", itemName, count, time, itemLink, source }
--   Vendoring { vendorType "sell"|"purchase"|"buyback", itemName, count, unitPrice, itemLink, time, source }
--   VendorRepairs / Taxis / TrainingCosts { money, time, source }
--   Questing  { rewardMoney, requiredMoney }, LootContainers { money }, BasicMailSent { money, sendCost, cod },
--   BasicMailReceived { money, cod }, Trades { moneyIn, moneyOut }
-- Gold in and out follow Journalator_Display\Source\GetProfit.lua: a sale brings value + deposit - consignment,
-- a purchase costs value, every post costs its deposit (a sale gives the deposit back, hence the + deposit).
--
-- The rows are live tables (the current store is what the bookkeeper saves): read them, never write to them.
local ADDON, ns = ...

local Books = {}
ns.Books = Books

local floor, max = math.floor, math.max
local DAY = 86400

Books.PERIODS = {
  { key = "day", label = "Last day", secs = DAY },
  { key = "week", label = "Last 7 days", secs = 7 * DAY },
  { key = "month", label = "Last 30 days", secs = 30 * DAY },
  { key = "quarter", label = "Last 90 days", secs = 90 * DAY },
  { key = "all", label = "All time", secs = 0 },
}
Books.TIP_PERIOD = "month"    -- the tooltip line covers 30 days, all characters
Books.SORTS = { "profit", "income", "sold", "spent", "recent" }

Books.REASONS = {
  nobooks = "Decades Bookkeeper is not loaded. Install the decades_bookeeper folder next to DecadesMarket in "
    .. "Interface\\AddOns, enable it on the character screen and restart the game.",
  booksloading = "Decades Bookkeeper is still starting up.",
}

local function Period(key)
  for _, p in ipairs(Books.PERIODS) do if p.key == key then return p end end
  return Books.PERIODS[3]
end
Books.Period = Period

-- ---------------------------------------------------------------- the bookkeeper
local function BK()
  local bk = rawget(_G, "decades_bookeeper")
  if type(bk) ~= "table" or type(bk.Archiving) ~= "table" or type(bk.State) ~= "table" then return nil, "nobooks" end
  local A = bk.Archiving
  if type(A.GetRange) ~= "function" or type(A.LoadUpTo) ~= "function" or type(A.IsLoadedUpTo) ~= "function" then
    return nil, "nobooks"
  end
  if bk.State.Archive == nil or type(rawget(_G, "decades_bookeeper_ARCHIVE_TIMES")) ~= "table"
      or type(bk.State.MinTimeLoaded) ~= "number" then
    return nil, "booksloading"
  end
  return bk
end

function Books.Available()
  local bk, why = BK()
  return bk ~= nil, why
end

local function Refuse(key)
  return { ok = false, reasonKey = key, reason = Books.REASONS[key] }
end

local function num(v) return tonumber(v) or 0 end
local function units(v) local n = tonumber(v); return (n and n > 0) and n or 1 end

-- ---------------------------------------------------------------- items
-- item names the house writes on sale mail -> itemID. A sale invoice has no link; the posts and the buyer
-- invoices of the same name usually do (Journalator matches the same way, GetPostedItemLink.lua).
local nameIds = {}

local function IdFromLink(link)
  if type(link) ~= "string" then return nil end
  local id = tonumber(string.match(link, "item:(%d+)"))
  return (id and id > 0) and id or nil
end

local function IdFromName(name)
  if type(name) ~= "string" or name == "" then return nil end
  local known = nameIds[name]
  if known ~= nil then return known or nil end
  local id
  -- our own name index (the scan's items): an exact match only
  local D = ns.Data
  if D and type(D.FindItems) == "function" then
    local ok, m = pcall(D.FindItems, name, 3, true)
    if ok and type(m) == "table" and m[1] and m[1].exact and not (m[2] and m[2].exact and m[2].id ~= m[1].id) then
      id = tonumber(m[1].id)
    end
  end
  -- the client's item cache (works for items it has seen this session)
  if not id and C_Item and type(C_Item.GetItemInfoInstant) == "function" then
    local ok, iid = pcall(C_Item.GetItemInfoInstant, name)
    if ok then id = tonumber(iid) end
  end
  nameIds[name] = id or false
  return id
end

local function LearnNames(rows)
  for _, r in ipairs(rows) do
    if type(r) == "table" and type(r.itemName) == "string" and not nameIds[r.itemName] then
      local id = IdFromLink(r.itemLink)
      if id then nameIds[r.itemName] = id end
    end
  end
end

local function RowItem(r)
  local id = IdFromLink(r.itemLink) or IdFromName(r.itemName)
  local name = type(r.itemName) == "string" and r.itemName or nil
  return id, name
end

-- ---------------------------------------------------------------- who
local function NormRealm(s)
  if type(s) ~= "string" then return "" end
  return (string.gsub(string.lower(s), "[%s%-']", ""))
end

local function Me(bk)
  local src = bk and bk.State and bk.State.Source
  local char, realm
  if type(src) == "table" then char, realm = src.character, src.realm end
  if not char and type(UnitName) == "function" then char = UnitName("player") end
  if not realm and type(GetRealmName) == "function" then realm = GetRealmName() end
  return { character = char, realm = NormRealm(realm) }
end

-- Forever drops realm names in places (bookkeeper 172's changelog), so a row without a realm matches on the
-- character's name alone
local function IsMine(row, me)
  local s = row.source
  if type(s) ~= "table" or s.character ~= me.character then return false end
  local r = NormRealm(s.realm)
  return r == "" or me.realm == "" or r == me.realm
end

-- ---------------------------------------------------------------- the report
local cache = {}           -- "period:scope" -> report
local generation = 0       -- bumped by every change the bookkeeper reports

local function NewItem(id, name)
  return { id = id, name = name, sold = 0, sales = 0, income = 0, gross = 0, fees = 0, bought = 0, spent = 0,
           posted = 0, deposits = 0, expired = 0, cancelled = 0 }
end

local function Compute(bk, period, scope)
  local p = Period(period)
  local now = time()
  local from = p.secs > 0 and (now - p.secs) or 0
  local me = scope == "me" and Me(bk) or nil
  local A = bk.Archiving

  local function Range(section)
    local ok, rows = pcall(A.GetRange, from, section)
    return (ok and type(rows) == "table") and rows or {}
  end
  local function Take(row)
    if type(row) ~= "table" then return false end
    local t = tonumber(row.time)
    if not t or t < from or t > now + 60 then return false end
    return me == nil or IsMine(row, me)
  end

  local invoices, posting, failures = Range("Invoices"), Range("Posting"), Range("Failures")
  -- names first, from every row the stores hold (the week before the period included)
  LearnNames(posting); LearnNames(invoices); LearnNames(failures)

  local items, order = {}, {}
  local function Item(row)
    local id, name = RowItem(row)
    local key = id and ("i" .. id) or ("n" .. tostring(name or "?"))
    local it = items[key]
    if not it then
      it = NewItem(id, name)
      items[key] = it
      order[#order + 1] = it
    end
    if not it.name and name then it.name = name end
    return it
  end

  local ah = { income = 0, gross = 0, fees = 0, spent = 0, deposits = 0, sold = 0, bought = 0, sales = 0, buys = 0,
               posted = 0, posts = 0, expired = 0, cancelled = 0 }
  for _, r in ipairs(invoices) do
    if Take(r) then
      local it, n, value = Item(r), units(r.count), num(r.value)
      if r.invoiceType == "seller" then
        local net = value + num(r.deposit) - num(r.consignment)
        it.sold, it.sales, it.income, it.gross, it.fees = it.sold + n, it.sales + 1, it.income + net, it.gross + value, it.fees + num(r.consignment)
        ah.sold, ah.sales, ah.income, ah.gross, ah.fees = ah.sold + n, ah.sales + 1, ah.income + net, ah.gross + value, ah.fees + num(r.consignment)
        if not it.lastSold or r.time > it.lastSold then it.lastSold, it.lastSoldUnit = r.time, floor(value / n) end
      elseif r.invoiceType == "buyer" then
        it.bought, it.spent = it.bought + n, it.spent + value
        ah.bought, ah.buys, ah.spent = ah.bought + n, ah.buys + 1, ah.spent + value
        if not it.lastBought or r.time > it.lastBought then it.lastBought, it.lastBoughtUnit = r.time, floor(value / n) end
      end
    end
  end
  for _, r in ipairs(posting) do
    if Take(r) then
      local it, n, dep = Item(r), units(r.count), num(r.deposit)
      it.posted, it.deposits = it.posted + n, it.deposits + dep
      ah.posted, ah.posts, ah.deposits = ah.posted + n, ah.posts + 1, ah.deposits + dep
      if not it.lastPosted or r.time > it.lastPosted then it.lastPosted, it.lastPostedUnit = r.time, tonumber(r.buyout or r.bid) end
    end
  end
  for _, r in ipairs(failures) do
    if Take(r) then
      local it, n = Item(r), units(r.count)
      if r.failedType == "cancelled" then
        it.cancelled, ah.cancelled = it.cancelled + n, ah.cancelled + n
      else
        it.expired, ah.expired = it.expired + n, ah.expired + n
      end
    end
  end

  local byId = {}
  for _, it in ipairs(order) do
    it.profit = it.income - it.spent - it.deposits
    local tried = it.sold + it.expired + it.cancelled
    it.rate = tried > 0 and (it.sold / tried) or nil
    it.last = max(it.lastSold or 0, it.lastBought or 0, it.lastPosted or 0)
    if it.id then byId[it.id] = it end
  end

  -- gold in and out by kind
  local cats = {}
  local function Cat(key, label, inc, out) cats[#cats + 1] = { key = key, label = label, inc = inc, out = out } end
  Cat("ah", "Auction house", ah.income, ah.spent + ah.deposits)
  local function Sum(section, fn)
    local inc, out = 0, 0
    for _, r in ipairs(Range(section)) do
      if Take(r) then
        local a, b = fn(r)
        inc, out = inc + (a or 0), out + (b or 0)
      end
    end
    return inc, out
  end
  local vi, vo = Sum("Vendoring", function(r)
    local v = num(r.unitPrice) * units(r.count)
    if r.vendorType == "sell" then return v, 0 end
    return 0, v
  end)
  Cat("vendor", "Vendors", vi, vo)
  Cat("repairs", "Repairs", Sum("VendorRepairs", function(r) return 0, num(r.money) end))
  local ti, to = Sum("Taxis", function(r) return 0, num(r.money) end)
  local tri, tro = Sum("TrainingCosts", function(r) return 0, num(r.money) end)
  Cat("travel", "Flights and training", ti + tri, to + tro)
  Cat("quests", "Quests", Sum("Questing", function(r) return num(r.rewardMoney), num(r.requiredMoney) end))
  Cat("loot", "Looted gold", Sum("LootContainers", function(r) return num(r.money), 0 end))
  local si, so = Sum("BasicMailSent", function(r) return 0, num(r.money) + num(r.sendCost) end)
  local ri, ro = Sum("BasicMailReceived", function(r) return num(r.money), num(r.cod) end)
  Cat("mail", "Mail", si + ri, so + ro)
  Cat("trades", "Trades", Sum("Trades", function(r) return num(r.moneyIn), num(r.moneyOut) end))

  local inc, out = 0, 0
  for _, c in ipairs(cats) do inc, out = inc + c.inc, out + c.out end

  return { ok = true, period = p.key, periodLabel = p.label, scope = scope, from = from, to = now, generation = generation,
           ah = ah, cats = cats, inc = inc, out = out, net = inc - out, items = order, byId = byId,
           who = me and me.character or nil }
end

local SORTERS = {
  profit = function(a, b) if a.profit ~= b.profit then return a.profit > b.profit end return (a.last or 0) > (b.last or 0) end,
  income = function(a, b) if a.income ~= b.income then return a.income > b.income end return a.sold > b.sold end,
  sold = function(a, b) if a.sold ~= b.sold then return a.sold > b.sold end return a.income > b.income end,
  spent = function(a, b) if a.spent ~= b.spent then return a.spent > b.spent end return a.bought > b.bought end,
  recent = function(a, b) return (a.last or 0) > (b.last or 0) end,
}

-- Books.Report(period, scope) -> report | { ok = false, reasonKey } | { ok = true, loading = true }
--   period: a Books.PERIODS key; scope: "all" (every character on this account) or "me".
-- Older stores are opened a frame at a time first (BOOKS_READY fires when they are), so opening the page
-- never decompresses a year of records in one frame.
function Books.Report(period, scope)
  local bk, why = BK()
  if not bk then return Refuse(why) end
  local p = Period(period)
  scope = scope == "me" and "me" or "all"
  local from = p.secs > 0 and (time() - p.secs) or 0
  local lead = (type(bk.Constants) == "table" and tonumber(bk.Constants.LINK_INTERVAL)) or 0
  local okL, loaded = pcall(bk.Archiving.IsLoadedUpTo, from - lead)
  if not (okL and loaded) then
    -- one request per depth: the window repaints while the stores open, and each LoadUpTo call would queue
    -- another callback
    if not (Books.loading and Books.loadingTo and Books.loadingTo <= from) then
      Books.loading, Books.loadingTo = true, from
      local okC = pcall(bk.Archiving.LoadUpTo, from, function()
        Books.loading, Books.loadingTo = false, nil
        ns.Fire("BOOKS_READY")
      end)
      if not okC then Books.loading, Books.loadingTo = false, nil end
    end
    -- LoadUpTo calls back at once when nothing needs opening
    if Books.loading then return { ok = true, loading = true, period = p.key, periodLabel = p.label, scope = scope } end
  end
  local key = p.key .. ":" .. scope
  local r = cache[key]
  -- the window repaints often: a report is reused until the bookkeeper adds a row or the period's start moves
  -- by more than a minute
  if not r or r.generation ~= generation or math.abs(time() - r.to) > 60 then
    local ok, res = pcall(Compute, bk, p.key, scope)
    if not ok then
      ns.Fail("books", res)
      return { ok = false, reasonKey = "bookserror", reason = "The bookkeeper's records could not be read: " .. tostring(res) }
    end
    r = res
    cache[key] = r
  end
  return r
end

-- the report's item rows in an order: a new array each call, the rows themselves shared with the report
function Books.Sorted(report, sortKey)
  local out = {}
  if type(report) ~= "table" or type(report.items) ~= "table" then return out end
  for i, it in ipairs(report.items) do out[i] = it end
  table.sort(out, SORTERS[sortKey] or SORTERS.profit)
  return out
end

-- ---------------------------------------------------------------- tooltip
-- Read from a cached 30-day report only: a tooltip never opens a store.
local tipReport

function Books.TipStats(id)
  id = tonumber(id)
  if not id or type(tipReport) ~= "table" or type(tipReport.byId) ~= "table" then return nil end
  return tipReport.byId[id]
end

local function RebuildTip()
  local r = Books.Report(Books.TIP_PERIOD, "all")
  if type(r) == "table" and r.ok and not r.loading then tipReport = r end
end

local tipPending = false
local function RebuildTipSoon(delay)
  if tipPending then return end
  tipPending = true
  ns.After(delay or 2, function()
    tipPending = false
    RebuildTip()
  end)
end

-- ---------------------------------------------------------------- notifications
-- The bookkeeper calls DecadesMarketAPI.BooksChanged(newEntries) after every row it adds (AddToLogs.lua there).
local function OnChanged()
  generation = generation + 1
  ns.Fire("BOOKS_CHANGED")
  RebuildTipSoon(2)
end

ns.On("BOOKS_READY", function() RebuildTipSoon(0.5) end)
ns.RegisterEvent("PLAYER_LOGIN", function()
  -- the bookkeeper sets itself up at its ADDON_LOADED and its source at PLAYER_ENTERING_WORLD; open the
  -- tooltip's 30 days a little later, a store per frame
  ns.After(15, RebuildTip)
end)

-- The one global Decades Market publishes, for the bookkeeper (and nothing else needs it).
local api = rawget(_G, "DecadesMarketAPI")
if type(api) ~= "table" then api = {}; _G.DecadesMarketAPI = api end
api.version = ns.VERSION
api.BooksChanged = function() OnChanged() end
api.ShowBooks = function()
  if ns.UI and type(ns.UI.Show) == "function" then ns.UI.Show("books") end
end

-- ---------------------------------------------------------------- /dm books
local function Money(c)
  c = floor((tonumber(c) or 0) + 0.5)
  if c < 0 then return "-" .. ns.Util.FormatMoney(-c) end
  return ns.Util.FormatMoney(c)
end

function Books.Lines(period, scope)
  local r = Books.Report(period, scope)
  local out = {}
  if not r.ok then out[1] = r.reason or "Books are not available."; return out end
  if r.loading then out[1] = "Opening older records, a moment... (ask again in a few seconds)"; return out end
  out[#out + 1] = string.format("Books, %s%s: in %s, out %s, net %s", string.lower(r.periodLabel),
    r.who and (" (" .. r.who .. ")") or " (all characters)", Money(r.inc), Money(r.out), Money(r.net))
  for _, c in ipairs(r.cats) do
    if c.inc ~= 0 or c.out ~= 0 then
      out[#out + 1] = string.format("  %s: in %s, out %s", c.label, Money(c.inc), Money(c.out))
    end
  end
  local a = r.ah
  out[#out + 1] = string.format("  Auctions: %d sold (%s after the cut), %d bought, %d expired, %d cancelled, deposits %s",
    a.sold, Money(a.income), a.bought, a.expired, a.cancelled, Money(a.deposits))
  local top = Books.Sorted(r, "profit")
  for i = 1, math.min(5, #top) do
    local it = top[i]
    if it.profit == 0 then break end
    local label = it.id and select(2, pcall(ns.Util.ItemInfo, it.id)) or nil
    out[#out + 1] = string.format("  %d. %s  %s", i, type(label) == "string" and label or (it.name or "?"), Money(it.profit))
  end
  return out
end

ns.RegisterSlash("books", function(rest)
  rest = string.lower(rest or "")
  local word, arg = string.match(rest, "^(%S*)%s*(%S*)")
  if word == "tooltip" then
    if not (ns.db and ns.db.settings) then ns.Print("Not ready yet."); return end
    if arg == "on" or arg == "off" then
      ns.db.settings.tooltipBooks = (arg == "on")
    end
    ns.Print("Books line on item tooltips: " .. (ns.db.settings.tooltipBooks == false and "off" or "on"))
    return
  end
  if word == "" and ns.UI and type(ns.UI.Show) == "function" then
    ns.UI.Show("books")
    return
  end
  local p, scope = "month", "all"
  for w in string.gmatch(rest, "%S+") do
    for _, def in ipairs(Books.PERIODS) do if def.key == w then p = def.key end end
    if w == "me" then scope = "me" end
  end
  for _, line in ipairs(Books.Lines(p, scope)) do ns.Print(line) end
end, "the Books page; or day|week|month|quarter|all [me] in chat; tooltip on|off")
