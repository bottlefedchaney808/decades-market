local ADDON, ns = ... -- luacheck: ignore ADDON

-- Decades Market: the trading window. One movable 760x500 frame, drawn entirely from solid colour
-- textures (Interface\Buttons\WHITE8X8 backdrops and SetColorTexture), so no art file is needed.
-- Created on first show. Everything it reads goes through the ns contract; every module may be
-- missing, and a missing one shows a designed empty state instead of an error.

local UI = ns.UI or {}
ns.UI = UI

local floor, max, min = math.floor, math.max, math.min
local format = string.format

---------------------------------------------------------------------------
-- Palette
---------------------------------------------------------------------------

local K = {
	bg = { 0.06, 0.07, 0.09, 0.96 },
	solid = { 0.06, 0.07, 0.09, 1 },
	panel = { 0.085, 0.095, 0.12, 1 },
	panel2 = { 0.115, 0.13, 0.16, 1 },
	border = { 0.19, 0.21, 0.27, 1 },
	text = { 0.88, 0.90, 0.94, 1 },
	muted = { 0.54, 0.58, 0.67, 1 },
	dim = { 0.36, 0.39, 0.47, 1 },
	gold = { 1.0, 0.82, 0.0, 1 },
	green = { 0.30, 0.80, 0.45, 1 },
	red = { 0.93, 0.33, 0.31, 1 },
	steel = { 0.38, 0.47, 0.64, 1 },
	blue = { 0.55, 0.70, 0.95, 1 },
}

local WHITE = "Interface\\Buttons\\WHITE8X8"
local QMARK = "Interface\\Icons\\INV_Misc_QuestionMark"
local BACKDROP = {
	bgFile = WHITE,
	edgeFile = WHITE,
	edgeSize = 1,
	insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

local function hex(c)
	return format("%02x%02x%02x", floor(c[1] * 255 + 0.5), floor(c[2] * 255 + 0.5), floor(c[3] * 255 + 0.5))
end

local function paint(c, s)
	return "|cff" .. hex(c) .. tostring(s) .. "|r"
end

local function sc(tex, c, a)
	tex:SetColorTexture(c[1], c[2], c[3], a or c[4] or 1)
end

---------------------------------------------------------------------------
-- Safe access to the rest of the addon
---------------------------------------------------------------------------

local function modcall(mod, name, ...)
	local m = ns[mod]
	local f = type(m) == "table" and m[name] or nil
	if type(f) ~= "function" then return nil end
	local ok, res = pcall(f, ...)
	if ok then return res end
	return nil
end

local function dcall(name, ...) return modcall("Data", name, ...) end
local function wcall(name, ...) return modcall("Watch", name, ...) end

local function money(c)
	c = tonumber(c)
	if not c then return paint(K.dim, "-") end
	c = floor(c + 0.5)
	local s = modcall("Util", "FormatMoney", c)
	if type(s) == "string" then return s end
	local g, sv, cc = floor(c / 10000), floor((c % 10000) / 100), c % 100
	if g > 0 then return format("%dg %ds %dc", g, sv, cc) end
	if sv > 0 then return format("%ds %dc", sv, cc) end
	return format("%dc", cc)
end

local function plainMoney(c)
	c = tonumber(c)
	if not c or c <= 0 then return "" end
	c = floor(c + 0.5)
	local g, s, cc = floor(c / 10000), floor((c % 10000) / 100), c % 100
	local out = {}
	if g > 0 then out[#out + 1] = format("%dg", g) end
	if s > 0 then out[#out + 1] = format("%ds", s) end
	if cc > 0 then out[#out + 1] = format("%dc", cc) end
	return table.concat(out, " ")
end

local function pct(n)
	n = tonumber(n)
	if not n then return paint(K.dim, "-") end
	local s = modcall("Util", "Pct", n)
	if type(s) == "string" then return s end
	local col = n > 0 and K.green or (n < 0 and K.red or K.muted)
	return paint(col, format("%+.1f%%", n))
end

local function commas(n)
	n = floor((tonumber(n) or 0) + 0.5)
	local s = format("%d", n)
	local k
	repeat
		s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
	until k == 0
	return s
end

local function ago(t)
	t = tonumber(t)
	if not t then return "-" end
	local d = time() - t
	if d < 0 then d = 0 end
	if d < 60 then return "just now" end
	if d < 3600 then return format("%dm ago", floor(d / 60)) end
	if d < 86400 then return format("%dh ago", floor(d / 3600)) end
	return format("%dd ago", floor(d / 86400))
end

local function trim(s)
	return ((tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")))
end

local function itemInfo(id)
	local ok, name, link, quality, icon = pcall(function() return ns.Util.ItemInfo(id) end)
	if ok then return name, link, quality, icon end
end

local function itemLabel(id)
	local ok, s = pcall(function() return ns.Util.ItemLabel(id) end)
	if ok and type(s) == "string" then return s end
	return "item " .. tostring(id)
end

local function settings()
	return ns.db and ns.db.settings or nil
end

local function windowSettings()
	local s = settings()
	if not s then return nil end
	if type(s.window) ~= "table" then s.window = { point = "CENTER", x = 0, y = 0, tab = "pulse" } end
	return s.window
end

---------------------------------------------------------------------------
-- Small widgets
---------------------------------------------------------------------------

local function applyFont(obj, size, flags)
	if GameFontNormal then pcall(obj.SetFontObject, obj, GameFontNormal) end
	pcall(obj.SetFont, obj, STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", size, flags or "")
end

local function fs(parent, size, col, justify)
	local t = parent:CreateFontString(nil, "OVERLAY")
	applyFont(t, size)
	col = col or K.text
	t:SetTextColor(col[1], col[2], col[3], col[4] or 1)
	t:SetJustifyH(justify or "LEFT")
	t:SetWordWrap(false)
	return t
end

local function box(parent, w, h, fill, border)
	local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
	if w then f:SetSize(w, h) end
	f:SetBackdrop(BACKDROP)
	fill = fill or K.panel
	border = border or K.border
	f:SetBackdropColor(fill[1], fill[2], fill[3], fill[4] or 1)
	f:SetBackdropBorderColor(border[1], border[2], border[3], border[4] or 1)
	return f
end

local function button(parent, text, w, h, onClick, accent)
	local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
	b:SetSize(w, h)
	b:SetBackdrop(BACKDROP)
	b.accent = accent and true or false
	b.label = fs(b, 11, accent and K.gold or K.text, "CENTER")
	b.label:SetPoint("CENTER")
	b.label:SetText(text or "")
	b.onClick = onClick
	function b.Restyle(self, hot)
		local fill = hot and K.panel2 or K.panel
		local edge = (self.active or hot) and K.gold or K.border
		if self.accent and not hot and not self.active then edge = { 0.55, 0.45, 0.0, 1 } end
		self:SetBackdropColor(fill[1], fill[2], fill[3], 1)
		self:SetBackdropBorderColor(edge[1], edge[2], edge[3], 1)
		local lc = (self.active or self.accent) and K.gold or K.text
		self.label:SetTextColor(lc[1], lc[2], lc[3], 1)
	end
	function b.SetActive(self, on)
		self.active = on and true or false
		self:Restyle(false)
	end
	b:RegisterForClicks("LeftButtonUp")
	b:SetScript("OnEnter", function(self) self:Restyle(true) end)
	b:SetScript("OnLeave", function(self) self:Restyle(false) end)
	b:SetScript("OnClick", function(self) if self.onClick then self.onClick(self) end end)
	b:Restyle(false)
	return b
end

-- A text input on a dark well. Returns the well; .edit is the EditBox.
local function newEdit(parent, w, h, placeholder, onEnter)
	local well = box(parent, w, h, K.solid, K.border)
	local e = CreateFrame("EditBox", nil, well)
	e:SetPoint("TOPLEFT", well, "TOPLEFT", 6, -2)
	e:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -6, 2)
	e:SetAutoFocus(false)
	applyFont(e, 12)
	e:SetTextColor(K.text[1], K.text[2], K.text[3], 1)
	well.edit = e
	well.hint = fs(well, 11, K.dim, "LEFT")
	well.hint:SetPoint("LEFT", well, "LEFT", 7, 0)
	well.hint:SetText(placeholder or "")
	function well.SetText(self, text)
		self.edit:SetText(text or "")
		if (text or "") == "" then self.hint:Show() else self.hint:Hide() end
	end
	function well.GetText(self) return self.edit:GetText() or "" end
	e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	e:SetScript("OnEnterPressed", function(self)
		self:ClearFocus()
		if onEnter then onEnter(self:GetText() or "", well) end
	end)
	e:SetScript("OnTextChanged", function(self)
		local t = self:GetText()
		if t == nil or t == "" then well.hint:Show() else well.hint:Hide() end
	end)
	e:SetScript("OnEditFocusGained", function() well:SetBackdropBorderColor(K.gold[1], K.gold[2], K.gold[3], 1) end)
	e:SetScript("OnEditFocusLost", function() well:SetBackdropBorderColor(K.border[1], K.border[2], K.border[3], 1) end)
	return well
end

-- A checkbox with a title and a one-line description.
local function newCheck(parent, w, title, desc, onChange)
	local b = CreateFrame("CheckButton", nil, parent)
	b:SetSize(w, 44)
	b.box = box(b, 16, 16, K.solid, K.border)
	b.box:SetPoint("TOPLEFT", b, "TOPLEFT", 0, -2)
	b.box:EnableMouse(false)
	b.mark = b.box:CreateTexture(nil, "ARTWORK")
	b.mark:SetPoint("TOPLEFT", b.box, "TOPLEFT", 4, -4)
	b.mark:SetPoint("BOTTOMRIGHT", b.box, "BOTTOMRIGHT", -4, 4)
	sc(b.mark, K.gold)
	b.title = fs(b, 12, K.text, "LEFT")
	b.title:SetPoint("TOPLEFT", b, "TOPLEFT", 26, -2)
	b.title:SetText(title)
	b.desc = fs(b, 10, K.muted, "LEFT")
	b.desc:SetPoint("TOPLEFT", b, "TOPLEFT", 26, -19)
	b.desc:SetWidth(w - 32)
	b.desc:SetWordWrap(true)
	b.desc:SetMaxLines(2)
	b.desc:SetJustifyV("TOP")
	b.desc:SetText(desc)
	function b.Sync(self, on)
		self:SetChecked(on and true or false)
		if on then self.mark:Show() else self.mark:Hide() end
		local e = on and K.gold or K.border
		self.box:SetBackdropBorderColor(e[1], e[2], e[3], 1)
	end
	b:RegisterForClicks("LeftButtonUp")
	b:SetScript("OnClick", function(self)
		local on = self:GetChecked() and true or false
		self:Sync(on)
		if onChange then onChange(on) end
	end)
	b:Sync(false)
	return b
end

local function panel(parent, x, y, w, h, title)
	local p = box(parent, w, h, K.panel, K.border)
	p:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
	if title then
		p.title = fs(p, 10, K.gold, "LEFT")
		p.title:SetPoint("TOPLEFT", p, "TOPLEFT", 12, -9)
		p.title:SetText(title)
	end
	return p
end

-- The 7-bar sparkline: 40x14, bars scaled to the row's own min-max, newest bar in the accent colour.
local SPARK_W, SPARK_H = 40, 14
local function newSpark(parent)
	local s = CreateFrame("Frame", nil, parent)
	s:SetSize(SPARK_W, SPARK_H)
	s.bars = {}
	for i = 1, 7 do
		local t = s:CreateTexture(nil, "ARTWORK")
		t:SetWidth(4)
		t:SetHeight(1)
		t:SetPoint("BOTTOMLEFT", s, "BOTTOMLEFT", (i - 1) * 6, 0)
		s.bars[i] = t
	end
	function s.Set(self, id)
		local hist = dcall("History", id, 7)
		local vals = {}
		if type(hist) == "table" then
			for i = 1, #hist do
				local h = hist[i]
				local v = tonumber(h.high) or tonumber(h.low)
				if v then vals[#vals + 1] = v end
			end
		end
		self:SetValues(vals)
	end
	-- vals: the last 7 numbers or fewer, oldest first (an item's days, or a category index)
	function s.SetValues(self, vals)
		vals = vals or {}
		local n = #vals
		local lo, hi
		for i = 1, n do
			if not lo or vals[i] < lo then lo = vals[i] end
			if not hi or vals[i] > hi then hi = vals[i] end
		end
		for k = 1, 7 do
			local bar = self.bars[k]
			local idx = n - 7 + k
			if idx < 1 then
				bar:SetHeight(1)
				bar:SetColorTexture(K.dim[1], K.dim[2], K.dim[3], 0.35)
			else
				local h
				if hi and hi > lo then
					h = 3 + floor((vals[idx] - lo) / (hi - lo) * 11 + 0.5)
				else
					h = 7
				end
				bar:SetHeight(h)
				if idx == n then
					bar:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 1)
				else
					bar:SetColorTexture(K.steel[1], K.steel[2], K.steel[3], 0.9)
				end
			end
		end
	end
	return s
end

-- A small coloured label ("AH", "VENDOR", "BELOW").
local function newChip(parent)
	local c = CreateFrame("Frame", nil, parent)
	c:SetSize(60, 16)
	c.bg = c:CreateTexture(nil, "BACKGROUND")
	c.bg:SetAllPoints()
	c.tx = fs(c, 10, K.text, "CENTER")
	c.tx:SetPoint("CENTER")
	function c.Set(self, text, col)
		self.tx:SetText(text)
		self.tx:SetTextColor(col[1], col[2], col[3], 1)
		sc(self.bg, col, 0.16)
	end
	return c
end

---------------------------------------------------------------------------
-- Trend arrow: a shape built from solid-colour textures (no font glyph, no rotation).
-- One component, one classification (ns.Data.Classify), so the arrow means the same
-- thing in every list, tile and card. Three strengths each way, a bar for flat and a
-- short dim bar when there is not enough history. Created once; Set resets all of it.
---------------------------------------------------------------------------

local ARROW_W, ARROW_H = 11, 14
-- Up-arrow pieces by strength, each { width, y from the top, height } in an 11x14 box. The
-- head is rows of width 1, 3, 5, 7; strength 3 stacks two heads. Down is the same list
-- mirrored top to bottom.
local ARROW_SHAPES = {
	[1] = { { 1, 5, 1 }, { 3, 6, 1 }, { 5, 7, 1 } },
	[2] = { { 1, 2, 1 }, { 3, 3, 1 }, { 5, 4, 1 }, { 7, 5, 1 }, { 3, 6, 6 } },
	[3] = { { 1, 0, 1 }, { 3, 1, 1 }, { 5, 2, 1 }, { 7, 3, 1 }, { 1, 4, 1 }, { 3, 5, 1 }, { 5, 6, 1 }, { 7, 7, 1 }, { 3, 8, 6 } },
}
local ARROW_PIECES = 9

local function newArrow(parent)
	local a = CreateFrame("Frame", nil, parent)
	a:SetSize(ARROW_W, ARROW_H)
	a.pieces = {}
	for i = 1, ARROW_PIECES do
		local t = a:CreateTexture(nil, "ARTWORK")
		t:Hide()
		a.pieces[i] = t
	end
	-- tr = a trend table from ns.Data.Trend / Classify, or nil
	function a.Set(self, tr)
		for i = 1, ARROW_PIECES do self.pieces[i]:Hide() end
		self:SetAlpha(1)
		local function put(i, w, y, h, col, alpha)
			local t = self.pieces[i]
			t:ClearAllPoints()
			t:SetPoint("TOPLEFT", self, "TOPLEFT", floor((ARROW_W - w) / 2), -y)
			t:SetSize(w, h)
			t:SetColorTexture(col[1], col[2], col[3], alpha or 1)
			t:Show()
		end
		if type(tr) ~= "table" or tr.dir == nil or tr.dir == "none" then
			put(1, 5, 6, 2, K.dim, 0.7)
			self.kind = "none"
			return
		end
		if tr.dir == "flat" or (tr.strength or 0) < 1 then
			put(1, 9, 6, 2, K.muted, 1)
			self.kind = "flat"
			return
		end
		local up = tr.dir == "up"
		local col = up and K.green or K.red
		local shape = ARROW_SHAPES[min(3, floor(tr.strength))] or ARROW_SHAPES[1]
		for i, p in ipairs(shape) do
			local y = p[2]
			if not up then y = ARROW_H - p[2] - p[3] end
			put(i, p[1], y, p[3], col, 1)
		end
		if tr.age and tr.age > 3 then self:SetAlpha(0.5) end -- an old price: the arrow fades
		self.kind = tr.dir .. floor(tr.strength)
	end
	return a
end

---------------------------------------------------------------------------
-- Range bar: the 14-day low to high as a track, a gold marker where the price sits and a white
-- tick for the average. Compact (rows) is just the bar; full adds the numbers and a caption.
---------------------------------------------------------------------------

local RANGE_MARK_W = 3

local function newRange(parent, w, compact)
	local r = CreateFrame("Frame", nil, parent)
	r.w, r.compact = w, compact and true or false
	local barH = compact and 5 or 10
	local top = compact and 0 or 16
	r:SetSize(w, compact and 12 or 50)
	r.track = r:CreateTexture(nil, "BACKGROUND")
	r.track:SetPoint("TOPLEFT", r, "TOPLEFT", 0, -(top + (compact and 3 or 4)))
	r.track:SetSize(w, barH)
	r.track:SetColorTexture(1, 1, 1, 0.10)
	r.fill = r:CreateTexture(nil, "BORDER")
	r.fill:SetPoint("TOPLEFT", r.track, "TOPLEFT", 0, 0)
	r.fill:SetSize(1, barH)
	r.fill:Hide()
	r.avg = r:CreateTexture(nil, "ARTWORK")
	r.avg:SetSize(1, barH + (compact and 2 or 6))
	r.avg:Hide()
	r.mark = r:CreateTexture(nil, "OVERLAY")
	r.mark:SetSize(RANGE_MARK_W, barH + (compact and 4 or 10))
	r.mark:Hide()
	if not compact then
		-- the cheap / dear zones: faint dividers at a fifth and four fifths of the bar
		r.z1 = r:CreateTexture(nil, "ARTWORK")
		r.z2 = r:CreateTexture(nil, "ARTWORK")
		for _, z in ipairs({ r.z1, r.z2 }) do
			z:SetSize(1, barH)
			z:SetColorTexture(1, 1, 1, 0.22)
			z:Hide()
		end
		r.caption = fs(r, 11, K.text, "LEFT")
		r.caption:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
		r.caption:SetWidth(w * 0.55)
		r.avgNote = fs(r, 10, K.muted, "RIGHT")
		r.avgNote:SetPoint("TOPRIGHT", r, "TOPRIGHT", 0, 0)
		r.avgNote:SetWidth(w * 0.43)
		r.loTxt = fs(r, 10, K.muted, "LEFT")
		r.loTxt:SetPoint("TOPLEFT", r, "TOPLEFT", 0, -(top + 22))
		r.loTxt:SetWidth(w * 0.4)
		r.hiTxt = fs(r, 10, K.muted, "RIGHT")
		r.hiTxt:SetPoint("TOPRIGHT", r, "TOPRIGHT", 0, -(top + 22))
		r.hiTxt:SetWidth(w * 0.4)
	end

	local function zoneWord(pos)
		if pos <= 0.2 then return "Cheap right now: near the 14-day low" end
		if pos < 0.4 then return "Lower part of its 14-day range" end
		if pos <= 0.6 then return "Middle of its 14-day range" end
		if pos < 0.8 then return "Upper part of its 14-day range" end
		return "Expensive right now: near the 14-day high"
	end
	-- info = ns.Data.Range(id), or nil
	function r.Set(self, info)
		self.fill:Hide()
		self.avg:Hide()
		self.mark:Hide()
		if not self.compact then
			self.z1:Hide()
			self.z2:Hide()
			self.loTxt:SetText("")
			self.hiTxt:SetText("")
			self.avgNote:SetText("")
		end
		if type(info) ~= "table" or not info.lo or not info.hi or info.flat or (info.n or 0) < 2 then
			if not self.compact then
				local why = "No range yet: needs two or more scan days"
				if type(info) == "table" and info.flat and (info.n or 0) >= 2 then why = "The price has not moved in its recorded days" end
				self.caption:SetText(paint(K.muted, why))
			end
			return
		end
		local usable = self.w - RANGE_MARK_W
		local function xOf(v)
			local f = (v - info.lo) / (info.hi - info.lo)
			if f < 0 then f = 0 elseif f > 1 then f = 1 end
			return floor(f * usable + 0.5)
		end
		local px = xOf(info.price)
		self.fill:SetWidth(max(1, px + 1))
		self.fill:SetColorTexture(K.steel[1], K.steel[2], K.steel[3], self.compact and 0.55 or 0.45)
		self.fill:Show()
		self.avg:ClearAllPoints()
		self.avg:SetPoint("TOPLEFT", self.track, "TOPLEFT", xOf(info.avg or info.price) + 1, self.compact and 1 or 3)
		self.avg:SetColorTexture(1, 1, 1, 0.85)
		self.avg:Show()
		self.mark:ClearAllPoints()
		self.mark:SetPoint("TOPLEFT", self.track, "TOPLEFT", px, self.compact and 2 or 5)
		self.mark:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 1)
		self.mark:Show()
		if not self.compact then
			self.z1:ClearAllPoints()
			self.z1:SetPoint("TOPLEFT", self.track, "TOPLEFT", floor(usable * 0.2), 0)
			self.z2:ClearAllPoints()
			self.z2:SetPoint("TOPLEFT", self.track, "TOPLEFT", floor(usable * 0.8), 0)
			self.z1:Show()
			self.z2:Show()
			self.caption:SetText(zoneWord(info.pos or 0.5))
			self.avgNote:SetText("white tick: average " .. money(info.avg))
			self.loTxt:SetText("low " .. money(info.lo))
			self.hiTxt:SetText("high " .. money(info.hi))
		end
	end
	return r
end

---------------------------------------------------------------------------
-- Bar chart (median history on the Pulse tab, 14-day card)
---------------------------------------------------------------------------

local PAD_L, X_LABEL_H = 74, 16

local function newChart(parent, w, h, maxBars, interactive)
	local c = CreateFrame("Frame", nil, parent)
	c:SetSize(w, h)
	c.maxBars = maxBars
	c.plotW = w - PAD_L - 6
	c.plotH = h - X_LABEL_H - 6
	c.grid, c.bars, c.whisk, c.hot = {}, {}, {}, {}
	for k = 1, 3 do
		local g = c:CreateTexture(nil, "BACKGROUND")
		g:SetColorTexture(1, 1, 1, 0.06)
		g:SetHeight(1)
		g:SetWidth(c.plotW)
		g:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", PAD_L, X_LABEL_H + (k - 1) * floor(c.plotH / 2))
		c.grid[k] = g
	end
	c.yTop = fs(c, 10, K.muted, "RIGHT")
	c.yTop:SetPoint("RIGHT", c, "BOTTOMLEFT", PAD_L - 8, X_LABEL_H + 2 * floor(c.plotH / 2))
	c.yBot = fs(c, 10, K.muted, "RIGHT")
	c.yBot:SetPoint("RIGHT", c, "BOTTOMLEFT", PAD_L - 8, X_LABEL_H)
	c.xFirst = fs(c, 10, K.muted, "LEFT")
	c.xFirst:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", PAD_L, 0)
	c.xLast = fs(c, 10, K.muted, "RIGHT")
	c.xLast:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -6, 0)
	for i = 1, maxBars do
		local b = c:CreateTexture(nil, "ARTWORK")
		b:Hide()
		c.bars[i] = b
		local wk = c:CreateTexture(nil, "OVERLAY")
		wk:Hide()
		c.whisk[i] = wk
		if interactive then
			local hot = CreateFrame("Button", nil, c)
			hot:Hide()
			hot:SetScript("OnEnter", function(self)
				if self.tip and GameTooltip then
					GameTooltip:SetOwner(self, "ANCHOR_TOP")
					GameTooltip:SetText(self.tip[1] or "", K.gold[1], K.gold[2], K.gold[3])
					for j = 2, #self.tip do
						GameTooltip:AddLine(self.tip[j], K.text[1], K.text[2], K.text[3])
					end
					GameTooltip:Show()
				end
			end)
			hot:SetScript("OnLeave", function(self)
				if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
			end)
			c.hot[i] = hot
		end
	end

	function c.Clear(self)
		for i = 1, self.maxBars do
			self.bars[i]:Hide()
			self.whisk[i]:Hide()
			if self.hot[i] then self.hot[i]:Hide() end
		end
		self.yTop:SetText("")
		self.yBot:SetText("")
		self.xFirst:SetText("")
		self.xLast:SetText("")
	end

	-- points: array of { top =, lo =, hi =, tip = { lines } } oldest to newest.
	function c.Set(self, points, o)
		o = o or {}
		self:Clear()
		local n = #points
		if n == 0 then return end
		local start = max(1, n - self.maxBars + 1)
		local count = n - start + 1
		local lo, hi
		for i = start, n do
			local p = points[i]
			local a = p.lo or p.top
			local b = max(p.hi or p.top, p.top)
			if not lo or a < lo then lo = a end
			if not hi or b > hi then hi = b end
		end
		local ymin, ymax
		local range = hi - lo
		if range <= 0 then
			ymin, ymax = lo * 0.8, hi * 1.05 + 1
		else
			ymin, ymax = max(0, lo - range * 0.25), hi + range * 0.12
		end
		local span = ymax - ymin
		if span <= 0 then span = 1 end
		self.yTop:SetText(money(ymax))
		self.yBot:SetText(money(ymin))
		self.xFirst:SetText(o.xFirst or "")
		self.xLast:SetText(o.xLast or "")
		local slot = self.plotW / count
		local barW = max(2, floor(slot * 0.62))
		for k = 1, count do
			local p = points[start + k - 1]
			local x0 = PAD_L + floor((k - 1) * slot + (slot - barW) / 2 + 0.5)
			local hpx = max(2, floor((p.top - ymin) / span * self.plotH + 0.5))
			local bar = self.bars[k]
			bar:ClearAllPoints()
			bar:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x0, X_LABEL_H)
			bar:SetSize(barW, hpx)
			if k == count then
				bar:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 1)
			else
				bar:SetColorTexture(K.steel[1], K.steel[2], K.steel[3], 0.9)
			end
			bar:Show()
			local wk = self.whisk[k]
			if p.lo and p.hi and p.lo < p.hi then
				local y1 = floor((p.lo - ymin) / span * self.plotH + 0.5)
				local y2 = floor((p.hi - ymin) / span * self.plotH + 0.5)
				wk:ClearAllPoints()
				wk:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x0 + floor(barW / 2) - 1, X_LABEL_H + y1)
				wk:SetSize(2, max(1, y2 - y1))
				if k == count then
					wk:SetColorTexture(0.25, 0.2, 0.0, 0.95)
				else
					wk:SetColorTexture(0.85, 0.9, 1.0, 0.9)
				end
				wk:Show()
			end
			local hot = self.hot[k]
			if hot then
				hot:ClearAllPoints()
				hot:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", PAD_L + floor((k - 1) * slot), X_LABEL_H)
				hot:SetSize(max(2, floor(slot)), self.plotH)
				hot.tip = p.tip
				hot:Show()
			end
		end
	end
	return c
end

---------------------------------------------------------------------------
-- Item actions
---------------------------------------------------------------------------

local function itemTip(owner, id)
	if not GameTooltip then return end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	local ok = false
	if GameTooltip.SetItemByID then ok = pcall(GameTooltip.SetItemByID, GameTooltip, id) end
	if not ok then GameTooltip:SetText(itemLabel(id)) end
	GameTooltip:AddLine("Click: details   Shift-click: link   Right-click: watch", K.muted[1], K.muted[2], K.muted[3])
	GameTooltip:Show()
end

local function hideTip(owner)
	if GameTooltip and GameTooltip:GetOwner() == owner then GameTooltip:Hide() end
end

local function linkItem(id)
	local _, link = itemInfo(id)
	if type(link) ~= "string" then
		if ns.Print then ns.Print("That item is not cached yet; hover it for a moment and try again.") end
		return
	end
	local insert = (ChatFrameUtil and ChatFrameUtil.InsertLink) or rawget(_G, "ChatEdit_InsertLink")
	local took = false
	if type(insert) == "function" then
		local ok, res = pcall(insert, link)
		took = ok and res and true or false
	end
	if not took and ns.Print then ns.Print(link) end
end

local function toggleWatch(id)
	if type(ns.Watch) ~= "table" or not ns.Watch.Add then
		if ns.Print then ns.Print("The watchlist is not available.") end
		return
	end
	if wcall("Has", id) then
		wcall("Remove", id)
		if ns.Print then ns.Print("Stopped watching " .. itemLabel(id)) end
	else
		wcall("Add", id)
		if ns.Print then ns.Print("Watching " .. itemLabel(id)) end
	end
end

local function rowClick(row, button)
	local id = row.id
	if not id then return end
	if button == "RightButton" then
		toggleWatch(id)
	elseif IsShiftKeyDown and IsShiftKeyDown() then
		linkItem(id)
	else
		UI.ShowItem(id)
	end
end

---------------------------------------------------------------------------
-- The virtual list: a fixed pool of rows, mouse wheel, a thin draggable thumb
---------------------------------------------------------------------------

local SB = 10 -- right-hand room for the scrollbar

local function paintRowBg(row, list)
	local t = row.tint
	if t then
		row.bg:SetColorTexture(t[1], t[2], t[3], t[4] or 0.1)
	elseif row.index and row.index % 2 == 0 then
		row.bg:SetColorTexture(1, 1, 1, 0.025)
	else
		row.bg:SetColorTexture(1, 1, 1, 0)
	end
	if list.selectedId ~= nil and row.id == list.selectedId then row.bar:Show() else row.bar:Hide() end
end

local RANGE_W = 44 -- compact range bar in rows

local function applyLayout(row, lay)
	row.layout = lay
	local edge = 0
	for i = 1, 5 do
		local c = row.c[i]
		local def = lay.cols and lay.cols[i]
		if def then
			c:ClearAllPoints()
			c:SetPoint("RIGHT", row, "RIGHT", -def.right, 0)
			c:SetWidth(def.w)
			c:SetJustifyH(def.align or "RIGHT")
			c:Show()
			edge = max(edge, def.right + def.w)
		else
			c:Hide()
		end
	end
	if lay.spark then
		row.spark:ClearAllPoints()
		row.spark:SetPoint("RIGHT", row, "RIGHT", -lay.spark.right, 0)
		row.spark:Show()
		edge = max(edge, lay.spark.right + SPARK_W)
	else
		row.spark:Hide()
	end
	if lay.arrow then
		row.arrow:ClearAllPoints()
		row.arrow:SetPoint("RIGHT", row, "RIGHT", -lay.arrow.right, 0)
		row.arrow:Show()
		edge = max(edge, lay.arrow.right + ARROW_W)
	else
		row.arrow:Hide()
	end
	if lay.range then
		row.range:ClearAllPoints()
		row.range:SetPoint("RIGHT", row, "RIGHT", -lay.range.right, 0)
		row.range:Show()
		edge = max(edge, lay.range.right + RANGE_W)
	else
		row.range:Hide()
	end
	if lay.chip then
		row.chip:ClearAllPoints()
		row.chip:SetPoint("RIGHT", row, "RIGHT", -lay.chip.right, 0)
		row.chip:SetWidth(lay.chip.w)
		row.chip:Show()
		edge = max(edge, lay.chip.right + lay.chip.w)
	else
		row.chip:Hide()
	end
	local btns = { row.b1, row.b2 }
	local defs = { lay.btn1, lay.btn2 }
	for i = 1, 2 do
		local b, def = btns[i], defs[i]
		if def then
			b:ClearAllPoints()
			b:SetPoint("RIGHT", row, "RIGHT", -def.right, 0)
			b.label:SetText(def.text or "")
			b:Show()
			edge = max(edge, def.right + 22)
		else
			b:Hide()
		end
	end
	row.name:ClearAllPoints()
	row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
	row.name:SetPoint("RIGHT", row, "RIGHT", -(edge + 8), 0)
end

local function buildRow(L, i)
	local rowH = L.rowH
	local f = L.frame
	local r = CreateFrame("Button", nil, f)
	r:SetHeight(rowH)
	r:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1 - (i - 1) * rowH)
	r:SetPoint("TOPRIGHT", f, "TOPRIGHT", -SB, -1 - (i - 1) * rowH)
	r.bg = r:CreateTexture(nil, "BACKGROUND")
	r.bg:SetAllPoints()
	r.hov = r:CreateTexture(nil, "BORDER")
	r.hov:SetAllPoints()
	r.hov:SetColorTexture(1, 1, 1, 0.07)
	r.hov:Hide()
	r.bar = r:CreateTexture(nil, "ARTWORK")
	sc(r.bar, K.gold)
	r.bar:SetWidth(2)
	r.bar:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
	r.bar:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0)
	r.bar:Hide()
	local isz = rowH - 6
	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.icon:SetSize(isz, isz)
	r.icon:SetPoint("LEFT", r, "LEFT", 8, 0)
	r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	r.name = fs(r, 12, K.text, "LEFT")
	r.c = {}
	for k = 1, 5 do
		r.c[k] = fs(r, 12, K.text, "RIGHT")
	end
	r.spark = newSpark(r)
	r.arrow = newArrow(r)
	r.range = newRange(r, RANGE_W, true)
	r.chip = newChip(r)
	r.b1 = button(r, "", 22, rowH - 6, function() if L.opts.onBtn1 and r.item ~= nil then L.opts.onBtn1(r, r.item) end end)
	r.b2 = button(r, "", 22, rowH - 6, function() if L.opts.onBtn2 and r.item ~= nil then L.opts.onBtn2(r, r.item) end end)
	r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	r:SetScript("OnEnter", function(self)
		self.hov:Show()
		if self.id then itemTip(self, self.id) end
	end)
	r:SetScript("OnLeave", function(self)
		self.hov:Hide()
		hideTip(self)
	end)
	r:SetScript("OnClick", function(self, button)
		if self.item == nil then return end
		if L.opts.onClick then L.opts.onClick(self, self.item, button) else rowClick(self, button) end
	end)
	r:Hide()
	return r
end

local function newList(parent, w, h, rowH, opts)
	local L = { rowH = rowH, items = {}, offset = 0, opts = opts, vis = floor((h - 2) / rowH), rows = {}, heads = {} }
	local f = box(parent, w, L.vis * rowH + 2, K.panel, K.border)
	L.frame = f
	L.trackH = L.vis * rowH - 2
	for i = 1, L.vis do L.rows[i] = buildRow(L, i) end

	local track = CreateFrame("Frame", nil, f)
	track:SetWidth(5)
	track:SetPoint("TOPRIGHT", f, "TOPRIGHT", -2, -2)
	track:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
	local tt = track:CreateTexture(nil, "BACKGROUND")
	tt:SetAllPoints()
	tt:SetColorTexture(1, 1, 1, 0.05)
	local thumb = CreateFrame("Button", nil, track)
	thumb:SetWidth(5)
	thumb:SetHeight(20)
	thumb.fill = thumb:CreateTexture(nil, "ARTWORK")
	thumb.fill:SetAllPoints()
	thumb.fill:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 0.55)
	thumb:Hide()
	track:Hide()
	L.track, L.thumb = track, thumb

	local function stopDrag() f:SetScript("OnUpdate", nil) end
	thumb:SetScript("OnMouseDown", function()
		local _, cy = GetCursorPosition()
		local scale = f:GetEffectiveScale()
		if type(scale) ~= "number" or scale <= 0 then scale = 1 end
		L.dragY, L.dragOff = cy / scale, L.offset
		f:SetScript("OnUpdate", function()
			local _, y = GetCursorPosition()
			local sc2 = f:GetEffectiveScale()
			if type(sc2) ~= "number" or sc2 <= 0 then sc2 = 1 end
			local room = (L.trackH or 0) - (L.thumbH or 0)
			local maxOff = max(1, #L.items - L.vis)
			if room > 0 then
				L:ScrollTo(L.dragOff + floor((L.dragY - y / sc2) / room * maxOff + 0.5))
			end
		end)
	end)
	thumb:SetScript("OnMouseUp", stopDrag)
	thumb:SetScript("OnHide", stopDrag)
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta) L:ScrollTo(L.offset - delta * 3) end)

	-- Empty state: a gold dash, a title and one sentence about what will fill the list.
	local eb = CreateFrame("Frame", nil, f)
	eb:SetSize(380, 96)
	eb:SetPoint("CENTER", f, "CENTER", 0, 0)
	eb.dash = eb:CreateTexture(nil, "ARTWORK")
	eb.dash:SetSize(28, 2)
	eb.dash:SetPoint("TOP", eb, "TOP", 0, 0)
	sc(eb.dash, K.gold)
	eb.title = fs(eb, 14, K.text, "CENTER")
	eb.title:SetPoint("TOP", eb, "TOP", 0, -12)
	eb.title:SetWidth(380)
	eb.sub = fs(eb, 11, K.muted, "CENTER")
	eb.sub:SetPoint("TOP", eb, "TOP", 0, -36)
	eb.sub:SetWidth(340)
	eb.sub:SetWordWrap(true)
	eb.sub:SetMaxLines(3)
	eb.sub:SetJustifyV("TOP")
	eb:Hide()
	L.empty = eb

	function L.SetEmpty(self, title, sentence)
		self.empty.title:SetText(title or "")
		self.empty.sub:SetText(sentence or "")
	end

	function L.SetLayout(self, lay)
		self.layout = lay
		for i = 1, self.vis do applyLayout(self.rows[i], lay) end
		-- Column heads sit just above the list.
		local defs = {}
		for _, d in ipairs(lay.cols or {}) do
			if d.head then defs[#defs + 1] = { text = d.head, right = d.right, w = d.w, align = d.align or "RIGHT" } end
		end
		if lay.spark and lay.spark.head then
			defs[#defs + 1] = { text = lay.spark.head, right = lay.spark.right, w = SPARK_W, align = "CENTER" }
		end
		if lay.chip and lay.chip.head then
			defs[#defs + 1] = { text = lay.chip.head, right = lay.chip.right, w = lay.chip.w, align = "CENTER" }
		end
		if lay.range and lay.range.head then
			defs[#defs + 1] = { text = lay.range.head, right = lay.range.right, w = RANGE_W, align = "CENTER" }
		end
		defs[#defs + 1] = { text = lay.nameHead or "ITEM", left = 8 + (self.rowH - 6) + 6, w = 160, align = "LEFT" }
		for i, d in ipairs(defs) do
			local h = self.heads[i]
			if not h then
				h = fs(f, 9, K.dim, "RIGHT")
				self.heads[i] = h
			end
			h:ClearAllPoints()
			if d.left then
				h:SetPoint("BOTTOMLEFT", f, "TOPLEFT", d.left + 1, 4)
			else
				h:SetPoint("BOTTOMRIGHT", f, "TOPRIGHT", -(SB + d.right), 4)
			end
			h:SetWidth(d.w)
			h:SetJustifyH(d.align)
			h:SetText(d.text)
			h:Show()
		end
		for i = #defs + 1, #self.heads do self.heads[i]:Hide() end
	end

	function L.Update(self)
		local n = #self.items
		local maxOff = max(0, n - self.vis)
		if self.offset > maxOff then self.offset = maxOff end
		if self.offset < 0 then self.offset = 0 end
		for i = 1, self.vis do
			local row = self.rows[i]
			local it = self.items[self.offset + i]
			if it ~= nil then
				row.item, row.index, row.tint = it, self.offset + i, nil
				row:Show()
				self.opts.fill(row, it, self.offset + i)
				paintRowBg(row, self)
			else
				row.item, row.id = nil, nil
				row:Hide()
			end
		end
		if n > self.vis then
			self.track:Show()
			local th = max(18, floor(self.trackH * self.vis / n + 0.5))
			local room = self.trackH - th
			local y = maxOff > 0 and floor(room * self.offset / maxOff + 0.5) or 0
			self.thumbH = th
			self.thumb:ClearAllPoints()
			self.thumb:SetPoint("TOP", self.track, "TOP", 0, -y)
			self.thumb:SetHeight(th)
			self.thumb:Show()
		else
			self.thumb:Hide()
			self.track:Hide()
		end
		if n == 0 then self.empty:Show() else self.empty:Hide() end
	end

	function L.ScrollTo(self, off)
		off = max(0, min(off, max(0, #self.items - self.vis)))
		if off ~= self.offset then
			self.offset = off
			self:Update()
		end
	end

	function L.SetItems(self, items)
		self.items = items or {}
		self:Update()
	end

	function L.Resize(self, width)
		self.frame:SetWidth(width)
	end

	return L
end

-- Shared row setup: icon, quality-coloured name, sparkline.
local function setItem(row, id)
	row.id = id
	local _, _, _, icon = itemInfo(id)
	row.icon:SetTexture(icon or QMARK)
	row.name:SetText(itemLabel(id))
	local lay = row.layout
	if lay and lay.spark then row.spark:Set(id) end
	-- rows are recycled: the arrow and the range bar are set or hidden on every paint
	if lay and lay.arrow then row.arrow:Set(dcall("Trend", id)) else row.arrow:Set(nil); row.arrow:Hide() end
	if lay and lay.range then row.range:Set(dcall("Range", id)) else row.range:Set(nil); row.range:Hide() end
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local TABS = {
	{ "pulse", "Pulse" },
	{ "bags", "Bags" },
	{ "watch", "Watchlist" },
	{ "movers", "Movers" },
	{ "ledger", "Ledger" },
	{ "settings", "Settings" },
}
local VALID_TAB = {}
for _, t in ipairs(TABS) do VALID_TAB[t[1]] = true end

local state = { tab = "pulse", detail = nil, watchSel = nil, moversSource = "live", boardView = "movers",
	pulseView = "over", catSel = nil }
local win, hdr, body, card, tabButtons
local pages = {}
local lastDumpAt
local pendingPaint = false
local errShown = false

local function guarded(label, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok and not errShown then
		errShown = true
		if ns.Print then ns.Print("Window error (" .. label .. "): " .. tostring(err)) end
	end
end

local function watchEntries()
	local l = wcall("List")
	if type(l) ~= "table" then return {} end
	return l
end

local function findWatch(id)
	for _, w in ipairs(watchEntries()) do
		if w.id == id then return w end
	end
end

---------------------------------------------------------------------------
-- Watch editor (below / above inputs). Vertical on the card, a strip on the Watchlist tab.
---------------------------------------------------------------------------

local function newWatchEditor(parent, vertical)
	local E = { loadedId = nil }
	local f = parent
	E.sel = fs(f, 12, K.text, "LEFT")
	E.msg = fs(f, 10, K.muted, "RIGHT")
	E.lb = fs(f, 9, K.dim, "LEFT")
	E.lb:SetText("BUY BELOW")
	E.la = fs(f, 9, K.dim, "LEFT")
	E.la:SetText("SELL ABOVE")
	E.below = newEdit(f, vertical and 120 or 110, 22, "e.g. 12g 50s")
	E.above = newEdit(f, vertical and 120 or 110, 22, "e.g. 20g")
	E.save = button(f, "Watch", vertical and 120 or 74, 22, function() E:Save() end, true)
	E.stop = button(f, "Stop", vertical and 120 or 74, 22, function() E:Stop() end)
	if vertical then
		E.sel:Hide()
		E.msg:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -9)
		E.lb:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -28)
		E.la:SetPoint("TOPLEFT", f, "TOPLEFT", 142, -28)
		E.below:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -40)
		E.above:SetPoint("TOPLEFT", f, "TOPLEFT", 142, -40)
		E.save:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -68)
		E.stop:SetPoint("TOPLEFT", f, "TOPLEFT", 142, -68)
	else
		E.sel:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
		E.sel:SetWidth(440)
		E.msg:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -11)
		E.msg:SetWidth(260)
		E.lb:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -30)
		E.la:SetPoint("TOPLEFT", f, "TOPLEFT", 130, -30)
		E.below:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -42)
		E.above:SetPoint("TOPLEFT", f, "TOPLEFT", 130, -42)
		E.save:SetPoint("TOPLEFT", f, "TOPLEFT", 250, -42)
		E.stop:SetPoint("TOPLEFT", f, "TOPLEFT", 330, -42)
	end

	function E.Msg(self, text, col)
		col = col or K.muted
		self.msg:SetTextColor(col[1], col[2], col[3], 1)
		self.msg:SetText(text or "")
	end

	function E.Load(self, id, force)
		if id == self.loadedId and not force then return end
		self.loadedId = id
		self:Msg("")
		local avail = type(ns.Watch) == "table" and ns.Watch.Add ~= nil
		if not id then
			self.sel:SetText(paint(K.muted, "Select a watched item to set its thresholds."))
			self.below:SetText("")
			self.above:SetText("")
			self.save:Hide()
			self.stop:Hide()
			return
		end
		local w = findWatch(id)
		self.sel:SetText(itemLabel(id))
		self.below:SetText(w and plainMoney(w.below) or "")
		self.above:SetText(w and plainMoney(w.above) or "")
		if avail then
			self.save:Show()
			self.save.label:SetText(w and "Update" or "Watch")
			if w then self.stop:Show() else self.stop:Hide() end
		else
			self.save:Hide()
			self.stop:Hide()
			self:Msg("Watchlist unavailable", K.muted)
		end
	end

	function E.Save(self)
		local id = self.loadedId
		if not id then return end
		if type(ns.Watch) ~= "table" or not ns.Watch.Add then
			self:Msg("Watchlist unavailable", K.muted)
			return
		end
		local vals = {}
		local fields = { { self.below, "Below" }, { self.above, "Above" } }
		for i, fld in ipairs(fields) do
			local t = trim(fld[1]:GetText())
			if t ~= "" then
				local v = modcall("Util", "ParseMoney", t)
				if not v or v <= 0 then
					self:Msg(fld[2] .. ": cannot read that amount", K.red)
					return
				end
				vals[i] = v
			end
		end
		wcall("Add", id, vals[1], vals[2])
		-- Make sure the thresholds landed even if Add only tracks an item already watched.
		local w = ns.db and ns.db.watch and ns.db.watch[id]
		if type(w) == "table" and (w.below ~= vals[1] or w.above ~= vals[2]) then
			w.below, w.above = vals[1], vals[2]
			if ns.Fire then ns.Fire("WATCH_CHANGED") end
		end
		self:Load(id, true)
		self:Msg("Saved", K.green)
	end

	function E.Stop(self)
		local id = self.loadedId
		if not id then return end
		wcall("Remove", id)
		self:Load(id, true)
		self:Msg("Removed from watchlist", K.muted)
	end

	return E
end

---------------------------------------------------------------------------
-- Header: title, pulse strip, search, refresh
---------------------------------------------------------------------------

local H = {}

local function openFromText(text)
	local id = modcall("Util", "ItemID", text)
	if id then
		UI.ShowItem(id)
		return true
	end
	if ns.Print then ns.Print("Paste an item link or type an item ID.") end
	return false
end

local BREADTH_W = 120

local function buildHeader()
	hdr = CreateFrame("Frame", nil, win)
	hdr:SetPoint("TOPLEFT", win, "TOPLEFT", 0, 0)
	hdr:SetPoint("TOPRIGHT", win, "TOPRIGHT", 0, 0)
	hdr:SetHeight(68)
	hdr:EnableMouse(true)
	hdr:RegisterForDrag("LeftButton")
	hdr:SetScript("OnDragStart", function() win:StartMoving() end)
	hdr:SetScript("OnDragStop", function()
		win:StopMovingOrSizing()
		local ws = windowSettings()
		if ws then
			local point, _, rel, x, y = win:GetPoint(1)
			if point then
				ws.point, ws.rel, ws.x, ws.y = point, rel, floor(x + 0.5), floor(y + 0.5)
			end
		end
	end)

	-- A short gold bar over the border, the one decorative accent.
	local accent = hdr:CreateTexture(nil, "OVERLAY")
	sc(accent, K.gold)
	accent:SetSize(64, 2)
	accent:SetPoint("TOPLEFT", hdr, "TOPLEFT", 12, 0)

	H.title = fs(hdr, 15, K.gold, "LEFT")
	H.title:SetPoint("TOPLEFT", hdr, "TOPLEFT", 14, -12)
	H.title:SetText("DECADES MARKET")
	H.version = fs(hdr, 10, K.muted, "LEFT")
	H.version:SetPoint("BOTTOMLEFT", H.title, "BOTTOMRIGHT", 8, 1)
	H.version:SetText("v" .. tostring(ns.VERSION or "2.1.0"))

	local close = button(hdr, "x", 22, 22, function() win:Hide() end)
	close:SetPoint("TOPRIGHT", hdr, "TOPRIGHT", -8, -8)
	H.refresh = button(hdr, "Refresh", 66, 22, function()
		local ok = type(ns.Dump) == "table" and type(ns.Dump.Run) == "function"
		if ok then
			pcall(ns.Dump.Run, true)
			UI.Refresh()
		elseif ns.Print then
			ns.Print("The price dump is not available.")
		end
	end)
	H.refresh:SetPoint("RIGHT", close, "LEFT", -6, 0)
	H.scan = button(hdr, "Scan", 56, 22, function()
		if type(ns.Scan) == "table" and type(ns.Scan.Start) == "function" then
			pcall(ns.Scan.Start, false)
			UI.Refresh()
		elseif ns.Print then
			ns.Print("The scanner is not available.")
		end
	end, true)
	H.scan:SetPoint("RIGHT", H.refresh, "LEFT", -6, 0)
	H.scan:HookScript("OnEnter", function(self)
		if not GameTooltip then return end
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:AddLine("Scan the auction house")
		local st = type(ns.Scan) == "table" and ns.Scan.Status and ns.Scan.Status() or nil
		if st then
			if st.phase ~= "idle" then
				GameTooltip:AddLine("Scan running: " .. commas(st.read) .. " / " .. commas(st.total) .. " rows")
			elseif st.cooldownLeft > 0 then
				GameTooltip:AddLine(format("Next scan allowed in %dm %02ds", floor(st.cooldownLeft / 60), floor(st.cooldownLeft % 60)))
			else
				GameTooltip:AddLine("Open the auction house, then click. One scan per 15 minutes.")
			end
		end
		GameTooltip:Show()
	end)
	H.scan:HookScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
	H.search = newEdit(hdr, 210, 22, "Item link or ID, then Enter", function(text, well)
		if trim(text) == "" then return end
		if openFromText(text) then well:SetText("") end
	end)
	H.search:SetPoint("RIGHT", H.scan, "LEFT", -8, 0)

	-- The pulse strip.
	local band = hdr:CreateTexture(nil, "BACKGROUND")
	band:SetColorTexture(1, 1, 1, 0.03)
	band:SetPoint("TOPLEFT", hdr, "TOPLEFT", 1, -40)
	band:SetPoint("BOTTOMRIGHT", hdr, "BOTTOMRIGHT", -1, 0)
	local rule = hdr:CreateTexture(nil, "ARTWORK")
	rule:SetColorTexture(1, 1, 1, 0.07)
	rule:SetHeight(1)
	rule:SetPoint("TOPLEFT", hdr, "TOPLEFT", 1, -40)
	rule:SetPoint("TOPRIGHT", hdr, "TOPRIGHT", -1, -40)

	H.priced = fs(hdr, 11, K.text, "LEFT")
	H.priced:SetPoint("LEFT", hdr, "TOPLEFT", 14, -54)
	H.today = fs(hdr, 11, K.text, "LEFT")
	H.today:SetPoint("LEFT", hdr, "TOPLEFT", 132, -54)
	H.median = fs(hdr, 11, K.text, "LEFT")
	H.median:SetPoint("LEFT", hdr, "TOPLEFT", 250, -54)
	H.bLabel = fs(hdr, 10, K.muted, "LEFT")
	H.bLabel:SetPoint("LEFT", hdr, "TOPLEFT", 420, -54)
	H.bLabel:SetText("BREADTH")
	H.bTrack = hdr:CreateTexture(nil, "ARTWORK")
	H.bTrack:SetColorTexture(1, 1, 1, 0.08)
	H.bTrack:SetSize(BREADTH_W, 8)
	H.bTrack:SetPoint("LEFT", hdr, "TOPLEFT", 474, -54)
	H.bUp = hdr:CreateTexture(nil, "OVERLAY")
	H.bUp:SetHeight(8)
	H.bUp:SetPoint("LEFT", H.bTrack, "LEFT", 0, 0)
	sc(H.bUp, K.green)
	H.bDown = hdr:CreateTexture(nil, "OVERLAY")
	H.bDown:SetHeight(8)
	H.bDown:SetPoint("RIGHT", H.bTrack, "RIGHT", 0, 0)
	sc(H.bDown, K.red)
	H.bText = fs(hdr, 10, K.muted, "LEFT")
	H.bText:SetPoint("LEFT", H.bTrack, "RIGHT", 8, 0)
	H.fresh = fs(hdr, 10, K.muted, "RIGHT")
	H.fresh:SetPoint("RIGHT", hdr, "TOPRIGHT", -14, -54)
	H.fresh:SetWidth(150)
end

local function paintHeader()
	local idx = dcall("Index")
	if type(idx) ~= "table" then idx = {} end
	local lbl = function(t) return paint(K.muted, t) end
	H.priced:SetText(lbl("PRICED ") .. paint(K.text, commas(idx.count or 0)))
	H.today:SetText(lbl("TODAY ") .. paint(K.text, commas(idx.fresh or 0)))
	H.median:SetText(lbl("MEDIAN ") .. (idx.median and money(idx.median) or paint(K.dim, "-")))
	local up, down = tonumber(idx.up) or 0, tonumber(idx.down) or 0
	local tot = up + down
	if tot > 0 then
		local gw = floor(BREADTH_W * up / tot + 0.5)
		local rw = BREADTH_W - gw
		if gw >= 1 then H.bUp:SetWidth(gw) H.bUp:Show() else H.bUp:Hide() end
		if rw >= 1 then H.bDown:SetWidth(rw) H.bDown:Show() else H.bDown:Hide() end
		H.bText:SetText(format("%d%% up", floor(up / tot * 100 + 0.5)))
	else
		H.bUp:Hide()
		H.bDown:Hide()
		H.bText:SetText("no moves yet")
	end
	local snaps = dcall("Snapshots")
	local last = type(snaps) == "table" and snaps[#snaps] or nil
	local t = max(lastDumpAt or 0, last and tonumber(last.t) or 0)
	local scan = type(ns.Scan) == "table" and ns.Scan.Status and ns.Scan.Status() or nil
	if scan and scan.phase ~= "idle" then
		H.scan.label:SetText("Scanning")
		if scan.phase == "requested" then
			H.fresh:SetText(paint(K.gold, "Scan requested, waiting for the server"))
		else
			H.fresh:SetText(paint(K.gold, "Scanning " .. commas(scan.read) .. " / " .. commas(scan.total)))
		end
		return
	end
	if H.scan then H.scan.label:SetText("Scan") end
	if t > 0 then
		H.fresh:SetText("Last dump " .. ago(t))
	else
		H.fresh:SetText("No dump yet")
	end
end

---------------------------------------------------------------------------
-- Page: Pulse
---------------------------------------------------------------------------

-- A category tile on the Pulse tab: label, arrow and trend word, the percent change of the
-- category index, a sparkline of that index and how many items it holds. Created once; Fill
-- sets every part on each paint.
local TILE_W, TILE_H = 176, 104

local function newCatTile(parent, x, y, onClick)
	local t = CreateFrame("Button", nil, parent, "BackdropTemplate")
	t:SetSize(TILE_W, TILE_H)
	t:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
	t:SetBackdrop(BACKDROP)
	t:SetBackdropColor(K.panel[1], K.panel[2], K.panel[3], 1)
	t:SetBackdropBorderColor(K.border[1], K.border[2], K.border[3], 1)
	t:RegisterForClicks("LeftButtonUp")
	t.label = fs(t, 10, K.muted, "LEFT")
	t.label:SetPoint("TOPLEFT", t, "TOPLEFT", 12, -11)
	t.label:SetWidth(TILE_W - 24)
	t.arrow = newArrow(t)
	t.arrow:SetPoint("TOPLEFT", t, "TOPLEFT", 12, -31)
	t.word = fs(t, 12, K.text, "LEFT")
	t.word:SetPoint("TOPLEFT", t, "TOPLEFT", 30, -32)
	t.word:SetWidth(TILE_W - 42)
	t.pct = fs(t, 19, K.text, "LEFT")
	t.pct:SetPoint("TOPLEFT", t, "TOPLEFT", 12, -52)
	t.pct:SetWidth(100)
	t.spark = newSpark(t)
	t.spark:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", -12, 34)
	t.count = fs(t, 10, K.dim, "LEFT")
	t.count:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", 12, 11)
	t.count:SetWidth(TILE_W - 24)
	t:SetScript("OnEnter", function(self)
		self:SetBackdropBorderColor(K.gold[1], K.gold[2], K.gold[3], 1)
		self:SetBackdropColor(K.panel2[1], K.panel2[2], K.panel2[3], 1)
	end)
	t:SetScript("OnLeave", function(self)
		self:SetBackdropBorderColor(K.border[1], K.border[2], K.border[3], 1)
		self:SetBackdropColor(K.panel[1], K.panel[2], K.panel[3], 1)
	end)
	t:SetScript("OnClick", function(self) if self.key and onClick then onClick(self.key) end end)
	function t.Fill(self, cat)
		self.key = cat.key
		self.label:SetText(string.upper(cat.label or cat.key))
		local tr = cat.trend
		self.arrow:Set(tr)
		self.word:SetText(tr and tr.word or "")
		local col = K.muted
		if tr and tr.dir == "up" then col = K.green elseif tr and tr.dir == "down" then col = K.red end
		self.word:SetTextColor(col[1], col[2], col[3], 1)
		self.pct:SetText(cat.pct and pct(cat.pct) or paint(K.dim, "-"))
		self.spark:SetValues(cat.spark or {})
		self.count:SetText(commas(cat.count or 0) .. (cat.count == 1 and " item" or " items"))
		self:Show()
	end
	function t.Clear(self)
		self.key = nil
		self:Hide()
	end
	return t
end

local CAT_LAYOUT = {
	cols = {
		{ right = 122, w = 74, head = "PRICE" },
		{ right = 50, w = 50, head = "CHG" },
	},
	arrow = { right = 104 },
	range = { right = 204, head = "RANGE" },
	spark = { right = 4, head = "7D" },
}

local function buildPulse(page)
	local P = {}
	-- Two views on one tab: the overview (bag value, median chart, what to do) and the
	-- category trends. A thin switch row sits above both.
	P.vOver = button(page, "Overview", 84, 22, function() state.pulseView = "over" UI.Refresh(true) end)
	P.vOver:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
	P.vCats = button(page, "Categories", 94, 22, function() state.pulseView = "cats" state.catSel = nil UI.Refresh(true) end)
	P.vCats:SetPoint("LEFT", P.vOver, "RIGHT", 6, 0)
	P.viewNote = fs(page, 10, K.muted, "RIGHT")
	P.viewNote:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -6)
	P.viewNote:SetWidth(520)

	local over = CreateFrame("Frame", nil, page)
	over:SetAllPoints(page)
	P.over = over
	P.tiles = {}
	local tw = 176
	for i = 1, 4 do
		local t = panel(over, (i - 1) * 186, 28, tw, 72)
		local rule = t:CreateTexture(nil, "OVERLAY")
		rule:SetHeight(2)
		rule:SetPoint("TOPLEFT", t, "TOPLEFT", 1, -1)
		rule:SetPoint("TOPRIGHT", t, "TOPRIGHT", -1, -1)
		rule:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 0.9)
		t.label = fs(t, 9, K.muted, "LEFT")
		t.label:SetPoint("TOPLEFT", t, "TOPLEFT", 12, -12)
		t.value = fs(t, 19, K.gold, "LEFT")
		t.value:SetPoint("TOPLEFT", t, "TOPLEFT", 12, -26)
		t.value:SetWidth(tw - 24)
		t.sub = fs(t, 10, K.muted, "LEFT")
		t.sub:SetPoint("TOPLEFT", t, "TOPLEFT", 12, -52)
		t.sub:SetWidth(tw - 24)
		P.tiles[i] = t
	end
	P.tiles[1].label:SetText("BAG VALUE ON THE AH")
	P.tiles[2].label:SetText("BEST TOTAL IN BAGS")
	P.tiles[3].label:SetText("WATCH HITS")
	P.tiles[4].label:SetText("MARKET BREADTH")

	P.chartPanel = panel(over, 0, 112, 450, 278, "MEDIAN PRICE ACROSS DUMPS")
	P.chartSub = fs(P.chartPanel, 10, K.muted, "RIGHT")
	P.chartSub:SetPoint("TOPRIGHT", P.chartPanel, "TOPRIGHT", -12, -9)
	P.chart = newChart(P.chartPanel, 430, 238, 90, true)
	P.chart:SetPoint("TOPLEFT", P.chartPanel, "TOPLEFT", 10, -30)
	P.chartEmpty = fs(P.chartPanel, 11, K.muted, "CENTER")
	P.chartEmpty:SetPoint("CENTER", P.chartPanel, "CENTER", 0, -6)
	P.chartEmpty:SetWidth(320)
	P.chartEmpty:SetWordWrap(true)
	P.chartEmpty:SetMaxLines(4)

	P.todoPanel = panel(over, 462, 112, 274, 278, "WHAT TO DO NOW")
	P.todo = {}
	for i = 1, 6 do
		local r = CreateFrame("Button", nil, P.todoPanel)
		r:SetSize(254, 38)
		r:SetPoint("TOPLEFT", P.todoPanel, "TOPLEFT", 10, -30 - (i - 1) * 40)
		r.hov = r:CreateTexture(nil, "BACKGROUND")
		r.hov:SetAllPoints()
		r.hov:SetColorTexture(1, 1, 1, 0.06)
		r.hov:Hide()
		r.dot = r:CreateTexture(nil, "ARTWORK")
		r.dot:SetSize(6, 6)
		r.dot:SetPoint("TOPLEFT", r, "TOPLEFT", 4, -7)
		r.text = fs(r, 11, K.text, "LEFT")
		r.text:SetPoint("TOPLEFT", r, "TOPLEFT", 18, -3)
		r.text:SetWidth(232)
		r.text:SetWordWrap(true)
		r.text:SetMaxLines(3)
		r.text:SetJustifyV("TOP")
		r:RegisterForClicks("LeftButtonUp")
		r:SetScript("OnEnter", function(self) if self.id then self.hov:Show() end end)
		r:SetScript("OnLeave", function(self) self.hov:Hide() end)
		r:SetScript("OnClick", function(self) if self.id then UI.ShowItem(self.id) end end)
		r:Hide()
		P.todo[i] = r
	end
	P.plain = fs(P.todoPanel, 11, K.muted, "LEFT")
	P.plain:SetPoint("TOPLEFT", P.todoPanel, "TOPLEFT", 14, -34)
	P.plain:SetWidth(246)
	P.plain:SetWordWrap(true)
	P.plain:SetMaxLines(6)
	P.plain:SetJustifyV("TOP")

	-- Category view: a grid of tiles, or one category's items after a click.
	local cats = CreateFrame("Frame", nil, page)
	cats:SetAllPoints(page)
	cats:Hide()
	P.cats = cats
	P.catTiles = {}
	local nTiles = (type(ns.Data) == "table" and type(ns.Data.CATEGORIES) == "table") and #ns.Data.CATEGORIES or 12
	for i = 1, nTiles do
		local col, row = (i - 1) % 4, floor((i - 1) / 4)
		P.catTiles[i] = newCatTile(cats, col * 186, 30 + row * 112, function(key)
			state.catSel = key
			UI.Refresh(true)
		end)
		P.catTiles[i]:Hide()
	end
	P.catEmpty = fs(cats, 12, K.muted, "CENTER")
	P.catEmpty:SetPoint("CENTER", cats, "CENTER", 0, -10)
	P.catEmpty:SetWidth(460)
	P.catEmpty:SetWordWrap(true)
	P.catEmpty:SetMaxLines(4)

	local drill = CreateFrame("Frame", nil, cats)
	drill:SetAllPoints(cats)
	drill:Hide()
	P.drill = drill
	P.drillBack = button(drill, "< Categories", 100, 22, function() state.catSel = nil UI.Refresh(true) end)
	P.drillBack:SetPoint("TOPLEFT", drill, "TOPLEFT", 0, -28)
	P.drillTitle = fs(drill, 15, K.gold, "LEFT")
	P.drillTitle:SetPoint("LEFT", P.drillBack, "RIGHT", 14, 0)
	P.drillTitle:SetWidth(210)
	P.drillArrow = newArrow(drill)
	P.drillArrow:SetPoint("LEFT", P.drillBack, "RIGHT", 232, 0)
	P.drillWord = fs(drill, 12, K.text, "LEFT")
	P.drillWord:SetPoint("LEFT", P.drillArrow, "RIGHT", 6, 0)
	P.drillWord:SetWidth(150)
	P.drillPct = fs(drill, 14, K.text, "LEFT")
	P.drillPct:SetPoint("LEFT", P.drillWord, "RIGHT", 4, 0)
	P.drillPct:SetWidth(90)
	P.drillList = newList(drill, 736, 300, 22, {
		fill = function(row, it)
			setItem(row, it.id)
			row.c[1]:SetText(money(it.price))
			row.c[2]:SetText(pct(it.pct))
		end,
	})
	P.drillList.frame:SetPoint("TOPLEFT", drill, "TOPLEFT", 0, -78)
	P.drillList:SetLayout(CAT_LAYOUT)
	P.drillList:SetEmpty("Nothing in this category", "None of the priced items belongs here yet.")
	return P
end

local function buildTodo(idx, bags, watchList, movers)
	local out = {}
	local function add(id, col, text)
		if #out < 6 then out[#out + 1] = { id = id, col = col, text = text } end
	end
	for _, w in ipairs(watchList) do
		if w.hit then
			if w.hit == "below" then
				add(w.id, K.gold, format("Buy %s: now %s, at or under your %s.", itemLabel(w.id), money(w.price), money(w.below)))
			else
				add(w.id, K.gold, format("Sell %s: now %s, at or over your %s.", itemLabel(w.id), money(w.price), money(w.above)))
			end
		end
	end
	local carried = {}
	local list = bags and bags.items or {}
	for _, it in ipairs(list) do carried[it.id] = it end
	local better = {}
	for _, it in ipairs(list) do
		if it.best == "vendor" and it.price and it.vendor and it.count then
			better[#better + 1] = { it = it, gain = it.vendor * it.count - floor(it.price * 0.95) * it.count }
		end
	end
	table.sort(better, function(a, b) return a.gain > b.gain end)
	for i = 1, min(2, #better) do
		local it = better[i].it
		add(it.id, K.blue, format("Vendor %s x%s: the vendor pays %s, the AH about %s after the cut.",
			itemLabel(it.id), commas(it.count), money(it.vendor * it.count), money(floor(it.price * 0.95) * it.count)))
	end
	if movers then
		for _, m in ipairs(movers.up or {}) do
			local it = carried[m.id]
			if it then
				add(m.id, K.green, format("%s is %s and you carry %s. Worth posting.", itemLabel(m.id), pct(m.pct), commas(it.count or 1)))
				break
			end
		end
		for _, m in ipairs(movers.down or {}) do
			local it = carried[m.id]
			if it then
				add(m.id, K.red, format("%s is %s and you carry %s. Consider selling soon.", itemLabel(m.id), pct(m.pct), commas(it.count or 1)))
				break
			end
		end
	end
	return out
end

local function paintCategories(P)
	local res = dcall("Categories")
	local sel = state.catSel
	if type(res) ~= "table" then
		P.viewNote:SetText("")
		for i = 1, #P.catTiles do P.catTiles[i]:Clear() end
		P.drill:Hide()
		P.catEmpty:SetText("Category trends are not available.")
		return
	end
	local list = res.list or {}
	if res.done then
		P.viewNote:SetText("Each tile is the median move of its items against their own recent prices")
	else
		P.viewNote:SetText(paint(K.gold, format("Sorting %s priced items into categories: %d%%", commas(res.total or 0), floor((res.progress or 0) * 100))))
		UI.Refresh() -- the next slice of items is classified on the following paint
	end
	local selCat
	for _, c in ipairs(list) do if c.key == sel then selCat = c end end
	if sel and not selCat and res.done then state.catSel = nil sel = nil end
	if sel and selCat then
		-- one category's items
		for i = 1, #P.catTiles do P.catTiles[i]:Clear() end
		P.catEmpty:SetText("")
		P.drill:Show()
		P.drillTitle:SetText(selCat.label or selCat.key)
		P.drillArrow:Set(selCat.trend)
		P.drillWord:SetText(selCat.trend and selCat.trend.word or "")
		P.drillPct:SetText(selCat.pct and pct(selCat.pct) or "")
		P.drillList:SetItems(dcall("CategoryItems", sel, 300) or {})
		return
	end
	P.drill:Hide()
	for i = 1, #P.catTiles do
		local cat = list[i]
		if cat then P.catTiles[i]:Fill(cat) else P.catTiles[i]:Clear() end
	end
	if #list == 0 then
		if res.done then
			P.catEmpty:SetText("No priced items yet. Open the auction house and press Scan, and the categories fill in.")
		else
			P.catEmpty:SetText("")
		end
	else
		P.catEmpty:SetText("")
	end
end

local function paintPulse()
	local P = pages.pulse.P
	local cats = state.pulseView == "cats"
	P.vOver:SetActive(not cats)
	P.vCats:SetActive(cats)
	if cats then
		P.over:Hide()
		P.cats:Show()
		paintCategories(P)
		return
	end
	P.cats:Hide()
	P.over:Show()
	P.viewNote:SetText("")
	local idx = dcall("Index")
	local bags = dcall("Bags")
	local wl = watchEntries()
	local hits = 0
	for _, w in ipairs(wl) do if w.hit then hits = hits + 1 end end

	local t1, t2, t3, t4 = P.tiles[1], P.tiles[2], P.tiles[3], P.tiles[4]
	if bags and bags.items and #bags.items > 0 then
		t1.value:SetText(money(bags.ahTotal))
		t1.sub:SetText("vs vendor " .. money(bags.vendorTotal))
		t2.value:SetText(money(bags.bestTotal))
		local diff = (tonumber(bags.bestTotal) or 0) - (tonumber(bags.ahTotal) or 0)
		if diff > 0 then
			t2.sub:SetText("+" .. money(diff) .. " over AH only")
		else
			t2.sub:SetText("every item at its best outlet")
		end
	else
		t1.value:SetText(paint(K.dim, "-"))
		t1.sub:SetText("no bag prices yet")
		t2.value:SetText(paint(K.dim, "-"))
		t2.sub:SetText("fills once bags are priced")
	end
	t3.value:SetText(commas(hits))
	if #wl == 0 then t3.sub:SetText("nothing on the watchlist") else t3.sub:SetText("of " .. commas(#wl) .. " watched") end
	local up, down = tonumber(idx and idx.up) or 0, tonumber(idx and idx.down) or 0
	if up + down > 0 then
		local share = floor(up / (up + down) * 100 + 0.5)
		t4.value:SetText(format("%d%% up", share))
		local col = share >= 50 and K.green or K.red
		t4.value:SetTextColor(col[1], col[2], col[3], 1)
		t4.sub:SetText(commas(up) .. " up, " .. commas(down) .. " down")
	else
		t4.value:SetText(paint(K.dim, "-"))
		t4.value:SetTextColor(K.gold[1], K.gold[2], K.gold[3], 1)
		t4.sub:SetText("needs two scan days")
	end

	-- Median sparkline across snapshots.
	local snaps = dcall("Snapshots")
	local points = {}
	if type(snaps) == "table" then
		for i = 1, #snaps do
			local s = snaps[i]
			local m = tonumber(s.median)
			if m and m > 0 then
				local t = tonumber(s.t)
				points[#points + 1] = {
					top = m,
					tip = {
						t and date("%b %d, %H:%M", t) or "Dump",
						"Median " .. money(m),
						"Items priced " .. commas(s.count or 0),
						s.bagValue and ("Bags " .. money(s.bagValue)) or "",
					},
				}
			end
		end
	end
	if #points >= 2 then
		P.chartEmpty:SetText("")
		P.chart:Set(points, { xFirst = "oldest", xLast = "latest" })
		P.chartSub:SetText(commas(#points) .. " dumps")
	else
		P.chart:Clear()
		P.chartSub:SetText("")
		P.chartEmpty:SetText("The chart needs at least two dumps. Log in on different days, or close the auction house after a scan, and it fills in.")
	end

	-- What to do now.
	local movers = dcall("LocalMovers", 40)
	local todo = buildTodo(idx, bags, wl, movers)
	for i = 1, 6 do
		local r, item = P.todo[i], todo[i]
		if item then
			r.id = item.id
			r.dot:SetColorTexture(item.col[1], item.col[2], item.col[3], 1)
			r.text:SetText(item.text)
			r:Show()
		else
			r.id = nil
			r:Hide()
		end
	end
	if #todo == 0 then
		if not idx or not idx.count or idx.count == 0 then
			P.plain:SetText("No price data yet. Open the auction house and press Scan (or type /dm scan).")
		else
			P.plain:SetText("Nothing needs you right now. No watch hits, nothing worth vendoring over the AH, and none of your bag items is moving sharply.")
		end
		P.plain:Show()
	else
		P.plain:Hide()
	end
end

---------------------------------------------------------------------------
-- Page: Bags
---------------------------------------------------------------------------

local BAGS_LAYOUT = {
	cols = {
		{ right = 392, w = 40, head = "QTY" },
		{ right = 296, w = 88, head = "EACH" },
		{ right = 192, w = 96, head = "TOTAL" },
		{ right = 118, w = 52, head = "CHG" },
	},
	arrow = { right = 174 },
	range = { right = 440, head = "RANGE" },
	spark = { right = 72, head = "7D" },
	chip = { right = 4, w = 60, head = "BEST" },
}

local function buildBags(page)
	local P = {}
	P.list = newList(page, 736, 340, 24, {
		fill = function(row, it)
			setItem(row, it.id)
			row.c[1]:SetText(paint(K.muted, "x" .. commas(it.count or 1)))
			row.c[2]:SetText(money(it.price))
			row.c[3]:SetText(money(it.value))
			local st = dcall("Stats", it.id)
			row.c[4]:SetText(pct(st and st.changePct))
			if it.best == "ah" and it.vendor == nil then
				row.chip:Set("AH ?", K.muted) -- the vendor price is not known, so no verdict
			elseif it.best == "ah" then
				row.chip:Set("AH", K.gold)
			elseif it.best == "vendor" then
				row.chip:Set("VENDOR", K.blue)
			else
				row.chip:Set("-", K.dim)
			end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -18)
	P.list:SetLayout(BAGS_LAYOUT)
	P.list:SetEmpty("Your bags are empty", "Carry something and it appears here with its auction and vendor value. Open the auction house and press Scan to price it.")
	P.foot = panel(page, 0, 362, 736, 28)
	P.f1 = fs(P.foot, 11, K.text, "LEFT")
	P.f1:SetPoint("LEFT", P.foot, "LEFT", 14, 0)
	P.f2 = fs(P.foot, 11, K.text, "LEFT")
	P.f2:SetPoint("LEFT", P.foot, "LEFT", 210, 0)
	P.f3 = fs(P.foot, 11, K.text, "LEFT")
	P.f3:SetPoint("LEFT", P.foot, "LEFT", 420, 0)
	P.f4 = fs(P.foot, 10, K.muted, "RIGHT")
	P.f4:SetPoint("RIGHT", P.foot, "RIGHT", -14, 0)
	return P
end

local function paintBags()
	local P = pages.bags.P
	local bags = dcall("Bags")
	local items = bags and bags.items or {}
	if not bags then
		P.list:SetEmpty("No bag data", "Bag values appear once the auction house has been scanned. Open it and press Scan.")
	else
		P.list:SetEmpty("Your bags are empty", "Carry something and it appears here with its auction and vendor value. Open the auction house and press Scan to price it.")
	end
	P.list:SetItems(items)
	P.f1:SetText(paint(K.muted, "AH ") .. money(bags and bags.ahTotal))
	P.f2:SetText(paint(K.muted, "VENDOR ") .. money(bags and bags.vendorTotal))
	P.f3:SetText(paint(K.gold, "BEST ") .. money(bags and bags.bestTotal))
	P.f4:SetText(commas(#items) .. " stacks")
end

---------------------------------------------------------------------------
-- Page: Watchlist
---------------------------------------------------------------------------

local WATCH_LAYOUT = {
	cols = {
		{ right = 392, w = 84, head = "BELOW" },
		{ right = 302, w = 84, head = "ABOVE" },
		{ right = 212, w = 84, head = "NOW" },
	},
	arrow = { right = 196 },
	range = { right = 484, head = "RANGE" },
	spark = { right = 150, head = "7D" },
	chip = { right = 58, w = 84, head = "STATE" },
	btn1 = { right = 30, text = ">" },
	btn2 = { right = 4, text = "x" },
}

local function selectWatch(id)
	state.watchSel = id
	if pages.watch and pages.watch.P then
		pages.watch.P.list.selectedId = id
		pages.watch.P.list:Update()
		pages.watch.P.editor:Load(id)
	end
end

local function buildWatch(page)
	local P = {}
	P.list = newList(page, 736, 292, 24, {
		fill = function(row, w)
			setItem(row, w.id)
			row.c[1]:SetText(w.below and money(w.below) or paint(K.dim, "-"))
			row.c[2]:SetText(w.above and money(w.above) or paint(K.dim, "-"))
			row.c[3]:SetText(money(w.price))
			if w.hit == "below" then
				row.chip:Set("BELOW", K.gold)
				row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.10 }
			elseif w.hit == "above" then
				row.chip:Set("ABOVE", K.gold)
				row.tint = { K.gold[1], K.gold[2], K.gold[3], 0.10 }
			else
				row.chip:Set("WAITING", K.dim)
			end
		end,
		onClick = function(row, w, button)
			if button == "RightButton" then
				toggleWatch(row.id)
			elseif IsShiftKeyDown and IsShiftKeyDown() then
				linkItem(row.id)
			else
				selectWatch(row.id)
			end
		end,
		onBtn1 = function(_, w) UI.ShowItem(w.id) end,
		onBtn2 = function(_, w)
			wcall("Remove", w.id)
			if state.watchSel == w.id then state.watchSel = nil end
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -18)
	P.list:SetLayout(WATCH_LAYOUT)
	P.list:SetEmpty("Nothing on the watchlist", "Right-click any item row, or paste an item link in the Add box below, to start watching it. Alerts fire when its price crosses your thresholds.")
	P.strip = panel(page, 0, 316, 736, 74)
	P.editor = newWatchEditor(P.strip, false)
	P.addLabel = fs(P.strip, 9, K.dim, "LEFT")
	P.addLabel:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 470, -30)
	P.addLabel:SetText("ADD ITEM")
	local function doAdd(text)
		local id = modcall("Util", "ItemID", text)
		if not id then
			if ns.Print then ns.Print("Paste an item link or type an item ID.") end
			return
		end
		wcall("Add", id)
		P.add:SetText("")
		state.watchSel = id
	end
	P.add = newEdit(P.strip, 190, 22, "Item link or ID", function(text) doAdd(text) end)
	P.add:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 470, -42)
	P.addBtn = button(P.strip, "Add", 58, 22, function() doAdd(P.add:GetText()) end, true)
	P.addBtn:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 666, -42)
	return P
end

local function paintWatch()
	local P = pages.watch.P
	local list = watchEntries()
	local found
	for _, w in ipairs(list) do
		if w.id == state.watchSel then found = true break end
	end
	if not found then state.watchSel = list[1] and list[1].id or nil end
	P.list.selectedId = state.watchSel
	P.list:SetItems(list)
	P.editor:Load(state.watchSel, P.editor.dirty)
	P.editor.dirty = false
end

---------------------------------------------------------------------------
-- Page: Movers
---------------------------------------------------------------------------

local MOVER_LAYOUT = {
	cols = {
		{ right = 122, w = 74, head = "PRICE" },
		{ right = 50, w = 50, head = "CHG" },
	},
	arrow = { right = 104 },
	spark = { right = 4, head = "7D" },
}
local FLIP_LAYOUT = {
	cols = {
		{ right = 218, w = 84, head = "BUY AT VENDOR" },
		{ right = 128, w = 84, head = "SELL ON AH" },
		{ right = 52, w = 54, head = "MARGIN" },
	},
	arrow = { right = 110 },
	spark = { right = 4, head = "7D" },
}
local SQUEEZE_LAYOUT = {
	cols = {
		{ right = 134, w = 90, head = "PRICE" },
		{ right = 52, w = 60, head = "BOX" },
	},
	arrow = { right = 116 },
	spark = { right = 4, head = "7D" },
}

local function moverFill(row, m)
	setItem(row, m.id)
	row.c[1]:SetText(money(m.price))
	row.c[2]:SetText(pct(m.pct))
end

local function buildMovers(page)
	local P = {}
	P.bLive = button(page, "Live", 70, 22, function() state.moversSource = "live" UI.Refresh(true) end)
	P.bLive:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
	P.bPipe = button(page, "Pipeline", 80, 22, function() state.moversSource = "board" UI.Refresh(true) end)
	P.bPipe:SetPoint("LEFT", P.bLive, "RIGHT", 6, 0)
	P.views = {}
	local prev
	local defs = { { "movers", "Movers" }, { "flips", "Flips" }, { "squeeze", "Squeeze" } }
	for i, d in ipairs(defs) do
		local key = d[1]
		local b = button(page, d[2], 70, 22, function() state.boardView = key UI.Refresh(true) end)
		if i == 1 then b:SetPoint("LEFT", P.bPipe, "RIGHT", 20, 0) else b:SetPoint("LEFT", prev, "RIGHT", 6, 0) end
		P.views[key] = b
		prev = b
	end
	P.info = fs(page, 10, K.muted, "RIGHT")
	P.info:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -6)

	P.tL = fs(page, 10, K.green, "LEFT")
	P.tL:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -30)
	P.tR = fs(page, 10, K.red, "LEFT")
	P.tR:SetPoint("TOPLEFT", page, "TOPLEFT", 376, -30)

	P.left = newList(page, 362, 330, 22, { fill = moverFill })
	P.left.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -62)
	P.right = newList(page, 362, 330, 22, { fill = moverFill })
	P.right.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 374, -62)
	P.left:SetLayout(MOVER_LAYOUT)
	P.right:SetLayout(MOVER_LAYOUT)
	P.layoutKey = "movers"
	return P
end

local function setLists(P, key, lay, leftFill)
	if P.layoutKey ~= key then
		P.layoutKey = key
		P.left:SetLayout(lay)
		P.right:SetLayout(MOVER_LAYOUT)
	end
	P.left.opts.fill = leftFill
end

local function paintMovers()
	local P = pages.movers.P
	local board = dcall("Board")
	if type(board) ~= "table" then
		state.moversSource = "live"
		P.bPipe:Hide()
	else
		P.bPipe:Show()
	end
	local src = state.moversSource
	P.bLive:SetActive(src == "live")
	P.bPipe:SetActive(src == "board")
	for key, b in pairs(P.views) do
		if src == "board" then
			b:Show()
			b:SetActive(state.boardView == key)
		else
			b:Hide()
		end
	end

	local function twoUp(upItems, downItems, upTitle, downTitle)
		P.left:Resize(362)
		setLists(P, "movers", MOVER_LAYOUT, moverFill)
		P.right.frame:Show()
		P.tR:Show()
		P.tL:SetText(upTitle)
		P.tL:SetTextColor(K.green[1], K.green[2], K.green[3], 1)
		P.tR:SetText(downTitle)
		P.left:SetItems(upItems)
		P.right:SetItems(downItems)
	end

	if src == "live" then
		P.info:SetText("Latest recorded day against the one before it, from your own scans.")
		local m = dcall("LocalMovers", 60)
		local up = m and m.up or {}
		local down = m and m.down or {}
		twoUp(up, down, "GAINERS", "LOSERS")
		local sentence = "Movers compare the latest scan day with the previous one. Scan on two different days and they appear."
		P.left:SetEmpty("No gainers yet", sentence)
		P.right:SetEmpty("No losers yet", sentence)
		return
	end

	local when = tonumber(board.generatedAt)
	P.info:SetText("Pipeline board" .. (when and (" generated " .. date("%b %d %H:%M", when)) or ""))
	local view = state.boardView
	if view == "movers" then
		local function conv(src2)
			local out = {}
			for _, r in ipairs(src2 or {}) do
				out[#out + 1] = { id = r.i, pct = r.ret_pct, price = dcall("Price", r.i) }
			end
			return out
		end
		local mv = type(board.movers) == "table" and board.movers or {}
		twoUp(conv(mv.up), conv(mv.down), "PIPELINE GAINERS", "PIPELINE LOSERS")
		P.left:SetEmpty("No pipeline gainers", "The pipeline board has no gainers in this run.")
		P.right:SetEmpty("No pipeline losers", "The pipeline board has no losers in this run.")
	elseif view == "flips" then
		setLists(P, "flips", FLIP_LAYOUT, function(row, r)
			setItem(row, r.i)
			row.c[1]:SetText(money(r.buy))
			row.c[2]:SetText(money(r.sell))
			local margin
			local buy, sell = tonumber(r.buy), tonumber(r.sell)
			if buy and sell and buy > 0 then margin = (sell * 0.95 - buy) / buy * 100 end
			row.c[3]:SetText(pct(margin))
		end)
		P.left:Resize(736)
		P.right.frame:Hide()
		P.tR:Hide()
		P.tL:SetText("VENDOR-TO-AH FLIPS")
		P.tL:SetTextColor(K.gold[1], K.gold[2], K.gold[3], 1)
		P.left:SetEmpty("No flips", "The pipeline board lists no items worth buying from a vendor and selling on the AH in this run.")
		P.left:SetItems(type(board.flips) == "table" and board.flips or {})
	else
		setLists(P, "squeeze", SQUEEZE_LAYOUT, function(row, r)
			setItem(row, r.i)
			row.c[1]:SetText(money(dcall("Price", r.i)))
			row.c[2]:SetText(r.box_pct and format("%d%%", floor(tonumber(r.box_pct) + 0.5)) or paint(K.dim, "tight"))
		end)
		P.left:Resize(736)
		P.right.frame:Hide()
		P.tR:Hide()
		P.tL:SetText("SQUEEZE")
		P.tL:SetTextColor(K.gold[1], K.gold[2], K.gold[3], 1)
		P.left:SetEmpty("No squeezes", "The pipeline board flags no thin, tightly priced markets in this run.")
		P.left:SetItems(type(board.squeeze) == "table" and board.squeeze or {})
	end
end

---------------------------------------------------------------------------
-- Page: Ledger
---------------------------------------------------------------------------

local LEDGER_LAYOUT = {
	cols = {
		{ right = 380, w = 40, head = "QTY" },
		{ right = 290, w = 84, head = "POSTED" },
		{ right = 198, w = 84, head = "NOW" },
		{ right = 124, w = 54, head = "VS NOW" },
		{ right = 50, w = 70, head = "WHEN" },
	},
	arrow = { right = 182 },
	range = { right = 428, head = "RANGE" },
	spark = { right = 4, head = "7D" },
}

local function buildLedger(page)
	local P = {}
	P.list = newList(page, 736, 356, 22, {
		fill = function(row, p)
			setItem(row, p.id)
			local now = dcall("Price", p.id)
			row.c[1]:SetText(paint(K.muted, "x" .. commas(p.quantity or 1)))
			row.c[2]:SetText(money(p.price))
			row.c[3]:SetText(money(now))
			local diff
			if now and tonumber(p.price) and p.price > 0 then diff = (now - p.price) / p.price * 100 end
			row.c[4]:SetText(pct(diff))
			row.c[5]:SetText(paint(K.muted, ago(p.time)))
		end,
	})
	P.list.frame:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -18)
	P.list:SetLayout(LEDGER_LAYOUT)
	P.list:SetEmpty("No posts recorded", "Auctions you post appear here with your price, and the current price beside it so undercuts show.")
	P.foot = fs(page, 10, K.muted, "LEFT")
	P.foot:SetPoint("TOPLEFT", page, "TOPLEFT", 2, -378)
	return P
end

local function paintLedger()
	local P = pages.ledger.P
	local posts = dcall("MyPosts", 400)
	if type(posts) ~= "table" then posts = {} end
	P.list:SetItems(posts)
	local under = 0
	for _, p in ipairs(posts) do
		local now = dcall("Price", p.id)
		if now and tonumber(p.price) and now < p.price then under = under + 1 end
	end
	P.foot:SetText(commas(#posts) .. " posts, newest first.  " .. commas(under) .. " now priced below what you posted.")
end

---------------------------------------------------------------------------
-- Page: Settings
---------------------------------------------------------------------------

local SETTING_DEFS = {
	{ "tooltip", "Item tooltips", "Add Decades Market price lines to item tooltips." },
	{ "tooltipTrend", "Trend in tooltips", "Show the 14-day trend and change next to the price." },
	{ "tooltipSignal", "Pipeline signals in tooltips", "Show movers, flips and squeezes from the analysis board." },
	{ "tooltipStack", "Stack totals in tooltips", "Show what the whole stack is worth." },
	{ "alerts", "Watchlist alerts", "Print a chat alert when a watched item crosses a threshold." },
	{ "alertSound", "Alert sound", "Play a sound with a watchlist alert." },
	{ "autoDumpAH", "Dump after the auction house", "Refresh the price dump shortly after you close the auction house." },
	{ "minimap", "Minimap button", "Show the Decades Market button on the minimap." },
}

local function settingValue(key)
	local s = settings()
	if not s then return true end
	if key == "minimap" then
		return not (type(s.minimap) == "table" and s.minimap.hide)
	end
	return s[key] ~= false
end

local function setSetting(key, on)
	local s = settings()
	if not s then return end
	if key == "minimap" then
		if type(s.minimap) ~= "table" then s.minimap = { hide = false, angle = 215 } end
		s.minimap.hide = not on
	else
		s[key] = on and true or false
	end
	if ns.Fire then ns.Fire("SETTINGS_CHANGED", key) end
	if key == "minimap" and type(ns.Minimap) == "table" and ns.Minimap.Refresh then pcall(ns.Minimap.Refresh) end
end

local function buildSettings(page)
	local P = { checks = {} }
	for i, d in ipairs(SETTING_DEFS) do
		local col, row = (i - 1) % 2, floor((i - 1) / 2)
		local key = d[1]
		local c = newCheck(page, 350, d[2], d[3], function(on) setSetting(key, on) end)
		c:SetPoint("TOPLEFT", page, "TOPLEFT", 12 + col * 372, -14 - row * 62)
		P.checks[key] = c
	end
	local rule = page:CreateTexture(nil, "ARTWORK")
	rule:SetColorTexture(1, 1, 1, 0.07)
	rule:SetHeight(1)
	rule:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -272)
	rule:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -272)
	P.dump = button(page, "Run price dump now", 150, 24, function()
		if type(ns.Dump) == "table" and type(ns.Dump.Run) == "function" then
			pcall(ns.Dump.Run, true)
			UI.Refresh()
		end
	end, true)
	P.dump:SetPoint("TOPLEFT", page, "TOPLEFT", 12, -288)
	P.source = button(page, "Price source: auto", 200, 24, function()
		local s = settings()
		if not s then return end
		local nextOf = { auto = "own", own = "auctionator", auctionator = "auto" }
		s.priceSource = nextOf[s.priceSource] or "own"
		if ns.Fire then ns.Fire("SETTINGS_CHANGED", "priceSource") end
		UI.Refresh()
	end)
	P.source:SetPoint("TOPLEFT", page, "TOPLEFT", 174, -288)
	P.about = fs(page, 10, K.muted, "LEFT")
	P.about:SetPoint("TOPLEFT", page, "TOPLEFT", 12, -326)
	P.about:SetWidth(700)
	P.about:SetWordWrap(true)
	P.about:SetMaxLines(3)
	P.about:SetJustifyV("TOP")
	P.about:SetText("Prices come from our own auction-house scans (the Scan button, or /dm scan at the auction house), with Auctionator filling in items we have not scanned when it is installed. Price source: auto uses our data first, own ignores Auctionator, auctionator ignores our scans. Slash commands: /dm help.")
	return P
end

local function paintSettings()
	local P = pages.settings.P
	for key, c in pairs(P.checks) do c:Sync(settingValue(key)) end
	local s = settings()
	local src = s and s.priceSource
	if src ~= "own" and src ~= "auctionator" then src = "auto" end
	P.source.label:SetText("Price source: " .. src)
end

---------------------------------------------------------------------------
-- Detail card
---------------------------------------------------------------------------

local C = {}

-- Layout of the card: a fixed header (back, icon, name, price, arrow + word + change) and,
-- below it, a clipped viewport holding the sections on one tall content frame that the mouse
-- wheel (and the thin thumb) scrolls. Nothing is cut off at the window's size: what does not
-- fit is one wheel turn away.
local CARD_W = 724            -- content width (the thumb takes the last 12 px of the 736)
local CARD_HEAD_H = 88
local CARD_VIEW_H = 390 - CARD_HEAD_H
local SCROLL_STEP = 44
local DEPTH_ROWS, DEPTH_ROW_H = 12, 16
local TTS_ROWS = 5

local STAT_CELLS = {
	{ "PRICE", "price" }, { "VENDOR PAYS", "vendor" }, { "14D LOW", "lo" }, { "14D HIGH", "hi" },
	{ "14D AVERAGE", "avg" }, { "MARKET PRICE", "market" }, { "LISTED", "qty" }, { "AUCTIONS", "listings" },
	{ "LAST SEEN", "age" }, { "DAYS RECORDED", "days" },
}

-- Section layout (top of each section inside the content frame)
local Y_CHANGE, H_CHANGE = 0, 76
local Y_RANGE, H_RANGE = 84, 88
local Y_CHART, H_CHART = 180, 180
local Y_BOOK, H_BOOK = 368, 258
local Y_SIGNALS, H_SIGNALS = 634, 100
local Y_POSTS, H_POSTS = 742, 100
local CONTENT_H = 842

local function cardScroll(y)
	local maxY = max(0, CONTENT_H - CARD_VIEW_H)
	y = max(0, min(maxY, floor((tonumber(y) or 0) + 0.5)))
	C.scrollY = y
	C.content:ClearAllPoints()
	C.content:SetPoint("TOPLEFT", C.view, "TOPLEFT", 0, y)
	if maxY > 0 then
		local th = max(18, floor(CARD_VIEW_H * CARD_VIEW_H / CONTENT_H + 0.5))
		local room = CARD_VIEW_H - th
		C.thumb:ClearAllPoints()
		C.thumb:SetPoint("TOP", C.track, "TOP", 0, -floor(room * y / maxY + 0.5))
		C.thumb:SetHeight(th)
		C.thumbH = th
		C.track:Show()
		C.thumb:Show()
	else
		C.track:Hide()
		C.thumb:Hide()
	end
end

local function buildCard()
	card = CreateFrame("Frame", nil, body)
	card:SetAllPoints(body)
	card:SetFrameLevel(body:GetFrameLevel() + 30)
	local bg = card:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	sc(bg, K.solid)
	card:EnableMouse(true)
	card:Hide()

	C.back = button(card, "< Back", 66, 22, function() state.detail = nil UI.Refresh(true) end)
	C.back:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 0)

	C.icon = card:CreateTexture(nil, "ARTWORK")
	C.icon:SetSize(44, 44)
	C.icon:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -32)
	C.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	C.name = fs(card, 17, K.text, "LEFT")
	C.name:SetPoint("TOPLEFT", card, "TOPLEFT", 56, -34)
	C.name:SetWidth(430)
	C.sub = fs(card, 11, K.muted, "LEFT")
	C.sub:SetPoint("TOPLEFT", card, "TOPLEFT", 56, -58)
	C.sub:SetWidth(430)
	C.bigPrice = fs(card, 22, K.gold, "RIGHT")
	C.bigPrice:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -30)
	C.bigPrice:SetWidth(240)
	-- arrow, trend word and change under the price
	C.arrow = newArrow(card)
	C.arrow:SetPoint("TOPLEFT", card, "TOPLEFT", 492, -60)
	C.word = fs(card, 12, K.text, "LEFT")
	C.word:SetPoint("TOPLEFT", card, "TOPLEFT", 510, -60)
	C.word:SetWidth(128)
	C.bigChange = fs(card, 12, K.text, "RIGHT")
	C.bigChange:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -60)
	C.bigChange:SetWidth(94)
	C.hit = CreateFrame("Button", nil, card)
	C.hit:SetSize(300, 44)
	C.hit:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -32)
	C.hit:RegisterForClicks("LeftButtonUp")
	C.hit:SetScript("OnEnter", function(self)
		if C.id and GameTooltip then
			GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
			local ok = false
			if GameTooltip.SetItemByID then ok = pcall(GameTooltip.SetItemByID, GameTooltip, C.id) end
			if not ok then GameTooltip:SetText(itemLabel(C.id)) end
			GameTooltip:Show()
		end
	end)
	C.hit:SetScript("OnLeave", function(self) hideTip(self) end)
	C.hit:SetScript("OnClick", function()
		if C.id and IsShiftKeyDown and IsShiftKeyDown() then linkItem(C.id) end
	end)

	-- The scrolling viewport.
	C.view = CreateFrame("Frame", nil, card)
	C.view:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -CARD_HEAD_H)
	C.view:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -CARD_HEAD_H)
	C.view:SetHeight(CARD_VIEW_H)
	if C.view.SetClipsChildren then pcall(C.view.SetClipsChildren, C.view, true) end
	C.view:EnableMouseWheel(true)
	C.view:SetScript("OnMouseWheel", function(_, delta) cardScroll((C.scrollY or 0) - delta * SCROLL_STEP) end)
	card:EnableMouseWheel(true)
	card:SetScript("OnMouseWheel", function(_, delta) cardScroll((C.scrollY or 0) - delta * SCROLL_STEP) end)
	C.content = CreateFrame("Frame", nil, C.view)
	C.content:SetSize(CARD_W, CONTENT_H)
	C.content:SetPoint("TOPLEFT", C.view, "TOPLEFT", 0, 0)
	local content = C.content

	C.track = CreateFrame("Frame", nil, card)
	C.track:SetWidth(5)
	C.track:SetPoint("TOPRIGHT", card, "TOPRIGHT", -2, -CARD_HEAD_H)
	C.track:SetHeight(CARD_VIEW_H)
	local tt = C.track:CreateTexture(nil, "BACKGROUND")
	tt:SetAllPoints()
	tt:SetColorTexture(1, 1, 1, 0.05)
	C.thumb = CreateFrame("Button", nil, C.track)
	C.thumb:SetWidth(5)
	C.thumb:SetHeight(24)
	C.thumb.fill = C.thumb:CreateTexture(nil, "ARTWORK")
	C.thumb.fill:SetAllPoints()
	C.thumb.fill:SetColorTexture(K.gold[1], K.gold[2], K.gold[3], 0.55)
	C.thumb:SetScript("OnMouseDown", function()
		local _, cy = GetCursorPosition()
		local scale = C.view:GetEffectiveScale()
		if type(scale) ~= "number" or scale <= 0 then scale = 1 end
		C.dragY, C.dragOff = cy / scale, C.scrollY or 0
		C.view:SetScript("OnUpdate", function()
			local _, y = GetCursorPosition()
			local s2 = C.view:GetEffectiveScale()
			if type(s2) ~= "number" or s2 <= 0 then s2 = 1 end
			local room = CARD_VIEW_H - (C.thumbH or 18)
			local maxY = max(1, CONTENT_H - CARD_VIEW_H)
			if room > 0 then cardScroll(C.dragOff + (C.dragY - y / s2) / room * maxY) end
		end)
	end)
	local function stopDrag() C.view:SetScript("OnUpdate", nil) end
	C.thumb:SetScript("OnMouseUp", stopDrag)
	C.thumb:SetScript("OnHide", stopDrag)
	C.track:Hide()
	C.thumb:Hide()

	-- 1. Change over 1, 3, 7 and 14 days, and what the trend word rests on.
	C.changePanel = panel(content, 0, Y_CHANGE, CARD_W, H_CHANGE, "PRICE CHANGE")
	C.frames = {}
	for i = 1, 4 do
		local x = 12 + (i - 1) * 104
		local label = fs(C.changePanel, 9, K.dim, "LEFT")
		label:SetPoint("TOPLEFT", C.changePanel, "TOPLEFT", x, -26)
		local value = fs(C.changePanel, 15, K.text, "LEFT")
		value:SetPoint("TOPLEFT", C.changePanel, "TOPLEFT", x, -39)
		value:SetWidth(96)
		local sub = fs(C.changePanel, 9, K.dim, "LEFT")
		sub:SetPoint("TOPLEFT", C.changePanel, "TOPLEFT", x, -58)
		sub:SetWidth(96)
		C.frames[i] = { label = label, value = value, sub = sub }
	end
	C.why = fs(C.changePanel, 10, K.muted, "LEFT")
	C.why:SetPoint("TOPLEFT", C.changePanel, "TOPLEFT", 450, -28)
	C.why:SetWidth(262)
	C.why:SetWordWrap(true)
	C.why:SetMaxLines(4)
	C.why:SetJustifyV("TOP")

	-- 2. Range bar.
	C.rangePanel = panel(content, 0, Y_RANGE, CARD_W, H_RANGE, "WHERE THE PRICE SITS")
	C.rangeBar = newRange(C.rangePanel, CARD_W - 24, false)
	C.rangeBar:SetPoint("TOPLEFT", C.rangePanel, "TOPLEFT", 12, -26)

	-- 3. Price chart and stats.
	C.chartPanel = panel(content, 0, Y_CHART, 450, H_CHART, "14-DAY PRICE")
	C.chartNote = fs(C.chartPanel, 9, K.muted, "RIGHT")
	C.chartNote:SetPoint("TOPRIGHT", C.chartPanel, "TOPRIGHT", -12, -10)
	C.chartNote:SetText("bar = day price, line = low to high")
	C.chart = newChart(C.chartPanel, 430, 146, 14, true)
	C.chart:SetPoint("TOPLEFT", C.chartPanel, "TOPLEFT", 10, -28)
	C.chartEmpty = fs(C.chartPanel, 11, K.muted, "CENTER")
	C.chartEmpty:SetPoint("CENTER", C.chartPanel, "CENTER", 0, -6)
	C.chartEmpty:SetWidth(320)
	C.chartEmpty:SetWordWrap(true)
	C.chartEmpty:SetMaxLines(3)

	C.statPanel = panel(content, 458, Y_CHART, CARD_W - 458, H_CHART, "STATS")
	C.cells = {}
	for i, d in ipairs(STAT_CELLS) do
		local col, row = (i - 1) % 2, floor((i - 1) / 2)
		local label = fs(C.statPanel, 9, K.dim, "LEFT")
		label:SetPoint("TOPLEFT", C.statPanel, "TOPLEFT", 12 + col * 130, -28 - row * 30)
		label:SetText(d[1])
		local value = fs(C.statPanel, 12, K.text, "LEFT")
		value:SetPoint("TOPLEFT", C.statPanel, "TOPLEFT", 12 + col * 130, -40 - row * 30)
		value:SetWidth(124)
		C.cells[d[2]] = value
	end

	-- 4. Order book and time to sell.
	C.bookPanel = panel(content, 0, Y_BOOK, 450, H_BOOK, "ORDER BOOK")
	C.bookHeads = {}
	local bnote = fs(C.bookPanel, 9, K.muted, "RIGHT")
	bnote:SetPoint("TOPRIGHT", C.bookPanel, "TOPRIGHT", -12, -10)
	bnote:SetText("units for sale, cheapest first")
	C.bookHeads[#C.bookHeads + 1] = bnote
	local heads = { { "PRICE", 12, 100, "LEFT" }, { "UNITS AT THIS PRICE", 118, 200, "LEFT" } }
	for _, h in ipairs(heads) do
		local f = fs(C.bookPanel, 9, K.dim, h[4])
		f:SetPoint("TOPLEFT", C.bookPanel, "TOPLEFT", h[2], -28)
		f:SetWidth(h[3])
		f:SetText(h[1])
		C.bookHeads[#C.bookHeads + 1] = f
	end
	local cumHead = fs(C.bookPanel, 9, K.dim, "RIGHT")
	cumHead:SetPoint("TOPRIGHT", C.bookPanel, "TOPRIGHT", -12, -28)
	cumHead:SetWidth(100)
	cumHead:SetText("TOTAL UP TO HERE")
	C.bookHeads[#C.bookHeads + 1] = cumHead
	C.depthRows = {}
	for i = 1, DEPTH_ROWS do
		local y = -42 - (i - 1) * DEPTH_ROW_H
		local r = {}
		r.mark = C.bookPanel:CreateTexture(nil, "ARTWORK")
		r.mark:SetSize(3, DEPTH_ROW_H - 2)
		r.mark:SetPoint("TOPLEFT", C.bookPanel, "TOPLEFT", 3, y)
		sc(r.mark, K.gold)
		r.mark:Hide()
		r.price = fs(C.bookPanel, 10, K.text, "LEFT")
		r.price:SetPoint("TOPLEFT", C.bookPanel, "TOPLEFT", 12, y - 2)
		r.price:SetWidth(104)
		r.bar = C.bookPanel:CreateTexture(nil, "ARTWORK")
		r.bar:SetPoint("TOPLEFT", C.bookPanel, "TOPLEFT", 118, y - 1)
		r.bar:SetSize(1, DEPTH_ROW_H - 3)
		r.bar:Hide()
		r.qty = fs(C.bookPanel, 10, K.text, "LEFT")
		r.qty:SetPoint("TOPLEFT", C.bookPanel, "TOPLEFT", 122, y - 2)
		r.qty:SetWidth(210)
		r.cum = fs(C.bookPanel, 10, K.muted, "RIGHT")
		r.cum:SetPoint("TOPRIGHT", C.bookPanel, "TOPRIGHT", -12, y - 2)
		r.cum:SetWidth(90)
		C.depthRows[i] = r
	end
	C.bookFoot = fs(C.bookPanel, 9, K.muted, "LEFT")
	C.bookFoot:SetPoint("TOPLEFT", C.bookPanel, "TOPLEFT", 12, -42 - DEPTH_ROWS * DEPTH_ROW_H - 4)
	C.bookFoot:SetWidth(426)
	C.bookFoot:SetWordWrap(true)
	C.bookFoot:SetMaxLines(2)
	C.bookFoot:SetJustifyV("TOP")
	C.bookEmpty = fs(C.bookPanel, 11, K.muted, "CENTER")
	C.bookEmpty:SetPoint("CENTER", C.bookPanel, "CENTER", 0, -6)
	C.bookEmpty:SetWidth(360)
	C.bookEmpty:SetWordWrap(true)
	C.bookEmpty:SetMaxLines(5)

	C.ttsPanel = panel(content, 458, Y_BOOK, CARD_W - 458, H_BOOK, "TIME TO SELL")
	local tnote = fs(C.ttsPanel, 9, K.muted, "RIGHT")
	tnote:SetPoint("TOPRIGHT", C.ttsPanel, "TOPRIGHT", -12, -10)
	tnote:SetText("an estimate")
	C.tts = {}
	for i = 1, TTS_ROWS do
		local y = -30 - (i - 1) * 32
		local r = {}
		r.label = fs(C.ttsPanel, 11, K.text, "LEFT")
		r.label:SetPoint("TOPLEFT", C.ttsPanel, "TOPLEFT", 12, y)
		r.label:SetWidth(120)
		r.price = fs(C.ttsPanel, 10, K.muted, "LEFT")
		r.price:SetPoint("TOPLEFT", C.ttsPanel, "TOPLEFT", 12, y - 14)
		r.price:SetWidth(130)
		r.eta = fs(C.ttsPanel, 12, K.text, "RIGHT")
		r.eta:SetPoint("TOPRIGHT", C.ttsPanel, "TOPRIGHT", -12, y)
		r.eta:SetWidth(120)
		r.grade = fs(C.ttsPanel, 9, K.dim, "RIGHT")
		r.grade:SetPoint("TOPRIGHT", C.ttsPanel, "TOPRIGHT", -12, y - 15)
		r.grade:SetWidth(120)
		C.tts[i] = r
	end
	C.ttsNote = fs(C.ttsPanel, 10, K.muted, "LEFT")
	C.ttsNote:SetPoint("TOPLEFT", C.ttsPanel, "TOPLEFT", 12, -30 - TTS_ROWS * 32 - 4)
	C.ttsNote:SetWidth(CARD_W - 458 - 24)
	C.ttsNote:SetWordWrap(true)
	C.ttsNote:SetMaxLines(6)
	C.ttsNote:SetJustifyV("TOP")
	C.ttsEmpty = fs(C.ttsPanel, 11, K.muted, "CENTER")
	C.ttsEmpty:SetPoint("CENTER", C.ttsPanel, "CENTER", 0, -6)
	C.ttsEmpty:SetWidth(230)
	C.ttsEmpty:SetWordWrap(true)
	C.ttsEmpty:SetMaxLines(6)

	-- 5. Signals, watch.
	C.sigPanel = panel(content, 0, Y_SIGNALS, 450, H_SIGNALS, "BOARD SIGNALS")
	C.sig = {}
	for i = 1, 4 do
		local dot = C.sigPanel:CreateTexture(nil, "ARTWORK")
		dot:SetSize(6, 6)
		dot:SetPoint("TOPLEFT", C.sigPanel, "TOPLEFT", 12, -30 - (i - 1) * 16)
		local t = fs(C.sigPanel, 11, K.text, "LEFT")
		t:SetPoint("TOPLEFT", C.sigPanel, "TOPLEFT", 24, -27 - (i - 1) * 16)
		t:SetWidth(414)
		C.sig[i] = { dot = dot, text = t }
	end
	C.sigEmpty = fs(C.sigPanel, 11, K.muted, "LEFT")
	C.sigEmpty:SetPoint("TOPLEFT", C.sigPanel, "TOPLEFT", 12, -30)
	C.sigEmpty:SetWidth(420)
	C.sigEmpty:SetWordWrap(true)
	C.sigEmpty:SetMaxLines(3)
	C.sigEmpty:SetJustifyV("TOP")

	C.watchPanel = panel(content, 458, Y_SIGNALS, CARD_W - 458, H_SIGNALS, "WATCH")
	C.editor = newWatchEditor(C.watchPanel, true)

	-- 6. Your posts, and where the price comes from.
	C.postPanel = panel(content, 0, Y_POSTS, 450, H_POSTS, "YOUR LAST POSTS")
	C.posts = {}
	for i = 1, 4 do
		local l = fs(C.postPanel, 11, K.text, "LEFT")
		l:SetPoint("TOPLEFT", C.postPanel, "TOPLEFT", 12, -28 - (i - 1) * 16)
		l:SetWidth(200)
		local r = fs(C.postPanel, 11, K.text, "RIGHT")
		r:SetPoint("TOPRIGHT", C.postPanel, "TOPRIGHT", -12, -28 - (i - 1) * 16)
		r:SetWidth(180)
		C.posts[i] = { l = l, r = r }
	end
	C.postEmpty = fs(C.postPanel, 11, K.muted, "LEFT")
	C.postEmpty:SetPoint("TOPLEFT", C.postPanel, "TOPLEFT", 12, -30)
	C.postEmpty:SetWidth(420)
	C.postEmpty:SetWordWrap(true)
	C.postEmpty:SetMaxLines(3)
	C.postEmpty:SetJustifyV("TOP")

	C.srcPanel = panel(content, 458, Y_POSTS, CARD_W - 458, H_POSTS, "PRICE SOURCE")
	C.srcHead = fs(C.srcPanel, 11, K.text, "LEFT")
	C.srcHead:SetPoint("TOPLEFT", C.srcPanel, "TOPLEFT", 12, -28)
	C.srcHead:SetWidth(CARD_W - 458 - 24)
	C.srcBody = fs(C.srcPanel, 10, K.muted, "LEFT")
	C.srcBody:SetPoint("TOPLEFT", C.srcPanel, "TOPLEFT", 12, -46)
	C.srcBody:SetWidth(CARD_W - 458 - 24)
	C.srcBody:SetWordWrap(true)
	C.srcBody:SetMaxLines(4)
	C.srcBody:SetJustifyV("TOP")

	cardScroll(0)
end

local function agoDays(d)
	d = tonumber(d)
	if not d then return "-" end
	if d <= 0 then return "today" end
	if d == 1 then return "yesterday" end
	return format("%dd ago", floor(d))
end

-- One plain sentence on what the trend word rests on (the rules are in the README).
local function trendWhy(tr)
	if type(tr) ~= "table" then return "No price history for this item yet." end
	if tr.dir == "none" then
		local n = tonumber(tr.n) or 0
		return format("%d recorded day%s so far. A trend needs at least 3 scan days, so there is no verdict yet.", n, n == 1 and "" or "s")
	end
	local rel = format("%.1f%% %s its average of the earlier days", math.abs(tr.pct or 0), (tr.pct or 0) >= 0 and "above" or "below")
	if tr.word == "Bottoming" then
		return "Low in its 14-day range and no longer falling: " .. rel .. "."
	elseif tr.word == "Topping" then
		return "High in its 14-day range and no longer rising: " .. rel .. "."
	elseif tr.word == "Flat" then
		return "Within 3% of its average of the earlier days."
	elseif tr.word == "Spiking" or tr.word == "Crashing" then
		return "A sharp move, " .. rel .. "."
	end
	return "Now " .. rel .. "."
end

local function gradeWord(g)
	if g == "good" then return "good confidence" end
	if g == "fair" then return "fair confidence" end
	if g == "low" then return "low confidence" end
	return ""
end

-- Bucket names for the order book's tail levels (premium over the cheapest price).
local function bucketName(price, cheapest)
	if not cheapest or cheapest <= 0 then return "" end
	local r = price / cheapest
	if r <= 1.10 then return "to +10%" end
	if r <= 1.25 then return "to +25%" end
	if r <= 1.50 then return "to +50%" end
	return "beyond +50%"
end

local function paintBook(id, st)
	local d = dcall("Depth", id)
	local rows = C.depthRows
	if type(d) ~= "table" or #d == 0 then
		for i = 1, DEPTH_ROWS do
			local r = rows[i]
			r.mark:Hide(); r.bar:Hide(); r.price:SetText(""); r.qty:SetText(""); r.cum:SetText("")
		end
		C.bookFoot:SetText("")
		for _, h in ipairs(C.bookHeads) do h:Hide() end
		if st then
			C.bookEmpty:SetText("No order book for this item.\n" .. paint(K.dim, "This price comes from Auctionator, which keeps only the lowest price. Scan the auction house (Scan button or /dm scan) and every price level is recorded."))
		else
			C.bookEmpty:SetText("No order book yet.\n" .. paint(K.dim, "Scan the auction house (Scan button or /dm scan) to record who is selling this item at which price."))
		end
		return nil
	end
	C.bookEmpty:SetText("")
	for _, h in ipairs(C.bookHeads) do h:Show() end
	local cheapest = d[1].price
	local maxq = 1
	for i = 1, #d do if d[i].qty > maxq then maxq = d[i].qty end end
	-- the level the market price falls in: the last level at or below it
	local markAt
	local mk = tonumber(d.market)
	if mk then
		for i = 1, #d do if d[i].price <= mk then markAt = i end end
	end
	local barW = 214
	for i = 1, DEPTH_ROWS do
		local r, lv = rows[i], d[i]
		if lv then
			if lv.bucket then
				r.price:SetText(paint(K.muted, "from ") .. money(lv.price))
				r.qty:SetText(paint(K.muted, commas(lv.qty) .. " units, " .. bucketName(lv.price, cheapest)))
				r.bar:SetColorTexture(K.steel[1], K.steel[2], K.steel[3], 0.28)
			else
				r.price:SetText(money(lv.price))
				r.qty:SetText(commas(lv.qty))
				r.bar:SetColorTexture(K.steel[1], K.steel[2], K.steel[3], 0.6)
			end
			r.bar:SetWidth(max(2, floor(lv.qty / maxq * barW + 0.5)))
			r.bar:Show()
			r.cum:SetText(commas(lv.cum))
			if markAt == i then r.mark:Show() else r.mark:Hide() end
		else
			r.mark:Hide(); r.bar:Hide(); r.price:SetText(""); r.qty:SetText(""); r.cum:SetText("")
		end
	end
	local foot = commas(d.total) .. " units in " .. commas(d.auctions) .. " auctions, scanned " .. ago(d.scanned) .. "."
	local second = {}
	if mk then second[#second + 1] = "Gold edge: market price " .. money(mk) .. "." end
	if #d > d.exact then second[#second + 1] = "Faded rows are buckets, labelled by their lowest price." end
	if #second > 0 then foot = foot .. "\n" .. table.concat(second, " ") end
	C.bookFoot:SetText(foot)
	return d
end

local function paintSell(id, hasBook)
	local plan = dcall("SellPlan", id)
	local rows = C.tts
	local function blank()
		for i = 1, TTS_ROWS do
			local r = rows[i]
			r.label:SetText(""); r.price:SetText(""); r.eta:SetText(""); r.grade:SetText("")
		end
	end
	if type(plan) ~= "table" or plan.state == "nodepth" then
		blank()
		C.ttsNote:SetText("")
		C.ttsEmpty:SetText("Time to sell needs your own scans.\n" .. paint(K.dim, "It is worked out from how the order book changes between scans, so it needs several scans a few hours apart."))
		return
	end
	C.ttsEmpty:SetText("")
	for i = 1, TTS_ROWS do
		local r, p = rows[i], plan.rows[i]
		if p then
			r.label:SetText(p.label)
			r.price:SetText(money(p.price))
			if p.eta then
				r.eta:SetText(p.eta)
				r.eta:SetTextColor(K.text[1], K.text[2], K.text[3], 1)
				r.grade:SetText(gradeWord(p.grade))
			else
				local reason = p.info and p.info.reason
				r.eta:SetText(plan.state == "ok" and "no estimate" or "not yet")
				r.eta:SetTextColor(K.dim[1], K.dim[2], K.dim[3], 1)
				r.grade:SetText(plan.state == "ok" and reason or "")
			end
		else
			r.label:SetText(""); r.price:SetText(""); r.eta:SetText(""); r.grade:SetText("")
		end
	end
	local ev = plan.evidence or {}
	if plan.state == "ok" then
		C.ttsNote:SetText(format("Based on %d scan pair%s over about %d hours, with roughly %d units seen leaving the book. Cancelled listings count as sales here, so real sales can be slower.",
			ev.pairs or 0, (ev.pairs or 0) == 1 and "" or "s", floor((ev.hours or 0) + 0.5), floor((ev.sold or 0) + 0.5)))
	else
		local have
		if (ev.pairs or 0) > 0 then
			have = format("So far: %d usable scan pair%s over about %d hours, with no sale at these prices.", ev.pairs, ev.pairs == 1 and "" or "s", floor((ev.hours or 0) + 0.5))
		else
			have = "So far: no usable scan pair. Two scans between 6 minutes and 12 hours apart make one."
		end
		C.ttsNote:SetText((plan.reason or "Needs a few scans a few hours apart") .. ".\n" .. paint(K.dim, have))
	end
end

local function paintCard()
	local id = state.detail
	local newId = C.id ~= id
	C.id = id
	if newId then cardScroll(0) end
	local _, link, _, icon = itemInfo(id)
	C.icon:SetTexture(icon or QMARK)
	C.name:SetText(itemLabel(id))
	local st = dcall("Stats", id)
	local tr = dcall("Trend", id)
	local d0 = dcall("Depth", id)
	local ownScan = type(d0) == "table" and #d0 > 0
	C.sub:SetText(paint(K.muted, "item " .. tostring(id) .. (st and (ownScan and "  -  from your own scans" or "  -  from Auctionator") or "")))

	if st then
		C.bigPrice:SetText(money(st.price))
	else
		C.bigPrice:SetText(paint(K.dim, "no price"))
	end
	C.arrow:Set(tr)
	if tr then
		local col = K.muted
		if tr.dir == "up" then col = K.green elseif tr.dir == "down" then col = K.red end
		C.word:SetText(tr.word)
		C.word:SetTextColor(col[1], col[2], col[3], 1)
	else
		C.word:SetText("")
	end
	C.bigChange:SetText(st and st.changePct and pct(st.changePct) or "")

	-- Change over 1 / 3 / 7 / 14 days.
	local ch = dcall("Changes", id)
	for i = 1, 4 do
		local f, c = C.frames[i], ch and ch[i]
		local days = ({ 1, 3, 7, 14 })[i]
		f.label:SetText(days == 1 and "1 DAY" or (days .. " DAYS"))
		if c and c.pct then
			f.value:SetText(pct(c.pct))
			f.sub:SetText(c.span ~= c.days and paint(K.dim, "vs " .. c.span .. "d earlier") or "")
		else
			f.value:SetText(paint(K.dim, "-"))
			f.sub:SetText(paint(K.dim, "no history that far"))
		end
	end
	C.why:SetText(paint(tr and tr.dir == "up" and K.green or (tr and tr.dir == "down" and K.red or K.muted), tr and tr.word or "No trend") .. "  " .. trendWhy(tr))

	-- Range bar.
	C.rangeBar:Set(dcall("Range", id))

	-- Price chart.
	local hist = dcall("History", id, 14)
	local points = {}
	if type(hist) == "table" and #hist > 0 then
		local lastDay = tonumber(hist[#hist].day) or 0
		for i = 1, #hist do
			local h = hist[i]
			local top = tonumber(h.high) or tonumber(h.low)
			if top then
				local d = (tonumber(h.day) or lastDay) - lastDay
				local lines = { d == 0 and "Latest scan day" or format("%d days earlier", floor(-d)), "Price " .. money(top) }
				if h.low and h.high and h.low < h.high then
					lines[#lines + 1] = "Low " .. money(h.low) .. "   High " .. money(h.high)
				end
				if h.qty then lines[#lines + 1] = "Seen " .. commas(h.qty) end
				points[#points + 1] = { top = top, lo = tonumber(h.low), hi = tonumber(h.high), tip = lines, day = d }
			end
		end
	end
	if #points > 0 then
		C.chartEmpty:SetText("")
		local first = points[1].day
		C.chart:Set(points, { xFirst = first < 0 and format("%dd ago", floor(-first)) or "oldest", xLast = "latest" })
	else
		C.chart:Clear()
		C.chartEmpty:SetText("No price history for this item yet. Scan the auction house to record it.")
	end

	-- Stats.
	local cells = C.cells
	local dash = paint(K.dim, "-")
	if st then
		cells.price:SetText(money(st.price))
		cells.vendor:SetText(st.vendor and money(st.vendor) or dash)
		cells.lo:SetText(st.lo and money(st.lo) or dash)
		cells.hi:SetText(st.hi and money(st.hi) or dash)
		cells.avg:SetText(st.avg and money(st.avg) or dash)
		cells.market:SetText(st.market and money(st.market) or dash)
		cells.qty:SetText(st.qty and commas(st.qty) or dash)
		cells.listings:SetText(st.listings and commas(st.listings) or dash)
		cells.age:SetText(agoDays(st.age))
		cells.days:SetText(st.days and commas(st.days) or dash)
	else
		for _, c in pairs(cells) do c:SetText(dash) end
	end

	-- Order book and time to sell.
	local book = paintBook(id, st)
	paintSell(id, book ~= nil)

	-- Signals.
	local sigs = dcall("Signals", id)
	if type(sigs) ~= "table" then sigs = {} end
	for i = 1, 4 do
		local s, row = sigs[i], C.sig[i]
		if s then
			local col = s.tone == "good" and K.green or (s.tone == "bad" and K.red or K.gold)
			row.dot:SetColorTexture(col[1], col[2], col[3], 1)
			row.dot:Show()
			row.text:SetText(s.text or "")
			row.text:Show()
		else
			row.dot:Hide()
			row.text:Hide()
		end
	end
	if #sigs == 0 then
		C.sigEmpty:SetText("No pipeline signals for this item. They come from the analysis board when it has run.")
		C.sigEmpty:Show()
	else
		C.sigEmpty:Hide()
	end

	-- Posts.
	local posts = dcall("MyPosts", 400)
	local mine = {}
	if type(posts) == "table" then
		for _, p in ipairs(posts) do
			if p.id == id then
				mine[#mine + 1] = p
				if #mine >= 4 then break end
			end
		end
	end
	for i = 1, 4 do
		local p, row = mine[i], C.posts[i]
		if p then
			row.l:SetText(paint(K.muted, "x" .. commas(p.quantity or 1) .. "  " .. ago(p.time)))
			row.r:SetText(money(p.price))
			row.l:Show()
			row.r:Show()
		else
			row.l:Hide()
			row.r:Hide()
		end
	end
	if #mine == 0 then
		C.postEmpty:SetText("You have not posted this item. Your auctions are listed here once you have posted some.")
		C.postEmpty:Show()
	else
		C.postEmpty:Hide()
	end

	-- Price source.
	if not st then
		C.srcHead:SetText(paint(K.muted, "No price recorded"))
		C.srcBody:SetText("Neither your scans nor Auctionator have a price for this item.")
	elseif ownScan then
		C.srcHead:SetText("Your own scans")
		C.srcBody:SetText("Last seen " .. agoDays(st.age) .. ". Full order book and sell-time estimates are available.")
	else
		C.srcHead:SetText("Auctionator")
		C.srcBody:SetText("Last seen " .. agoDays(st.age) .. ". Auctionator keeps only the lowest price per day, so there is no order book or sell-time estimate. Scan the auction house to add them.")
	end

	-- Watch controls: reload when the item changed, or after a watch change.
	C.editor:Load(id, newId or C.editor.dirty)
	C.editor.dirty = false
end

---------------------------------------------------------------------------
-- Window assembly
---------------------------------------------------------------------------

local function paintTabs()
	local hits = 0
	for _, w in ipairs(watchEntries()) do if w.hit then hits = hits + 1 end end
	for _, t in ipairs(TABS) do
		local b = tabButtons[t[1]]
		local active = (t[1] == state.tab) and not state.detail
		local col = active and K.gold or K.muted
		b.label:SetTextColor(col[1], col[2], col[3], 1)
		local text = t[2]
		if t[1] == "watch" and hits > 0 then text = text .. " " .. paint(K.gold, "(" .. hits .. ")") end
		b.label:SetText(text)
		if active then b.under:Show() else b.under:Hide() end
	end
end

local function ensurePage(key)
	local pg = pages[key]
	if pg.frame then return pg end
	pg.frame = CreateFrame("Frame", nil, body)
	pg.frame:SetAllPoints(body)
	pg.frame:Hide()
	pg.P = pg.build(pg.frame)
	return pg
end

local function paintAll()
	if not win then return end
	guarded("header", paintHeader)
	if state.detail then
		card:Show()
		guarded("card", paintCard)
	else
		card:Hide()
		local pg = ensurePage(state.tab)
		for key, other in pairs(pages) do
			if other.frame then
				if key == state.tab then other.frame:Show() else other.frame:Hide() end
			end
		end
		guarded(state.tab, pg.paint)
	end
	guarded("tabs", paintTabs)
end

local function setTab(key)
	if not VALID_TAB[key] then key = "pulse" end
	state.tab = key
	state.detail = nil
	local ws = windowSettings()
	if ws then ws.tab = key end
end

local function ensureWindow()
	if win then return win end
	local ws = windowSettings()
	if ws and VALID_TAB[ws.tab] then state.tab = ws.tab end

	win = CreateFrame("Frame", "DecadesMarketWindow", UIParent, "BackdropTemplate")
	win:SetSize(760, 500)
	win:SetFrameStrata("HIGH")
	win:SetToplevel(true)
	win:SetClampedToScreen(true)
	win:SetMovable(true)
	win:SetDontSavePosition(true)
	win:EnableMouse(true)
	win:SetBackdrop(BACKDROP)
	win:SetBackdropColor(K.bg[1], K.bg[2], K.bg[3], K.bg[4])
	win:SetBackdropBorderColor(K.border[1], K.border[2], K.border[3], 1)
	win:ClearAllPoints()
	if ws and type(ws.point) == "string" and tonumber(ws.x) and tonumber(ws.y) then
		win:SetPoint(ws.point, UIParent, ws.rel or ws.point, ws.x, ws.y)
	else
		win:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
	end
	if UISpecialFrames then
		local listed = false
		for _, n in ipairs(UISpecialFrames) do
			if n == "DecadesMarketWindow" then listed = true end
		end
		if not listed then table.insert(UISpecialFrames, "DecadesMarketWindow") end
	end
	win:Hide()

	buildHeader()

	-- Tab strip.
	tabButtons = {}
	local x = 12
	for _, t in ipairs(TABS) do
		local key = t[1]
		local b = CreateFrame("Button", nil, win)
		b:SetSize(92, 26)
		b:SetPoint("TOPLEFT", win, "TOPLEFT", x, -68)
		b.label = fs(b, 12, K.muted, "CENTER")
		b.label:SetPoint("CENTER", b, "CENTER", 0, 1)
		b.label:SetText(t[2])
		b.under = b:CreateTexture(nil, "OVERLAY")
		sc(b.under, K.gold)
		b.under:SetHeight(2)
		b.under:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 8, 0)
		b.under:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -8, 0)
		b.under:Hide()
		b:RegisterForClicks("LeftButtonUp")
		b:SetScript("OnEnter", function(self)
			if not (key == state.tab and not state.detail) then self.label:SetTextColor(K.text[1], K.text[2], K.text[3], 1) end
		end)
		b:SetScript("OnLeave", function() paintTabs() end)
		b:SetScript("OnClick", function()
			setTab(key)
			paintAll()
		end)
		tabButtons[key] = b
		x = x + 94
	end
	local hint = fs(win, 10, K.dim, "RIGHT")
	hint:SetPoint("TOPRIGHT", win, "TOPRIGHT", -14, -76)
	hint:SetText("click: details   shift-click: link   right-click: watch")
	local line = win:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(1, 1, 1, 0.07)
	line:SetHeight(1)
	line:SetPoint("TOPLEFT", win, "TOPLEFT", 1, -95)
	line:SetPoint("TOPRIGHT", win, "TOPRIGHT", -1, -95)

	body = CreateFrame("Frame", nil, win)
	body:SetSize(736, 390)
	body:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -102)

	pages.pulse = { build = buildPulse, paint = paintPulse }
	pages.bags = { build = buildBags, paint = paintBags }
	pages.watch = { build = buildWatch, paint = paintWatch }
	pages.movers = { build = buildMovers, paint = paintMovers }
	pages.ledger = { build = buildLedger, paint = paintLedger }
	pages.settings = { build = buildSettings, paint = paintSettings }
	buildCard()

	win:SetScript("OnShow", function() paintAll() end)
	return win
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function UI.Show(tab)
	ensureWindow()
	if tab and VALID_TAB[tab] then setTab(tab) end
	win:Show()
	paintAll()
end

function UI.Hide()
	if win then win:Hide() end
end

function UI.Toggle()
	ensureWindow()
	if win:IsShown() then win:Hide() else UI.Show() end
end

-- now = true repaints at once; otherwise at most one repaint per 0.1s.
function UI.Refresh(now)
	if not win or not win:IsShown() then return end
	if now == true then
		paintAll()
		return
	end
	if pendingPaint then return end
	pendingPaint = true
	local function run()
		pendingPaint = false
		if win and win:IsShown() then paintAll() end
	end
	if ns.After then ns.After(0.1, run) else run() end
end

-- The shared widgets, for other modules and the test rig: UI.NewArrow(parent):Set(trend),
-- UI.NewRange(parent, width, compact):Set(ns.Data.Range(id)).
UI.NewArrow = newArrow
UI.NewRange = newRange

function UI.ShowItem(id)
	id = tonumber(id)
	if not id then return end
	ensureWindow()
	state.detail = id
	win:Show()
	paintAll()
end

---------------------------------------------------------------------------
-- Events and slash commands (registrations only; no work at load)
---------------------------------------------------------------------------

if ns.On then
	ns.On("DUMP_DONE", function()
		lastDumpAt = time()
		UI.Refresh()
	end)
	ns.On("PRICES_CHANGED", function() UI.Refresh() end)
	ns.On("WATCH_CHANGED", function()
		if pages.watch and pages.watch.P then pages.watch.P.editor.dirty = true end
		if C.editor then C.editor.dirty = true end
		UI.Refresh()
	end)
	ns.On("SETTINGS_CHANGED", function() UI.Refresh() end)
	ns.On("SCAN_PROGRESS", function() UI.Refresh() end)
	ns.On("SCAN_STATE", function() UI.Refresh() end)
	ns.On("LEDGER_CHANGED", function() UI.Refresh() end)
end

if ns.RegisterEvent then
	ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function() UI.Refresh() end)
end

if ns.RegisterSlash then
	ns.RegisterSlash("show", function() UI.Show() end, "open the market window")
	ns.RegisterSlash("bags", function() UI.Show("bags") end, "open the window on your bags")
	ns.RegisterSlash("item", function(rest)
		local id = modcall("Util", "ItemID", rest or "")
		if id then
			UI.ShowItem(id)
		elseif ns.Print then
			ns.Print("Usage: /dm item <item link or id>")
		end
	end, "open an item's detail card: /dm item <link|id>")
end
