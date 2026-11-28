local ADDON, ns = ... -- luacheck: ignore ADDON

-- UIPost.lua -- the Post page (post the items in your bags at a price with its reasons) and the Vendor flips page.
--
-- The Post page is the only screen with a button that sends a post to the auction house. The click handler calls
-- ns.Tools.PostNow directly (the client only accepts a post from a hardware event), one item per click.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, button, panel = Kit.K, Kit.paint, Kit.fs, Kit.button, Kit.panel
local newList, setItem, commas, trim = Kit.newList, Kit.setItem, Kit.commas, Kit.trim
local floor = math.floor
local format = string.format

---------------------------------------------------------------------------
-- Page: Post
---------------------------------------------------------------------------

local SELL_LAYOUT = {
	cols = {
		{ right = 138, w = 36, head = "QTY", help = "sell:col:qty" },
		{ right = 62, w = 72, head = "SMART", help = "sell:col:smart" },
	},
	chip = { right = 2, w = 56, head = "ADVICE", help = "sell:col:act" },
}

local ACT_CHIP = {
	post = { "POST", K.gold },
	hold = { "HOLD", K.blue },
	vendor = { "VENDOR", K.blue },
	nobook = { "NO BOOK", K.dim },
}

local NOPT = 5
-- what the player has typed or picked for the selected item; reset when the selection changes
local E = {}
local waitUntil = 0

local function now()
	if type(GetTime) == "function" then return GetTime() end
	return time()
end

local function durations()
	local I = ns.Tools and ns.Tools.I
	return I and I.Durations and I.Durations() or { { idx = 1, hours = 12, label = "12h" }, { idx = 2, hours = 24, label = "24h" }, { idx = 3, hours = 48, label = "48h" } }
end

local function sellRows()
	local list = TK.call("SmartList")
	local rows = {}
	if type(list) == "table" and list.ok then
		for _, r in ipairs(list.rows) do rows[#rows + 1] = r end
		for _, r in ipairs(list.skipped or {}) do rows[#rows + 1] = r end
	end
	return rows, list
end

local function buildSell(page)
	local P = {}
	local st = TK.uiState("sell")
	P.head = TK.header(page, "Post", "sell")
	P.list = newList(page, 316, 346, 22, {
		fill = function(row, it)
			setItem(row, it.id)
			row.tint = nil
			row.c[1]:SetText(paint(K.muted, "x" .. commas(it.count or 1)))
			row.c[2]:SetText(it.price and TK.short(it.price) or paint(K.dim, "-"))
			local chip = ACT_CHIP[it.action] or ACT_CHIP.nobook
			row.chip:Set(chip[1], chip[2])
			if st.sel == it.id then row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.08 } end
		end,
		onClick = function(_, it, btn)
			if btn == "RightButton" then Kit.toggleWatch(it.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(it.id)
			else
				st.sel = it.id
				UI.Refresh(true)
			end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -40)
	P.list:SetLayout(SELL_LAYOUT)
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -392)
	P.foot:SetWidth(312)

	local D = panel(page, 328, 24, 408, 390)
	P.detail = D
	P.dName = fs(D, 13, K.text, "LEFT")
	P.dName:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -8)
	P.dName:SetWidth(296)
	P.dCard = button(D, "Item card", 80, 20, function()
		if st.sel then UI.ShowItem(st.sel) end
	end, nil, "ui:watch_open")
	P.dCard:SetPoint("TOPRIGHT", D, "TOPRIGHT", -8, -8)
	P.dInfo = fs(D, 10, K.muted, "LEFT")
	P.dInfo:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -29)
	P.dInfo:SetWidth(384)
	P.dLast = fs(D, 10, K.dim, "LEFT")
	P.dLast:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -43)
	P.dLast:SetWidth(384)

	P.opts = {}
	for i = 1, NOPT do
		local b = button(D, "", 384, 19, function(self)
			if not self.opt then return end
			E.price, E.key, E.armed = self.opt.price, self.opt.key, nil
			P.ePrice:SetText(TK.plainMoney(E.price))
			UI.Refresh(true)
		end, nil, "sell:option")
		b:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -60 - (i - 1) * 21)
		b.label:ClearAllPoints()
		b.label:SetPoint("LEFT", b, "LEFT", 8, 0)
		b.label:SetWidth(370)
		b.label:SetJustifyH("LEFT")
		P.opts[i] = b
	end
	P.why = fs(D, 10, K.muted, "LEFT")
	P.why:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -168)
	P.why:SetWidth(384)
	P.why:SetWordWrap(true)
	P.why:SetMaxLines(6)
	P.why:SetJustifyV("TOP")

	local function commit()
		local t = trim(P.ePrice:GetText())
		local v = TK.parseMoney(t)
		if v and v >= 1 then
			if v ~= E.price then E.price, E.key, E.armed = v, "manual", nil end
		end
		P.ePrice:Mark(t ~= "" and not (v and v >= 1))
		t = trim(P.eQty:GetText())
		local q = tonumber(t)
		if q and q >= 1 and q == floor(q) then
			if q ~= E.qty then E.qty, E.armed = q, nil end
		end
		P.eQty:Mark(t ~= "" and not (q and q >= 1 and q == floor(q)))
		UI.Refresh(true)
	end
	P.ePrice = TK.field(D, "UNIT PRICE", 12, 246, 112, "e.g. 12g 50s", "sell:price", commit)
	P.eQty = TK.field(D, "QTY", 134, 246, 56, "1", "sell:qty", commit)
	P.bMax = button(D, "All", 36, 22, function()
		if E.available then
			E.qty, E.armed = E.available, nil
			P.eQty:SetText(tostring(E.qty))
			UI.Refresh(true)
		end
	end, nil, "sell:max")
	P.bMax:SetPoint("TOPLEFT", D, "TOPLEFT", 196, -258)
	TK.label(D, "DURATION", 246, 246)
	P.durs = {}
	for i, d in ipairs(durations()) do
		local b = button(D, d.label, 46, 22, function()
			E.dur, E.armed = d.idx, nil
			UI.Refresh(true)
		end, nil, "sell:duration")
		b:SetPoint("TOPLEFT", D, "TOPLEFT", 246 + (i - 1) * 50, -258)
		P.durs[i] = b
	end
	P.sum = fs(D, 10, K.text, "LEFT")
	P.sum:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -288)
	P.sum:SetWidth(384)
	P.sum:SetWordWrap(true)
	P.sum:SetMaxLines(2)
	P.sum:SetJustifyV("TOP")
	P.advice = fs(D, 10, K.gold, "LEFT")
	P.advice:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -314)
	P.advice:SetWidth(384)
	P.advice:SetWordWrap(true)
	P.advice:SetMaxLines(4)
	P.advice:SetJustifyV("TOP")

	local function nextItem()
		local rows = sellRows()
		if #rows == 0 then return end
		local at = 0
		for i, r in ipairs(rows) do if r.id == st.sel then at = i end end
		st.sel = rows[(at % #rows) + 1].id
	end
	P.bPost = button(D, "Post", 110, 24, function()
		-- a hardware click: the post call is made inside this handler
		if not st.sel or not E.price or not E.qty then return end
		local sig = st.sel .. ":" .. E.price .. ":" .. E.qty .. ":" .. tostring(E.dur)
		local r = TK.call("PostNow", st.sel, { price = E.price, qty = E.qty, duration = E.dur, key = E.key, confirmed = (E.armed == sig) })
		if type(r) ~= "table" then
			P.msgText, P.msgCol = "Posting is not available.", K.red
		elseif r.ok then
			P.msgText = format("Post sent: %d at %s each.", r.qty, TK.plainMoney(r.price))
			P.msgCol = K.green
			E.armed = nil
			E.id = nil               -- re-read the suggestion for whatever is left
			waitUntil = now() + 2.5  -- until the bags catch up, so a second click cannot post the same units
			if ns.After then ns.After(2.6, function() UI.Refresh(true) end) end
		elseif r.reasonKey == "confirm" then
			E.armed = sig
			P.msgText, P.msgCol = r.reason, K.gold
		else
			E.armed = nil
			P.msgText, P.msgCol = r.reason, K.red
		end
		UI.Refresh(true)
	end, true, "sell:post")
	P.bPost:SetPoint("TOPLEFT", D, "TOPLEFT", 12, -356)
	P.bSkip = button(D, "Next", 60, 24, function()
		nextItem()
		P.msgText = nil
		UI.Refresh(true)
	end, nil, "sell:skip")
	P.bSkip:SetPoint("LEFT", P.bPost, "RIGHT", 6, 0)
	P.msg = fs(D, 10, K.muted, "LEFT")
	P.msg:SetPoint("TOPLEFT", D, "TOPLEFT", 196, -354)
	P.msg:SetWidth(204)
	P.msg:SetWordWrap(true)
	P.msg:SetMaxLines(3)
	P.msg:SetJustifyV("TOP")
	return P
end

local function optionLine(o, picked)
	local mark = picked and paint(K.gold, "> ") or "  "
	local eta = o.hours and TK.eta(o.hours) or "no estimate"
	local ahead = commas(o.ahead or 0) .. (o.aheadExact and "" or "+") .. " ahead"
	return mark .. o.label .. "   " .. TK.short(o.price) .. "   " .. paint(K.muted, ahead) .. "   " .. eta
		.. paint(K.dim, " (" .. (o.grade or "none") .. ")") .. "   " .. paint(K.muted, "keep ") .. TK.short(o.netTotal)
end

local function paintSell()
	local P = UI.PageOf("sell")
	local st = TK.uiState("sell")
	local rows, list = sellRows()
	local found
	for _, r in ipairs(rows) do if r.id == st.sel then found = r end end
	if not found then
		found = rows[1]
		st.sel = found and found.id or nil
	end
	P.list.selectedId = st.sel
	if type(list) ~= "table" or not list.ok then
		local title, sentence = TK.emptyText("sell", list)
		P.list:SetEmpty(title, sentence)
	else
		P.list:SetEmpty("Nothing to post", "Carry something that can be sold and it appears here with its suggested price.")
	end
	P.list:SetItems(rows)
	local open = ns.Tools and ns.Tools.I and ns.Tools.I.AuctionHouseOpen and ns.Tools.I.AuctionHouseOpen()
	P.head.status:SetText(open and paint(K.green, "Auction house open") or paint(K.gold, "Open the auction house to post"))
	if type(list) == "table" and list.ok then
		local n = #list.rows
		P.foot:SetText(format("%s item%s, about %s after the cut%s", commas(n), n == 1 and "" or "s", Kit.money(list.value),
			(list.bound or 0) > 0 and (", " .. list.bound .. " soulbound left out") or ""))
	else
		P.foot:SetText("")
	end

	local function blank(title, sentence)
		P.dName:SetText(title or "")
		P.dInfo:SetText("")
		P.dLast:SetText("")
		for i = 1, NOPT do P.opts[i].opt = nil; P.opts[i]:Hide() end
		P.why:SetText(sentence or "")
		P.sum:SetText("")
		P.advice:SetText("")
	end

	if not st.sel then
		E = {}
		blank(paint(K.muted, "Select an item"), "Click an item on the left for its suggested price and the reasons behind it. Nothing is posted until you press Post.")
		P.dCard:SetWhy(true, "noitem")
		P.bPost:SetWhy(true, "nobagitem")
		P.bSkip:SetWhy(true, "nobagitem")
		P.bMax:SetWhy(true, "nobagitem")
		for _, b in ipairs(P.durs) do b:SetActive(false) end
		P.ePrice:Sync("")
		P.eQty:Sync("")
		P.msg:SetText("")
		return
	end
	P.dCard:SetWhy(false)
	P.bSkip:SetWhy(#rows < 2, nil, "There is no other item to move to.")

	local count = found and found.count or nil
	local smart = TK.call("SmartPrice", st.sel, { count = count })
	local info = TK.call("PostInfo", st.sel)
	local available = (type(info) == "table" and info.ok and info.available) or count or 1
	E.available = available
	local durs = durations()
	-- a new selection, or the bags now hold a different number of it: start again from the suggestion
	local fresh = E.id ~= st.sel or E.count ~= count
	if fresh then
		E = { id = st.sel, available = available, count = count }
		if type(smart) == "table" and smart.ok then
			E.price, E.key = smart.price, "smart"
			E.qty = math.min(smart.qty or available, available)
			E.dur = smart.duration
		else
			E.price, E.key, E.qty, E.dur = nil, "manual", available, durs[#durs].idx
		end
		P.ePrice:SetText(E.price and TK.plainMoney(E.price) or "")
		P.eQty:SetText(tostring(E.qty or ""))
		P.ePrice:Mark(false)
		P.eQty:Mark(false)
		if not (waitUntil > now()) then P.msgText = nil end
	end
	if E.qty and E.qty > available then
		E.qty = available
		P.eQty:Sync(tostring(E.qty))
	end
	P.dName:SetText(Kit.itemLabel(st.sel))

	if type(smart) == "table" and smart.ok then
		local tr = Kit.modcall("Data", "Trend", st.sel)
		local mom = Kit.modcall("Data", "Momentum", st.sel)
		local bits = { "Cheapest " .. TK.short(smart.cheapest), "market " .. (smart.market and TK.short(smart.market) or "?") }
		if tr and tr.word then bits[#bits + 1] = tr.word end
		if mom and mom.word and mom.state ~= "none" then bits[#bits + 1] = "momentum " .. string.lower(mom.word) end
		bits[#bits + 1] = smart.confidence .. " confidence"
		P.dInfo:SetText(table.concat(bits, paint(K.dim, "  -  ")))
		for i = 1, NOPT do
			local b, o = P.opts[i], smart.options[i]
			if o then
				b.opt = o
				b.label:SetText(optionLine(o, E.price == o.price))
				b:SetActive(E.price == o.price)
				b:Show()
			else
				b.opt = nil
				b:Hide()
			end
		end
		local lines = { paint(K.text, "Anchor " .. TK.short(smart.anchor) .. ". ") .. smart.anchorWhy }
		for _, f in ipairs(smart.factors) do lines[#lines + 1] = f.text end
		if #smart.factors == 0 then
			for _, n in ipairs(smart.notes) do lines[#lines + 1] = n end
		end
		P.why:SetText(table.concat(lines, "\n"))
		local adv = {}
		if smart.action == "vendor" then adv[#adv + 1] = smart.reason end
		if smart.hold then adv[#adv + 1] = smart.hold end
		if smart.urgent then adv[#adv + 1] = smart.urgent end
		if smart.qtyWhy then adv[#adv + 1] = smart.qtyWhy end
		if smart.craftNote then adv[#adv + 1] = smart.craftNote end
		P.advice:SetText(table.concat(adv, " "))
	else
		for i = 1, NOPT do P.opts[i].opt = nil; P.opts[i]:Hide() end
		P.dInfo:SetText("")
		local title, sentence = TK.emptyText(nil, smart)
		P.why:SetText(paint(K.gold, title) .. "\n" .. (sentence or "") .. "\nYou can still type your own price and post.")
		P.advice:SetText("")
	end

	local last = TK.call("LastPost", st.sel)
	if type(last) == "table" and last.price then
		local word = (last.state == "sold" and paint(K.green, "sold")) or (last.state == "gone" and paint(K.gold, "expired or cancelled")) or "still listed"
		P.dLast:SetText(format("Last time: x%s at %s, %s (%s)", commas(last.quantity or 1), TK.short(last.price), word, Kit.ago(last.time)))
	else
		P.dLast:SetText("")
	end

	P.ePrice:Sync(E.price and TK.plainMoney(E.price) or "")
	P.eQty:Sync(E.qty and tostring(E.qty) or "")
	for i, b in ipairs(P.durs) do b:SetActive(durs[i] and durs[i].idx == E.dur) end
	P.bMax:SetWhy(false)

	local check = TK.call("PostCheck", st.sel, { price = E.price, qty = E.qty, duration = E.dur, confirmed = true })
	local waiting = waitUntil > now()
	if waiting then
		P.bPost:SetWhy(true, nil, "Waiting for the auction house to take the last post.")
	elseif type(check) ~= "table" then
		P.bPost:SetWhy(true, "noapi")
	elseif not check.ok then
		P.bPost:SetWhy(true, check.reasonKey, check.reason)
	else
		P.bPost:SetWhy(false)
	end
	P.bPost.label:SetText(E.armed and "Post anyway" or "Post")
	if E.price and E.qty then
		local total = E.price * E.qty
		local keep = floor(E.price * 0.95) * E.qty
		local s = "Total " .. TK.short(total) .. paint(K.dim, "  -  ") .. paint(K.gold, "you keep ") .. TK.short(keep)
		if type(check) == "table" and check.ok and check.deposit then
			s = s .. paint(K.dim, "  -  ") .. "deposit " .. TK.short(check.deposit) .. paint(K.dim, " (back if it sells)")
		end
		local vend = Kit.modcall("Data", "VendorSell", st.sel)
		if vend then s = s .. paint(K.dim, "  -  ") .. paint(K.blue, "vendor " .. TK.plainMoney(vend * E.qty)) end
		P.sum:SetText(s)
	else
		P.sum:SetText(paint(K.dim, "Type a unit price to see the total."))
	end
	local text, col = P.msgText, P.msgCol or K.muted
	if not text and type(check) == "table" and not check.ok and not waiting then text, col = check.reason, K.muted end
	P.msg:SetTextColor(col[1], col[2], col[3], 1)
	P.msg:SetText(text or "")
end

UI.RegisterPage("sell", { build = buildSell, paint = paintSell })

function UI.ShowSell(id)
	local st = TK.uiState("sell")
	st.sel = tonumber(id)
	UI.Show("sell")
end

-- the bags changed: what the page counted is out of date, and a post that was waiting has landed
if ns.RegisterEvent then
	ns.RegisterEvent("BAG_UPDATE_DELAYED", function()
		local tab = UI.state and UI.state.tab
		if tab ~= "sell" and tab ~= "bags" then return end
		waitUntil = 0
		if ns.Tools and ns.Tools.Invalidate then ns.Tools.Invalidate() end
		UI.Refresh()
	end)
	local function ahChanged() UI.Refresh() end
	ns.RegisterEvent("AUCTION_HOUSE_SHOW", ahChanged)
	ns.RegisterEvent("AUCTION_HOUSE_CLOSED", ahChanged)
end

---------------------------------------------------------------------------
-- Page: Vendor flips
---------------------------------------------------------------------------

local FLIPS_LAYOUT = {
	cols = {
		{ right = 452, w = 78, head = "VENDOR", help = "flips:col:buy" },
		{ right = 366, w = 78, head = "POST AT", help = "flips:col:sell" },
		{ right = 280, w = 78, head = "PROFIT EA", help = "flips:col:profit" },
		{ right = 226, w = 48, head = "RETURN", help = "flips:col:roi" },
		{ right = 162, w = 56, head = "LISTED", help = "flips:col:listed" },
		{ right = 82, w = 72, head = "PER DAY", help = "flips:col:day" },
	},
	arrow = { right = 536 },
	chip = { right = 4, w = 66, head = "FLAGS", help = "flips:col:flags" },
}

local FLIP_SORTS = { { "day", "Profit per day", 104 }, { "roi", "Return", 70 }, { "profit", "Profit each", 90 } }

local function buildFlips(page)
	local P = {}
	local st = TK.uiState("flips")
	P.head = TK.header(page, "Vendor flips", "flips")
	P.sorts = {}
	local prev
	for i, d in ipairs(FLIP_SORTS) do
		local key = d[1]
		local b = button(page, d[2], d[3], 22, function()
			st.sort = key
			UI.Refresh(true)
		end, nil, "flips:sort_" .. key)
		if i == 1 then b:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -26) else b:SetPoint("LEFT", prev, "RIGHT", 6, 0) end
		P.sorts[key] = b
		prev = b
	end
	P.note = fs(page, 10, K.muted, "RIGHT")
	P.note:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -30)
	P.note:SetWidth(440)
	P.list = newList(page, 736, 310, 22, {
		fill = function(row, r)
			setItem(row, r.id)
			row.tint = nil
			row.c[1]:SetText(TK.short(r.buy))
			row.c[2]:SetText(TK.short(r.sell))
			row.c[3]:SetText(TK.signed(r.profit))
			row.c[4]:SetText(TK.pct(r.roi))
			row.c[5]:SetText(r.units and commas(r.units) or paint(K.dim, "-"))
			if r.perDay then
				local n = r.perDay
				row.c[6]:SetText((n >= 10 and commas(floor(n + 0.5)) or format("%.1f", n)) .. paint(K.dim, " " .. tostring(r.grade)))
			else
				row.c[6]:SetText(paint(K.dim, "-"))
			end
			if r.thin then row.chip:Set("THIN", K.gold)
			elseif r.noBook then row.chip:Set("NO BOOK", K.dim)
			else row.chip:Set("OK", K.green) end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -70)
	P.list:SetLayout(FLIPS_LAYOUT)
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -388)
	P.foot:SetWidth(730)
	P.foot:SetWordWrap(true)
	P.foot:SetMaxLines(2)
	P.foot:SetJustifyV("TOP")
	return P
end

local FLIPS_WHEN = "Vendor prices are recorded whenever you open a merchant window, so the list grows as you visit vendors. It needs a scan for the auction side."

local function paintFlips()
	local P = UI.PageOf("flips")
	local st = TK.uiState("flips")
	local sort = st.sort or "day"
	for key, b in pairs(P.sorts) do b:SetActive(key == sort) end
	local r = TK.call("VendorFlips", { sort = sort })
	local rows = type(r) == "table" and r.ok and r.rows or {}
	if type(r) ~= "table" or not r.ok or #rows == 0 then
		local title, sentence = TK.emptyText(nil, r)
		P.list:SetEmpty(title, (sentence ~= "" and (sentence .. "\n") or "") .. FLIPS_WHEN)
	else
		P.list:SetEmpty("", "")
	end
	P.list:SetItems(rows)
	if type(r) == "table" and r.ok then
		P.head.status:SetText(#rows > 0 and paint(K.gold, format("%s flip%s from %s known vendor prices", commas(r.total), r.total == 1 and "" or "s", commas(r.known)))
			or format("%s vendor prices known, none pays right now", commas(r.known)))
		P.note:SetText(format("scan %s old; %s on the auction house, %s under the margin", TK.ageH(r.scanAgeH), commas(r.priced), commas(r.excluded.margin)))
		P.foot:SetText("You would post just under the cheapest listing. The margin is on paper: others can do the same, and the deposit is lost on what does not sell. Click a row for the item card.")
	else
		P.head.status:SetText(type(r) == "table" and r.reason and paint(K.gold, r.reason) or "")
		P.note:SetText("")
		P.foot:SetText("")
	end
end

UI.RegisterPage("flips", { build = buildFlips, paint = paintFlips })
