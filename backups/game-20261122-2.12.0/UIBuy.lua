local ADDON, ns = ... -- luacheck: ignore ADDON

-- UIBuy.lua -- the Buy panel: a small window docked beside the main window (or the auction house) that works
-- through a basket one click at a time. Every page hands it its numbers:
--   UI.ShowBuy(spec)              spec as Tools.BuyStart takes it; no spec just shows the panel
--   UI.BuyItem(id, qty, cap, title)   one line
--   UI.BuyRecipe(recipeId, packs, title)  a craft's materials, with the packs stepper
-- Alt-click on any item row of any list opens it too (UI.lua, buildRow). The panel never buys by itself: it only
-- searches the line it is on; buying is the main button, one step per click.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, box, button, newEdit, newList, setItem, commas, trim =
	Kit.K, Kit.paint, Kit.fs, Kit.box, Kit.button, Kit.newEdit, Kit.newList, Kit.setItem, Kit.commas, Kit.trim
local format = string.format
local floor = math.floor

local W, H = 360, 456
local P   -- the panel's parts, built on first show
local frame

local LAYOUT = {
	cols = {
		{ right = 126, w = 58, head = "GOT/BUY", help = "buy:col:need" },
		{ right = 64, w = 60, head = "CAP", help = "buy:col:cap" },
	},
	chip = { right = 4, w = 56, head = "LIVE", help = "buy:col:live" },
}

local function T(name, ...) return TK.call(name, ...) end

-- the right-most shown frame docked along f's right edge (its left within 16 px of f's right, overlapping it in height)
local function DockedRight(f, shown)
	local parent = rawget(_G, "UIParent")
	if type(parent) ~= "table" or type(parent.GetChildren) ~= "function" then return nil end
	local okR, fr = pcall(f.GetRight, f)
	local okT, ft = pcall(f.GetTop, f)
	local okB, fb = pcall(f.GetBottom, f)
	if not (okR and okT and okB and fr and ft and fb) then return nil end
	local best, bestRight
	local kids = { pcall(parent.GetChildren, parent) }
	if not kids[1] then return nil end
	for i = 2, #kids do
		local c = kids[i]
		if c ~= f and c ~= frame and shown(c) and type(c.GetLeft) == "function" then
			local ok, l, r, t, b = pcall(function() return c:GetLeft(), c:GetRight(), c:GetTop(), c:GetBottom() end)
			if ok and l and r and t and b and math.abs(l - fr) <= 16 and r > l and t > fb and b < ft and (r - l) < 600 then
				if not bestRight or r > bestRight then best, bestRight = c, r end
			end
		end
	end
	return best
end

local function place()
	if not frame or frame.userMoved then return end
	frame:ClearAllPoints()
	local win = rawget(_G, "DecadesMarketWindow")
	local ahf = rawget(_G, "AuctionHouseFrame")
	local function shown(f)
		if type(f) ~= "table" or type(f.IsShown) ~= "function" then return false end
		local ok, v = pcall(f.IsShown, f)
		return ok and v and true or false
	end
	-- beside the window, else beside the auction house; anything that will not take an anchor: the centre
	local target = shown(win) and win or (shown(ahf) and ahf or nil)
	-- 2.12.0: another addon's panel docked on the auction house's right (Decades GuildOps' Market panel): beside it
	if target == ahf then target = DockedRight(ahf, shown) or ahf end
	if not (target and pcall(frame.SetPoint, frame, "TOPLEFT", target, "TOPRIGHT", 4, 0)) then
		frame:ClearAllPoints()
		frame:SetPoint("CENTER", UIParent, "CENTER", 300, 0)
	end
end

local function lineText(s, x)
	if not x then return "" end
	local out = {}
	local head = paint(K.text, x.vname or Kit.itemLabel(x.id))
	if s.recipe and x.per then
		local bits = { format("%d per pack, %d for %d pack%s", x.per, x.total or 0, s.packs, s.packs == 1 and "" or "s") }
		if (x.have or 0) > 0 then bits[#bits + 1] = format("%d in your bags", x.have) end
		head = head .. paint(K.muted, "  " .. table.concat(bits, ", "))
	end
	out[#out + 1] = head
	local lv = x.live
	if lv then
		local age = floor(lv.age + 0.5)
		if lv.under > 0 then
			out[#out + 1] = paint(K.muted, format("Live: %s at or under the cap%s, searched %ds ago.", commas(lv.under),
				lv.cheapest and (", cheapest " .. TK.short(lv.cheapest)) or "", age))
		elseif lv.cheapest then
			out[#out + 1] = paint(K.muted, format("Live: none at or under the cap; cheapest %s (searched %ds ago).", TK.short(lv.cheapest), age))
		else
			out[#out + 1] = paint(K.muted, format("Live: nothing listed (searched %ds ago).", age))
		end
	elseif x.state == "open" then
		out[#out + 1] = paint(K.dim, "Not searched yet.")
	end
	if x.scanCost and x.scanCost > 0 and x.qty > 0 then
		out[#out + 1] = paint(K.dim, format("Your scan put %d at %s%s.", x.qty, TK.short(x.scanCost), x.approx and " (partly estimated)" or ""))
	end
	if (x.vendor or 0) > 0 then
		out[#out + 1] = paint(K.blue, format("Buy %d from a merchant at %s each: cheaper than the auction house.", x.vendor, TK.short(x.vendorPrice)))
	end
	if x.unknown then out[#out + 1] = paint(K.red, "UNANSWERED: the last purchase on this line was never reported.") end
	if x.note then out[#out + 1] = paint(K.gold, x.note) end
	if x.snote then out[#out + 1] = paint(K.muted, x.snote) end
	return table.concat(out, "\n")
end

local function build()
	P = {}
	frame = box(UIParent, W, H, K.bg, K.border)
	frame:SetFrameStrata("HIGH")
	frame:SetToplevel(true)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:Hide()
	rawset(_G, "DecadesMarketBuyFrame", frame)
	if UISpecialFrames then
		local listed = false
		for _, n in ipairs(UISpecialFrames) do if n == "DecadesMarketBuyFrame" then listed = true end end
		if not listed then table.insert(UISpecialFrames, "DecadesMarketBuyFrame") end
	end

	-- title strip: drag to move
	local strip = CreateFrame("Frame", nil, frame)
	strip:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
	strip:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -30, 0)
	strip:SetHeight(28)
	strip:EnableMouse(true)
	strip:RegisterForDrag("LeftButton")
	strip:SetScript("OnDragStart", function() frame:StartMoving() end)
	strip:SetScript("OnDragStop", function() frame:StopMovingOrSizing(); frame.userMoved = true end)
	P.title = fs(strip, 13, K.gold, "LEFT")
	P.title:SetPoint("LEFT", strip, "LEFT", 10, 0)
	P.title:SetText("BUY")
	UI.AttachHelp(strip, "buy", "ANCHOR_TOP")
	P.sub = fs(strip, 11, K.text, "LEFT")
	P.sub:SetPoint("LEFT", P.title, "RIGHT", 8, 0)
	P.sub:SetWidth(W - 90)
	P.close = button(frame, "x", 22, 20, function() frame:Hide() end)
	P.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -4)

	-- packs (craft baskets) or a plain line
	P.packsLbl = fs(frame, 9, K.dim, "LEFT")
	P.packsLbl:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -38)
	P.packsLbl:SetText("PACKS")
	local function setPacks(n)
		T("BuySetPacks", n)
		P.packs.edit:ClearFocus()
	end
	P.minus = button(frame, "-", 22, 20, function()
		local s = T("BuyState")
		if s then setPacks((s.packs or 1) - 1) end
	end, nil, "buy:packs")
	P.minus:SetPoint("TOPLEFT", frame, "TOPLEFT", 50, -32)
	P.packs = newEdit(frame, 46, 20, "1", function(text) setPacks(tonumber(trim(text))) end, "buy:packs")
	P.packs:SetPoint("LEFT", P.minus, "RIGHT", 4, 0)
	P.plus = button(frame, "+", 22, 20, function()
		local s = T("BuyState")
		if s then setPacks((s.packs or 1) + 1) end
	end, nil, "buy:packs")
	P.plus:SetPoint("LEFT", P.packs, "RIGHT", 4, 0)
	P.ten = button(frame, "+10", 32, 20, function()
		local s = T("BuyState")
		if s then setPacks((s.packs or 1) + 10) end
	end, nil, "buy:packs")
	P.ten:SetPoint("LEFT", P.plus, "RIGHT", 4, 0)
	P.makes = fs(frame, 10, K.muted, "LEFT")
	P.makes:SetPoint("LEFT", P.ten, "RIGHT", 8, 0)
	P.makes:SetWidth(110)
	P.bags = button(frame, "Use bags", 70, 20, function()
		local s = T("BuyState")
		if s then T("BuyUseBags", not s.useBags) end
	end, nil, "buy:bags")
	P.bags:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -32)
	P.plain = fs(frame, 10, K.muted, "LEFT")
	P.plain:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -36)
	P.plain:SetWidth(W - 20)

	-- the lines
	P.list = newList(frame, W - 16, 178, 22, {
		noBuy = true,
		fill = function(row, x, index)
			local ver = nil
			if x.vkey then
				local v = ns.Data and ns.Data.Version and ns.Data.Version(x.id, x.vkey)
				ver = { name = x.vname or (v and v.name), link = v and v.link }
			end
			setItem(row, x.id, ver)
			local s = P.state
			local cur = s and s.cur == index
			row.tint = cur and { K.gold[1], K.gold[2], K.gold[3], 0.10 } or nil
			row.c[1]:SetText(paint(x.need == 0 and K.green or K.text, format("%d/%d", x.bought or 0, x.qty or 0)))
			row.c[2]:SetText(x.max and TK.short(x.max) or paint(K.gold, "set"))
			if x.state == "done" then row.chip:Set("DONE", K.green)
			elseif x.state == "vendor" then row.chip:Set("MERCHANT", K.blue)
			elseif x.unknown then row.chip:Set("CHECK", K.red)
			elseif x.state == "nocap" then row.chip:Set("NO CAP", K.gold)
			elseif x.live then
				if x.live.under > 0 then row.chip:Set(commas(x.live.under), K.gold) else row.chip:Set("NONE", K.dim) end
			else
				row.chip:Set("?", K.muted)
			end
		end,
		onClick = function(row, x, btn)
			if btn == "RightButton" then Kit.toggleWatch(x.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(x.id, row.vlink, row.vname)
			else T("BuySelect", row.index) end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -76)
	P.list:SetLayout(LAYOUT)

	-- the selected line: quantity and cap
	local ey = -76 - 178 - 8
	local function setLine()
		local s = P.state
		if not s or not s.cur then return end
		local qty = tonumber(trim(P.qty:GetText()))
		local cap = TK.parseMoney(P.cap:GetText())
		T("BuySetLine", s.cur, qty, cap)
		P.qty.edit:ClearFocus(); P.cap.edit:ClearFocus()
		P.editFor = nil
	end
	P.qtyLbl = fs(frame, 9, K.dim, "LEFT")
	P.qtyLbl:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, ey - 5)
	P.qtyLbl:SetText("QTY")
	P.qty = newEdit(frame, 52, 20, "qty", setLine, "buy:set")
	P.qty:SetPoint("TOPLEFT", frame, "TOPLEFT", 34, ey)
	P.capLbl = fs(frame, 9, K.dim, "LEFT")
	P.capLbl:SetPoint("TOPLEFT", frame, "TOPLEFT", 94, ey - 5)
	P.capLbl:SetText("CAP")
	P.cap = newEdit(frame, 88, 20, "e.g. 1g 20s", setLine, "buy:set")
	P.cap:SetPoint("TOPLEFT", frame, "TOPLEFT", 118, ey)
	P.set = button(frame, "Set", 40, 20, setLine, nil, "buy:set")
	P.set:SetPoint("TOPLEFT", frame, "TOPLEFT", 212, ey)
	P.skip = button(frame, "Skip line", 92, 20, function() T("BuySkip") end, nil, "buy:skip")
	P.skip:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, ey)

	P.detail = fs(frame, 10, K.text, "LEFT")
	P.detail:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, ey - 28)
	P.detail:SetWidth(W - 20)
	P.detail:SetWordWrap(true)
	P.detail:SetMaxLines(5)
	P.detail:SetJustifyV("TOP")

	-- the main button: one step per click
	P.main = button(frame, "Buy", W - 16, 30, function()
		-- the quote revision on screen: a Confirm for a price that changed since it was drawn is refused
		local q = P.state and P.state.quote
		local r = T("BuyStep", q and q.rev or nil)
		if type(r) == "table" and r.ok == false and r.reason then P.msg = r.reason end
		P.paint()
	end, true, "buy:main")
	P.main:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -362)
	Kit.applyFont(P.main.label, 13)
	-- Buy all: shown only while fewer units than the line needs sit at or under its cap (a commodity)
	P.all = button(frame, "Buy all", 120, 30, function()
		local r = T("BuyAll")
		if type(r) == "table" and r.ok == false and r.reason then P.msg = r.reason end
		P.paint()
	end, nil, "buy:all")
	P.all:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -362)
	P.all:Hide()

	P.status = fs(frame, 10, K.muted, "LEFT")
	P.status:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -396)
	P.status:SetWidth(W - 20)
	P.status:SetWordWrap(true)
	P.status:SetMaxLines(2)
	P.status:SetJustifyV("TOP")

	P.search = button(frame, "Search again", 100, 20, function()
		local r = T("BuySearchNow")
		if type(r) == "table" and r.ok == false then P.msg = r.reason end
	end, nil, "buy:search")
	P.search:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 8, 8)
	P.cancel = button(frame, "Cancel price", 100, 20, function() T("BuyRelease", "button") end, nil, "buy:cancel")
	P.cancel:SetPoint("LEFT", P.search, "RIGHT", 6, 0)
	P.clear = button(frame, "Clear", 60, 20, function()
		local r = T("BuyClear")
		if type(r) == "table" and r.ok == false then P.msg = r.reason end
	end, nil, "buy:clear")
	P.clear:SetPoint("LEFT", P.cancel, "RIGHT", 6, 0)
	P.spent = fs(frame, 10, K.muted, "RIGHT")
	P.spent:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 12)
	P.spent:SetWidth(80)

	local acc = 0
	frame:SetScript("OnUpdate", function(_, dt)
		acc = acc + (dt or 0)
		if acc >= 1 then acc = 0; P.paint() end
	end)
	frame:SetScript("OnHide", function()
		-- a price the house is holding must not outlive the panel that shows it
		T("BuyRelease", "panel closed")
		T("BuyPanelShown", false)
	end)
end

local function paintPanel()
	if not frame or not frame:IsShown() then return end
	local s = T("BuyState")
	P.state = s
	if not s then
		P.sub:SetText(paint(K.muted, "nothing to buy yet"))
		for _, f in ipairs({ P.packsLbl, P.minus, P.packs, P.plus, P.ten, P.makes, P.bags }) do f:Hide() end
		P.plain:Show()
		P.plain:SetText("Press Buy on a row, or Alt-click any item in a list.")
		P.list:SetEmpty("Nothing to buy yet", "Every page that recommends a purchase has a Buy button: Sniper, Resets, Shopping lists, Craft profit, Craft to vendor and the item card. Alt-click any item in any list to buy it here.")
		P.list:SetItems({})
		P.detail:SetText("")
		P.main.label:SetText("Buy")
		P.main:SetWidth(W - 16)
		P.all:Hide()
		P.main:SetWhy(true, "nobasket")
		P.status:SetText("")
		P.search:SetWhy(true, "nobasket"); P.cancel:SetWhy(true, nil, "No price is being held."); P.clear:SetWhy(true, "nobasket")
		P.skip:SetWhy(true, "nobasket"); P.set:SetWhy(true, "nobasket")
		P.spent:SetText("")
		return
	end
	P.sub:SetText(s.title or "")
	if s.recipe then
		for _, f in ipairs({ P.packsLbl, P.minus, P.packs, P.plus, P.ten, P.makes, P.bags }) do f:Show() end
		P.plain:Hide()
		if not P.packs.edit:HasFocus() then P.packs:SetText(tostring(s.packs)) end
		P.makes:SetText(format("makes %s", commas((s.packs or 1) * (s.outQty or 1))))
		P.bags:SetActive(s.useBags)
		P.minus:SetWhy((s.packs or 1) <= 1, nil, "One pack is the least.")
	else
		for _, f in ipairs({ P.packsLbl, P.minus, P.packs, P.plus, P.ten, P.makes, P.bags }) do f:Hide() end
		P.plain:Show()
		P.plain:SetText(#s.lines == 1 and "Quantity and cap come from the page; change them below." or format("%d items. Click a line to change its quantity or cap.", #s.lines))
	end
	local cur = s.lines[s.cur or 0]
	P.list.selectedId = cur and cur.id or nil
	P.list:SetEmpty("", "")
	P.list:SetItems(s.lines)
	-- the line editor follows the selected line unless it is being typed in
	if cur and P.editFor ~= (s.cur .. ":" .. tostring(cur.qty) .. ":" .. tostring(cur.max)) and not P.qty.edit:HasFocus() and not P.cap.edit:HasFocus() then
		P.qty:SetText(tostring(cur.qty or 0))
		P.cap:SetText(cur.max and TK.plainMoney(cur.max) or "")
		P.editFor = s.cur .. ":" .. tostring(cur.qty) .. ":" .. tostring(cur.max)
	end
	P.set:SetWhy(not cur, "nobasket")
	P.skip:SetWhy(s.remaining < 2, nil, "No other line needs buying.")
	P.detail:SetText(lineText(s, cur))

	local c = s.check or {}
	local label = c.label or "Buy"
	if s.flight then
		label = (s.flight.kind == "search") and "Searching..." or format("Waiting for the auction house (%ds)...", floor(s.flight.seconds))
	end
	P.main.label:SetText(label)
	if c.ok and c.action ~= "done" then
		P.main:SetWhy(false)
	elseif c.ok and c.action == "done" then
		P.main:SetWhy(true, nil, "Everything in this basket is bought.")
	else
		P.main:SetWhy(true, c.reasonKey, c.reason)
	end
	P.main:SetActive(c.ok and c.action == "confirm")
	local all = c.ok and c.all and c.live and c.live.kind == "commodity" and (c.action == "buy" or c.action == "search") and not s.flight
	if all then
		P.main:SetWidth(W - 16 - 126)
		P.all.label:SetText(format("All %s: %s", commas(c.all.units), TK.short(c.all.cost)))
		P.all:SetWhy(false)
		P.all:Show()
	else
		P.main:SetWidth(W - 16)
		P.all:Hide()
	end
	local status = P.msg or c.sentence or (not c.ok and c.reason) or ""
	P.msg = nil
	P.status:SetText(status)
	local idle = not s.flight and not s.quote
	P.search:SetWhy(not idle or not cur, idle and "nobasket" or "buying")
	P.cancel:SetWhy(not s.quote and not (s.flight and s.flight.kind == "quote"), nil, "No price is being held.")
	P.clear:SetWhy(false)
	local tail = {}
	if (s.spent or 0) > 0 then tail[#tail + 1] = "spent " .. TK.short(s.spent) end
	P.spent:SetText(table.concat(tail, " "))
end
UI.PaintBuy = paintPanel

function UI.ShowBuy(spec)
	if not frame then build(); P.paint = paintPanel end
	T("BuyPanelShown", true)
	if spec then
		local r = T("BuyStart", spec)
		if type(r) == "table" and not r.ok and ns.Print then ns.Print(r.reason or "Nothing to buy.") end
	end
	place()
	frame:Show()
	paintPanel()
end

function UI.HideBuy()
	if frame then frame:Hide() end
	T("BuyRelease", "panel closed")
	T("BuyPanelShown", false)
end

function UI.BuyItem(id, qty, cap, title, source)
	id = tonumber(id)
	if not id then return end
	UI.ShowBuy({ title = title, source = source, lines = { { id = id, qty = qty, max = cap } } })
end

function UI.BuyRecipe(recipeId, packs, title, source)
	if not recipeId then return end
	UI.ShowBuy({ recipe = recipeId, packs = packs, title = title, source = source })
end

-- what an Alt-click on a row of a list with no buy rule of its own opens: the item, one unit, the market price as cap
function UI.BuySpecFor(id)
	id = tonumber(id)
	if not id then return nil end
	return { title = Kit.itemLabel(id), source = "row", lines = { { id = id, qty = 1 } } }
end

if ns.On then
	ns.On("TOOLS_CHANGED", function() paintPanel() end)
end
if ns.RegisterEvent then
	ns.RegisterEvent("AUCTION_HOUSE_SHOW", function() if frame and frame:IsShown() then place() end end)
end
