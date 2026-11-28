local ADDON, ns = ... -- luacheck: ignore ADDON

-- UICard.lua -- the trading sections of the item card: posting advice, a reset candidate, recipes that
-- make or use the item, add-to-shopping-list, the seller lookup, and (2.7.0) the item's versions.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, sc, fs, button, newEdit, panel = Kit.K, Kit.paint, Kit.sc, Kit.fs, Kit.button, Kit.newEdit, Kit.panel
local commas = Kit.commas
local floor = math.floor
local format = string.format

local Ext = {}
UI.CardExt = Ext

local function optionOf(post, key)
	if type(post) ~= "table" or type(post.options) ~= "table" then return nil end
	for _, o in ipairs(post.options) do if o.key == key then return o end end
	return nil
end

local function findReset(id)
	local mode = TK.call("Setting", "resetMode") or "aggressive"
	local res = TK.call("Reset", { mode = mode, limit = 100000 })
	if type(res) ~= "table" or not res.ok then return nil, res end
	for _, row in ipairs(res.rows) do if row.id == id then return row, res end end
	if mode ~= "aggressive" then
		res = TK.call("Reset", { mode = "aggressive", limit = 100000 })
		if type(res) == "table" and res.ok then
			for _, row in ipairs(res.rows) do if row.id == id then return row, res end end
		end
	end
	return nil, res
end

function Ext.build(C, content, spec)
	local y, w = spec.y, spec.w
	local E = {}
	C.ext = E
	E.post = panel(content, 0, y, w, 132, "POSTING ADVICE")
	UI.AttachHelp(E.post, "post", "ANCHOR_RIGHT")
	E.postWhy = fs(E.post, 10, K.muted, "LEFT")
	E.postWhy:SetPoint("TOPLEFT", E.post, "TOPLEFT", 12, -26)
	E.postWhy:SetWidth(w - 130)
	E.postWhy:SetWordWrap(true)
	E.postWhy:SetMaxLines(2)
	E.postOpen = button(E.post, "Open in Bags", 100, 20, function()
		if C.id and UI.ShowPost then UI.ShowPost(C.id) end
	end, nil, "post:open")
	E.postOpen:SetPoint("TOPRIGHT", E.post, "TOPRIGHT", -8, -24)
	E.postLines = {}
	for i = 1, 4 do
		local f = fs(E.post, 11, K.text, "LEFT")
		f:SetPoint("TOPLEFT", E.post, "TOPLEFT", 12, -52 - (i - 1) * 18)
		f:SetWidth(w - 24)
		E.postLines[i] = f
	end

	local y2 = y + 138
	E.reset = panel(content, 0, y2, 360, 118, "RESET")
	UI.AttachHelp(E.reset, "reset", "ANCHOR_RIGHT")
	E.resetBody = fs(E.reset, 11, K.text, "LEFT")
	E.resetBody:SetPoint("TOPLEFT", E.reset, "TOPLEFT", 12, -28)
	E.resetBody:SetWidth(336)
	E.resetBody:SetWordWrap(true)
	E.resetBody:SetMaxLines(4)
	E.resetBody:SetJustifyV("TOP")
	E.resetOpen = button(E.reset, "Open resets", 100, 20, function()
		if C.id and UI.ShowReset then UI.ShowReset(C.id) end
	end, nil, "reset:open")
	E.resetOpen:SetPoint("BOTTOMLEFT", E.reset, "BOTTOMLEFT", 12, 8)

	E.rec = panel(content, 368, y2, w - 368, 118, "RECIPES")
	UI.AttachHelp(E.rec, "craft", "ANCHOR_RIGHT")
	E.recBody = fs(E.rec, 11, K.text, "LEFT")
	E.recBody:SetPoint("TOPLEFT", E.rec, "TOPLEFT", 12, -28)
	E.recBody:SetWidth(w - 368 - 24)
	E.recBody:SetWordWrap(true)
	E.recBody:SetMaxLines(4)
	E.recBody:SetJustifyV("TOP")
	E.recOpen = button(E.rec, "Open craft", 90, 20, function()
		UI.Show("craft")
	end, nil, "craft:open")
	E.recOpen:SetPoint("BOTTOMRIGHT", E.rec, "BOTTOMRIGHT", -8, 8)

	local y3 = y + 262
	E.sell = panel(content, 0, y3, 440, 124, "SELLERS")
	UI.AttachHelp(E.sell, "sellers", "ANCHOR_RIGHT")
	E.lookup = button(E.sell, "Look up sellers", 130, 20, function()
		if not C.id then return end
		local r = TK.call("SellersLookup", C.id)
		if r and not r.ok and ns.Print then ns.Print(r.reason or "Lookup refused.") end
		UI.Refresh(true)
	end, true, "sellers:lookup")
	E.lookup:SetPoint("TOPRIGHT", E.sell, "TOPRIGHT", -8, -22)
	E.sellHead = fs(E.sell, 10, K.muted, "LEFT")
	E.sellHead:SetPoint("TOPLEFT", E.sell, "TOPLEFT", 12, -26)
	E.sellHead:SetWidth(270)
	E.bars = {}
	for i = 1, 4 do
		local track = E.sell:CreateTexture(nil, "ARTWORK")
		track:SetSize(150, 8)
		track:SetPoint("TOPLEFT", E.sell, "TOPLEFT", 12, -48 - (i - 1) * 18)
		sc(track, K.panel2)
		local fill = E.sell:CreateTexture(nil, "OVERLAY")
		fill:SetHeight(8)
		fill:SetPoint("TOPLEFT", track, "TOPLEFT", 0, 0)
		sc(fill, K.gold)
		fill:Hide()
		local lab = fs(E.sell, 10, K.text, "LEFT")
		lab:SetPoint("LEFT", track, "RIGHT", 6, 0)
		lab:SetWidth(250)
		E.bars[i] = { track = track, fill = fill, lab = lab }
	end

	E.list = panel(content, 448, y3, w - 448, 124, "SHOPPING LIST")
	UI.AttachHelp(E.list, "lists", "ANCHOR_RIGHT")
	E.listPick = button(E.list, "No list yet", 160, 20, function()
		local names = TK.call("ListNames") or {}
		if #names == 0 then return end
		local st = TK.uiState("cardlist")
		local i = 1
		for n, name in ipairs(names) do if name == st.name then i = n end end
		st.name = names[i % #names + 1]
		UI.Refresh(true)
	end, nil, "lists:choose")
	E.listPick:SetPoint("TOPLEFT", E.list, "TOPLEFT", 10, -26)
	E.qty = newEdit(E.list, 50, 20, "Qty", function() end, "lists:qty")
	E.qty:SetPoint("TOPLEFT", E.list, "TOPLEFT", 10, -52)
	E.max = newEdit(E.list, 110, 20, "Max price", function() end, "lists:max")
	E.max:SetPoint("LEFT", E.qty, "RIGHT", 6, 0)
	E.add = button(E.list, "Add", 54, 20, function()
		local st = TK.uiState("cardlist")
		local names = TK.call("ListNames") or {}
		local name = st.name or names[1]
		if not name or not C.id then return end
		local qty = tonumber(Kit.trim(E.qty:GetText())) or 1
		local cap = TK.parseMoney(E.max:GetText())
		if not cap then
			local price = Kit.modcall("Data", "Price", C.id)
			cap = price
		end
		local r = TK.call("ListSet", name, C.id, qty, cap)
		if r and r.ok then
			E.msg:SetText(paint(K.green, "Added to " .. name .. "."))
		else
			E.msg:SetText(paint(K.red, r and r.reason or "Could not add it."))
		end
	end, true, "lists:add")
	E.add:SetPoint("TOPRIGHT", E.list, "TOPRIGHT", -8, -52)
	-- the same quantity and price, bought now instead of listed for later
	E.buy = button(E.list, "Buy", 54, 20, function()
		if not C.id or not UI.ShowBuy then return end
		local qty = tonumber(Kit.trim(E.qty:GetText())) or 1
		local cap = TK.parseMoney(E.max:GetText())
		UI.ShowBuy({ title = Kit.itemLabel(C.id), source = "card", lines = { { id = C.id, qty = qty, max = cap } } })
	end, true, "buy:open")
	E.buy:SetPoint("TOPRIGHT", E.list, "TOPRIGHT", -8, -26)
	E.msg = fs(E.list, 10, K.muted, "LEFT")
	E.msg:SetPoint("TOPLEFT", E.list, "TOPLEFT", 10, -80)
	E.msg:SetWidth(w - 448 - 20)
	E.msg:SetWordWrap(true)
	E.msg:SetMaxLines(2)

	-- 2.7.0: the item's versions ("... of the Boar"), each with its own price; hover a line for its stats
	local y4 = y + 394
	local VROWS = 6
	E.vers = panel(content, 0, y4, w, 154, "VERSIONS")
	E.versHead = fs(E.vers, 10, K.muted, "LEFT")
	E.versHead:SetPoint("TOPLEFT", E.vers, "TOPLEFT", 90, -9)
	E.versHead:SetWidth(w - 110)
	E.vrows = {}
	for i = 1, VROWS do
		local r = CreateFrame("Button", nil, E.vers)
		r:SetSize(w - 24, 18)
		r:SetPoint("TOPLEFT", E.vers, "TOPLEFT", 12, -28 - (i - 1) * 19)
		r.name = fs(r, 11, K.text, "LEFT")
		r.name:SetPoint("LEFT", r, "LEFT", 0, 0)
		r.name:SetWidth(300)
		r.nums = fs(r, 11, K.text, "LEFT")
		r.nums:SetPoint("LEFT", r, "LEFT", 310, 0)
		r.nums:SetWidth(w - 24 - 310 - 60)
		r.buy = button(r, "Buy", 44, 16, function()
			local v = r.v
			if not (v and C.id and UI.ShowBuy) then return end
			UI.ShowBuy({ title = v.name or Kit.itemLabel(C.id), source = "card",
				lines = { { id = C.id, qty = 1, max = v.market or v.min, vkey = v.key, vname = v.name } } })
		end, true, "buy:open")
		r.buy:SetPoint("RIGHT", r, "RIGHT", 0, 0)
		r:SetScript("OnEnter", function(self) if self.v and C.id then Kit.itemTip(self, C.id, self.v.link) end end)
		r:SetScript("OnLeave", function(self) Kit.hideTip(self) end)
		r:SetScript("OnClick", function(self)
			if self.v and IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(C.id, self.v.link, self.v.name) end
		end)
		r:Hide()
		E.vrows[i] = r
	end
end

local function paintVersions(E, id)
	local vers = Kit.modcall("Data", "Versions", id)
	for _, r in ipairs(E.vrows) do r.v = nil; r:Hide() end
	if type(vers) ~= "table" then
		E.versHead:SetText("One version, or none seen by your scans yet. Weapons and armour that come as \"... of the Boar\", \"... of the Hawk\" are priced per version from your next scan.")
		return
	end
	local shown = 0
	for _, v in ipairs(vers.list) do
		if shown >= #E.vrows then break end
		shown = shown + 1
		local r = E.vrows[shown]
		r.v = v
		r.name:SetText(paint(v.current and K.text or K.muted, v.name or ("version " .. tostring(v.key))))
		local bits = { paint(K.muted, "low ") .. TK.short(v.min) }
		if v.market and v.min and v.market ~= v.min then bits[#bits + 1] = paint(K.muted, "market ") .. TK.short(v.market) end
		bits[#bits + 1] = v.current and paint(K.muted, format("%d listed", v.auctions)) or paint(K.dim, "not listed at the last scan")
		r.nums:SetText(table.concat(bits, "   "))
		r.buy:SetWhy(not v.current, nil, "Not listed at your last scan.")
		r:Show()
	end
	local more = #vers.list - shown
	E.versHead:SetText(format("%d version%s seen, %d listed at the last scan%s. Hover a line for its stats; Shift-click links it.",
		#vers.list, #vers.list == 1 and "" or "s", vers.current, more > 0 and format(" (%d more not shown)", more) or ""))
end

local function paintPost(E, id)
	local post = TK.call("Post", id)
	for i = 1, 4 do E.postLines[i]:SetText("") end
	if type(post) ~= "table" or not post.ok then
		local title, sentence = TK.emptyText("bags", post)
		E.postWhy:SetText(paint(K.gold, title) .. "  " .. (post and post.reason or sentence or ""))
		E.postOpen:SetWhy(post and post.reasonKey == "bound", "bound")
		return
	end
	E.postOpen:SetWhy(false)
	E.postWhy:SetText(post.reason or "")
	for i, o in ipairs(post.options) do
		if i > 4 then break end
		local mark = o.key == post.recommended and paint(K.gold, "> ") or "  "
		local eta = o.hours and (TK.eta(o.hours) or "") or "no estimate"
		E.postLines[i]:SetText(mark .. o.label .. "  " .. TK.short(o.price) .. "   " .. commas(o.ahead or 0) .. " ahead   " .. eta
			.. "   net " .. TK.short(o.netTotal))
	end
end

local function paintReset(E, id)
	local row = findReset(id)
	if not row then
		E.resetBody:SetText("Not a reset candidate. The Resets page lists every thin book the current view allows; aggressive shows the ones without evidence too.")
		E.resetOpen:SetWhy(false)
		return
	end
	E.resetOpen:SetWhy(false)
	local c = row.best
	local risk = c.risk and string.upper(c.risk.grade or "") or ""
	local roi = c.roi and format("%+.0f%%", c.roi * 100) or "-"
	E.resetBody:SetText(string.format("Clear %s for %s, re-list at %s. If all sells %s, expected %s (%s). %s evidence.",
		commas(c.units), Kit.money(c.cost), Kit.money(c.relist), Kit.money(c.profitFull), Kit.money(c.profitExpected),
		roi, row.rank and row.rank.evidence or "unproven")
		.. (risk ~= "" and (" Risk " .. risk .. ".") or ""))
end

local function paintRecipes(E, id)
	local makes = TK.call("RecipesFor", id) or {}
	local uses = TK.call("RecipesUsing", id) or {}
	if #makes == 0 and #uses == 0 then
		E.recBody:SetText("No recipe in the loaded sources makes or uses this item.")
		return
	end
	local lines = {}
	for i = 1, math.min(2, #makes) do
		local r = makes[i]
		local one = TK.call("CraftOne", r)
		local extra = type(one) == "table" and one.profit and ("  " .. TK.signed(one.profit)) or ""
		lines[#lines + 1] = "Makes " .. Kit.itemLabel(r.out) .. extra
	end
	if #makes > 2 then lines[#lines + 1] = "+" .. (#makes - 2) .. " more that make it" end
	for i = 1, math.min(2, #uses) do
		lines[#lines + 1] = "Used by " .. Kit.itemLabel(uses[i].out)
	end
	if #uses > 2 then lines[#lines + 1] = "+" .. (#uses - 2) .. " more that use it" end
	E.recBody:SetText(table.concat(lines, "\n"))
end

local function paintSellers(E, id)
	local can = TK.call("SellersCanLookup", id)
	if type(can) == "table" and can.ok then
		E.lookup:SetWhy(false)
	else
		E.lookup:SetWhy(true, type(can) == "table" and can.reasonKey or "noapi")
	end
	local s = TK.call("Sellers", id)
	for i = 1, 4 do
		E.bars[i].fill:Hide()
		E.bars[i].lab:SetText("")
	end
	if type(s) ~= "table" or not s.ok then
		local why = type(s) == "table" and s.reason or "No seller lookup remembered for this item."
		E.sellHead:SetText(why)
		return
	end
	local cheap = s.cheapEnd
	local who = "unknown"
	if cheap and cheap.oneSeller == "yes" then who = cheap.owner and ("one seller, " .. cheap.owner) or "one seller"
	elseif cheap and cheap.oneSeller == "no" then who = "shared" end
	E.sellHead:SetText(format("%s units, looked up %s ago. Cheap end: %s.", commas(s.units or 0), TK.ageH(s.ageH), who))
	local sellers = s.sellers or {}
	for i = 1, math.min(4, #sellers) do
		local row = sellers[i]
		local b = E.bars[i]
		local share = tonumber(row.shareMax) or tonumber(row.shareMin) or 0
		if share < 0 then share = 0 end
		if share > 1 then share = 1 end
		b.fill:SetWidth(math.max(2, floor(150 * share + 0.5)))
		b.fill:Show()
		local name = row.named == false and "unnamed" or (row.name or "?")
		b.lab:SetText(name .. "  " .. format("%.0f%%", (row.shareMin or 0) * 100))
	end
end

local function paintList(E, id)
	local names = TK.call("ListNames") or {}
	local st = TK.uiState("cardlist")
	local found
	for _, n in ipairs(names) do if n == st.name then found = true end end
	if not found then st.name = names[1] end
	E.listPick.label:SetText(st.name or "No list yet")
	E.listPick:SetWhy(#names == 0, "nolist")
	E.add:SetWhy(#names == 0 or not id, #names == 0 and "nolist" or "noitem")
	if E.qty:GetText() == "" then E.qty:SetText("1") end
	if E.max:GetText() == "" then
		local price = Kit.modcall("Data", "Price", id)
		if price then E.max:SetText(TK.plainMoney(price)) end
	end
end

function Ext.paint(C, id)
	local E = C.ext
	if not E or not id then return end
	paintPost(E, id)
	paintReset(E, id)
	paintRecipes(E, id)
	paintSellers(E, id)
	paintList(E, id)
	paintVersions(E, id)
end
