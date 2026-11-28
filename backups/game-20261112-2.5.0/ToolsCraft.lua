-- ToolsCraft.lua -- craft profit, written entirely against a RECIPE PROVIDER interface.
--
-- Recipe provider interface (ns.Tools.RegisterRecipeProvider(name, provider, priority)):
--   provider.Recipes() -> array of recipe ids (any stable integer id; spell ids in practice)
--   provider.Get(recipeId) -> nil, or a table:
--       { out = itemID,                      -- the crafted item (required)
--         outQty = n,                        -- units made per craft (default 1)
--         reagents = { { id = itemID, qty = n }, ... },   -- required (a recipe with no reagents is ignored)
--         profession = skillLineID | nil,    -- e.g. 171 = Alchemy
--         professionName = "Alchemy" | nil,
--         reqSkill = n | nil,                -- skill needed to learn/craft, if the source knows it
--         known = true | false | nil,        -- does THIS character know it? nil = cannot be told
--         name = text | nil }
--   provider.Version -> optional string shown in Tools.RecipeSources()
-- Lower `priority` wins (default 50). For a recipe offered by several providers the first
-- (lowest priority number) supplies the data; `known` is taken from the first provider that
-- can say. Providers are called inside pcall; a provider that errors is skipped for that call.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local providers = {}      -- { name, p, priority }
local merged, mergedEpoch

function Tools.RegisterRecipeProvider(name, provider, priority)
  if type(name) ~= "string" or type(provider) ~= "table" or type(provider.Recipes) ~= "function" or type(provider.Get) ~= "function" then
    return false
  end
  for i = #providers, 1, -1 do if providers[i].name == name then table.remove(providers, i) end end
  providers[#providers + 1] = { name = name, p = provider, priority = tonumber(priority) or 50 }
  table.sort(providers, function(a, b)
    if a.priority ~= b.priority then return a.priority < b.priority end
    return a.name < b.name
  end)
  merged = nil
  Tools.Invalidate()
  return true
end

function Tools.UnregisterRecipeProvider(name)
  for i = #providers, 1, -1 do if providers[i].name == name then table.remove(providers, i) end end
  merged = nil
  Tools.Invalidate()
end

-- -------------------------------------------------------------- provider 1: Decades' own catalog, if exposed
-- DecadesGuildOps keeps ProfCatalog private to its namespace (its only global is the small
-- DecadesGuildOps table with a version field), so today this provider is inactive. If its
-- maintainers expose the catalog as DecadesGuildOps.ProfCatalog (same shape as
-- Data/ProfCatalogForever.lua) it switches on by itself; otherwise they register a provider.
local DecadesProvider = { Version = "decades-global" }
local function DecadesCat()
  local g = rawget(_G, "DecadesGuildOps")
  local c = type(g) == "table" and g.ProfCatalog or nil
  if type(c) == "table" and type(c.recipes) == "table" then return c end
end
local function IsKnownSpell(spell)
  local known
  pcall(function()
    if type(IsPlayerSpell) == "function" then known = IsPlayerSpell(spell) and true or false end
  end)
  return known
end
function DecadesProvider.Recipes()
  local c = DecadesCat()
  local out = {}
  if c then for id in pairs(c.recipes) do out[#out + 1] = id end end
  return out
end
function DecadesProvider.Get(id)
  local c = DecadesCat()
  local r = c and c.recipes[id]
  if type(r) ~= "table" or not r[4] or r[4] == 0 or type(r[13]) ~= "table" then return nil end
  local reagents = {}
  for i = 1, #r[13] - 1, 2 do reagents[#reagents + 1] = { id = r[13][i], qty = r[13][i + 1] } end
  local prof = c.professions and c.professions[r[1]]
  return { out = r[4], outQty = r[5] or 1, reagents = reagents, profession = r[1], professionName = type(prof) == "table" and prof.en or nil,
           reqSkill = r[7], known = IsKnownSpell(id) }
end
Tools.RegisterRecipeProvider("decades", DecadesProvider, 10)

-- -------------------------------------------------------------- provider 2: our generated table (Recipes.lua)
local CatalogProvider = {}
function CatalogProvider.Recipes()
  local c = ns.RecipeCatalog
  local out = {}
  if c and c.recipes then for id in pairs(c.recipes) do out[#out + 1] = id end end
  return out
end
function CatalogProvider.Get(id)
  local c = ns.RecipeCatalog
  local r = c and c.recipes and c.recipes[id]
  if not r then return nil end
  local rg, reagents = r[7], {}
  for i = 1, #rg - 1, 2 do reagents[#reagents + 1] = { id = rg[i], qty = rg[i + 1] } end
  return { out = r[2], outQty = r[3], reagents = reagents, profession = r[1], professionName = c.professions and c.professions[r[1]],
           reqSkill = r[4], known = IsKnownSpell(id) }
end
setmetatable(CatalogProvider, { __index = function(_, k) if k == "Version" then return ns.RecipeCatalog and ns.RecipeCatalog.build end end })
Tools.RegisterRecipeProvider("catalog", CatalogProvider, 20)

-- -------------------------------------------------------------- provider 3: recipes seen in the trade-skill window
-- Reads C_TradeSkillUI.GetAllRecipeIDs / GetRecipeInfo / GetRecipeSchematic while a profession
-- window is open (the same calls DecadesGuildOps and Auctionator make on this client). Saved in
-- ns.db.tools.recipes so it works with the window closed afterwards. It covers recipes newer
-- than the generated table and corrects reagents that changed.
local ObservedProvider = { Version = "trade-skill window" }
function ObservedProvider.Recipes()
  local st = I.State()
  local out = {}
  if st then for id in pairs(st.recipes) do out[#out + 1] = id end end
  return out
end
function ObservedProvider.Get(id)
  local st = I.State()
  local r = st and st.recipes[id]
  if not r then return nil end
  local reagents = {}
  for i = 1, #r.r - 1, 2 do reagents[#reagents + 1] = { id = r.r[i], qty = r.r[i + 1] } end
  return { out = r.o, outQty = r.q or 1, reagents = reagents, profession = r.p, known = r.k }
end
Tools.RegisterRecipeProvider("observed", ObservedProvider, 30)

local obsPending = false
-- Tools.ObserveTradeSkill() -> number of recipes stored (0 when the window/API is not there)
function Tools.ObserveTradeSkill()
  local T = rawget(_G, "C_TradeSkillUI")
  local st = I.State()
  if not (st and type(T) == "table" and T.GetAllRecipeIDs and T.GetRecipeSchematic) then return 0 end
  local ok, ids = pcall(T.GetAllRecipeIDs)
  if not ok or type(ids) ~= "table" then return 0 end
  local n, total = 0, 0
  for _ in pairs(st.recipes) do total = total + 1 end
  for i = 1, math.min(#ids, 400) do
    local rid = ids[i]
    local okS, s = pcall(T.GetRecipeSchematic, rid, false)
    if okS and type(s) == "table" and tonumber(s.outputItemID) and tonumber(s.outputItemID) > 0 and type(s.reagentSlotSchematics) == "table" then
      local rg = {}
      for _, slot in ipairs(s.reagentSlotSchematics) do
        -- Enum.CraftingReagentType.Basic = 1; optional and finishing reagents are choices, not costs
        local reagent = type(slot) == "table" and slot.reagentType == 1 and type(slot.reagents) == "table" and slot.reagents[1]
        local itemId, need = type(reagent) == "table" and reagent.itemID, type(slot) == "table" and slot.quantityRequired
        if tonumber(itemId) and tonumber(need) and need > 0 then rg[#rg + 1] = tonumber(itemId); rg[#rg + 1] = need end
      end
      if #rg >= 2 and (st.recipes[rid] or total < K.OBSERVED_RECIPES_MAX) then
        local known
        if T.GetRecipeInfo then
          local okI, info = pcall(T.GetRecipeInfo, rid)
          if okI and type(info) == "table" and info.learned ~= nil then known = info.learned and true or false end
        end
        if not st.recipes[rid] then total = total + 1 end
        st.recipes[rid] = { o = tonumber(s.outputItemID), q = math.max(1, tonumber(s.quantityMin) or 1), r = rg, k = known, t = time() }
        n = n + 1
      end
    end
  end
  if n > 0 then merged = nil; Tools.Invalidate(); I.Changed("recipes") end
  return n
end
local function ScheduleObserve()
  if obsPending then return end
  obsPending = true
  ns.After(2, function()
    obsPending = false
    local ok, err = pcall(Tools.ObserveTradeSkill)
    if not ok then ns.Fail("observe recipes", err) end
  end)
end
ns.RegisterEvent("TRADE_SKILL_SHOW", ScheduleObserve)
ns.RegisterEvent("TRADE_SKILL_LIST_UPDATE", ScheduleObserve)

-- -------------------------------------------------------------- merged recipe set
local function Merged()
  if merged and mergedEpoch == I.Epoch() then return merged end
  local m, n = {}, 0
  for _, pr in ipairs(providers) do
    local ok, ids = pcall(pr.p.Recipes)
    if ok and type(ids) == "table" then
      for _, rid in ipairs(ids) do
        local okG, d = pcall(pr.p.Get, rid)
        if okG and type(d) == "table" and tonumber(d.out) and tonumber(d.out) > 0 and type(d.reagents) == "table" and #d.reagents > 0 then
          local cur = m[rid]
          if not cur then
            m[rid] = { id = rid, out = d.out, outQty = math.max(1, tonumber(d.outQty) or 1), reagents = d.reagents,
                       profession = d.profession, professionName = d.professionName, reqSkill = d.reqSkill, known = d.known,
                       name = d.name, source = pr.name }
            n = n + 1
          else
            if cur.known == nil then cur.known = d.known end
            cur.profession = cur.profession or d.profession
            cur.professionName = cur.professionName or d.professionName
          end
        end
      end
    end
  end
  merged, mergedEpoch = m, I.Epoch()
  m.__count = n
  return m
end

-- Tools.RecipeSources() -> array of { name, priority, version, recipes (count it offers) } plus total
function Tools.RecipeSources()
  local out = {}
  for _, pr in ipairs(providers) do
    local ok, ids = pcall(pr.p.Recipes)
    out[#out + 1] = { name = pr.name, priority = pr.priority, version = pr.p.Version, recipes = ok and type(ids) == "table" and #ids or 0 }
  end
  return out
end

-- Tools.Recipe(recipeId) -> merged recipe table or nil;  Tools.RecipesFor(itemID) -> array (recipes that make it)
function Tools.Recipe(id)
  local m = Merged()
  local r = m[id]
  return r
end
function Tools.RecipesFor(itemID)
  local out = {}
  for id, r in pairs(Merged()) do
    if id ~= "__count" and r.out == itemID then out[#out + 1] = r end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

-- Tools.RecipesUsing(itemID) -> array of merged recipes that consume the item as a material
function Tools.RecipesUsing(itemID)
  local out = {}
  for id, r in pairs(Merged()) do
    if id ~= "__count" then
      for _, rg in ipairs(r.reagents) do
        if rg.id == itemID then out[#out + 1] = r break end
      end
    end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

-- -------------------------------------------------------------- pricing one recipe
-- Reagent unit cost: the cheaper of buying `qty` from the scanned book (cheapest first; beyond the
-- exact levels the market price is used, marked approx) and the merchant price.
local function ReagentCost(id, qty)
  local book = I.Book(id)
  local ah, approx
  if book then
    local units, cost = I.Buyable(book, math.huge, qty)
    if units >= qty then ah = cost
    else
      local unit = book.market or book.cheapest
      ah = cost + (qty - units) * unit
      approx = true
    end
  end
  local vendor = ns.Data.VendorBuy(id)
  local vcost = vendor and vendor * qty or nil
  if ah and (not vcost or ah <= vcost) then return ah, "ah", approx end
  if vcost then return vcost, "vendor" end
  if not ah then
    -- no own book: fall back on a plain price from another source
    local p = ns.Data.Price(id)
    if p then return p * qty, "price", true end
  end
  return nil
end

-- Tools.CraftOne(recipeIdOrTable) -> row (see Tools.Craft) or { ok=false, reason }
local function CraftRow(r)
  local row = { id = r.id, out = r.out, outQty = r.outQty, profession = r.profession, professionName = r.professionName,
                known = r.known, reqSkill = r.reqSkill, source = r.source, reagents = {}, flags = {} }
  local cost, missing = 0, {}
  for _, rg in ipairs(r.reagents) do
    local c, src, approx = ReagentCost(rg.id, rg.qty)
    row.reagents[#row.reagents + 1] = { id = rg.id, qty = rg.qty, cost = c, unit = c and c / rg.qty or nil, source = src, approx = approx }
    if c then cost = cost + c else missing[#missing + 1] = rg.id end
    if approx then row.flags.approx = true end
  end
  row.cost, row.missing = cost, missing
  local book = I.Book(r.out)
  local sale
  if book then
    sale = book.market or book.cheapest
    row.saleBasis = "market"
    row.saleAuctions = book.auctions
    if book.auctions < K.CRAFT_MIN_AUCTIONS then row.flags.thin = true end
    row.scanAgeH = book.ageH
  else
    sale = ns.Data.Price(r.out)
    row.saleBasis = sale and "price" or nil
    row.flags.noBook = true
  end
  row.salePrice = sale
  row.complete = (#missing == 0) and sale ~= nil
  if row.complete then
    row.gross = sale * r.outQty
    row.net = I.Cut(sale) * r.outQty
    row.profit = row.net - cost
    row.roi = cost > 0 and row.profit / cost or nil
    local vs = ns.Data.VendorSell(r.out)
    if vs and vs * r.outQty > row.net then row.flags.vendorBetter = true end
    row.profitableNow = (not row.flags.thin) and (not row.flags.noBook) and (not row.flags.approx)
      and row.profit >= K.CRAFT_MIN_PROFIT and (row.roi or 0) >= K.CRAFT_MIN_ROI
      and (row.scanAgeH == nil or row.scanAgeH <= 24) or false
  else
    row.profitableNow = false
  end
  return row
end

-- Tools.Craft(opts) -> {
--   ok, reason, reasonKey,
--   rows = { { id (recipe), out, outQty, profession, professionName, known (nil = cannot tell), reqSkill, source (provider),
--              reagents = { { id, qty, cost (total), unit, source = "ah"|"vendor"|"price", approx } },
--              cost, salePrice (market price of the product), saleBasis ("market"|"price"), saleAuctions,
--              gross, net (after the cut, times outQty), profit, roi, complete, missing (item ids without a price),
--              flags = { thin, noBook, approx, vendorBetter }, profitableNow } } profitable-now first, then profit,
--   total, incomplete (recipes with an unpriced reagent or product, not listed), providers = RecipeSources(), note }
-- opts: profession (skill line id or name), known (true = only recipes this character knows), onlyProfitable,
--       includeIncomplete, limit, minProfit.
local function Craft(opts)
  opts = opts or {}
  local si = I.ScanInfo()
  if not si.items then return I.Fail("noscan") end
  local m = Merged()
  if (m.__count or 0) == 0 then return I.Fail("norecipes") end
  local want = opts.profession
  local wantId, wantName
  if type(want) == "number" then wantId = want elseif type(want) == "string" then wantName = string.lower(want) end
  local rows, incomplete = {}, 0
  for id, r in pairs(m) do
    if id ~= "__count" then
      local okProf = true
      if wantId then okProf = (r.profession == wantId)
      elseif wantName then okProf = r.professionName and string.lower(r.professionName) == wantName or false end
      if opts.known and r.known ~= true then okProf = false end
      if okProf then
        local row = CraftRow(r)
        if row.complete or opts.includeIncomplete then rows[#rows + 1] = row else incomplete = incomplete + 1 end
      end
    end
  end
  local minProfit = opts.minProfit
  local filtered = {}
  for _, row in ipairs(rows) do
    if (not opts.onlyProfitable or row.profitableNow) and (not minProfit or (row.profit or -1) >= minProfit) then
      filtered[#filtered + 1] = row
    end
  end
  table.sort(filtered, function(a, b)
    if a.profitableNow ~= b.profitableNow then return a.profitableNow end
    local pa, pb = a.profit or -math.huge, b.profit or -math.huge
    if pa ~= pb then return pa > pb end
    return a.id < b.id
  end)
  local total = #filtered
  local limit = opts.limit or K.CRAFT_LIST_MAX
  while #filtered > limit do filtered[#filtered] = nil end
  local nNow = 0
  for _, row in ipairs(filtered) do if row.profitableNow then nNow = nNow + 1 end end
  local res = { ok = true, rows = filtered, total = total, incomplete = incomplete, profitableNow = nNow, providers = Tools.RecipeSources() }
  if total == 0 then res.note = string.format("No recipe has prices for all its materials and its product (%d skipped for missing prices).", incomplete) end
  return res
end

function Tools.Craft(opts)
  opts = opts or {}
  local key = string.format("craft:%s:%s:%s:%s:%s:%s", tostring(opts.profession), tostring(opts.known), tostring(opts.onlyProfitable),
    tostring(opts.includeIncomplete), tostring(opts.limit), tostring(opts.minProfit))
  return I.Cached(key, Craft, opts)
end

-- Tools.CraftCost(itemID) -> { ok, id, cost (copper per unit of the cheapest known recipe that makes it,
--   nil when no recipe has a price for every material), approx (a material price was estimated), recipe }
-- The same maths as CraftRow. A missing recipe is not a refusal: cost is nil and the caller skips the floor.
local function CraftCost(id)
  local best
  for _, recipe in ipairs(Tools.RecipesFor(id)) do
    local row = CraftRow(recipe)
    local made = tonumber(row.outQty) or 0
    if #row.missing == 0 and made > 0 and row.cost and row.cost > 0 then
      local per = row.cost / made
      if not best or per < best.per then
        best = { per = per, approx = row.flags.approx and true or false, recipe = row.id }
      end
    end
  end
  if not best then return { ok = true, id = id, cost = nil, approx = false, recipe = nil } end
  return { ok = true, id = id, cost = best.per, approx = best.approx, recipe = best.recipe }
end

function Tools.CraftCost(itemID)
  itemID = ns.Util.ItemID(itemID)
  if not itemID then return I.Fail("noitem") end
  return I.Cached("craftcost:" .. itemID, CraftCost, itemID)
end

-- Tools.CraftOne(recipeIdOrTable) -> one Craft row, or { ok=false, reason, reasonKey }
function Tools.CraftOne(recipeIdOrTable)
  if not I.ScanInfo().items then return I.Fail("noscan") end
  local r = recipeIdOrTable
  if type(r) ~= "table" then r = Tools.Recipe(recipeIdOrTable) end
  if type(r) ~= "table" or not r.reagents then return I.Fail("norecipes") end
  return CraftRow(r)
end

function Tools.CraftLines(r, n)
  if not r.ok then return { I.NotOk(r) } end
  if #r.rows == 0 then return { r.note } end
  local out = { string.format("Craft profit: %d recipes priced, %d profitable now (%d skipped for missing prices)", r.total, r.profitableNow, r.incomplete) }
  for i = 1, math.min(n or 8, #r.rows) do
    local x = r.rows[i]
    out[#out + 1] = string.format("  %s%s x%d: materials %s -> sells %s net %s, profit %s (%+.0f%%)%s%s", x.profitableNow and "* " or "  ", I.Name(x.out), x.outQty, I.Money(x.cost),
      I.Money(x.salePrice), I.Money(x.net), I.Money(x.profit), (x.roi or 0) * 100, x.known == true and "  [known]" or "", x.flags.thin and "  [thin book]" or "")
  end
  return out
end

I.Slash("craft", function(rest)
  local opts = { limit = 8 }
  local word = string.lower(rest:match("^(%S+)") or "")
  if word == "known" then opts.known = true
  elseif word ~= "" and not tonumber(word) then opts.profession = word end
  I.Say(Tools.CraftLines(Tools.Craft(opts), 8))
end, "craft [known|profession] - crafts whose materials cost less than the product sells for")
