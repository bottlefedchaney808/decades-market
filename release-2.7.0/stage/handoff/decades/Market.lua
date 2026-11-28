local ADDON, ns = ... -- luacheck: ignore ADDON

-- Market tools inside Decades. Each tool is its own view of the analysis board.
-- The page reads only _G.DecadesMarketBoard (never DecadesMarketDump).
--
-- Looks: a banner (state badge, median, index return, two-tone breadth bar, freshness, index
-- sparkline), rows with an item icon, a quality-coloured name, a sparkline and a magnitude bar,
-- section dividers where a list changes meaning, and an item card (icon, stat tiles, call banner).
-- Everything is drawn from solid-colour textures and Theme colours; item icons come from the item
-- API with the Theme's neutral question mark until they load. The board's optional `s` series
-- (recent copper prices, oldest first) feeds the sparklines; without it they are simply omitted.
local UI, Widgets, Theme = ns.UI, ns.Widgets, ns.Theme

local Market = {}
ns.Market = Market
Market.tool = "movers"

local TOOLS = {
	{ key = "movers", text = "Movers" },
	{ key = "flips", text = "Flips" },
	{ key = "crafts", text = "Crafts" },
	{ key = "breaks", text = "Breaks" },
	{ key = "squeeze", text = "Squeeze" },
}

local floor, max, min = math.floor, math.max, math.min

-- Layout, in pixels. Row columns from the right: value text, magnitude bar, sparkline.
local ROW_H = 26
local ICON = 20
local RIGHT_W = 112
local VIZ_W, VIZ_H = 84, 10
local SPARK_COLS, SPARK_W, SPARK_H = 12, 47, 16
local PIPS, PIP_W, PIP_GAP = 5, 12, 3
local STALE_WARN = 6 * 3600 -- the age at which freshness turns amber
local STALE_BAD = 24 * 3600 -- ... and red

local function board()
	return _G.DecadesMarketBoard
end

-- Percentages. A mover's ret_pct is a TRUE percentage change (100*(last/prev - 1), never below -100)
-- when board.ret_kind == "pct". A board without that key is older and carried 100*ln(last/prev)
-- under the same name; movePct converts it, so both read as real percentages. The index's ret_pct
-- was always a true percentage and is not converted.
local function movePct(r)
	local v = type(r) == "table" and tonumber(r.ret_pct) or nil
	if not v then return nil end
	local b = board()
	if type(b) == "table" and b.ret_kind == "pct" then return v end
	return (math.exp(v / 100) - 1) * 100
end

-- Display: a real percentage below +1000%, a multiple above ("x300"), never a six-digit percent.
local function fmtPct(v)
	v = tonumber(v)
	if not v then return "" end
	if v >= 999.5 then
		local ratio = 1 + v / 100
		if ratio >= 10000 then return ">x9999" end
		return string.format("x%.0f", ratio)
	end
	if v == 0 then return "0.0%" end
	return string.format("%+.1f%%", v)
end

-- The magnitude bar is on the log scale (a doubling and a halving are the same length) and its
-- scale is capped: one +30,000% item must not flatten every other bar. +1000% (x11) and -91% fill it.
local BAR_CAP = math.log(11)
local function logMag(v)
	local ratio = 1 + (tonumber(v) or 0) / 100
	if ratio < 0.0001 then ratio = 0.0001 end
	return math.abs(math.log(ratio))
end

-- The "It is running" / "It is falling" calls: +150% (x2.5) and -60% (x0.4), symmetric on the log
-- scale (they replace +/-100 on the old log-return figure, about +172% / -63%).
local RUN_PCT, FALL_PCT = 150, -60

local function gold(copper)
	copper = tonumber(copper) or 0
	local g = floor(copper / 10000)
	local s = floor((copper % 10000) / 100)
	if g > 0 then return string.format("%dg %ds", g, s) end
	if s > 0 then return string.format("%ds", s) end
	return string.format("%dc", floor(copper % 100))
end

local function itemName(id)
	id = tonumber(id)
	if not id then return "?" end
	local search = ns.ItemSearch
	if search and search.NameOf then
		local name = search:NameOf(id)
		if type(name) == "string" and name ~= "" then return name end
	end
	if search and search.ItemName then
		local name = search:ItemName(id)
		if type(name) == "string" and name ~= "" then return name end
		if search.EntryName then search:EntryName(id) end
	end
	if C_Item and C_Item.GetItemInfo then
		local ok, name = pcall(C_Item.GetItemInfo, id)
		if ok and type(name) == "string" and name ~= "" then return name end
	end
	if C_Item and C_Item.RequestLoadItemDataByID then
		pcall(C_Item.RequestLoadItemDataByID, id)
	end
	return "item " .. tostring(id)
end

local function tone(v)
	v = tonumber(v) or 0
	if v > 0 then return "success" end
	if v < 0 then return "danger" end
	return "accentText"
end

---------------------------------------------------------------------------
-- Small drawing helpers (all guarded: a missing Theme function never errors)
---------------------------------------------------------------------------

local function paint(tex, colour, alpha)
	if Theme and Theme.Color then
		tex:SetColorTexture(Theme:Color(colour, alpha))
	else
		tex:SetColorTexture(0.5, 0.5, 0.5, alpha or 1)
	end
end

local function textColour(fs, colour)
	if Theme and Theme.Color and colour then fs:SetTextColor(Theme:Color(colour)) end
end

local function clamp01(x)
	x = tonumber(x)
	if not x or x ~= x then return 0 end
	if x < 0 then return 0 end
	if x > 1 then return 1 end
	return x
end

-- A width in pixels for a fraction of `total`; a non-zero fraction is at least 1px.
local function px(frac, total)
	frac = clamp01(frac)
	if frac <= 0 then return 0 end
	return max(1, floor(total * frac + 0.5))
end

local function itemIcon(id)
	id = tonumber(id)
	local icon
	if id then
		if ns.Compat and ns.Compat.ItemIcon then
			local ok, v = pcall(ns.Compat.ItemIcon, id)
			if ok then icon = v end
		elseif C_Item and C_Item.GetItemIconByID then
			local ok, v = pcall(C_Item.GetItemIconByID, id)
			if ok then icon = v end
		end
	end
	if icon == nil or icon == false then
		icon = (Theme and Theme.itemTextures and Theme.itemTextures.unknown) or "Interface\\Icons\\INV_Misc_QuestionMark"
	end
	return icon
end

local function itemQuality(id)
	id = tonumber(id)
	if not id then return nil end
	if ns.Compat and ns.Compat.ItemQuality then
		local ok, q = pcall(ns.Compat.ItemQuality, id)
		if ok and type(q) == "number" then return q end
	end
	return nil
end

-- r, g, b of an item's quality, or nil when the client does not know it yet.
local function qualityRGB(id)
	local q = itemQuality(id)
	if q and Theme and Theme.ItemQualityColor then
		local ok, r, g, b = pcall(Theme.ItemQualityColor, Theme, q)
		if ok and r then return r, g, b end
	end
	return nil
end

-- A row's `s`: a list of at least two numbers, else nil (older boards have none).
local function series(r)
	local s = type(r) == "table" and r.s or nil
	if type(s) ~= "table" or #s < 2 then return nil end
	for i = 1, #s do
		if type(s[i]) ~= "number" then return nil end
	end
	return s
end

local function trendColour(s)
	if s[#s] > s[1] then return "voteYes" end
	if s[#s] < s[1] then return "voteNo" end
	return "textMuted"
end

-- A sparkline: `cols` thin columns scaled between the series' low and high, built once.
local function newSpark(parent, cols, w, h)
	local f = CreateFrame("Frame", nil, parent)
	f:SetSize(w, h)
	local gap = 1
	local bw = max(1, floor((w - gap * (cols - 1)) / cols))
	f.bars, f.h = {}, h
	for i = 1, cols do
		local t = f:CreateTexture(nil, "ARTWORK")
		t:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", (i - 1) * (bw + gap), 0)
		t:SetSize(bw, 1)
		t:Hide()
		f.bars[i] = t
	end
	f:Hide()
	return f
end

-- Draws series `s` on a sparkline, or hides it entirely when s is nil. Always a full reset.
local function setSpark(f, s)
	for i = 1, #f.bars do f.bars[i]:Hide() end
	if not s then
		f:Hide()
		return
	end
	local n = min(#s, #f.bars)
	local first = #s - n + 1
	local lo, hi = s[first], s[first]
	for i = first, #s do
		if s[i] < lo then lo = s[i] end
		if s[i] > hi then hi = s[i] end
	end
	local range = hi - lo
	local colour = trendColour(s)
	for i = 1, n do
		local frac = range > 0 and (s[first + i - 1] - lo) / range or 0.5
		local bar = f.bars[i]
		bar:SetHeight(max(2, floor(f.h * (0.15 + 0.85 * frac) + 0.5)))
		paint(bar, colour, i == n and 1 or 0.7)
		bar:Show()
	end
	f:Show()
end

-- "12m ago" from an age in seconds.
local function ageText(secs)
	secs = tonumber(secs)
	if not secs then return "age unknown" end
	if secs < 0 then secs = 0 end
	if secs < 60 then return "just now" end
	if secs < 3600 then return string.format("%dm ago", floor(secs / 60)) end
	if secs < 86400 then return string.format("%dh ago", floor(secs / 3600)) end
	return string.format("%dd ago", floor(secs / 86400))
end

local function ageColour(secs)
	secs = tonumber(secs)
	if not secs then return "textMuted" end
	if secs >= STALE_BAD then return "danger" end
	if secs >= STALE_WARN then return "amber" end
	if secs < 3600 then return "success" end
	return "textMuted"
end

local function nowSeconds()
	if GetServerTime then return GetServerTime() end
	return time()
end

local function stateColour(state)
	if state == "BULL" then return "voteYes" end
	if state == "BEAR" then return "voteNo" end
	if state == "CHOP" then return "calTentative" end
	return "line"
end

---------------------------------------------------------------------------
-- Row data
---------------------------------------------------------------------------

-- A list row. `viz` says which magnitude bar to draw, `s` is the sparkline series.
local function row(text, right, colour, rank, id, viz, s)
	return { text = text, right = right, colour = colour, rank = rank, id = tonumber(id), viz = viz, s = s }
end

local function header(text, count)
	return { kind = "header", text = text, right = count and tostring(count) or "", colour = "accentText" }
end

local function absMax(lists, key)
	local m = 0
	for _, list in ipairs(lists) do
		for _, r in ipairs(list or {}) do
			local v = math.abs(tonumber(r[key]) or 0)
			if v > m then m = v end
		end
	end
	return m
end

local function rangeOf(s)
	local lo, hi = s[1], s[1]
	for i = 2, #s do
		if s[i] < lo then lo = s[i] end
		if s[i] > hi then hi = s[i] end
	end
	return lo, hi
end

-- How tight a squeeze is, 0..1: the price band's shrink when the board has it, else how flat the
-- recent series is; nil when neither is known (no meter is drawn).
local function tightness(r)
	local f, l = tonumber(r.band_first), tonumber(r.band_last)
	if f and l then
		local top = max(f, l)
		if top <= 0 then return 1 end
		return clamp01(1 - l / top)
	end
	local s = series(r)
	if s then
		local lo, hi = rangeOf(s)
		if hi > 0 then return clamp01(1 - (hi - lo) / hi) end
	end
	return nil
end

-- How much stock is left of a drain, 0..1: last/first when the board has both, else stock against
-- the list's largest stock; nil when unknown (no pips are drawn).
local function remaining(r, maxStock)
	local f, l = tonumber(r.qty_first), tonumber(r.qty_last)
	if f and l and f > 0 then return clamp01(l / f) end
	local st = tonumber(r.stock)
	if st and maxStock > 0 then return clamp01(st / maxStock) end
	return nil
end

local function squeezeText(r)
	if r.box_pct then return string.format("%.0f%%", r.box_pct) end
	if tonumber(r.band_first) and tonumber(r.band_last) then
		return string.format("%.1f → %.1f", r.band_first, r.band_last)
	end
	return "tight"
end

local function drainText(r)
	if r.stock then return "stock " .. r.stock end
	if tonumber(r.qty_first) and tonumber(r.qty_last) then
		return string.format("%d → %d", floor(r.qty_first), floor(r.qty_last))
	end
	return "draining"
end

local function toolRows(key)
	local b = board()
	if type(b) ~= "table" then
		return { row("No analysis yet.", "", "textMuted") }
	end
	local out = {}
	if key == "movers" then
		local up, down = (b.movers or {}).up or {}, (b.movers or {}).down or {}
		local scale = 0
		for _, list in ipairs({ up, down }) do
			for _, r in ipairs(list) do scale = max(scale, logMag(movePct(r))) end
		end
		scale = min(scale, BAR_CAP)
		local n = 0
		if #up > 0 then out[#out + 1] = header("GAINERS", #up) end
		for _, r in ipairs(up) do
			n = n + 1
			local v = movePct(r) or 0
			out[#out + 1] = row(itemName(r.i), fmtPct(v), "success", n, r.i,
				{ kind = "div", v = v, frac = scale > 0 and min(1, logMag(v) / scale) or 0 }, series(r))
		end
		if #down > 0 then out[#out + 1] = header("LOSERS", #down) end
		for _, r in ipairs(down) do
			n = n + 1
			local v = movePct(r) or 0
			out[#out + 1] = row(itemName(r.i), fmtPct(v), "danger", n, r.i,
				{ kind = "div", v = v, frac = scale > 0 and min(1, logMag(v) / scale) or 0 }, series(r))
		end
	elseif key == "flips" then
		local flips = b.flips or {}
		local top = absMax({ flips }, "sell")
		for i, r in ipairs(flips) do
			local buy, sell = tonumber(r.buy) or 0, tonumber(r.sell) or 0
			out[#out + 1] = row(itemName(r.i), gold(r.buy) .. "  →  " .. gold(r.sell), "accentText", i, r.i,
				{ kind = "spread", buy = top > 0 and buy / top or 0, sell = top > 0 and sell / top or 0 }, series(r))
		end
	elseif key == "crafts" then
		local list = (b.crafts or {}).top or {}
		if #list == 0 then
			out[#out + 1] = row("No priced crafts this run.", "", "textMuted")
		end
		local topRoi, topNet = absMax({ list }, "roi"), absMax({ list }, "net_unit")
		for i, r in ipairs(list) do
			local roi = tonumber(r.roi)
			local right = gold(r.net_unit)
			if roi then right = right .. string.format("   %.1fx", roi) end
			local frac
			if roi and topRoi > 0 then
				frac = roi / topRoi
			elseif topNet > 0 then
				frac = (tonumber(r.net_unit) or 0) / topNet
			end
			out[#out + 1] = row(itemName(r.out or r.i), right, "accentText", i, r.out or r.i,
				frac and { kind = "bar", frac = frac, colour = "gold500" } or nil, series(r))
		end
	elseif key == "breaks" then
		local up, down = (b.breaks or {}).up or {}, (b.breaks or {}).down or {}
		if #up > 0 then out[#out + 1] = header("BROKE UP", #up) end
		for _, r in ipairs(up) do
			out[#out + 1] = row(itemName(r.i), gold(r.p), "success", nil, r.i, nil, series(r))
		end
		if #down > 0 then out[#out + 1] = header("BROKE DOWN", #down) end
		for _, r in ipairs(down) do
			out[#out + 1] = row(itemName(r.i), gold(r.p), "danger", nil, r.i, nil, series(r))
		end
	else
		local sq, dr = b.squeeze or {}, b.drain or {}
		if #sq > 0 then out[#out + 1] = header("SQUEEZE", #sq) end
		for i, r in ipairs(sq) do
			local t = tightness(r)
			local right = squeezeText(r)
			out[#out + 1] = row(itemName(r.i), right, "accentText", i, r.i,
				t and { kind = "bar", frac = t, colour = "calLfg" } or nil, series(r))
		end
		if #dr > 0 then out[#out + 1] = header("DRAIN", #dr) end
		local maxStock = absMax({ dr }, "stock")
		for _, r in ipairs(dr) do
			local right = drainText(r)
			local left = remaining(r, maxStock)
			out[#out + 1] = row(itemName(r.i), right, "danger", nil, r.i,
				left and { kind = "pips", frac = left } or nil, series(r))
		end
	end
	if #out == 0 then
		out[1] = row("Nothing in this tool.", "", "textMuted")
	end
	return out
end

local function find(list, id)
	for _, r in ipairs(list or {}) do
		if tonumber(r.i or r.out) == id then return r end
	end
end

-- What the card shows for an item: stat tiles { label, value, colour, meter }, the call with its
-- reason and tone, signal chips (which tools list the item), the hero price and move, and the item's
-- series when the board carries one. Every field is optional on the board; only facts it has appear.
local FACT_KEYS = { "now", "lo", "qty", "v", "d", "n" }
local AH_CUT = 0.05

function Market:CardData(id)
	local b = board() or {}
	local tiles, s, facts = {}, nil, {}
	local function tile(label, value, colour, meter)
		tiles[#tiles + 1] = { label = label, value = value, colour = colour, meter = meter }
	end
	local function absorb(r)
		if not r then return end
		s = s or series(r)
		for _, k in ipairs(FACT_KEYS) do
			if facts[k] == nil and tonumber(r[k]) then facts[k] = tonumber(r[k]) end
		end
	end
	local mv = find((b.movers or {}).up, id) or find((b.movers or {}).down, id)
	local brUp = find((b.breaks or {}).up, id)
	local br = brUp or find((b.breaks or {}).down, id)
	local fl = find(b.flips, id)
	local cr = find((b.crafts or {}).top, id)
	local sq = find(b.squeeze, id)
	local dr = find(b.drain, id)
	for _, r in ipairs({ mv or false, br or false, fl or false, cr or false, sq or false, dr or false }) do
		if r then absorb(r) end
	end
	local chips = { movers = mv ~= nil, breaks = br ~= nil, flips = fl ~= nil, crafts = cr ~= nil,
		squeeze = sq ~= nil, drain = dr ~= nil }

	local move, moveNote
	if mv then
		move = movePct(mv)
		local up = (move or 0) >= 0
		tile("Move", fmtPct(move or 0), up and "success" or "danger")
	elseif s and s[1] > 0 then
		move, moveNote = (s[#s] - s[1]) / s[1] * 100, "over the history"
	end
	if move and math.abs(move) < 0.05 then move = 0 end
	if br then
		tile(brUp and "Broke up" or "Broke down", gold(br.p), brUp and "success" or "danger")
	end
	local margin
	if fl then
		local buy, sell = tonumber(fl.buy) or 0, tonumber(fl.sell) or 0
		tile("Vendor buy", gold(buy), "text")
		tile("Auction sell", gold(sell), "accentText")
		margin = floor(sell * (1 - AH_CUT)) - buy
		tile("Flip margin", (margin < 0 and "-" or "") .. gold(math.abs(margin)), margin >= 0 and "success" or "danger",
			{ kind = "split", a = buy, b = sell })
	elseif facts.v then
		tile("Vendor price", gold(facts.v), "text")
	end
	local roi
	if cr then
		roi = tonumber(cr.roi)
		tile("Craft profit", gold(cr.net_unit), "accentText")
		if roi then
			tile("Craft ROI", string.format("%.1fx", roi), "accentText", { kind = "fill", frac = min(roi / 10, 1), colour = "gold500" })
		end
	end
	if sq then
		local t = tightness(sq)
		tile("Squeeze", squeezeText(sq), "accentText",
			t and { kind = "fill", frac = t, colour = "calLfg" } or nil)
	end
	if dr then
		local v = drainText(dr)
		local left = remaining(dr, 0)
		tile("Drain", v, "danger", left and { kind = "fill", frac = left, colour = "voteNo" } or nil)
	end
	if facts.lo then tile("Lowest listing", gold(facts.lo), "text") end
	if facts.qty then tile("On the AH", string.format("%d listed", floor(facts.qty)), "text") end
	if facts.d then
		tile("History", string.format("%.1f days", facts.d) .. (facts.n and string.format(" · %d pts", floor(facts.n)) or ""), "textMuted")
	end

	local call, colour, reason = "Watch it.", "textMuted", nil
	if cr and fl and (tonumber(cr.net_unit) or 0) > (margin or 0) then
		call, colour = "Craft it. The craft beats the vendor flip.", "success"
		reason = string.format("Craft nets %s a unit against %s from the vendor flip.", gold(cr.net_unit), gold(max(margin or 0, 0)))
	elseif fl and not cr then
		call, colour = "Buy from the vendor and post it.", "accentText"
		reason = string.format("%s margin a unit after the 5%% auction cut (buy %s, sell %s).",
			(margin or 0) < 0 and ("-" .. gold(-margin)) or gold(margin), gold(fl.buy), gold(fl.sell))
	elseif cr then
		call, colour = "Craft and post. This is on your board.", "success"
		reason = string.format("Nets %s a unit%s.", gold(cr.net_unit), roi and string.format(", a %.1fx return", roi) or "")
	elseif mv and (move or 0) > RUN_PCT then
		call, colour = "It is running. Don't vendor what you hold.", "success"
		reason = string.format("Up %s over the window.", fmtPct(move))
	elseif mv and (move or 0) < FALL_PCT then
		call, colour = "It is falling. Don't buy the spike.", "danger"
		reason = string.format("Down %s over the window.", fmtPct(move))
	end
	if not reason then
		local n = 0
		for _, on in pairs(chips) do if on then n = n + 1 end end
		reason = n == 0 and "This item is on none of the board's tools right now."
			or string.format("Listed by %d tool%s, but none of the numbers show an edge.", n, n == 1 and "" or "s")
	end
	return { tiles = tiles, call = call, colour = colour, reason = reason, s = s, chips = chips,
		price = facts.now or (s and s[#s]) or nil, move = move, moveNote = moveNote }
end

-- The card as plain rows (label, value, colour), call last: kept for callers that want text.
function Market:CardRows(id)
	local d = self:CardData(id)
	local out = {}
	for _, t in ipairs(d.tiles) do out[#out + 1] = row(t.label, t.value, t.colour) end
	out[#out + 1] = row(d.call, "", d.colour)
	return out
end

---------------------------------------------------------------------------
-- List rows: decorations are built once per recycled row frame, reset on every render
---------------------------------------------------------------------------

local function ensureDecor(r)
	if r.mk then return r.mk end
	local d = {}
	d.rk = Widgets.Text(r, "small", "textMuted")
	d.rk:SetPoint("LEFT", r, "LEFT", 8, 0)
	d.rk:SetWidth(20)
	d.rk:SetJustifyH("LEFT")
	d.icon = r:CreateTexture(nil, "ARTWORK")
	d.icon:SetSize(ICON, ICON)
	d.icon:SetPoint("LEFT", r, "LEFT", 30, 0)
	d.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	d.line = Widgets.Solid(r, "accent", 0.35, "ARTWORK")
	d.line:SetHeight(1)
	d.line:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 8, 3)
	d.line:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", -8, 3)
	d.spark = newSpark(r, SPARK_COLS, SPARK_W, SPARK_H)
	d.spark:SetPoint("RIGHT", r, "RIGHT", -(8 + RIGHT_W + 6 + VIZ_W + 8), 0)
	local v = CreateFrame("Frame", nil, r)
	v:SetSize(VIZ_W, VIZ_H)
	v:SetPoint("RIGHT", r, "RIGHT", -(8 + RIGHT_W + 6), 0)
	v.track = Widgets.Solid(v, "line", 0.5, "BACKGROUND")
	v.track:SetAllPoints()
	v.p1 = v:CreateTexture(nil, "ARTWORK")
	v.p2 = v:CreateTexture(nil, "ARTWORK")
	v.zero = Widgets.Solid(v, "bone", 0.55, "OVERLAY")
	v.zero:SetSize(1, VIZ_H)
	v.zero:SetPoint("CENTER", v, "CENTER", 0, 0)
	v.pips = {}
	for i = 1, PIPS do
		local t = v:CreateTexture(nil, "ARTWORK")
		t:SetSize(PIP_W, VIZ_H - 2)
		t:SetPoint("LEFT", v, "LEFT", (i - 1) * (PIP_W + PIP_GAP), 0)
		v.pips[i] = t
	end
	d.viz = v
	r.mk = d
	return d
end

local function hideViz(v)
	v:Hide()
	v.track:Hide()
	v.p1:Hide()
	v.p2:Hide()
	v.zero:Hide()
	for i = 1, PIPS do v.pips[i]:Hide() end
end

-- Clears everything a previous item left on this recycled row.
local function resetRow(r, d)
	d.rk:SetText("")
	d.icon:Hide()
	d.line:Hide()
	setSpark(d.spark, nil)
	hideViz(d.viz)
	r.left:ClearAllPoints()
	r.left:SetPoint("LEFT", r, "LEFT", 8, 0)
	r.left:SetPoint("RIGHT", r, "RIGHT", -(8 + RIGHT_W + 6), 0)
	r.left:SetText("")
	textColour(r.left, "text")
	r.right:SetWidth(RIGHT_W)
	r.right:SetText("")
	textColour(r.right, "textMuted")
end

local function drawViz(v, spec)
	if type(spec) ~= "table" then return end
	local kind, frac = spec.kind, clamp01(spec.frac)
	v:Show()
	if kind == "pips" then
		local filled = floor(frac * PIPS + 0.5)
		if frac > 0 and filled < 1 then filled = 1 end
		for i = 1, PIPS do
			paint(v.pips[i], i <= filled and "voteNo" or "line", i <= filled and 1 or 0.5)
			v.pips[i]:Show()
		end
		return
	end
	v.track:Show()
	if kind == "div" then
		v.zero:Show()
		local half = VIZ_W / 2
		local w = px(frac, half)
		v.p1:ClearAllPoints()
		if (tonumber(spec.v) or 0) >= 0 then
			v.p1:SetPoint("LEFT", v, "CENTER", 0, 0)
			paint(v.p1, "voteYes", 1)
		else
			v.p1:SetPoint("RIGHT", v, "CENTER", 0, 0)
			paint(v.p1, "voteNo", 1)
		end
		if w > 0 then
			v.p1:SetSize(w, VIZ_H)
			v.p1:Show()
		end
	elseif kind == "spread" then
		local wb = px(spec.buy, VIZ_W)
		local wt = px(spec.sell, VIZ_W)
		v.p1:ClearAllPoints()
		v.p1:SetPoint("LEFT", v, "LEFT", 0, 0)
		paint(v.p1, "sandDeep", 1)
		if wb > 0 then
			v.p1:SetSize(wb, VIZ_H)
			v.p1:Show()
		end
		local ws = wt - wb
		if ws > 0 then
			v.p2:ClearAllPoints()
			v.p2:SetPoint("LEFT", v, "LEFT", wb, 0)
			paint(v.p2, "voteYes", 1)
			v.p2:SetSize(ws, VIZ_H)
			v.p2:Show()
		end
	elseif kind == "bar" then
		local w = px(frac, VIZ_W)
		v.p1:ClearAllPoints()
		v.p1:SetPoint("LEFT", v, "LEFT", 0, 0)
		paint(v.p1, spec.colour or "gold500", 1)
		if w > 0 then
			v.p1:SetSize(w, VIZ_H)
			v.p1:Show()
		end
	end
end

local function renderRow(r, item)
	local d = ensureDecor(r)
	resetRow(r, d)
	if type(item) ~= "table" then return end
	if item.kind == "header" then
		r.left:SetText(item.text or "")
		textColour(r.left, item.colour)
		r.right:SetText(item.right or "")
		textColour(r.right, "textMuted")
		d.line:Show()
		return
	end
	if item.id then
		d.rk:SetText(item.rank and tostring(item.rank) or "")
		d.icon:SetTexture(itemIcon(item.id))
		d.icon:Show()
		r.left:ClearAllPoints()
		r.left:SetPoint("LEFT", d.icon, "RIGHT", 6, 0)
		r.left:SetPoint("RIGHT", r, "RIGHT", -(8 + RIGHT_W + 6 + VIZ_W + 8 + SPARK_W + 6), 0)
		r.left:SetText(item.text or "")
		local qr, qg, qb = qualityRGB(item.id)
		if qr then r.left:SetTextColor(qr, qg, qb) end
		setSpark(d.spark, item.s)
		drawViz(d.viz, item.viz)
	else
		r.left:SetText(item.text or "")
		textColour(r.left, item.colour)
	end
	r.right:SetText(item.right or "")
	if item.id then textColour(r.right, item.colour) end
end

---------------------------------------------------------------------------
-- The page
---------------------------------------------------------------------------

local Page = {}

function Page:BuildBanner(content)
	local sp = (Theme and Theme.spacing) or { sm = 8, md = 12 }
	local bn = Widgets.Panel("Frame", content, "inset")
	bn:SetPoint("TOPLEFT", content, "TOPLEFT", sp.md, -10)
	bn:SetPoint("TOPRIGHT", content, "TOPRIGHT", -sp.md, -10)
	bn:SetHeight(66)
	self.banner = bn

	local badge = CreateFrame("Frame", nil, bn)
	badge:SetSize(70, 20)
	badge:SetPoint("TOPLEFT", bn, "TOPLEFT", sp.sm, -sp.sm)
	badge.bg = Widgets.Solid(badge, "line", 1, "BACKGROUND")
	badge.bg:SetAllPoints()
	badge.text = Widgets.Text(badge, "header", "ink950")
	badge.text:SetPoint("CENTER", badge, "CENTER", 0, 0)
	self.badge = badge

	self.realm = Widgets.Text(bn, "small", "textMuted")
	self.realm:SetPoint("LEFT", badge, "RIGHT", sp.sm, 0)

	self.fresh = Widgets.Text(bn, "small", "textMuted")
	self.fresh:SetPoint("TOPRIGHT", bn, "TOPRIGHT", -sp.sm, -(sp.sm + 3))
	self.fresh:SetJustifyH("RIGHT")

	self.median = Widgets.Text(bn, "title", "text")
	self.median:SetPoint("BOTTOMLEFT", bn, "BOTTOMLEFT", sp.sm, 9)
	self.ret = Widgets.Text(bn, "number", "textMuted")
	self.ret:SetPoint("LEFT", self.median, "RIGHT", sp.sm, 0)

	-- The two-tone breadth bar: share of items up (left, green) and down (right, red).
	local bar = CreateFrame("Frame", nil, bn)
	bar:SetSize(170, 8)
	bar:SetPoint("BOTTOMLEFT", bn, "BOTTOMLEFT", 250, 12)
	bar.track = Widgets.Solid(bar, "line", 0.6, "BACKGROUND")
	bar.track:SetAllPoints()
	bar.up = bar:CreateTexture(nil, "ARTWORK")
	bar.up:SetPoint("LEFT", bar, "LEFT", 0, 0)
	paint(bar.up, "voteYes", 1)
	bar.down = bar:CreateTexture(nil, "ARTWORK")
	bar.down:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
	paint(bar.down, "voteNo", 1)
	bar.up:Hide()
	bar.down:Hide()
	self.breadth = bar
	self.breadthText = Widgets.Text(bn, "small", "textMuted")
	self.breadthText:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 0, 3)

	self.indexSpark = newSpark(bn, SPARK_COLS, 96, 28)
	self.indexSpark:SetPoint("BOTTOMRIGHT", bn, "BOTTOMRIGHT", -sp.sm, 9)
end

function Page:RefreshBanner()
	local b = board()
	local has = type(b) == "table"
	b = has and b or {}
	local ix = b.index or {}
	local state = has and tostring(ix.state or "?") or "NO BOARD"
	paint(self.badge.bg, stateColour(state), 1)
	self.badge.text:SetText(state)
	self.realm:SetText(has and tostring(b.realm or "") or "")

	local when = tonumber(ix.last_ts) or tonumber(b.generatedAt)
	if has and when then
		local age = nowSeconds() - when
		self.fresh:SetText(ageText(age) .. (ix.snapshots and ("  ·  " .. ix.snapshots .. " snapshots") or ""))
		textColour(self.fresh, ageColour(age))
	else
		self.fresh:SetText("")
	end

	self.median:SetText(has and ix.median_copper and gold(ix.median_copper) or "")
	if has and tonumber(ix.ret_pct) then
		self.ret:SetText(fmtPct(ix.ret_pct))
		textColour(self.ret, tone(ix.ret_pct))
	else
		self.ret:SetText("")
	end

	local up = tonumber(ix.breadth_up_pct)
	local down = tonumber(ix.breadth_down_pct)
	local bar = self.breadth
	bar.up:Hide()
	bar.down:Hide()
	if has and up then
		if not down then down = 0 end
		local wu = px(up / 100, 170)
		local wd = min(px(down / 100, 170), 170 - wu)
		if wu > 0 then
			bar.up:SetSize(wu, 8)
			bar.up:Show()
		end
		if wd > 0 then
			bar.down:SetSize(wd, 8)
			bar.down:Show()
		end
		self.breadthText:SetText(string.format("%s%% up", tostring(up)) ..
			(tonumber(ix.breadth_down_pct) and string.format("  ·  %s%% down", tostring(ix.breadth_down_pct)) or ""))
	else
		self.breadthText:SetText(has and "breadth ?" or "")
	end
	setSpark(self.indexSpark, has and series(ix) or nil)
end

local CHIPS = {
	{ key = "movers", text = "MOVER", tool = "movers", colour = "voteYes", w = 66 },
	{ key = "breaks", text = "BREAKOUT", tool = "breaks", colour = "calLfg", w = 80 },
	{ key = "flips", text = "FLIP", tool = "flips", colour = "gold500", w = 52 },
	{ key = "crafts", text = "CRAFT", tool = "crafts", colour = "calHoliday", w = 60 },
	{ key = "squeeze", text = "SQUEEZE", tool = "squeeze", colour = "calGuild", w = 72 },
	{ key = "drain", text = "DRAIN", tool = "squeeze", colour = "voteNo", w = 58 },
}
local TILE_W, TILE_H, TILES = 140, 62, 12
local METER_W = TILE_W - 16
local CHART_H, CHART_LABEL_W, CHART_MAX = 92, 92, 24

-- Switches to a tool list (leaving the card), also when it is already the selected tab.
function Page:GoTool(key)
	Market.card = nil
	Market.tool = key
	if self.tabs.GetSelected and self.tabs:GetSelected() ~= key and self.tabs.Select then
		self.tabs:Select(key)
	end
	self:Refresh()
end

-- The list scroll position, as a fraction, or nil when the client will not say.
function Page:ScrollPos()
	local box = self.list and self.list.scrollBox
	if box and box.GetScrollPercentage then
		local ok, pct = pcall(box.GetScrollPercentage, box)
		if ok and type(pct) == "number" then return pct end
	end
	return nil
end

function Page:RestoreScroll(pct)
	local box = self.list and self.list.scrollBox
	if pct and box and box.SetScrollPercentage then
		pcall(box.SetScrollPercentage, box, pct)
	end
end

function Page:OpenCard(id)
	Market.scrollAt = self:ScrollPos()
	Market.card = id
	self:Refresh()
end

function Page:CloseCard()
	Market.card = nil
	Market.restore = Market.scrollAt
	self:Refresh()
end

local function linkItem(id)
	if not (C_Item and C_Item.GetItemInfo) then return end
	local ok, _, link = pcall(C_Item.GetItemInfo, id)
	if not ok or type(link) ~= "string" then return end
	local handoff = ns.UI and ns.UI.ChatHandoff
	if handoff and handoff.Line then pcall(handoff.Line, handoff, { text = link }) end
end

function Page:BuildCard(content)
	local sp = (Theme and Theme.spacing) or { sm = 8, md = 12 }
	local card = Widgets.Panel("Frame", content, "inset")
	card:Hide()
	self.card = card

	-- Signal chips along the top: which tools list this item; a lit chip goes to that tool.
	card.chips = {}
	local x = sp.md
	for _, spec in ipairs(CHIPS) do
		local c = CreateFrame("Button", nil, card)
		c:SetSize(spec.w, 20)
		c:SetPoint("TOPLEFT", card, "TOPLEFT", x, -sp.md)
		x = x + spec.w + 6
		c.bg = Widgets.Solid(c, "line", 0.3, "BACKGROUND")
		c.bg:SetAllPoints()
		c.text = Widgets.Text(c, "eyebrow", "textMuted")
		c.text:SetPoint("CENTER", c, "CENTER", 0, 0)
		c.text:SetText(spec.text)
		c.spec = spec
		c:SetScript("OnClick", function(self)
			if self.lit then Page:GoTool(self.spec.tool) end
		end)
		card.chips[#card.chips + 1] = c
	end

	card.back = Widgets.Button(card, {
		text = "Back",
		variant = "secondary",
		onClick = function() Page:CloseCard() end,
	})
	card.back:SetPoint("TOPRIGHT", card, "TOPRIGHT", -sp.md, -(sp.md - 2))

	-- The hero: icon (hover = item tooltip, Shift-click = link), name, id, price and its move.
	card.icon = Widgets.ItemButton(card, {
		size = 56,
		onEnter = function(btn)
			if GameTooltip and btn.itemId then
				GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
				pcall(GameTooltip.SetItemByID, GameTooltip, btn.itemId)
				GameTooltip:Show()
			end
		end,
		onLeave = function() if GameTooltip then GameTooltip:Hide() end end,
	})
	card.icon:SetPoint("TOPLEFT", card, "TOPLEFT", sp.md, -(sp.md + 32))
	card.icon:SetScript("OnClick", function(self)
		local shift = ns.Compat and ns.Compat.IsShiftKeyDown and ns.Compat.IsShiftKeyDown()
		if shift and self.itemId then linkItem(self.itemId) end
	end)
	card.name = Widgets.Text(card, "title", "text")
	card.name:SetPoint("TOPLEFT", card.icon, "TOPRIGHT", sp.md, -2)
	card.name:SetPoint("RIGHT", card, "RIGHT", -230, 0)
	card.name:SetJustifyH("LEFT")
	card.sub = Widgets.Text(card, "small", "textMuted")
	card.sub:SetPoint("TOPLEFT", card.name, "BOTTOMLEFT", 0, -4)
	card.price = Widgets.Text(card, "display", "text")
	card.price:SetPoint("TOPRIGHT", card, "TOPRIGHT", -sp.md, -(sp.md + 34))
	card.price:SetJustifyH("RIGHT")
	card.move = Widgets.Text(card, "number", "textMuted")
	card.move:SetPoint("RIGHT", card.price, "LEFT", -sp.sm, -2)
	card.priceNote = Widgets.Text(card, "small", "textMuted")
	card.priceNote:SetPoint("TOPRIGHT", card.price, "BOTTOMRIGHT", 0, -2)

	-- The chart: bars across the width, high and low labelled, the latest accented.
	local ch = CreateFrame("Frame", nil, card)
	ch:SetPoint("TOPLEFT", card.icon, "BOTTOMLEFT", 0, -sp.md)
	ch:SetPoint("RIGHT", card, "RIGHT", -sp.md, 0)
	ch:SetHeight(CHART_H)
	ch.bg = Widgets.Solid(ch, "raised", 1, "BACKGROUND")
	ch.bg:SetAllPoints()
	ch.base = Widgets.Solid(ch, "line", 1, "BORDER")
	ch.base:SetHeight(1)
	ch.base:SetPoint("BOTTOMLEFT", ch, "BOTTOMLEFT", CHART_LABEL_W, 7)
	ch.base:SetPoint("BOTTOMRIGHT", ch, "BOTTOMRIGHT", -8, 7)
	ch.hi = Widgets.Text(ch, "small", "textMuted")
	ch.hi:SetPoint("TOPLEFT", ch, "TOPLEFT", 8, -8)
	ch.lo = Widgets.Text(ch, "small", "textMuted")
	ch.lo:SetPoint("BOTTOMLEFT", ch, "BOTTOMLEFT", 8, 8)
	ch.span = Widgets.Text(ch, "small", "textMuted")
	ch.span:SetPoint("LEFT", ch, "LEFT", 8, 0)
	ch.empty = Widgets.Text(ch, "body", "textMuted")
	ch.empty:SetPoint("CENTER", ch, "CENTER", CHART_LABEL_W / 2, 0)
	ch.empty:SetText("No price history on this board yet")
	ch.bars = {}
	for i = 1, CHART_MAX do
		local t = ch:CreateTexture(nil, "ARTWORK")
		t:Hide()
		ch.bars[i] = t
	end
	card.chart = ch

	card.tiles = CreateFrame("Frame", nil, card)
	card.tiles:SetPoint("TOPLEFT", ch, "BOTTOMLEFT", 0, -sp.md)
	card.tiles:SetPoint("RIGHT", card, "RIGHT", -sp.md, 0)
	card.tiles:SetHeight(TILE_H)
	card.tileFrames = {}
	for i = 1, TILES do
		local t = CreateFrame("Frame", nil, card.tiles)
		t:SetSize(TILE_W, TILE_H)
		t.bg = Widgets.Solid(t, "raised", 1, "BACKGROUND")
		t.bg:SetAllPoints()
		t.strip = t:CreateTexture(nil, "ARTWORK")
		t.strip:SetPoint("TOPLEFT", t, "TOPLEFT", 0, 0)
		t.strip:SetPoint("TOPRIGHT", t, "TOPRIGHT", 0, 0)
		t.strip:SetHeight(2)
		t.label = Widgets.Text(t, "small", "textMuted")
		t.label:SetPoint("TOPLEFT", t, "TOPLEFT", 8, -8)
		t.value = Widgets.Text(t, "number", "text")
		t.value:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", 8, 18)
		t.value:SetPoint("RIGHT", t, "RIGHT", -6, 0)
		t.value:SetJustifyH("LEFT")
		t.mt = Widgets.Solid(t, "line", 0.6, "ARTWORK")
		t.mt:SetSize(METER_W, 5)
		t.mt:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", 8, 7)
		t.m1 = t:CreateTexture(nil, "OVERLAY")
		t.m2 = t:CreateTexture(nil, "OVERLAY")
		t.mt:Hide()
		t.m1:Hide()
		t.m2:Hide()
		t:Hide()
		card.tileFrames[i] = t
	end

	local call = CreateFrame("Frame", nil, card)
	call:SetPoint("TOPLEFT", card.tiles, "BOTTOMLEFT", 0, -sp.md)
	call:SetPoint("RIGHT", card, "RIGHT", -sp.md, 0)
	call:SetHeight(72)
	call.bg = call:CreateTexture(nil, "BACKGROUND")
	call.bg:SetAllPoints()
	call.strip = call:CreateTexture(nil, "ARTWORK")
	call.strip:SetPoint("TOPLEFT", call, "TOPLEFT", 0, 0)
	call.strip:SetPoint("BOTTOMLEFT", call, "BOTTOMLEFT", 0, 0)
	call.strip:SetWidth(4)
	call.label = Widgets.Text(call, "eyebrow", "textMuted")
	call.label:SetPoint("TOPLEFT", call, "TOPLEFT", 16, -9)
	call.label:SetText("WHAT TO DO")
	call.text = Widgets.Text(call, "header", "text")
	call.text:SetPoint("TOPLEFT", call.label, "BOTTOMLEFT", 0, -4)
	call.text:SetPoint("RIGHT", call, "RIGHT", -10, 0)
	call.text:SetJustifyH("LEFT")
	call.reason = Widgets.Text(call, "small", "textMuted")
	call.reason:SetPoint("TOPLEFT", call.text, "BOTTOMLEFT", 0, -4)
	call.reason:SetPoint("RIGHT", call, "RIGHT", -10, 0)
	call.reason:SetJustifyH("LEFT")
	card.call = call

	card:SetScript("OnSizeChanged", function() Page:LayoutCard() end)
end

local function drawMeter(t, m)
	t.mt:Hide()
	t.m1:Hide()
	t.m2:Hide()
	if type(m) ~= "table" then return end
	t.mt:Show()
	t.m1:ClearAllPoints()
	t.m1:SetPoint("LEFT", t.mt, "LEFT", 0, 0)
	if m.kind == "split" then
		local a = (tonumber(m.b) or 0) > 0 and clamp01((tonumber(m.a) or 0) / m.b) or 0
		local wa = px(a, METER_W)
		paint(t.m1, "sandDeep", 1)
		if wa > 0 then
			t.m1:SetSize(wa, 5)
			t.m1:Show()
		end
		if METER_W - wa > 0 then
			t.m2:ClearAllPoints()
			t.m2:SetPoint("LEFT", t.mt, "LEFT", wa, 0)
			paint(t.m2, "voteYes", 1)
			t.m2:SetSize(METER_W - wa, 5)
			t.m2:Show()
		end
	else
		local w = px(m.frac, METER_W)
		paint(t.m1, m.colour or "gold500", 1)
		if w > 0 then
			t.m1:SetSize(w, 5)
			t.m1:Show()
		end
	end
end

-- Lays out the chart bars for the series last drawn (nil: the placeholder with ghost bars).
function Page:LayoutChart()
	local ch = self.card and self.card.chart
	if not ch then return end
	local s = ch.series
	local w = ch:GetWidth()
	if not w or w <= CHART_LABEL_W + 20 then w = 460 end
	local region = w - CHART_LABEL_W - 10
	local count = s and min(#s, CHART_MAX) or 12
	local gap = 3
	local bw = max(2, floor((region - gap * (count - 1)) / count))
	local usable = CHART_H - 22
	local first = s and (#s - count + 1) or 1
	local lo, hi = 0, 0
	if s then lo, hi = rangeOf(s) end
	local colour = s and trendColour(s) or "line"
	for i = 1, CHART_MAX do
		local bar = ch.bars[i]
		bar:Hide()
		if i <= count then
			local h
			if s then
				local v = s[first + i - 1]
				h = hi > lo and (4 + (v - lo) / (hi - lo) * (usable - 4)) or usable * 0.5
				paint(bar, colour, i == count and 1 or 0.55)
			else
				h = usable * (0.25 + 0.5 * ((i * 5) % 7) / 7)
				paint(bar, "line", 0.35)
			end
			bar:ClearAllPoints()
			bar:SetPoint("BOTTOMLEFT", ch, "BOTTOMLEFT", CHART_LABEL_W + (i - 1) * (bw + gap), 8)
			bar:SetSize(bw, max(2, floor(h + 0.5)))
			bar:Show()
		end
	end
end

function Page:LayoutCard()
	local card = self.card
	if not card or not card.tileFrames then return end
	local shown = {}
	for _, t in ipairs(card.tileFrames) do
		if t:IsShown() then shown[#shown + 1] = t end
	end
	local width = card.tiles:GetWidth()
	local h = TILE_H
	if Widgets.Flow and #shown > 0 then
		h = max(TILE_H, Widgets.Flow(card.tiles, shown, width, 8, 8))
	end
	card.tiles:SetHeight(h)
	self:LayoutChart()
end

function Page:RefreshCard(id)
	local card = self.card
	local d = Market:CardData(id)
	card.name:SetText(itemName(id))
	local qr, qg, qb = qualityRGB(id)
	if qr then card.name:SetTextColor(qr, qg, qb) else textColour(card.name, "text") end
	card.sub:SetText("item " .. tostring(id))
	card.icon.itemId = id
	card.icon:SetItem({ id = id, q = itemQuality(id) }, itemIcon(id))
	card.price:SetText(d.price and gold(d.price) or "no price")
	textColour(card.price, d.price and "text" or "textMuted")
	if d.move then
		card.move:SetText(fmtPct(d.move))
		textColour(card.move, tone(d.move))
	else
		card.move:SetText("")
	end
	card.priceNote:SetText(d.moveNote or "")
	for _, c in ipairs(card.chips) do
		c.lit = d.chips[c.spec.key] == true
		paint(c.bg, c.lit and c.spec.colour or "line", c.lit and 0.3 or 0.2)
		textColour(c.text, c.lit and "text" or "textMuted")
		c.text:SetAlpha(c.lit and 1 or 0.45)
	end
	local ch = card.chart
	ch.series = d.s
	if d.s then
		local lo, hi = rangeOf(d.s)
		ch.hi:SetText("high " .. gold(hi))
		ch.lo:SetText("low " .. gold(lo))
		ch.span:SetText(string.format("last %d points", min(#d.s, CHART_MAX)))
		ch.empty:Hide()
	else
		ch.hi:SetText("")
		ch.lo:SetText("")
		ch.span:SetText("")
		ch.empty:Show()
	end
	for i, t in ipairs(card.tileFrames) do
		local spec = d.tiles[i]
		if spec then
			t.label:SetText(spec.label)
			t.value:SetText(spec.value)
			textColour(t.value, spec.colour)
			paint(t.strip, spec.colour, 1)
			drawMeter(t, spec.meter)
			t:Show()
		else
			t.label:SetText("")
			t.value:SetText("")
			drawMeter(t, nil)
			t:Hide()
		end
	end
	self:LayoutCard()
	local c = card.call
	paint(c.bg, d.colour, 0.16)
	paint(c.strip, d.colour, 1)
	c.text:SetText(d.call)
	textColour(c.text, d.colour == "textMuted" and "text" or d.colour)
	c.reason:SetText(d.reason or "")
end

function Page:Build(content)
	self:BuildBanner(content)

	self.tabs = Widgets.TabGroup(content, {
		tabs = TOOLS,
		selected = Market.tool,
		onSelect = function(key)
			if not key then return end
			Market.card = nil
			Market.tool = key
			Page:Refresh()
		end,
	})
	self.tabs:SetPoint("TOPLEFT", self.banner, "BOTTOMLEFT", 0, -8)
	self.tabs:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -8, 8)

	self.list = Widgets.ScrollList(self.tabs, {
		rowHeight = ROW_H,
		onSelect = function(item)
			if item and item.id then Page:OpenCard(item.id) end
		end,
		render = renderRow,
	})
	local pane = self.tabs.GetContent and self.tabs:GetContent(Market.tool)
	if pane then
		self.list:SetParent(pane)
		self.list:SetAllPoints(pane)
	else
		self.list:SetPoint("TOPLEFT", self.tabs, "TOPLEFT", 0, -28)
		self.list:SetPoint("BOTTOMRIGHT", self.tabs, "BOTTOMRIGHT", 0, 0)
	end

	self:BuildCard(content)
	self.card:SetPoint("TOPLEFT", self.banner, "BOTTOMLEFT", 0, -8)
	self.card:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -8, 8)

	self.built = true
	self:Refresh()
end

function Page:Refresh()
	if not self.built then return end
	self:RefreshBanner()
	if Market.card then
		self.tabs:Hide()
		self.card:Show()
		self:RefreshCard(Market.card)
		return
	end
	self.card:Hide()
	self.tabs:Show()
	if self.list.SetParent and self.tabs.GetContent then
		local pane = self.tabs:GetContent(Market.tool)
		if pane then
			self.list:SetParent(pane)
			self.list:ClearAllPoints()
			self.list:SetAllPoints(pane)
		end
	end
	self.list:SetItems(toolRows(Market.tool))
	-- Coming back from a card: the list returns to where the player was.
	local pct = Market.restore
	Market.restore = nil
	if pct then
		self:RestoreScroll(pct)
		if C_Timer and C_Timer.After then C_Timer.After(0, function() Page:RestoreScroll(pct) end) end
	end
end

UI.MainWindow:RegisterTab("market", {
	title = "Market",
	order = 425,
	group = "guild",
	icon = "coin",
	build = function(content) Page:Build(content) end,
	onShow = function() Page:Refresh() end,
})

local refreshQueued = false
local function queueRefresh()
	if refreshQueued or not Page.built then return end
	refreshQueued = true
	if C_Timer and C_Timer.After then
		C_Timer.After(0.4, function()
			refreshQueued = false
			if Page.built and Page.banner and Page.banner:IsVisible() then Page:Refresh() end
		end)
	else
		refreshQueued = false
	end
end
local nameFrame = CreateFrame("Frame")
nameFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")
nameFrame:RegisterEvent("ITEM_DATA_LOAD_RESULT")
nameFrame:SetScript("OnEvent", function() queueRefresh() end)

SLASH_DECADESMARKETVIEW1 = "/market"
SlashCmdList["DECADESMARKETVIEW"] = function()
	if UI.MainWindow and UI.MainWindow.Open then
		UI.MainWindow:Open("market")
	end
end
