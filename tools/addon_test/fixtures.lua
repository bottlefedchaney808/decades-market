-- fixtures.lua -- builds a fake Auctionator (API v1 + Database.db in the real
-- entry layout) and its saved variables from a REAL dump in dumps\.
-- The real dumps carry one day per item; earlier days are synthesised with a
-- deterministic per-item random walk so history/trend code has something to chew.
local H = ...
local F = {}

local function rng(seed)
  local s = seed % 2147483647
  if s <= 0 then s = s + 2147483646 end
  return function()
    s = (s * 48271) % 2147483647
    return s / 2147483647
  end
end

local function round(x) return math.floor(x + 0.5) end

-- Parse a dump file (a Lua assignment of ZinkoMarketDump/DecadesMarketDump) in a sandbox.
function F.load_dump(src, name)
  local env = {}
  local chunk, err = load(src, "@" .. name, "t", env)
  if not chunk then error("cannot load dump " .. name .. ": " .. tostring(err)) end
  chunk()
  return env.DecadesMarketDump or env.ZinkoMarketDump or error("dump " .. name .. " has no *MarketDump table")
end

-- Returns { db =, plan =, today = , ids = sorted numeric ids }
function F.build_price_db(dump)
  local db, plan, ids = {}, {}, {}
  local today = 0
  for key, e in pairs(dump.prices or {}) do
    if type(e) == "table" and type(e.p) == "number" and type(e.t) == "number" and e.t > today then today = e.t end
  end
  H.today = today
  for key, e in pairs(dump.prices or {}) do
    if type(e) == "table" and type(e.p) == "number" then
      local id = tonumber(key)
      local dbKey = tostring(key)
      local t = e.t or today
      local entry = { m = e.p, h = {}, l = {}, a = {} }
      local rows = {}
      local shift = 0
      -- stale items: 5 and 4 days old fall outside the 3-day mover window, 3 days old is the edge
      if id and id % 17 == 0 then shift = 5 elseif id and id % 23 == 0 then shift = 4 elseif id and id % 19 == 0 then shift = 3 end
      local latestHigh = e.h or e.p
      local latestLow = e.l or latestHigh
      local latestQty = e.q or 1
      local r = rng((id or #dbKey * 7919) * 2654435 + 17)
      local span = 6 + (id or 3) % 8
      if id and id % 13 == 0 then span = 0 end -- single recorded day
      for k = 0, span do
        local day = t - k - shift
        local keep = (k == 0) or r() >= 0.25
        if keep then
          local high, low, qty
          if k == 0 then high, low, qty = latestHigh, latestLow, latestQty
          else
            local f = 1 + (r() - 0.5) * 0.4
            high = math.max(1, round(latestHigh * f))
            low = math.max(1, round(high * (0.8 + 0.2 * r())))
            qty = math.max(1, round(latestQty * (0.5 + r())))
          end
          if low > high then low = high end
          entry.h[tostring(day)] = high
          if low < high then entry.l[tostring(day)] = low end
          entry.a[tostring(day)] = qty
          table.insert(rows, 1, { day = day, low = low, high = high, qty = qty })
        end
      end
      db[dbKey] = entry
      if id then plan[id] = rows; ids[#ids + 1] = id end
    end
  end
  table.sort(ids)
  return db, plan, ids
end

function F.install_auctionator(H, dump)
  local db, plan, ids = F.build_price_db(dump)
  H.plan, H.price_ids = plan, ids
  local day0 = H.scan_day0

  local posting = { __dbversion = 1 }
  for key, list in pairs(dump.posting_history or {}) do
    local rows = {}
    for i, e in ipairs(list) do
      rows[i] = { price = e.price, quantity = e.quantity, time = e.time, bidPrice = e.bidPrice }
    end
    posting[tostring(key)] = rows
  end
  -- a few fresh postings so "newest first" ordering is exercised across items
  local fresh = { ids[1], ids[math.floor(#ids / 2)], ids[#ids] }
  for i, id in ipairs(fresh) do
    local k = tostring(id)
    posting[k] = posting[k] or {}
    table.insert(posting[k], { price = 1000 * i, quantity = i, time = H.start_time - 3600 * i })
  end
  posting["g:45000:522"] = { { price = 5, quantity = 1, time = H.start_time - 10 } } -- variant key: must be ignored by MyPosts
  rawset(H.G, "AUCTIONATOR_POSTING_HISTORY", posting)

  local vendor = { __dbversion = 1 }
  for key, v in pairs(dump.vendor_prices or {}) do vendor[tostring(key)] = v end
  rawset(H.G, "AUCTIONATOR_VENDOR_PRICE_CACHE", vendor)

  local function scanDay() return math.floor((H.G.time() - day0) / 86400) end
  local function verify(caller)
    if type(caller) ~= "string" or caller == "" then error("Auctionator.API: callerID must be a non-empty string", 3) end
  end
  local Database = { db = db }
  function Database:GetPrice(k) local e = self.db[k] return e and e.m or nil end
  function Database:GetPriceAge(k)
    local e = self.db[k]
    if not e then return nil end
    local best
    for d in pairs(e.h) do d = tonumber(d) if not best or d > best then best = d end end
    if not best then return nil end
    return scanDay() - best
  end

  local v1 = {}
  function v1.GetAuctionPriceByItemID(caller, id)
    verify(caller)
    if type(id) ~= "number" then error("Usage Auctionator.API.v1.GetAuctionPriceByItemID(string, number)", 2) end
    return Database:GetPrice(tostring(id))
  end
  function v1.GetAuctionAgeByItemID(caller, id)
    verify(caller)
    if type(id) ~= "number" then error("Usage Auctionator.API.v1.GetAuctionAgeByItemID(string, number)", 2) end
    return Database:GetPriceAge(tostring(id))
  end
  function v1.GetVendorPriceByItemID(caller, id)
    verify(caller)
    if type(id) ~= "number" then error("Usage Auctionator.API.v1.GetVendorPriceByItemID(string, number)", 2) end
    return H.G.AUCTIONATOR_VENDOR_PRICE_CACHE[tostring(id)]
  end
  function v1.IsAuctionDataExactByItemID(caller, id)
    verify(caller)
    return Database.db[tostring(id)] ~= nil
  end

  local bus = { listeners = {}, sources = {} }
  function bus:Register(listener, names)
    if listener.ReceiveEvent == nil then error("Attempted to register an invalid listener!") end
    for _, n in ipairs(names) do
      self.listeners[n] = self.listeners[n] or {}
      table.insert(self.listeners[n], listener)
    end
    return self
  end
  function bus:RegisterSource(src, name) self.sources[src] = name return self end
  function bus:Fire(source, name, ...)
    if self.sources[source] == nil then error("All sources must be registered (" .. name .. ")") end
    for _, l in ipairs(self.listeners[name] or {}) do l:ReceiveEvent(name, ...) end
    return self
  end
  local scanSource = {}
  bus:RegisterSource(scanSource, "AuctionatorFullScanFrameMixin")

  rawset(H.G, "Auctionator", {
    Constants = { SCAN_DAY_0 = day0 },
    State = { CurrentRealm = H.player.realm },
    Database = Database,
    API = { v1 = v1 },
    EventBus = bus,
    FullScan = { Events = { ScanComplete = "replicate_scan_complete" } },
    IncrementalScan = { Events = { ScanComplete = "full_incremental_scan_complete" } },
  })
  function H.scan_complete()
    bus:Fire(scanSource, "replicate_scan_complete", {})
  end
  H.db = db
  return db
end

-- Bags from the dump's `bags` (itemID -> piles), plus three hand-picked rows so
-- every `best` branch (ah / vendor / none) and a split stack occur.
function F.install_bags(H, dump)
  local slots = {}
  local function add(id, n, stack)
    for _ = 1, n do slots[#slots + 1] = { id = id, count = stack } end
  end
  local picked = 0
  for id, piles in pairs(dump.bags or {}) do
    id = tonumber(id)
    if id and picked < 14 then add(id, tonumber(piles) or 1, (id % 19) + 1); picked = picked + 1 end
  end
  local ids = H.price_ids
  local vendorOnly
  for k in pairs(H.G.AUCTIONATOR_VENDOR_PRICE_CACHE) do
    local id = tonumber(k)
    if id and not H.db[tostring(id)] then vendorOnly = id break end
  end
  add(ids[3], 2, 7)            -- split stack: two piles of the same item
  add(ids[3], 1, 1)
  if vendorOnly then add(vendorOnly, 1, 5) end
  add(987654321, 1, 3)         -- priced nowhere: best == "none"
  H.bag_contents = {}
  local idx = 1
  for bag = 0, 4 do
    local size = (bag == 0) and 16 or 12
    local b = { n = size }
    for s = 1, size do
      if slots[idx] then b[s] = slots[idx]; idx = idx + 1 end
    end
    H.bag_contents[bag] = b
  end
  H.bag_overflow = idx <= #slots
  H.vendor_only_id = vendorOnly
end

return F
