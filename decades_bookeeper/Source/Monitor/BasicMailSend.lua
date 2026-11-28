decades_bookeeperBasicMailSendMonitorMixin = {}

local CHECK_EVENTS = {
  "MAIL_SEND_SUCCESS",
  "MAIL_FAILED",
}

function decades_bookeeperBasicMailSendMonitorMixin:OnLoad()
  hooksecurefunc("SendMail", function(recipient, subject, body)
    if self.result then
      return
    end

    self:StartListening()

    local money = GetSendMailMoney()

    self.result = {
      recipient = recipient,
      subject = subject,
      text = body,

      cod = GetSendMailCOD(),
      money = money,
      sendCost = GetSendMailPrice() - money,
      items = {},

      source = decades_bookeeper.State.Source
    }

    for index = 1, ATTACHMENTS_MAX_SEND do
      local itemLink = GetSendMailItemLink(index)
      if itemLink ~= nil then
        local quantity = select(4, GetSendMailItem(index))
        table.insert(self.result.items, {
          itemLink = itemLink,
          quantity = quantity,
        })
      end
    end
  end)
end

function decades_bookeeperBasicMailSendMonitorMixin:StartListening()
  FrameUtil.RegisterFrameForEvents(self, CHECK_EVENTS)
end

function decades_bookeeperBasicMailSendMonitorMixin:StopListening()
  FrameUtil.UnregisterFrameForEvents(self, CHECK_EVENTS)
  self.result = nil
end

function decades_bookeeperBasicMailSendMonitorMixin:OnEvent(eventName, ...)
  if eventName == "MAIL_FAILED" then
    self:StopListening()
  elseif eventName == "MAIL_SEND_SUCCESS" then
    assert(self.result)

    self.result.time = time()

    decades_bookeeper.AddToLogs({BasicMailSent = { self.result } })

    self:StopListening()
  end
end
