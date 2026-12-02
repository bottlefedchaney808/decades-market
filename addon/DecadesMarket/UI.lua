local ADDON, ns = ... -- luacheck: ignore ADDON

-- Decades Market: the trading window. One movable 900x500 frame (a header strip, a left navigation rail
-- of grouped pages and a 736x414 page area), drawn entirely from solid colour textures
-- (Interface\Buttons\WHITE8X8 backdrops and SetColorTexture), so no art file is needed.
-- Created on first show. Everything it reads goes through the ns contract; every module may be
-- missing, and a missing one shows a designed empty state instead of an error.
--
-- This file holds the frame, the navigation, the shared widgets (exported as UI.Kit), the help system and the
-- market pages (Pulse, Movers, Watchlist, Settings) and the item card. UITools.lua (loaded after it) registers
-- the trading pages through UI.RegisterPage and adds the tool sections to the item card through UI.CardExt.

local UI = ns.UI or {}
ns.UI = UI

local floor, max, min = math.floor, math.max, math.min
local abs_ = math.abs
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
-- Help: one shared tooltip helper. Every control names a help entry by a reference string and the text
-- comes from the data: ns.Tools.HELP[tool] (the trading tools) or UI.HELP.ui (the window's own controls).
--   "reset"                 the tool's title and text
--   "reset:watch"           Tools.HELP.reset.actions.watch
--   "reset:col:plan"        Tools.HELP.reset.columns.plan   (a column header)
--   "ui:scan"               UI.HELP.ui.actions.scan
-- A disabled control says why: whyKey is a Tools.REASONS key (the entry's own `unavailable` text, else the
-- tool's, else the reason itself, verbatim) or whyText is a sentence. Text is used as written in the data.
---------------------------------------------------------------------------

UI.HELP = UI.HELP or { ui = { title = "Decades Market", text = "", actions = {}, columns = {} } }

local function helpSplit(ref)
	local parts = {}
	for p in string.gmatch(ref, "[^:]+") do parts[#parts + 1] = p end
	return parts
end

-- UI.HelpEntry(ref) -> { title, text, unavailable } or nil
function UI.HelpEntry(ref)
	if type(ref) ~= "string" then return nil end
	local parts = helpSplit(ref)
	local tool = parts[1]
	local src
	if tool == "ui" then src = UI.HELP elseif type(ns.Tools) == "table" then src = ns.Tools.HELP end
	local h = type(src) == "table" and src[tool] or nil
	if type(h) ~= "table" then return nil end
	if #parts == 1 then return h end
	if parts[2] == "col" then return h.columns and h.columns[parts[3]] or nil end
	return h.actions and h.actions[parts[2]] or nil
end

-- the sentence for a refusal key as this control's help gives it
local function whySentence(ref, key)
	local e = UI.HelpEntry(ref)
	if e and e.unavailable and e.unavailable[key] then return e.unavailable[key] end
	local tool = helpSplit(ref or "")[1]
	local src = tool == "ui" and UI.HELP or (type(ns.Tools) == "table" and ns.Tools.HELP or nil)
	local h = type(src) == "table" and src[tool] or nil
	if h and h.unavailable and h.unavailable[key] then return h.unavailable[key] end
	if type(ns.Tools) == "table" and ns.Tools.REASONS and ns.Tools.REASONS[key] then return ns.Tools.REASONS[key] end
	return key
end

-- UI.HelpLines(ref, whyKey, whyText) -> { title, text, "Unavailable: ..." } or nil when there is no such entry
function UI.HelpLines(ref, whyKey, whyText)
	local e = UI.HelpEntry(ref)
	if not e then return nil end
	local lines = { tostring(e.title or ""), tostring(e.text or "") }
	local why = whyText
	if not why and whyKey then why = whySentence(ref, whyKey) end
	if why then lines[#lines + 1] = "Unavailable: " .. why end
	return lines
end

local function showTip(owner, lines, anchor)
	if not GameTooltip or type(lines) ~= "table" then return end
	GameTooltip:SetOwner(owner, anchor or "ANCHOR_BOTTOM")
	for i, line in ipairs(lines) do
		if i == 1 then
			GameTooltip:AddLine(line, 1, 0.82, 0)
		elseif string.sub(line, 1, 12) == "Unavailable:" then
			GameTooltip:AddLine(line, 1, 0.6, 0.35, true)
		else
			GameTooltip:AddLine(line, 0.85, 0.87, 0.92, true)
		end
	end
	GameTooltip:Show()
end
UI.ShowTip = showTip

-- Show the help of a control (set up by AttachHelp / button): its helpRef, and why it is off when it is.
function UI.ShowHelp(owner)
	local lines = UI.HelpLines(owner.helpRef, owner.whyKey, owner.whyText)
	if lines then showTip(owner, lines, owner.helpAnchor) end
end

-- Give any frame (a label, a chip, a legend, a column head) a help tooltip.
function UI.AttachHelp(frame, ref, anchor)
	frame.helpRef = ref
	frame.helpAnchor = anchor
	if frame.EnableMouse then frame:EnableMouse(true) end
	if not frame.helpHooked then
		frame.helpHooked = true
		frame:HookScript("OnEnter", function(self) UI.ShowHelp(self) end)
		frame:HookScript("OnLeave", function(self)
			if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
		end)
	end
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

-- button(parent, text, w, h, onClick, accent, help): help is a reference for the shared help helper above.
-- A disabled button stays on screen, ignores clicks and says why on hover (SetWhy / SetDisabled).
local function button(parent, text, w, h, onClick, accent, help)
	local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
	b:SetSize(w, h)
	b:SetBackdrop(BACKDROP)
	b.accent = accent and true or false
	b.label = fs(b, 11, accent and K.gold or K.text, "CENTER")
	b.label:SetPoint("CENTER")
	b.label:SetText(text or "")
	b.onClick = onClick
	b.helpRef = help
	function b.Restyle(self, hot)
		if self.disabled then
			-- visible but off: flat, dim label, no gold edge (the reason is in the tooltip and beside it)
			self:SetBackdropColor(K.bg[1], K.bg[2], K.bg[3], 1)
			self:SetBackdropBorderColor(K.border[1], K.border[2], K.border[3], 1)
			self.label:SetTextColor(K.dim[1], K.dim[2], K.dim[3], 1)
			return
		end
		local fill = hot and K.panel2 or K.panel
		local edge = (self.active or hot) and K.gold or K.border
		if self.accent and not hot and not self.active then edge = { 0.55, 0.45, 0.0, 1 } end
		self:SetBackdropColor(fill[1], fill[2], fill[3], 1)
		self:SetBackdropBorderColor(edge[1], edge[2], edge[3], 1)
		local lc = (self.active or self.accent) and K.gold or K.text
		self.label:SetTextColor(lc[1], lc[2], lc[3], 1)
	end
	-- SetDisabled(on, tipLines): the old form, with its own tooltip lines
	function b.SetDisabled(self, on, tip)
		self.disabled = on and true or false
		self.tip = on and tip or nil
		if not on then self.whyKey, self.whyText = nil, nil end
		self:Restyle(false)
	end
	-- SetWhy(on, reasonKey, text): disabled with a reason named by a Tools.REASONS key or given as a sentence;
	-- the tooltip is the control's help followed by "Unavailable: <reason>"
	function b.SetWhy(self, on, key, textWhy)
		self.disabled = on and true or false
		self.tip = nil
		self.whyKey = on and key or nil
		self.whyText = on and textWhy or nil
		self:Restyle(false)
	end
	function b.SetHelp(self, ref) self.helpRef = ref end
	function b.SetActive(self, on)
		self.active = on and true or false
		self:Restyle(false)
	end
	b:RegisterForClicks("LeftButtonUp")
	b:SetScript("OnEnter", function(self)
		self:Restyle(true)
		if self.disabled and self.tip then
			showTip(self, self.tip, "ANCHOR_BOTTOM")
		elseif self.helpRef then
			UI.ShowHelp(self)
		end
	end)
	b:SetScript("OnLeave", function(self)
		self:Restyle(false)
		if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
	end)
	b:SetScript("OnClick", function(self) if self.onClick and not self.disabled then self.onClick(self) end end)
	b:Restyle(false)
	return b
end

-- A text input on a dark well. Returns the well; .edit is the EditBox.
local function newEdit(parent, w, h, placeholder, onEnter, help)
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
	if help then UI.AttachHelp(e, help) end
	well.helpRef = help
	return well
end

-- 2.7.0: type part of an item's NAME into an item box and a list of matches drops down under it (Data.FindItems:
-- names from your scans and the client's item cache). Click a match, or press Enter to take the first one.
-- onPick(id, versionKey, name). Links and IDs work as before: the list stays closed for them.
local SUGGEST_ROWS = 8
local suggestFrame = nil
local function suggestBox()
	if suggestFrame then return suggestFrame end
	local f = box(UIParent, 300, 20, K.solid, K.gold)
	f:SetFrameStrata("TOOLTIP")
	f.rows = {}
	for i = 1, SUGGEST_ROWS do
		local r = CreateFrame("Button", nil, f)
		r:SetSize(296, 18)
		r:SetPoint("TOPLEFT", f, "TOPLEFT", 2, -2 - (i - 1) * 18)
		r.hov = r:CreateTexture(nil, "BACKGROUND")
		r.hov:SetAllPoints(r)
		r.hov:SetColorTexture(1, 1, 1, 0.08)
		r.hov:Hide()
		r.text = fs(r, 11, K.text, "LEFT")
		r.text:SetPoint("LEFT", r, "LEFT", 6, 0)
		r.text:SetWidth(284)
		r:SetScript("OnEnter", function(self) self.hov:Show() end)
		r:SetScript("OnLeave", function(self) self.hov:Hide() end)
		r:SetScript("OnClick", function(self)
			local owner, m = f.owner, self.m
			f:Hide()
			if owner and m and owner.onPick then owner.onPick(m.id, m.key, m.name) end
		end)
		f.rows[i] = r
	end
	f.more = fs(f, 10, K.muted, "LEFT")
	f:Hide()
	suggestFrame = f
	return f
end

local function looksLikeName(text)
	text = trim(text or "")
	if #text < 2 then return false end
	if string.find(text, "item:", 1, true) or string.find(text, "^%d+$") then return false end
	return true
end

local function showSuggest(well, matches, total)
	local f = suggestBox()
	if not matches or #matches == 0 then
		if f.owner == well then f:Hide() end
		return
	end
	f.owner = well
	f:ClearAllPoints()
	f:SetPoint("TOPLEFT", well, "BOTTOMLEFT", 0, -2)
	local n = math.min(#matches, SUGGEST_ROWS)
	for i, r in ipairs(f.rows) do
		local m = matches[i]
		if i <= n and m then
			r.m = m
			local label = m.name
			if m.key then label = label .. paint(K.muted, "  version") end
			r.text:SetText(label)
			r:Show()
		else
			r.m = nil
			r:Hide()
		end
	end
	local h = n * 18 + 4
	if (total or n) > n then
		f.more:ClearAllPoints()
		f.more:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -h)
		f.more:SetText(format("%d more: type more of the name", total - n))
		f.more:Show()
		h = h + 16
	else
		f.more:Hide()
	end
	f:SetHeight(h)
	f:Show()
end

local function hideSuggest(well)
	if suggestFrame and (well == nil or suggestFrame.owner == well) then suggestFrame:Hide() end
end

-- Resolve what the player typed into an item box: a link, an ID or a name. Returns id, versionKey (nil) or
-- nil + the sentence to show. A name that matches several items opens the list instead.
local function resolveText(text, well)
	local plainOnly = well and well.plainOnly or nil
	local D = ns.Data
	if not (D and D.ResolveItem) then
		local id = modcall("Util", "ItemID", text)
		return id, nil, id == nil and "Paste an item link or type an item ID." or nil
	end
	local ok, id, key, matches = pcall(D.ResolveItem, text, plainOnly)
	if not ok then return nil, nil, "Could not read that item." end
	if id then return id, key end
	if matches and #matches > 0 then
		if well then showSuggest(well, matches, #matches) end
		return nil, nil, format("%d items match \"%s\": pick one from the list.", #matches, trim(text))
	end
	if plainOnly then
		return nil, nil, format("No item named \"%s\" in your scans or the item cache (this list tracks an item across all its versions: type the plain name, without \"of the ...\"). Paste a link or an item ID, or scan first.", trim(text))
	end
	return nil, nil, format("No item named \"%s\" in your scans or the item cache. Paste a link or an item ID, or scan first.", trim(text))
end

local function attachSuggest(well, onPick, plainOnly)
	well.onPick = onPick
	well.plainOnly = plainOnly and true or nil
	local e = well.edit
	e:HookScript("OnTextChanged", function(self, user)
		if user == false then return end
		local t = self:GetText() or ""
		if not looksLikeName(t) then hideSuggest(well) return end
		local D = ns.Data
		if not (D and D.FindItems) then return end
		local ok, m, total = pcall(D.FindItems, t, SUGGEST_ROWS, well.plainOnly)
		if ok then showSuggest(well, m, total) end
	end)
	e:HookScript("OnEditFocusLost", function()
		-- a click on a match lands after the focus leaves: hide a moment later
		if ns.After then ns.After(0.2, function() hideSuggest(well) end) else hideSuggest(well) end
	end)
	e:HookScript("OnEscapePressed", function() hideSuggest(well) end)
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
			put(1, 5, 6, 2, self.mono or K.dim, 0.7)
			self.kind = "none"
			return
		end
		if tr.dir == "flat" or (tr.strength or 0) < 1 then
			put(1, 9, 6, 2, self.mono or K.muted, 1)
			self.kind = "flat"
			return
		end
		local up = tr.dir == "up"
		local col = self.mono or (up and K.green or K.red)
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
-- Momentum meter: a centre-zero bar built from solid textures. The fill grows from the centre tick
-- to the right (green, price gaining upward force) or to the left (red, downward force), in
-- proportion to the score (-100..+100). Compact (rows) is just the bar; full adds end ticks. No
-- history: a short dim dash. A Fading move is drawn fainter. Created once; Set resets all of it.
---------------------------------------------------------------------------

local MOM_ROW_W = 30

local function newMomentum(parent, w, compact)
	local m = CreateFrame("Frame", nil, parent)
	m.w, m.compact = w, compact and true or false
	local barH = compact and 5 or 10
	m:SetSize(w, compact and 12 or 22)
	local top = compact and 3 or 6
	m.track = m:CreateTexture(nil, "BACKGROUND")
	m.track:SetPoint("TOPLEFT", m, "TOPLEFT", 0, -top)
	m.track:SetSize(w, barH)
	m.track:SetColorTexture(1, 1, 1, 0.10)
	m.fill = m:CreateTexture(nil, "ARTWORK")
	m.fill:SetSize(1, barH)
	m.fill:Hide()
	m.centre = m:CreateTexture(nil, "OVERLAY")
	m.centre:SetSize(1, barH + (compact and 2 or 6))
	m.centre:SetPoint("TOP", m, "TOPLEFT", floor(w / 2), -(top - (compact and 1 or 3)))
	m.centre:SetColorTexture(1, 1, 1, 0.85)
	if not compact then
		m.endL = m:CreateTexture(nil, "ARTWORK")
		m.endR = m:CreateTexture(nil, "ARTWORK")
		for _, t in ipairs({ m.endL, m.endR }) do
			t:SetSize(1, barH)
			t:SetColorTexture(1, 1, 1, 0.22)
		end
		m.endL:SetPoint("TOPLEFT", m.track, "TOPLEFT", floor(w / 4), 0)
		m.endR:SetPoint("TOPLEFT", m.track, "TOPLEFT", floor(w * 3 / 4), 0)
	end
	-- mom = ns.Data.Momentum(id) or nil
	function m.Set(self, mom)
		self.fill:Hide()
		self:SetAlpha(1)
		self.kind = "none"
		if type(mom) ~= "table" or mom.state == nil or mom.state == "none" or type(mom.score) ~= "number" then
			return
		end
		local half = floor(self.w / 2)
		local len = floor(abs_(mom.score) / 100 * half + 0.5)
		if mom.score ~= 0 and len < 1 then len = 1 end
		local col = mom.score > 0 and K.green or K.red
		self.fill:ClearAllPoints()
		if mom.score > 0 then
			self.fill:SetPoint("TOPLEFT", self.track, "TOPLEFT", half, 0)
		else
			self.fill:SetPoint("TOPRIGHT", self.track, "TOPLEFT", half, 0)
		end
		if mom.score ~= 0 then
			self.fill:SetSize(len, self.compact and 5 or 10)
			self.fill:SetColorTexture(col[1], col[2], col[3], 1)
			self.fill:Show()
		end
		if mom.state == "fading" then self:SetAlpha(0.55) end
		self.kind = (mom.score > 0 and "up" or (mom.score < 0 and "down" or "zero")) .. len
	end
	return m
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

-- link: an item string of one VERSION of the item (2.7.0), so the tooltip shows that version's real stats
local function itemTip(owner, id, link)
	if not GameTooltip then return end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	local ok = false
	if type(link) == "string" and GameTooltip.SetHyperlink then ok = pcall(GameTooltip.SetHyperlink, GameTooltip, link) end
	if not ok and GameTooltip.SetItemByID then ok = pcall(GameTooltip.SetItemByID, GameTooltip, id) end
	if not ok then GameTooltip:SetText(itemLabel(id)) end
	GameTooltip:AddLine("Click: details   Shift-click: link   Alt-click: buy   Right-click: watch", K.muted[1], K.muted[2], K.muted[3])
	GameTooltip:Show()
end

local function hideTip(owner)
	if GameTooltip and GameTooltip:GetOwner() == owner then GameTooltip:Hide() end
end

local function linkItem(id, vlink, vname)
	local _, link, quality = itemInfo(id)
	if type(vlink) == "string" and type(vname) == "string" then
		local hex = ({ [0] = "ff9d9d9d", "ffffffff", "ff1eff00", "ff0070dd", "ffa335ee", "ffff8000", "ffe6cc80" })[tonumber(quality) or 2] or "ff1eff00"
		link = "|c" .. hex .. "|H" .. vlink .. "|h[" .. vname .. "]|h|r"
	end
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
		linkItem(id, row.vlink, row.vname)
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
local NCOL = 8     -- text columns a row can carry

local function applyLayout(row, lay)
	row.layout = lay
	local edge = 0
	for i = 1, NCOL do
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
	if lay.mom then
		row.mom:ClearAllPoints()
		row.mom:SetPoint("RIGHT", row, "RIGHT", -lay.mom.right, 0)
		row.mom:Show()
		edge = max(edge, lay.mom.right + MOM_ROW_W)
	else
		row.mom:Hide()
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
			b.helpRef = def.help
			b:SetWidth(def.w or 22)
			b:Show()
			edge = max(edge, def.right + (def.w or 22))
		else
			b:Hide()
		end
	end
	row.name:ClearAllPoints()
	if lay.noIcon then
		row.icon:Hide()
		row.name:SetPoint("LEFT", row, "LEFT", 10, 0)
	else
		row.icon:Show()
		row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
	end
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
	for k = 1, NCOL do
		r.c[k] = fs(r, 12, K.text, "RIGHT")
	end
	r.spark = newSpark(r)
	r.arrow = newArrow(r)
	r.range = newRange(r, RANGE_W, true)
	r.mom = newMomentum(r, MOM_ROW_W, true)
	r.chip = newChip(r)
	r.b1 = button(r, "", 22, rowH - 6, function() if L.opts.onBtn1 and r.item ~= nil then L.opts.onBtn1(r, r.item) end end)
	r.b2 = button(r, "", 22, rowH - 6, function() if L.opts.onBtn2 and r.item ~= nil then L.opts.onBtn2(r, r.item) end end)
	r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	r:SetScript("OnEnter", function(self)
		self.hov:Show()
		if self.id and not L.opts.noTip then itemTip(self, self.id, self.vlink) end
	end)
	r:SetScript("OnLeave", function(self)
		self.hov:Hide()
		hideTip(self)
	end)
	r:SetScript("OnClick", function(self, button)
		if self.item == nil then return end
		-- Alt-click on any item row, on any page: the Buy panel, with the page's own numbers when it has a buy rule
		if button == "LeftButton" and not L.opts.noBuy and IsAltKeyDown and IsAltKeyDown() and UI.ShowBuy then
			local spec = L.opts.buyOf and L.opts.buyOf(self.item) or nil
			if not spec and type(self.id) == "number" and UI.BuySpecFor then spec = UI.BuySpecFor(self.id) end
			if spec then UI.ShowBuy(spec) return end
		end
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

	local function stopDrag()
		f:SetScript("OnUpdate", nil)
		L.dragCursor = nil
		if L.rowsDirty then
			L.rowsDirty = nil
			L:PaintRows()
		end
	end
	thumb:SetScript("OnMouseDown", function()
		local _, cy = GetCursorPosition()
		local scale = f:GetEffectiveScale()
		if type(scale) ~= "number" or scale <= 0 then scale = 1 end
		L.dragY, L.dragOff, L.dragCursor = cy / scale, L.offset, nil
		f:SetScript("OnUpdate", function()
			local _, y = GetCursorPosition()
			if y == L.dragCursor then return end
			L.dragCursor = y
			local sc2 = f:GetEffectiveScale()
			if type(sc2) ~= "number" or sc2 <= 0 then sc2 = 1 end
			local room = (L.trackH or 0) - (L.thumbH or 0)
			local maxOff = max(0, #L.items - L.vis)
			if room <= 0 or maxOff <= 0 then return end
			local off = L.dragOff + floor((L.dragY - y / sc2) / room * maxOff + 0.5)
			if off < 0 then off = 0 elseif off > maxOff then off = maxOff end
			if off == L.offset then return end
			L.offset = off
			L:PlaceThumb()
			-- the thumb follows the cursor every frame; the rows, which read prices and
			-- ask the client for item names, repaint at most 20 times a second
			local now = (type(GetTime) == "function" and GetTime()) or time()
			if not L.paintedAt or now - L.paintedAt >= 0.05 then
				L.paintedAt = now
				L.rowsDirty = nil
				L:PaintRows()
			else
				L.rowsDirty = true
			end
		end)
	end)
	thumb:SetScript("OnMouseUp", stopDrag)
	thumb:SetScript("OnHide", stopDrag)
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta) L:ScrollTo(L.offset - delta * 3) end)

	-- Empty state: a gold dash, a title and one sentence about what will fill the list.
	local eb = CreateFrame("Frame", nil, f)
	eb:SetSize(460, 130)
	eb:SetPoint("CENTER", f, "CENTER", 0, 0)
	eb.dash = eb:CreateTexture(nil, "ARTWORK")
	eb.dash:SetSize(28, 2)
	eb.dash:SetPoint("TOP", eb, "TOP", 0, 0)
	sc(eb.dash, K.gold)
	eb.title = fs(eb, 14, K.text, "CENTER")
	eb.title:SetPoint("TOP", eb, "TOP", 0, -12)
	eb.title:SetWidth(460)
	eb.sub = fs(eb, 11, K.muted, "CENTER")
	eb.sub:SetPoint("TOP", eb, "TOP", 0, -36)
	eb.sub:SetWidth(430)
	eb.sub:SetWordWrap(true)
	eb.sub:SetMaxLines(6)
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
			if d.head then defs[#defs + 1] = { text = d.head, right = d.right, w = d.w, align = d.align or "RIGHT", help = d.help } end
		end
		if lay.spark and lay.spark.head then
			defs[#defs + 1] = { text = lay.spark.head, right = lay.spark.right, w = SPARK_W, align = "CENTER", help = lay.spark.help }
		end
		if lay.chip and lay.chip.head then
			defs[#defs + 1] = { text = lay.chip.head, right = lay.chip.right, w = lay.chip.w, align = "CENTER", help = lay.chip.help }
		end
		if lay.range and lay.range.head then
			defs[#defs + 1] = { text = lay.range.head, right = lay.range.right, w = RANGE_W, align = "CENTER", help = lay.range.help }
		end
		if lay.mom and lay.mom.head then
			defs[#defs + 1] = { text = lay.mom.head, right = lay.mom.right, w = MOM_ROW_W, align = "CENTER", help = lay.mom.help }
		end
		defs[#defs + 1] = { text = lay.nameHead or "ITEM", left = lay.noIcon and 10 or (8 + (self.rowH - 6) + 6), w = 160, align = "LEFT", help = lay.nameHelp }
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
			-- a head with help gets a transparent hover frame over it
			self.headTips = self.headTips or {}
			local tip = self.headTips[i]
			if not tip then
				tip = CreateFrame("Frame", nil, f)
				tip:SetHeight(12)
				self.headTips[i] = tip
			end
			tip:ClearAllPoints()
			if d.left then
				tip:SetPoint("BOTTOMLEFT", f, "TOPLEFT", d.left + 1, 2)
			else
				tip:SetPoint("BOTTOMRIGHT", f, "TOPRIGHT", -(SB + d.right), 2)
			end
			tip:SetWidth(math.min(d.w, 150))
			if d.help then
				UI.AttachHelp(tip, d.help, "ANCHOR_TOP")
				tip:Show()
			else
				tip.helpRef = nil
				tip:Hide()
			end
		end
		for i = #defs + 1, #self.heads do
			self.heads[i]:Hide()
			if self.headTips and self.headTips[i] then self.headTips[i].helpRef = nil; self.headTips[i]:Hide() end
		end
	end

	function L.PaintRows(self)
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
		if n == 0 then self.empty:Show() else self.empty:Hide() end
	end

	function L.PlaceThumb(self)
		local n = #self.items
		local maxOff = max(0, n - self.vis)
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
	end

	function L.Update(self)
		self:PaintRows()
		self:PlaceThumb()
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

-- Shared row setup: icon, quality-coloured name, sparkline. ver (2.7.0): { name, link } of one VERSION of the
-- item: the row shows the version's full name and its hover tooltip that version's stats.
local function setItem(row, id, ver)
	row.id = id
	row.vlink, row.vname = ver and ver.link or nil, ver and ver.name or nil
	local _, _, quality, icon = itemInfo(id)
	row.icon:SetTexture(icon or QMARK)
	if row.vname then
		local hex = ({ [0] = "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000", "e6cc80" })[tonumber(quality) or 2] or "1eff00"
		row.name:SetText("|cff" .. hex .. row.vname .. "|r")
	else
		row.name:SetText(itemLabel(id))
	end
	local lay = row.layout
	if lay and lay.spark then row.spark:Set(id) end
	-- rows are recycled: the arrow and the range bar are set or hidden on every paint
	if lay and lay.arrow then row.arrow:Set(dcall("Trend", id)) else row.arrow:Set(nil); row.arrow:Hide() end
	if lay and lay.range then row.range:Set(dcall("Range", id)) else row.range:Set(nil); row.range:Hide() end
	if lay and lay.mom then row.mom:Set(dcall("Momentum", id)) else row.mom:Set(nil); row.mom:Hide() end
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local WIN_W, WIN_H = 900, 500
local RAIL_W = 128
local BODY_X, BODY_Y, BODY_W, BODY_H = 154, 76, 736, 414
UI.BODY_W, UI.BODY_H = BODY_W, BODY_H

-- The navigation: a left rail of grouped pages. { page key, label, help reference }.
local NAV = {
	{ group = "MARKET", items = { { "pulse", "Pulse", "ui:pulse" }, { "movers", "Movers", "ui:movers" }, { "invest", "Invest", "invest" } } },
	{ group = "BUY", items = { { "sniper", "Sniper", "sniper" }, { "reset", "Resets", "reset" }, { "enchanting", "Enchanting", "enchanting" }, { "flips", "Vendor flips", "flips" }, { "lists", "Shopping lists", "lists" } } },
	{ group = "SELL", items = { { "sell", "Post", "sell" }, { "bags", "Bags", "postlist" }, { "auctions", "My auctions", "undercut" } } },
	{ group = "CRAFT", items = { { "craft", "Craft profit", "craft" }, { "farm", "Farming", "farm" } } },
	{ group = "ME", items = { { "portfolio", "Portfolio", "portfolio" }, { "books", "Books", "books" }, { "watch", "Watchlist", "ui:watch" } } },
	{ group = nil, items = { { "settings", "Settings", "ui:settings" } } },
}
UI.NAV = NAV
-- Keys saved by earlier versions, and the command words, that open a page: "ledger" is My auctions now.
local ALIAS = { ledger = "auctions", resets = "reset", snipe = "sniper", list = "lists", shopping = "lists",
	undercut = "auctions", undercuts = "auctions", post = "sell", posting = "sell", flip = "flips", vendor = "flips", portfolio = "portfolio",
	farming = "farm", grind = "farm", gather = "farm", bookkeeper = "books", journal = "books", gold = "books",
	invest = "invest", investments = "invest", new = "enchanting" }

local state = { tab = "pulse", detail = nil, watchSel = nil, moversSource = "live", boardView = "movers",
	pulseView = "over", catSel = nil, catMode = "map",
	catFilter = { level = "any", type = "any", quality = "any", demand = "any", signal = "any" } }
UI.state = state
local win, hdr, body, card, rail
local pages = {}
local lastDumpAt
local pendingPaint = false
local errShown = false

-- UI.RegisterPage(key, { build = fn(frame) -> P, paint = fn() }): the window shows the page when its rail entry
-- is chosen; build runs once, on first show, paint on every repaint.
function UI.RegisterPage(key, def)
	if type(key) == "string" and type(def) == "table" and type(def.build) == "function" and type(def.paint) == "function" then
		pages[key] = { build = def.build, paint = def.paint }
	end
end
function UI.PageOf(key) return pages[key] and pages[key].P or nil end

local function canonical(key)
	if type(key) ~= "string" then return nil end
	key = string.lower(key)
	return ALIAS[key] or key
end
local function isPage(key) return key ~= nil and pages[key] ~= nil end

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
	E.below = newEdit(f, vertical and 120 or 110, 22, "e.g. 12g 50s", nil, "ui:watch_below")
	E.above = newEdit(f, vertical and 120 or 110, 22, "e.g. 20g", nil, "ui:watch_above")
	E.save = button(f, "Watch", vertical and 120 or 74, 22, function() E:Save() end, true, "ui:watch_save")
	E.stop = button(f, "Stop", vertical and 120 or 74, 22, function() E:Stop() end, nil, "ui:watch_stop")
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
-- Help text for the window's own controls (same shape as ns.Tools.HELP[tool]: title, text, actions, columns).
-- Read by UI.HelpEntry through "ui:<name>" references.
---------------------------------------------------------------------------

UI.HELP.ui = {
	title = "Decades Market",
	text = "Auction-house prices, trends and trading tools. Everything is read from your own scans and Auctionator; nothing here buys, posts or cancels anything.",
	actions = {
		scan = { title = "Scan the auction house", text = "Reads every listing once while the auction house is open and stores the prices and order books. It buys and posts nothing. One scan is allowed per 15 minutes, and the game can stutter for a few seconds while the rows are read. Most tools need a scan to say anything." },
		refresh = { title = "Refresh the dump", text = "Writes a fresh price dump to the saved variables (the file the desktop pipeline reads) and repaints the window. It does not scan and sends nothing to the server." },
		close = { title = "Close", text = "Closes the window. Esc closes it too. Nothing is lost." },
		search = { title = "Open an item", text = "Paste an item link or type an item ID and press Enter to open that item's card." },
		pulse = { title = "Pulse", text = "The market at a glance: your bag value, the median price over time, what to do now and a heatmap of categories. Read from your own scans and Auctionator." },
		movers = { title = "Movers", text = "The items whose price moved most, from your own recorded scan days (Live) or from the board the desktop tools make (Pipeline). Needs two scan days before it has anything to compare." },
		watch = { title = "Watchlist", text = "Items you watch, with a price to buy below and a price to sell above. A chat alert fires when the price crosses a threshold. Nothing is bought or sold for you." },
		settings = { title = "Settings", text = "Tooltips, alerts, the minimap button and which prices the window shows." },
		pulse_over = { title = "Overview", text = "Your bag value, the market median over time and a short list of what to do now." },
		pulse_cats = { title = "Categories", text = "A heatmap of item categories: how much is listed in each and how its median price moved against earlier days." },
		cats_back = { title = "Back to the categories", text = "Returns to the map of all categories." },
		cats_map = { title = "Map view", text = "Shows this category's items as a heatmap: tile area is the value listed, colour is the price change." },
		cats_list = { title = "List view", text = "Shows this category's items as a sortable-by-price list with price, change, range and a 7-day sparkline. The filters above it apply here too." },
		filt_level = { title = "Level", text = "Keeps items in an item-level band: 1 to 19, 20 to 39, 40 to 59, or 60 and above. Any leaves the level alone. An item the client has not cached yet drops out of a band until its level is known. The same control is on every category; gear is where the bands separate the most." },
		filt_type = { title = "Type", text = "Keeps one item type inside the category: cloth, leather, a weapon type, a herb, and so on, from what the client calls that item. Any shows every type. The choices are the types actually in this category." },
		filt_quality = { title = "Quality", text = "Keeps one rarity: poor, common, uncommon, rare, epic or legendary. Any shows every quality. An item the client has not cached yet drops out of a chosen quality until that is known." },
		filt_demand = { title = "Demand", text = "Keeps items by measured sales. Fast is a fair or good sell-through, some is a little evidence, none is no measured sales. Any leaves demand alone." },
		filt_signal = { title = "Buy and sell", text = "Keeps items that are showing a buy, a sell, either, or neither. A buy is a sniper row, a shopping line at or under its cap, or a watch price the market has fallen to. A sell is a watch price the market has reached, or an auction of yours now above the current price. The mark is printed on the row and the tile." },
		legend = { title = "Reading the heatmap", text = "Tile area is the value listed on the auction house (units times price). Tile colour is the change against earlier days: deep red falling, grey no change or no data, deep green rising. The colour stops getting stronger at the ends of the scale, so one extreme outlier cannot wash out the rest. This is the one place in the window with strong colour fills." },
		live = { title = "Live movers", text = "Movers worked out here from your own recorded scan days: the latest day against the one before it, on market price where known. It needs two scan days. It costs nothing." },
		pipeline = { title = "Pipeline board", text = "The board made by the Python tools on your computer from your dumps (movers, flips, squeezes). It is only as new as the file BoardData.lua in the addon folder; the header line says when it was generated." },
		view_movers = { title = "Pipeline movers", text = "The biggest risers and fallers on the board, ranked on market price with a floor on price and listed quantity." },
		view_flips = { title = "Flips", text = "Items a vendor sells for less than the auction house pays after its 5% cut, as the desktop tools' board saw them. The margin assumes the auction price holds and that you can buy the vendor's stock. The Vendor flips page (under BUY) works the same list out from your latest scan and needs no board." },
		view_squeeze = { title = "Squeeze", text = "Thin, tightly priced markets where a few listings set the price. Squeezed prices can snap back; the board only points at them." },
		sort_size = { title = "Biggest move", text = "Orders gainers and losers by how much the price moved, latest scan day against the one before it." },
		sort_momentum = { title = "Momentum", text = "Orders by momentum: who is gaining force over the last days, not who moved most. Needs 4 recorded scan days." },
		sort_start = { title = "Just starting", text = "Only moves that are building: speeding up after a quiet start. Needs 4 recorded scan days." },
		watch_save = { title = "Save the watch", text = "Saves the buy-below and sell-above prices for this item and starts (or updates) watching it. Alerts only print in chat." },
		watch_stop = { title = "Stop watching", text = "Removes the item from the watchlist and its thresholds." },
		watch_below = { title = "Buy below", text = "Alert when the price falls to this amount or lower, like 12g 50s." },
		watch_above = { title = "Sell above", text = "Alert when the price rises to this amount or higher, like 20g." },
		watch_add = { title = "Add an item", text = "Paste an item link or type an item ID, then press Add or Enter." },
		watch_addbtn = { title = "Add to the watchlist", text = "Starts watching the item typed to the left, with no thresholds yet; set them in the strip after selecting it." },
		watch_open = { title = "Open the item card", text = "Opens this item's card with its price history and order book." },
		watch_remove = { title = "Stop watching", text = "Removes this item from the watchlist." },
		dump = { title = "Run price dump now", text = "Writes the current prices, your bags and your crafting profile to the saved variables for the desktop pipeline. It does not scan. The file is written when you log out or /reload." },
		card_back = { title = "Back", text = "Closes the item card and returns to the page you came from." },
	},
	columns = {},
}

---------------------------------------------------------------------------
-- Header: title, pulse strip, search, refresh
---------------------------------------------------------------------------

local H = {}

local function openFromText(text, well)
	local id, _, why = resolveText(text, well)
	if id then
		hideSuggest(well)
		UI.ShowItem(id)
		return true
	end
	if ns.Print and why then ns.Print(why) end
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
	H.version:SetText("v" .. tostring(ns.VERSION or "2.3.0"))

	local close = button(hdr, "x", 22, 22, function() win:Hide() end, nil, "ui:close")
	close:SetPoint("TOPRIGHT", hdr, "TOPRIGHT", -8, -8)
	H.refresh = button(hdr, "Refresh", 66, 22, function()
		local ok = type(ns.Dump) == "table" and type(ns.Dump.Run) == "function"
		if ok then
			pcall(ns.Dump.Run, true)
			UI.Refresh()
		elseif ns.Print then
			ns.Print("The price dump is not available.")
		end
	end, nil, "ui:refresh")
	H.refresh:SetPoint("RIGHT", close, "LEFT", -6, 0)
	H.scan = button(hdr, "Scan", 56, 22, function()
		if type(ns.Scan) == "table" and type(ns.Scan.Start) == "function" then
			pcall(ns.Scan.Start, false)
			UI.Refresh()
		elseif ns.Print then
			ns.Print("The scanner is not available.")
		end
	end, true, "ui:scan")
	H.scan:SetPoint("RIGHT", H.refresh, "LEFT", -6, 0)
	-- the help is already on the tooltip; the scan's own state is appended under it
	H.scan:HookScript("OnEnter", function()
		if not GameTooltip then return end
		local st = type(ns.Scan) == "table" and ns.Scan.Status and ns.Scan.Status() or nil
		if st then
			if st.phase ~= "idle" then
				GameTooltip:AddLine("Now: scan running, " .. commas(st.read) .. " / " .. commas(st.total) .. " rows", 1, 0.82, 0)
			elseif st.cooldownLeft > 0 then
				GameTooltip:AddLine(format("Now: next scan allowed in %dm %02ds", floor(st.cooldownLeft / 60), floor(st.cooldownLeft % 60)), 1, 0.82, 0)
			else
				GameTooltip:AddLine("Now: ready. Open the auction house, then click.", 1, 0.82, 0)
			end
		end
		GameTooltip:Show()
	end)
	H.search = newEdit(hdr, 210, 22, "Item name, link or ID", function(text, well)
		if trim(text) == "" then return end
		if openFromText(text, well) then well:SetText("") end
	end, "ui:search")
	attachSuggest(H.search, function(id)
		H.search:SetText("")
		UI.ShowItem(id)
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
	H.fresh:SetWidth(190)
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
		H.bText:ClearAllPoints()
		H.bText:SetPoint("LEFT", H.bTrack, "RIGHT", 8, 0)
	else
		H.bUp:Hide()
		H.bDown:Hide()
		-- a brand-new store has nothing to compare: say so instead of looking broken
		local thin = (tonumber(idx.count) or 0) > 0 and (tonumber(idx.history) or 0) == 0
		H.bText:SetText(thin and "needs a 2nd scan day" or "no moves yet")
		-- the words sit ON the empty track so they never run into the scan report at the right
		H.bText:ClearAllPoints()
		H.bText:SetPoint("LEFT", H.bTrack, "LEFT", 4, 0)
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
	local sdb = ns.db and ns.db.scan
	local scanDone = type(sdb) == "table" and tonumber(sdb.lastDone) or nil
	if scanDone and scanDone > 0 and tonumber(sdb.lastItems) then
		-- what the last scan produced, next to what the strip above shows (they differ by the source setting)
		H.fresh:SetText("Scan " .. ago(scanDone) .. ": " .. commas(sdb.lastItems) .. " items")
	elseif t > 0 then
		H.fresh:SetText("Last dump " .. ago(t))
	else
		H.fresh:SetText("No dump yet")
	end
end

---------------------------------------------------------------------------
-- Page: Pulse
---------------------------------------------------------------------------

-- Market heatmap (Pulse > Categories, and a category's items)
--
-- Tile AREA is the weight: the value listed on the auction house (units x price). Tile COLOUR is the
-- change against earlier days on one diverging scale: deep red, a neutral slate, deep green. The scale
-- saturates at a bound (10% for a category, 25% for a single item) so one outlier cannot wash out the
-- rest. This is the one place in the window where saturated colour fills are used; every fill stays
-- dark enough for light text (the contrast is checked in the test rig). Layout is a squarified
-- treemap, deterministic: the same weights give the same rectangles on every repaint.
---------------------------------------------------------------------------

local HEAT = {
	red = { 0.70, 0.13, 0.15 },     -- saturated loss
	slate = { 0.19, 0.23, 0.29 },   -- no change, or no data to colour by
	green = { 0.08, 0.50, 0.26 },   -- saturated gain
	dead = 0.5,                     -- moves under this many percent read as no change
	catBound = 10,                  -- percent at which a category tile is fully saturated
	itemBound = 25,                 -- the same for a single item
	light = { 0.97, 0.98, 1.0 },
	dark = { 0.04, 0.05, 0.07 },
	MAX_ITEM_TILES = 60,
}
UI.HEAT = HEAT

local function lerp3(a, b, t)
	return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
end

-- UI.HeatColor(pct, bound) -> { r, g, b }. nil (no data) and 0 are the neutral slate; at +-bound and
-- beyond the colour no longer changes (saturation); in between it eases from slate to the end colour.
function UI.HeatColor(p, bound)
	bound = tonumber(bound) or HEAT.catBound
	p = tonumber(p)
	if not p or abs_(p) < HEAT.dead then return { HEAT.slate[1], HEAT.slate[2], HEAT.slate[3] } end
	local t = min(1, abs_(p) / bound) ^ 0.85
	return lerp3(HEAT.slate, p > 0 and HEAT.green or HEAT.red, t)
end

local function luminance(c)
	local function lin(v) return v <= 0.03928 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
	return 0.2126 * lin(c[1]) + 0.7152 * lin(c[2]) + 0.0722 * lin(c[3])
end

-- WCAG contrast ratio of two colours (1 to 21).
function UI.Contrast(a, b)
	local la, lb = luminance(a), luminance(b)
	if la < lb then la, lb = lb, la end
	return (la + 0.05) / (lb + 0.05)
end

-- The text colour for a fill: whichever of light and dark reads better.
function UI.HeatTextColor(fill)
	if UI.Contrast(fill, HEAT.light) >= UI.Contrast(fill, HEAT.dark) then return HEAT.light end
	return HEAT.dark
end

-- UI.Treemap(entries, x, y, w, h) -> rectangles { key, weight, x, y, w, h } in layout order.
-- entries = { { key =, weight = }, ... }; entries with a weight of zero or less get no rectangle.
-- Squarified treemap (Bruls, Huizing, van Wijk): weights are laid out largest first, in rows along the
-- shorter side of what is left, adding to a row while that does not worsen its worst aspect ratio.
-- Areas are exactly weight / total * (w * h); ties on weight break on the key, so the result depends
-- on the numbers only, never on table order.
function UI.Treemap(entries, x, y, w, h)
	local nodes, total = {}, 0
	for _, e in ipairs(entries or {}) do
		local wt = tonumber(e.weight) or 0
		if wt > 0 then
			nodes[#nodes + 1] = { key = e.key, weight = wt }
			total = total + wt
		end
	end
	local out = {}
	if #nodes == 0 or w <= 0 or h <= 0 then return out end
	table.sort(nodes, function(a, b)
		if a.weight ~= b.weight then return a.weight > b.weight end
		return tostring(a.key) < tostring(b.key)
	end)
	local scale = (w * h) / total
	for _, n in ipairs(nodes) do n.area = n.weight * scale end
	local function worst(sum, mx, mn, side)
		local s2, sum2 = side * side, sum * sum
		return max(s2 * mx / sum2, sum2 / (s2 * mn))
	end
	local cx, cy, cw, ch = x, y, w, h
	local i = 1
	while i <= #nodes do
		local side = min(cw, ch)
		local sum, mx, mn = nodes[i].area, nodes[i].area, nodes[i].area
		local cur = worst(sum, mx, mn, side)
		local j = i + 1
		while j <= #nodes do
			local a = nodes[j].area
			local nsum, nmx, nmn = sum + a, max(mx, a), min(mn, a)
			local nw = worst(nsum, nmx, nmn, side)
			if nw > cur then break end
			sum, mx, mn, cur = nsum, nmx, nmn, nw
			j = j + 1
		end
		if j > #nodes then
			-- the last row takes exactly what is left (no float dust at the far edge)
			sum = cw * ch
		end
		if cw >= ch then
			local rw = sum / ch                       -- a column down the left edge
			local yy = cy
			for k = i, j - 1 do
				local hh = (k == j - 1) and (cy + ch - yy) or nodes[k].area / rw
				out[#out + 1] = { key = nodes[k].key, weight = nodes[k].weight, x = cx, y = yy, w = rw, h = hh }
				yy = yy + hh
			end
			cx, cw = cx + rw, cw - rw
		else
			local rh = sum / cw                       -- a row along the top edge
			local xx = cx
			for k = i, j - 1 do
				local ww = (k == j - 1) and (cx + cw - xx) or nodes[k].area / rh
				out[#out + 1] = { key = nodes[k].key, weight = nodes[k].weight, x = xx, y = cy, w = ww, h = rh }
				xx = xx + ww
			end
			cy, ch = cy + rh, ch - rh
		end
		i = j
	end
	return out
end

-- Whole-pixel cell of a rectangle: shared edges round the same way, so neighbours never overlap or gap.
local function cellOf(r)
	local x0, y0 = floor(r.x + 0.5), floor(r.y + 0.5)
	local x1, y1 = floor(r.x + r.w + 0.5), floor(r.y + r.h + 0.5)
	return x0, y0, x1 - x0, y1 - y0
end

local function plainPct(n)
	n = tonumber(n)
	if not n then return "-" end
	if n >= 999.5 then return format("x%.0f", 1 + n / 100) end
	return format("%+.1f%%", n)
end

local HEAT_GAP = 1   -- pixels left free around every tile (the dark panel shows through)

-- One heat tile. Created once and recycled: Fill sets every part on each paint.
-- spec = { key =, rect =, name =, pct = (nil = no data), bound =, trend =, mom =, spark =, foot =, tip = { lines } }
local function newHeatTile(parent, onClick)
	local t = CreateFrame("Button", nil, parent, "BackdropTemplate")
	t:SetBackdrop(BACKDROP)
	t:RegisterForClicks("LeftButtonUp")
	t.anchor = parent
	t.name = fs(t, 10, K.text, "LEFT")
	t.pctText = fs(t, 19, K.text, "LEFT")
	t.word = fs(t, 10, K.text, "LEFT")
	t.foot = fs(t, 9, K.text, "LEFT")
	t.arrow = newArrow(t)
	t.spark = newSpark(t)
	t.momTrack = t:CreateTexture(nil, "ARTWORK")
	t.momFill = t:CreateTexture(nil, "OVERLAY")
	t.momTick = t:CreateTexture(nil, "OVERLAY")
	function t.Restore(self)
		local f = self.fillColor or HEAT.slate
		self:SetBackdropColor(f[1], f[2], f[3], 1)
		self:SetBackdropBorderColor(f[1] * 0.72, f[2] * 0.72, f[3] * 0.72, 1)
	end
	t:SetScript("OnEnter", function(self)
		local f = self.fillColor or HEAT.slate
		self:SetBackdropBorderColor(K.gold[1], K.gold[2], K.gold[3], 1)
		self:SetBackdropColor(min(1, f[1] * 1.18 + 0.03), min(1, f[2] * 1.18 + 0.03), min(1, f[3] * 1.18 + 0.03), 1)
		if GameTooltip and self.tip then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			for i, line in ipairs(self.tip) do
				if i == 1 then GameTooltip:AddLine(line, 1, 0.82, 0) else GameTooltip:AddLine(line, 0.85, 0.87, 0.92, true) end
			end
			GameTooltip:Show()
		end
	end)
	t:SetScript("OnLeave", function(self)
		self:Restore()
		if GameTooltip and self.tip then GameTooltip:Hide() end
	end)
	t:SetScript("OnClick", function(self) if self.key ~= nil and onClick then onClick(self) end end)

	local function hideAll(self)
		self.name:SetText(""); self.pctText:SetText(""); self.word:SetText(""); self.foot:SetText("")
		self.name:Hide(); self.pctText:Hide(); self.word:Hide(); self.foot:Hide()
		self.arrow:Hide(); self.spark:Hide()
		self.momTrack:Hide(); self.momFill:Hide(); self.momTick:Hide()
	end

	function t.Fill(self, spec)
		local x0, y0, cw, ch = cellOf(spec.rect)
		self.cell = { x = x0, y = y0, w = cw, h = ch }
		self.key, self.tip, self.spec = spec.key, spec.tip, spec
		self:ClearAllPoints()
		self:SetPoint("TOPLEFT", self.anchor, "TOPLEFT", x0 + HEAT_GAP, -(y0 + HEAT_GAP))
		local w, h = max(1, cw - 2 * HEAT_GAP), max(1, ch - 2 * HEAT_GAP)
		self:SetSize(w, h)
		local fill = UI.HeatColor(spec.pct, spec.bound)
		self.fillColor = fill
		self:Restore()
		local tc = UI.HeatTextColor(fill)
		self.textColor = tc
		hideAll(self)
		-- what fits: everything, name + change, the name alone, or colour only (detail is on hover)
		local class = (w >= 118 and h >= 74 and "large") or (w >= 76 and h >= 42 and "medium")
			or (w >= 40 and h >= 18 and "small") or "tiny"
		self.class = class
		if class == "tiny" then self:Show() return end
		local function put(fsr, size, x, yy, width, alpha, text)
			fsr:ClearAllPoints()
			fsr:SetPoint("TOPLEFT", self, "TOPLEFT", x, -yy)
			fsr:SetWidth(width)
			applyFont(fsr, size)
			fsr:SetTextColor(tc[1], tc[2], tc[3], alpha)
			fsr:SetText(text)
			fsr:Show()
		end
		put(self.name, class == "small" and 9 or 10, 6, 5, w - 12, 0.95, string.upper(spec.name or ""))
		if class ~= "small" then
			put(self.pctText, class == "large" and 19 or 13, 6, class == "large" and 19 or 18, w - 12, 1, plainPct(spec.pct))
		end
		if class == "large" then
			local tr = spec.trend
			self.arrow.mono = tc
			self.arrow:Set(tr)
			self.arrow:ClearAllPoints()
			self.arrow:SetPoint("TOPRIGHT", self, "TOPRIGHT", -8, -8)
			self.arrow:Show()
			put(self.word, 10, 6, 46, w - 12, 0.85, tr and tr.dir ~= "none" and tr.word or "No change data")
			-- momentum hint: a centre-zero bar (right = upward force gaining) and its word
			local mo = spec.mom
			local trackW = w - 12 - ((spec.spark and h >= 92) and 50 or 0)
			self.momTrack:ClearAllPoints()
			self.momTrack:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", 6, 22)
			self.momTrack:SetSize(trackW, 3)
			self.momTrack:SetColorTexture(tc[1], tc[2], tc[3], 0.22)
			self.momTrack:Show()
			self.momTick:ClearAllPoints()
			self.momTick:SetPoint("BOTTOM", self.momTrack, "BOTTOM", 0, 0)
			self.momTick:SetSize(1, 5)
			self.momTick:SetColorTexture(tc[1], tc[2], tc[3], 0.6)
			self.momTick:Show()
			if type(mo) == "table" and mo.state ~= "none" and type(mo.score) == "number" then
				local half = floor(trackW / 2)
				local len = max(1, floor(abs_(mo.score) / 100 * half + 0.5))
				self.momFill:ClearAllPoints()
				if mo.score >= 0 then
					self.momFill:SetPoint("LEFT", self.momTrack, "CENTER", 0, 0)
				else
					self.momFill:SetPoint("RIGHT", self.momTrack, "CENTER", 0, 0)
				end
				self.momFill:SetSize(len, 3)
				self.momFill:SetColorTexture(tc[1], tc[2], tc[3], 0.95)
				self.momFill:Show()
			end
			put(self.foot, 9, 6, h - 17, w - 12, 0.8, spec.foot or "")
			if spec.spark and h >= 92 then
				self.spark:ClearAllPoints()
				self.spark:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", -8, 21)
				self.spark:SetValues(spec.spark)
				self.spark:Show()
			end
		end
		self:Show()
	end

	function t.Clear(self)
		self.key, self.tip, self.spec, self.cell, self.class = nil, nil, nil, nil, nil
		hideAll(self)
		self:Hide()
	end
	return t
end

-- The legend under the map: a swatch ramp over the scale, or in its place the sentence that says why
-- there is no scale yet. Labels name the two bounds; grey in the middle is "no change / no data".
local LEGEND_SWATCHES = 13

local function newHeatLegend(parent)
	local L = CreateFrame("Frame", nil, parent)
	L:SetSize(736, 24)
	L.title = fs(L, 9, K.muted, "LEFT")
	L.title:SetPoint("TOPLEFT", L, "TOPLEFT", 0, -2)
	L.title:SetText("CHANGE VS EARLIER DAYS")
	L.sw = {}
	for i = 1, LEGEND_SWATCHES do
		local tex = L:CreateTexture(nil, "ARTWORK")
		tex:SetSize(18, 10)
		tex:SetPoint("TOPLEFT", L, "TOPLEFT", 150 + (i - 1) * 19, -2)
		L.sw[i] = tex
	end
	L.lo = fs(L, 9, K.muted, "CENTER")
	L.lo:SetPoint("TOPLEFT", L, "TOPLEFT", 130, -13)
	L.lo:SetWidth(58)
	L.mid = fs(L, 9, K.muted, "CENTER")
	L.mid:SetPoint("TOPLEFT", L, "TOPLEFT", 150 + 6 * 19 - 20, -13)
	L.mid:SetWidth(58)
	L.hi = fs(L, 9, K.muted, "CENTER")
	L.hi:SetPoint("TOPLEFT", L, "TOPLEFT", 150 + 12 * 19 - 20, -13)
	L.hi:SetWidth(58)
	L.note = fs(L, 9, K.dim, "RIGHT")
	L.note:SetPoint("TOPRIGHT", L, "TOPRIGHT", 0, -2)
	L.note:SetWidth(330)
	L.msg = fs(L, 10, K.gold, "LEFT")
	L.msg:SetPoint("TOPLEFT", L, "TOPLEFT", 0, -2)
	L.msg:SetWidth(736)
	L.msg:SetWordWrap(true)
	L.msg:SetMaxLines(2)
	L.msg:SetJustifyV("TOP")
	UI.AttachHelp(L, "ui:legend", "ANCHOR_TOP")
	-- bound: percent at the ends of the scale; thinText: set when there is nothing to colour by
	function L.Set(self, bound, thinText, noteText)
		if thinText then
			self.title:Hide(); self.lo:Hide(); self.mid:Hide(); self.hi:Hide(); self.note:Hide()
			for i = 1, LEGEND_SWATCHES do self.sw[i]:Hide() end
			self.msg:SetText(thinText)
			self.msg:Show()
			self.thin = true
			return
		end
		self.thin = false
		self.msg:SetText("")
		self.msg:Hide()
		self.title:Show(); self.lo:Show(); self.mid:Show(); self.hi:Show(); self.note:Show()
		for i = 1, LEGEND_SWATCHES do
			local p = -bound + (i - 1) * (2 * bound) / (LEGEND_SWATCHES - 1)
			local c = UI.HeatColor(p, bound)
			self.sw[i]:SetColorTexture(c[1], c[2], c[3], 1)
			self.sw[i]:Show()
		end
		self.lo:SetText(format("-%d%% or worse", bound))
		self.mid:SetText("0")
		self.hi:SetText(format("+%d%% or better", bound))
		self.note:SetText(noteText or "")
	end
	return L
end
UI.NewHeatLegend = newHeatLegend


local HEAT_W, HEAT_H, HEAT_TOP = 736, 322, 30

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
	P.vOver = button(page, "Overview", 84, 22, function() state.pulseView = "over" UI.Refresh(true) end, nil, "ui:pulse_over")
	P.vOver:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
	P.vCats = button(page, "Categories", 94, 22, function() state.pulseView = "cats" state.catSel = nil UI.Refresh(true) end, nil, "ui:pulse_cats")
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

	-- Category view: a heatmap of the categories, or one category's items after a click.
	local cats = CreateFrame("Frame", nil, page)
	cats:SetAllPoints(page)
	cats:Hide()
	P.cats = cats
	P.heat = CreateFrame("Frame", nil, cats)
	P.heat:SetSize(HEAT_W, HEAT_H)
	P.heat:SetPoint("TOPLEFT", cats, "TOPLEFT", 0, -HEAT_TOP)
	P.catTiles = {}
	local nTiles = (type(ns.Data) == "table" and type(ns.Data.CATEGORIES) == "table") and #ns.Data.CATEGORIES or 12
	for i = 1, nTiles do
		P.catTiles[i] = newHeatTile(P.heat, function(tile)
			state.catSel = tile.key
			state.catMode = "map"
			UI.Refresh(true)
		end)
		P.catTiles[i]:Hide()
	end
	P.legend = newHeatLegend(cats)
	P.legend:SetPoint("TOPLEFT", cats, "TOPLEFT", 0, -(HEAT_TOP + HEAT_H + 6))
	P.catEmpty = fs(cats, 12, K.muted, "CENTER")
	P.catEmpty:SetPoint("CENTER", cats, "CENTER", 0, -10)
	P.catEmpty:SetWidth(460)
	P.catEmpty:SetWordWrap(true)
	P.catEmpty:SetMaxLines(4)

	local drill = CreateFrame("Frame", nil, cats)
	drill:SetAllPoints(cats)
	drill:Hide()
	P.drill = drill
	P.drillBack = button(drill, "< Categories", 100, 22, function() state.catSel = nil UI.Refresh(true) end, nil, "ui:cats_back")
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
	-- Map / List: the same items as a heatmap (default) or as the sortable list
	P.drillListBtn = button(drill, "List", 52, 22, function() state.catMode = "list" UI.Refresh(true) end, nil, "ui:cats_list")
	P.drillListBtn:SetPoint("TOPRIGHT", drill, "TOPRIGHT", -2, -28)
	P.drillMapBtn = button(drill, "Map", 52, 22, function() state.catMode = "map" UI.Refresh(true) end, nil, "ui:cats_map")
	P.drillMapBtn:SetPoint("RIGHT", P.drillListBtn, "LEFT", -6, 0)
	-- One filter row for every category. Gear is the awkward case (level, armor type, quality);
	-- the same buttons narrow herbs, ore and the rest.
	local function cycleFilter(key, options)
		local cur = state.catFilter[key] or "any"
		local i = 1
		for n, o in ipairs(options) do if o[1] == cur then i = n break end end
		state.catFilter[key] = options[(i % #options) + 1][1]
		UI.Refresh(true)
	end
	local LEVEL_OPTS = { { "any", "Level: any" }, { "1", "Level: 1-19" }, { "20", "Level: 20-39" }, { "40", "Level: 40-59" }, { "60", "Level: 60+" } }
	local QUAL_OPTS = { { "any", "Quality: any" }, { "0", "Quality: poor" }, { "1", "Quality: common" }, { "2", "Quality: uncommon" }, { "3", "Quality: rare" }, { "4", "Quality: epic" }, { "5", "Quality: legendary" } }
	local DEMAND_OPTS = { { "any", "Demand: any" }, { "fast", "Demand: fast" }, { "some", "Demand: some" }, { "none", "Demand: none" } }
	local SIGNAL_OPTS = { { "any", "Signals: any" }, { "buy", "Signals: buy" }, { "sell", "Signals: sell" }, { "either", "Signals: either" }, { "quiet", "Signals: none" } }
	P.fLevel = button(drill, "Level: any", 108, 20, function() cycleFilter("level", LEVEL_OPTS) end, nil, "ui:filt_level")
	P.fLevel:SetPoint("TOPLEFT", drill, "TOPLEFT", 0, -54)
	P.fType = button(drill, "Type: any", 130, 20, function()
		local opts = { { "any", "Type: any" } }
		local seen, items = {}, dcall("CategoryItems", state.catSel, 10000) or {}
		for _, it in ipairs(items) do
			local face = dcall("ItemFace", it.id, false)
			if type(face) == "table" and face.typeKey and not seen[face.typeKey] then
				seen[face.typeKey] = true
				opts[#opts + 1] = { face.typeKey, "Type: " .. (dcall("TypeLabel", face) or "Type") }
			end
		end
		table.sort(opts, function(a, b) if a[1] == "any" then return true end if b[1] == "any" then return false end return a[2] < b[2] end)
		cycleFilter("type", opts)
	end, nil, "ui:filt_type")
	P.fType:SetPoint("LEFT", P.fLevel, "RIGHT", 6, 0)
	P.fQuality = button(drill, "Quality: any", 130, 20, function() cycleFilter("quality", QUAL_OPTS) end, nil, "ui:filt_quality")
	P.fQuality:SetPoint("LEFT", P.fType, "RIGHT", 6, 0)
	P.fDemand = button(drill, "Demand: any", 118, 20, function() cycleFilter("demand", DEMAND_OPTS) end, nil, "ui:filt_demand")
	P.fDemand:SetPoint("LEFT", P.fQuality, "RIGHT", 6, 0)
	P.fSignal = button(drill, "Signals: any", 118, 20, function() cycleFilter("signal", SIGNAL_OPTS) end, nil, "ui:filt_signal")
	P.fSignal:SetPoint("LEFT", P.fDemand, "RIGHT", 6, 0)
	P.itemHeat = CreateFrame("Frame", nil, drill)
	P.itemHeat:SetSize(HEAT_W, HEAT_H - 54)
	P.itemHeat:SetPoint("TOPLEFT", drill, "TOPLEFT", 0, -(HEAT_TOP + 54))
	P.itemTiles = {}
	for i = 1, HEAT.MAX_ITEM_TILES + 1 do
		P.itemTiles[i] = newHeatTile(P.itemHeat, function(tile)
			if tile.spec and tile.spec.rest then
				state.catMode = "list"
				UI.Refresh(true)
			elseif tile.key then
				UI.ShowItem(tile.key)
			end
		end)
		P.itemTiles[i]:Hide()
	end
	P.itemLegend = newHeatLegend(drill)
	P.itemLegend:SetPoint("TOPLEFT", drill, "TOPLEFT", 0, -(HEAT_TOP + HEAT_H + 6))
	P.drillList = newList(drill, 736, 270, 22, {
		fill = function(row, it)
			setItem(row, it.id)
			local tag = (it.buy and "BUY" or "") .. ((it.buy and it.sell) and "  " or "") .. (it.sell and "SELL" or "")
			if tag ~= "" then row.name:SetText((row.name:GetText() or "") .. "  " .. paint(it.buy and K.green or K.gold, tag)) end
			row.c[1]:SetText(money(it.price))
			row.c[2]:SetText(pct(it.pct))
		end,
	})
	P.drillList.frame:SetPoint("TOPLEFT", drill, "TOPLEFT", 0, -104)
	P.drillEmpty = fs(drill, 11, K.muted, "CENTER")
	P.drillEmpty:SetPoint("CENTER", drill, "CENTER", 0, 10)
	P.drillEmpty:SetWidth(460)
	P.drillEmpty:SetWordWrap(true)
	P.drillEmpty:SetMaxLines(4)
	P.drillEmpty:Hide()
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

-- The sentence under a map with nothing to colour by (a brand-new store: every item has one recorded day).
local THIN_TEXT = "No change to colour by yet: your prices come from a single recorded day. Colour arrives with the second day of scans; until then the tiles show only how much is listed (tile area)."

local function fmtValue(c)
	c = tonumber(c) or 0
	if c >= 10000 then return commas(floor(c / 10000)) .. "g" end
	return plainMoney(c) ~= "" and plainMoney(c) or "0c"
end

local function catTip(cat)
	local lines = { cat.label or cat.key }
	local tr = cat.trend
	if cat.pct then
		lines[#lines + 1] = format("Median item %s against its earlier days (%s)", plainPct(cat.pct), tr and tr.word or "")
	else
		lines[#lines + 1] = "No change to show: this category has too few items with history, or only one recorded day."
	end
	local mo = cat.mom
	if type(mo) == "table" and mo.state ~= "none" and type(mo.score) == "number" then
		lines[#lines + 1] = "Momentum: " .. (dcall("MomentumText", mo) or mo.word)
	else
		lines[#lines + 1] = "Momentum: not enough history yet (it needs 4 recorded scan-days in a row)."
	end
	lines[#lines + 1] = format("%s item%s, %s listed on the auction house", commas(cat.count or 0), cat.count == 1 and "" or "s", fmtValue(cat.rawValue or cat.value))
	if cat.share then lines[#lines + 1] = format("%d%% of the value listed. Click to see its items.", floor(cat.share * 100 + 0.5)) end
	return lines
end

-- Lay the categories out and fill the pooled tiles. Returns true when there is a colour scale to show.
local function paintCatMap(P, list)
	local entries = {}
	local anyPct = false
	for _, c in ipairs(list) do
		entries[#entries + 1] = { key = c.key, weight = c.weight or 1 }
		if c.pct then anyPct = true end
	end
	local rects = UI.Treemap(entries, 0, 0, HEAT_W, HEAT_H)
	local byKey = {}
	for _, c in ipairs(list) do byKey[c.key] = c end
	for i = 1, #P.catTiles do
		local r, tile = rects[i], P.catTiles[i]
		local cat = r and byKey[r.key]
		if cat then
			local mo = cat.mom
			local momWord = ""
			if type(mo) == "table" and mo.state ~= "none" and mo.word then
				momWord = mo.word
				if (mo.state == "building" or mo.state == "steady") and (mo.dir == "up" or mo.dir == "down") then momWord = momWord .. " " .. mo.dir end
				momWord = momWord .. "  -  "
			end
			local foot = format("%s%s item%s", momWord, commas(cat.count or 0), cat.count == 1 and "" or "s")
			tile:Fill({ key = cat.key, rect = r, name = cat.label or cat.key, pct = cat.pct, bound = HEAT.catBound,
				trend = cat.trend, mom = cat.mom, spark = cat.spark, foot = foot, tip = catTip(cat) })
		else
			tile:Clear()
		end
	end
	return anyPct
end

local function heatItemTip(it)
	local lines = { (itemInfo(it.id)) or ("item " .. tostring(it.id)) }
	lines[#lines + 1] = it.pct and format("%s against its earlier days", plainPct(it.pct)) or "No change to show: one recorded day so far."
	lines[#lines + 1] = format("%s each, %s listed: %s", plainMoney(it.price) ~= "" and plainMoney(it.price) or "0c", commas(it.qty or 0), fmtValue(it.value))
	if it.capped then lines[#lines + 1] = "Drawn smaller than its listed value: an extreme price would otherwise take over the map." end
	if it.buy or it.sell then
		local tag = (it.buy and "BUY" or "") .. ((it.buy and it.sell) and " and " or "") .. (it.sell and "SELL" or "")
		lines[#lines + 1] = tag .. " is showing."
	end
	lines[#lines + 1] = "Click for the item card."
	return lines
end

local function signalFoot(it)
	if it.buy and it.sell then return "BUY  SELL" end
	if it.buy then return "BUY" end
	if it.sell then return "SELL" end
	return ""
end

local function filterLabel(options, key)
	local cur = state.catFilter[key] or "any"
	if cur == "any" and key == "type" then return "Type: any" end
	if type(options) == "table" then
		for _, o in ipairs(options) do if o[1] == cur then return o[2] end end
	end
	if key == "type" and cur ~= "any" then
		local items = dcall("CategoryItems", state.catSel, 10000) or {}
		for _, it in ipairs(items) do
			local face = dcall("ItemFace", it.id, false)
			if type(face) == "table" and face.typeKey == cur then return "Type: " .. (dcall("TypeLabel", face) or cur) end
		end
		return "Type: " .. cur
	end
	return cur
end

local function paintItemMap(P, sel, selCat)
	local filt, sig = state.catFilter, dcall("SignalSets")
	local heat = dcall("CategoryHeat", sel, HEAT.MAX_ITEM_TILES, filt, sig)
	if type(heat) ~= "table" then heat = { items = {} } end
	local entries, byKey, anyPct = {}, {}, false
	for _, it in ipairs(heat.items) do
		entries[#entries + 1] = { key = it.id, weight = it.weight }
		byKey[it.id] = it
		if it.pct then anyPct = true end
	end
	if heat.rest then
		entries[#entries + 1] = { key = "rest", weight = heat.rest.weight }
		if heat.rest.pct then anyPct = true end
	end
	local rects = UI.Treemap(entries, 0, 0, HEAT_W, HEAT_H - 54)
	for i = 1, #P.itemTiles do
		local r, tile = rects[i], P.itemTiles[i]
		if r and r.key == "rest" then
			tile:Fill({ key = "rest", rest = true, rect = r, name = format("+%s more", commas(heat.rest.count)), pct = heat.rest.pct,
				bound = HEAT.itemBound, foot = "",
				tip = { format("%s smaller items", commas(heat.rest.count)),
					format("Together %s listed; colour is their median move.", fmtValue(heat.rest.value)), "Click for the full list." } })
		elseif r and byKey[r.key] then
			local it = byKey[r.key]
			tile:Fill({ key = it.id, rect = r, name = (itemInfo(it.id)) or ("item " .. tostring(it.id)), pct = it.pct,
				bound = HEAT.itemBound, foot = signalFoot(it), tip = heatItemTip(it) })
		else
			tile:Clear()
		end
	end
	return anyPct
end

local function paintCategories(P)
	local res = dcall("Categories")
	local sel = state.catSel
	if type(res) ~= "table" then
		P.viewNote:SetText("")
		for i = 1, #P.catTiles do P.catTiles[i]:Clear() end
		P.drill:Hide()
		P.legend:Hide()
		P.catEmpty:SetText("Category trends are not available.")
		return
	end
	local list = res.list or {}
	if res.done then
		P.viewNote:SetText("Area = value listed on the AH. Colour = the category's median move vs earlier days.")
	else
		P.viewNote:SetText(paint(K.gold, format("Sorting %s priced items into categories: %d%%", commas(res.total or 0), floor((res.progress or 0) * 100))))
		UI.Refresh() -- the next slice of items is classified on the following paint
	end
	local selCat
	for _, c in ipairs(list) do if c.key == sel then selCat = c end end
	if sel and not selCat and res.done then state.catSel = nil sel = nil end
	if sel and selCat then
		-- one category's items: a heatmap of them, or the list
		for i = 1, #P.catTiles do P.catTiles[i]:Clear() end
		P.heat:Hide()
		P.legend:Hide()
		P.catEmpty:SetText("")
		P.drill:Show()
		P.drillTitle:SetText(selCat.label or selCat.key)
		P.drillArrow.mono = nil
		P.drillArrow:Set(selCat.trend)
		P.drillWord:SetText(selCat.trend and selCat.trend.word or "")
		P.drillPct:SetText(selCat.pct and pct(selCat.pct) or "")
		local asList = state.catMode == "list"
		P.drillMapBtn:SetActive(not asList)
		P.drillListBtn:SetActive(asList)
		local filt, sig = state.catFilter, dcall("SignalSets")
		local LEVEL_LABEL = { any = "Level: any", ["1"] = "Level: 1-19", ["20"] = "Level: 20-39", ["40"] = "Level: 40-59", ["60"] = "Level: 60+" }
		local QUAL_LABEL = { any = "Quality: any", ["0"] = "Quality: poor", ["1"] = "Quality: common", ["2"] = "Quality: uncommon", ["3"] = "Quality: rare", ["4"] = "Quality: epic", ["5"] = "Quality: legendary" }
		local DEMAND_LABEL = { any = "Demand: any", fast = "Demand: fast", some = "Demand: some", none = "Demand: none" }
		local SIGNAL_LABEL = { any = "Signals: any", buy = "Signals: buy", sell = "Signals: sell", either = "Signals: either", quiet = "Signals: none" }
		P.fLevel.label:SetText(LEVEL_LABEL[filt.level] or "Level: any")
		P.fType.label:SetText(filterLabel(nil, "type"))
		P.fQuality.label:SetText(QUAL_LABEL[filt.quality] or "Quality: any")
		P.fDemand.label:SetText(DEMAND_LABEL[filt.demand] or "Demand: any")
		P.fSignal.label:SetText(SIGNAL_LABEL[filt.signal] or "Signals: any")
		local shown = dcall("CategoryItems", sel, 10000, filt, sig) or {}
		local allN = tonumber(selCat.count) or #shown
		P.viewNote:SetText(format("%s of %s items. Filters apply in the list and the map, on every category.", commas(#shown), commas(allN)))
		local none = #shown == 0
		if asList then
			if P.drillEmpty then P.drillEmpty:Hide() end
			P.itemHeat:Hide()
			P.itemLegend:Hide()
			for i = 1, #P.itemTiles do P.itemTiles[i]:Clear() end
			P.drillList.frame:Show()
			if none then
				P.drillList:SetEmpty("Nothing matches", "Click a filter to widen it. Any on each one shows the whole category.")
				P.drillList:SetItems({})
			else
				P.drillList:SetEmpty("", "")
				P.drillList:SetItems(shown)
			end
		else
			P.drillList.frame:Hide()
			P.itemHeat:Show()
			P.itemLegend:Show()
			local anyPct = paintItemMap(P, sel, selCat)
			P.itemLegend:Set(HEAT.itemBound, (not anyPct) and THIN_TEXT or nil, "Area = value listed. Click a tile for the item.")
			if none then
				P.itemLegend:Hide()
				if P.drillEmpty then
					P.drillEmpty:SetText("Nothing matches these filters. Level, type, quality, demand and buy or sell marks apply to every category. Gear is only where level and type separate the most.")
					P.drillEmpty:Show()
				end
			elseif P.drillEmpty then
				P.drillEmpty:Hide()
			end
		end
		return
	end
	P.drill:Hide()
	P.heat:Show()
	if #list == 0 then
		for i = 1, #P.catTiles do P.catTiles[i]:Clear() end
		P.legend:Hide()
		if res.done then
			P.catEmpty:SetText("No priced items yet. Open the auction house and press Scan, and the categories fill in.")
		else
			P.catEmpty:SetText("")
		end
		return
	end
	P.catEmpty:SetText("")
	P.legend:Show()
	local anyPct = paintCatMap(P, list)
	P.legend:Set(HEAT.catBound, (not anyPct) and THIN_TEXT or nil, "Area = value listed on the auction house")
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
		t4.sub:SetText((tonumber(idx and idx.count) or 0) > 0 and "starts with the 2nd scan day" or "needs two scan days")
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
	btn1 = { right = 30, text = ">", help = "ui:watch_open" },
	btn2 = { right = 4, text = "x", help = "ui:watch_remove" },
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
	local function addId(id)
		hideSuggest(P.add)
		wcall("Add", id)
		P.add:SetText("")
		state.watchSel = id
	end
	local function doAdd(text)
		local id, _, why = resolveText(text, P.add)
		if not id then
			if ns.Print and why then ns.Print(why) end
			return
		end
		addId(id)
	end
	P.add = newEdit(P.strip, 190, 22, "Item name, link or ID", function(text) doAdd(text) end, "ui:watch_add")
	attachSuggest(P.add, function(id) addId(id) end, true)
	P.add:SetPoint("TOPLEFT", P.strip, "TOPLEFT", 470, -42)
	P.addBtn = button(P.strip, "Add", 58, 22, function() doAdd(P.add:GetText()) end, true, "ui:watch_addbtn")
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
		{ right = 150, w = 66, head = "PRICE" },
		{ right = 86, w = 46, head = "CHG" },
	},
	arrow = { right = 136 },
	mom = { right = 50, head = "MOM" },
	spark = { right = 4, head = "7D" },
}
local MOVER_PIPE_LAYOUT = {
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
	P.bLive = button(page, "Live", 70, 22, function() state.moversSource = "live" UI.Refresh(true) end, nil, "ui:live")
	P.bLive:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
	P.bPipe = button(page, "Pipeline", 80, 22, function() state.moversSource = "board" UI.Refresh(true) end, nil, "ui:pipeline")
	P.bPipe:SetPoint("LEFT", P.bLive, "RIGHT", 6, 0)
	P.views = {}
	local prev
	local defs = { { "movers", "Movers" }, { "flips", "Flips" }, { "squeeze", "Squeeze" } }
	for i, d in ipairs(defs) do
		local key = d[1]
		local b = button(page, d[2], 70, 22, function() state.boardView = key UI.Refresh(true) end, nil, "ui:view_" .. key)
		if i == 1 then b:SetPoint("LEFT", P.bPipe, "RIGHT", 20, 0) else b:SetPoint("LEFT", prev, "RIGHT", 6, 0) end
		P.views[key] = b
		prev = b
	end
	-- live view only: how the lists are ordered. "Just starting" keeps the Building movers.
	P.sorts = {}
	local sdefs = { { "size", "Biggest move", 96 }, { "momentum", "Momentum", 80 }, { "start", "Just starting", 94 } }
	local sprev
	for i, d in ipairs(sdefs) do
		local key = d[1]
		local b = button(page, d[2], d[3], 22, function() state.moversSort = key UI.Refresh(true) end, nil, "ui:sort_" .. key)
		if i == 1 then b:SetPoint("LEFT", P.bPipe, "RIGHT", 20, 0) else b:SetPoint("LEFT", sprev, "RIGHT", 6, 0) end
		P.sorts[key] = b
		sprev = b
	end
	P.info = fs(page, 10, K.muted, "RIGHT")
	P.info:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -1)
	P.info:SetWidth(252)
	P.info:SetWordWrap(true)
	P.info:SetMaxLines(2)
	P.info:SetJustifyV("TOP")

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

local function setLists(P, key, lay, leftFill, rightLay)
	if P.layoutKey ~= key then
		P.layoutKey = key
		P.left:SetLayout(lay)
		P.right:SetLayout(rightLay or MOVER_LAYOUT)
	end
	P.left.opts.fill = leftFill
end

local function paintMovers()
	local P = pages.movers.P
	local board = dcall("Board")
	local noBoard = type(board) ~= "table"
	if noBoard then
		-- never hide the control silently: it stays, switched off, and says why and what makes a board
		state.moversSource = "live"
		P.bPipe:SetDisabled(true, { "Pipeline view is off: there is no analysis board",
			"The board is made by the Python pipeline: run_watcher.bat (tools/wowd.py) writes BoardData.lua into the DecadesMarket addon folder. Copy that file into the installed addon and /reload.",
			"The Live view works without it." })
	else
		P.bPipe:SetDisabled(false)
	end
	P.bPipe:Show()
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

	for key, b in pairs(P.sorts) do
		if src == "live" then
			b:Show()
			b:SetActive((state.moversSort or "size") == key)
		else
			b:Hide()
		end
	end

	local function twoUp(upItems, downItems, upTitle, downTitle, lay)
		P.left:Resize(362)
		setLists(P, "movers" .. (lay == MOVER_PIPE_LAYOUT and "-pipe" or ""), lay or MOVER_LAYOUT, moverFill, lay or MOVER_LAYOUT)
		P.right.frame:Show()
		P.tR:Show()
		P.tL:SetText(upTitle)
		P.tL:SetTextColor(K.green[1], K.green[2], K.green[3], 1)
		P.tR:SetText(downTitle)
		P.left:SetItems(upItems)
		P.right:SetItems(downItems)
	end

	if src == "live" then
		local mode = state.moversSort or "size"
		P.info:SetText(noBoard and paint(K.muted, "Pipeline: no board yet. tools/wowd.py makes one (BoardData.lua); hover the button.")
			or (mode == "size" and "Latest recorded day against the one before it, on market price where known."
			or (mode == "momentum" and "Ordered by momentum: who is gaining force, not who moved most."
			or "Only moves that are building: speeding up after a quiet start.")))
		local m
		if mode == "size" then m = dcall("LocalMovers", 60) else m = dcall("MomentumMovers", 60, mode) end
		local up = m and m.up or {}
		local down = m and m.down or {}
		twoUp(up, down, "GAINERS", "LOSERS")
		local sentence = dcall("MoversEmptyText") or "Movers compare the latest scan day with the previous one. Scan on two different days and they appear."
		local none1, none2 = "No gainers yet", "No losers yet"
		if mode == "start" then
			sentence = "Nothing is starting to move right now: a mover needs at least 4 recorded scan-days and a speeding-up recent move."
			none1, none2 = "No gainers starting", "No losers starting"
		end
		P.left:SetEmpty(none1, sentence)
		P.right:SetEmpty(none2, sentence)
		return
	end

	local when = tonumber(board.generatedAt)
	local bs = dcall("BoardState") or {}
	P.info:SetText("Pipeline board" .. (when and (" generated " .. date("%b %d %H:%M", when)) or "")
		.. (bs.source == "bundled" and " (carried by this addon)" or "")
		.. ((bs.ageHours and bs.ageHours > 48) and paint(K.gold, " - over 2 days old") or ""))
	local view = state.boardView
	if view == "movers" then
		local function conv(src2)
			local out = {}
			for _, r in ipairs(src2 or {}) do
				out[#out + 1] = { id = r.i, pct = dcall("BoardPct", board, r), price = dcall("Price", r.i) }
			end
			return out
		end
		local mv = type(board.movers) == "table" and board.movers or {}
		twoUp(conv(mv.up), conv(mv.down), "PIPELINE GAINERS", "PIPELINE LOSERS", MOVER_PIPE_LAYOUT)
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
-- Page: Settings
---------------------------------------------------------------------------

local SETTING_DEFS = {
	{ "tooltip", "Item tooltips", "Add Decades Market price lines to item tooltips." },
	{ "tooltipTrend", "Trend in tooltips", "Show the 14-day trend and change next to the price." },
	{ "tooltipSignal", "Pipeline signals in tooltips", "Show movers, flips and squeezes from the analysis board." },
	{ "tooltipStack", "Stack totals in tooltips", "Show what the whole stack is worth." },
	{ "alerts", "Watchlist alerts", "Print a chat alert when a watched item crosses a threshold." },
	{ "alertSound", "Alert sound", "Play a sound with a watchlist alert." },
	{ "autoDumpAH", "Dump after the auction house", "Refresh the price dump for the Decades pipeline at logout or /reload after you have used the auction house." },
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

-- key, label, width, what it does. "auto" is the default.
local SOURCE_CHOICES = {
	{ "auto", "My scans + Auctionator", 168, "Your scans first, wherever you have scanned an item. Auctionator fills in the items you have not scanned, and its older days become history for the items you have." },
	{ "own", "My scans only", 112, "Only items your own scanner has priced, and only your prices. Auctionator's earlier days are still used as history (marked imported) until your own scans have built enough." },
	{ "auctionator", "Auctionator only", 124, "Ignore your own scans completely; show what Auctionator has recorded." },
}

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
	rule:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -254)
	rule:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -254)
	P.srcHead = fs(page, 10, K.gold, "LEFT")
	P.srcHead:SetPoint("TOPLEFT", page, "TOPLEFT", 12, -264)
	P.srcHead:SetText("PRICE SOURCE")
	-- three plain choices instead of a cycling button: what each one means is on its face
	P.src = {}
	local x = 12
	for _, d in ipairs(SOURCE_CHOICES) do
		local key = d[1]
		UI.HELP.ui.actions["src_" .. key] = { title = d[2], text = d[4] }
		local b = button(page, d[2], d[3], 24, function()
			local s = settings()
			if not s then return end
			s.priceSource = key
			if ns.Fire then ns.Fire("SETTINGS_CHANGED", "priceSource") end
			UI.Refresh(true)
		end, nil, "ui:src_" .. key)
		b:SetPoint("TOPLEFT", page, "TOPLEFT", x, -280)
		P.src[key] = b
		x = x + d[3] + 6
	end
	P.dump = button(page, "Run price dump now", 150, 24, function()
		if type(ns.Dump) == "table" and type(ns.Dump.Run) == "function" then
			pcall(ns.Dump.Run, true)
			UI.Refresh()
		end
	end, true, "ui:dump")
	P.dump:SetPoint("TOPRIGHT", page, "TOPRIGHT", -2, -280)
	-- beside the control: what each source holds right now, and what the window is showing
	P.lines = {}
	local ys = { -314, -330, -350, -366 }
	local cols = { K.text, K.text, K.gold, K.muted }
	for i = 1, 4 do
		local f = fs(page, 10, cols[i], "LEFT")
		f:SetPoint("TOPLEFT", page, "TOPLEFT", 12, ys[i])
		f:SetWidth(712)
		f:SetWordWrap(i == 4)
		if i == 4 then f:SetMaxLines(2) f:SetJustifyV("TOP") end
		P.lines[i] = f
	end
	return P
end

local function paintSettings()
	local P = pages.settings.P
	for key, c in pairs(P.checks) do c:Sync(settingValue(key)) end
	local src = dcall("SourceSetting") or "auto"
	for key, b in pairs(P.src) do b:SetActive(key == src) end
	local t = dcall("SourceText")
	if type(t) ~= "table" then t = {} end
	P.lines[1]:SetText(t.own or "")
	P.lines[2]:SetText(t.auctionator or "")
	P.lines[3]:SetText(t.showing or "")
	P.lines[4]:SetText(t.history or "")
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
local CARD_VIEW_H = BODY_H - CARD_HEAD_H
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
local Y_MOM, H_MOM = 84, 78
local Y_RANGE, H_RANGE = 170, 88
local Y_CHART, H_CHART = 266, 180
local Y_BOOK, H_BOOK = 454, 258
-- The trading sections (UITools.lua, UI.CardExt): posting advice, reset candidate, recipes, shopping list, sellers.
local Y_EXT, H_EXT = 720, 552  -- 2.7.0: + the VERSIONS section (160)
local Y_SIGNALS, H_SIGNALS = Y_EXT + H_EXT + 8, 100
local Y_POSTS, H_POSTS = Y_SIGNALS + 108, 100
local CONTENT_H = Y_POSTS + H_POSTS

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

	C.back = button(card, "< Back", 66, 22, function() state.detail = nil UI.Refresh(true) end, nil, "ui:card_back")
	C.back:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 0)
	C.buy = button(card, "Buy", 60, 22, function()
		local id = C.id or state.detail
		if id and UI.ShowBuy then UI.ShowBuy({ title = itemLabel(id), source = "card", lines = { { id = id, qty = 1 } } }) end
	end, true, "buy:open")
	C.buy:SetPoint("LEFT", C.back, "RIGHT", 6, 0)
	-- 2.8.0: a Polestar guide to where the item drops or grows (ToolsFarm.lua); a refusal is printed in chat
	C.farm = button(card, "Farm", 60, 22, function()
		local id = C.id or state.detail
		local T = ns.Tools
		if not (id and type(T) == "table" and T.Farm) then return end
		local ok, r = pcall(T.Farm, id)
		if ok and type(r) == "table" and not r.ok and r.reason then ns.Print(r.reason) end
	end, nil, "farm:farm")
	C.farm:SetPoint("LEFT", C.buy, "RIGHT", 6, 0)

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

	-- 1b. Momentum: is the move gaining or losing force.
	C.momPanel = panel(content, 0, Y_MOM, CARD_W, H_MOM, "MOMENTUM")
	C.momBar = newMomentum(C.momPanel, 260, false)
	C.momBar:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 12, -28)
	C.momLo = fs(C.momPanel, 9, K.dim, "LEFT")
	C.momLo:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 12, -52)
	C.momLo:SetWidth(120)
	C.momLo:SetText("losing / falling force")
	C.momHi = fs(C.momPanel, 9, K.dim, "RIGHT")
	C.momHi:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 152, -52)
	C.momHi:SetWidth(120)
	C.momHi:SetText("gaining force")
	C.momWord = fs(C.momPanel, 15, K.text, "LEFT")
	C.momWord:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 290, -24)
	C.momWord:SetWidth(110)
	C.momScore = fs(C.momPanel, 11, K.muted, "LEFT")
	C.momScore:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 290, -44)
	C.momScore:SetWidth(110)
	C.momText = fs(C.momPanel, 11, K.text, "LEFT")
	C.momText:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 410, -24)
	C.momText:SetWidth(CARD_W - 410 - 12)
	C.momText:SetWordWrap(true)
	C.momText:SetMaxLines(3)
	C.momText:SetJustifyV("TOP")
	C.momEv = fs(C.momPanel, 9, K.dim, "LEFT")
	C.momEv:SetPoint("TOPLEFT", C.momPanel, "TOPLEFT", 12, -64)
	C.momEv:SetWidth(CARD_W - 24)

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

	-- 7. The trading sections, built by UITools.lua when it is loaded.
	if type(UI.CardExt) == "table" and type(UI.CardExt.build) == "function" then
		local ok, err = pcall(UI.CardExt.build, C, content, { y = Y_EXT, w = CARD_W, h = H_EXT })
		if not ok and ns.Fail then ns.Fail("card sections", err) end
	end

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

-- trendWhy plus, when part of the series is Auctionator's earlier prices, which part.
local function trendWhyFull(tr)
	local why = trendWhy(tr)
	local imp = type(tr) == "table" and tonumber(tr.imported) or 0
	if imp > 0 and tr.dir ~= "none" then
		why = why .. format(" %d of the %d days are Auctionator's earlier prices, imported (your own scans start later).", imp, tr.n or imp)
	end
	return why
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
	local fc = type(ns.Tools) == "table" and ns.Tools.FarmCheck and ns.Tools.FarmCheck() or nil
	C.farm:SetWhy(not (fc and fc.ok), fc and fc.reasonKey or "nopolestar")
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
	C.why:SetText(paint(tr and tr.dir == "up" and K.green or (tr and tr.dir == "down" and K.red or K.muted), tr and tr.word or "No trend") .. "  " .. trendWhyFull(tr))

	-- Momentum: meter, state word, one sentence, and what it rests on.
	local mo = dcall("Momentum", id)
	C.momBar:Set(mo)
	if type(mo) == "table" and mo.state ~= "none" and type(mo.score) == "number" then
		local col = mo.score > 0 and K.green or (mo.score < 0 and K.red or K.muted)
		C.momWord:SetText(mo.word)
		C.momWord:SetTextColor(col[1], col[2], col[3], 1)
		C.momScore:SetText(format("%+d of 100", mo.score))
		local ev = mo.evidence or {}
		C.momEv:SetText(format("%d recorded scan-days%s; %s", ev.n or mo.n or 0,
			mo.basis == "market" and ", measured on market price" or ", measured on the lowest price",
			ev.hasQty and "listed quantity included" or "no quantity data, supply not counted"))
	else
		C.momWord:SetText(paint(K.muted, "No reading"))
		C.momWord:SetTextColor(K.muted[1], K.muted[2], K.muted[3], 1)
		C.momScore:SetText("")
		C.momEv:SetText("")
	end
	C.momText:SetText(dcall("MomentumText", mo) or "No momentum yet: not enough history.")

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

	if type(UI.CardExt) == "table" and type(UI.CardExt.paint) == "function" then
		guarded("card sections", UI.CardExt.paint, C, id, newId)
	end
end

---------------------------------------------------------------------------
-- Window assembly
---------------------------------------------------------------------------

-- Badges on the rail: things that want attention. Each returns a count (0 = no badge) and a sentence.
local BADGES = {}
function BADGES.auctions()
	local r = modcall("Tools", "Undercuts")
	local n = type(r) == "table" and r.ok and type(r.rows) == "table" and #r.rows or 0
	return n, n == 1 and "1 of your auctions is undercut." or (n .. " of your auctions are undercut.")
end
function BADGES.lists()
	local r = modcall("Tools", "ShoppingAll")
	local n, lists = 0, 0
	if type(r) == "table" and r.ok then
		n = tonumber(r.buyLines) or 0
		for _, l in ipairs(r.lists or {}) do if l.ok and (l.buyLines or 0) > 0 then lists = lists + 1 end end
	end
	return n, n .. " shopping line" .. (n == 1 and "" or "s") .. " buyable now at or under your caps, in " .. lists .. " list" .. (lists == 1 and "" or "s") .. "."
end
function BADGES.watch()
	local hits = 0
	for _, w in ipairs(watchEntries()) do if w.hit then hits = hits + 1 end end
	return hits, hits == 1 and "1 watched item has crossed its threshold." or (hits .. " watched items have crossed their thresholds.")
end

-- UI.Badges() -> { auctions = n, lists = n, watch = n } (what the rail shows)
function UI.Badges()
	local out = {}
	for key, fn in pairs(BADGES) do
		local ok, n = pcall(fn)
		out[key] = ok and tonumber(n) or 0
	end
	return out
end

local function paintTabs()
	if not rail then return end
	for key, b in pairs(rail.items) do
		local present = isPage(key)
		if present then b:Show() else b:Hide() end
		local active = (key == state.tab) and not state.detail
		local col = active and K.gold or K.muted
		b.label:SetTextColor(col[1], col[2], col[3], 1)
		if active then b.bar:Show() else b.bar:Hide() end
		b.active = active
		if active then sc(b.fill, K.panel2, 1) else sc(b.fill, K.panel2, 0) end
		local fn = BADGES[key]
		local n, why = 0, nil
		if fn and present then
			local ok, a, c = pcall(fn)
			if ok then n, why = tonumber(a) or 0, c end
		end
		b.badgeCount, b.badgeText = n, why
		if n > 0 then
			b.badge:SetText(n > 99 and "99+" or tostring(n))
			b.badgeBg:Show()
			b.badge:Show()
		else
			b.badge:SetText("")
			b.badgeBg:Hide()
			b.badge:Hide()
		end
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
	key = canonical(key)
	if not isPage(key) then key = "pulse" end
	state.tab = key
	state.detail = nil
	local ws = windowSettings()
	if ws then ws.tab = key end
end

local function buildRail()
	rail = CreateFrame("Frame", nil, win)
	rail:SetSize(RAIL_W, BODY_H)
	rail:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -BODY_Y)
	local rule = rail:CreateTexture(nil, "ARTWORK")
	rule:SetColorTexture(1, 1, 1, 0.07)
	rule:SetWidth(1)
	rule:SetPoint("TOPRIGHT", rail, "TOPRIGHT", 0, 0)
	rule:SetPoint("BOTTOMRIGHT", rail, "BOTTOMRIGHT", 0, 0)
	rail.items, rail.heads = {}, {}
	local y = 4
	-- 21px apart while the rail fits, then 20, then 19 (Invest made 16 entries).
	local need, nItems = 4, 0
	for _, g in ipairs(NAV) do
		need = need + (g.group and 15 or 6) + 4
		nItems = nItems + #g.items
	end
	local stepY = 21
	if need + nItems * stepY > BODY_H then stepY = 20 end
	if need + nItems * stepY > BODY_H then stepY = 19 end
	if need + nItems * stepY > BODY_H then stepY = 18 end
	if need + nItems * stepY > BODY_H then stepY = 17 end
	for _, g in ipairs(NAV) do
		if g.group then
			local h = fs(rail, 9, K.dim, "LEFT")
			h:SetPoint("TOPLEFT", rail, "TOPLEFT", 10, -(y + 2))
			h:SetText(g.group)
			rail.heads[#rail.heads + 1] = h
			y = y + 15
		else
			y = y + 6
		end
		for _, it in ipairs(g.items) do
			local key, label, ref = it[1], it[2], it[3]
			local b = CreateFrame("Button", nil, rail)
			local bh = stepY >= 20 and 20 or stepY
			b:SetSize(RAIL_W - 4, bh)
			b:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, -y)
			b.navKey, b.helpRef = key, ref
			b.fill = b:CreateTexture(nil, "BACKGROUND")
			b.fill:SetAllPoints()
			sc(b.fill, K.panel2, 0)
			b.bar = b:CreateTexture(nil, "OVERLAY")
			sc(b.bar, K.gold)
			b.bar:SetWidth(2)
			b.bar:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
			b.bar:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0)
			b.bar:Hide()
			b.label = fs(b, bh >= 20 and 12 or 11, K.muted, "LEFT")
			b.label:SetPoint("LEFT", b, "LEFT", 12, 0)
			b.label:SetText(label)
			b.badgeBg = b:CreateTexture(nil, "ARTWORK")
			b.badgeBg:SetSize(22, 14)
			b.badgeBg:SetPoint("RIGHT", b, "RIGHT", -6, 0)
			sc(b.badgeBg, K.gold, 0.22)
			b.badgeBg:Hide()
			b.badge = fs(b, 10, K.gold, "CENTER")
			b.badge:SetPoint("CENTER", b.badgeBg, "CENTER", 0, 0)
			b.badge:SetWidth(22)
			b.badge:Hide()
			b:RegisterForClicks("LeftButtonUp")
			b:SetScript("OnEnter", function(self)
				if not self.active then self.label:SetTextColor(K.text[1], K.text[2], K.text[3], 1) end
				local lines = UI.HelpLines(self.helpRef) or { label }
				if self.badgeCount and self.badgeCount > 0 and self.badgeText then table.insert(lines, 2, self.badgeText) end
				showTip(self, lines, "ANCHOR_RIGHT")
			end)
			b:SetScript("OnLeave", function(self)
				paintTabs()
				if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
			end)
			b:SetScript("OnClick", function()
				setTab(key)
				paintAll()
			end)
			rail.items[key] = b
			y = y + stepY
		end
		y = y + 4
	end
	rail.used = y
	-- the hint takes what room the entries leave: three lines, two, or none
	local hint = fs(rail, 9, K.dim, "LEFT")
	hint:SetPoint("BOTTOMLEFT", rail, "BOTTOMLEFT", 10, 6)
	hint:SetWidth(RAIL_W - 22)
	hint:SetWordWrap(true)
	hint:SetMaxLines(4)
	hint:SetJustifyV("BOTTOM")
	local room = BODY_H - y - 6
	if room >= 40 then
		hint:SetText("click a row: details\nshift-click: link\nright-click: watch")
	elseif room >= 26 then
		hint:SetText("shift-click: link\nright-click: watch")
	else
		hint:SetText("")
		hint:Hide()
	end
	rail.hint = hint
end

local function ensureWindow()
	if win then return win end
	local ws = windowSettings()

	win = CreateFrame("Frame", "DecadesMarketWindow", UIParent, "BackdropTemplate")
	win:SetSize(WIN_W, WIN_H)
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

	body = CreateFrame("Frame", nil, win)
	body:SetSize(BODY_W, BODY_H)
	body:SetPoint("TOPLEFT", win, "TOPLEFT", BODY_X, -BODY_Y)

	pages.pulse = { build = buildPulse, paint = paintPulse }
	pages.watch = { build = buildWatch, paint = paintWatch }
	pages.movers = { build = buildMovers, paint = paintMovers }
	pages.settings = { build = buildSettings, paint = paintSettings }
	buildRail()
	buildCard()

	-- the saved page (an older version's "ledger" is My auctions now)
	local want = ws and canonical(ws.tab)
	if isPage(want) then state.tab = want end

	win:SetScript("OnShow", function() paintAll() end)
	return win
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function UI.Show(tab)
	ensureWindow()
	local key = canonical(tab)
	if key and isPage(key) then setTab(key) end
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
UI.Kit = {
	K = K, WHITE = WHITE, BACKDROP = BACKDROP, hex = hex, paint = paint, sc = sc, modcall = modcall, money = money,
	plainMoney = plainMoney, pct = pct, commas = commas, ago = ago, trim = trim, itemInfo = itemInfo, itemLabel = itemLabel,
	settings = settings, windowSettings = windowSettings, applyFont = applyFont, fs = fs, box = box, button = button,
	newEdit = newEdit, newCheck = newCheck, panel = panel, newChip = newChip, newSpark = newSpark, newArrow = newArrow,
	newRange = newRange, newChart = newChart, newList = newList, setItem = setItem, rowClick = rowClick,
	toggleWatch = toggleWatch, linkItem = linkItem, showTip = showTip, state = state, guarded = guarded,
	watchEntries = watchEntries, openFromText = openFromText, SB = SB, itemTip = itemTip, hideTip = hideTip,
	attachSuggest = attachSuggest, resolveText = resolveText, hideSuggest = hideSuggest,
}
UI.NewArrow = newArrow
UI.NewMomentum = newMomentum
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
	ns.On("GUILD_BOOK_CHANGED", function() UI.Refresh() end)
	ns.On("TOOLS_CHANGED", function() UI.Refresh() end)
end

if ns.RegisterEvent then
	ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function() UI.Refresh() end)
end

if ns.RegisterSlash then
	ns.RegisterSlash("show", function() UI.Show() end, "open the market window")
	ns.RegisterSlash("bags", function() UI.Show("bags") end, "open the window on your bags")
	ns.RegisterSlash("open", function(rest)
		local key = canonical(trim(rest or ""))
		if key and isPage(key) then
			UI.Show(key)
		else
			local names = {}
			for _, g in ipairs(NAV) do for _, it in ipairs(g.items) do names[#names + 1] = it[1] end end
			if ns.Print then ns.Print("Usage: /dm open <page>   pages: " .. table.concat(names, ", ")) end
		end
	end, "open <page> - open the window on a page (pulse, movers, sniper, reset, enchanting, lists, bags, auctions, craft, farm, portfolio, watch, settings)")
	ns.RegisterSlash("item", function(rest)
		local id = modcall("Util", "ItemID", rest or "")
		if id then
			UI.ShowItem(id)
		elseif ns.Print then
			ns.Print("Usage: /dm item <item link or id>")
		end
	end, "open an item's detail card: /dm item <link|id>")
end
