decades_bookeeperAuctionPostingMonitorMixin = {}

local function GetContainerItemLink(location)
  return C_Container.GetContainerItemInfo(location:GetBagAndSlot()).hyperlink
end

function decades_bookeeperAuctionPostingMonitorMixin:OnLoad()
  -- The modern auction house only (Forever, retail). The legacy-client branch used Auctionator's
  -- AuctionCreated event; Decades Market (the dependency now) runs on Forever, where these hooks see every
  -- post, its own included.
  if not (C_AuctionHouse and C_AuctionHouse.PostItem and C_AuctionHouse.PostCommodity) then
    decades_bookeeper.Debug.Message("decades_bookeeperAuctionPostingMonitor: no C_AuctionHouse posting API")
    return
  end
  do
    hooksecurefunc(C_AuctionHouse, "PostItem", function(location, duration, quantity, bid, buyout)
      local link = GetContainerItemLink(location)
      local deposit = C_AuctionHouse.CalculateItemDeposit(location, duration, quantity)

      decades_bookeeper.Debug.Message("decades_bookeeperAuctionPostingMonitor: Blizzard post item hook", link)

      decades_bookeeper.AddToLogs({ Posting = {
        {
        itemName = C_Item.GetItemName(location),
        buyout = buyout,
        bid = bid,
        count = quantity,
        deposit = deposit,
        time = time(),
        itemLink = link,
        source = decades_bookeeper.State.Source,
        }
      }})
    end)
    hooksecurefunc(C_AuctionHouse, "PostCommodity", function(location, duration, quantity, unitPrice)
      local link = GetContainerItemLink(location)
      local itemID = C_Item.GetItemInfoInstant(link)
      local deposit = C_AuctionHouse.CalculateCommodityDeposit(itemID, duration, quantity)

      decades_bookeeper.Debug.Message("decades_bookeeperAuctionPostingMonitor: Blizzard post commodity hook", link)

      decades_bookeeper.AddToLogs({ Posting = {
        {
          itemName = C_Item.GetItemName(location),
          buyout = unitPrice,
          bid = nil,
          count = quantity,
          deposit = deposit,
          time = time(),
          itemLink = link,
          source = decades_bookeeper.State.Source,
        }
      }})
    end)
  end
end
