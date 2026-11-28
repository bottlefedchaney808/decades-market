-- New entries go into the current store first; then Decades Market hears about them (it used to be
-- Auctionator's event bus). Decades Market is optional: without it the records are still kept, and a
-- failure on its side can never break the monitor that called us.
local function NotifyDecadesMarket(newEntries)
  local api = rawget(_G, "DecadesMarketAPI")
  if type(api) == "table" and type(api.BooksChanged) == "function" then
    local ok, err = pcall(api.BooksChanged, newEntries)
    if not ok then
      decades_bookeeper.Debug.Message("Decades Market notify failed", tostring(err))
    end
  end
end

function decades_bookeeper.AddToLogs(newEntries)
  decades_bookeeper.Archiving.AutogenerateStore()

  for key, list in pairs(newEntries) do
    for _, value in ipairs(list) do
      table.insert(decades_bookeeper.State.Logs[key], value)
    end
  end

  NotifyDecadesMarket(newEntries)
end
