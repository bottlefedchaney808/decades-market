local ADDON, ns = ... -- luacheck: ignore ADDON

-- UIFarm.lua -- 2.8.0: the Farming page. What pays most an hour to farm, from your scan's prices and Polestar's
-- sources (ToolsFarm.lua), and a Farm button that opens a Polestar guide to the spot.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, button, panel = Kit.K, Kit.paint, Kit.fs, Kit.button, Kit.panel
local newList, setItem, commas = Kit.newList, Kit.setItem, Kit.commas
local floor = math.floor
local format = string.format

local KINDS = { { "all", "All sources" }, { "drop", "Kills only" }, { "object", "Gathering only" } }

local FARM_LAYOUT = {
	cols = {
		{ right = 330, w = 180, head = "SOURCE", help = "farm:col:source", align = "LEFT" },
		{ right = 244, w = 80, head = "PER HOUR", help = "farm:col:hour" },
		{ right = 170, w = 70, head = "EACH", help = "farm:col:each" },
		{ right = 120, w = 46, head = "/ HOUR", help = "farm:col:rate" },
		{ right = 76, w = 40, head = "SELLS", help = "farm:col:sells" },
	},
	chip = { right = 4, w = 66, head = "KIND", help = "farm:col:kind" },
}

local function kindChip(row, src)
	if not src.available then row.chip:Set("TOO HIGH", K.red)
	elseif src.dungeon then row.chip:Set("DUNGEON", K.blue)
	elseif src.type == "object" then row.chip:Set("GATHER", K.green)
	else row.chip:Set("KILL", K.gold) end
end

local function where(src)
	return (src.label or "?") .. (src.zone and paint(K.dim, " - " .. src.zone) or "")
end

local function rate(n)
	n = tonumber(n)
	if not n then return paint(K.dim, "-") end
	if n >= 10 then return commas(floor(n + 0.5)) end
	return format("%.1f", n)
end

-- opens the guide; a refusal is said in the page's message line
local function farm(P, id, pick)
	local r = TK.call("Farm", id, pick)
	if P and P.msg then
		if r and r.ok then P.msg:SetText(paint(K.green, "Opened in Polestar."))
		else P.msg:SetText(paint(K.gold, (r and r.reason) or "Polestar could not build a guide.")) end
	end
end

local function opts(st)
	return { kind = KINDS[st.kind or 1][1], reach = not st.all, dungeons = st.dungeons and true or false }
end

local function buildFarm(page)
	local P = {}
	local st = TK.uiState("farm")
	P.head = TK.header(page, "Farming", "farm")
	P.bKind = button(page, "All sources", 130, 22, function()
		st.kind = ((st.kind or 1) % #KINDS) + 1
		UI.Refresh(true)
	end, nil, "farm:kind")
	P.bKind:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -26)
	P.bReach = button(page, "My level only", 110, 22, function()
		st.all = not st.all
		UI.Refresh(true)
	end, nil, "farm:reach")
	P.bReach:SetPoint("LEFT", P.bKind, "RIGHT", 6, 0)
	P.bDungeons = button(page, "Dungeons", 90, 22, function()
		st.dungeons = not st.dungeons
		UI.Refresh(true)
	end, nil, "farm:dungeons")
	P.bDungeons:SetPoint("LEFT", P.bReach, "RIGHT", 6, 0)
	P.list = newList(page, 736, 220, 22, {
		fill = function(row, r)
			setItem(row, r.id)
			if r.id == TK.uiState("farm").sel then
				row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.10 }
			else
				row.tint = nil
			end
			row.name:SetText(Kit.itemLabel(r.id))
			row.c[1]:SetText(where(r.src))
			row.c[2]:SetText(TK.short(r.gold))
			row.c[3]:SetText(TK.short(r.net))
			row.c[4]:SetText(rate(r.units))
			row.c[5]:SetText(r.perDay and rate(r.perDay) or paint(K.dim, "-"))
			kindChip(row, r.src)
		end,
		onClick = function(_, r, btn)
			if btn == "RightButton" then Kit.toggleWatch(r.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(r.id)
			else
				st.sel = r.id
				UI.Refresh(true)
			end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -56)
	P.list:SetLayout(FARM_LAYOUT)
	P.detail = panel(page, 0, 284, 736, 102)
	P.dTitle = fs(P.detail, 12, K.text, "LEFT")
	P.dTitle:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12, -8)
	P.dTitle:SetWidth(470)
	P.dOpen = button(P.detail, "Item", 54, 20, function()
		local row = P.selRow
		if row then UI.ShowItem(row.id) end
	end, nil, "ui:watch_open")
	P.dOpen:SetPoint("TOPRIGHT", P.detail, "TOPRIGHT", -8, -8)
	P.dFarm = button(P.detail, "Farm", 70, 20, function()
		local row = P.selRow
		if row then farm(P, row.id, row.src) end
	end, true, "farm:farm")
	P.dFarm:SetPoint("RIGHT", P.dOpen, "LEFT", -6, 0)
	-- the selected item's farm sources, best first, each with its own guide button
	P.srcs = {}
	for i = 1, 4 do
		local f = fs(P.detail, 10, K.muted, "LEFT")
		f:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12, -30 - (i - 1) * 17)
		f:SetWidth(620)
		local go = button(P.detail, "Go", 34, 16, function()
			local row, s = P.selRow, P.srcRows and P.srcRows[i]
			if row and s then farm(P, row.id, s) end
		end, nil, "farm:go")
		go:SetPoint("TOPRIGHT", P.detail, "TOPRIGHT", -8, -30 - (i - 1) * 17)
		P.srcs[i] = { text = f, go = go }
	end
	P.msg = fs(page, 10, K.muted, "RIGHT")
	P.msg:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -30)
	P.msg:SetWidth(340)
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -392)
	P.foot:SetWidth(730)
	return P
end

local function paintFarm()
	local P = UI.PageOf("farm")
	local st = TK.uiState("farm")
	P.bKind.label:SetText(KINDS[st.kind or 1][2])
	P.bReach:SetActive(not st.all)
	P.bDungeons:SetActive(st.dungeons and true or false)
	local res = TK.call("FarmList", opts(st))
	local rows = type(res) == "table" and res.ok and res.rows or {}
	local sel
	for _, r in ipairs(rows) do if r.id == st.sel then sel = r end end
	if not sel then st.sel = rows[1] and rows[1].id; sel = rows[1] end
	P.selRow = sel
	P.list.selectedId = sel and sel.id or nil
	if type(res) ~= "table" or not res.ok or #rows == 0 then
		local title, sentence = TK.emptyText("farm", res)
		if type(res) == "table" and res.ok and res.working then title = "Reading Polestar's sources" end
		P.list:SetEmpty(title, sentence)
	else
		P.list:SetEmpty("", "")
	end
	P.list:SetItems(rows)
	P.srcRows = nil
	if sel then
		P.dTitle:SetText(Kit.itemLabel(sel.id) .. paint(K.dim, format("  -  %s each after the cut", Kit.money(sel.net))))
		P.dOpen:SetWhy(false)
		local chk = TK.call("FarmCheck")
		P.dFarm:SetWhy(not (chk and chk.ok), chk and chk.reasonKey or "nopolestar")
		local fs_ = TK.call("FarmSources", sel.id)
		local srcs = type(fs_) == "table" and fs_.ok and fs_.rows or {}
		P.srcRows = srcs
		for i = 1, 4 do
			local s, line = srcs[i], P.srcs[i]
			if s then
				local chance = s.chance and format("%s%% drop", s.chance >= 10 and floor(s.chance + 0.5) or format("%.1f", s.chance)) or "chance unknown"
				if s.type == "object" then chance = s.chance and format("%s%% per find", floor(s.chance + 0.5)) or "chance unknown" end
				local tag = (not s.available) and paint(K.red, "  " .. (s.why or "out of reach")) or (s.dungeon and paint(K.blue, "  dungeon") or "")
				line.text:SetText(paint(K.text, where(s)) .. paint(K.muted, format("  %s, %s an hour", chance, rate(s.units)))
					.. (s.gold and ("  " .. TK.short(s.gold) .. paint(K.dim, "/h")) or "") .. tag)
				line.go:Show()
				line.go:SetWhy(not s.guideable, "nofarm")
			else
				line.text:SetText(i == 1 and #srcs == 0 and paint(K.dim, "Polestar lists no mob or gathering source for this item.") or "")
				line.go:Hide()
			end
		end
		if #srcs > 4 then
			P.srcs[4].text:SetText((P.srcs[4].text:GetText() or "") .. paint(K.dim, "  +" .. (#srcs - 4) .. " more"))
		end
	else
		P.dTitle:SetText(paint(K.muted, "No item selected"))
		P.dOpen:SetWhy(true, "noitem")
		P.dFarm:SetWhy(true, "noitem")
		for i = 1, 4 do P.srcs[i].text:SetText(""); P.srcs[i].go:Hide() end
	end
	if type(res) == "table" and res.ok then
		local status = format("%s worth farming", commas(res.total or #rows))
		if res.working then
			status = status .. paint(K.gold, res.phase == 1 and format("  -  checking %s of %s priced items", commas(res.checked or 0), commas(res.priced or 0))
				or format("  -  reading %s of %s", commas(res.read or 0), commas(res.candidates or 0)))
		end
		P.head.status:SetText(status)
		P.foot:SetText("Sources and rates from Polestar (estimates, travel not counted); prices from your last scan. Sells shows how many a day the market takes.")
	else
		P.head.status:SetText(type(res) == "table" and res.reason and paint(K.gold, res.reason) or "")
		P.foot:SetText("")
	end
end

UI.RegisterPage("farm", { build = buildFarm, paint = paintFarm })
