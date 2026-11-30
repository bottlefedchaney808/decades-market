local ADDON, ns = ... -- luacheck: ignore ADDON

-- UIResets.lua -- the Resets page. Tools.Reset still returns every candidate. The page opens on Moving,
-- which drops items with no measured sales (and weak evidence under one a day). Any evidence shows them again,
-- dimmed, under an UNPROVEN heading. Gear, Consumables and Materials are separate tabs. Choosing a row opens
-- every clear-to depth, the risk in words, the stress case, and watch / buy.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, sc, fs, box, button, panel = Kit.K, Kit.paint, Kit.sc, Kit.fs, Kit.box, Kit.button, Kit.panel
local newChip, newList, setItem, commas, trim = Kit.newChip, Kit.newList, Kit.setItem, Kit.commas, Kit.trim
local floor, max, min = math.floor, math.max, math.min
local format = string.format

local LIMIT = 100000           -- "every candidate": the tool's own 60-row cap does not apply to this page
local ORANGE = { 0.93, 0.58, 0.27, 1 }
local RISK_COL = { low = K.blue, medium = K.gold, high = ORANGE, extreme = K.red }
local EVID_COL = { backed = K.gold, partial = K.blue, unproven = K.dim }
local TIER_LABEL = {
	[3] = "EVIDENCE-BACKED  -  measured sales support the sell share",
	[2] = "PARTLY BACKED  -  some measured sales, weak or on a short history",
	[1] = "UNPROVEN  -  no measured sales: the sell share is an assumption of the view",
}
local MODES = { { "conservative", "Conservative", 96 }, { "standard", "Standard", 80 }, { "aggressive", "Aggressive", 90 } }
local SCOPES = {
	{ "all", "All", 44 }, { "gear", "Gear", 52 }, { "consumables", "Consumables", 108 }, { "materials", "Materials", 84 },
}
local DEMANDS = { { "moving", "Moving", 72 }, { "any", "Any evidence", 110 } }
local SORTS = {
	{ "evidence", "Evidence first", 100 }, { "volume", "Volume", 70 }, { "expected", "Expected profit", 106 },
	{ "full", "Profit if all sells", 124 }, { "roi", "Return on gold", 104 }, { "risk", "Lowest risk", 90 },
	{ "level", "Item level", 84 },
}
local SORT_FOR = {
	all = { "evidence", "volume", "expected", "full", "roi", "risk" },
	gear = { "volume", "expected", "roi", "level", "risk" },
	consumables = { "volume", "expected", "roi", "risk" },
	materials = { "volume", "expected", "roi", "risk" },
}
local SORT_DEFAULT = { all = "evidence", gear = "volume", consumables = "volume", materials = "volume" }
local MATERIAL = { herbs = true, ore = true, cloth = true, leather = true, enchanting = true, gems = true, tradeother = true }

local LAYOUT = {
	cols = {
		{ right = 520, w = 34, head = "UNITS", help = "reset:col:plan" },
		{ right = 456, w = 58, head = "COST", help = "reset:col:plan" },
		{ right = 390, w = 60, head = "RE-LIST AT", help = "reset:col:plan" },
		{ right = 316, w = 68, head = "IF ALL SELLS", help = "reset:col:full" },
		{ right = 242, w = 68, head = "EXPECTED", help = "reset:col:expected" },
		{ right = 190, w = 46, head = "RETURN", help = "reset:col:roi" },
		{ right = 124, w = 60, head = "EVIDENCE", help = "reset:col:evidence", align = "LEFT" },
		{ right = 66, w = 52, head = "VOL", help = "reset:col:vol" },
	},
	chip = { right = 4, w = 58, head = "RISK", help = "reset:col:risk" },
}

local function scopeOf(id)
	local k = ns.Data and ns.Data.ItemCategory and ns.Data.ItemCategory(id)
	if k == "gear" then return "gear" end
	if k == "consumables" or k == "cooking" then return "consumables" end
	if MATERIAL[k] then return "materials" end
	return "other"
end

local function perDayOf(id)
	local v = ns.Data and ns.Data.Volume and ns.Data.Volume(id)
	local n = type(v) == "table" and tonumber(v.perDay) or nil
	if n and n > 0 then return n end
	return nil
end

local function moving(row)
	local g = row.evidence and row.evidence.grade or "none"
	if g == "none" then return false end
	if g == "low" then
		local n = perDayOf(row.id)
		return n ~= nil and n >= 1
	end
	return true
end

local function keepRow(row, scope, demand)
	if scope ~= "all" and scopeOf(row.id) ~= scope then return false end
	if demand == "moving" and not moving(row) then return false end
	return true
end

local function viewOf(st)
	local scope = st.scope or "all"
	if not SORT_FOR[scope] then scope = "all" end
	local demand = st.demand == "any" and "any" or "moving"
	local sortKey = st.sort or "evidence"
	local allowed = false
	for _, k in ipairs(SORT_FOR[scope]) do if k == sortKey then allowed = true end end
	if not allowed then sortKey = SORT_DEFAULT[scope] end
	return scope, demand, sortKey
end

local function chosen(P, row)
	local lv = P.depth[row.id]
	if lv then
		for _, c in ipairs(row.levels) do if c.level == lv then return c, true end end
	end
	return row.best, false
end

local function buildItems(rows, key)
	local sorted
	if key == "volume" or key == "level" then
		sorted = {}
		for i, r in ipairs(rows) do sorted[i] = r end
		table.sort(sorted, function(a, b)
			local av, bv
			if key == "volume" then
				av, bv = perDayOf(a.id) or -1, perDayOf(b.id) or -1
			else
				local fa = ns.Data and ns.Data.ItemFace and ns.Data.ItemFace(a.id, true)
				local fb = ns.Data and ns.Data.ItemFace and ns.Data.ItemFace(b.id, true)
				av = tonumber(fa and fa.ilvl) or -1
				bv = tonumber(fb and fb.ilvl) or -1
			end
			if av ~= bv then return av > bv end
			local ae = a.best and a.best.profitExpected or 0
			local be = b.best and b.best.profitExpected or 0
			if ae ~= be then return ae > be end
			return a.id < b.id
		end)
	else
		sorted = TK.call("ResetSort", rows, key) or rows
	end
	if key ~= "evidence" then return sorted end
	local counts = { 0, 0, 0 }
	for _, r in ipairs(sorted) do counts[r.rank.tier] = counts[r.rank.tier] + 1 end
	local items, last = {}, nil
	for _, r in ipairs(sorted) do
		if r.rank.tier ~= last then
			last = r.rank.tier
			items[#items + 1] = { header = true, tier = last, label = TIER_LABEL[last], count = counts[last] }
		end
		items[#items + 1] = r
	end
	return items
end

local function results(P, st)
	local mode = TK.call("Setting", "resetMode") or "standard"
	local res = TK.call("Reset", { mode = mode, budget = st.budget, limit = LIMIT })
	return res, mode
end

---------------------------------------------------------------------------
-- build
---------------------------------------------------------------------------

local LADDER_COLS = {
	-- key, head, x, w, align
	{ "mark", "", 4, 78, "LEFT" }, { "up", "CLEARS UP TO", 84, 68, "RIGHT" }, { "units", "UNITS", 154, 40, "RIGHT" },
	{ "cost", "COST", 196, 62, "RIGHT" }, { "relist", "RE-LIST AT", 260, 62, "RIGHT" }, { "full", "IF ALL SELLS", 324, 70, "RIGHT" },
	{ "exp", "EXPECTED", 396, 68, "RIGHT" }, { "roi", "RETURN", 466, 42, "RIGHT" }, { "sells", "SELLS FIRST", 510, 54, "RIGHT" },
}
local LADDER_ROWS = 8
local LADDER_Y = 92
local LADDER_H = 21

local function openResetBuy(row, cand, how)
	if not row or not cand or not UI.ShowBuy then return end
	local line = TK.call("ResetBuyLine", row.id, cand, how)
	if type(line) ~= "table" then return end
	local word = (how == "level") and "this price" or "up through"
	UI.ShowBuy({ title = "Reset: " .. Kit.itemLabel(row.id) .. " (" .. word .. ")", source = "reset", lines = { line } })
end

local function buildDetail(P, page)
	local D = CreateFrame("Frame", nil, page)
	D:SetAllPoints(page)
	D:Hide()
	P.D = D
	D.back = button(D, "< Back to the list", 128, 22, function()
		P.sel = nil
		UI.Refresh(true)
	end, nil, "reset:back")
	D.back:SetPoint("TOPLEFT", D, "TOPLEFT", 0, 0)
	D.item = button(D, "Item card", 80, 22, function() if P.sel then UI.ShowItem(P.sel) end end, nil, "reset:item")
	D.item:SetPoint("TOPRIGHT", D, "TOPRIGHT", 0, 0)
	D.watch = button(D, "Watch this reset", 126, 22, function()
		local row = P.selRow
		if not row then return end
		local c = chosen(P, row)
		local r = TK.call("ResetWatch", row.id, c)
		if r and r.ok then
			D.msg:SetTextColor(K.green[1], K.green[2], K.green[3], 1)
			D.msg:SetText("Watching: you will be alerted when the price falls below " .. TK.plainMoney(r.price) .. ".")
		else
			D.msg:SetTextColor(K.red[1], K.red[2], K.red[3], 1)
			D.msg:SetText(r and r.reason or "The watchlist is not available.")
		end
	end, true, "reset:watch")
	D.watch:SetPoint("RIGHT", D.item, "LEFT", -6, 0)
	-- buy the chosen depth out: every unit up to the clear-to price, and not a copper above it
	D.buy = button(D, "Buy out", 76, 22, function()
		local row = P.selRow
		if not row then return end
		openResetBuy(row, chosen(P, row), "through")
	end, true, "buy:open")
	D.buy:SetPoint("RIGHT", D.watch, "LEFT", -6, 0)
	D.liveItem = button(D, "Watch live", 100, 22, function()
		local row = P.selRow
		if not row then return end
		local c = chosen(P, row)
		local r = TK.call("ResetLiveWatch", row.id, c and c.relist)
		if type(r) ~= "table" or not r.ok then
			D.msg:SetTextColor(K.red[1], K.red[2], K.red[3], 1)
			D.msg:SetText(type(r) == "table" and r.reason or "Live watch is not available.")
			return
		end
		UI.Refresh(true)
	end, true, "reset:liveitem")
	D.liveItem:SetPoint("RIGHT", D.buy, "LEFT", -6, 0)
	D.icon = D:CreateTexture(nil, "ARTWORK")
	D.icon:SetSize(30, 30)
	D.icon:SetPoint("TOPLEFT", D, "TOPLEFT", 0, -30)
	D.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	D.name = fs(D, 15, K.text, "LEFT")
	D.name:SetPoint("TOPLEFT", D, "TOPLEFT", 40, -30)
	D.name:SetWidth(380)
	D.chipRisk = newChip(D)
	D.chipRisk:SetPoint("TOPLEFT", D, "TOPLEFT", 40, -50)
	D.chipEvid = newChip(D)
	D.chipEvid:SetPoint("LEFT", D.chipRisk, "RIGHT", 6, 0)
	D.msg = fs(D, 10, K.muted, "RIGHT")
	D.msg:SetPoint("TOPRIGHT", D, "TOPRIGHT", 0, -34)
	D.msg:SetWidth(310)
	D.msg:SetWordWrap(true)
	D.msg:SetMaxLines(3)
	D.msg:SetJustifyV("TOP")
	D.sum = fs(D, 10, K.muted, "LEFT")
	D.sum:SetPoint("TOPLEFT", D, "TOPLEFT", 0, -68)
	D.sum:SetWidth(736)
	TK.label(D, "EVERY CLEAR-TO DEPTH  -  click a row to use that depth instead of the suggested one", 0, LADDER_Y - 26, 600, K.gold)
	for _, c in ipairs(LADDER_COLS) do
		if c[2] ~= "" then
			local h = fs(D, 9, K.dim, c[5])
			h:SetPoint("TOPLEFT", D, "TOPLEFT", c[3], -(LADDER_Y - 13))
			h:SetWidth(c[4])
			h:SetText(c[2])
		end
	end
	local hr = fs(D, 9, K.dim, "CENTER")
	hr:SetPoint("TOPLEFT", D, "TOPLEFT", 566, -(LADDER_Y - 13))
	hr:SetWidth(52)
	hr:SetText("RISK")
	D.rows = {}
	for i = 1, LADDER_ROWS do
		local r = CreateFrame("Button", nil, D)
		r:SetSize(724, LADDER_H)
		r:SetPoint("TOPLEFT", D, "TOPLEFT", 0, -(LADDER_Y + (i - 1) * LADDER_H))
		r.bg = r:CreateTexture(nil, "BACKGROUND")
		r.bg:SetAllPoints()
		r.bar = r:CreateTexture(nil, "ARTWORK")
		sc(r.bar, K.gold)
		r.bar:SetSize(2, LADDER_H)
		r.bar:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
		r.bar:Hide()
		r.t = {}
		for _, c in ipairs(LADDER_COLS) do
			local f = fs(r, 11, K.text, c[5])
			f:SetPoint("LEFT", r, "LEFT", c[3], 0)
			f:SetWidth(c[4])
			r.t[c[1]] = f
		end
		r.chip = newChip(r)
		r.chip:SetPoint("LEFT", r, "LEFT", 566, 0)
		r.chip:SetWidth(52)
		r.only = button(r, "Only", 46, 18, function(self)
			local host = self:GetParent()
			openResetBuy(host.row, host.cand, "level")
		end, nil, "reset:only")
		r.only:SetPoint("RIGHT", r, "RIGHT", -54, 0)
		r.upto = button(r, "Up to", 50, 18, function(self)
			local host = self:GetParent()
			openResetBuy(host.row, host.cand, "through")
		end, nil, "reset:upto")
		r.upto:SetPoint("RIGHT", r, "RIGHT", -2, 0)
		r:RegisterForClicks("LeftButtonUp")
		UI.AttachHelp(r, "reset:depth", "ANCHOR_TOP")
		r:HookScript("OnEnter", function(self) self.bg:SetColorTexture(1, 1, 1, 0.08) end)
		r:HookScript("OnLeave", function(self) if self.paintBg then self.paintBg(self) end end)
		r:SetScript("OnClick", function(self)
			if self.row and self.cand then
				P.depth[self.row.id] = self.cand.level
				UI.Refresh(true)
			end
		end)
		D.rows[i] = r
	end
	D.pRisk = panel(D, 0, 266, 446, 146, "RISK, IN WORDS")
	D.risk = fs(D.pRisk, 10, K.text, "LEFT")
	D.risk:SetPoint("TOPLEFT", D.pRisk, "TOPLEFT", 12, -26)
	D.risk:SetWidth(424)
	D.risk:SetWordWrap(true)
	D.risk:SetMaxLines(10)
	D.risk:SetJustifyV("TOP")
	D.pStress = panel(D, 454, 266, 282, 146, "IF IT GOES WRONG")
	D.stress = {}
	for i = 1, 5 do
		local f = fs(D.pStress, 10, K.text, "LEFT")
		f:SetPoint("TOPLEFT", D.pStress, "TOPLEFT", 12, -26 - (i - 1) * 23)
		f:SetWidth(260)
		f:SetWordWrap(true)
		f:SetMaxLines(2)
		f:SetJustifyV("TOP")
		D.stress[i] = f
	end
end

local function buildReset(page)
	local P = { depth = {} }
	local st = TK.uiState("reset")
	P.head = TK.header(page, "Reset finder", "reset")

	-- the list view
	local L = CreateFrame("Frame", nil, page)
	L:SetAllPoints(page)
	P.L = L
	TK.label(L, "VIEW", 0, 20)
	P.modes = {}
	local x = 0
	for _, m in ipairs(MODES) do
		local key = m[1]
		local b = button(L, m[2], m[3], 22, function()
			TK.call("Setting", "resetMode", key)
			P.cache = nil
			UI.Refresh(true)
		end, nil, "reset:" .. key)
		b:SetPoint("TOPLEFT", L, "TOPLEFT", x, -32)
		P.modes[key] = b
		x = x + m[3] + 6
	end
	local function commitBudget()
		local t = trim(P.eBudget:GetText())
		if t == "" then
			st.budget = nil
			P.eBudget:Mark(false)
		else
			local v = TK.parseMoney(t)
			if v and v > 0 then st.budget = v; P.eBudget:Mark(false) else P.eBudget:Mark(true) end
		end
		UI.Refresh(true)
	end
	P.eBudget = TK.field(L, "BUDGET PER ITEM", 300, 20, 130, "all your gold", "reset:budget", commitBudget)
	P.budgetNote = fs(L, 10, K.muted, "LEFT")
	P.budgetNote:SetPoint("TOPLEFT", L, "TOPLEFT", 440, -36)
	P.budgetNote:SetWidth(170)
	P.live = button(L, "Live: off", 110, 22, function()
		local s = TK.call("ResetLiveState")
		local r = TK.call("ResetLiveSet", not (type(s) == "table" and s.on))
		if type(r) == "table" and r.ok == false then ns.Print(r.reason or "") end
		UI.Refresh(true)
	end, true, "reset:live")
	P.live:SetPoint("TOPRIGHT", L, "TOPRIGHT", 0, -32)
	TK.label(L, "KIND", 0, 66)
	P.scopes = {}
	x = 40
	for _, s in ipairs(SCOPES) do
		local key = s[1]
		local b = button(L, s[2], s[3], 22, function()
			st.scope = key
			UI.Refresh(true)
		end, nil, "reset:scope_" .. key)
		b:SetPoint("TOPLEFT", L, "TOPLEFT", x, -60)
		P.scopes[key] = b
		x = x + s[3] + 6
	end
	P.demands = {}
	local dx = 736
	for i = #DEMANDS, 1, -1 do
		local d = DEMANDS[i]
		dx = dx - d[3]
		local key = d[1]
		local b = button(L, d[2], d[3], 22, function()
			st.demand = key
			UI.Refresh(true)
		end, nil, "reset:demand_" .. key)
		b:SetPoint("TOPLEFT", L, "TOPLEFT", dx, -60)
		P.demands[key] = b
		dx = dx - 6
	end
	TK.label(L, "SORT", 0, 94)
	P.sorts = {}
	for _, sdef in ipairs(SORTS) do
		local key = sdef[1]
		local b = button(L, sdef[2], sdef[3], 22, function()
			st.sort = key
			UI.Refresh(true)
		end, nil, "reset:sort_" .. key)
		b:SetPoint("TOPLEFT", L, "TOPLEFT", 34, -88)
		P.sorts[key] = b
	end
	P.list = newList(L, 736, 258, 22, {
		fill = function(row, it)
			row:SetAlpha(1)
			if it.header then
				row.id = nil
				row.icon:Hide()
				row.name:SetText(paint(it.tier == 1 and K.dim or K.gold, it.label) .. paint(K.dim, "   " .. commas(it.count)))
				for k = 1, 8 do row.c[k]:SetText("") end
				row.chip:Hide()
				row.tint = { 1, 1, 1, 0.06 }
				return
			end
			setItem(row, it.id)
			row.icon:Show()
			row.chip:Show()
			local c, custom = chosen(P, it)
			local unproven = it.rank.tier == 1
			row.tint = nil
			if unproven then
				row:SetAlpha(0.62)
				row.tint = { 0.5, 0.52, 0.6, 0.07 }
			end
			if it.rank.suspect then row.name:SetText(Kit.itemLabel(it.id) .. paint(K.dim, "  looks stale")) end
			row.c[1]:SetText(paint(K.muted, "x" .. commas(floor(c.units + 0.5))))
			row.c[2]:SetText(TK.short(c.cost))
			row.c[3]:SetText(TK.short(c.relist) .. (custom and paint(K.gold, "*") or ""))
			row.c[4]:SetText(TK.signed(c.profitFull))
			row.c[5]:SetText(TK.signed(c.profitExpected))
			row.c[6]:SetText(TK.pct(c.roi))
			row.c[7]:SetText(paint(EVID_COL[it.rank.evidence], it.rank.evidence))
			local vol = ns.Data and ns.Data.FormatPerDay and ns.Data.FormatPerDay(perDayOf(it.id))
			row.c[8]:SetText(vol and paint(K.text, vol) or paint(K.dim, "-"))
			local g = c.risk.grade
			row.chip:Set(string.upper(g), RISK_COL[g] or K.muted)
		end,
		buyOf = function(it)
			if it.header then return nil end
			local line = TK.call("ResetBuyLine", it.id, chosen(P, it), "through")
			if type(line) ~= "table" then return nil end
			return { title = "Reset: " .. Kit.itemLabel(it.id) .. " (up through)", source = "reset", lines = { line } }
		end,
		onClick = function(row, it, button)
			if it.header then return end
			if button == "RightButton" then Kit.toggleWatch(it.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(it.id)
			else
				P.sel = it.id
				UI.Refresh(true)
			end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", L, "TOPLEFT", 0, -124)
	P.list:SetLayout(LAYOUT)
	P.foot = TK.footer(L, 390, 24)
	P.f1 = fs(P.foot, 10, K.text, "LEFT")
	P.f1:SetPoint("LEFT", P.foot, "LEFT", 12, 0)
	P.f1:SetWidth(712)
	buildDetail(P, page)
	return P
end

---------------------------------------------------------------------------
-- paint
---------------------------------------------------------------------------

local function ladderMark(P, row, c, custom)
	if custom and P.depth[row.id] == c.level then return paint(K.gold, "YOUR PICK") end
	if row.best == c and row.bestRoi == c then return paint(K.gold, "SUGGESTED") end
	if row.best == c then return paint(K.gold, "SUGGESTED") end
	if row.bestRoi == c then return paint(K.blue, "BEST RETURN") end
	return ""
end

local function paintDetail(P, row, res, mode)
	local D = P.D
	local c, custom = chosen(P, row)
	local _, _, _, icon = Kit.itemInfo(row.id)
	D.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
	D.name:SetText(Kit.itemLabel(row.id))
	D.chipRisk:Set(string.upper(c.risk.grade) .. " RISK", RISK_COL[c.risk.grade] or K.muted)
	D.chipRisk:SetWidth(84)
	D.chipEvid:Set(string.upper(row.rank.evidence), EVID_COL[row.rank.evidence])
	D.chipEvid:SetWidth(84)
	D.msg:SetText("")
	local live = TK.call("ResetLiveState")
	local watching = type(live) == "table" and live.on and live.focus == row.id
	if D.liveItem then
		D.liveItem.label:SetText(watching and "Watching" or "Watch live")
		D.liveItem:SetActive(watching and true or false)
	end
	if watching and live.unit then
		D.msg:SetTextColor(K.green[1], K.green[2], K.green[3], 1)
		D.msg:SetText("Watching this reset at " .. TK.plainMoney(live.unit) .. ". A cheaper listing is said in chat.")
	end
	local noWatch = not (ns.Watch and ns.Watch.Add)
	D.watch:SetWhy(noWatch, "nowatch")
	local b, h = row.book, row.history
	D.sum:SetText(format("Book: %s units in %s auctions; cheapest %s, market price %s. %s recorded day%s; new supply %s. Sell-through: %s (%d scan pair%s over about %d hours).",
		commas(b.units), commas(b.auctions), Kit.money(b.cheapest), b.market and Kit.money(b.market) or "unknown", h.days, h.days == 1 and "" or "s",
		h.supplyKnown and format("about %s units a day", commas(floor((h.supplyPerDay or 0) + 0.5))) or "not known",
		row.evidence.grade == "none" and "none" or row.evidence.grade, row.evidence.pairs, row.evidence.pairs == 1 and "" or "s", floor(row.evidence.hours + 0.5))
		.. " Volume: " .. ((ns.Data and ns.Data.FormatPerDay and ns.Data.FormatPerDay(perDayOf(row.id))) or "none") .. ".")
	-- the ladder
	for i = 1, LADDER_ROWS do
		local r, lv = D.rows[i], row.levels[i]
		if lv then
			r.row, r.cand = row, lv
			local isChosen = lv == c
			local dim = (not lv.passes) or (not lv.affordable)
			local mark = ladderMark(P, row, lv, custom)
			if mark == "" and not lv.affordable then mark = paint(K.dim, "over budget")
			elseif mark == "" and not lv.passes then mark = paint(K.dim, "outside view") end
			r.t.mark:SetText(mark)
			r.t.up:SetText(TK.short(lv.lastClearedPrice))
			r.t.units:SetText(paint(K.muted, "x" .. commas(floor(lv.units + 0.5))))
			r.t.cost:SetText(TK.short(lv.cost))
			r.t.relist:SetText(TK.short(lv.relist))
			r.t.full:SetText(TK.signed(lv.profitFull))
			r.t.exp:SetText(TK.signed(lv.profitExpected))
			r.t.roi:SetText(TK.pct(lv.roi))
			r.t.sells:SetText(paint(lv.soldModeled and K.text or K.dim, format("%d%%", floor(lv.soldFraction * 100 + 0.5)) .. (lv.soldModeled and "" or "?")))
			local g = lv.risk.grade
			r.chip:Set(string.upper(g), RISK_COL[g] or K.muted)
			r.paintBg = function(self)
				if isChosen then self.bg:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 0.10)
				elseif i % 2 == 0 then self.bg:SetColorTexture(1, 1, 1, 0.025)
				else self.bg:SetColorTexture(1, 1, 1, 0) end
			end
			r:paintBg()
			if isChosen then r.bar:Show() else r.bar:Hide() end
			r:SetAlpha(dim and 0.6 or 1)
			r:Show()
		else
			r.row, r.cand, r.paintBg = nil, nil, nil
			r.bar:Hide()
			r:Hide()
		end
	end
	-- the risk in words
	local lines = {}
	lines[#lines + 1] = paint(RISK_COL[c.risk.grade] or K.text, string.upper(c.risk.grade) .. " RISK") .. paint(K.muted, format("  (%d point%s) for clearing to level %d:", c.risk.points, c.risk.points == 1 and "" or "s", c.level))
	for _, why in ipairs(c.risk.reasons) do lines[#lines + 1] = "- " .. why end
	lines[#lines + 1] = paint(K.gold, "RANKING") .. paint(K.muted, format("  (%s): expected profit x evidence weight x plausibility", string.upper(row.rank.evidence)))
	for _, why in ipairs(row.rank.why) do lines[#lines + 1] = "- " .. why end
	D.risk:SetText(table.concat(lines, "\n"))
	-- stress and break-even
	local s = D.stress
	s[1]:SetText(paint(K.muted, "If only half that share sells: ") .. TK.signed(c.profitStress))
	if c.breakEvenFraction then
		s[2]:SetText(paint(K.muted, "Break-even: ") .. format("%d%% of the stock must sell at the re-list price; the rest sells at the old floor.", floor(c.breakEvenFraction * 100 + 0.5)))
	else
		s[2]:SetText(paint(K.red, "It never breaks even: ") .. paint(K.muted, "even if everything sold at the re-list price it would not cover the cost."))
	end
	s[3]:SetText(paint(K.muted, "Sells before an undercut: ") .. format("about %d%% (%s).", floor(c.soldFraction * 100 + 0.5), c.soldModeled and "from measured sales" or "an assumption of the view"))
	s[4]:SetText(paint(K.muted, "Time: ") .. (c.hoursToSell and ("all sold in about " .. (TK.eta(c.hoursToSell) or "?")) or "no sell-time estimate")
		.. (c.hoursToUndercut and (", floor undercut after about " .. (TK.eta(c.hoursToUndercut) or "?")) or "") .. ".")
	s[5]:SetText(paint(K.muted, "Deposit for the re-list: ") .. Kit.money(c.deposit) .. (c.depositExact and "" or " (an estimate)") .. paint(K.muted, "; lost on what does not sell."))
end

local function paintReset()
	local P = UI.PageOf("reset")
	local st = TK.uiState("reset")
	local res, mode = results(P, st)
	local scope, demand, sortKey = viewOf(st)
	for _, m in ipairs(MODES) do P.modes[m[1]]:SetActive(m[1] == mode) end
	for _, s in ipairs(SCOPES) do P.scopes[s[1]]:SetActive(s[1] == scope) end
	for _, d in ipairs(DEMANDS) do P.demands[d[1]]:SetActive(d[1] == demand) end
	local allow, sx = {}, 34
	for _, k in ipairs(SORT_FOR[scope]) do allow[k] = true end
	for _, sdef in ipairs(SORTS) do
		local b = P.sorts[sdef[1]]
		if allow[sdef[1]] then
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", P.L, "TOPLEFT", sx, -88)
			b:Show()
			b:SetActive(sdef[1] == sortKey)
			sx = sx + sdef[3] + 5
		else
			b:Hide()
		end
	end
	P.eBudget:Sync(st.budget and TK.plainMoney(st.budget) or "")
	local live = TK.call("ResetLiveState")
	if P.live then
		local on = type(live) == "table" and live.on
		P.live.label:SetText(on and "Live: on" or "Live: off")
		P.live:SetActive(on and true or false)
	end
	if st.budget then
		P.budgetNote:SetText("Depths costing more than this are marked over budget.")
	else
		P.budgetNote:SetText("Default: all the gold you carry" .. (type(res) == "table" and res.budget and (" (" .. TK.plainMoney(res.budget) .. ")") or "") .. ".")
	end
	local ok = type(res) == "table" and res.ok
	local rows = ok and res.rows or {}
	local viewKey = sortKey .. "|" .. scope .. "|" .. demand
	-- the list, in the chosen order (cached for one result and one order)
	if ok then
		if not P.cache or P.cache.res ~= res or P.cache.key ~= viewKey then
			local shown, byId = {}, {}
			for _, r in ipairs(rows) do
				byId[r.id] = r
				if keepRow(r, scope, demand) then shown[#shown + 1] = r end
			end
			P.cache = { res = res, key = viewKey, items = buildItems(shown, sortKey), byId = byId, shown = #shown }
		end
	else
		P.cache = nil
	end
	local selRow = ok and P.sel and P.cache.byId[P.sel] or nil
	if P.sel and not selRow then P.sel = nil end
	P.selRow = selRow
	if selRow then
		P.L:Hide()
		P.D:Show()
		paintDetail(P, selRow, res, mode)
	else
		P.D:Hide()
		P.L:Show()
		if ok and P.cache and #P.cache.items > 0 then
			P.list:SetEmpty("", "")
		elseif ok and #rows > 0 then
			P.list:SetEmpty("Nothing in this tab", "Moving hides items with no measured sales, and weak evidence under one a day. Any evidence shows them. Another tab may hold the rest.")
		else
			local title, sentence = TK.emptyText("reset", res)
			if ok and mode ~= "aggressive" then
				sentence = sentence .. "\nThe aggressive view lists candidates without evidence too, ranked after the evidence-backed ones."
			end
			P.list:SetEmpty(title, sentence)
		end
		P.list:SetItems(ok and P.cache.items or {})
	end
	-- status and footer
	if ok then
		local n = { 0, 0, 0 }
		for _, r in ipairs(rows) do n[r.rank.tier] = n[r.rank.tier] + 1 end
		local shown = P.cache and P.cache.shown or 0
		P.head.status:SetText(format("%s view, %s of %s shown, scan %s old", mode, commas(shown), commas(#rows), TK.ageH(res.scanAgeH)))
		P.f1:SetText(format("%s of %s shown on %s. Before the filter: %s backed, %s partly backed, %s unproven. %s thin books examined; %s had no workable depth, %s fit only another view, %s over budget.",
			commas(shown), commas(#rows), scope, commas(n[3]), commas(n[2]), commas(n[1]), commas(res.examined), commas(res.skipped.noCandidate), commas(res.skipped.mode), commas(res.skipped.overBudget)))
	else
		P.head.status:SetText(type(res) == "table" and res.reason and paint(K.gold, res.reason) or "")
		P.f1:SetText(paint(K.muted, "No candidates to count."))
	end
end

UI.RegisterPage("reset", { build = buildReset, paint = paintReset })

-- Open the Resets page on an item (used by the item card)
function UI.ShowReset(id)
	local P = UI.PageOf("reset")
	if not P then
		UI.Show("reset")
		P = UI.PageOf("reset")
	end
	if P then P.sel = tonumber(id) end
	UI.Show("reset")
end
