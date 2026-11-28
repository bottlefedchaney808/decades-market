decades_bookeeperReputationMonitorMixin = {}

local REP_INCREASED_PATTERNS = {
  decades_bookeeper.Utilities.GetChatPattern(FACTION_STANDING_INCREASED),
  FACTION_STANDING_INCREASED_ACCOUNT_WIDE and decades_bookeeper.Utilities.GetChatPattern(FACTION_STANDING_INCREASED_ACCOUNT_WIDE),
}
local REP_DECREASED_PATTERNS = {
  decades_bookeeper.Utilities.GetChatPattern(FACTION_STANDING_DECREASED),
  FACTION_STANDING_DECREASED_ACCOUNT_WIDE and decades_bookeeper.Utilities.GetChatPattern(FACTION_STANDING_DECREASED_ACCOUNT_WIDE),
}

function decades_bookeeperReputationMonitorMixin:OnLoad()
  self.reportKey = nil
  self.logged = {}
  self.recentNotLogged = {}

  FrameUtil.RegisterFrameForEvents(self, {
    "CHAT_MSG_COMBAT_FACTION_CHANGE",
  })
end

function decades_bookeeperReputationMonitorMixin:OnEvent(eventName, ...)
  if eventName == "CHAT_MSG_COMBAT_FACTION_CHANGE" then
    local text = ...

    if issecretvalue and issecretvalue(text) then
      return
    end

    if self.reportKey == nil then
      table.insert(self.recentNotLogged, {
        time = GetTime(),
        text = text,
      })
      self:ClearOldRecents()
      decades_bookeeper.Debug.Message("reputation recents", text)
      return
    end

    self:ProcessText(text)
  end
end

function decades_bookeeperReputationMonitorMixin:ClearOldRecents()
  local time = GetTime()
  while self.recentNotLogged[1] and (time - self.recentNotLogged[1].time) > decades_bookeeper.Constants.EARLY_REPUTATION_DELAY do
    table.remove(self.recentNotLogged, 1)
  end
end

function decades_bookeeperReputationMonitorMixin:ProcessText(text)
  decades_bookeeper.Debug.Message("reputation change", text)

  local factionName, amount
  for _, pattern in ipairs(REP_INCREASED_PATTERNS) do
    factionName, amount = text:match(pattern)
    if factionName then
      break
    end
  end
  local multiplier = 1
  if factionName == nil or amount == nil then
    for _, pattern in ipairs(REP_DECREASED_PATTERNS) do
      factionName, amount = text:match(pattern)
      if factionName then
        break
      end
    end
    multiplier = -1
  end

  if factionName == nil or amount == nil then
    return
  end

  amount = decades_bookeeper.Utilities.CleanNumberString(amount)
  if amount == nil then
    return
  end
  amount = amount * multiplier

  local entry = {
    reputationChange = amount,
  }

  local factionID = decades_bookeeper.Utilities.GetFactionID(factionName)

  if factionID ~= nil then
    entry.factionID = factionID
  else
    entry.factionName = factionName
  end

  self.logged[self.reportKey] = self.logged[self.reportKey] or {}
  table.insert(self.logged[self.reportKey], entry)
  decades_bookeeper.Debug.Message("reputation recorded", self.reportKey, factionName, factionID, amount)
end

function decades_bookeeperReputationMonitorMixin:SetReportKey(reportKey, importRecents)
  self.reportKey = reportKey

  if importRecents then
    self:ClearOldRecents()
    for _, recent in ipairs(self.recentNotLogged) do
      self:ProcessText(recent.text)
    end
  end
  self.recentNotLogged = {}
end

function decades_bookeeperReputationMonitorMixin:ClearByKey(reportKey)
  self.logged[reportKey] = nil
  self.reportKey = nil
end

function decades_bookeeperReputationMonitorMixin:GetByKey(reportKey)
  return self.logged[reportKey] or {}
end
