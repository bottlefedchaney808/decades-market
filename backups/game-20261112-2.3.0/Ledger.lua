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
      local id, qty, total = tonumber(info.itemKey.itemID), tonumber(info.quantity) or 1, tonumber(info.buyoutAmount)
      if id and id > 0 and info.auctionID then
        list[#list + 1] = { auctionID = info.auctionID, id = id, quantity = math.max(1, qty),
                            unit = (total and total > 0) and math.floor(total / math.max(1, qty)) or nil,
                            sold = (info.status == 1) }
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
  for _, a in ipairs(list) do
    current[a.auctionID] = a
    if not L.active[a.auctionID] then
      L.active[a.auctionID] = true
      -- the first list we ever see is a baseline: those auctions were posted at times we do not know
      if L.baselined and a.unit then
        L.posts[#L.posts + 1] = { id = a.id, price = a.unit, quantity = a.quantity, time = now,
                                  auctionID = a.auctionID, state = a.sold and "sold" or "active" }
        changed = true
      end
    end
    if a.sold then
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
