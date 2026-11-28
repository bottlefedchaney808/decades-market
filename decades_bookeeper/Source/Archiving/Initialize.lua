-- Invoices/Posting/etc. data is separated into stores inside an Archivist
-- instance.
--
-- Each store covers the period of a month (configured by
-- decades_bookeeper.Constants.ARCHIVE_INTERVAL), and includes all the
-- Invoices/Posting/etc. entries for that month, stored in the
-- Invoices/Posting/etc. keys, which contain ordered arrays by time ascending of
-- the entries.
--
-- Usage of Archivist is best explained by reading the Github documentation
-- https://github.com/emptyrivers/Archivist
local Archivist = select(2, ...).Archivist

function decades_bookeeper.Archiving.InitializeStore(store)
  if store.Version == 1 or store.Version == 2 then
    store.Version = 3
    store.Fulfilling = {}
  end

  if store.Version == 3 then
    store.Version = 4
    store.CraftingOrdersPlaced = {}
  end

  if store.Version == 4 then
    store.Version = 5
    store.Questing = {}
  end

  if store.Version == 5 then
    store.Version = 6
    store.TradingPostVendoring = {}
  end

  if store.Version == 6 then
    store.Version = 7
    store.LootContainers = {}
  end

  if store.Version == 7 then
    store.Version = 8
    store.WoWTokens = {}
  end

  if store.Version == 8 then
    store.Version = 9
    store.VendorRepairs = {}
  end

  if store.Version == 9 then
    store.Version = 10
    store.Taxis = {}
  end

  if store.Version == 10 then
    store.Version = 11
    store.CraftingOrdersFailed = {}
    store.CraftingOrdersSucceeded = {}
  end

  if store.Version == 11 and store.CraftingOrdersFailed == nil then
    store.CraftingOrdersFailed = {}
  end
  if store.Version == 11 and store.CraftingOrdersSucceeded == nil then
    store.CraftingOrdersSucceeded = {}
  end

  if store.Version == 11 then
    store.Version = 12
    store.BasicMailSent = {}
    store.BasicMailReceived = {}
  end

  if store.Version == 12 then
    store.Version = 13
    store.Trades = {}
  end

  if store.Version == 13 then
    store.Version = 14
    store.TrainingCosts = {}
  end

  if store.Version == 14 then
    store.Version = 15
    store.MissionTables = {}
  end

  if store.Version ~= 15 then
    store.Version = 15
    store.Invoices = {}
    store.Posting = {}
    store.Failures = {}
    store.Vendoring = {}
    store.Fulfilling = {}
    store.CraftingOrdersPlaced = {}
    store.CraftingOrdersFailed = {}
    store.CraftingOrdersSucceeded = {}
    store.Questing = {}
    store.TradingPostVendoring = {}
    store.LootContainers = {}
    store.WoWTokens = {}
    store.VendorRepairs = {}
    store.Taxis = {}
    store.BasicMailSent = {}
    store.BasicMailReceived = {}
    store.Trades = {}
    store.TrainingCosts = {}
    store.MissionTables = {}
  end
end

function decades_bookeeper.Archiving.Initialize()
  decades_bookeeper_ARCHIVE = decades_bookeeper_ARCHIVE or {}
  decades_bookeeper_ARCHIVE.internalVersion = 1
  local archive = Archivist:Initialize(decades_bookeeper_ARCHIVE)

  -- Upgrade from the old storage format (plain tables with lots of keys)
  -- This can be removed if _all_ users have been converted (2021-07-24).
  if decades_bookeeper_LOGS then
    decades_bookeeper.Archiving.Convert2021TablesToStores(decades_bookeeper_LOGS, archive)
    decades_bookeeper_LOGS = nil
  end

  decades_bookeeper.State.Archive = archive

  -- Create a store if there aren't any already
  if decades_bookeeper_ARCHIVE_TIMES == nil or #decades_bookeeper_ARCHIVE_TIMES == 0 then
    decades_bookeeper_ARCHIVE_TIMES = {}
    decades_bookeeper.Archiving.MakeNewStore()
  end

  decades_bookeeper.Archiving.SetState()
end

function decades_bookeeper.Archiving.MakeNewStore()
  local storeTime = time()
  local currentStore = decades_bookeeper.Constants.STORE_PREFIX .. storeTime

  decades_bookeeper.State.Archive:Create("SometimesLocked", currentStore)
  table.insert(decades_bookeeper_ARCHIVE_TIMES, storeTime)
end

function decades_bookeeper.Archiving.CloseLastStore()
  decades_bookeeper.State.Archive:Create("SometimesLocked", currentStore)
  local storeTime = decades_bookeeper_ARCHIVE_TIMES[#decades_bookeeper_ARCHIVE_TIMES]

  if storeTime then
    local currentStore = decades_bookeeper.Constants.STORE_PREFIX .. storeTime
    decades_bookeeper.State.Archive:Close("SometimesLocked", currentStore)
  end
end

function decades_bookeeper.Archiving.SetState()
  local storeTime = decades_bookeeper_ARCHIVE_TIMES[#decades_bookeeper_ARCHIVE_TIMES]
  local currentStore = decades_bookeeper.Constants.STORE_PREFIX .. storeTime

  decades_bookeeper.State.Logs = decades_bookeeper.State.Archive:Open("SometimesLocked", currentStore)
  decades_bookeeper.Archiving.InitializeStore(decades_bookeeper.State.Logs)
  decades_bookeeper.State.MinTimeLoaded = time()
end

function decades_bookeeper.Archiving.AutogenerateStore()
  local count = 0
  for key, list in pairs(decades_bookeeper.State.Logs) do
    if type(list) == "table" then
      count = count + #list
    end
  end
  if count >= decades_bookeeper.Constants.STORE_SIZE_LIMIT then
    decades_bookeeper.Debug.Message("Generating new store", count)
    decades_bookeeper.Archiving.CloseLastStore()
    decades_bookeeper.Archiving.MakeNewStore()
    decades_bookeeper.Archiving.SetState()
  end
end
