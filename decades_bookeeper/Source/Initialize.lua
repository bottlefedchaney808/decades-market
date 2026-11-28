local function SetupMonitors()
  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_AUCTION_HOUSE) then
    CreateFrame("Frame", "JNRAuctionMailMonitor", nil, "decades_bookeeperAuctionMailMonitorTemplate")
    CreateFrame("Frame", "JNRAuctionPostingMonitor", nil, "decades_bookeeperAuctionPostingMonitorTemplate")
  else
    decades_bookeeper.Debug.Message("AH monitoring disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_VENDORING) then
    CreateFrame("Frame", "JNRVendorItemsMonitor", nil, "decades_bookeeperVendorItemsMonitorTemplate")
    CreateFrame("Frame", "JNRVendorRepairsMonitor", nil, "decades_bookeeperVendorRepairsMonitorTemplate")
    CreateFrame("Frame", "JNRTaxisMonitor", nil, "decades_bookeeperTaxisMonitorTemplate")
    CreateFrame("Frame", "JNRTrainingCostsMonitor", nil, "decades_bookeeperTrainingCostsMonitorTemplate")
  else
    decades_bookeeper.Debug.Message("vendor monitoring disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_CRAFTING_ORDERS) then
    if not decades_bookeeper.Constants.IsClassic then
      CreateFrame("Frame", "JNRCraftingOrderPlacingMonitor", nil, "decades_bookeeperCraftingOrderPlacingMonitorTemplate")
      CreateFrame("Frame", "JNRCraftingOrderFulfillingMonitor", nil, "decades_bookeeperCraftingOrderFulfillingMonitorTemplate")
      CreateFrame("Frame", "JNRCraftingOrderMailMonitor", nil, "decades_bookeeperCraftingOrderMailMonitorTemplate")
    end
  else
    decades_bookeeper.Debug.Message("crafting orders monitoring disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_QUESTING) then
    local repMonitor = CreateFrame("Frame", "JNRReputationMonitor", nil, "decades_bookeeperReputationMonitorTemplate")
    if decades_bookeeper.Constants.IsClassic then
      CreateFrame("Frame", "JNRQuestsMonitor", nil, "decades_bookeeperQuestsClassicMonitorTemplate")
    else
      CreateFrame("Frame", "JNRQuestsMonitor", nil, "decades_bookeeperQuestsMainlineMonitorTemplate")
    end
    JNRQuestsMonitor:SetReputationMonitor(repMonitor)
  else
    decades_bookeeper.Debug.Message("quest monitoring disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_TRADING_POST) then
    if not decades_bookeeper.Constants.IsClassic then
      CreateFrame("Frame", "JNRTradingPostMonitor", nil, "decades_bookeeperTradingPostMonitorTemplate")
    end
  else
    decades_bookeeper.Debug.Message("trading post monitor disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_LOOTING) then
    CreateFrame("Frame", "JNRLootContainersMonitor", nil, "decades_bookeeperLootContainersMonitorTemplate")
    if not decades_bookeeper.Constants.IsClassic then
      CreateFrame("Frame", "JNRLootRightClickToOpenMonitor", nil, "decades_bookeeperLootRightClickToOpenMonitorTemplate")
    end
  else
    decades_bookeeper.Debug.Message("looting monitor disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_WOW_TOKENS) then
    if C_WowTokenPublic.GetCommerceSystemStatus() then
      CreateFrame("Frame", "JNRWoWTokensMonitor", nil, "decades_bookeeperWoWTokensMonitorTemplate")
    end
  else
    decades_bookeeper.Debug.Message("wow token monitor disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_BASIC_MAIL) then
    CreateFrame("Frame", "JNRBasicMailSendMonitor", nil, "decades_bookeeperBasicMailSendMonitorTemplate")
    CreateFrame("Frame", "JNRBasicMailReceiveMonitor", nil, "decades_bookeeperBasicMailReceiveMonitorTemplate")
  else
    decades_bookeeper.Debug.Message("basic mail monitor disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_TRADES) then
    CreateFrame("Frame", "JNRTradesMonitor", nil, "decades_bookeeperTradesMonitorTemplate")
  else
    decades_bookeeper.Debug.Message("trades monitor disabled")
  end

  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.MONITOR_MISSION_TABLES) then
    if not decades_bookeeper.Constants.IsClassic then
      CreateFrame("Frame", "JNRMissionTablesMonitor", nil, "decades_bookeeperMissionTablesMonitorTemplate")
    end
  else
    decades_bookeeper.Debug.Message("mission tables monitor disabled")
  end
end

local function InitializeBase()
  decades_bookeeper.Config.InitializeData()

  decades_bookeeper.Archiving.Initialize()

  local GetAddOnMetadata = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
  decades_bookeeper.State.CurrentVersion = GetAddOnMetadata("decades_bookeeper", "Version")

  decades_bookeeper.SlashCmd.Initialize()
end

local function InitializeMonitoring()
  local faction = UnitFactionGroup("player")
  local realm = RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() and decades_bookeeper.Utilities.GetRegionalRulesetName() or GetRealmName()
  decades_bookeeper.State.Source = {
    realm = realm,
    character = GetUnitName("player"),
    faction = faction,
  }

  SetupMonitors()
end

local CORE_EVENTS = {
  "ADDON_LOADED",
  "PLAYER_ENTERING_WORLD",
}
local coreFrame = CreateFrame("Frame")

FrameUtil.RegisterFrameForEvents(coreFrame, CORE_EVENTS)
coreFrame:SetScript("OnEvent", function(self, eventName, name)
  if eventName == "ADDON_LOADED" and name == "decades_bookeeper" then
    self:UnregisterEvent("ADDON_LOADED")
    InitializeBase()
  elseif eventName == "PLAYER_ENTERING_WORLD" then
    self:UnregisterEvent("PLAYER_ENTERING_WORLD")
    InitializeMonitoring()
  end
end)
