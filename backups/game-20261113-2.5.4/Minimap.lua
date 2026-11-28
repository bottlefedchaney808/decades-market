-- Minimap.lua  -- hand-rolled minimap button (no LibDBIcon).
-- Frame/texture calls and drag math mirror DecadesGuildOps\Libs\LibDBIcon-1.0\LibDBIcon-1.0.lua
-- (createButton L251-292, onUpdate drag L195-209, updatePosition L156-174, texture ids L497/532/571).
-- Left click toggles the window, right click forces a dump, shift-click runs a watch check.

local ADDON, ns = ...

local M = {}
ns.Minimap = M

local BUTTON_NAME = "DecadesMarketMinimapButton"
local ICON = "Interface\\Icons\\INV_Misc_Coin_01"
local RADIUS_PAD = 5 -- LibDBIcon lib.radius
local button

local atan2 = math.atan2 or function(y, x)
  if x > 0 then return math.atan(y / x) end
  if x < 0 then return math.atan(y / x) + (y >= 0 and math.pi or -math.pi) end
  if y > 0 then return math.pi / 2 end
  if y < 0 then return -math.pi / 2 end
  return 0
end

local function Cfg()
  local s = ns.db and ns.db.settings
  if not s then return nil end
  if type(s.minimap) ~= "table" then s.minimap = { hide = false, angle = 215 } end
  return s.minimap
end

local function Position()
  if not button or not Minimap then return end
  local cfg = Cfg()
  local angle = math.rad((cfg and tonumber(cfg.angle)) or 215)
  local x, y = math.cos(angle), math.sin(angle)
  local w = (Minimap:GetWidth() / 2) + RADIUS_PAD
  local h = (Minimap:GetHeight() / 2) + RADIUS_PAD
  local shape = (type(GetMinimapShape) == "function" and GetMinimapShape()) or "ROUND"
  if shape == "SQUARE" then
    x = math.max(-w, math.min(x * w * 1.4142, w))
    y = math.max(-h, math.min(y * h * 1.4142, h))
  else
    x, y = x * w, y * h
  end
  button:ClearAllPoints()
  button:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function DragUpdate(self)
  local mx, my = Minimap:GetCenter()
  local px, py = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  if not (mx and my and px and py and scale and scale > 0) then return end
  px, py = px / scale, py / scale
  local cfg = Cfg()
  if cfg then cfg.angle = math.deg(atan2(py - my, px - mx)) % 360 end
  Position()
end

local function Ago(t)
  local d = time() - t
  if d < 90 then return "just now" end
  if d < 3600 then return math.floor(d / 60) .. " min ago" end
  if d < 86400 then return math.floor(d / 3600) .. " h ago" end
  return math.floor(d / 86400) .. " d ago"
end

local function ShowTooltip(self)
  pcall(function()
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("|cff33ff99Decades Market|r " .. tostring(ns.VERSION or ""))

    local st = ns.Dump and ns.Dump.state
    if st then
      local when = (tonumber(st.lastRun) or 0) > 0 and Ago(st.lastRun) or "never"
      GameTooltip:AddDoubleLine("Last dump", when, 1, 1, 1, 1, 1, 1)
      GameTooltip:AddDoubleLine("Prices", tostring(tonumber(st.prices) or 0), 1, 1, 1, 1, 1, 1)
    end

    local okI, idx = pcall(function() return ns.Data and ns.Data.Index and ns.Data.Index() end)
    if okI and type(idx) == "table" then
      GameTooltip:AddDoubleLine("Market", string.format("%d items, %d fresh", idx.count or 0, idx.fresh or 0), 1, 1, 1, 1, 1, 1)
      GameTooltip:AddDoubleLine("Breadth", string.format("|cff40ff40%d up|r  |cffff5050%d down|r", idx.up or 0, idx.down or 0), 1, 1, 1, 1, 1, 1)
    end

    local okB, bags = pcall(function() return ns.Data and ns.Data.Bags and ns.Data.Bags() end)
    if okB and type(bags) == "table" and ns.Util then
      GameTooltip:AddDoubleLine("Bags", ns.Util.FormatMoney(bags.bestTotal or 0), 1, 1, 1, 1, 1, 1)
    end

    if ns.Watch and ns.Watch.List then
      local okW, list = pcall(ns.Watch.List)
      if okW and type(list) == "table" then
        local hits = 0
        for _, r in ipairs(list) do if r.hit then hits = hits + 1 end end
        GameTooltip:AddDoubleLine("Watchlist", string.format("%d watched, %d hit", #list, hits), 1, 1, 1, 1, 1, 1)
      end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("|cff9d9d9dLeft-click: window  |  Right-click: dump now|r")
    GameTooltip:AddLine("|cff9d9d9dShift-click: check watchlist  |  Drag: move|r")
    GameTooltip:Show()
  end)
end

local function OnClick(self, btn)
  if IsShiftKeyDown and IsShiftKeyDown() then
    if ns.Watch and ns.Watch.Check then ns.Watch.Check(false, true) end
  elseif btn == "RightButton" then
    if ns.Dump and ns.Dump.Run then ns.Dump.Run(true) end
  else
    if ns.UI and ns.UI.Toggle then ns.UI.Toggle() else ns.Print("window not available") end
  end
end

local function Create()
  if button then return button end
  if not Minimap or type(CreateFrame) ~= "function" then return nil end
  local ok, b = pcall(CreateFrame, "Button", BUTTON_NAME, Minimap)
  if not ok or not b then return nil end
  button = b
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:SetSize(31, 31)
  b:RegisterForClicks("AnyUp")
  b:RegisterForDrag("LeftButton")
  b:SetHighlightTexture(136477) -- Interface\Minimap\UI-Minimap-ZoomButton-Highlight

  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture(136467) -- UI-Minimap-Background
  bg:SetSize(20, 20)
  bg:SetPoint("TOPLEFT", 7, -5)

  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(ICON)
  icon:SetSize(17, 17)
  icon:SetPoint("TOPLEFT", 7, -6)
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  b.icon = icon

  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetTexture(136430) -- MiniMap-TrackingBorder
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT", 0, 0)

  b:SetScript("OnEnter", ShowTooltip)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnClick", OnClick)
  b:SetScript("OnDragStart", function(self)
    GameTooltip:Hide()
    self:SetScript("OnUpdate", DragUpdate)
  end)
  b:SetScript("OnDragStop", function(self)
    self:SetScript("OnUpdate", nil)
  end)
  return b
end

function M.Refresh()
  local cfg = Cfg()
  if not cfg or not Minimap then return end
  if cfg.hide then
    if button then button:Hide() end
    return
  end
  if not Create() then return end
  Position()
  button:Show()
end

ns.On("DB_READY", function() M.Refresh() end)
ns.On("SETTINGS_CHANGED", function(key)
  if key == nil or key == "minimap" then M.Refresh() end
end)

ns.RegisterSlash("minimap", function()
  local cfg = Cfg()
  if not cfg then ns.Print("not ready yet") return end
  if not Minimap then ns.Print("this client has no Minimap frame") return end
  cfg.hide = not cfg.hide
  M.Refresh()
  ns.Print("Minimap button " .. (cfg.hide and "hidden" or "shown"))
  ns.Fire("SETTINGS_CHANGED", "minimap")
end, "minimap - show or hide the minimap button")
