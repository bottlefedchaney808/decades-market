function decades_bookeeper.Debug.IsOn()
  return decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.DEBUG)
end

function decades_bookeeper.Debug.Toggle()
  decades_bookeeper.Config.Set(decades_bookeeper.Config.Options.DEBUG,
    not decades_bookeeper.Config.Get(decades_bookeeper.Config.Options.DEBUG))
end

function decades_bookeeper.Debug.Message(message, ...)
  if decades_bookeeper.Debug.IsOn() then
    print(GREEN_FONT_COLOR:WrapTextInColorCode(message), ...)
  end
end
