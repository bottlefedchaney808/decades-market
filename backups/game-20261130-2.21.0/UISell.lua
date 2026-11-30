local ADDON, ns = ... -- luacheck: ignore ADDON

-- UISell.lua -- Bags (the posting advisor on top of bag value) and My auctions (undercuts, then the ledger).

local UI = ns.UI
if type(UI) ~= "table" or type(UI.TK) ~= "table" then return end
local Kit, TK = UI.Kit, UI.TK
local K, paint, fs, button, panel = Kit.K, Kit.paint, Kit.fs, Kit.button, Kit.panel
local newList, setItem, commas = Kit.newList, Kit.setItem, Kit.commas
local floor = math.floor
local format = string.format

local BAGS_LAYOUT = {
	cols = {
		{ right = 430, w = 40, head = "QTY", help = "postlist:col:qty" },
		{ right = 374, w = 80, head = "EACH", help = "postlist:col:each" },
		{ right = 282, w = 84, head = "TOTAL", help = "postlist:col:total" },
		{ right = 196, w = 78, head = "POST AT", help = "postlist:col:post" },
		{ right = 140, w = 48, head = "CHG", help = "postlist:col:chg" },
	},
	arrow = { right = 122 },
	range = { right = 480, head = "RANGE", help = "postlist:col:range" },
	spark = { right = 74, head = "7D", help = "postlist:col:spark" },
	chip = { right = 4, w = 64, head = "BEST", help = "postlist:col:best" },
}

local ACTIVE_LAYOUT = {
	cols = {
		{ right = 590, w = 36, head = "QTY", help = "undercut:col:qty" },
		{ right = 500, w = 80, head = "YOURS", help = "undercut:col:yours" },
		{ right = 412, w = 80, head = "CHEAPEST", help = "undercut:col:cheapest" },
		{ right = 326, w = 78, head = "UNDER BY", help = "undercut:col:by" },
		{ right = 258, w = 60, head = "BELOW", help = "undercut:col:below" },
		{ right = 186, w = 64, head = "SUGGEST", help = "undercut:col:suggest" },
	},
	chip = { right = 94, w = 84, head = "STATE", help = "undercut:col:state" },
	btn1 = { right = 58, w = 32, text = "x", help = "undercut:cancel" },
	btn2 = { right = 4, w = 50, text = "repost", help = "undercut:repost" },
}

local HIST_LAYOUT = {
	cols = {
		{ right = 470, w = 40, head = "QTY", help = "undercut:col:qty" },
		{ right = 380, w = 80, head = "POSTED", help = "undercut:col:posted" },
		{ right = 292, w = 80, head = "NOW", help = "undercut:col:now" },
		{ right = 220, w = 64, head = "VS NOW", help = "undercut:col:vs" },
		{ right = 140, w = 72, head = "WHEN", help = "undercut:col:when" },
	},
	chip = { right = 4, w = 70, head = "RESULT", help = "undercut:col:result" },
}

local STATE_CHIP = {
	undercut = { "UNDERCUT", K.red },
	ok = { "OK", K.green },
	nobook = { "NO BOOK", K.dim },
	sold = { "SOLD", K.gold },
	active = { "ACTIVE", K.muted },
	gone = { "GONE", K.gold },
}

local function leftText(sec)
	sec = tonumber(sec)
	if not sec or sec < 0 then return nil end
	if sec < 3600 then return floor(sec / 60) .. "m" end
	if sec < 86400 then return floor(sec / 3600) .. "h" end
	return floor(sec / 86400) .. "d"
end

local function optionOf(post, key)
	if type(post) ~= "table" or type(post.options) ~= "table" then return nil end
	for _, o in ipairs(post.options) do if o.key == key then return o end end
	return nil
end

---------------------------------------------------------------------------
-- Bags
---------------------------------------------------------------------------

local function buildBags(page)
	local P = {}
	local st = TK.uiState("bags")
	P.head = TK.header(page, "Bags", "postlist")
	P.list = newList(page, 736, 214, 22, {
		fill = function(row, it)
			setItem(row, it.id)
			row.tint = nil
			local boundOnly = (it.bound or 0) > 0 and (it.bound or 0) >= (it.count or 0)
			row.c[1]:SetText(paint(K.muted, "x" .. commas(it.count or 1)))
			row.c[2]:SetText(Kit.money(it.price))
			row.c[3]:SetText(Kit.money(it.value))
			local post = TK.call("Post", it.id, { count = it.count })
			local rec
			if type(post) == "table" and post.ok then rec = optionOf(post, post.recommended) end
			if post and post.recommended == "vendor" then
				row.c[4]:SetText(paint(K.blue, "vendor"))
			elseif rec then
				row.c[4]:SetText(TK.short(rec.price))
			else
				row.c[4]:SetText(paint(K.dim, "-"))
			end
			local stats = Kit.modcall("Data", "Stats", it.id)
			row.c[5]:SetText(Kit.pct(stats and stats.changePct))
			if boundOnly then
				row.chip:Set("BOUND", K.dim)
			elseif it.best == "ah" and it.vendor == nil then
				row.chip:Set("AH ?", K.muted)
			elseif it.best == "ah" then
				row.chip:Set("AH", K.gold)
			elseif it.best == "vendor" then
				row.chip:Set("VENDOR", K.blue)
			else
				row.chip:Set("-", K.dim)
			end
			if st.sel == it.id then row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.08 } end
		end,
		onClick = function(row, it, button)
			if button == "RightButton" then Kit.toggleWatch(it.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(it.id)
			else
				st.sel = it.id
				UI.Refresh(true)
			end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -24)
	P.list:SetLayout(BAGS_LAYOUT)
	P.foot = TK.footer(page, 244, 24)
	P.f1 = fs(P.foot, 11, K.text, "LEFT")
	P.f1:SetPoint("LEFT", P.foot, "LEFT", 12, 0)
	P.f2 = fs(P.foot, 11, K.text, "LEFT")
	P.f2:SetPoint("LEFT", P.foot, "LEFT", 190, 0)
	P.f3 = fs(P.foot, 11, K.text, "LEFT")
	P.f3:SetPoint("LEFT", P.foot, "LEFT", 390, 0)
	P.f4 = fs(P.foot, 10, K.muted, "RIGHT")
	P.f4:SetPoint("RIGHT", P.foot, "RIGHT", -12, 0)

	P.detail = panel(page, 0, 274, 736, 140)
	P.dName = fs(P.detail, 13, K.text, "LEFT")
	P.dName:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12, -8)
	P.dName:SetWidth(380)
	P.dCard = button(P.detail, "Item card", 80, 20, function()
		if st.sel then UI.ShowItem(st.sel) end
	end, nil, "ui:watch_open")
	P.dCard:SetPoint("TOPRIGHT", P.detail, "TOPRIGHT", -8, -8)
	P.dPost = button(P.detail, "Post this", 80, 20, function()
		if st.sel and UI.ShowSell then UI.ShowSell(st.sel) end
	end, true, "sell:open")
	P.dPost:SetPoint("RIGHT", P.dCard, "LEFT", -6, 0)
	P.dWhy = fs(P.detail, 10, K.muted, "LEFT")
	P.dWhy:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12, -28)
	P.dWhy:SetWidth(700)
	P.dWhy:SetWordWrap(true)
	P.dWhy:SetMaxLines(2)
	P.opts = {}
	for i = 1, 4 do
		local f = fs(P.detail, 11, K.text, "LEFT")
		f:SetPoint("TOPLEFT", P.detail, "TOPLEFT", 12, -48 - (i - 1) * 16)
		f:SetWidth(560)
		P.opts[i] = f
	end
	P.dVendor = fs(P.detail, 11, K.blue, "RIGHT")
	P.dVendor:SetPoint("TOPRIGHT", P.detail, "TOPRIGHT", -12, -48)
	P.dVendor:SetWidth(150)
	return P
end

local function paintBags()
	local P = UI.PageOf("bags")
	local st = TK.uiState("bags")
	local bags = Kit.modcall("Data", "Bags")
	local items = bags and bags.items or {}
	local found
	for _, it in ipairs(items) do if it.id == st.sel then found = true end end
	if not found then st.sel = items[1] and items[1].id or nil end
	P.list.selectedId = st.sel
	if not bags then
		local _, sentence = TK.emptyText("bags", { ok = false, reasonKey = "noscan", reason = "Bag values appear once the auction house has been scanned." })
		P.list:SetEmpty("No bag data", sentence)
	else
		local _, sentence = TK.emptyText("bags", { ok = true, note = "Carry something and it appears here with its auction and vendor value." })
		P.list:SetEmpty("Your bags are empty", sentence)
	end
	P.list:SetItems(items)
	P.f1:SetText(paint(K.muted, "AH ") .. Kit.money(bags and bags.ahTotal))
	P.f2:SetText(paint(K.muted, "VENDOR ") .. Kit.money(bags and bags.vendorTotal))
	P.f3:SetText(paint(K.gold, "BEST ") .. Kit.money(bags and bags.bestTotal))
	local list = TK.call("PostList")
	local posted = type(list) == "table" and list.ok and #list.rows or 0
	local boundN = type(list) == "table" and tonumber(list.bound) or 0
	P.f4:SetText(commas(#items) .. " items" .. (boundN > 0 and (", " .. boundN .. " soulbound") or ""))
	P.head.status:SetText(posted > 0 and (commas(posted) .. " worth posting") or "")

	if not st.sel then
		P.dName:SetText(paint(K.muted, "Select an item"))
		P.dWhy:SetText("Click a row for the prices from quick to patient, with the queue ahead, the sell-time estimate and what a vendor would pay. Nothing is posted.")
		for i = 1, 4 do P.opts[i]:SetText("") end
		P.dVendor:SetText("")
		P.dCard:SetWhy(true, "noitem")
		P.dPost:SetWhy(true, "noitem")
		return
	end
	P.dCard:SetWhy(false)
	P.dPost:SetWhy(false)
	P.dName:SetText(Kit.itemLabel(st.sel))
	local it
	for _, x in ipairs(items) do if x.id == st.sel then it = x end end
	local post = TK.call("Post", st.sel, { count = it and it.count or nil })
	if type(post) ~= "table" or not post.ok then
		local title, sentence = TK.emptyText("bags", post)
		P.dWhy:SetText(paint(K.gold, title) .. "  " .. (sentence or ""))
		for i = 1, 4 do P.opts[i]:SetText("") end
		P.dVendor:SetText("")
		return
	end
	P.dWhy:SetText(post.reason or "")
	for i = 1, 4 do
		local o = post.options[i]
		local f = P.opts[i]
		if o then
			local mark = o.key == post.recommended and paint(K.gold, "> ") or paint(K.dim, "  ")
			local eta = o.eta and TK.eta(o.hours) or "no estimate"
			local ahead = commas(o.ahead or 0) .. (o.aheadExact and "" or "+") .. " ahead"
			f:SetText(mark .. o.label .. "  " .. TK.short(o.price) .. "   " .. ahead .. "   " .. eta
				.. paint(K.dim, " (" .. (o.grade or "none") .. ")") .. "   net " .. TK.short(o.netTotal))
		else
			f:SetText("")
		end
	end
	if post.vendor then
		P.dVendor:SetText("Vendor " .. TK.short(post.vendor.total))
	else
		P.dVendor:SetText(paint(K.dim, "Vendor unknown"))
	end
end

UI.RegisterPage("bags", { build = buildBags, paint = paintBags })

function UI.ShowPost(id)
	local st = TK.uiState("bags")
	st.sel = tonumber(id)
	UI.Show("bags")
end

---------------------------------------------------------------------------
-- My auctions
---------------------------------------------------------------------------

local function buildAuctions(page)
	local P = {}
	local st = TK.uiState("auctions")
	-- this state is saved with the window: an armed cancel must never survive a reload
	st.cancelArm, st.cancelAllArm, st.cancelNote = nil, nil, nil
	P.head = TK.header(page, "My auctions", "undercut")
	P.bActive = button(page, "Active auctions", 130, 22, function()
		st.view = "active"
		UI.Refresh(true)
	end, nil, "undercut")
	P.bActive:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -26)
	P.bHist = button(page, "Posting history", 130, 22, function()
		st.view = "history"
		UI.Refresh(true)
	end, nil, "undercut:col:result")
	P.bHist:SetPoint("LEFT", P.bActive, "RIGHT", 6, 0)
	P.cancelAll = button(page, "Cancel all", 110, 22, function()
		local opts = {}
		if st.cancelAllArm then opts.confirmed = true end
		st.cancelArm = nil
		local r = TK.call("CancelUndercut", opts)
		if type(r) ~= "table" then
			st.cancelAllArm, st.cancelNote = nil, "Cancelling is not available."
		elseif r.reasonKey == "confirm" then
			st.cancelAllArm, st.cancelNote = true, r.reason
		elseif r.ok then
			st.cancelAllArm = nil
			st.cancelNote = (r.started and r.started > 0) and ("Cancelling " .. r.started .. " undercut auction" .. (r.started == 1 and "" or "s") .. ". The items come back by mail.") or (r.note or "None of your auctions is undercut.")
		else
			st.cancelAllArm, st.cancelNote = nil, r.reason
		end
		UI.Refresh(true)
	end, true, "undercut:cancelall")
	P.cancelAll:SetPoint("LEFT", P.bHist, "RIGHT", 6, 0)
	P.note = fs(page, 10, K.muted, "RIGHT")
	P.note:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -30)
	P.note:SetWidth(420)
	P.list = newList(page, 736, 320, 22, {
		fill = function(row, a)
			setItem(row, a.id)
			row.tint = nil
			if a.kind == "hist" then
				if row.b1 then row.b1:Hide() end
				if row.b2 then row.b2:Hide() end
				local now = Kit.modcall("Data", "Price", a.id)
				row.c[1]:SetText(paint(K.muted, "x" .. commas(a.quantity or 1)))
				row.c[2]:SetText(TK.short(a.price))
				row.c[3]:SetText(Kit.money(now))
				local diff
				if now and tonumber(a.price) and a.price > 0 then diff = (now - a.price) / a.price end
				row.c[4]:SetText(TK.pct(diff))
				row.c[5]:SetText(paint(K.muted, Kit.ago(a.time)))
				row.c[6]:SetText("")
				local chip = STATE_CHIP[a.state] or STATE_CHIP.active
				row.chip:Set(chip[1], chip[2])
				return
			end
			row.c[1]:SetText(paint(K.muted, "x" .. commas(a.quantity or 1)))
			row.c[2]:SetText(a.unit and TK.short(a.unit) or paint(K.dim, "-"))
			row.c[3]:SetText(a.cheapest and TK.short(a.cheapest) or paint(K.dim, "-"))
			if a.by then
				row.c[4]:SetText(TK.short(a.by) .. paint(K.dim, format(" %.0f%%", (a.byPct or 0) * 100)))
			else
				row.c[4]:SetText(paint(K.dim, "-"))
			end
			if a.unitsBelow then
				row.c[5]:SetText(commas(a.unitsBelow) .. (a.unitsBelowExact and "" or "+"))
			else
				row.c[5]:SetText(paint(K.dim, "-"))
			end
			row.c[6]:SetText(a.suggest and TK.short(a.suggest) or paint(K.dim, "-"))
			local chip = STATE_CHIP[a.state] or { "-", K.dim }
			row.chip:Set(chip[1], chip[2])
			local under = a.state == "undercut"
			if under then row.tint = { K.red[1], K.red[2], K.red[3], 0.08 } end
			if row.b1 then
				if under then
					row.b1:Show()
					row.b1.label:SetText(st.cancelArm == a.auctionID and "yes" or "x")
					row.b1.helpRef = "undercut:cancel"
				else
					row.b1:Hide()
				end
			end
			if row.b2 then
				if under then
					row.b2:Show()
					row.b2.label:SetText("repost")
					row.b2.helpRef = "undercut:repost"
				else
					row.b2:Hide()
				end
			end
		end,
		onClick = function(_, a, button)
			if button == "RightButton" then Kit.toggleWatch(a.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then Kit.linkItem(a.id)
			else UI.ShowItem(a.id) end
		end,
		onBtn1 = function(_, a)
			if a.kind == "hist" then return end
			local opts = {}
			if st.cancelArm == a.auctionID then opts.confirmed = true end
			st.cancelAllArm = nil
			local r = TK.call("CancelNow", a.auctionID, opts)
			if type(r) ~= "table" then
				st.cancelArm, st.cancelNote = nil, "Cancelling is not available."
			elseif r.ok then
				st.cancelArm, st.cancelNote = nil, nil
			elseif r.reasonKey == "confirm" then
				st.cancelArm, st.cancelNote = a.auctionID, r.reason
			else
				st.cancelArm, st.cancelNote = nil, r.reason
			end
			UI.Refresh(true)
		end,
		onBtn2 = function(_, a)
			if a.kind == "hist" then return end
			if UI.ShowSell then UI.ShowSell(a.id) end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -56)
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -384)
	P.foot:SetWidth(730)
	P.foot:SetWordWrap(true)
	P.foot:SetMaxLines(3)
	P.foot:SetJustifyV("TOP")
	return P
end

local function paintAuctions()
	local P = UI.PageOf("auctions")
	local st = TK.uiState("auctions")
	local view = st.view == "history" and "history" or "active"
	P.bActive:SetActive(view == "active")
	P.bHist:SetActive(view == "history")
	if P.cancelAll then
		if view == "history" then P.cancelAll:Hide()
		else
			P.cancelAll:Show()
			P.cancelAll.label:SetText(st.cancelAllArm and "Cancel all?" or "Cancel all")
		end
	end
	if view == "history" then
		P.list:SetLayout(HIST_LAYOUT)
		local posts = Kit.modcall("Data", "MyPosts", 400)
		if type(posts) ~= "table" then posts = {} end
		local rows = {}
		for _, p in ipairs(posts) do
			rows[#rows + 1] = { kind = "hist", id = p.id, quantity = p.quantity, price = p.price, time = p.time, state = p.state or "active" }
		end
		if #rows == 0 then
			P.list:SetEmpty("No posts recorded", "Auctions you post are remembered here with your price beside today's price. The ledger starts the first time this addon sees your auctions.")
		else
			P.list:SetEmpty("", "")
		end
		P.list:SetItems(rows)
		local under = 0
		for _, p in ipairs(posts) do
			local now = Kit.modcall("Data", "Price", p.id)
			if now and tonumber(p.price) and now < p.price then under = under + 1 end
		end
		P.note:SetText(commas(#rows) .. " posts, newest first")
		P.foot:SetText(commas(under) .. " now priced below what you posted. GONE is expired or cancelled; the ledger cannot tell which.")
		P.head.status:SetText("")
		return
	end
	P.list:SetLayout(ACTIVE_LAYOUT)
	-- the house only hands over your auctions when asked: ask when the list on show is not fresh
	TK.call("RefreshOwned")
	local r = TK.call("Undercuts")
	local rows = type(r) == "table" and r.ok and r.all or {}
	if type(r) ~= "table" or not r.ok or #rows == 0 then
		local title, sentence = TK.emptyText("auctions", r)
		P.list:SetEmpty(title, sentence)
	else
		P.list:SetEmpty("", "")
	end
	P.list:SetItems(rows)
	if type(r) == "table" and r.ok then
		local src = r.ownedSource or "unknown"
		local age = r.ownedAgeSeconds and r.ownedAgeSeconds > 0 and (" " .. TK.ageH(r.ownedAgeSeconds / 3600) .. " old") or ""
		P.note:SetText(format("%d undercut of %d checked%s", #r.rows, r.checked or 0, r.unchecked > 0 and (", " .. r.unchecked .. " with no book") or ""))
		if st.cancelNote then
			P.foot:SetText(st.cancelNote)
		else
			local from = src == "live" and "the auction house just now" or ("your " .. (src == "ledger" and "ledger" or "last visit") .. age .. " (open the auction house to refresh; a cancel needs the live list)")
			P.foot:SetText("Auctions read from " .. from .. ". A scan newer than your last post is what the comparison uses. The x button cancels one undercut auction, and Cancel all cancels every one: the first click states the cost, the second click sends it. The items come back by mail; repost opens the Post page on that item.")
		end
		local left = rows[1] and leftText(rows[1].timeLeft)
		P.head.status:SetText(#r.rows > 0 and paint(K.red, #r.rows .. " undercut") or "None undercut")
		if left and not st.cancelNote then P.foot:SetText(P.foot:GetText() .. "  First row has " .. left .. " left.") end
	else
		P.note:SetText("")
		P.foot:SetText(type(r) == "table" and r.reason or "")
		P.head.status:SetText(type(r) == "table" and r.reason and paint(K.gold, r.reason) or "")
	end
end

UI.RegisterPage("auctions", { build = buildAuctions, paint = paintAuctions })
