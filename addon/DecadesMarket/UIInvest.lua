local ADDON, ns = ... -- luacheck: ignore ADDON

-- UIInvest.lua -- the Invest page. Rising items, split into buys and setups to leave alone.
-- Buying goes through the Buy panel. The maths are Tools.Invest.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, button, fs = Kit.K, Kit.paint, Kit.button, Kit.fs
local newChip, newList, setItem, trim = Kit.newChip, Kit.newList, Kit.setItem, Kit.trim

local TIMELINES = { { "all", "All", 48 }, { "short", "Short", 58 }, { "medium", "Medium", 70 }, { "long", "Long", 54 } }
local SORTS = { { "gain", "Most gain", 84 }, { "sure", "Surest", 64 }, { "soon", "Soonest", 72 } }
local CONF_COL = { high = K.gold, medium = K.blue, low = K.muted, guess = K.dim }
local VERDICT_WORD = { organic = "DEMAND", unproven = "UNPROVEN", pump = "PUMP", wall = "WALL", jump = "JUMP" }

local LAYOUT = {
	cols = {
		{ right = 468, w = 140, head = "BUY", help = "invest:col:buy" },
		{ right = 348, w = 80, head = "TARGET", help = "invest:col:target" },
		{ right = 258, w = 70, head = "GAIN", help = "invest:col:gain" },
		{ right = 178, w = 64, head = "WHEN", help = "invest:col:when" },
		{ right = 110, w = 54, head = "VOL", help = "invest:col:vol" },
	},
	chip = { right = 4, w = 84, head = "READ", help = "invest:col:sure" },
}

local function itemsOf(res, showSetups)
	local items = {}
	if type(res) ~= "table" or not res.ok then return items end
	for _, r in ipairs(res.rows or {}) do items[#items + 1] = r end
	if showSetups and res.setups and #res.setups > 0 then
		items[#items + 1] = { header = true, label = "RISING, NOT ON REAL DEMAND  -  don't buy" }
		for _, r in ipairs(res.setups) do items[#items + 1] = r end
	end
	return items
end

local function buildInvest(page)
	local P = {}
	local st = TK.uiState("invest")
	P.head = TK.header(page, "Invest", "invest")
	local L = CreateFrame("Frame", nil, page)
	L:SetAllPoints(page)
	P.L = L
	TK.label(L, "HOLD", 0, 20)
	P.times = {}
	local x = 40
	for _, t in ipairs(TIMELINES) do
		local key = t[1]
		local b = button(L, t[2], t[3], 22, function()
			st.timeline = key
			P.cache = nil
			UI.Refresh(true)
		end, nil, "invest:" .. key)
		b:SetPoint("TOPLEFT", L, "TOPLEFT", x, -14)
		P.times[key] = b
		x = x + t[3] + 4
	end
	P.sorts = {}
	x = 290
	for _, s in ipairs(SORTS) do
		local key = s[1]
		local b = button(L, s[2], s[3], 22, function()
			st.sort = key
			P.cache = nil
			UI.Refresh(true)
		end, nil, "invest:sort_" .. key)
		b:SetPoint("TOPLEFT", L, "TOPLEFT", x, -14)
		P.sorts[key] = b
		x = x + s[3] + 4
	end
	local function commitBudget()
		local t = trim(P.eBudget:GetText())
		if t == "" then st.budget = nil; P.eBudget:Mark(false)
		else
			local v = TK.parseMoney(t)
			if v and v > 0 then st.budget = v; P.eBudget:Mark(false) else P.eBudget:Mark(true) end
		end
		P.cache = nil
		UI.Refresh(true)
	end
	P.eBudget = TK.field(L, "BUDGET PER IDEA", 0, 48, 140, "no limit", "invest:budget", commitBudget)
	P.setups = button(L, "Show setups", 100, 22, function()
		st.setups = not st.setups
		UI.Refresh(true)
	end, nil, "invest:setups")
	P.setups:SetPoint("TOPLEFT", L, "TOPLEFT", 160, -42)
	P.list = newList(L, 736, 280, 22, {
		fill = function(row, it)
			if it.header then
				row.id = nil
				row.icon:Hide()
				row.name:SetText(paint(K.red, it.label))
				for k = 1, 5 do row.c[k]:SetText("") end
				row.chip:Hide()
				row.tint = { 0.6, 0.2, 0.2, 0.08 }
				return
			end
			setItem(row, it.id)
			row.icon:Show()
			row.chip:Show()
			row.tint = nil
			local buy
			if it.watch then buy = paint(K.gold, "Watch for " .. TK.short(it.cap))
			elseif it.worth then buy = paint(K.text, "x" .. it.qty .. "  at " .. TK.short(it.cap))
			else buy = paint(K.dim, "no buy") end
			local bad = it.verdict ~= "organic" and it.verdict ~= "unproven"
			row.c[1]:SetText(bad and paint(K.dim, "don't buy") or buy)
			row.c[2]:SetText(TK.short(it.target))
			row.c[3]:SetText(it.worth and TK.signed(it.gain) or paint(K.dim, "-"))
			row.c[4]:SetText(paint(K.muted, it.timeline == "none" and "" or it.timeline))
			local vol = ns.Data and ns.Data.FormatPerDay and ns.Data.FormatPerDay(it.perDay)
			if not vol and ns.Data and ns.Data.VolumeText then vol = ns.Data.VolumeText(it.id) end
			row.c[5]:SetText(vol and paint(K.text, vol) or paint(K.dim, "-"))
			row.chip:Set(VERDICT_WORD[it.verdict] or "?", bad and K.red or (CONF_COL[it.conf] or K.muted))
		end,
		buyOf = function(it)
			if it.header then return nil end
			local line = TK.call("InvestBuyLine", it)
			if type(line) ~= "table" then return nil end
			return { title = "Invest: " .. Kit.itemLabel(it.id), source = "invest", lines = { line } }
		end,
		onClick = function(row, it, button)
			if it.header then return end
			if button == "RightButton" then Kit.toggleWatch(it.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(it.id)
			else P.sel = it.id; UI.Refresh(true) end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", L, "TOPLEFT", 0, -78)
	P.list:SetLayout(LAYOUT)
	P.foot = TK.footer(L, 390, 24)
	P.f1 = fs(P.foot, 10, K.text, "LEFT")
	P.f1:SetPoint("LEFT", P.foot, "LEFT", 12, 0)
	P.f1:SetWidth(712)

	local D = CreateFrame("Frame", nil, page)
	D:SetAllPoints(page)
	D:Hide()
	P.D = D
	D.back = button(D, "< Back", 80, 22, function() P.sel = nil; UI.Refresh(true) end, nil, "invest:back")
	D.back:SetPoint("TOPLEFT", D, "TOPLEFT", 0, 0)
	D.item = button(D, "Item card", 80, 22, function() if P.sel then UI.ShowItem(P.sel) end end, nil, "invest:item")
	D.item:SetPoint("TOPRIGHT", D, "TOPRIGHT", 0, 0)
	D.watch = button(D, "Watch", 70, 22, function()
		local row = P.selRow
		if not row or not (ns.Watch and ns.Watch.Add) then return end
		ns.Watch.Add(row.id, row.cap, row.target)
		D.msg:SetText("Watching: below " .. TK.plainMoney(row.cap) .. ", and at the target " .. TK.plainMoney(row.target) .. ".")
	end, nil, "invest:watch")
	D.watch:SetPoint("RIGHT", D.item, "LEFT", -6, 0)
	D.buy = button(D, "Buy", 70, 22, function()
		local row = P.selRow
		if not row or not UI.ShowBuy then return end
		local line = TK.call("InvestBuyLine", row)
		if type(line) ~= "table" then return end
		UI.ShowBuy({ title = "Invest: " .. Kit.itemLabel(row.id), source = "invest", lines = { line } })
	end, true, "buy:open")
	D.buy:SetPoint("RIGHT", D.watch, "LEFT", -6, 0)
	D.name = fs(D, 15, K.text, "LEFT")
	D.name:SetPoint("TOPLEFT", D, "TOPLEFT", 0, -32)
	D.name:SetWidth(520)
	D.msg = fs(D, 10, K.muted, "RIGHT")
	D.msg:SetPoint("TOPRIGHT", D, "TOPRIGHT", 0, -36)
	D.msg:SetWidth(280)
	D.plan = fs(D, 12, K.text, "LEFT")
	D.plan:SetPoint("TOPLEFT", D, "TOPLEFT", 0, -58)
	D.plan:SetWidth(720)
	D.signs = fs(D, 11, K.text, "LEFT")
	D.signs:SetPoint("TOPLEFT", D, "TOPLEFT", 0, -100)
	D.signs:SetWidth(720)
	D.signs:SetWordWrap(true)
	D.signs:SetMaxLines(14)
	D.signs:SetJustifyV("TOP")
	return P
end

local function paintDetail(P, row)
	local D = P.D
	D.name:SetText(Kit.itemLabel(row.id) .. "   " .. paint(K.muted, string.upper(row.verdict or "")))
	D.msg:SetText("")
	local plan
	if row.watch then
		plan = "Nothing is listed at or under " .. TK.plainMoney(row.cap) .. ". Watch for that dip. Target " .. TK.plainMoney(row.target) .. "."
	elseif row.worth then
		plan = string.format("Buy %d at or under %s (%s). Target %s. Gain %s after the cut and the deposit, if it gets there.",
			row.qty, TK.plainMoney(row.cap), TK.plainMoney(row.cost), TK.plainMoney(row.target), TK.plainMoney(row.gain))
	else
		plan = "This rise is not a buy. " .. table.concat(row.why or {}, " ")
	end
	D.plan:SetText(plan)
	local lines = {}
	for _, s in ipairs(row.signs or {}) do
		local col = (s.state == "ok" and K.gold) or (s.state == "bad" and K.red) or K.dim
		lines[#lines + 1] = paint(col, string.upper(s.state)) .. "  " .. s.text
	end
	D.signs:SetText(table.concat(lines, "\n"))
	local noBuy = not row.worth
	D.buy:SetWhy(noBuy, nil, row.watch and "Nothing is listed cheap enough. Watch for the dip." or "This rise is not a buy.")
	D.watch:SetWhy(not (ns.Watch and ns.Watch.Add), "nowatch")
end

local function paintInvest()
	local P = UI.PageOf("invest")
	local st = TK.uiState("invest")
	local timeline = st.timeline or "all"
	local sortKey = st.sort or "gain"
	local res = TK.call("Invest", { timeline = timeline, budget = st.budget, sort = sortKey, showUnproven = false })
	for _, t in ipairs(TIMELINES) do P.times[t[1]]:SetActive(t[1] == timeline) end
	for _, s in ipairs(SORTS) do P.sorts[s[1]]:SetActive(s[1] == sortKey) end
	P.setups:SetActive(st.setups and true or false)
	P.eBudget:Sync(st.budget and TK.plainMoney(st.budget) or "")
	local ok = type(res) == "table" and res.ok
	local sel = ok and P.sel or nil
	local selRow
	if sel then
		for _, r in ipairs(res.rows or {}) do if r.id == sel then selRow = r end end
		if not selRow then for _, r in ipairs(res.setups or {}) do if r.id == sel then selRow = r end end end
	end
	if P.sel and not selRow then P.sel = nil end
	P.selRow = selRow
	if selRow then
		P.L:Hide(); P.D:Show(); paintDetail(P, selRow)
	else
		P.D:Hide(); P.L:Show()
		if ok and (#res.rows > 0 or (st.setups and #res.setups > 0)) then P.list:SetEmpty("", "")
		else
			local title, sentence = TK.emptyText("invest", res)
			P.list:SetEmpty(title, sentence)
		end
		P.list:SetItems(ok and itemsOf(res, st.setups) or {})
	end
	if ok then
		local c = res.counts or {}
		P.head.status:SetText(string.format("%d to buy  ·  %d short, %d medium, %d long", #res.rows, c.short or 0, c.medium or 0, c.long or 0))
		P.f1:SetText(string.format("%d examined. %d rises to leave alone. A buy still waits for you in the Buy panel.", res.examined or 0, #(res.setups or {})))
	else
		P.head.status:SetText(type(res) == "table" and res.reason and paint(K.gold, res.reason) or "")
		P.f1:SetText("")
	end
end

UI.RegisterPage("invest", { build = buildInvest, paint = paintInvest })
