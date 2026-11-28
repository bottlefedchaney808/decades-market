decades_bookeeper.SlashCmd = {}

function decades_bookeeper.SlashCmd.Initialize()
  SlashCmdList["decades_bookeeper"] = decades_bookeeper.SlashCmd.Handler
  SLASH_decades_bookeeper1 = "/decades_bookeeper"
  SLASH_decades_bookeeper2 = "/bookkeeper"
  -- /jnr is Journalator's; it is not claimed here so both can be installed.

  -- The records are shown by Decades Market's Books page (/dm books).
  decades_bookeeper.ToggleView = function()
    local api = rawget(_G, "DecadesMarketAPI")
    if type(api) == "table" and type(api.ShowBooks) == "function" then
      api.ShowBooks()
    else
      decades_bookeeper.Utilities.Message("Decades Market is not loaded. Its Books page (/dm books) shows these records.")
    end
  end
end

local INVALID_OPTION_VALUE = "Wrong config value type %s (required %s)"
function decades_bookeeper.SlashCmd.Config(optionName, value1, ...)
  if optionName == nil then
    decades_bookeeper.Utilities.Message("No config option name supplied")
    for _, name in pairs(decades_bookeeper.Config.Options) do
      decades_bookeeper.Utilities.Message(name .. ": " .. tostring(decades_bookeeper.Config.Get(name)))
    end
    return
  end

  local currentValue = decades_bookeeper.Config.Get(optionName)
  if currentValue == nil then
    decades_bookeeper.Utilities.Message("Unknown config: " .. optionName)
    return
  end

  if value1 == nil then
    decades_bookeeper.Utilities.Message("Config " .. optionName .. ": " .. tostring(currentValue))
    return
  end

  if type(currentValue) == "boolean" then
    if value1 ~= "true" and value1 ~= "false" then
      decades_bookeeper.Utilities.Message(INVALID_OPTION_VALUE:format(type(value1), type(currentValue)))
      return
    end
    decades_bookeeper.Config.Set(optionName, value1 == "true")
  elseif type(currentValue) == "number" then
    if tonumber(value1) == nil then
      decades_bookeeper.Utilities.Message(INVALID_OPTION_VALUE:format(type(value1), type(currentValue)))
      return
    end
    decades_bookeeper.Config.Set(optionName, tonumber(value1))
  elseif type(currentValue) == "string" then
    decades_bookeeper.Config.Set(optionName, strjoin(" ", value1, ...))
  else
    decades_bookeeper.Utilities.Message("Unable to edit option type " .. type(currentValue))
    return
  end
  decades_bookeeper.Utilities.Message("Now set " .. optionName .. ": " .. tostring(decades_bookeeper.Config.Get(optionName)))
end

function decades_bookeeper.SlashCmd.Version()
  decades_bookeeper.Utilities.Message(
    BLUE_FONT_COLOR:WrapTextInColorCode("Version: ") .. C_AddOns.GetAddOnMetadata("decades_bookeeper", "Version") ..
    LIGHTGRAY_FONT_COLOR:WrapTextInColorCode(", " .. date() .. ", ") ..
    BLUE_FONT_COLOR:WrapTextInColorCode("WoW: ") .. select(4, GetBuildInfo())
  )
end

function decades_bookeeper.SlashCmd.Debug(...)
  decades_bookeeper.Config.Set(decades_bookeeper.Config.Options.DEBUG, not decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.DEBUG))
  if decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.DEBUG) then
    decades_bookeeper.Utilities.Message("Debug mode on")
  else
    decades_bookeeper.Utilities.Message("Debug mode off")
  end
end

local COMMANDS = {
  ["v"] = decades_bookeeper.SlashCmd.Version,
  ["version"] = decades_bookeeper.SlashCmd.Version,
  ["c"] = decades_bookeeper.SlashCmd.Config,
  ["config"] = decades_bookeeper.SlashCmd.Config,
  ["d"] = decades_bookeeper.SlashCmd.Debug,
  ["debug"] = decades_bookeeper.SlashCmd.Debug,
}
function decades_bookeeper.SlashCmd.Handler(input)
  if input == "" then
    if decades_bookeeper.ToggleView then
      decades_bookeeper.ToggleView()
    else
      decades_bookeeper.Utilities.Message(decades_bookeeper_L_DISPLAY_DISABLED)
    end
    return
  end

  local split = {strsplit("\a", (input:gsub("%s+","\a")))}

  local root = split[1]
  if COMMANDS[root] ~= nil then
    table.remove(split, 1)
    COMMANDS[root](unpack(split))
  else
    decades_bookeeper.Utilities.Message("Unknown command '" .. root .. "'")
  end
end
