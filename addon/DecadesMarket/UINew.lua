-- UINew.lua -- the Enchanting page. Same list shape as the other BUY pages. Tools.New decides which rows qualify.

local ADDON, ns = ...

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, button = Kit.K, Kit.paint, Kit.fs, Kit.button
local newList, setItem = Kit.newList, Kit.setItem
local commas = Kit.commas

local SORTS = { { "gain", "Gain", 64 }, { "roi", "Return", 72 }, { "level", "Level", 64 } }
local LAYOUT = {
	cols = {
		{ right = 4, w = 40, head = "ILVL", help = "enchanting:col:ilvl" },
		{ right = 52, w = 56, head = "RETURN", help = "enchanting:col:return" },
		{ right = 116, w = 84, head = "GAIN", help = "enchanting:col:gain" },
		{ right = 208, w = 84, head = "INTO", help = "enchanting:col:into" },
		{ right = 300, w = 84, head = "BUY", help = "enchanting:col:buy" },
		{ right = 392, w = 130, head = "DUST", help = "enchanting:col:dust", align = "LEFT" },
	},
	nameHelp = "enchanting",
}

local function buildNew(page)
	local P = {}
	local st = TK.uiState("enchanting")
	P.head = TK.header(page, "Enchanting", "enchanting")
	P.sorts = {}
	local prev
	for i, d in ipairs(SORTS) do
		local key = d[1]
		local b = button(page, d[2], d[3], 22, function()
			st.sort = key
			UI.Refresh(true)
		end, nil, "enchanting:sort_" .. key)
		if i == 1 then b:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -26) else b:SetPoint("LEFT", prev, "RIGHT", 6, 0) end
		P.sorts[key] = b
		prev = b
	end
	P.list = newList(page, 736, 292, 22, {
		fill = function(row, r)
			row.tint = nil
			setItem(row, r.id)
			row.c[1]:SetText(r.ilvl and tostring(r.ilvl) or paint(K.dim, "-"))
			row.c[2]:SetText(TK.pct(r.roi))
			row.c[3]:SetText(TK.signed(r.gain))
			row.c[4]:SetText((r.inferred and paint(K.gold, "~") or "") .. TK.short(r.into))
			row.c[5]:SetText(TK.short(r.buy))
			row.c[6]:SetText(r.dust and Kit.itemLabel(r.dust) or paint(K.dim, "-"))
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -72)
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("BOTTOMLEFT", page, "BOTTOMLEFT", 0, 4)
	P.foot:SetWidth(736)
	P.foot:SetText("A row is gear listed under the expected sale of what it disenchants into, after the house keeps 5%. Click a row for the item.")
	return P
end

local function paintNew()
	local P = UI.PageOf("enchanting")
	if not P then return end
	local st = TK.uiState("enchanting")
	local sort = st.sort or "gain"
	for key, b in pairs(P.sorts) do b:SetActive(key == sort) end
	P.list:SetLayout(LAYOUT)
	local r = TK.call("New", { sort = sort })
	local rows = type(r) == "table" and r.ok and r.rows or {}
	if type(r) ~= "table" or not r.ok or #rows == 0 then
		local title, sentence = TK.emptyText("enchanting", r)
		P.list:SetEmpty(title, sentence)
	else
		P.list:SetEmpty("", "")
	end
	P.list:SetItems(rows)
	if type(r) == "table" and r.ok then
		local n = r.total or #rows
		P.head.status:SetText(n > 0 and paint(K.gold, commas(n) .. (n == 1 and " piece" or " pieces") .. " under the dust") or "Nothing under the dust")
	else
		P.head.status:SetText(type(r) == "table" and r.reason and paint(K.gold, r.reason) or "")
	end
end

UI.RegisterPage("enchanting", { build = buildNew, paint = paintNew })

if ns.RegisterSlash then
	ns.RegisterSlash("enchanting", function() UI.Show("enchanting") end, "open the Enchanting page: gear listed under what it disenchants into")
end
