local ADDON, ns = ... -- luacheck: ignore ADDON

-- UICraft.lua -- Craft profit and Portfolio.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, button, panel = Kit.K, Kit.paint, Kit.fs, Kit.button, Kit.panel
local newList, setItem, commas = Kit.newList, Kit.setItem, Kit.commas
local floor = math.floor
local format = string.format

local CRAFT_LIMIT = 5000

local CRAFT_LAYOUT = {
	cols = {
		{ right = 430, w = 80, head = "COST", help = "craft:col:cost" },
		{ right = 342, w = 80, head = "SELLS FOR", help = "craft:col:sale" },
		{ right = 254, w = 80, head = "PROFIT", help = "craft:col:profit" },
		{ right = 196, w = 50, head = "RETURN", help = "craft:col:roi" },
		{ right = 118, w = 70, head = "FLAGS", help = "craft:col:flags", align = "LEFT" },
	},
	chip = { right = 4, w = 64, head = "KNOWN", help = "craft:col:known" },
}

local function profName(row)
	if row.professionName and row.professionName ~= "" then return row.professionName end
	if row.profession then return "Profession " .. tostring(row.profession) end
	return "Other"
end

local function flagText(flags)
	flags = flags or {}
	local t = {}
	if flags.approx then t[#t + 1] = paint(K.gold, "approx") end
	if flags.thin then t[#t + 1] = paint(K.muted, "thin") end
	if flags.noBook then t[#t + 1] = paint(K.dim, "no book") end
	if flags.vendorBetter then t[#t + 1] = paint(K.blue, "vendor") end
	if #t == 0 then return paint(K.dim, "-") end
	return table.concat(t, " ")
end

local function sourceLine(providers)
	if type(providers) ~= "table" or #providers == 0 then return "No recipe source is registered." end
	local parts = {}
	for _, p in ipairs(providers) do
		parts[#parts + 1] = string.format("%s (%s)", p.name or "?", commas(p.recipes or 0))
	end
	return "Recipes from " .. table.concat(parts, ", ")
end

---------------------------------------------------------------------------
-- Craft profit
---------------------------------------------------------------------------

local function buildCraft(page)
	local P = {}
	local st = TK.uiState("craft")
	P.head = TK.header(page, "Craft profit", "craft")
	P.bProf = button(page, "All professions", 150, 22, function()
		st.prof = (st.prof or 0) + 1
		UI.Refresh(true)
	end, nil, "craft:profession")
	P.bProf:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -26)
	P.bKnown = button(page, "Known only", 100, 22, function()
		st.known = not st.known
		UI.Refresh(true)
	end, nil, "craft:known")
	P.bKnown:SetPoint("LEFT", P.bProf, "RIGHT", 6, 0)
	P.bNow = button(page, "Profitable now", 120, 22, function()
		st.now = not st.now
		UI.Refresh(true)
	end, nil, "craft:profitable")
	P.bNow:SetPoint("LEFT", P.bKnown, "RIGHT", 6, 0)
	P.list = newList(page, 736, 220, 22, {
		fill = function(row, r)
			setItem(row, r.out)
			if r.id == TK.uiState("craft").sel then
				row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.10 }
			elseif r.profitableNow then
				row.tint = { K.green[1], K.green[2], K.green[3], 0.07 }
			else
				row.tint = nil
			end
			local name = Kit.itemLabel(r.out)
			if (r.outQty or 1) > 1 then name = name .. paint(K.dim, " x" .. r.outQty) end
			row.name:SetText(name)
			row.c[1]:SetText(TK.short(r.cost))
			row.c[2]:SetText(r.salePrice and TK.short(r.salePrice) or paint(K.dim, "-"))
			row.c[3]:SetText(r.profit and TK.signed(r.profit) or paint(K.dim, "-"))
			row.c[4]:SetText(TK.pct(r.roi))
			row.c[5]:SetText(flagText(r.flags))
			if r.known == true then row.chip:Set("KNOWN", K.gold)
			elseif r.known == false then row.chip:Set("NOT", K.dim)
			else row.chip:Set("-", K.dim) end
		end,
		buyOf = function(r) return { recipe = r.id, packs = 1, title = "Craft: " .. Kit.itemLabel(r.out), source = "craft" } end,
		onClick = function(_, r, button)
			if button == "RightButton" then Kit.toggleWatch(r.out)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(r.out)
			else
				st.sel = r.id
				UI.Refresh(true)
			end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -56)
	P.list:SetLayout(CRAFT_LAYOUT)
	P.detail = panel(page, 0, 284, 736, 102)
	P.dTitle = fs(P.detail, 12, K.text, "LEFT")
	P.dTitle:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12, -8)
	P.dTitle:SetWidth(520)
	P.dOpen = button(P.detail, "Item", 54, 20, function()
		local row = P.selRow
		if row then UI.ShowItem(row.out) end
	end, nil, "ui:watch_open")
	P.dOpen:SetPoint("TOPRIGHT", P.detail, "TOPRIGHT", -8, -8)
	P.dBuy = button(P.detail, "Buy materials", 110, 20, function()
		local row = P.selRow
		if row and UI.BuyRecipe then UI.BuyRecipe(row.id, 1, "Craft: " .. Kit.itemLabel(row.out), "craft") end
	end, true, "buy:open")
	P.dBuy:SetPoint("RIGHT", P.dOpen, "LEFT", -6, 0)
	P.mats = {}
	for i = 1, 4 do
		local f = fs(P.detail, 10, K.muted, "LEFT")
		f:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12 + ((i - 1) % 2) * 360, -30 - floor((i - 1) / 2) * 32)
		f:SetWidth(344)
		f:SetWordWrap(true)
		f:SetMaxLines(2)
		f:SetJustifyV("TOP")
		P.mats[i] = f
	end
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -392)
	P.foot:SetWidth(730)
	return P
end

local function paintCraft()
	local P = UI.PageOf("craft")
	local st = TK.uiState("craft")
	P.bKnown:SetActive(st.known and true or false)
	P.bNow:SetActive(st.now and true or false)
	local res = TK.call("Craft", { limit = CRAFT_LIMIT })
	local all = type(res) == "table" and res.ok and res.rows or {}
	local names, seen = {}, {}
	for _, r in ipairs(all) do
		local n = profName(r)
		if not seen[n] then seen[n] = true; names[#names + 1] = n end
	end
	table.sort(names)
	local idx = st.prof or 0
	if idx > #names then idx = 0; st.prof = 0 end
	local want = idx > 0 and names[idx] or nil
	P.bProf.label:SetText(want or "All professions")
	local rows = {}
	for _, r in ipairs(all) do
		local ok = true
		if st.known and r.known ~= true then ok = false end
		if st.now and not r.profitableNow then ok = false end
		if want and profName(r) ~= want then ok = false end
		if ok then rows[#rows + 1] = r end
	end
	local sel
	for _, r in ipairs(rows) do if r.id == st.sel then sel = r end end
	if not sel then st.sel = rows[1] and rows[1].id; sel = rows[1] end
	P.selRow = sel
	P.list.selectedId = sel and sel.out or nil
	if type(res) ~= "table" or not res.ok or #rows == 0 then
		local shown = res
		if type(res) == "table" and res.ok then
			shown = { ok = true, note = "Nothing matches these filters. " .. (res.note or "") }
		end
		local title, sentence = TK.emptyText("craft", shown)
		P.list:SetEmpty(title, sentence)
	else
		P.list:SetEmpty("", "")
	end
	P.list:SetItems(rows)
	if sel then
		P.dTitle:SetText(profName(sel) .. "  -  " .. Kit.itemLabel(sel.out) .. ((sel.outQty or 1) > 1 and (" x" .. sel.outQty) or ""))
		P.dOpen:SetWhy(false)
		P.dBuy:SetWhy(false)
		local regs = sel.reagents or {}
		for i = 1, 4 do
			local rg = regs[i]
			local f = P.mats[i]
			if rg then
				local where = rg.source == "vendor" and "vendor" or (rg.source == "ah" and "auction" or (rg.source or "no price"))
				if rg.approx then where = where .. ", approx" end
				f:SetText(paint(K.text, "x" .. rg.qty .. " " .. Kit.itemLabel(rg.id)) .. "  " .. (rg.cost and TK.short(rg.cost) or paint(K.gold, "no price")) .. paint(K.dim, "  " .. where))
			else
				f:SetText("")
			end
		end
		if #regs > 4 then
			P.mats[4]:SetText((P.mats[4]:GetText() or "") .. paint(K.dim, "  +" .. (#regs - 4) .. " more"))
		end
	else
		P.dTitle:SetText(paint(K.muted, "No recipe selected"))
		P.dOpen:SetWhy(true, "noitem")
		P.dBuy:SetWhy(true, "nobasket")
		for i = 1, 4 do P.mats[i]:SetText("") end
	end
	if type(res) == "table" and res.ok then
		P.head.status:SetText(format("%s priced, %s profitable now", commas(res.total or #all), commas(res.profitableNow or 0)))
		P.foot:SetText(sourceLine(res.providers) .. "  " .. commas(res.incomplete or 0) .. " skipped for a missing price. Prices move; check the auction house before buying materials.")
	else
		P.head.status:SetText(type(res) == "table" and res.reason and paint(K.gold, res.reason) or "")
		P.foot:SetText("")
	end
end

UI.RegisterPage("craft", { build = buildCraft, paint = paintCraft })

---------------------------------------------------------------------------
-- Portfolio
---------------------------------------------------------------------------

local function moneyLine(label, c)
	return paint(K.muted, label .. " ") .. Kit.money(c)
end

local function changeLine(label, c)
	if not c then return paint(K.dim, label .. "  -") end
	return paint(K.muted, label .. " ") .. TK.signed(c.delta) .. "  " .. TK.pct(c.pct)
end

local function realisedLine(label, b)
	if not b then return "" end
	local rate = b.sellRate and format("%.0f%% sold of those that resolved", b.sellRate * 100) or "no resolved auctions"
	return string.format("%s: posted %d, sold %d (%s), gone %d, %s", label, b.posted or 0, b.sold or 0, Kit.money(b.soldNet), b.gone or 0, rate)
end

local function buildPortfolio(page)
	local P = {}
	P.head = TK.header(page, "Portfolio", "portfolio")
	P.record = button(page, "Save a point now", 140, 22, function()
		local pt = TK.call("PortfolioRecord", true)
		P.msg:SetText(pt and paint(K.green, "Saved " .. Kit.money(pt.total) .. ".") or paint(K.gold, "Nothing to save yet."))
		UI.Refresh(true)
	end, true, "portfolio:record")
	P.record:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -22)
	P.msg = fs(page, 10, K.muted, "RIGHT")
	P.msg:SetPoint("RIGHT", P.record, "LEFT", -8, 0)
	P.msg:SetWidth(280)
	P.chart = Kit.newChart(page, 736, 168, 48, true)
	P.chart:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -52)
	P.empty = TK.emptyBlock(page)
	P.cells = {}
	local labels = { "GOLD", "BAGS", "AUCTIONS", "SOLD, UNCOLLECTED" }
	for i, lab in ipairs(labels) do
		local x = (i - 1) * 184
		local box = panel(page, x, 228, 178, 52)
		local h = fs(box, 9, K.dim, "LEFT")
		h:SetPoint("TOPLEFT", box, "TOPLEFT", 10, -8)
		h:SetText(lab)
		local v = fs(box, 14, K.text, "LEFT")
		v:SetPoint("TOPLEFT", box, "TOPLEFT", 10, -24)
		v:SetWidth(158)
		P.cells[i] = v
	end
	P.chg = fs(page, 11, K.text, "LEFT")
	P.chg:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -288)
	P.chg:SetWidth(730)
	P.real = {}
	for i = 1, 3 do
		local f = fs(page, 10, K.muted, "LEFT")
		f:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -312 - (i - 1) * 16)
		f:SetWidth(730)
		P.real[i] = f
	end
	P.note = fs(page, 10, K.dim, "LEFT")
	P.note:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -368)
	P.note:SetWidth(730)
	P.note:SetWordWrap(true)
	P.note:SetMaxLines(2)
	P.note:SetText("Values are estimates from your scanned prices after the 5% cut, not what you will receive. GONE mixes expired and cancelled auctions.")
	return P
end

local function paintPortfolio()
	local P = UI.PageOf("portfolio")
	local r = TK.call("Portfolio")
	local ok = type(r) == "table" and r.ok
	if not ok then
		P.chart:Hide()
		for i = 1, 4 do P.cells[i]:SetText(paint(K.dim, "-")) end
		P.chg:SetText("")
		for i = 1, 3 do P.real[i]:SetText("") end
		local title, sentence = TK.emptyText("portfolio", r)
		P.empty:Fill(title, sentence)
		P.head.status:SetText(type(r) == "table" and r.reason and paint(K.gold, r.reason) or "")
		P.record:SetWhy(true, type(r) == "table" and r.reasonKey or "noscan")
		return
	end
	P.record:SetWhy(false)
	P.empty:Hide()
	P.chart:Show()
	local now = r.now
	P.cells[1]:SetText(Kit.money(now.gold))
	P.cells[2]:SetText(Kit.money(now.bag))
	P.cells[3]:SetText(Kit.money(now.auc))
	P.cells[4]:SetText(Kit.money(now.sold))
	local series = r.series or {}
	local points = {}
	for _, p in ipairs(series) do
		points[#points + 1] = { top = p.total or 0, tip = { Kit.ago(p.t), moneyLine("Total", p.total), moneyLine("Bags", p.bag), moneyLine("Auctions", p.auc) } }
	end
	if #points == 0 then
		points[1] = { top = now.total or 0, tip = { "Now", moneyLine("Total", now.total) } }
	end
	P.chart:Set(points, { xFirst = series[1] and Kit.ago(series[1].t) or "now", xLast = "now" })
	if r.change then
		P.chg:SetText(changeLine("Day", r.change.d1) .. "     " .. changeLine("Week", r.change.d7))
	else
		P.chg:SetText(paint(K.gold, r.changeReason or "Needs two scan-days."))
	end
	local re = r.realised or {}
	P.real[1]:SetText(realisedLine("All time", re.all))
	P.real[2]:SetText(realisedLine("7 days", re.d7))
	P.real[3]:SetText(realisedLine("30 days", re.d30))
	P.head.status:SetText(moneyLine("", now.total) .. paint(K.dim, "  " .. commas(#series) .. " saved point" .. (#series == 1 and "" or "s")))
end

UI.RegisterPage("portfolio", { build = buildPortfolio, paint = paintPortfolio })
