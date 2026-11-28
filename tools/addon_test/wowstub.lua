-- wowstub.lua -- a strict stand-in for the slice of the WoW client API the
-- addon uses. Loaded by harness.lua into a fresh Lua state per scenario.
--
-- Strictness rules (so the harness fails where the game would):
--   * Widgets are tables whose methods come from per-type whitelists. Calling a
--     method that is not on the whitelist hits a nil and raises, like the client.
--   * Unknown globals are nil. The 5.3-only stdlib bits WoW does not ship
--     (io, os, debug, package, require, utf8) are removed from _G after setup.
--   * SetScript/HookScript validate the handler name for the widget type,
--     SetPoint validates the anchor, SetSize/SetWidth demand numbers,
--     FontString:SetText raises when no font was ever set, SetBackdrop* exist
--     only on frames created with BackdropTemplate.
local H = ...  -- harness table (clock, reporting hooks, fixtures)

local G = _G
local real = { os = os, io = io, debug = debug }

-- ---------------------------------------------------------------- clock + timers
local clock = { t = H.start_time, seq = 0 }
local timers = {}
H.clock = clock

local function now() return clock.t end

function G.time(tbl)
  if tbl ~= nil then return real.os.time(tbl) end
  return math.floor(clock.t)
end
function G.date(fmt, t) return real.os.date(fmt, t or math.floor(clock.t)) end
function G.GetTime() return clock.t - H.start_time + 1000 end
function G.GetServerTime() return math.floor(clock.t) end
H.cpu_ms = 0 -- modelled CPU cost of API calls (see ahmock.lua), added to the mocked clock
H.ev_reg = {}
function G.debugprofilestop() return (clock.t - H.start_time) * 1000 + H.cpu_ms end

local function addTimer(delay, fn, interval, iterations)
  clock.seq = clock.seq + 1
  local tm = { at = clock.t + delay, fn = fn, interval = interval, left = iterations, seq = clock.seq }
  timers[#timers + 1] = tm
  return tm
end

G.C_Timer = {
  After = function(delay, fn)
    if type(delay) ~= "number" then error("C_Timer.After: delay must be a number", 2) end
    if type(fn) ~= "function" then error("C_Timer.After: callback must be a function", 2) end
    addTimer(delay, fn)
  end,
  NewTicker = function(delay, fn, iterations)
    if type(delay) ~= "number" then error("C_Timer.NewTicker: delay must be a number", 2) end
    if type(fn) ~= "function" then error("C_Timer.NewTicker: callback must be a function", 2) end
    local tm = addTimer(delay, fn, math.max(delay, 0.001), iterations)
    local obj = {}
    function obj:Cancel() tm.cancelled = true end
    function obj:IsCancelled() return tm.cancelled == true end
    tm.obj = obj
    return obj
  end,
  NewTimer = function(delay, fn)
    local tm = addTimer(delay, fn)
    local obj = {}
    function obj:Cancel() tm.cancelled = true end
    function obj:IsCancelled() return tm.cancelled == true end
    return obj
  end,
}

-- advance mocked time, running due timers in order. Errors are recorded, not thrown.
function H.advance(seconds)
  local target = clock.t + seconds
  while true do
    local best, bi
    for i = 1, #timers do
      local tm = timers[i]
      if not tm.cancelled and tm.at <= target and (not best or tm.at < best.at
          or (tm.at == best.at and tm.seq < best.seq)) then
        best, bi = tm, i
      end
    end
    if not best then break end
    clock.t = math.max(clock.t, best.at)
    if best.interval then
      clock.seq = clock.seq + 1
      best.seq = clock.seq
      best.at = best.at + best.interval
      if best.left then
        best.left = best.left - 1
        if best.left <= 0 then best.cancelled = true end
      end
    else
      table.remove(timers, bi)
    end
    local ok, err = xpcall(best.fn, real.debug.traceback, best.obj)
    if not ok then H.lua_error("timer callback", err) end
    -- compact cancelled timers occasionally
    if #timers > 64 then
      local keep = {}
      for i = 1, #timers do if not timers[i].cancelled then keep[#keep + 1] = timers[i] end end
      timers = keep
    end
  end
  clock.t = target
end

function H.pending_timers()
  local n = 0
  for i = 1, #timers do if not timers[i].cancelled then n = n + 1 end end
  return n
end

-- ---------------------------------------------------------------- Lua 5.1 / WoW shorthand globals
G.unpack = table.unpack
G.format, G.strfind, G.strsub, G.strlen, G.strlower, G.strupper = string.format, string.find, string.sub, string.len, string.lower, string.upper
G.strmatch, G.gsub, G.strrep, G.strbyte, G.strchar, G.gmatch = string.match, string.gsub, string.rep, string.byte, string.char, string.gmatch
G.strrev = string.reverse
G.floor, G.ceil, G.abs, G.max, G.min, G.random, G.sqrt, G.sin, G.cos, G.pow = math.floor, math.ceil, math.abs, math.max, math.min, math.random, math.sqrt, math.sin, math.cos, nil
G.tinsert, G.tremove, G.sort, G.concat = table.insert, table.remove, table.sort, table.concat
G.tconcat = nil
G.mod = function(a, b) return a % b end
function G.wipe(t) for k in pairs(t) do t[k] = nil end return t end
function G.strtrim(s, chars)
  chars = chars or "%s"
  return (string.gsub(string.gsub(s, "^[" .. chars .. "]+", ""), "[" .. chars .. "]+$", ""))
end
function G.strsplit(delim, s, pieces)
  local out, pos = {}, 1
  while true do
    if pieces and #out == pieces - 1 then out[#out + 1] = string.sub(s, pos) break end
    local a, b = string.find(s, delim, pos, true)
    if not a then out[#out + 1] = string.sub(s, pos) break end
    out[#out + 1] = string.sub(s, pos, a - 1)
    pos = b + 1
  end
  return table.unpack(out)
end
function G.strjoin(delim, ...) return table.concat({ ... }, delim) end
function G.tContains(t, v) for _, x in ipairs(t) do if x == v then return true end end return false end
function G.CopyTable(t)
  local r = {}
  for k, v in pairs(t) do r[k] = type(v) == "table" and G.CopyTable(v) or v end
  return r
end
function G.Mixin(obj, ...)
  for i = 1, select("#", ...) do
    for k, v in pairs((select(i, ...))) do obj[k] = v end
  end
  return obj
end
function G.CreateFromMixin(m, ...) local o = G.Mixin({}, m) if o.OnLoad then o:OnLoad(...) end return o end
function G.hooksecurefunc(a, b, c)
  local tbl, name, fn
  if type(a) == "string" then tbl, name, fn = _G, a, b else tbl, name, fn = a, b, c end
  local orig = tbl[name]
  if type(orig) ~= "function" then error("hooksecurefunc: " .. tostring(name) .. " is not a function", 2) end
  tbl[name] = function(...)
    local r = { orig(...) }
    fn(...)
    return table.unpack(r)
  end
end
-- debugstack: the call stack text AHWatch reads the calling addon from. The tests set it with G.SetTestStack;
-- by default every call comes from this addon.
local testStack = "Interface/AddOns/DecadesMarket/ToolsBuy.lua:1: in function <Interface/AddOns/DecadesMarket/ToolsBuy.lua:1>"
function G.debugstack() return testStack end
function G.SetTestStack(text) testStack = text or "Interface/AddOns/DecadesMarket/ToolsBuy.lua:1: in function" end
function G.CreateColor(r, g, b, a)
  return { r = r, g = g, b = b, a = a or 1, GetRGB = function(self) return self.r, self.g, self.b end,
           GetRGBA = function(self) return self.r, self.g, self.b, self.a end }
end
G.RED_FONT_COLOR = G.CreateColor(1, 0.1, 0.1)
G.GREEN_FONT_COLOR = G.CreateColor(0.1, 1, 0.1)
G.NORMAL_FONT_COLOR = G.CreateColor(1, 0.82, 0)
G.HIGHLIGHT_FONT_COLOR = G.CreateColor(1, 1, 1)
G.GRAY_FONT_COLOR = G.CreateColor(0.5, 0.5, 0.5)
G.STANDARD_TEXT_FONT = "Fonts\\FRIZQT__.TTF"
G.SOUNDKIT = { IG_MAINMENU_OPEN = 850, IG_MAINMENU_CLOSE = 851, AUCTION_WINDOW_OPEN = 5274,
               UI_AUTO_QUEST_COMPLETE = 1, MAP_PING = 3175, IG_CHARACTER_INFO_TAB = 841 }
G.Enum = { SpellBookSpellBank = { Spell = 0, Pet = 1 }, TooltipDataType = { Item = 0, Spell = 1, Unit = 2 },
           ItemQuality = { Poor = 0, Common = 1, Uncommon = 2, Rare = 3, Epic = 4, Legendary = 5 },
           AuctionHouseNotification = { BidPlaced = 0, AuctionRemoved = 1, AuctionWon = 2, AuctionOutbid = 3, AuctionSold = 4, AuctionExpired = 5 } }
-- the client's error / system strings the buy engine compares against (enUS)
G.ERR_ITEM_NOT_FOUND = "Item not found."
G.ERR_AUCTION_BID_PLACED = "Bid accepted."
G.ERR_AUCTION_DATABASE_ERROR = "Internal auction error."
G.ERR_NOT_ENOUGH_MONEY = "You don't have enough money."
G.ITEM_QUALITY_COLORS = nil -- left absent on purpose: Core carries its own table

H.sounds = {}
function G.PlaySound(id) H.sounds[#H.sounds + 1] = id end
function G.PlaySoundFile(f) H.sounds[#H.sounds + 1] = f end
function G.IsShiftKeyDown() return H.keys and H.keys.shift or false end
function G.IsControlKeyDown() return H.keys and H.keys.ctrl or false end
function G.IsAltKeyDown() return H.keys and H.keys.alt or false end
function G.GetCursorPosition() return 960, 540 end
function G.InCombatLockdown() return false end
function G.GetCursorInfo() return nil end
G.UISpecialFrames = {}
function G.issecure() return false end
function G.geterrorhandler() return function(e) H.lua_error("errorhandler", e) end end

-- ---------------------------------------------------------------- chat
H.chat = {}
local function stripColor(s)
  return (string.gsub(string.gsub(s, "|c%x%x%x%x%x%x%x%x", ""), "|r", ""))
end
H.stripColor = stripColor
G.DEFAULT_CHAT_FRAME = {
  AddMessage = function(self, msg)
    if self ~= G.DEFAULT_CHAT_FRAME then error("AddMessage: call with ':'", 2) end
    H.chat[#H.chat + 1] = stripColor(tostring(msg))
  end,
}
G.ChatFrame1 = G.DEFAULT_CHAT_FRAME
G.SlashCmdList = {}

-- ---------------------------------------------------------------- widgets
local POINTS = { TOPLEFT = 1, TOP = 1, TOPRIGHT = 1, LEFT = 1, CENTER = 1, RIGHT = 1,
                 BOTTOMLEFT = 1, BOTTOM = 1, BOTTOMRIGHT = 1 }
local LAYERS = { BACKGROUND = 1, BORDER = 1, ARTWORK = 1, OVERLAY = 1, HIGHLIGHT = 1 }
local STRATA = { WORLD = 1, BACKGROUND = 1, LOW = 1, MEDIUM = 1, HIGH = 1, DIALOG = 1,
                 FULLSCREEN = 1, FULLSCREEN_DIALOG = 1, TOOLTIP = 1 }

local function num(v, what)
  if type(v) ~= "number" then error(what .. ": number expected, got " .. type(v), 3) end
  return v
end

local named = {}      -- name -> widget
H.widgets = {}        -- every widget created, in order
H.namedFrames = {}    -- names registered into _G by CreateFrame

local Region, Frame, FontStringC, TextureC, Button, CheckButton, EditBox, ScrollFrame, Slider, StatusBar, GameTooltipC, Cooldown
local function class(parent)
  local c = {}
  if parent then for k, v in pairs(parent) do c[k] = v end end
  return c
end
local function stubs(c, names)
  for _, n in ipairs(names) do c[n] = c[n] or function() end end
end
-- generic stored property: Set<X>(v...) / Get<X>()
local function prop(c, setter, getter, default)
  c[setter] = function(self, ...)
    local n = select("#", ...)
    if n <= 1 then self.__[setter] = (...) else self.__[setter] = { ... } end
  end
  if getter then
    c[getter] = function(self)
      local v = self.__[setter]
      if v == nil then v = default end
      if type(v) == "table" and not v.__widget then return table.unpack(v) end
      return v
    end
  end
end

-- ---- Region (shared by frames, fontstrings, textures)
Region = {}
function Region:SetPoint(point, a, b, c, d)
  if not POINTS[point] then error("SetPoint: unknown anchor point '" .. tostring(point) .. "'", 2) end
  local rel, relPoint, x, y = nil, nil, 0, 0
  if type(a) == "number" then x, y = a, b or 0
  else
    rel, relPoint = a, b
    if type(rel) == "string" then
      rel = named[rel] or error("SetPoint: unknown relative frame '" .. rel .. "'", 2)
    end
    if rel ~= nil and not (type(rel) == "table" and rel.__widget) then
      error("SetPoint: relativeTo must be a frame/region, got " .. type(rel), 2)
    end
    if relPoint ~= nil and not POINTS[relPoint] then
      if type(relPoint) == "number" then x, y = relPoint, c or 0; relPoint = nil
      else error("SetPoint: unknown relative point '" .. tostring(relPoint) .. "'", 2) end
    else
      if c ~= nil then x = num(c, "SetPoint x") end
      if d ~= nil then y = num(d, "SetPoint y") end
    end
  end
  local pts = self.__.points
  pts[#pts + 1] = { point, rel, relPoint or point, x, y }
end
function Region:ClearAllPoints() self.__.points = {} end
function Region:GetNumPoints() return #self.__.points end
function Region:GetPoint(i)
  local p = self.__.points[i or 1]
  if not p then return nil end
  return p[1], p[2] or self:GetParent(), p[3], p[4], p[5]
end
function Region:SetAllPoints(rel)
  self.__.points = { { "TOPLEFT", rel, "TOPLEFT", 0, 0 }, { "BOTTOMRIGHT", rel, "BOTTOMRIGHT", 0, 0 } }
end
function Region:SetSize(w, h) self.__.w, self.__.h = num(w, "SetSize width"), num(h, "SetSize height") end
function Region:SetWidth(w) self.__.w = num(w, "SetWidth") end
function Region:SetHeight(h) self.__.h = num(h, "SetHeight") end
function Region:GetWidth() return self.__.w or 0 end
function Region:GetHeight() return self.__.h or 0 end
function Region:GetSize() return self.__.w or 0, self.__.h or 0 end
function Region:Show() self.__.shown = true end
function Region:Hide() self.__.shown = false end
function Region:SetShown(v) self.__.shown = v and true or false end
function Region:IsShown() return self.__.shown end
function Region:IsVisible()
  if not self.__.shown then return false end
  local p = self.__.parent
  if p then return p:IsVisible() end
  return true
end
function Region:SetAlpha(a) self.__.alpha = num(a, "SetAlpha") end
function Region:GetAlpha() return self.__.alpha or 1 end
function Region:GetParent() return self.__.parent end
function Region:SetParent(p) self.__.parent = p end
function Region:GetName() return self.__.name end
function Region:GetObjectType() return self.__.type end
function Region:IsObjectType(t) return self.__.type == t end
function Region:GetCenter() return (self.__.w or 0) / 2 + 100, (self.__.h or 0) / 2 + 100 end
function Region:GetLeft() return 100 end
function Region:GetRight() return 100 + (self.__.w or 0) end
function Region:GetTop() return 100 + (self.__.h or 0) end
function Region:GetBottom() return 100 end
function Region:GetRect() return 100, 100, self.__.w or 0, self.__.h or 0 end
function Region:SetIgnoreParentAlpha() end
function Region:SetIgnoreParentScale() end
function Region:IsMouseOver() return false end
function Region:SetDrawLayer(l) if not LAYERS[l] then error("SetDrawLayer: bad layer", 2) end self.__.layer = l end
function Region:GetDrawLayer() return self.__.layer or "ARTWORK", 0 end

-- ---- Frame
Frame = class(Region)
local SCRIPTS_FRAME = { "OnEvent", "OnUpdate", "OnShow", "OnHide", "OnSizeChanged", "OnEnter", "OnLeave",
  "OnMouseDown", "OnMouseUp", "OnMouseWheel", "OnDragStart", "OnDragStop", "OnReceiveDrag", "OnKeyDown",
  "OnKeyUp", "OnChar", "OnLoad", "OnAttributeChanged", "OnHyperlinkClick", "OnHyperlinkEnter", "OnHyperlinkLeave" }
local function scriptSet(extra)
  local s = {}
  for _, n in ipairs(SCRIPTS_FRAME) do s[n] = true end
  for _, n in ipairs(extra or {}) do s[n] = true end
  return s
end
local function checkScript(self, name, what)
  if type(name) ~= "string" or not self.__.scripts_ok[name] then
    error(what .. ": unknown script type '" .. tostring(name) .. "' for a " .. self.__.type, 3)
  end
end
function Frame:SetScript(name, fn)
  checkScript(self, name, "SetScript")
  if fn ~= nil and type(fn) ~= "function" then error("SetScript: handler must be a function or nil", 2) end
  self.__.scripts[name] = fn
end
function Frame:GetScript(name) checkScript(self, name, "GetScript") return self.__.scripts[name] end
function Frame:HasScript(name) return self.__.scripts_ok[name] == true end
function Frame:HookScript(name, fn)
  checkScript(self, name, "HookScript")
  if type(fn) ~= "function" then error("HookScript: handler must be a function", 2) end
  local prev = self.__.scripts[name]
  self.__.scripts[name] = function(...)
    if prev then prev(...) end
    return fn(...)
  end
end
function Frame:RegisterEvent(ev)
  if type(ev) ~= "string" or not string.find(ev, "^[A-Z][A-Z0-9_]+$") then
    error("RegisterEvent: attempt to register unknown event \"" .. tostring(ev) .. "\"", 2)
  end
  self.__.events[ev] = true
  H.registered_events[ev] = true
  H.ev_reg[ev] = H.ev_reg[ev] or {}
  H.ev_reg[ev][self] = true
end
function Frame:RegisterUnitEvent(ev) return self:RegisterEvent(ev) end
function Frame:UnregisterEvent(ev) self.__.events[ev] = nil; if H.ev_reg[ev] then H.ev_reg[ev][self] = nil end end
function Frame:UnregisterAllEvents() for ev in pairs(self.__.events) do if H.ev_reg[ev] then H.ev_reg[ev][self] = nil end end self.__.events = {} end
function Frame:IsEventRegistered(ev) return self.__.events[ev] == true end
function Frame:SetFrameStrata(s) if not STRATA[s] then error("SetFrameStrata: bad strata", 2) end self.__.strata = s end
function Frame:GetFrameStrata() return self.__.strata or "MEDIUM" end
function Frame:SetFrameLevel(l) self.__.level = num(l, "SetFrameLevel") end
function Frame:GetFrameLevel() return self.__.level or 1 end
function Frame:SetToplevel() end
function Frame:Raise() end
function Frame:Lower() end
function Frame:SetScale(s) self.__.scale = num(s, "SetScale") end
function Frame:GetScale() return self.__.scale or 1 end
function Frame:GetEffectiveScale() return self.__.scale or 1 end
function Frame:EnableMouse(v) self.__.mouse = v and true or false end
function Frame:IsMouseEnabled() return self.__.mouse or false end
function Frame:EnableMouseWheel(v) self.__.wheel = v and true or false end
function Frame:EnableKeyboard(v) self.__.kb = v and true or false end
function Frame:SetPropagateKeyboardInput() end
function Frame:SetMovable(v) self.__.movable = v and true or false end
function Frame:IsMovable() return self.__.movable or false end
function Frame:SetResizable(v) self.__.resizable = v and true or false end
function Frame:SetResizeBounds() end
function Frame:SetClampedToScreen() end
function Frame:SetClampRectInsets() end
function Frame:SetUserPlaced() end
function Frame:SetDontSavePosition() end
function Frame:RegisterForDrag() end
function Frame:StartMoving() self.__.moving = true end
function Frame:StopMovingOrSizing() self.__.moving = false end
function Frame:SetID(i) self.__.id = i end
function Frame:GetID() return self.__.id or 0 end
function Frame:SetClipsChildren() end
function Frame:SetHitRectInsets() end
function Frame:SetFixedFrameStrata() end
function Frame:SetFixedFrameLevel() end
function Frame:GetChildren()
  local out = {}
  for _, w in ipairs(H.widgets) do
    if w.__.parent == self and w.__.isframe then out[#out + 1] = w end
  end
  return table.unpack(out)
end
function Frame:GetRegions()
  local out = {}
  for _, w in ipairs(H.widgets) do
    if w.__.parent == self and not w.__.isframe then out[#out + 1] = w end
  end
  return table.unpack(out)
end
function Frame:GetNumChildren() return select("#", self:GetChildren()) end
function Frame:GetNumRegions() return select("#", self:GetRegions()) end
function Frame:SetAttribute(k, v) self.__.attrs[k] = v end
function Frame:GetAttribute(k) return self.__.attrs[k] end
function Frame:CreateFontString(name, layer, template)
  if layer ~= nil and not LAYERS[layer] then error("CreateFontString: bad draw layer '" .. tostring(layer) .. "'", 2) end
  return H.newWidget("FontString", name, self, template, FontStringC)
end
function Frame:CreateTexture(name, layer, template, sub)
  if layer ~= nil and not LAYERS[layer] then error("CreateTexture: bad draw layer '" .. tostring(layer) .. "'", 2) end
  local t = H.newWidget("Texture", name, self, template, TextureC)
  if layer then t.__.layer = layer end
  return t
end
function Frame:SetBackdrop() error("SetBackdrop is not available: create the frame with BackdropTemplate", 2) end
Frame.SetBackdrop = nil -- (kept nil: only BackdropTemplate frames get it, via the mixin)

-- ---- FontString
FontStringC = class(Region)
function FontStringC:SetFont(path, size, flags)
  if type(path) ~= "string" then error("SetFont: font path must be a string", 2) end
  num(size, "SetFont size")
  self.__.hasFont = true
  self.__.font = { path, size, flags }
end
function FontStringC:GetFont() local f = self.__.font or { "Fonts\\FRIZQT__.TTF", 12, "" } return f[1], f[2], f[3] end
function FontStringC:SetFontObject(o)
  if type(o) == "string" then o = G[o] end
  if type(o) ~= "table" then error("SetFontObject: font object expected", 2) end
  self.__.hasFont = true
end
function FontStringC:GetFontObject() return nil end
function FontStringC:SetText(t)
  if not self.__.hasFont then error("FontString:SetText(): Font not set", 2) end
  if t ~= nil and type(t) ~= "string" and type(t) ~= "number" then error("SetText: string expected, got " .. type(t), 2) end
  self.__.text = t == nil and "" or tostring(t)
end
function FontStringC:SetFormattedText(fmt, ...)
  if not self.__.hasFont then error("FontString:SetFormattedText(): Font not set", 2) end
  self.__.text = string.format(fmt, ...)
end
function FontStringC:GetText() return self.__.text or "" end
function FontStringC:GetStringWidth() return #stripColor(self.__.text or "") * 6 end
function FontStringC:GetUnboundedStringWidth() return #stripColor(self.__.text or "") * 6 end
function FontStringC:GetStringHeight() return 12 end
function FontStringC:GetWrappedWidth() return #stripColor(self.__.text or "") * 6 end
function FontStringC:SetTextColor(r, g, b, a) num(r, "SetTextColor r") num(g, "SetTextColor g") num(b, "SetTextColor b") self.__.color = { r, g, b, a or 1 } end
function FontStringC:GetTextColor() local c = self.__.color or { 1, 1, 1, 1 } return c[1], c[2], c[3], c[4] end
function FontStringC:SetJustifyH(j) if j ~= "LEFT" and j ~= "CENTER" and j ~= "RIGHT" then error("SetJustifyH: bad value", 2) end self.__.jh = j end
function FontStringC:SetJustifyV(j) if j ~= "TOP" and j ~= "MIDDLE" and j ~= "BOTTOM" then error("SetJustifyV: bad value", 2) end self.__.jv = j end
function FontStringC:GetJustifyH() return self.__.jh or "CENTER" end
function FontStringC:GetJustifyV() return self.__.jv or "MIDDLE" end
stubs(FontStringC, { "SetWordWrap", "SetNonSpaceWrap", "SetMaxLines", "SetShadowColor", "SetShadowOffset",
  "SetSpacing", "SetTextHeight", "SetIndentedWordWrap", "SetAlphaGradient", "SetRotation" })
function FontStringC:CanWordWrap() return true end
function FontStringC:GetNumLines() return 1 end

-- ---- Texture
TextureC = class(Region)
function TextureC:SetTexture(t) self.__.tex = t end
function TextureC:GetTexture() return self.__.tex end
function TextureC:SetColorTexture(r, g, b, a) num(r, "SetColorTexture r") num(g, "SetColorTexture g") num(b, "SetColorTexture b") self.__.tex = "color" end
function TextureC:SetTexCoord(...)
  local n = select("#", ...)
  if n ~= 4 and n ~= 8 then error("SetTexCoord: 4 or 8 numbers expected", 2) end
  for i = 1, n do num((select(i, ...)), "SetTexCoord") end
end
function TextureC:SetVertexColor(r, g, b, a) num(r, "SetVertexColor r") num(g, "SetVertexColor g") num(b, "SetVertexColor b") end
function TextureC:SetGradient(orient, c1, c2)
  if orient ~= "VERTICAL" and orient ~= "HORIZONTAL" then error("SetGradient: bad orientation", 2) end
  if type(c1) ~= "table" or type(c2) ~= "table" then error("SetGradient: ColorMixin expected", 2) end
end
function TextureC:SetAtlas(a) self.__.atlas = a end
function TextureC:GetAtlas() return self.__.atlas end
function TextureC:GetVertexColor() return 1, 1, 1, 1 end
stubs(TextureC, { "SetBlendMode", "SetDesaturated", "SetDesaturation", "SetRotation", "SetMask", "SetTexelSnappingBias",
  "SetSnapToPixelGrid", "SetHorizTile", "SetVertTile", "SetNonBlocking", "AddMaskTexture", "SetTextureSliceMargins" })
function TextureC:GetTexCoord() return 0, 0, 0, 1, 1, 0, 1, 1 end

-- ---- Button / CheckButton
Button = class(Frame)
Button.__scripts = { "OnClick", "OnDoubleClick", "PreClick", "PostClick" }
function Button:SetText(t) if t ~= nil and type(t) ~= "string" and type(t) ~= "number" then error("Button:SetText: string expected", 2) end self.__.text = t and tostring(t) or "" end
function Button:GetText() return self.__.text or "" end
function Button:GetTextWidth() return #stripColor(self.__.text or "") * 6 end
function Button:GetFontString() return self.__.fontstring end
function Button:SetFontString(fs) self.__.fontstring = fs end
local function btnTex(slot)
  return function(self, tex)
    local t = self.__["tex_" .. slot]
    if not t then
      t = H.newWidget("Texture", nil, self, nil, TextureC)
      self.__["tex_" .. slot] = t
    end
    if tex ~= nil then t:SetTexture(tex) end
  end, function(self)
    if not self.__["tex_" .. slot] then
      local t = H.newWidget("Texture", nil, self, nil, TextureC)
      self.__["tex_" .. slot] = t
    end
    return self.__["tex_" .. slot]
  end
end
Button.SetNormalTexture, Button.GetNormalTexture = btnTex("normal")
Button.SetPushedTexture, Button.GetPushedTexture = btnTex("pushed")
Button.SetHighlightTexture, Button.GetHighlightTexture = btnTex("highlight")
Button.SetDisabledTexture, Button.GetDisabledTexture = btnTex("disabled")
function Button:SetNormalFontObject() end
function Button:SetHighlightFontObject() end
function Button:SetDisabledFontObject() end
function Button:Enable() self.__.enabled = true end
function Button:Disable() self.__.enabled = false end
function Button:SetEnabled(v) self.__.enabled = v and true or false end
function Button:IsEnabled() return self.__.enabled ~= false end
function Button:RegisterForClicks() end
function Button:Click(btn)
  local f = self.__.scripts.OnClick
  if f and self:IsEnabled() then f(self, btn or "LeftButton", false) end
end
stubs(Button, { "SetButtonState", "LockHighlight", "UnlockHighlight", "SetPushedTextOffset", "SetMotionScriptsWhileDisabled" })
function Button:GetButtonState() return "NORMAL" end

CheckButton = class(Button)
function CheckButton:SetChecked(v) self.__.checked = v and true or false end
function CheckButton:GetChecked() return self.__.checked or false end
do
  local setC, getC = btnTex("checked")
  CheckButton.SetCheckedTexture = setC
  CheckButton.GetCheckedTexture = getC
end
function CheckButton:SetDisabledCheckedTexture() end

-- ---- EditBox
EditBox = class(Frame)
EditBox.__scripts = { "OnTextChanged", "OnEnterPressed", "OnEscapePressed", "OnEditFocusGained", "OnEditFocusLost",
  "OnTabPressed", "OnSpacePressed", "OnCursorChanged", "OnInputLanguageChanged", "OnArrowPressed" }
function EditBox:SetText(t) if type(t) ~= "string" and type(t) ~= "number" then error("EditBox:SetText: string expected", 2) end self.__.text = tostring(t) end
function EditBox:GetText() return self.__.text or "" end
function EditBox:SetNumber(n) self.__.text = tostring(n) end
function EditBox:GetNumber() return tonumber(self.__.text) or 0 end
function EditBox:SetFont(path, size) if type(path) ~= "string" then error("SetFont: path must be a string", 2) end num(size, "SetFont size") end
function EditBox:SetFontObject(o) if type(o) == "string" then o = G[o] end if type(o) ~= "table" then error("SetFontObject: font object expected", 2) end end
function EditBox:SetFocus() self.__.focus = true end
function EditBox:ClearFocus() self.__.focus = false end
function EditBox:HasFocus() return self.__.focus or false end
function EditBox:Insert(t) self.__.text = (self.__.text or "") .. t end
function EditBox:SetTextColor() end
function EditBox:GetCursorPosition() return #(self.__.text or "") end
stubs(EditBox, { "SetMaxLetters", "SetMaxBytes", "SetMultiLine", "SetAutoFocus", "SetNumeric", "HighlightText",
  "SetCursorPosition", "SetTextInsets", "SetJustifyH", "SetJustifyV", "SetPassword", "AddHistoryLine",
  "SetBlinkSpeed", "SetCountInvisibleLetters", "SetAltArrowKeyMode", "SetSpacing", "EnableIME" })

-- ---- ScrollFrame / Slider / StatusBar / Cooldown
ScrollFrame = class(Frame)
ScrollFrame.__scripts = { "OnScrollRangeChanged", "OnVerticalScroll", "OnHorizontalScroll" }
function ScrollFrame:SetScrollChild(c) self.__.child = c end
function ScrollFrame:GetScrollChild() return self.__.child end
function ScrollFrame:SetVerticalScroll(v) self.__.vs = num(v, "SetVerticalScroll") end
function ScrollFrame:GetVerticalScroll() return self.__.vs or 0 end
function ScrollFrame:SetHorizontalScroll(v) self.__.hs = num(v, "SetHorizontalScroll") end
function ScrollFrame:GetHorizontalScroll() return self.__.hs or 0 end
function ScrollFrame:GetVerticalScrollRange()
  local c = self.__.child
  return math.max(0, (c and c:GetHeight() or 0) - self:GetHeight())
end
function ScrollFrame:GetHorizontalScrollRange() return 0 end
function ScrollFrame:UpdateScrollChildRect() end

Slider = class(Frame)
Slider.__scripts = { "OnValueChanged", "OnMinMaxChanged" }
function Slider:SetMinMaxValues(a, b) self.__.min, self.__.max = num(a, "SetMinMaxValues"), num(b, "SetMinMaxValues") end
function Slider:GetMinMaxValues() return self.__.min or 0, self.__.max or 0 end
function Slider:SetValue(v) self.__.value = num(v, "SetValue") end
function Slider:GetValue() return self.__.value or 0 end
function Slider:SetValueStep() end
function Slider:SetStepsPerPage() end
function Slider:SetObeyStepOnDrag() end
function Slider:SetOrientation(o) if o ~= "HORIZONTAL" and o ~= "VERTICAL" then error("SetOrientation: bad value", 2) end end
function Slider:SetThumbTexture() end
function Slider:GetThumbTexture() return H.newWidget("Texture", nil, self, nil, TextureC) end
function Slider:Enable() end
function Slider:Disable() end

StatusBar = class(Frame)
StatusBar.__scripts = { "OnValueChanged", "OnMinMaxChanged" }
function StatusBar:SetMinMaxValues(a, b) self.__.min, self.__.max = num(a, "SetMinMaxValues"), num(b, "SetMinMaxValues") end
function StatusBar:GetMinMaxValues() return self.__.min or 0, self.__.max or 1 end
function StatusBar:SetValue(v) self.__.value = num(v, "SetValue") end
function StatusBar:GetValue() return self.__.value or 0 end
function StatusBar:SetStatusBarTexture(t) self.__.sbt = t end
function StatusBar:GetStatusBarTexture() return H.newWidget("Texture", nil, self, nil, TextureC) end
function StatusBar:SetStatusBarColor(r, g, b) num(r, "SetStatusBarColor") num(g, "SetStatusBarColor") num(b, "SetStatusBarColor") end
function StatusBar:SetOrientation() end
function StatusBar:SetFillStyle() end
function StatusBar:SetReverseFill() end

Cooldown = class(Frame)
function Cooldown:SetCooldown() end

-- ---- GameTooltip
GameTooltipC = class(Frame)
GameTooltipC.__scripts = { "OnTooltipCleared", "OnTooltipSetUnit", "OnTooltipSetSpell", "OnTooltipAddMoney" }
local function tipLine(self, left, right, lr, lg, lb)
  local lines = self.__.lines
  lines[#lines + 1] = { left = left, right = right }
  local idx, nm = #lines, self.__.name
  if nm then
    for side, txt in pairs({ Left = left, Right = right }) do
      local key = nm .. "Text" .. side .. idx
      local fs = rawget(G, key)
      if not fs then
        fs = H.newWidget("FontString", key, self, "GameFontNormal", FontStringC)
        rawset(G, key, fs)
      end
      fs:SetText(txt or "")
    end
  end
end
function GameTooltipC:SetOwner(owner, anchor)
  if type(owner) ~= "table" or not owner.__widget then error("GameTooltip:SetOwner: owner must be a frame", 2) end
  self.__.owner = owner
  self.__.lines = {}
  self.__.shown = false
end
function GameTooltipC:GetOwner() return self.__.owner end
function GameTooltipC:ClearLines() self.__.lines = {} end
function GameTooltipC:AddLine(text, r, g, b, wrap)
  if type(text) ~= "string" and type(text) ~= "number" then error("GameTooltip:AddLine: text must be a string", 2) end
  tipLine(self, tostring(text))
end
function GameTooltipC:AddDoubleLine(l, r, ...)
  if type(l) ~= "string" and type(l) ~= "number" then error("AddDoubleLine: left text must be a string", 2) end
  tipLine(self, tostring(l), r ~= nil and tostring(r) or nil)
end
function GameTooltipC:SetText(text) self.__.lines = {}; tipLine(self, tostring(text)) end
function GameTooltipC:AppendText() end
function GameTooltipC:NumLines() return #self.__.lines end
function GameTooltipC:SetPadding() end
function GameTooltipC:SetMinimumWidth() end
function GameTooltipC:SetUnit() end
function GameTooltipC:SetSpellByID() end
function GameTooltipC:SetBackdrop() error("GameTooltip:SetBackdrop is not available without BackdropTemplate", 2) end
GameTooltipC.SetBackdrop = nil
function GameTooltipC:FadeOut() self.__.shown = false end
function GameTooltipC:GetAnchorType() return "ANCHOR_RIGHT" end
function GameTooltipC:IsOwned(f) return self.__.owner == f end
function GameTooltipC:Show() self.__.shown = true; local f = self.__.scripts.OnShow if f then f(self) end end
function GameTooltipC:Hide() self.__.shown = false; local f = self.__.scripts.OnHide if f then f(self) end end
function GameTooltipC:GetItem()
  local it = self.__.item
  if not it then return nil end
  return it.name, it.link
end
-- getter: what the retail client puts on tooltip.processingInfo while the post calls run (the getter that filled
-- the tooltip and its arguments: Auctionator's Source\Tooltips\Hooks.lua reads the hovered link from there)
local function fireTooltip(self, itemID, getterName, getterArgs)
  local info = G.C_Item and G.C_Item.GetItemInfo and { G.C_Item.GetItemInfo(itemID) } or {}
  self.__.item = { id = itemID, name = info[1] or ("item " .. itemID), link = info[2] or ("item:" .. itemID) }
  self.processingInfo = getterName and { getterName = getterName, getterArgs = getterArgs or {} } or nil
  tipLine(self, self.__.item.name)
  local data = { type = G.Enum.TooltipDataType.Item, id = itemID, lines = {} }
  for _, rec in ipairs(H.tooltip_postcalls) do
    if rec.kind == G.Enum.TooltipDataType.Item then
      local ok, err = xpcall(rec.fn, real.debug.traceback, self, data)
      if not ok then H.lua_error("TooltipDataProcessor post call", err) end
      if ok and err == false then H.tooltip_swallowed = (H.tooltip_swallowed or 0) + 1 end
    end
  end
end
function GameTooltipC:SetItemByID(id) fireTooltip(self, id) end
function GameTooltipC:SetHyperlink(link)
  local id = tonumber(string.match(tostring(link), "item:(%d+)"))
  if id then fireTooltip(self, id, "GetHyperlink", { tostring(link) }) end
end
function GameTooltipC:SetBagItem(bag, slot)
  local id = G.C_Container and G.C_Container.GetContainerItemID and G.C_Container.GetContainerItemID(bag, slot)
  if id then fireTooltip(self, id) end
end
function GameTooltipC:SetInventoryItem() end
function GameTooltipC:SetMerchantItem() end
function GameTooltipC:SetAuctionItem() end

H.tooltip_postcalls = {}
G.TooltipDataProcessor = {
  AddTooltipPostCall = function(kind, fn)
    if type(fn) ~= "function" then error("AddTooltipPostCall: function expected", 2) end
    H.tooltip_postcalls[#H.tooltip_postcalls + 1] = { kind = kind, fn = fn }
  end,
}

-- ---------------------------------------------------------------- BackdropTemplate
G.BackdropTemplateMixin = {}
function G.BackdropTemplateMixin:SetBackdrop(b)
  if b ~= nil and type(b) ~= "table" then error("SetBackdrop: table expected", 2) end
  self.__.backdrop = b
end
function G.BackdropTemplateMixin:GetBackdrop() return self.__.backdrop end
function G.BackdropTemplateMixin:SetBackdropColor(r, g, b, a) num(r, "SetBackdropColor") num(g, "SetBackdropColor") num(b, "SetBackdropColor") end
function G.BackdropTemplateMixin:SetBackdropBorderColor(r, g, b, a) num(r, "SetBackdropBorderColor") num(g, "SetBackdropBorderColor") num(b, "SetBackdropBorderColor") end
function G.BackdropTemplateMixin:GetBackdropColor() return 0, 0, 0, 1 end
function G.BackdropTemplateMixin:GetBackdropBorderColor() return 1, 1, 1, 1 end
function G.BackdropTemplateMixin:ClearBackdrop() self.__.backdrop = nil end
function G.BackdropTemplateMixin:ApplyBackdrop() end
function G.BackdropTemplateMixin:SetupTextureCoordinates() end

-- ---------------------------------------------------------------- font objects
for _, n in ipairs({ "GameFontNormal", "GameFontNormalSmall", "GameFontNormalLarge", "GameFontNormalHuge",
  "GameFontHighlight", "GameFontHighlightSmall", "GameFontHighlightLarge", "GameFontDisable",
  "GameFontDisableSmall", "GameFontWhite", "GameFontRed", "GameFontGreen", "NumberFontNormal",
  "NumberFontNormalSmall", "SystemFont_Small", "SystemFont_Med1", "SystemFont_Large",
  "ChatFontNormal", "GameTooltipText", "GameTooltipHeaderText", "GameFontNormalMed3" }) do
  local fo = { __isfont = true }
  function fo:SetFont() end
  function fo:GetFont() return "Fonts\\FRIZQT__.TTF", 12, "" end
  function fo:SetTextColor() end
  function fo:SetJustifyH() end
  G[n] = fo
end

-- ---------------------------------------------------------------- widget construction
local KNOWN_TEMPLATES = {
  BackdropTemplate = "backdrop", UIPanelButtonTemplate = "button", UIPanelCloseButton = "close",
  InputBoxTemplate = "editbox", UIPanelScrollFrameTemplate = "scroll", FauxScrollFrameTemplate = "scroll",
  UICheckButtonTemplate = "check", OptionsSliderTemplate = "slider", SecureActionButtonTemplate = true,
  GameTooltipTemplate = true, TooltipBorderBackdropTemplate = "backdrop", UIDropDownMenuTemplate = true,
  BasicFrameTemplate = "basicframe", BasicFrameTemplateWithInset = "basicframe", ButtonFrameTemplate = "basicframe",
  UIPanelDialogTemplate = "basicframe", ChatConfigCheckButtonTemplate = "check", ChatConfigCheckBoxTemplate = "check",
  SearchBoxTemplate = "editbox", UIPanelButtonNoTooltipTemplate = "button", UIMenuButtonStretchTemplate = "button",
  MinimalScrollBar = true, WowScrollBoxList = true, DialogBorderTemplate = true, FlatPanelTemplate = true,
  SettingsCheckBoxTemplate = "check", TooltipBackdropTemplate = "backdrop",
}
H.warnings = {}
local function warn(msg) H.warnings[msg] = true end

local classFor = { Frame = Frame, Button = Button, CheckButton = CheckButton, EditBox = EditBox,
  ScrollFrame = ScrollFrame, Slider = Slider, StatusBar = StatusBar, GameTooltip = GameTooltipC, Cooldown = Cooldown }

function H.newWidget(wtype, name, parent, template, cls)
  if name ~= nil and type(name) ~= "string" then error("widget name must be a string", 3) end
  if parent ~= nil then
    if type(parent) == "string" then parent = named[parent] end
    if type(parent) ~= "table" or not parent.__widget then error("parent must be a frame, got " .. type(parent), 3) end
  end
  local w = {}
  w.__widget = true
  w.__ = { type = wtype, name = name, parent = parent, points = {}, scripts = {}, events = {}, attrs = {},
           shown = true, lines = {}, isframe = (cls ~= FontStringC and cls ~= TextureC) }
  if w.__.isframe then
    local ok = scriptSet(cls.__scripts)
    if wtype == "CheckButton" then for _, n in ipairs(Button.__scripts) do ok[n] = true end end
    if cls == CheckButton then for _, n in ipairs(Button.__scripts) do ok[n] = true end end
    w.__.scripts_ok = ok
  end
  setmetatable(w, { __index = cls, __tostring = function() return wtype .. ":" .. tostring(name) end })
  if wtype == "FontString" then
    if type(template) == "string" and type(G[template]) == "table" and G[template].__isfont then w.__.hasFont = true end
  end
  if name then
    named[name] = w
    rawset(G, name, w)
    H.namedFrames[#H.namedFrames + 1] = name
  end
  H.widgets[#H.widgets + 1] = w
  w.__.seq = #H.widgets
  if cls == Button or cls == CheckButton then
    w.__.fontstring = nil
  end
  return w
end

function G.CreateFrame(ftype, name, parent, template, id)
  local cls = classFor[ftype]
  if not cls then error("CreateFrame: unknown frame type '" .. tostring(ftype) .. "'", 2) end
  local w = H.newWidget(ftype, name, parent, template, cls)
  if type(template) == "string" then
    for t in string.gmatch(template, "[^,%s]+") do
      local kind = KNOWN_TEMPLATES[t]
      if kind == nil then
        warn("template '" .. t .. "' is not in the harness's known list (the client may not have it)")
      end
      if kind == "backdrop" or t == "BackdropTemplate" then G.Mixin(w, G.BackdropTemplateMixin) end
      if kind == "basicframe" then
        G.Mixin(w, G.BackdropTemplateMixin)
        w.TitleText = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
        w.CloseButton = H.newWidget("Button", nil, w, nil, Button)
        w.Bg = H.newWidget("Texture", nil, w, nil, TextureC)
        w.Inset = H.newWidget("Frame", nil, w, nil, Frame)
        w.TitleContainer = H.newWidget("Frame", nil, w, nil, Frame)
        function w:SetTitle(t) self.TitleText:SetText(t) end
      elseif kind == "scroll" then
        w.ScrollBar = H.newWidget("Slider", name and (name .. "ScrollBar") or nil, w, nil, Slider)
        w.ScrollBar.ScrollUpButton = H.newWidget("Button", nil, w.ScrollBar, nil, Button)
        w.ScrollBar.ScrollDownButton = H.newWidget("Button", nil, w.ScrollBar, nil, Button)
      elseif kind == "check" then
        w.Text = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
        if name then rawset(G, name .. "Text", w.Text) end
      elseif kind == "slider" then
        w.Text = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
        w.Low = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
        w.High = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
        if name then rawset(G, name .. "Text", w.Text); rawset(G, name .. "Low", w.Low); rawset(G, name .. "High", w.High) end
      end
      if (kind == "button" or kind == "close") then
        w.__.fontstring = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
      end
    end
  end
  if ftype == "Button" or ftype == "CheckButton" then
    if not w.__.fontstring then
      -- a plain Button has no FontString until SetText/SetNormalFontObject; give it one lazily
      w.__.fontstring = H.newWidget("FontString", nil, w, "GameFontNormal", FontStringC)
    end
  end
  return w
end

G.UIParent = H.newWidget("Frame", "UIParent", nil, nil, Frame)
G.UIParent:SetSize(1920, 1080)
G.WorldFrame = H.newWidget("Frame", "WorldFrame", nil, nil, Frame)
G.Minimap = H.newWidget("Frame", "Minimap", G.UIParent, nil, Frame)
G.Minimap:SetSize(140, 140)
G.GameTooltip = H.newWidget("GameTooltip", "GameTooltip", G.UIParent, nil, GameTooltipC)
G.GameTooltip.__.shown = false
G.ItemRefTooltip = H.newWidget("GameTooltip", "ItemRefTooltip", G.UIParent, nil, GameTooltipC)
G.ShoppingTooltip1 = H.newWidget("GameTooltip", "ShoppingTooltip1", G.UIParent, nil, GameTooltipC)
G.UIParent.__.shown = true

-- ---------------------------------------------------------------- game-event simulation
-- Dispatch to every widget that registered the event and has an OnEvent script.
function H.fire_event(event, ...)
  local n = 0
  local reg = H.ev_reg[event]
  if not reg then return 0 end
  local list = {}
  for w in pairs(reg) do list[#list + 1] = w end
  table.sort(list, function(x, y) return (x.__.seq or 0) < (y.__.seq or 0) end)
  for _, w in ipairs(list) do
    if w.__.events[event] then
      local f = w.__.scripts.OnEvent
      if f then
        n = n + 1
        local ok, err = xpcall(f, real.debug.traceback, w, event, ...)
        if not ok then H.lua_error("OnEvent " .. event, err) end
      end
    end
  end
  return n
end

-- ---------------------------------------------------------------- slash
function H.slash(line)
  local cmd, rest = string.match(line, "^(/%S+)%s*(.*)$")
  for key, fn in pairs(G.SlashCmdList) do
    local i = 1
    while true do
      local alias = rawget(G, "SLASH_" .. key .. i)
      if not alias then break end
      if string.lower(alias) == string.lower(cmd) then
        local ok, err = xpcall(fn, real.debug.traceback, rest)
        if not ok then H.lua_error("slash " .. line, err) end
        return true
      end
      i = i + 1
    end
  end
  return false
end

-- ---------------------------------------------------------------- player / world
function G.GetRealmName() return H.player.realm end
function G.UnitName(u) if u == "player" then return H.player.name end end
function G.UnitFactionGroup(u) if u == "player" then return H.player.faction end end
function G.GetLocale() return "enUS" end
function G.GetBuildInfo() return "1.60.1", "70205", "Nov 1 2026", 16001 end
function G.GetMoney() return H.player.money end
function G.IsLoggedIn() return H.logged_in == true end
G.C_AddOns = {
  GetAddOnMetadata = function(a, f) return nil end,
  IsAddOnLoaded = function(a) return H.addons_loaded[a] == true end,
}

-- bags: filled by fixtures (H.bag_contents[bag][slot] = { id =, count = })
G.C_Container = {
  GetContainerNumSlots = function(bag)
    local b = H.bag_contents[bag]
    return b and b.n or 0
  end,
  GetContainerItemID = function(bag, slot)
    local b = H.bag_contents[bag]
    local s = b and b[slot]
    return s and s.id or nil
  end,
  GetContainerItemInfo = function(bag, slot)
    local b = H.bag_contents[bag]
    local s = b and b[slot]
    if not s then return nil end
    return { itemID = s.id, stackCount = s.count, iconFileID = 134400, quality = 1, isBound = s.bound and true or false }
  end,
}

-- items: name cached for ids in H.item_cache, others request a load
H.item_requests = {}
G.C_Item = {
  GetItemInfo = function(id)
    if type(id) ~= "number" then return nil end
    if not H.item_cache[id] then return nil end
    local sell = H.item_sell and H.item_sell[id]   -- H.item_sell[id] = copper the vendor pays (0 = unsellable)
    if sell == nil then sell = 100 end
    return "Test Item " .. id, "|cff1eff00|Hitem:" .. id .. "::::::::60:::::|h[Test Item " .. id .. "]|h|r",
      id % 6, 60, 1, "Miscellaneous", "Junk", 20, "", 134400, sell
  end,
  GetItemIconByID = function(id) return 134400 end,
  RequestLoadItemDataByID = function(id) H.item_requests[#H.item_requests + 1] = id end,
  -- H.item_class[id] = { classID, subClassID }, or false for an id the client does not know (returns nothing)
  GetItemInfoInstant = function(id)
    if type(id) ~= "number" then return nil end
    local c = H.item_class and H.item_class[id]
    if c == false then return nil end
    if c then return id, "Class", "Subclass", "", 134400, c[1], c[2] end
    return id, "Miscellaneous", "Junk", "", 134400, 15, 0
  end,
}

-- crafting: retail-style recipe API + spellbook
G.C_TradeSkillUI = {
  GetAllRecipeIDs = function() return H.recipes or {} end,
  GetRecipeInfo = function(id) if H.recipe_known and H.recipe_known[id] then return { isOwned = true, learned = true } end return { isOwned = false } end,
}
G.C_SpellBook = {
  IsSpellKnown = function(sp) return H.known_spells and H.known_spells[sp] == true end,
  GetSpellBookSkillLineCount = function() return 0 end,
}

-- ---------------------------------------------------------------- finalise: strip non-WoW stdlib
function H.lock_globals()
  G.os, G.io, G.debug, G.package, G.require, G.utf8, G.dofile, G.loadfile = nil, nil, nil, nil, nil, nil, nil, nil
  G.coroutine = coroutine
  G.string.gfind = nil
  -- 5.3-only math/table additions that 5.1 lacks should not be relied on by the addon
  G.table.move = nil
  G.math.tointeger, G.math.ult, G.math.type = nil, nil, nil
  G.string.pack, G.string.unpack, G.string.packsize = nil, nil, nil
end
