decades_bookeeperTaxisMonitorMixin = {}

local TAXI_EVENTS = {
  "PLAYER_INTERACTION_MANAGER_FRAME_HIDE"
}

function decades_bookeeperTaxisMonitorMixin:OnLoad()
  FrameUtil.RegisterFrameForEvents(self, TAXI_EVENTS)

  hooksecurefunc("TakeTaxiNode", function(slot)
    if NumTaxiNodes() == 0 or TaxiNodeGetType(slot) ~= "REACHABLE" then
      decades_bookeeper.Debug.Message("taxi unreachable/closed")
      return
    end

    local cost = TaxiNodeCost(slot)
    if GetMoney() < cost then
      decades_bookeeper.Debug.Message("taxi unaffordable")
      return
    end

    local target = TaxiNodeName(slot)
    local origin = ""
    for i = 1, NumTaxiNodes() do
      if TaxiNodeGetType(i) == "CURRENT" then
        origin = TaxiNodeName(i)
        break
      end
    end

    local map = GetTaxiMapID()

    local zone = ""
    if map then
      local mapInfo = C_Map.GetMapInfo(map)
      if mapInfo then
        zone = mapInfo.name
      end
    end

    self.pending = {
      money = cost,
      target = target,
      origin = origin,
      map = map,
      zone = zone,
      source = decades_bookeeper.State.Source,
    }
  end)
end

function decades_bookeeperTaxisMonitorMixin:OnTaxiHide()
  if self.pending == nil then
    return
  end
  self.pending.time = time()

  decades_bookeeper.AddToLogs({ Taxis = {
    self.pending
  }})
  self.pending = nil
end

function decades_bookeeperTaxisMonitorMixin:OnEvent(eventName, ...)
  if eventName == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
    local showType = ...
    if showType == Enum.PlayerInteractionType.TaxiNode then
      self:OnTaxiHide()
    end
  end
end
