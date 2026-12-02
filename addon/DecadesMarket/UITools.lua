local ADDON, ns = ... -- luacheck: ignore ADDON

-- UITools.lua -- window pages for the trading tools, part 1: the shared helpers (UI.TK), the Sniper page and the
-- Shopping lists page. The other pages are UIResets.lua, UISell.lua (Bags, My auctions), UICraft.lua (Craft
-- profit, Portfolio) and UICard.lua (the trading sections of the item card).
--
-- Every page reads one plain result table from ns.Tools and paints it. When a tool cannot evaluate (ok == false)
-- or has nothing to show (rows empty) the page shows a designed empty state: the tool's own reason or note, then a
-- sentence on what will fill the page and roughly when. Rows are recycled, so each fill resets every part of a row.

local UI = ns.UI
if type(UI) ~= "table" or type(UI.Kit) ~= "table" then return end
local Kit = UI.Kit
local K, paint, sc, fs, box, button, newEdit, panel = Kit.K, Kit.paint, Kit.sc, Kit.fs, Kit.box, Kit.button, Kit.newEdit, Kit.panel
local newChip, newList, setItem, commas, trim = Kit.newChip, Kit.newList, Kit.setItem, Kit.commas, Kit.trim
local floor, max, min = math.floor, math.max, math.min
local format = string.format

local TK = {}
UI.TK = TK

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

-- TK.call(name, ...) -> the result of ns.Tools[name](...) or nil (a missing tool or an error is no result)
function TK.call(name, ...)
	local T = ns.Tools
	local f = type(T) == "table" and T[name] or nil
	if type(f) ~= "function" then return nil end
	local ok, res = pcall(f, ...)
	if ok then return res end
	return nil
end

function TK.help(ref, field)
	local e = UI.HelpEntry(ref)
	return e and e[field or "title"] or nil
end

local COIN = { g = "ffd100", s = "c7c7cf", c = "eda55f" }
local function coin(n, u) return tostring(n) .. "|cff" .. COIN[u] .. u .. "|r" end

-- Short money for list cells: 13,595g / 12g 50s / 50s 20c / 9c (the unit letters in the usual coin colours)
function TK.short(c)
	c = tonumber(c)
	if not c then return paint(K.dim, "-") end
	local neg = c < 0
	if neg then c = -c end
	c = floor(c + 0.5)
	local g, s, cc = floor(c / 10000), floor((c % 10000) / 100), c % 100
	local out
	if g >= 100 then out = coin(commas(g), "g")
	elseif g > 0 then out = coin(g, "g") .. (s > 0 and (" " .. coin(s, "s")) or "")
	elseif s > 0 then out = coin(s, "s") .. (cc > 0 and (" " .. coin(cc, "c")) or "")
	else out = coin(cc, "c") end
	return (neg and c > 0) and ("-" .. out) or out
end

-- a profit: green plus / red minus in front of the short money; zero is plain
function TK.signed(c)
	c = tonumber(c)
	if not c then return paint(K.dim, "-") end
	if c > 0 then return paint(K.green, "+") .. TK.short(c) end
	if c < 0 then return paint(K.red, "-") .. TK.short(-c) end
	return TK.short(0)
end

-- a fraction as a signed percent
function TK.pct(x)
	x = tonumber(x)
	if not x then return paint(K.dim, "-") end
	local v = x * 100
	local col = v > 0.05 and K.green or (v < -0.05 and K.red or K.muted)
	if math.abs(v) >= 9999 then return paint(col, v > 0 and ">+9999%" or "<-9999%") end
	return paint(col, format("%+.0f%%", v))
end

-- hours as a short phrase
function TK.eta(h)
	h = tonumber(h)
	if not h then return nil end
	if h < 1 then return "<1h" end
	if h < 20 then return "~" .. floor(h + 0.5) .. "h" end
	if h < 36 then return "~1d" end
	local d = h / 24
	if d < 14 then return "~" .. floor(d + 0.5) .. "d" end
	return ">2w"
end

function TK.ageH(h)
	h = tonumber(h)
	if not h then return "unknown age" end
	if h < 1 then return floor(h * 60 + 0.5) .. "m" end
	if h < 48 then return format("%.1fh", h) end
	return floor(h / 24) .. "d"
end

-- the persisted choices of one page (window settings; a plain table when there is no database yet)
local loose = {}
function TK.uiState(tool)
	local ws = Kit.windowSettings()
	if not ws then
		loose[tool] = loose[tool] or {}
		return loose[tool]
	end
	if type(ws.ui) ~= "table" then ws.ui = {} end
	if type(ws.ui[tool]) ~= "table" then ws.ui[tool] = {} end
	return ws.ui[tool]
end

function TK.parsePct(text)
	text = trim((tostring(text or ""):gsub("%%", "")))
	local v = tonumber(text)
	if v and v >= 0 and v <= 100000 then return v end
	return nil
end

function TK.parseMoney(text)
	local v = Kit.modcall("Util", "ParseMoney", text)
	if v and v >= 0 then return v end
	return nil
end

function TK.plainMoney(c)
	local s = Kit.plainMoney(c)
	if s == "" then return "0c" end
	return s
end

-- text on a page: label (9pt dim) at x, y
function TK.label(parent, text, x, y, w, col)
	local f = fs(parent, 9, col or K.dim, "LEFT")
	f:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
	if w then f:SetWidth(w) end
	f:SetText(text)
	return f
end

-- the page title with its help, and a status line at the right
function TK.header(page, text, ref)
	local h = CreateFrame("Frame", nil, page)
	h:SetSize(260, 20)
	h:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
	h.title = fs(h, 14, K.gold, "LEFT")
	h.title:SetPoint("LEFT", h, "LEFT", 0, 0)
	h.title:SetText(text)
	UI.AttachHelp(h, ref, "ANCHOR_BOTTOMRIGHT")
	h.status = fs(page, 10, K.muted, "RIGHT")
	h.status:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -4)
	h.status:SetWidth(470)
	return h
end

-- A footer strip with up to four text cells.
function TK.footer(page, y, h)
	local f = panel(page, 0, y, UI.BODY_W, h or 24)
	f.cells = {}
	return f
end

-- Titles for the reasons a tool cannot evaluate, and what fills each page and roughly when.
local TITLE = {
	noscan = "Needs a scan", stale = "The last scan is too old", nobook = "No order book", history = "Needs more scan-days",
	twodays = "Needs two scan-days", ahclosed = "The auction house must be open", scanning = "A scan is running",
	throttled = "The auction house is busy", stuck = "The auction house stopped answering: log out and back in", noapi = "Not available on this client", noowned = "Your auctions are not known yet",
	nobags = "Nothing in your bags is priced", norecipes = "No recipe data", nolist = "No such list", noitem = "Unknown item",
	nodb = "Not ready yet", nowatch = "The watchlist is not available", bound = "Nothing here can be posted",
	nosources = "Disenchant tables are not installed",
	nopolestar = "Needs the Polestar addon", farmoff = "Polestar's Lookup is off",
}
local WHEN = {
	sniper = "It fills after a scan, once an item has 3 recorded scan-days, 5 or more listings and a cheap listing about a quarter under its market price. Scan once a day: expect the first candidates on the third scan-day.",
	reset = "Aggressive shows candidates from the very first scan, ranked with evidence first. Standard needs 3 scan-days of history and some sell-through evidence, conservative needs 4 days and fair evidence; sell-through comes from scans a few hours apart.",
	enchanting = "It fills after a scan, once the disenchant tables are installed and a green, blue or epic piece of gear is listed under the expected sale of its dust, shard or essence.",
	lists = "Create a list, add items with a quantity and the highest price you will pay, and after each scan the lines you can buy at or under your caps appear here with their total.",
	bags = "Prices come from a scan of the auction house. The estimate of how long each price takes to sell appears once you have scanned a few hours apart; until then the advice follows the order book only.",
	auctions = "Open the auction house once so your auctions are read, then scan. Undercuts show after a scan newer than your last post; the history fills as you post and sell.",
	craft = "Recipes are listed once a scan has prices for all their materials and their product. 'Profitable now' also needs 3 or more listings of the product.",
	farm = "Items are listed once a scan has their price and Polestar knows a mob that drops them or an object that holds them. The first look reads Polestar's item data, which takes a moment; the list fills while the page is open.",
	portfolio = "A point is saved at most once an hour when you scan or refresh. The change over a day needs a point at least a day old, over a week a point a week old.",
}

-- TK.emptyText(tool, r) -> title, sentence : the tool's own reason or note, then what fills the page and when
function TK.emptyText(tool, r)
	local title, first
	if type(r) ~= "table" then
		title, first = "Not available", "This part of the addon did not load."
	elseif r.ok == false then
		title = TITLE[r.reasonKey] or "Nothing to show yet"
		first = r.reason
	else
		title = "Nothing qualifies right now"
		first = r.note
	end
	local when = WHEN[tool]
	local text = first or ""
	if when then text = (text ~= "" and (text .. "\n") or "") .. when end
	return title, text
end

-- A page-level empty block (gold dash, title, sentence) centred in a frame; Fill(title, sentence), Hide().
function TK.emptyBlock(parent)
	local eb = CreateFrame("Frame", nil, parent)
	eb:SetSize(500, 150)
	eb:SetPoint("CENTER", parent, "CENTER", 0, 0)
	eb.dash = eb:CreateTexture(nil, "ARTWORK")
	eb.dash:SetSize(28, 2)
	eb.dash:SetPoint("TOP", eb, "TOP", 0, 0)
	sc(eb.dash, K.gold)
	eb.title = fs(eb, 15, K.text, "CENTER")
	eb.title:SetPoint("TOP", eb, "TOP", 0, -12)
	eb.title:SetWidth(500)
	eb.sub = fs(eb, 11, K.muted, "CENTER")
	eb.sub:SetPoint("TOP", eb, "TOP", 0, -40)
	eb.sub:SetWidth(470)
	eb.sub:SetWordWrap(true)
	eb.sub:SetMaxLines(7)
	eb.sub:SetJustifyV("TOP")
	eb:Hide()
	function eb.Fill(self, title, sentence)
		self.title:SetText(title or "")
		self.sub:SetText(sentence or "")
		self:Show()
	end
	return eb
end

-- A small labelled text input: label above, well below; commit on Enter and when it loses focus.
function TK.field(parent, label, x, y, w, placeholder, help, onCommit)
	local lab = TK.label(parent, label, x, y)
	local well = newEdit(parent, w, 22, placeholder, function() onCommit() end, help)
	well:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -(y + 12))
	well.edit:HookScript("OnEditFocusLost", function() onCommit() end)
	well.lab = lab
	function well.Mark(self, bad)
		local c = bad and K.red or K.border
		self:SetBackdropBorderColor(c[1], c[2], c[3], 1)
	end
	-- set the text unless the player is typing in it
	function well.Sync(self, text)
		if self.edit:HasFocus() then return end
		self:SetText(text or "")
	end
	return well
end

local function chipFor(chip, text, col)
	chip:Set(text, col)
	chip:Show()
end
TK.chipFor = chipFor

---------------------------------------------------------------------------
-- Page: Sniper
---------------------------------------------------------------------------

local SNIPE_LAYOUT = {
	cols = {
		{ right = 550, w = 36, head = "UNITS", help = "sniper:col:units" },
		{ right = 470, w = 76, head = "BUY UP TO", help = "sniper:col:maxbuy" },
		{ right = 384, w = 82, head = "COST", help = "sniper:col:cost" },
		{ right = 298, w = 82, head = "PROFIT", help = "sniper:col:profit" },
		{ right = 250, w = 44, head = "RETURN", help = "sniper:col:roi" },
		{ right = 176, w = 70, head = "VOL", help = "sniper:col:sells", align = "LEFT" },
		{ right = 102, w = 70, head = "FLAGS", help = "sniper:col:flags", align = "LEFT" },
	},
	chip = { right = 44, w = 54, head = "BASIS", help = "sniper:col:basis" },
	btn1 = { right = 4, w = 36, text = "Buy", help = "buy:open" },
	nameHelp = nil,
}

local function sniperOpts(st)
	return { minRoi = st.roi and st.roi / 100 or nil, minProfit = st.profit, maxSpend = st.cap, limit = 1000, verMin = st.vermin }
end
-- 2.10.0: Live Sniper judges with this page's settings, even while the window is closed
if type(ns.Tools) == "table" then ns.Tools.LiveOptsSource = function() return sniperOpts(TK.uiState("sniper")) end end

local function liveAge(r)
	local now = GetTime and GetTime() or 0
	local s = math.max(0, floor(now - (r.found or now)))
	if s < 60 then return s .. "s" end
	if s < 3600 then return floor(s / 60) .. "m" end
	return floor(s / 3600) .. "h"
end

local function buildSniper(page)
	local P = {}
	P.head = TK.header(page, "Sniper", "sniper")
	local st = TK.uiState("sniper")
	local function commit()
		local bad = false
		local t = trim(P.eRoi:GetText())
		if t == "" then st.roi = nil else
			local v = TK.parsePct(t)
			if v then st.roi = v else bad = true end
		end
		P.eRoi:Mark(t ~= "" and TK.parsePct(t) == nil)
		t = trim(P.eProfit:GetText())
		if t == "" then st.profit = nil else
			local v = TK.parseMoney(t)
			if v then st.profit = v else bad = true end
		end
		P.eProfit:Mark(t ~= "" and TK.parseMoney(t) == nil)
		t = trim(P.eCap:GetText())
		if t == "" then st.cap = nil else
			local v = TK.parseMoney(t)
			if v and v > 0 then st.cap = v else bad = true end
		end
		P.eCap:Mark(t ~= "" and not (TK.parseMoney(t) and TK.parseMoney(t) > 0))
		t = trim(P.eVer:GetText())
		local vn = tonumber(t)
		if t == "" then st.vermin = nil
		elseif vn and vn >= 1 and vn <= 50 and vn == floor(vn) then st.vermin = vn
		else bad = true end
		P.eVer:Mark(t ~= "" and not (vn and vn >= 1 and vn <= 50 and vn == floor(vn)))
		P.note:SetText(bad and paint(K.red, "Cannot read one of the amounts; the old value is still in use.") or "")
		UI.Refresh(true)
	end
	local defRoi = ns.Tools and ns.Tools.K and ns.Tools.K.SNIPE_MIN_ROI or 0.25
	local defProfit = ns.Tools and ns.Tools.K and ns.Tools.K.SNIPE_MIN_PROFIT or 2000
	P.eRoi = TK.field(page, "MIN RETURN %", 0, 24, 90, format("%d%% (default)", floor(defRoi * 100 + 0.5)), "sniper:minroi", commit)
	P.eProfit = TK.field(page, "MIN PROFIT (per item)", 100, 24, 110, TK.plainMoney(defProfit) .. " (default)", "sniper:minprofit", commit)
	P.eCap = TK.field(page, "SPEND CAP (per item)", 220, 24, 110, "no cap", "sniper:spend", commit)
	local defVer = ns.Tools and ns.Tools.K and ns.Tools.K.SNIPE_VER_MIN_LISTINGS or 3
	P.eVer = TK.field(page, "GEAR VERSION MIN", 424, 24, 70, format("%d (default)", defVer), "sniper:vermin", commit)
	P.defaults = button(page, "Defaults", 70, 22, function()
		st.roi, st.profit, st.cap, st.vermin = nil, nil, nil, nil
		UI.Refresh(true)
	end, nil, "sniper:defaults")
	P.defaults:SetPoint("TOPLEFT", page, "TOPLEFT", 342, -36)
	P.note = fs(page, 10, K.muted, "LEFT")
	P.note:SetPoint("TOPLEFT", page, "TOPLEFT", 504, -40)
	P.note:SetWidth(130)
	-- 2.10.0 Live Sniper
	P.live = button(page, "Live: off", 96, 22, function()
		local s = TK.call("LiveState")
		local r = TK.call("LiveSet", not (s and s.on))
		if type(r) == "table" and r.ok == false and P.note then P.note:SetText(paint(K.red, r.reason or "")) end
		UI.Refresh(true)
	end, true, "sniper:live")
	P.live:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -36)

	P.list = newList(page, 736, 300, 22, {
		fill = function(row, r)
			setItem(row, r.id, r.vkey and { name = r.vname, link = r.vlink } or nil)
			row.tint = nil
			if r.live and r.flashUntil and GetTime and GetTime() < r.flashUntil then row.tint = { K.green[1], K.green[2], K.green[3], 0.22 } end
			row.c[1]:SetText(paint(K.muted, "x" .. commas(r.units)))
			row.c[2]:SetText(TK.short(r.maxBuy))
			row.c[3]:SetText(TK.short(r.cost))
			row.c[4]:SetText(TK.signed(r.profit))
			row.c[5]:SetText(TK.pct(r.roi))
			local vol
			if ns.Data and ns.Data.VolumeText then vol = ns.Data.VolumeText(r.id) end
			if r.exit == "vendor" and not vol then
				row.c[6]:SetText(paint(K.blue, "vendor"))
			else
				row.c[6]:SetText(vol and paint(K.text, vol) or paint(K.dim, "-"))
			end
			local fl = {}
			if r.live then fl[#fl + 1] = paint(K.green, "LIVE " .. liveAge(r)) end
			if r.refClamped then fl[#fl + 1] = paint(K.gold, "capped") end
			if r.moreMaybe then fl[#fl + 1] = paint(K.blue, "more") end
			if r.slow then fl[#fl + 1] = paint(K.muted, "slow") end
			row.c[7]:SetText(table.concat(fl, " "))
			if r.exit == "vendor" then row.chip:Set("VENDOR", K.blue) else row.chip:Set("AH", K.gold) end
		end,
		buyOf = function(r) return { title = "Sniper: " .. (r.vname or Kit.itemLabel(r.id)), source = "sniper", lines = { { id = r.id, qty = r.units, max = r.maxBuy, vkey = r.vkey, vname = r.vname } } } end,
		onBtn1 = function(_, r)
			if UI.ShowBuy then UI.ShowBuy({ title = "Sniper: " .. (r.vname or Kit.itemLabel(r.id)), source = "sniper", lines = { { id = r.id, qty = r.units, max = r.maxBuy, vkey = r.vkey, vname = r.vname } } }) end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -78)
	P.list:SetLayout(SNIPE_LAYOUT)
	P.foot = TK.footer(page, 384, 28)
	P.f1 = fs(P.foot, 11, K.text, "LEFT")
	P.f1:SetPoint("LEFT", P.foot, "LEFT", 12, 0)
	P.f2 = fs(P.foot, 11, K.text, "LEFT")
	P.f2:SetPoint("LEFT", P.foot, "LEFT", 150, 0)
	P.f3 = fs(P.foot, 11, K.text, "LEFT")
	P.f3:SetPoint("LEFT", P.foot, "LEFT", 330, 0)
	P.f4 = fs(P.foot, 10, K.muted, "RIGHT")
	P.f4:SetPoint("RIGHT", P.foot, "RIGHT", -96, 0)
	P.f4:SetWidth(200)
	P.buyAll = button(P.foot, "Buy all", 78, 20, function()
		local lines = {}
		local cap = ns.Tools and ns.Tools.K and ns.Tools.K.BUY_LINES_MAX or 40
		for _, x in ipairs(P.rows or {}) do
			if #lines < cap then lines[#lines + 1] = { id = x.id, qty = x.units, max = x.maxBuy, vkey = x.vkey, vname = x.vname } end
		end
		if #lines > 0 and UI.ShowBuy then UI.ShowBuy({ title = format("Sniper: %d items", #lines), source = "sniper", lines = lines }) end
	end, true, "buy:open")
	P.buyAll:SetPoint("RIGHT", P.foot, "RIGHT", -6, 0)
	return P
end

local function paintSniper()
	local P = UI.PageOf("sniper")
	local st = TK.uiState("sniper")
	P.eRoi:Sync(st.roi and (tostring(st.roi) .. "%") or "")
	P.eProfit:Sync(st.profit and TK.plainMoney(st.profit) or "")
	P.eCap:Sync(st.cap and TK.plainMoney(st.cap) or "")
	P.eVer:Sync(st.vermin and tostring(st.vermin) or "")
	local r = TK.call("Sniper", sniperOpts(st))
	local rows = type(r) == "table" and r.ok and r.rows or {}
	-- 2.10.0: live rows first (newest on top), then the scan's rows for every other item
	local ls = TK.call("LiveState")
	local liveRows = (ls and ls.on) and (TK.call("LiveRows") or {}) or {}
	if #liveRows > 0 then
		local merged, have = {}, {}
		for _, x in ipairs(liveRows) do merged[#merged + 1] = x; have[x.id] = true end
		for _, x in ipairs(rows) do if x.vkey or not have[x.id] then merged[#merged + 1] = x end end
		rows = merged
	end
	if P.live then
		P.live.label:SetText((ls and ls.on) and "Live: on" or "Live: off")
		P.live:SetActive(ls and ls.on)
	end
	if #rows == 0 and ls and ls.on then
		P.list:SetEmpty("Live Sniper is watching", "Live Sniper: " .. tostring(ls.whyText) .. ". Cheap listings appear here as they are listed, with a sound.")
	elseif type(r) ~= "table" or not r.ok or #rows == 0 then
		local title, sentence = TK.emptyText("sniper", r)
		P.list:SetEmpty(title, sentence)
	end
	P.list:SetItems(rows)
	P.rows = rows
	P.buyAll:SetWhy(#rows == 0, nil, "Nothing on the list to buy.")
	local spend, net, profit = 0, 0, 0
	for _, x in ipairs(rows) do spend, net, profit = spend + x.cost, net + x.net, profit + x.profit end
	if #rows > 0 then
		P.f1:SetText(paint(K.muted, "ITEMS ") .. commas(#rows))
		P.f2:SetText(paint(K.muted, "SPEND ") .. TK.short(spend))
		P.f3:SetText(paint(K.gold, "PROFIT ") .. TK.signed(profit) .. paint(K.muted, "  (" .. format("%+.0f%%", spend > 0 and profit / spend * 100 or 0) .. " on spend)"))
	else
		P.f1:SetText(paint(K.muted, "ITEMS 0"))
		P.f2:SetText("")
		P.f3:SetText("")
	end
	if type(r) == "table" and r.ok then
		local ex = r.excluded or {}
		P.f4:SetText(format("scan %s old; skipped %s thin, %s short history%s", TK.ageH(r.scanAgeH), commas(ex.thin or 0), commas(ex.history or 0),
			((ex.versions or 0) + (ex.versionsThin or 0)) > 0 and format(" (versions: %s thin, %s new)", commas(ex.versionsThin or 0), commas(ex.versions or 0)) or ""))
		P.head.status:SetText(format("%s candidate%s from your last scan (%s old)", commas(#rows), #rows == 1 and "" or "s", TK.ageH(r.scanAgeH)))
	end
	if ls and ls.on then
		local t = paint(K.green, "LIVE ") .. tostring(ls.whyText)
		if ls.last then t = t .. paint(K.dim, format("  |  sweep %.1fs, %s items, %s live", ls.last.secs, commas(ls.last.results), commas(ls.hits))) end
		P.head.status:SetText(t)
	elseif type(r) == "table" and r.ok then
		-- (the scan line above)
	else
		P.f4:SetText("")
		P.head.status:SetText(type(r) == "table" and r.reason and paint(K.gold, r.reason) or "")
	end
end

UI.RegisterPage("sniper", { build = buildSniper, paint = paintSniper })

---------------------------------------------------------------------------
-- Page: Shopping lists
---------------------------------------------------------------------------

local LISTS_LAYOUT = { noIcon = true, nameHead = "LIST", cols = { { right = 4, w = 30, head = "NOW", help = "lists:select" } } }
local LINES_LAYOUT = {
	cols = {
		{ right = 318, w = 50, head = "BUY/WANT", help = "lists:col:want" },
		{ right = 244, w = 70, head = "CAP", help = "lists:col:max" },
		{ right = 168, w = 72, head = "COST", help = "lists:col:cost" },
		{ right = 130, w = 34, head = "SHORT", help = "lists:col:short" },
	},
	chip = { right = 56, w = 70, head = "STATE", help = "lists:col:state" },
	btn1 = { right = 30, text = ">", help = "lists:open" },
	btn2 = { right = 4, text = "x", help = "lists:remove" },
}

local function listSel(names)
	local st = TK.uiState("lists")
	local found
	for _, n in ipairs(names) do if n == st.sel then found = true end end
	if not found then st.sel = names[1] end
	return st
end

local function buildLists(page)
	local P = {}
	local st = TK.uiState("lists")
	P.head = TK.header(page, "Shopping lists", "lists")
	local function msg(text, col)
		col = col or K.muted
		P.msg:SetTextColor(col[1], col[2], col[3], 1)
		P.msg:SetText(text or "")
	end
	P.lblLists = TK.label(page, "YOUR LISTS", 0, 28)
	P.names = newList(page, 190, 192, 24, {
		noTip = true,
		fill = function(row, name)
			row.id = name
			row.name:SetText(name)
			local r = TK.call("Shopping", name)
			local n = type(r) == "table" and r.ok and r.buyLines or 0
			row.c[1]:SetText(n > 0 and paint(K.gold, tostring(n)) or paint(K.dim, "0"))
			row.tint = n > 0 and { K.gold[1], K.gold[2], K.gold[3], 0.07 } or nil
		end,
		onClick = function(row, name, button)
			if button ~= "LeftButton" then return end
			st.sel = name
			P.edName:SetText(name)
			UI.Refresh(true)
		end,
	})
	P.names.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -56)
	P.names:SetLayout(LISTS_LAYOUT)
	P.names:SetEmpty("No lists yet", "Type a name below and press Create.")
	-- the rows of this list are not items: no item tooltip
	P.edName = newEdit(page, 190, 22, "List name", function() end, "lists:create")
	P.edName:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -258)
	P.bCreate = button(page, "Create", 60, 22, function()
		local r = TK.call("ListCreate", P.edName:GetText())
		if r and r.ok then st.sel = r.name; msg("Created '" .. r.name .. "'.", K.green) else msg(r and r.reason or "Not available.", K.red) end
		UI.Refresh(true)
	end, true, "lists:create")
	P.bCreate:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -286)
	P.bRename = button(page, "Rename", 60, 22, function()
		if not st.sel then msg("Choose a list first.", K.red) return end
		local r = TK.call("ListRename", st.sel, P.edName:GetText())
		if r and r.ok then st.sel = r.name; msg("Renamed to '" .. r.name .. "'.", K.green) else msg(r and r.reason or "Not available.", K.red) end
		UI.Refresh(true)
	end, nil, "lists:rename")
	P.bRename:SetPoint("LEFT", P.bCreate, "RIGHT", 5, 0)
	P.bDelete = button(page, "Delete", 60, 22, function()
		if not st.sel then return end
		if not P.armed then
			P.armed = st.sel
			P.bDelete.label:SetText("Sure?")
			ns.After(4, function() P.armed = nil; if P.bDelete then P.bDelete.label:SetText("Delete") end end)
			return
		end
		local name = P.armed
		P.armed = nil
		P.bDelete.label:SetText("Delete")
		local r = TK.call("ListDelete", name)
		if r and r.ok then msg("Deleted '" .. name .. "'.", K.muted) else msg(r and r.reason or "Not available.", K.red) end
		UI.Refresh(true)
	end, nil, "lists:delete")
	P.bDelete:SetPoint("LEFT", P.bRename, "RIGHT", 5, 0)
	P.msg = fs(page, 10, K.muted, "LEFT")
	P.msg:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -316)
	P.msg:SetWidth(190)
	P.msg:SetWordWrap(true)
	P.msg:SetMaxLines(3)
	P.msg:SetJustifyV("TOP")

	-- right: the selected list
	P.title = fs(page, 13, K.text, "LEFT")
	P.title:SetPoint("TOPLEFT", page, "TOPLEFT", 204, -26)
	P.title:SetWidth(330)
	P.sum = fs(page, 10, K.muted, "LEFT")
	P.sum:SetPoint("TOPLEFT", page, "TOPLEFT", 204, -44)
	P.sum:SetWidth(532)
	P.lines = newList(page, 532, 250, 24, {
		fill = function(row, l)
			setItem(row, l.id)
			row.tint = nil
			row.c[1]:SetText(paint(l.buy > 0 and K.text or K.dim, l.buy .. "/" .. l.want))
			row.c[2]:SetText(TK.short(l.max))
			row.c[3]:SetText(l.buy > 0 and TK.short(l.cost) or paint(K.dim, "-"))
			row.c[4]:SetText(l.short > 0 and paint(K.gold, tostring(l.short)) or paint(K.dim, "0"))
			if l.state == "buy" then
				row.chip:Set("BUY", K.gold)
				row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.07 }
			elseif l.state == "none under cap" then
				row.chip:Set("NONE", K.muted)
			else
				row.chip:Set("NO DATA", K.dim)
			end
		end,
		onClick = function(row, l, button)
			if button == "RightButton" then Kit.toggleWatch(l.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(l.id)
			else
				st.addItem = l.id
				P.edItem:SetText(tostring(l.id))
				P.edQty:SetText(tostring(l.want))
				P.edMax:SetText(TK.plainMoney(l.max))
			end
		end,
		buyOf = function(l) return { title = (st.sel or "List") .. ": " .. Kit.itemLabel(l.id), source = "lists", lines = { { id = l.id, qty = l.want, max = l.max } } } end,
		onBtn1 = function(_, l) UI.ShowItem(l.id) end,
		onBtn2 = function(_, l)
			local r = TK.call("ListRemove", st.sel, l.id)
			if r and not r.ok then msg(r.reason, K.red) end
			UI.Refresh(true)
		end,
	})
	P.lines.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 204, -78)
	P.lines:SetLayout(LINES_LAYOUT)
	-- the whole list into the Buy panel: each line's wanted quantity at its own cap
	P.bBuy = button(page, "Buy this list", 100, 20, function()
		local r = st.sel and TK.call("Shopping", st.sel)
		if type(r) ~= "table" or not r.ok or #r.lines == 0 or not UI.ShowBuy then return end
		local lines = {}
		for _, l in ipairs(r.lines) do lines[#lines + 1] = { id = l.id, qty = l.want, max = l.max } end
		UI.ShowBuy({ title = st.sel, source = "lists", lines = lines })
	end, true, "buy:open")
	P.bBuy:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -22)
	-- the add strip
	P.strip = panel(page, 204, 336, 532, 76)
	P.strip.title = nil
	TK.label(P.strip, "ADD OR UPDATE AN ITEM IN THIS LIST", 10, 8, 300, K.gold)
	local function doAdd()
		if not st.sel then msg("Create or choose a list first.", K.red) return end
		local text = P.edItem:GetText()
		local id, why
		if P.picked and trim(text) == P.picked.name then id = P.picked.id
		else
			local _k
			id, _k, why = Kit.resolveText(text, P.edItem)
		end
		if not id then msg(why or "Paste an item link or type an item ID.", K.red) return end
		Kit.hideSuggest(P.edItem)
		local qty = tonumber(trim(P.edQty:GetText()))
		local cap = TK.parseMoney(P.edMax:GetText())
		if not qty or qty < 1 then msg("Quantity must be a number of 1 or more.", K.red) return end
		if not cap or cap < 1 then msg("Maximum price must be an amount like 12g 50s.", K.red) return end
		local r = TK.call("ListSet", st.sel, id, qty, cap)
		if r and r.ok then
			msg("Saved " .. qty .. " x " .. Kit.itemLabel(id) .. " up to " .. TK.plainMoney(cap) .. " each.", K.green)
			P.edItem:SetText("")
			P.picked = nil
		else
			msg(r and r.reason or "Not available.", K.red)
		end
		UI.Refresh(true)
	end
	P.edItem = newEdit(P.strip, 200, 22, "Item name, link or ID", function() doAdd() end, "lists:item")
	-- a pick from the name list fills the box; the quantity and price still come from their own boxes
	Kit.attachSuggest(P.edItem, function(id, _, name)
		P.picked = { id = id, name = name }
		P.edItem:SetText(name)
		if P.edQty.edit and P.edQty.edit.SetFocus then P.edQty.edit:SetFocus() end
	end, true)
	P.edItem:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 10, -30)
	P.edQty = newEdit(P.strip, 60, 22, "Qty", function() doAdd() end, "lists:qty")
	P.edQty:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 218, -30)
	P.edMax = newEdit(P.strip, 120, 22, "Max price, e.g. 12g", function() doAdd() end, "lists:max")
	P.edMax:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 286, -30)
	P.bAdd = button(P.strip, "Add / update", 100, 22, doAdd, true, "lists:add")
	P.bAdd:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 416, -30)
	P.stripNote = fs(P.strip, 9, K.dim, "LEFT")
	P.stripNote:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 10, -56)
	P.stripNote:SetWidth(510)
	P.stripNote:SetText("Click a line to edit it here. > opens the item, x removes it. Nothing is bought for you.")
	return P
end

local function paintLists()
	local P = UI.PageOf("lists")
	local names = TK.call("ListNames") or {}
	local st = listSel(names)
	P.names.selectedId = st.sel
	P.names:SetItems(names)
	if st.sel and not P.edName.edit:HasFocus() and P.edName:GetText() == "" then P.edName:SetText(st.sel) end
	local all = TK.call("ShoppingAll")
	local hasTools = type(ns.Tools) == "table" and ns.Tools.ListCreate
	P.bCreate:SetWhy(not hasTools, "nodb")
	P.bRename:SetWhy(not st.sel, "nolist")
	P.bDelete:SetWhy(not st.sel, "nolist")
	if not P.armed then P.bDelete.label:SetText("Delete") end
	P.bAdd:SetWhy(not st.sel, "nolist")
	P.bBuy:SetWhy(not st.sel, "nolist")
	if #names == 0 then
		P.title:SetText(paint(K.muted, "No list chosen"))
		P.sum:SetText("")
		P.lines:SetEmpty("No shopping lists yet", "Create one on the left. " .. WHEN.lists)
		P.lines:SetItems({})
		P.head.status:SetText("")
		return
	end
	local r = TK.call("Shopping", st.sel)
	P.title:SetText(st.sel or "")
	if type(r) == "table" and r.ok then
		P.sum:SetText(format("%d of %d lines buyable now (%d of %d units) for %s", r.buyLines, #r.lines, r.buyUnits, r.wantedUnits, Kit.money(r.total)))
		if #r.lines == 0 then
			P.lines:SetEmpty("This list is empty", "Add an item below with the quantity you want and the highest unit price you will pay. " .. WHEN.lists)
		else
			P.lines:SetEmpty("", "")
		end
		P.lines:SetItems(r.lines)
	else
		P.sum:SetText(type(r) == "table" and r.reason and paint(K.gold, r.reason) or "")
		local title, sentence = TK.emptyText("lists", r)
		P.lines:SetEmpty(title, sentence)
		P.lines:SetItems({})
	end
	if type(all) == "table" and all.ok then
		P.head.status:SetText(all.buyLines > 0 and paint(K.gold, format("%d line%s buyable now across your lists, %s in all", all.buyLines, all.buyLines == 1 and "" or "s", Kit.money(all.total)))
			or "Nothing buyable now at your caps")
	end
end

UI.RegisterPage("lists", { build = buildLists, paint = paintLists })
