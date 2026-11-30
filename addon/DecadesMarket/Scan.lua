-- Scan.lua -- our own auction-house scanner (C_AuctionHouse.ReplicateItems).
--
-- Evidence from the in-game probe (DecadesMarketProbe, build 1.60.1):
--   * only C_AuctionHouse exists; ReplicateItems() returned 240,670 auctions and the
--     first complete read was ~25s after the call;
--   * REPLICATE_ITEM_LIST_UPDATE then fired 28,393 times, so the event is only a
--     trigger: we listen on a private frame, react once and unregister it;
--   * GetReplicateItemInfo(i) is 0-based; [3] count, [10] buyout (copper, total for
--     the stack), [17] itemID, [18] hasAllInfo. Rows with item data not loaded yet
--     already carry the right itemID/count/buyout, so we never wait for item data;
--   * GetReplicateItemTimeLeft(i) gives a time-left band 0..3; one row past the end
--     reads back itemID 0 / count -1 (skipped here).
--
-- Started only by the player (window button, /dm scan, or /dm scantest), never
-- automatically. Rows are aggregated per itemID as they are read; no row is kept.
--
-- 2.7.0: weapons and armour are also aggregated per VERSION ("... of the Boar" and "... of the Hawk" share an
-- itemID). Only for those rows the link is read (GetReplicateItemLink) and keyed with Util.VersionKey; a row
-- whose link is not loaded yet counts toward the item but toward no version (S.noLink, reported). The first
-- return of GetReplicateItemInfo is the item's name: kept on the entry (nm) so the window can search by name.
local ADDON, ns = ...

local Scan = {}
ns.Scan = Scan

local COOLDOWN = 15 * 60       -- seconds between scans; Auctionator's figure, the server's own limit is unknown
local REQUEST_TIMEOUT = 120    -- seconds to wait for the server's answer (the probe saw ~25)
local TEST_WATCH = 30          -- seconds /dm scantest watches for an answer
local TICK = 0.03              -- seconds between reader batches
local BUDGET_MS = 5            -- target CPU per batch
local START_BATCH, MIN_BATCH, MAX_BATCH = 500, 100, 8000
local KEEP = 40                -- distinct price levels kept per item while aggregating
local MARKET_FRACTION = 0.15
local COMMIT_CHUNK = 600
local PROGRESS_EVERY = 0.25    -- seconds between SCAN_PROGRESS messages
local TEST_LOG_CAP = 5

local S = { phase = "idle", read = 0, total = 0 }
local token = 0
local ahOpen = false
local frame = CreateFrame("Frame", "DecadesMarketScanFrame")

-- 2.10.0: a scan Live Sniper starts by itself (Scan.Start(false, { auto = true })) keeps quiet in chat; only a
-- stopped scan is still said. The window shows its progress as usual.
local quiet = false
local function Say(msg, loud) if loud or not quiet then ns.Print(msg) end end

local function Clock()
  if type(debugprofilestop) == "function" then return debugprofilestop() end
  return 0
end

local function Ago(sec)
  sec = math.max(0, math.floor(sec))
  return string.format("%dm %02ds", math.floor(sec / 60), sec % 60)
end

local function Commas(n)
  local s = string.format("%d", math.floor(n))
  local out = s
  repeat
    s = out
    out = string.gsub(s, "^(-?%d+)(%d%d%d)", "%1,%2")
  until out == s
  return out
end

local function Cfg()
  if not ns.db then return {} end
  ns.db.scan = ns.db.scan or {}
  return ns.db.scan
end

local function AuctionHouseOpen()
  if ahOpen then return true end
  local f = rawget(_G, "AuctionHouseFrame")
  if type(f) == "table" and f.IsShown then
    local ok, shown = pcall(f.IsShown, f)
    return ok and shown and true or false
  end
  return false
end

function Scan.CooldownLeft()
  local last = tonumber(Cfg().last) or 0
  if last <= 0 then return 0 end
  local left = COOLDOWN - (time() - last)
  if left < 0 then left = 0 end
  if left > COOLDOWN then left = COOLDOWN end -- clock moved backwards
  return left
end

function Scan.Status()
  local c = Cfg()
  return {
    phase = S.phase, read = S.read, total = S.total, auctionHouseOpen = AuctionHouseOpen(),
    cooldownLeft = Scan.CooldownLeft(), last = tonumber(c.last) or 0,
    lastItems = tonumber(c.lastItems), lastRows = tonumber(c.lastRows), lastSeconds = tonumber(c.lastSeconds),
    batch = S.batch, test = S.test and true or false, ticks = S.ticks, maxBatchMs = S.maxBatchMs,
  }
end

function Scan.IsRunning() return S.phase ~= "idle" end

local function Finish(phase, text)
  S.phase = "idle"
  token = token + 1
  if S.ticker then S.ticker:Cancel(); S.ticker = nil end
  pcall(frame.UnregisterEvent, frame, "REPLICATE_ITEM_LIST_UPDATE")
  S.agg, S.vcache, S.gear = nil, nil, nil
  ns.Fire("SCAN_STATE", phase, text)
end

local function Abort(why)
  local read, total = S.read, S.total
  local partial = S.phase == "committing"
  local tail = (total > 0) and string.format(" (read %s of %s rows)", Commas(read), Commas(total)) or ""
  if partial then
    -- SetPrice and UpdateSell already wrote the chunks that finished. Do not claim a clean miss.
    Say(string.format("|cffff6060scan save stopped partway|r: %s%s. Prices already written from this scan were kept; the rest of the book is still the previous scan. The 15 minute limit still counts (/dm scan force overrides it).",
      why, tail), true)
    ns.Fire("PRICES_CHANGED")
    if ns.Dump and ns.Dump.MarkStale then
      local okM, errM = pcall(ns.Dump.MarkStale)
      if not okM then ns.Fail("scan dump", errM) end
    end
  else
    Say(string.format("|cffff6060scan stopped|r: %s%s. Nothing was saved. The 15 minute limit still counts (/dm scan force overrides it).",
      why, tail), true)
  end
  Finish("aborted", why)
end

-- ---------------------------------------------------------------- aggregation
-- Per item: the KEEP cheapest distinct unit prices with their quantity and shortest
-- time-left band (P, Q, T sorted ascending), plus what lies beyond them (tailq).
local function ToTail(a, p, q, t)
  a.tailq = a.tailq + q
  if not a.tailmin or p < a.tailmin then a.tailmin = p end
  if t < a.tailt then a.tailt = t end
end

local function Add(agg, id, unit, count, tl)
  -- (agg may be an item's per-version table: the same layout one level down)
  local a = agg[id]
  if not a then
    agg[id] = { min = unit, qty = count, n = 1, P = { unit }, Q = { count }, T = { tl }, tailq = 0, tailt = 3 }
    return
  end
  a.n = a.n + 1
  a.qty = a.qty + count
  if unit < a.min then a.min = unit end
  local P, Q, T = a.P, a.Q, a.T
  local k = #P
  if unit > P[k] then
    if k < KEEP then P[k + 1] = unit; Q[k + 1] = count; T[k + 1] = tl
    else ToTail(a, unit, count, tl) end
    return
  end
  local j = k
  while j >= 1 and P[j] > unit do j = j - 1 end
  if j >= 1 and P[j] == unit then
    Q[j] = Q[j] + count
    if tl < T[j] then T[j] = tl end
    return
  end
  if k >= KEEP then
    ToTail(a, P[k], Q[k], T[k])
    table.remove(P); table.remove(Q); table.remove(T)
  end
  table.insert(P, j + 1, unit); table.insert(Q, j + 1, count); table.insert(T, j + 1, tl)
end
Scan._Add = Add

-- price at which the cheapest 15% of the listed quantity is covered; when the kept
-- levels do not reach 15% (very deep markets) the dearest kept price is used, a lower bound.
local function MarketPrice(a)
  local target = math.max(1, math.ceil(a.qty * MARKET_FRACTION))
  local cum = 0
  for i = 1, #a.P do
    cum = cum + a.Q[i]
    if cum >= target then return a.P[i] end
  end
  return a.P[#a.P]
end
Scan.MarketPrice = MarketPrice

-- ---------------------------------------------------------------- commit
local function Commit()
  local agg = S.agg
  S.phase = "committing"
  local ids = {}
  for id in pairs(agg) do ids[#ids + 1] = id end
  table.sort(ids)
  local rec = ns.Store.Realm(true)
  local items = rec.items
  local day = ns.Data.ScanDay()
  local readAt = S.readEpoch or time()
  local i = 1
  local myToken = token
  local started = S.started
  local rows, skippedBid, skippedBad = S.total, S.skippedBid, S.skippedBad
  local pairTally = { used = 0, far = 0, near = 0, noprev = 0, expiring = 0 }
  local prevScan = tonumber(rec.scanned) or 0
  local nVersioned, noLink = 0, S.noLink or 0

  local function chunk()
    if myToken ~= token then return end
    local last = math.min(i + COMMIT_CHUNK - 1, #ids)
    for k = i, last do
      local id = ids[k]
      local a = agg[id]
      local key = tostring(id)
      local old = items[key]
      if old then
        local why = ns.Store.UpdateSell(old, a, readAt)
        pairTally[why] = (pairTally[why] or 0) + 1
      else
        pairTally.noprev = pairTally.noprev + 1
      end
      local mkt = MarketPrice(a)
      local e = ns.Store.SetPrice(items, key, a.min, a.qty, day, mkt, a.n)
      e.n = a.n
      e.mk = mkt
      e.ld, e.lx = ns.Store.BuildLadder(a)
      e.lt = readAt
      if not a.nm and a.V then
        -- gear: the item's plain name from the client's cache (never requested), else nothing
        local getter = C_Item and C_Item.GetItemNameByID
        if type(getter) == "function" then
          local okN, nm = pcall(getter, id)
          if okN and type(nm) == "string" and nm ~= "" then a.nm = nm end
        end
      end
      if a.nm then e.nm = a.nm end
      if ns.Store.CommitVersions(e, a, day, readAt, MarketPrice) then nVersioned = nVersioned + 1 end
      agg[id] = nil
    end
    i = last + 1
    if i <= #ids then return end
    if S.ticker then S.ticker:Cancel(); S.ticker = nil end
    rec.scanned, rec.auctions = time(), rows - skippedBid - skippedBad
    -- record how the sell-through pairs fared, and why the unusable ones were dropped
    rec.pairs = { when = rec.scanned, hoursSincePrev = (prevScan > 0) and ((readAt - prevScan) / 3600) or nil,
                  used = pairTally.used, far = pairTally.far, near = pairTally.near, noprev = pairTally.noprev,
                  expiring = pairTally.expiring }
    rec.pairTotals = rec.pairTotals or { used = 0, far = 0, near = 0, noprev = 0, expiring = 0 }
    for kind, n in pairs(pairTally) do rec.pairTotals[kind] = (rec.pairTotals[kind] or 0) + n end
    ns.Store.Prune(day)
    local seconds = math.max(0, (GetTime and GetTime() or 0) - (started or 0))
    local c = Cfg()
    c.lastItems, c.lastRows, c.lastSeconds, c.lastDone = #ids, rows, seconds, time()
    rec.versions = { items = nVersioned, noLink = noLink, when = rec.scanned }
    Say(string.format("scan complete: %s items priced from %s auctions (%s bid-only/unpriced rows skipped) in %.0fs. Next scan allowed in %s.",
      Commas(#ids), Commas(rows - skippedBid - skippedBad), Commas(skippedBid + skippedBad), seconds, Ago(COOLDOWN)))
    if nVersioned > 0 or noLink > 0 then
      Say(string.format("%s items come in several versions (\"... of the Boar\") and are priced per version%s.", Commas(nVersioned),
        noLink > 0 and string.format("; %s gear listings had no link loaded yet and count toward their item only", Commas(noLink)) or ""))
    end
    Finish("done", "complete")
    ns.Fire("PRICES_CHANGED")
    Scan.ReportShown()
    -- 2.7.0: the dump is built at logout (Dump.lua), not here in the same breath as the scan
    if ns.Dump and ns.Dump.MarkStale then
      local ok, err = pcall(ns.Dump.MarkStale)
      if not ok then ns.Fail("scan dump", err) end
    end
  end

  S.ticker = C_Timer.NewTicker(TICK, function()
    local ok, err = pcall(chunk)
    if not ok then ns.Fail("scan commit", err); Abort("internal error while saving: " .. tostring(err)) end
  end)
end

-- What the window shows after (or without) a scan, in the same breath as the scan report, so "I scanned"
-- and "what I see" visibly connect: the store's size and days, the source being shown, and how much
-- history there is (movers, trends and category colours need more than one recorded day).
function Scan.ReportShown()
  local D = ns.Data
  if not (D and D.SourceText and D.SourceSummary) then return end
  local ok, T = pcall(D.SourceText)
  if not ok or type(T) ~= "table" then return end
  local okS, S = pcall(D.SourceSummary)
  local kept = ""
  if okS and type(S) == "table" and S.own and S.own.inLatest and S.own.items > S.own.inLatest then
    kept = string.format(" (%s seen by this scan, the rest kept from earlier scans)", D.CommaN(S.own.inLatest))
  end
  Say((T.own or "") .. kept)
  Say((T.showing or "") .. " " .. (T.history or ""))
end

-- ---------------------------------------------------------------- reader
-- weapons (class 2) and armour (class 4) are the items that come in versions; cached per scan
local function IsGear(id)
  local g = S.gear[id]
  if g ~= nil then return g end
  g = false
  local fn = C_Item and C_Item.GetItemInfoInstant
  if type(fn) == "function" then
    local ok, _, _, _, _, _, classID = pcall(fn, id)
    g = ok and (classID == 2 or classID == 4) or false
  end
  S.gear[id] = g
  return g
end

local function AddVersion(a, i, fLink, unit, count, tl)
  local ok, link = pcall(fLink, i)
  if not ok or type(link) ~= "string" then S.noLink = S.noLink + 1; return end
  -- one parse per distinct link string in a scan: most listings of one version carry the same link
  local hit = S.vcache[link]
  if not hit then
    local k, nm = ns.Util.VersionKey(link)
    hit = { k, nm, ns.Util.ItemString(link) }
    S.vcache[link] = hit
  end
  local vk, vname = hit[1], hit[2]
  if not vk then S.noLink = S.noLink + 1; return end
  a.V = a.V or {}
  a.VN = a.VN or {}
  a.VL = a.VL or {}
  Add(a.V, vk, unit, count, tl)
  if vname and vname ~= "" then
    a.VN[vk] = vname
    if vk == "" then a.nm = vname end   -- the plain item's own name
  end
  if not a.VL[vk] then a.VL[vk] = hit[3] end
end

local function Step()
  if S.phase ~= "reading" then return end
  local AH = C_AuctionHouse
  local f, fTime = AH.GetReplicateItemInfo, AH.GetReplicateItemTimeLeft
  local fLink = AH.GetReplicateItemLink
  local t0 = Clock()
  local agg = S.agg
  local first = S.nextIndex
  local last = math.min(first + S.batch, S.total) - 1
  local bid, bad = 0, 0
  for i = first, last do
    local name, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, id = f(i)
    if type(id) == "number" and id > 0 and type(count) == "number" and count > 0 then
      if type(buyout) == "number" and buyout > 0 then
        local unit = math.floor(buyout / count)
        if unit > 0 then
          local tl = fTime and fTime(i) or 3
          if type(tl) ~= "number" or tl < 0 or tl > 3 then tl = 3 end
          Add(agg, id, unit, count, tl)
          local a = agg[id]
          local gear = fLink and IsGear(id)
          -- a gear row's name may be its version's ("... of the Boar"): gear takes the plain name (below)
          if not gear and not a.nm and type(name) == "string" and name ~= "" then a.nm = name end
          if gear then AddVersion(a, i, fLink, unit, count, tl) end
        else
          bad = bad + 1
        end
      else
        bid = bid + 1 -- bid-only
      end
    else
      bad = bad + 1 -- past the end, or no item
    end
  end
  S.skippedBid, S.skippedBad = S.skippedBid + bid, S.skippedBad + bad
  S.nextIndex = last + 1
  S.read = S.nextIndex

  -- keep the client responsive: aim for ~BUDGET_MS of work per batch
  local dt = Clock() - t0
  if dt > BUDGET_MS * 1.3 then S.batch = math.max(MIN_BATCH, math.floor(S.batch * 0.8))
  elseif dt < BUDGET_MS * 0.8 then S.batch = math.min(MAX_BATCH, math.floor(S.batch * 1.2)) end
  S.maxBatchMs = math.max(S.maxBatchMs or 0, dt)
  S.ticks = (S.ticks or 0) + 1

  local now = GetTime and GetTime() or 0
  if now - (S.lastProgress or 0) >= PROGRESS_EVERY then
    S.lastProgress = now
    ns.Fire("SCAN_PROGRESS", S.read, S.total, "reading")
  end

  if S.nextIndex >= S.total then
    if S.ticker then S.ticker:Cancel(); S.ticker = nil end
    ns.Fire("SCAN_PROGRESS", S.total, S.total, "committing")
    Commit()
  end
end

local function StartReading(total)
  S.phase = "reading"
  S.total, S.read, S.nextIndex = total, 0, 0
  S.agg = {}
  S.skippedBid, S.skippedBad = 0, 0
  S.gear, S.noLink, S.vcache = {}, 0, {}
  S.batch = START_BATCH
  S.readEpoch = time()
  ns.Fire("SCAN_STATE", "reading", total)
  local myToken = token
  S.ticker = C_Timer.NewTicker(TICK, function()
    if myToken ~= token then return end
    local ok, err = pcall(Step)
    if not ok then
      ns.Fail("scan reader", err)
      if myToken == token then Abort("error while reading the auction list: " .. tostring(err)) end
    end
  end)
end

-- ---------------------------------------------------------------- scantest bookkeeping
local function RecordTest(t)
  local c = Cfg()
  c.tests = c.tests or {}
  c.tests[#c.tests + 1] = t
  while #c.tests > TEST_LOG_CAP do table.remove(c.tests, 1) end
  c.lastTest = t
end

local function NumReplicate()
  local AH = rawget(_G, "C_AuctionHouse")
  if not (type(AH) == "table" and AH.GetNumReplicateItems) then return nil end
  local ok, n = pcall(AH.GetNumReplicateItems)
  if ok then return n end
  return nil
end

local function Describe(v)
  if v == nil then return "nothing" end
  return tostring(v)
end

-- REPLICATE_ITEM_LIST_UPDATE storm: count it, react to the first event that finds rows, then stop listening.
frame:SetScript("OnEvent", function(_, event)
  if event ~= "REPLICATE_ITEM_LIST_UPDATE" or S.phase ~= "requested" then return end
  S.events = (S.events or 0) + 1
  if S.test and not S.firstEventAt then S.firstEventAt = (GetTime and GetTime() or 0) - (S.started or 0) end
  local total = NumReplicate()
  if type(total) ~= "number" or total <= 0 then return end
  frame:UnregisterEvent("REPLICATE_ITEM_LIST_UPDATE")
  if S.test then
    local t = S.testRecord
    t.events, t.afterRows, t.firstEventSeconds = S.events, total, S.firstEventAt
    t.verdict = "ANSWERED: the server delivered " .. Commas(total) .. " rows with the auction house closed"
    t.finished = time()
    RecordTest(t)
    S.testRecord = nil
    Say(string.format("scantest verdict: %s. %d REPLICATE_ITEM_LIST_UPDATE event(s) so far, first after %.1fs; GetNumReplicateItems() read %s before, %s now. Processing it as a normal scan.",
      t.verdict, S.events, S.firstEventAt or 0, Describe(t.beforeRows), Commas(total)))
  end
  StartReading(total)
end)

-- ---------------------------------------------------------------- start / cancel
-- opts.test: the /dm scantest path (AH-open gate skipped, watches TEST_WATCH seconds, outcome recorded)
local function Begin(force, opts)
  local test = opts and opts.test
  quiet = (opts and opts.auto and not test) and true or false
  if S.phase ~= "idle" then
    if S.phase == "requested" then
      Say("a scan is already running: waiting for the auction house to answer.")
    else
      Say(string.format("a scan is already running: %s / %s rows.", Commas(S.read), Commas(S.total)))
    end
    return false, "running"
  end
  local AH = rawget(_G, "C_AuctionHouse")
  if not (type(AH) == "table" and AH.ReplicateItems and AH.GetNumReplicateItems and AH.GetReplicateItemInfo
      and C_Timer and C_Timer.NewTicker) then
    Say("this client has no auction-house replicate API, so it cannot scan.")
    return false, "unsupported"
  end
  if not test and not AuctionHouseOpen() then
    Say("open the auction house first, then scan.")
    return false, "closed"
  end
  local left = Scan.CooldownLeft()
  if left > 0 and (not force or test) then
    Say(string.format("scan refused: the last scan started %s ago; the next is allowed in %s (15 minute limit).%s",
      Ago(COOLDOWN - left), Ago(left), test and "" or " /dm scan force overrides our own limit, the server may still refuse."))
    return false, "cooldown"
  end
  local TI = ns.Tools and ns.Tools.I
  if TI and TI.SellBusy and TI.SellBusy() then
    Say("a post is still going through the auction house; scan when it has finished (/dm unstick if it is stuck).")
    return false, "posting"
  end
  if TI and TI.BuyBusy and TI.BuyBusy() then
    Say("a purchase is waiting on the auction house; confirm or cancel it in the Buy panel, then scan.")
    return false, "buying"
  end
  local fp = TI and TI.ForeignPending and TI.ForeignPending()
  if fp then
    Say(string.format("%s is waiting on the auction house (%s); scan in a few seconds.", TI.WhoText(fp.who), fp.api))
    return false, "foreign"
  end
  local ready
  if AH.IsThrottledMessageSystemReady then
    local ok, r = pcall(AH.IsThrottledMessageSystemReady)
    if ok then ready = r end
    if ok and r == false and not test then
      local TI2 = ns.Tools and ns.Tools.I
      if TI2 and TI2.HouseStuck and TI2.HouseStuck() then
        Say("the auction house stopped answering an earlier request; only a logout to the character screen clears that (/reload does not).")
        return false, "throttled"
      end
      Say("the auction house is busy with another request; try again in a few seconds.")
      return false, "throttled"
    end
  end

  token = token + 1
  local myToken = token
  S = { phase = "requested", read = 0, total = 0, started = GetTime and GetTime() or 0, test = test, events = 0 }
  local before = NumReplicate()
  if test then
    S.testRecord = { when = time(), build = (type(GetBuildInfo) == "function") and select(2, GetBuildInfo()) or nil,
                     auctionHouseOpen = AuctionHouseOpen(), throttleReady = ready, beforeRows = before }
  end
  local prevLast = Cfg().last
  Cfg().last = time()
  frame:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
  local ok, r1 = pcall(AH.ReplicateItems)
  if not ok then
    Cfg().last = prevLast -- nothing was sent, so nothing counts against the limit
    if test then
      local t = S.testRecord
      t.called, t.raised, t.events, t.afterRows = true, tostring(r1), 0, NumReplicate()
      t.verdict = "REFUSED LOCALLY: ReplicateItems() raised an error"
      t.finished = time()
      RecordTest(t)
      Say("scantest verdict: ReplicateItems() raised: " .. tostring(r1) .. ". The client itself refused; nothing was sent.")
    else
      Say("the scan request failed: " .. tostring(r1))
    end
    Finish("failed", "request failed")
    return false, "error"
  end
  if test then
    S.testRecord.called, S.testRecord.returned = true, Describe(r1)
    Say(string.format("scantest: called ReplicateItems() with the auction house %s (it returned %s; rows before: %s). Watching %d seconds for an answer...",
      AuctionHouseOpen() and "OPEN" or "closed", Describe(r1), Describe(before), TEST_WATCH))
  else
    Say("scan requested. The server answers in about half a minute; the window shows progress. Stay at the auction house.")
  end
  ns.Fire("SCAN_STATE", "requested")
  local wait = test and TEST_WATCH or REQUEST_TIMEOUT
  ns.After(wait, function()
    if myToken ~= token or S.phase ~= "requested" then return end
    if test then
      local t = S.testRecord
      local after = NumReplicate()
      t.events, t.afterRows, t.finished = S.events or 0, after, time()
      t.verdict = ((S.events or 0) == 0)
        and "SILENT: no REPLICATE_ITEM_LIST_UPDATE arrived; the server did not answer away from an auctioneer"
        or "EVENTS BUT NO ROWS: the event fired but GetNumReplicateItems() stayed empty"
      RecordTest(t)
      Say(string.format("scantest verdict: %s. ReplicateItems() returned %s without error; %d REPLICATE_ITEM_LIST_UPDATE event(s) in %d seconds; GetNumReplicateItems() read %s before and %s after.",
        t.verdict, t.returned or "nothing", S.events or 0, TEST_WATCH, Describe(before), Describe(after)))
      Finish("test-finished", t.verdict)
    else
      Abort("the auction house did not answer within " .. REQUEST_TIMEOUT .. " seconds")
    end
  end)
  return true
end

function Scan.Start(force, opts) return Begin(force, opts) end
function Scan.IsAuto() return quiet and S.phase ~= "idle" end
function Scan.Test() return Begin(false, { test = true }) end

function Scan.Cancel()
  if S.phase == "idle" then return false end
  -- The replicate list is already aggregated. Stopping here would keep a mixed book.
  if S.phase == "committing" then
    Say("the scan is already saving; it will finish.")
    return false
  end
  Abort("cancelled")
  return true
end

-- ---------------------------------------------------------------- events + slash
ns.RegisterEvent("AUCTION_HOUSE_SHOW", function() ahOpen = true end)
ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
  ahOpen = false
  if S.phase == "requested" and S.test then return end -- the test runs with the house closed
  -- Commit only reads the aggregated rows. Closing the house must not leave a half-written book.
  if S.phase == "committing" then return end
  if S.phase ~= "idle" then Abort("the auction house closed") end
end)

ns.RegisterSlash("scan", function(rest)
  rest = string.lower(rest or "")
  if rest == "cancel" or rest == "stop" then
    if not Scan.IsRunning() then Say("no scan is running.")
    else Scan.Cancel() end
  elseif rest == "status" then
    local st = Scan.Status()
    Say(string.format("scan: %s%s; last started %s; cooldown left %s; own store %d items",
      st.phase, st.total > 0 and string.format(" %s/%s rows", Commas(st.read), Commas(st.total)) or "",
      st.last > 0 and date("%Y-%m-%d %H:%M", st.last) or "never", Ago(st.cooldownLeft), ns.Store.Info().items))
    Scan.ReportShown()
  else
    Scan.Start(rest == "force")
  end
end, "scan the auction house with our own scanner (at the auction house; 15 min apart). scan force | cancel | status")

ns.RegisterSlash("scantest", function() Scan.Test() end,
  "debug: try one scan WITHOUT an open auction house for 30s and report whether the server answers (shares the scan cooldown; result saved)")
