local build = select(4, GetBuildInfo())

decades_bookeeper.Constants = {
  LINK_INTERVAL = 7 * 24 * 60 * 60,

  STORE_SIZE_LIMIT = 1500,
  STORE_PREFIX = "Logs-",

  QUEST_REWARD_DELAY = 2,
  EARLY_REPUTATION_DELAY = 2,

  PET_CAGE_ID = 82800,
  IsRetail = WOW_PROJECT_ID == WOW_PROJECT_MAINLINE,
  IsForever = build >= 16000 and build < 20000,
}

decades_bookeeper.Constants.IsClassic = not decades_bookeeper.Constants.IsRetail and not decades_bookeeper.Constants.IsForever

local SECONDS_IN_A_MONTH = 30 * 24 * 60 * 60
decades_bookeeper.Constants.TimePeriods = {
  Month = SECONDS_IN_A_MONTH,
  Text = {
    decades_bookeeper_L_ALL_TIME,
    decades_bookeeper_L_LAST_YEAR,
    decades_bookeeper_L_LAST_6_MONTHS,
    decades_bookeeper_L_LAST_3_MONTHS,
    decades_bookeeper_L_LAST_MONTH,
    decades_bookeeper_L_LAST_WEEK,
    decades_bookeeper_L_LAST_DAY,
    decades_bookeeper_L_LAST_HOUR,
  },
  Values = {
    0,
    SECONDS_IN_A_MONTH * 12,
    SECONDS_IN_A_MONTH * 6,
    SECONDS_IN_A_MONTH * 3,
    SECONDS_IN_A_MONTH,
    7 * 24 * 60 * 60,
    24 * 60 * 60,
    60 * 60,
  }
}

decades_bookeeper.Constants.TabLayout = {
  {
    name = decades_bookeeper_L_SUMMARY, displayMode="Summary",
    children = {
      {name = decades_bookeeper_L_BY_TYPE, displayMode="ByType"},
      {name = decades_bookeeper_L_BY_CHARACTER, displayMode="ByCharacter"},
      {name = decades_bookeeper_L_BY_DAY, displayMode="ByDay"},
    }
  },
  {
    name = decades_bookeeper_L_AUCTION_HOUSE, displayMode="AuctionHouse",
    children = {
      {name = decades_bookeeper_L_INVOICES, displayMode="Invoices"},
      {name = decades_bookeeper_L_POSTING, displayMode="Posting"},
      {name = decades_bookeeper_L_SALE_RATES, displayMode="SaleRates"},
      {name = decades_bookeeper_L_FAILURES, displayMode="Failures"},
      {name = decades_bookeeper_L_WOW_TOKENS, displayMode="WoWTokens", notClassic = true},
    }
  },
  {
    name = decades_bookeeper_L_VENDORS, displayMode="Vendors",
    children = {
      {name = decades_bookeeper_L_ITEMS, displayMode="Items"},
      {name = decades_bookeeper_L_REPAIRS, displayMode="Repairs"},
      {name = decades_bookeeper_L_TAXIS, displayMode="Taxis"},
      {name = decades_bookeeper_L_TRAINERS, displayMode="TrainingCosts"},
      {name = decades_bookeeper_L_TRADING_POST, displayMode="TradingPost", notClassic = true},
    }
  },
  {
    name = decades_bookeeper_L_CRAFTING_ORDERS, displayMode="CraftingOrders",
    notClassic = true,
    children = {
      {name = decades_bookeeper_L_FULFILLING, displayMode="Fulfilling"},
      {name = decades_bookeeper_L_PLACING, displayMode="Placing"},
      {name = decades_bookeeper_L_SUCCESSES, displayMode="Succeeded"},
      {name = decades_bookeeper_L_FAILURES, displayMode="Failured"},
    }
  },
  {
    name = decades_bookeeper_L_QUESTING, displayMode="Questing",
    children = {
      {name = decades_bookeeper_L_BY_SOURCE, displayMode="ByQuest"},
      {name = decades_bookeeper_L_BY_ITEM, displayMode="ByItem"},
    }
  },
  {
    name = decades_bookeeper_L_LOOTING, displayMode="Looting",
    children = {
      {name = decades_bookeeper_L_BY_SOURCE, displayMode="BySource"},
      {name = decades_bookeeper_L_BY_ITEM, displayMode="ByItem"},
    }
  },
  {
    name = decades_bookeeper_L_MAIL, displayMode="BasicMail",
    children = {
      {name = decades_bookeeper_L_SENT, displayMode="Sent"},
      {name = decades_bookeeper_L_RECEIVED, displayMode="Received"},
    }
  },
  {
    name = decades_bookeeper_L_TRADES, displayMode="Trades",
  },
  {
    name = decades_bookeeper_L_decades_bookeeper, displayMode="Info",
  },
}

if decades_bookeeper.Constants.IsClassic then
  -- Include keyring bag
  decades_bookeeper.Constants.BagIDs = {-2, 0, 1, 2, 3, 4}
else
  decades_bookeeper.Constants.BagIDs = {0, 1, 2, 3, 4, 5}
end

decades_bookeeper.Constants.EquipmentSlotCap = 19

decades_bookeeper.Constants.MissionTableTypes = {
  Draenor = 1,
  Legion = 2,
  BattleForAzeroth = 3,
  Shadowlands = 4,
}
