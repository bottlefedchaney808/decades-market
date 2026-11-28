decades_bookeeperMissionTablesMonitorMixin = {}

function decades_bookeeperMissionTablesMonitorMixin:OnLoad()
  FrameUtil.RegisterFrameForEvents(self, {
    "GARRISON_MISSION_BONUS_ROLL_COMPLETE",
    "GARRISON_MISSION_BONUS_ROLL_LOOT",
  })
end

function decades_bookeeperMissionTablesMonitorMixin:OnEvent(eventName, ...)
  if eventName == "GARRISON_MISSION_BONUS_ROLL_COMPLETE" then
    self.missionID = ...
    self.missionName = C_Garrison.GetMissionName(self.missionID)
  elseif eventName == "GARRISON_MISSION_BONUS_ROLL_LOOT" then
    if GarrisonMissionFrame == nil and OrderHallMissionFrame == nil and CovenantMissionFrame == nil and BFAMissionFrameMissions == nil then
      return
    end

    local itemID, count = ...
    local money, itemCount = 0, 0
    if itemID == 0 then
      money = count
    else
      itemCount = count
    end

    local tableType
    if GarrisonMissionFrame:IsShown() then
      tableType = decades_bookeeper.Constants.MissionTableTypes.Draenor
    elseif OrderHallMissionFrame:IsShown() then
      tableType = decades_bookeeper.Constants.MissionTableTypes.Legion
    elseif CovenantMissionFrame:IsShown() then
      tableType = decades_bookeeper.Constants.MissionTableTypes.Shadowlands
    elseif BFAMissionFrameMissions:IsShown() then
      tableType = decades_bookeeper.Constants.MissionTableTypes.BattleForAzeroth
    end

    if count > 0 then
      decades_bookeeper.AddToLogs({ MissionTables = {
        {
          missionID = self.missionID,
          missionName = self.missionName,
          tableType = tableType,
          money = money,
          itemCount = itemCount,
          itemID = itemID,
          time = time(),
          source = decades_bookeeper.State.Source,
        }
      }})
    end
  end
end
