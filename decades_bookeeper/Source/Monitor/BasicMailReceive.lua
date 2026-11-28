decades_bookeeperBasicMailReceiveMonitorMixin = {}

local CHECK_EVENTS = {
  "MAIL_SUCCESS",
  "MAIL_FAILED",
}

function decades_bookeeperBasicMailReceiveMonitorMixin:OnLoad()
  hooksecurefunc("TakeInboxMoney", function(index)
    self:ProcessMail(index)
  end)
  hooksecurefunc("AutoLootMailItem", function(index)
    self:ProcessMail(index, true)
  end)
  hooksecurefunc("TakeInboxItem", function(index, itemIndex)
    self:ProcessMail(index, true)
  end)
end

function decades_bookeeperBasicMailReceiveMonitorMixin:ProcessMail(index, codRequired)
  local packageIcon, stationeryIcon, sender, subject, money, CODAmount, daysLeft, itemCount, wasRead, wasReturned, textCreated, canReply = GetInboxHeaderInfo(index)

  if not canReply then
    decades_bookeeper.Debug.Message("basic mail ignored", index)
    return
  end

  -- No cash to pick up or cod to send
  if (codRequired and CODAmount == 0) or (not codRequired and money == 0) then
    return
  end

  decades_bookeeper.Debug.Message("basic mail recieved", index)

  local bodyText, stationeryID1, stationeryID2, isTakeable, isInvoice, isConsortium = GetInboxText(index)
  self.result = {
    sender = sender,
    subject = subject,
    text = bodyText,

    cod = CODAmount,
    money = money,
    items = nil,
    
    source = decades_bookeeper.State.Source,
  }
  self:StartListening()
end

function decades_bookeeperBasicMailReceiveMonitorMixin:StartListening()
  FrameUtil.RegisterFrameForEvents(self, CHECK_EVENTS)
end

function decades_bookeeperBasicMailReceiveMonitorMixin:StopListening()
  FrameUtil.UnregisterFrameForEvents(self, CHECK_EVENTS)
  self.result = nil
end

function decades_bookeeperBasicMailReceiveMonitorMixin:OnEvent(eventName, ...)
  if eventName == "MAIL_FAILED" then
    self:StopListening()
  elseif eventName == "MAIL_SUCCESS" then
    assert(self.result)
    local data = ...
    if self.result.cod == 0 and data ~= nil then
      return
    end

    self.result.time = time()

    decades_bookeeper.AddToLogs({BasicMailReceived = { self.result } })

    self:StopListening()
  end
end
