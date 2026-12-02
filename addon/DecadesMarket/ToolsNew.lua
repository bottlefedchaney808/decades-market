-- ToolsNew.lua -- the Enchanting page (2.23.0). Gear listed cheaper than what a disenchant yields.
--
-- The yield is the disenchant bands already installed with Decades GuildOps (DecadesGuildOps_Sources).
-- This file reads that data addon when it is present. It does not copy Enchantrix and it does not add a dependency.
-- Without those tables the page says so. Buy, post and cancel do not read this.
--
-- Tools.New(opts) -> {
--   ok, reason, reasonKey,
--   rows = { { id, buy (the current listing), into (expected sale of the materials after the 5% cut),
--              gain (into - buy), roi (gain / buy), ilvl, dust (the likeliest material), inferred } },
--   total (rows before the cap), scanAgeH, note }
-- opts.sort = "gain" (default), "roi" or "level".
--
-- A row qualifies when all of these hold:
--   * armor or a weapon people would reset (Data.ResetScope "gear": not a pick, a skinning knife, or another tool)
--   * uncommon, rare or epic, and not on the list of items that never disenchant
--   * a band matches its quality, item level, and whether it disenchants as a weapon
--     (a weapon, a shield, or a held off-hand)
--   * every material in that band has a current listing
--   * the gear's listing is strictly below the expected proceeds: each material's expected count times its
--     listing, summed, then the house's 5%
--
-- ns.Disenchant.Lines(id) -> up to two tooltip rows, { { left, right } }, or nil.
--   "Disenchants into" and the expected proceeds, with the likeliest material.
--   "Under that" only when the listing is cheaper. "about" when the band is inferred.

local ADDON, ns = ...

local DE = {}
ns.Disenchant = DE

local KINDS = { a = "armor", w = "weapon" }
local bands, rawTables, decoded, never = {}, {}, {}, {}
local ready = false

local function split(s, sep)
	local out = {}
	if type(s) ~= "string" or s == "" then return out end
	local from = 1
	while true do
		local a, b = s:find(sep, from, true)
		if not a then
			out[#out + 1] = s:sub(from)
			return out
		end
		out[#out + 1] = s:sub(from, a - 1)
		from = b + 1
	end
end

local function whole(field)
	if type(field) ~= "string" or not field:match("^%d+$") then return nil end
	return tonumber(field)
end

local function flag(field)
	if field == "0" then return false end
	if field == "1" then return true end
	return nil
end

local function milli(field)
	local n = whole(field)
	return n and n / 1000 or nil
end

local function decodeBands(s)
	local out = {}
	for _, part in ipairs(split(s, "|")) do
		local f = split(part, ",")
		local quality, kind, lo, hi = whole(f[1]), KINDS[f[2] or ""], whole(f[3]), whole(f[4])
		local tbl, inferred = whole(f[5]), flag(f[6])
		if quality and kind and lo and hi and tbl and inferred ~= nil then
			out[#out + 1] = { quality = quality, kind = kind, min = lo, max = hi, table = tbl, inferred = inferred }
		end
	end
	return out
end

local function decodeIds(s)
	local out = {}
	for _, part in ipairs(split(s, ",")) do
		local id = whole(part)
		if id then out[id] = true end
	end
	return out
end

local function decodeOutcomes(s)
	if type(s) ~= "string" or s == "" then return nil end
	local out = {}
	for _, part in ipairs(split(s, "|")) do
		local f = split(part, ",")
		local item, chance, per = whole(f[1]), milli(f[2]), milli(f[3])
		local lo, hi, approx = whole(f[4]), whole(f[5]), flag(f[6])
		if not (item and chance and per and lo and hi and approx ~= nil) then return nil end
		out[#out + 1] = { item = item, chance = chance, per = per, countMin = lo, countMax = hi, approx = approx }
	end
	return out
end

local function findBand(quality, itemLevel, isWeapon)
	local kind = isWeapon and "weapon" or "armor"
	for _, b in ipairs(bands) do
		if b.quality == quality and b.kind == kind and itemLevel >= b.min and itemLevel <= b.max then
			return b
		end
	end
	return nil
end

local function outcomesOf(tbl)
	local hit = decoded[tbl]
	if hit ~= nil then return hit or nil end
	local text = rawTables[tbl] or rawTables[tostring(tbl)]
	local rows = decodeOutcomes(text)
	decoded[tbl] = rows or false
	return rows
end

-- DE.Take(de) -> true when bands were read. de is the sources addon's disenchant table
-- ({ bands, tables, none }). Tests hand a small one in. A real load leaves the global alone.
function DE.Take(de)
	ready, bands, rawTables, decoded, never = false, {}, {}, {}, {}
	if type(de) ~= "table" then return false end
	bands = decodeBands(de.bands)
	rawTables = type(de.tables) == "table" and de.tables or {}
	never = decodeIds(de.none)
	ready = #bands > 0
	if ready and ns.Tools and ns.Tools.Invalidate then ns.Tools.Invalidate() end
	return ready
end

function DE.Ready()
	return ready
end

local function pullSources()
	local g = rawget(_G, "DecadesGuildOpsSources")
	if type(g) ~= "table" or type(g.disenchant) ~= "table" then
		local addons = rawget(_G, "C_AddOns")
		if type(addons) == "table" and type(addons.LoadAddOn) == "function" then
			pcall(addons.LoadAddOn, "DecadesGuildOps_Sources")
			g = rawget(_G, "DecadesGuildOpsSources")
		end
	end
	if type(g) == "table" and type(g.disenchant) == "table" then return g.disenchant end
	return nil
end

function DE.Ensure()
	if ready then return true end
	local de = pullSources()
	if de then return DE.Take(de) end
	return false
end

local function listing(id)
	local p = ns.Data and ns.Data.Price and ns.Data.Price(id)
	if type(p) == "number" and p > 0 then return p end
	return nil
end

local function asWeapon(face)
	if face.classID == 2 then return true end
	if face.classID == 4 and face.sub == 6 then return true end
	if face.equip == "INVTYPE_HOLDABLE" then return true end
	return false
end

-- DE.Of(id) -> { outcomes, inferred, ilvl, quality } or nil. Nil when it is not gear, it never
-- disenchants, the client has not said its level, or no band matches.
function DE.Of(id)
	if not ready then return nil end
	id = tonumber(id)
	if not id or never[id] then return nil end
	local face = ns.Data and ns.Data.ItemFace and ns.Data.ItemFace(id, true)
	if type(face) ~= "table" or not (ns.Data.ResetScope and ns.Data.ResetScope(face.classID, face.sub, id) == "gear") then
		return nil
	end
	local quality, ilvl = tonumber(face.quality), tonumber(face.ilvl)
	if not quality or quality < 2 or quality > 4 or not ilvl then return nil end
	local band = findBand(quality, ilvl, asWeapon(face))
	if not band then return nil end
	local outcomes = outcomesOf(band.table)
	if not outcomes then return nil end
	return { outcomes = outcomes, inferred = band.inferred, ilvl = ilvl, quality = quality }
end

function DE.Expected(outcomes)
	if type(outcomes) ~= "table" or #outcomes == 0 then return nil end
	local each = 0
	for _, o in ipairs(outcomes) do
		local price = listing(o.item)
		if not price or type(o.per) ~= "number" then return nil end
		each = each + o.per * price
	end
	return each
end

local function likeliest(outcomes)
	local best
	for _, o in ipairs(outcomes) do
		if not best or o.per > best.per or (o.per == best.per and (o.chance or 0) > (best.chance or 0)) then
			best = o
		end
	end
	return best
end

local function proceeds(raw)
	local cut = ns.Tools and ns.Tools.I and ns.Tools.I.Cut
	if cut then return cut(raw) end
	return math.floor((tonumber(raw) or 0) * 0.95)
end

function DE.Lines(id)
	if not DE.Ensure() then return nil end
	local info = DE.Of(id)
	if not info then return nil end
	local raw = DE.Expected(info.outcomes)
	if not raw then return nil end
	local into = proceeds(raw)
	if not into or into < 1 then return nil end
	local best = likeliest(info.outcomes)
	local name = best and ns.Util and ns.Util.ItemLabel and ns.Util.ItemLabel(best.item) or nil
	local money = ns.Util and ns.Util.FormatMoney
	if type(money) ~= "function" then return nil end
	local right = money(into)
	if type(name) == "string" and name ~= "" then
		right = right .. " |cff9d9d9d(" .. name .. ")|r"
	end
	local lines = { { info.inferred and "Disenchants into about" or "Disenchants into", right } }
	local buy = listing(id)
	if buy and buy < into then
		lines[2] = { "Under that", money(into - buy) }
	end
	return lines
end

local Tools = ns.Tools
local I = Tools.I
local K = Tools.K

local CAP = 200

local function New(sort)
	if not DE.Ensure() then return I.Fail("nosources") end
	local si = I.ScanInfo()
	if not si.items then return I.Fail("noscan") end
	if si.ageH and si.ageH > K.SNIPE_MAX_SCAN_AGE_H then
		return I.Fail("stale", string.format("(last scan %.0f hours ago)", si.ageH))
	end
	local tbl = ns.Data.PriceTable()
	if not tbl then return I.Fail("noscan") end
	local rows = {}
	for key in pairs(tbl) do
		local id = tonumber(key)
		local face = id and ns.Data.ItemFace(id)
		if id and face and (face.classID == 2 or face.classID == 4) and ns.Data.ResetScope(face.classID, face.sub, id) == "gear" then
			local info = DE.Of(id)
			local buy = info and listing(id)
			local raw = info and DE.Expected(info.outcomes)
			local into = raw and proceeds(raw)
			if buy and into and into > buy then
				local best = likeliest(info.outcomes)
				rows[#rows + 1] = {
					id = id, buy = buy, into = into, gain = into - buy, roi = (into - buy) / buy,
					ilvl = info.ilvl, dust = best and best.item or nil, inferred = info.inferred and true or false,
				}
			end
		end
	end
	local function tie(a, b) return a.id < b.id end
	if sort == "roi" then
		table.sort(rows, function(a, b)
			if a.roi ~= b.roi then return a.roi > b.roi end
			return tie(a, b)
		end)
	elseif sort == "level" then
		table.sort(rows, function(a, b)
			if a.ilvl ~= b.ilvl then return a.ilvl > b.ilvl end
			return tie(a, b)
		end)
	else
		table.sort(rows, function(a, b)
			if a.gain ~= b.gain then return a.gain > b.gain end
			return tie(a, b)
		end)
	end
	local total = #rows
	if total > CAP then
		local cut = {}
		for i = 1, CAP do cut[i] = rows[i] end
		rows = cut
	end
	local note
	if total == 0 then
		note = "No green, blue or epic armor or weapon is listed under what it disenchants into."
	end
	return { ok = true, rows = rows, total = total, scanAgeH = si.ageH, note = note }
end

function Tools.New(opts)
	opts = opts or {}
	local sort = opts.sort
	if sort ~= "roi" and sort ~= "level" then sort = "gain" end
	return I.Cached("new:" .. sort, New, sort)
end

-- Snapshot the tables at load when the data addon is already in memory, before anything clears the global.
DE.Ensure()
