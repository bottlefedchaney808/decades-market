-- Ledger.lua -- two small records that used to come only from Auctionator:
--   * vendor prices, noted whenever a merchant window opens (ns.db.vendor[itemID] = copper
--     per unit, the price the merchant charges), and
--   * a ledger of your own auctions fed by OWNED_AUCTIONS_UPDATED, so auctions posted
--     through the default UI count too (ns.db.ledger[realm].posts).
--
-- Evidence (DecadesMarketProbe, build 1.60.1): MERCHANT_SHOW registers; GetMerchantNumItems,
-- GetMerchantItemID, GetMerchantItemLink and C_MerchantFrame.GetItemInfo exist and
-- GetMerchantItemInfo does not (Auctionator itself maps the table
-- {price, stackCount, numAvailable} the same way). C_AuctionHouse.GetNumOwnedAuctions /
-- GetOwnedAuctionInfo(i) (1-based) return {itemKey.itemID, quantity, buyoutAmount (the
-- whole auction's buyout), status (0 active, 1 sold), auctionID, timeLeftSeconds}.
-- NOT proven: that C_MerchantFrame.GetItemInfo is populated the moment MERCHANT_SHOW
-- fires (we read again 1.5s later), and the exact moment OWNED_AUCTIONS_UPDATED
-- delivers a complete list (we only treat a missing auction as gone when
-- HasFullOwnedAuctionResults() says the list is complete).
local ADDON, ns = ...

local Ledger = {}
ns.Ledger = Ledger

local POST_CAP = 500

-- ---------------------------------------------------------------- merchants
local function MerchantItem(i)
  local id = (type(GetMerchantItemID) == "function") and GetMerchantItemID(i) or nil
  local price, stack, avail
  if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
    local info = C_MerchantFrame.GetItemInfo(i)
    if type(info) == "table" then
      price, stack, avail = info.price, info.stackCount, info.numAvailable
    end
  elseif type(GetMerchantItemInfo) == "function" then
    local _, _, p, st, av = GetMerchantItemInfo(i)
    price, stack, avail = p, st, av
  end
  return id, price, stack, avail
end

function Ledger.RecordMerchant()
  if type(GetMerchantNumItems) ~= "function" or not ns.db then return 0 end
  local vendor = ns.db.vendor
  if type(vendor) ~= "table" then vendor = {}; ns.db.vendor = vendor end
  local n, noted = GetMerchantNumItems() or 0, 0
  for i = 1, n do
    local ok, id, price, stack, avail = pcall(MerchantItem, i)
    id = ok and tonumber(id) or nil
    if id and id > 0 then
      price, stack = tonumber(price), tonumber(stack)
      -- same rule as Auctionator: only unlimited stock and a plain gold price count
      if price and price > 0 and stack and stack > 0 and avail == -1 then
        vendor[id] = price / stack
        noted = noted + 1
      elseif price ~= nil or stack ~= nil then
        vendor[id] = nil
      end
    end
  end
  return noted
end

ns.RegisterEvent("MERCHANT_SHOW", function()
  Ledger.RecordMerchant()
  ns.After(1.5, function() Ledger.RecordMerchant() end) -- item data can lag the window opening
end)

-- ---------------------------------------------------------------- owned auctions
local function RealmLedger()
  if not ns.db then return nil end
  ns.db.ledger = ns.db.ledger or {}
  local key = ns.Util.RealmKey()
  local L = ns.db.ledger[key]
  if not L then
    L = { posts = {}, active = {}, baselined = false }
    ns.db.ledger[key] = L
  end
  L.posts = L.posts or {}
  L.active = L.active or {}
  return L
end

local function OwnedList()
  local AH = rawget(_G, "C_AuctionHouse")
  if not (type(AH) == "table" and AH.GetNumOwnedAuctions and AH.GetOwnedAuctionInfo) then return nil end
  local n = AH.GetNumOwnedAuctions()
  if type(n) ~= "number" then return nil end
  local list = {}
  for i = 1, n do
    local info = AH.GetOwnedAuctionInfo(i)
    if type(info) == "table" and type(info.itemKey) == "table" then
      local id, qty, amount = tonumber(info.itemKey.itemID), tonumber(info.quantity) or 1, tonumber(info.buyoutAmount)
      if id and id > 0 and info.auctionID then
        -- buyoutAmount: the price of ONE unit while the auction is active, the whole payment on a sold row
        -- (see I.OwnedUnit in ToolsSell.lua for the evidence)
        local sold = (info.status == 1)
        local unit
        if amount and amount > 0 then
          unit = sold and math.floor(amount / math.max(1, qty)) or amount
        end
        list[#list + 1] = { auctionID = info.auctionID, id = id, quantity = math.max(1, qty), unit = unit, sold = sold,
                            left = tonumber(info.timeLeftSeconds) }
      end
    end
  end
  return list
end

local function FindRow(L, auctionID)
  for i = #L.posts, 1, -1 do
    if L.posts[i].auctionID == auctionID then return L.posts[i] end
  end
end

function Ledger.ProcessOwned()
  local L = RealmLedger()
  if not L then return end
  local list = OwnedList()
  if not list then return end
  local now, changed = time(), false
  local current = {}
  -- a partly sold auction appears as sold rows and an active row under one auctionID: the active row first,
  -- so a sale of part of it does not mark the rest sold
  local stillActive, ordered = {}, {}
  for _, a in ipairs(list) do
    if not a.sold then stillActive[a.auctionID] = true; ordered[#ordered + 1] = a end
  end
  for _, a in ipairs(list) do if a.sold then ordered[#ordered + 1] = a end end
  list = ordered
  for _, a in ipairs(list) do
    if not current[a.auctionID] then current[a.auctionID] = a end
    if not a.sold and a.unit then
      -- rows written before 2.5.1 divided an active auction's unit price by its quantity; while the auction
      -- is still listed the house gives the right number, so put it back
      local row = FindRow(L, a.auctionID)
      if row and row.state == "active" and row.price ~= a.unit then row.price = a.unit; changed = true end
    end
    if not L.active[a.auctionID] then
      L.active[a.auctionID] = true
      -- the first list we ever see is a baseline: those auctions were posted at times we do not know
      if L.baselined and a.unit then
        L.posts[#L.posts + 1] = { id = a.id, price = a.unit, quantity = a.quantity, time = now,
                                  auctionID = a.auctionID, state = a.sold and "sold" or "active" }
        changed = true
      end
    end
    if a.sold and not stillActive[a.auctionID] then
      local row = FindRow(L, a.auctionID)
      if row and row.state ~= "sold" then row.state = "sold"; row.soldAt = now; changed = true end
    end
  end
  local AH = C_AuctionHouse
  local full = true
  if AH and AH.HasFullOwnedAuctionResults then
    local ok, v = pcall(AH.HasFullOwnedAuctionResults)
    full = ok and v == true
  end
  if full then
    for auctionID in pairs(L.active) do
      if not current[auctionID] then
        L.active[auctionID] = nil
        local row = FindRow(L, auctionID)
        if row and row.state == "active" then row.state = "gone"; changed = true end
      end
    end
  end
  L.baselined = true
  -- 2.12.0: a complete list is what we have listed now; the guild hears it (Bridge.lua, O1)
  if full and ns.Bridge and ns.Bridge.NoteOwned then
    local ok, err = pcall(ns.Bridge.NoteOwned, list)
    if not ok then ns.Fail("ledger orders", err) end
  end
  while #L.posts > POST_CAP do table.remove(L.posts, 1); changed = true end
  if changed then ns.Fire("LEDGER_CHANGED") end
end

local pendingOwned = false
ns.RegisterEvent("OWNED_AUCTIONS_UPDATED", function()
  if pendingOwned then return end
  pendingOwned = true
  ns.After(0.2, function()
    pendingOwned = false
    local ok, err = pcall(Ledger.ProcessOwned)
    if not ok then ns.Fail("ledger", err) end
  end)
end)
