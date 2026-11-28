decades_bookeeperVendorRepairsMonitorMixin = {}

local MERCHANT_EVENTS = {
  "PLAYER_INTERACTION_MANAGER_FRAME_HIDE"
}

local REPAIR_VALIDATION_EVENTS = {
  "GUILDBANK_UPDATE_MONEY",
  "PLAYER_MONEY",
  "CHAT_MSG_SYSTEM",
  "UPDATE_INVENTORY_DURABILITY",
}

function decades_bookeeperVendorRepairsMonitorMixin:OnLoad()
  FrameUtil.RegisterFrameForEvents(self, MERCHANT_EVENTS)

  self:RegisterRepairHandlers()
end

function decades_bookeeperVendorRepairsMonitorMixin:RegisterRepairHandlers()
  local hook = function(isGuild)
    if not CanMerchantRepair() or isGuild then
      return
    end

    self.repairBill = GetRepairAllCost()

    if self.repairBill == 0 then
      return
    end

    self.seenPlayerMoneyTransfer = false

    FrameUtil.RegisterFrameForEvents(self, REPAIR_VALIDATION_EVENTS)

    decades_bookeeper.Debug.Message("repair hook", GetMoneyString(self.repairBill))
  end
  hooksecurefunc("RepairAllItems", hook)

  EventUtil.ContinueOnAddOnLoaded("ElvUI", function()
    local E, L, V, P, G = unpack(ElvUI)
    local M = E:GetModule('Misc')
    hooksecurefunc(M, "AttemptAutoRepair", function(_, playerOverride)
      local defaultRepairType = E.db.general.autoRepair
      local cost = GetRepairAllCost()
      local useGuild = not playerOverride and defaultRepairType == 'GUILD' and IsInGuild() and CanGuildBankRepair() and cost <= GetGuildBankWithdrawMoney()
      hook(useGuild)
    end)
  end)
end

function decades_bookeeperVendorRepairsMonitorMixin:EndRepair()
  FrameUtil.UnregisterFrameForEvents(self, REPAIR_VALIDATION_EVENTS)
  self.seenPlayerMoneyTransfer = false
  self.repairBill = 0
end

function decades_bookeeperVendorRepairsMonitorMixin:OnMerchantHide()
  self:EndRepair()
end

function decades_bookeeperVendorRepairsMonitorMixin:OnEvent(eventName, ...)
  if eventName == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
    local hideType = ...
    if hideType == Enum.PlayerInteractionType.Merchant then
      self:OnMerchantHide()
    end

  -- We listen to the guildback money events because some addons with autorepair
  -- may call the guild funded repair and the player funded repair at the same
  -- time. This way we filter out when the guild money has been used.
  elseif eventName == "GUILDBANK_UPDATE_MONEY" then
    decades_bookeeper.Debug.Message("repair guild money - stopping listening")
    self:EndRepair()

  elseif eventName == "PLAYER_MONEY" then
    self.seenPlayerMoneyTransfer = true

  elseif eventName == "CHAT_MSG_SYSTEM" then
    local message = ...
    if message == ERR_NOT_ENOUGH_MONEY then
      decades_bookeeper.Debug.Message("repair not enough money", message)
      self:EndRepair()
    end

  elseif eventName == "UPDATE_INVENTORY_DURABILITY" then
    if not self.seenPlayerMoneyTransfer then
      decades_bookeeper.Debug.Message("repair ignored no money transferred")
      return
    end

    local newBill = GetRepairAllCost()

    if newBill >= self.repairBill then
      decades_bookeeper.Debug.Message("repair ignored as bill increased/unchanged")
      self.repairBill = newBill
      return
    end

    local money = self.repairBill - newBill
    decades_bookeeper.Debug.Message("repair success", GetMoneyString(money, true))
    decades_bookeeper.AddToLogs({ VendorRepairs = {
      {
        money = money,
        time = time(),
        source = decades_bookeeper.State.Source,
      }
    }})
    self:EndRepair()
  end
end
