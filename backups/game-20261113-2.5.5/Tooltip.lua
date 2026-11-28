-- Tooltip.lua  -- extra item tooltip lines: trend, verdict, stack value, board signals, watch state.
-- When Auctionator is installed it prints the bare "Auction" price, so we do not repeat it;
-- without Auctionator (or with the price source set to "own") we print it ourselves.
-- Hook: TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, fn), the same call
-- Auctionator (Source\Tooltips\Hooks.lua:327) and DecadesGuildOps (Core\Compat.lua:2293) use.
-- Only AddLine / AddDoubleLine are called on the tooltip; the whole body runs under pcall.

local ADDON, ns = ...

local AH_CUT = 0.95          -- the auction house keeps 5%
local VERDICT_MARGIN = 1.5   -- AH net must beat vendor by 50% before we say "Sell on AH"
local STALE_DAYS = 3
local MAX_SIGNALS = 2

local HEADER = "|cff33ff99Decades Market|r"
local GREY, GREEN, RED, WHITE = "|cff9d9d9d", "|cff40ff40", "|cffff5050", "|cffffffff"
local DASH = "\226\128\147" -- en dash
local TONE_COLOR = { good = GREEN, bad = RED, info = GREY }
-- Plain-text arrows for the tooltip (the font is the game's, so no arrow glyphs): chevron
-- count = strength, colour = direction. The window draws real arrow shapes (UI.lua).
local TREND_MARK = {
  up1 = GREEN .. "^|r", up2 = GREEN .. "^^|r", up3 = GREEN .. "^^^|r",
  down1 = RED .. "v|r", down2 = RED .. "vv|r", down3 = RED .. "vvv|r",
  flat = GREY .. "=|r", flat0 = GREY .. "=|r",
}

local installed = false
local seen = setmetatable({}, { __mode = "k" }) -- tooltip data tables already decorated

local function Setting(key)
  local s = ns.db and ns.db.settings
  if not s then return false end
  return s[key] ~= false
end

local function Money(c)
  return ns.Util.FormatMoney(c)
end

local function IsOurTooltip(tooltip)
  if tooltip == nil then return false end
  if tooltip == GameTooltip or tooltip == ItemRefTooltip then return true end
  return false
end

-- Stack size of the hovered item, only when the tooltip came from a bag slot or an
-- equipped/bank inventory slot (the same getters Auctionator maps in Hooks.lua:12-54).
local function StackCount(tooltip)
  local info = tooltip.info or tooltip.processingInfo
  if type(info) ~= "table" or type(info.getterName) ~= "string" then return nil end
  local args = info.getterArgs
  if type(args) ~= "table" then return nil end
  if info.getterName == "GetBagItem" then
    local bag, slot = args[1], args[2]
    if type(bag) == "number" and type(slot) == "number" and C_Container and C_Container.GetContainerItemInfo then
      local ci = C_Container.GetContainerItemInfo(bag, slot)
      if type(ci) == "table" and type(ci.stackCount) == "number" then return ci.stackCount end
    end
  elseif info.getterName == "GetInventoryItem" then
    local unit, slot = args[1], args[2]
    if unit == "player" and type(slot) == "number" and type(GetInventoryItemCount) == "function" then
      local n = GetInventoryItemCount(unit, slot)
      if type(n) == "number" and n > 0 then return n end
    end
  end
  return nil
end

local function WatchLine(id)
  if not (ns.Watch and ns.Watch.Has and ns.Watch.Has(id)) then return nil end
  local w = ns.db and ns.db.watch and ns.db.watch[id]
  if type(w) ~= "table" then return "Watching" end
  local parts = {}
  if w.below then parts[#parts + 1] = "below " .. Money(w.below) end
  if w.above then parts[#parts + 1] = "above " .. Money(w.above) end
  if #parts == 0 then return "Watching" end
  return "Watching: " .. table.concat(parts, ", ")
end

local function Decorate(tooltip, id)
  local st = ns.Data and ns.Data.Stats and ns.Data.Stats(id)
  if type(st) ~= "table" then return end

  local lines = {} -- { left, right } pairs; right may be nil
  local settings = ns.db.settings

  -- the bare price, only when Auctionator is not already printing one
  local D = ns.Data
  local aucPrints = D.AuctionatorInstalled and D.AuctionatorInstalled() and not (D.SourceSetting and D.SourceSetting() == "own")
  if not aucPrints and type(st.price) == "number" then
    lines[#lines + 1] = { "Auction", Money(st.price) }
  end
  -- market price: only worth a line when one cheap listing is dragging the minimum down
  if type(st.market) == "number" and type(st.price) == "number" and st.price > 0 and st.market > st.price * 1.25 then
    lines[#lines + 1] = { "Market", Money(st.market) .. " " .. GREY .. "cheapest listing is a low outlier|r" }
  end

  -- trend + range. The arrow and word ride on this one line: no extra tooltip lines.
  if settings.tooltipTrend ~= false then
    local left, right
    local tr = D.Trend and D.Trend(id)
    if tr and tr.dir ~= "none" then
      local mark = TREND_MARK[tr.dir .. tr.strength] or TREND_MARK.flat
      left = mark .. " " .. tr.word
      if type(st.changePct) == "number" then left = left .. "  " .. ns.Util.Pct(st.changePct) end
    elseif type(st.changePct) == "number" then
      left = "Trend  " .. ns.Util.Pct(st.changePct)
    end
    if type(st.lo) == "number" and type(st.hi) == "number" and st.hi > 0 and st.lo ~= st.hi then
      right = "range " .. Money(st.lo) .. " " .. DASH .. " " .. Money(st.hi)
    end
    if left or right then
      lines[#lines + 1] = { left or "Trend", right }
    end

    -- verdict: needs what the VENDOR PAYS (st.vendor). With that unknown (item not cached
    -- yet, or it cannot be sold) there is no verdict; the merchant's price is never used.
    local price, vendor = st.price, st.vendor
    if type(price) == "number" and type(vendor) == "number" and vendor > 0 then
      local net = price * AH_CUT
      if vendor >= net then
        lines[#lines + 1] = { GREEN .. "Vendor it|r", GREY .. "vendor pays " .. "|r" .. Money(vendor) }
      elseif net >= vendor * VERDICT_MARGIN then
        lines[#lines + 1] = { GREEN .. "Sell on AH|r", GREY .. "vendor pays " .. "|r" .. Money(vendor) }
      end
    end
  end

  -- stack value
  if settings.tooltipStack ~= false and type(st.price) == "number" then
    local count = StackCount(tooltip)
    if count and count > 1 then
      lines[#lines + 1] = { "Stack x" .. math.floor(count), Money(st.price * count) .. " " .. GREY .. "on AH|r" }
    end
  end

  -- board signals
  if settings.tooltipSignal ~= false and ns.Data.Signals then
    local sig = ns.Data.Signals(id)
    if type(sig) == "table" then
      for i = 1, math.min(#sig, MAX_SIGNALS) do
        local s = sig[i]
        if type(s) == "table" and type(s.text) == "string" then
          lines[#lines + 1] = { (TONE_COLOR[s.tone] or GREY) .. s.text .. "|r" }
        end
      end
    end
  end

  -- watch state
  local wl = WatchLine(id)
  if wl then lines[#lines + 1] = { WHITE .. wl .. "|r" } end

  -- staleness
  if type(st.age) == "number" and st.age > STALE_DAYS then
    lines[#lines + 1] = { GREY .. "Price is " .. math.floor(st.age) .. " days old|r" }
  end

  if #lines == 0 then return end

  tooltip:AddLine(HEADER)
  for i = 1, #lines do
    local l = lines[i]
    if l[2] then
      tooltip:AddDoubleLine(l[1], l[2], 1, 1, 1, 1, 1, 1)
    else
      tooltip:AddLine(l[1])
    end
  end
end

local function OnItemTooltip(tooltip, data)
  local ok = pcall(function()
    if not ns.db or not Setting("tooltip") then return end
    if not IsOurTooltip(tooltip) then return end
    if type(data) ~= "table" or seen[data] then return end
    local id = tonumber(data.id)
    if not id and type(data.hyperlink) == "string" then
      id = tonumber(data.hyperlink:match("item:(%d+)"))
    end
    if not id or id <= 0 then return end
    seen[data] = true
    Decorate(tooltip, id)
  end)
  return ok
end

local function Install()
  if installed then return end
  if not (TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
          and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item ~= nil) then
    return -- no tooltip processor on this client: the feature simply stays off
  end
  installed = pcall(TooltipDataProcessor.AddTooltipPostCall, Enum.TooltipDataType.Item, OnItemTooltip)
end

ns.On("DB_READY", Install)
