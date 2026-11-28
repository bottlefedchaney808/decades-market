local ADDON, ns = ... -- luacheck: ignore ADDON

-- Market tools inside Decades. Each tool is its own view of the analysis board.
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

local function board()
	return _G.DecadesMarketBoard
end

local function gold(copper)
	copper = tonumber(copper) or 0
	local g = math.floor(copper / 10000)
	local s = math.floor((copper % 10000) / 100)
	if g > 0 then return string.format("%dg %ds", g, s) end
	if s > 0 then return string.format("%ds", s) end
	return string.format("%dc", math.floor(copper % 100))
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

local function row(text, right, colour, rank, id)
	return { text = text, right = right, colour = colour, rank = rank, id = tonumber(id) }
end

local function toolRows(key)
	local b = board()
	if type(b) ~= "table" then
		return { row("No analysis yet.", "", "textMuted") }
	end
	local out = {}
	if key == "movers" then
		local n = 0
		for _, r in ipairs((b.movers or {}).up or {}) do
			n = n + 1
			out[#out + 1] = row(itemName(r.i), string.format("%+.1f%%", r.ret_pct or 0), "success", n, r.i)
		end
		for _, r in ipairs((b.movers or {}).down or {}) do
			n = n + 1
			out[#out + 1] = row(itemName(r.i), string.format("%+.1f%%", r.ret_pct or 0), "danger", n, r.i)
		end
	elseif key == "flips" then
		for i, r in ipairs(b.flips or {}) do
			out[#out + 1] = row(itemName(r.i), gold(r.buy) .. "  →  " .. gold(r.sell), "accentText", i, r.i)
		end
	elseif key == "crafts" then
		local top = (b.crafts or {}).top or {}
		if #top == 0 then
			out[#out + 1] = row("No priced crafts this run.", "", "textMuted")
		end
		for i, r in ipairs(top) do
			local roi = tonumber(r.roi)
			local right = gold(r.net_unit)
			if roi then right = right .. string.format("   %.1fx", roi) end
			out[#out + 1] = row(itemName(r.out or r.i), right, "accentText", i, r.out or r.i)
		end
	elseif key == "breaks" then
		for _, r in ipairs((b.breaks or {}).up or {}) do
			out[#out + 1] = row(itemName(r.i), gold(r.p), "success", nil, r.i)
		end
		for _, r in ipairs((b.breaks or {}).down or {}) do
			out[#out + 1] = row(itemName(r.i), gold(r.p), "danger", nil, r.i)
		end
	else
		for i, r in ipairs(b.squeeze or {}) do
			out[#out + 1] = row(itemName(r.i), r.box_pct and string.format("%.0f%%", r.box_pct) or "tight", "accentText", i, r.i)
		end
		for _, r in ipairs(b.drain or {}) do
			out[#out + 1] = row(itemName(r.i), r.stock and ("stock " .. r.stock) or "draining", "danger", nil, r.i)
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

function Market:CardRows(id)
	local b = board() or {}
	local out = {}
	local mv = find((b.movers or {}).up, id) or find((b.movers or {}).down, id)
	if mv then
		local up = (tonumber(mv.ret_pct) or 0) >= 0
		out[#out + 1] = row("Move", string.format("%+.1f%%", mv.ret_pct or 0), up and "success" or "danger")
	end
	local br = find((b.breaks or {}).up, id) or find((b.breaks or {}).down, id)
	if br then
		local up = find((b.breaks or {}).up, id) ~= nil
		out[#out + 1] = row(up and "Broke up" or "Broke down", gold(br.p), up and "success" or "danger")
	end
	local fl = find(b.flips, id)
	if fl then
		out[#out + 1] = row("Vendor buy", gold(fl.buy), "text")
		out[#out + 1] = row("Auction sell", gold(fl.sell), "accentText")
	end
	local cr = find((b.crafts or {}).top, id)
	if cr then
		local roi = tonumber(cr.roi)
		out[#out + 1] = row("Craft profit", gold(cr.net_unit) .. (roi and string.format("   %.1fx", roi) or ""), "accentText")
	end
	local sq = find(b.squeeze, id)
	if sq then
		out[#out + 1] = row("Squeeze", sq.box_pct and string.format("%.0f%%", sq.box_pct) or "tight", "accentText")
	end
	local dr = find(b.drain, id)
	if dr then
		out[#out + 1] = row("Drain", dr.stock and ("stock " .. dr.stock) or "draining", "danger")
	end
	local call, colour = "Watch it.", "textMuted"
	if cr and fl and (tonumber(cr.net_unit) or 0) > ((tonumber(fl.sell) or 0) - (tonumber(fl.buy) or 0)) then
		call, colour = "Craft it. The craft beats the vendor flip.", "success"
	elseif fl and not cr then
		call, colour = "Buy from the vendor and post it.", "accentText"
	elseif cr then
		call, colour = "Craft and post. This is on your board.", "success"
	elseif mv and (tonumber(mv.ret_pct) or 0) > 100 then
		call, colour = "It is running. Don't vendor what you hold.", "success"
	elseif mv and (tonumber(mv.ret_pct) or 0) < -100 then
		call, colour = "It is falling. Don't buy the spike.", "danger"
	end
	out[#out + 1] = row(call, "", colour)
	return out
end

local Page = {}

function Page:Build(content)
	self.head = Widgets.Text(content, "header", "accent")
	self.head:SetPoint("TOPLEFT", content, "TOPLEFT", 12, -10)
	self.sub = Widgets.Text(content, "body", "textMuted")
	self.sub:SetPoint("TOPLEFT", self.head, "BOTTOMLEFT", 0, -2)
	self.sub:SetPoint("RIGHT", content, "RIGHT", -12, 0)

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
	self.tabs:SetPoint("TOPLEFT", self.sub, "BOTTOMLEFT", 0, -8)
	self.tabs:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -8, 8)

	self.list = Widgets.ScrollList(self.tabs, {
		rowHeight = 22,
		onSelect = function(item)
			if item and item.id then
				Market.card = item.id
				Page:Refresh()
			end
		end,
		render = function(rowFrame, item)
			local label = item.rank and (item.rank .. "   " .. (item.text or "")) or (item.text or "")
			rowFrame.left:SetText(label)
			rowFrame.right:SetText(item.right or "")
			if Theme and Theme.Color and item.colour then
				rowFrame.right:SetTextColor(Theme:Color(item.colour))
				if item.rank == nil then
					rowFrame.left:SetTextColor(Theme:Color(item.colour))
				end
			end
		end,
	})
	local pane = self.tabs.GetContent and self.tabs:GetContent(Market.tool)
	if pane then
		self.list:SetParent(pane)
		self.list:SetAllPoints(pane)
	else
		self.list:SetPoint("TOPLEFT", self.tabs, "TOPLEFT", 0, -28)
		self.list:SetPoint("BOTTOMRIGHT", self.tabs, "BOTTOMRIGHT", 0, 0)
	end
	self.built = true
	self:Refresh()
end

function Page:Refresh()
	if not self.built then return end
	local b = board() or {}
	local ix = b.index or {}
	local when = tonumber(b.generatedAt)
	if Market.card then
		self.head:SetText(itemName(Market.card))
		self.sub:SetText("item " .. Market.card .. "    click a tool tab to go back")
		self.list:SetItems(Market:CardRows(Market.card))
		return
	end
	self.head:SetText(string.format("%s   ·   %s", tostring(ix.state or "NO BOARD"), tostring(b.realm or "")))
	self.sub:SetText(string.format("median %s    breadth %s%% up    %s snapshots    %s",
		gold(ix.median_copper), tostring(ix.breadth_up_pct or "?"), tostring(ix.snapshots or "?"),
		when and date("%m-%d %H:%M", when) or ""))
	if self.list.SetParent and self.tabs.GetContent then
		local pane = self.tabs:GetContent(Market.tool)
		if pane then
			self.list:SetParent(pane)
			self.list:ClearAllPoints()
			self.list:SetAllPoints(pane)
		end
	end
	self.list:SetItems(toolRows(Market.tool))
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
			if Page.built and Page.list and Page.list:IsVisible() then Page:Refresh() end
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
