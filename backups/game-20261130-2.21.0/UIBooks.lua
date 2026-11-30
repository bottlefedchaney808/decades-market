local ADDON, ns = ... -- luacheck: ignore ADDON

-- UIBooks.lua -- 2.13.0: the Books page. Real gold in and out, from the Decades Bookkeeper addon (Books.lua reads
-- it): a summary by kind on top, every item you sold, bought or posted below.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, button, panel = Kit.K, Kit.paint, Kit.fs, Kit.button, Kit.panel
local newList, setItem, commas = Kit.newList, Kit.setItem, Kit.commas
local floor = math.floor
local format = string.format

local SORT_LABEL = { profit = "Sort: profit", income = "Sort: income", sold = "Sort: sold", spent = "Sort: spent", recent = "Sort: recent" }

local BOOKS_LAYOUT = {
	cols = {
		-- on screen, left to right: item, PROFIT, SOLD, INCOME, BOUGHT, SPENT, SOLD %, LAST
		{ right = 302, w = 40, head = "SOLD", help = "books:col:sold" },
		{ right = 224, w = 74, head = "INCOME", help = "books:col:income" },
		{ right = 178, w = 42, head = "BOUGHT", help = "books:col:bought" },
		{ right = 102, w = 72, head = "SPENT", help = "books:col:spent" },
		{ right = 56, w = 42, head = "SOLD %", help = "books:col:rate" },
		{ right = 12, w = 40, head = "LAST", help = "books:col:last" },
		{ right = 348, w = 76, head = "PROFIT", help = "books:col:profit" },
	},
}

local function B() return ns.Books end

local function report(st)
	local Bk = B()
	if type(Bk) ~= "table" or type(Bk.Report) ~= "function" then return nil end
	local ok, r = pcall(Bk.Report, st.period or "month", st.scope or "all")
	if ok then return r end
	return { ok = false, reason = tostring(r) }
end

local function shortAgo(t)
	t = tonumber(t)
	if not t or t <= 0 then return paint(K.dim, "-") end
	local d = math.max(0, time() - t)
	if d < 3600 then return format("%dm", floor(d / 60)) end
	if d < 86400 then return format("%dh", floor(d / 3600)) end
	return format("%dd", floor(d / 86400))
end

local function cycle(list, cur)
	for i, v in ipairs(list) do
		if v == cur then return list[(i % #list) + 1] end
	end
	return list[1]
end

local function buildBooks(page)
	local P = {}
	local st = TK.uiState("books")
	P.head = TK.header(page, "Books", "books")
	P.bPeriod = button(page, "Last 30 days", 120, 22, function()
		local keys = {}
		for i, p in ipairs(B().PERIODS) do keys[i] = p.key end
		st.period = cycle(keys, st.period or "month")
		UI.Refresh(true)
	end, nil, "books:period")
	P.bPeriod:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -26)
	P.bScope = button(page, "All characters", 120, 22, function()
		st.scope = (st.scope == "me") and "all" or "me"
		UI.Refresh(true)
	end, nil, "books:scope")
	P.bScope:SetPoint("LEFT", P.bPeriod, "RIGHT", 6, 0)
	P.bSort = button(page, "Sort: profit", 110, 22, function()
		st.sort = cycle(B().SORTS, st.sort or "profit")
		UI.Refresh(true)
	end, nil, "books:sort")
	P.bSort:SetPoint("LEFT", P.bScope, "RIGHT", 6, 0)

	-- summary: the totals, then eight kinds in two rows of four, then the auction counts
	P.sum = panel(page, 0, 56, 736, 84)
	P.total = fs(P.sum, 12, K.text, "LEFT")
	P.total:SetPoint("TOPLEFT", P.sum, "TOPLEFT", 12, -8)
	P.total:SetWidth(712)
	P.cells = {}
	for i = 1, 8 do
		local c = fs(P.sum, 10, K.muted, "LEFT")
		local col, line = (i - 1) % 4, floor((i - 1) / 4)
		c:SetPoint("TOPLEFT", P.sum, "TOPLEFT", 12 + col * 180, -28 - line * 17)
		c:SetWidth(176)
		P.cells[i] = c
	end
	P.ahLine = fs(P.sum, 10, K.muted, "LEFT")
	P.ahLine:SetPoint("TOPLEFT", P.sum, "TOPLEFT", 12, -64)
	P.ahLine:SetWidth(712)

	P.list = newList(page, 736, 236, 22, {
		fill = function(row, r)
			setItem(row, r.id)
			row.name:SetText(r.id and Kit.itemLabel(r.id) or paint(K.text, r.name or "?"))
			row.c[1]:SetText(r.sold > 0 and commas(r.sold) or paint(K.dim, "-"))
			row.c[2]:SetText(r.income ~= 0 and TK.short(r.income) or paint(K.dim, "-"))
			row.c[3]:SetText(r.bought > 0 and commas(r.bought) or paint(K.dim, "-"))
			row.c[4]:SetText(r.spent ~= 0 and TK.short(r.spent) or paint(K.dim, "-"))
			row.c[5]:SetText(r.rate and format("%d%%", floor(r.rate * 100 + 0.5)) or paint(K.dim, "-"))
			row.c[6]:SetText(shortAgo(r.last))
			row.c[7]:SetText(TK.signed(r.profit))
		end,
		onClick = function(_, r, btn)
			if not r.id then return end
			if btn == "RightButton" then Kit.toggleWatch(r.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(r.id)
			else UI.ShowItem(r.id) end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -150)
	P.list:SetLayout(BOOKS_LAYOUT)

	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -392)
	P.foot:SetWidth(730)
	return P
end

local function cellText(c)
	local net = c.inc - c.out
	local v
	if c.inc ~= 0 and c.out ~= 0 then v = TK.signed(net)
	elseif c.inc ~= 0 then v = paint(K.green, "+") .. TK.short(c.inc)
	elseif c.out ~= 0 then v = paint(K.red, "-") .. TK.short(c.out)
	else v = paint(K.dim, "-") end
	return paint(K.muted, c.label .. "  ") .. v
end

local function clearSummary(P, text)
	P.total:SetText(text or "")
	for i = 1, 8 do P.cells[i]:SetText("") end
	P.ahLine:SetText("")
end

local function paintBooks()
	local P = UI.PageOf("books")
	local st = TK.uiState("books")
	local Bk = B()
	if type(Bk) ~= "table" then return end
	local per = Bk.Period(st.period or "month")
	P.bPeriod.label:SetText(per.label)
	P.bScope.label:SetText(st.scope == "me" and "This character" or "All characters")
	P.bSort.label:SetText(SORT_LABEL[st.sort or "profit"] or "Sort: profit")

	local r = report(st)
	if type(r) ~= "table" or r.ok == false then
		local why = type(r) == "table" and r.reasonKey or nil
		local title = why == "nobooks" and "Needs the Decades Bookkeeper addon"
			or (why == "booksloading" and "The bookkeeper is starting" or "Books are not available")
		clearSummary(P, paint(K.dim, "No records to show."))
		P.list:SetEmpty(title, (type(r) == "table" and r.reason) or "")
		P.list:SetItems({})
		P.head.status:SetText("")
		P.foot:SetText("")
		return
	end
	if r.loading then
		clearSummary(P, paint(K.gold, "Opening older records..."))
		P.list:SetEmpty("Opening older records", "The bookkeeper keeps old months compressed; they are opened a little at a time so the game does not stall. The page fills by itself.")
		P.list:SetItems({})
		P.head.status:SetText(paint(K.gold, "loading"))
		return
	end

	P.total:SetText(format("%s   %s %s   %s %s   %s %s", paint(K.gold, per.label .. (r.who and (", " .. r.who) or "")),
		paint(K.muted, "in"), TK.short(r.inc), paint(K.muted, "out"), TK.short(r.out), paint(K.muted, "net"), TK.signed(r.net)))
	for i = 1, 8 do
		local c = r.cats[i]
		P.cells[i]:SetText(c and cellText(c) or "")
	end
	local a = r.ah
	P.ahLine:SetText(format("Auctions: %s sold for %s after the cut, %s bought for %s, %s posted (deposits %s), %s expired, %s cancelled",
		commas(a.sold), TK.short(a.income), commas(a.bought), TK.short(a.spent), commas(a.posted), TK.short(a.deposits),
		commas(a.expired), commas(a.cancelled)))

	local rows = Bk.Sorted(r, st.sort or "profit")
	if #rows == 0 then
		P.list:SetEmpty("No auction activity in this period", "Sales are counted when you open their mail; posts, purchases, expiries and cancellations as they happen. The bookkeeper records from the moment it is installed.")
	else
		P.list:SetEmpty("", "")
	end
	P.list:SetItems(rows)
	P.head.status:SetText(format("%s items", commas(#rows)))
	P.foot:SetText("Real amounts from the Decades Bookkeeper. Profit per item is cash flow in the period (income - purchases - deposits). Click an item for its card.")
end

UI.RegisterPage("books", { build = buildBooks, paint = paintBooks })

-- repaint when the bookkeeper adds a row or older records finish opening
if ns.On then
	ns.On("BOOKS_CHANGED", function() UI.Refresh() end)
	ns.On("BOOKS_READY", function() UI.Refresh() end)
end
