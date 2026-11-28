decades_bookeeper.Config.Options = {
  TOOLTIP_SALE_RATE = "tooltip_sale_rate",
  TOOLTIP_SUCCESSES = "tooltip_successes",
  TOOLTIP_FAILURES = "tooltip_failures",
  TOOLTIP_LAST_SOLD = "tooltip_last_sold",
  TOOLTIP_LAST_BOUGHT = "tooltip_last_bought",
  TOOLTIP_BOUGHT_STATS = "tooltip_bought_stats",
  TOOLTIP_SOLD_STATS = "tooltip_sold_stats",

  VENDORING_GROUP_JUNK = "vendoring_group_junk",
  MINIMAP_ICON = "minimap_icon",

  SHOW_DETAILED_STATUS = "show_detailed_status",
  
  MONITOR_AUCTION_HOUSE = "monitor_auction_house",
  MONITOR_VENDORING = "monitor_vendoring",
  MONITOR_CRAFTING_ORDERS = "monitor_crafting_orders",
  MONITOR_TRADING_POST = "monitor_trading_post",
  MONITOR_QUESTING = "monitor_questing",
  MONITOR_LOOTING = "monitor_looting",
  MONITOR_WOW_TOKENS = "monitor_wow_tokens",
  MONITOR_BASIC_MAIL = "monitor_basic_mail",
  MONITOR_TRADES = "monitor_trades",
  MONITOR_MISSION_TABLES = "monitor_mission_tables",

  DEFAULT_TAB = "default_tab_4",
  DEFAULT_TIME_PERIOD = "default_time_period",

  IGNORE_TRANSFERS = "ignore_transfers",

  DEBUG = "debug",
}

decades_bookeeper.Config.Defaults = {
  [decades_bookeeper.Config.Options.TOOLTIP_SALE_RATE] = false,
  [decades_bookeeper.Config.Options.TOOLTIP_FAILURES] = false,
  [decades_bookeeper.Config.Options.TOOLTIP_SUCCESSES] = false,
  [decades_bookeeper.Config.Options.TOOLTIP_LAST_SOLD] = true,
  [decades_bookeeper.Config.Options.TOOLTIP_LAST_BOUGHT] = true,
  [decades_bookeeper.Config.Options.TOOLTIP_BOUGHT_STATS] = false,
  [decades_bookeeper.Config.Options.TOOLTIP_SOLD_STATS] = false,
  [decades_bookeeper.Config.Options.VENDORING_GROUP_JUNK] = true,
  [decades_bookeeper.Config.Options.MINIMAP_ICON] = { hide = false },
  [decades_bookeeper.Config.Options.SHOW_DETAILED_STATUS] = false,
  [decades_bookeeper.Config.Options.MONITOR_AUCTION_HOUSE] = true,
  [decades_bookeeper.Config.Options.MONITOR_VENDORING] = true,
  [decades_bookeeper.Config.Options.MONITOR_CRAFTING_ORDERS] = true,
  [decades_bookeeper.Config.Options.MONITOR_TRADING_POST] = true,
  [decades_bookeeper.Config.Options.MONITOR_QUESTING] = true,
  [decades_bookeeper.Config.Options.MONITOR_LOOTING] = true,
  [decades_bookeeper.Config.Options.MONITOR_WOW_TOKENS] = true,
  [decades_bookeeper.Config.Options.MONITOR_BASIC_MAIL] = true,
  [decades_bookeeper.Config.Options.MONITOR_TRADES] = true,
  [decades_bookeeper.Config.Options.MONITOR_MISSION_TABLES] = true,
  [decades_bookeeper.Config.Options.DEFAULT_TAB] = {root = "Summary", child = ""},
  [decades_bookeeper.Config.Options.DEFAULT_TIME_PERIOD] = decades_bookeeper.Constants.TimePeriods.Month,
  [decades_bookeeper.Config.Options.IGNORE_TRANSFERS] = {--[[{character = "Me", realm="My Realm"}]]},
  [decades_bookeeper.Config.Options.DEBUG] = false,
}

function decades_bookeeper.Config.IsValidOption(name)
  for _, option in pairs(decades_bookeeper.Config.Options) do
    if option == name then
      return true
    end
  end
  return false
end

function decades_bookeeper.Config.Create(constant, name, defaultValue)
  decades_bookeeper.Config.Options[constant] = name

  decades_bookeeper.Config.Defaults[decades_bookeeper.Config.Options[constant]] = defaultValue

  if decades_bookeeper_CONFIG ~= nil and decades_bookeeper_CONFIG[name] == nil then
    decades_bookeeper_CONFIG[name] = defaultValue
  end
end

function decades_bookeeper.Config.Set(name, value)
  if decades_bookeeper_CONFIG == nil then
    error("decades_bookeeper_CONFIG not initialized")
  elseif not decades_bookeeper.Config.IsValidOption(name) then
    error("Invalid option '" .. name .. "'")
  else
    decades_bookeeper_CONFIG[name] = value
  end
end

function decades_bookeeper.Config.Reset()
  decades_bookeeper_CONFIG = {}
  for option, value in pairs(decades_bookeeper.Config.Defaults) do
    decades_bookeeper_CONFIG[option] = value
  end
end

function decades_bookeeper.Config.InitializeData()
  if decades_bookeeper_CONFIG == nil then
    decades_bookeeper.Config.Reset()
  else
    for option, value in pairs(decades_bookeeper.Config.Defaults) do
      if decades_bookeeper_CONFIG[option] == nil then
        decades_bookeeper_CONFIG[option] = value
      end
    end
  end
end

function decades_bookeeper.Config.Get(name)
  -- This is ONLY if a config is asked for before variables are loaded
  if decades_bookeeper_CONFIG == nil then
    return decades_bookeeper.Config.Defaults[name]
  else
    return decades_bookeeper_CONFIG[name]
  end
end

function decades_bookeeper.Config.Show()
  decades_bookeeper.Utilities.Message(decades_bookeeper_L_CONFIG_UI_DISABLED)
end
