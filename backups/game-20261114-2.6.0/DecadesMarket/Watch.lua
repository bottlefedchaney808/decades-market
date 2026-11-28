-- Watch.lua  -- watchlist and price alerts.
-- ns.db.watch[itemID] = { below, above, added, lastAlert, lastPrice }
-- lastPrice/lastAlert record the price we last alerted at; they are cleared when the item
-- is no longer past a threshold, which re-arms it. While the price is unchanged and still
-- past the threshold we stay quiet.

local ADDON, ns = ...

local Watch = {}
ns.Watch = Watch

local USAGE = "usage: /dm watch <item link|id> [below <price>] [above <price>]  (price like 50s or 1g 20s)"

local function Ready() return ns.db and type(ns.db.watch) == "table" end

local function Name(id)
  local name = ns.Util.ItemInfo(id)
  return name or ("item " .. tostring(id))
end

local function Link(id)
  local name, link = ns.Util.ItemInfo(id)
  if link then return link end
  return ns.Util.ItemLabel(id)
end

-- ----------------------------------------------------------------- state

function Watch.Has(id)
  id = tonumber(id)
  return id ~= nil and Ready() and ns.db.watch[id] ~= nil
end

function Watch.Add(id, below, above)
  id = tonumber(id)
  if not id or not Ready() then return false end
  local e = ns.db.watch[id]
  if not e then
    e = { added = time() }
    ns.db.watch[id] = e
  end
  if type(below) == "number" and below > 0 then e.below = below end
  if type(above) == "number" and above > 0 then e.above = above end
  e.lastAlert, e.lastPrice = nil, nil -- thresholds changed: re-arm
  ns.Fire("WATCH_CHANGED")
  return true
end

function Watch.Remove(id)
  id = tonumber(id)
  if not id or not Ready() or ns.db.watch[id] == nil then return false end
  ns.db.watch[id] = nil
  ns.Fire("WATCH_CHANGED")
  return true
end

local function HitFor(e, price)
  if type(price) ~= "number" then return nil end
  if e.below and price <= e.below then return "below" end
  if e.above and price >= e.above then return "above" end
  return nil
end

function Watch.List()
  local out = {}
  if not Ready() then return out end
  for id, e in pairs(ns.db.watch) do
    if type(e) == "table" then
      local price = ns.Data and ns.Data.Price and ns.Data.Price(id) or nil
      out[#out + 1] = { id = id, below = e.below, above = e.above, price = price,
                        hit = HitFor(e, price), name = string.lower(Name(id)) }
    end
  end
  table.sort(out, function(a, b)
    if (a.hit ~= nil) ~= (b.hit ~= nil) then return a.hit ~= nil end
    if a.name ~= b.name then return a.name < b.name end
    return a.id < b.id
  end)
  for _, r in ipairs(out) do r.name = nil end
  return out
end

-- ----------------------------------------------------------------- alerts

local function PlayAlertSound()
  pcall(function()
    if type(PlaySound) ~= "function" or type(SOUNDKIT) ~= "table" then return end
    local kit = SOUNDKIT.AUCTION_WINDOW_OPEN or SOUNDKIT.IG_MAINMENU_OPEN
    if kit then PlaySound(kit) end
  end)
end

local function Announce(r)
  local limit = (r.hit == "below") and r.below or r.above
  ns.Print(string.format("Watch: %s is %s (%s your %s alert)", Link(r.id), ns.Util.FormatMoney(r.price),
    r.hit, ns.Util.FormatMoney(limit)))
end

-- Returns the number of items currently past a threshold. Announces each one once per
-- price change (quiet = no chat/sound, state untouched). manual = also report hits that
-- were announced before, and say so when there are none.
function Watch.Check(quiet, manual)
  if not Ready() then return 0 end
  local hits, announced = 0, 0
  local alertsOn = ns.db.settings and ns.db.settings.alerts ~= false
  for _, r in ipairs(Watch.List()) do
    local e = ns.db.watch[r.id]
    if r.hit then
      hits = hits + 1
      if not quiet and e then
        local isNew = (e.lastPrice ~= r.price)
        if (isNew and alertsOn) or manual then
          Announce(r)
          announced = announced + 1
        end
        if isNew then e.lastPrice, e.lastAlert = r.price, time() end
      end
    elseif e and r.price ~= nil and e.lastPrice ~= nil then
      e.lastPrice, e.lastAlert = nil, nil -- moved back across: re-arm
    end
  end
  if not quiet then
    if announced > 0 and alertsOn and ns.db.settings.alertSound ~= false then PlayAlertSound() end
    if manual and hits == 0 then
      ns.Print(next(ns.db.watch) and "No watched item is past a threshold." or "Watchlist is empty (/dm watch <link>).")
    end
  end
  if announced > 0 then
    if ns.UI and ns.UI.Refresh then pcall(ns.UI.Refresh) end
  end
  return hits
end

local function OnPrices()
  Watch.Check(false, false)
end
ns.On("DUMP_DONE", OnPrices)
ns.On("PRICES_CHANGED", OnPrices)

-- ----------------------------------------------------------------- slash

-- Parse "<link|id> [below <money>] [above <money>]" -> id, below, above, or nil + reason.
local function ParseArgs(rest)
  rest = rest or ""
  rest = rest:gsub("|c%x%x%x%x%x%x%x%x|H(item:%d+)[^|]*|h.-|h|r", " %1 ")
  rest = rest:gsub("|H(item:%d+)[^|]*|h.-|h", " %1 ")
  local tokens = {}
  for tok in rest:gmatch("%S+") do tokens[#tokens + 1] = tok end
  if #tokens == 0 then return nil end
  local id = ns.Util.ItemID(tokens[1])
  if not id then return nil end
  local seg, cur = { below = {}, above = {} }, nil
  for i = 2, #tokens do
    local low = string.lower(tokens[i])
    if low == "below" or low == "above" then
      cur = low
    elseif cur then
      local t = seg[cur]
      t[#t + 1] = tokens[i]
    else
      return nil
    end
  end
  local out = {}
  for _, k in ipairs({ "below", "above" }) do
    if cur ~= nil and #seg[k] > 0 then
      local v = ns.Util.ParseMoney(table.concat(seg[k], " "))
      if not v or v <= 0 then return nil end
      out[k] = v
    end
  end
  -- a keyword given with no price (e.g. "below" at the end) is bad input
  local given = 0
  for i = 2, #tokens do
    local low = string.lower(tokens[i])
    if low == "below" or low == "above" then given = given + 1 end
  end
  local parsed = (out.below and 1 or 0) + (out.above and 1 or 0)
  if given ~= parsed then return nil end
  return id, out.below, out.above
end

local function ThresholdText(below, above)
  local parts = {}
  if below then parts[#parts + 1] = "below " .. ns.Util.FormatMoney(below) end
  if above then parts[#parts + 1] = "above " .. ns.Util.FormatMoney(above) end
  if #parts == 0 then return "tracking only" end
  return table.concat(parts, ", ")
end

local function SlashWatch(rest)
  if not Ready() then ns.Print("not ready yet") return end
  local id, below, above = ParseArgs(rest)
  if not id then ns.Print(USAGE) return end
  Watch.Add(id, below, above)
  local e = ns.db.watch[id]
  ns.Print(string.format("Watching %s (%s)", Link(id), ThresholdText(e and e.below, e and e.above)))
  Watch.Check(false, false)
end

local function SlashUnwatch(rest)
  if not Ready() then ns.Print("not ready yet") return end
  local text = (rest or ""):gsub("|c%x%x%x%x%x%x%x%x|H(item:%d+)[^|]*|h.-|h|r", " %1 ")
  local id = ns.Util.ItemID(text:match("%S+") or "")
  if not id then ns.Print("usage: /dm unwatch <item link|id>") return end
  if Watch.Remove(id) then
    ns.Print("Stopped watching " .. Link(id))
  else
    ns.Print(Link(id) .. " is not on the watchlist")
  end
end

local function SlashList()
  if not Ready() then ns.Print("not ready yet") return end
  local list = Watch.List()
  if #list == 0 then ns.Print("Watchlist is empty. Add one with /dm watch <link> [below <price>] [above <price>]") return end
  ns.Print(string.format("Watchlist (%d)", #list))
  for _, r in ipairs(list) do
    local price = r.price and ns.Util.FormatMoney(r.price) or "no price"
    local flag = r.hit and ("  |cffffd100<< " .. r.hit .. " threshold|r") or ""
    ns.Print(string.format("  %s  %s  (%s)%s", Link(r.id), price, ThresholdText(r.below, r.above), flag))
  end
end

ns.RegisterSlash("watch", SlashWatch, "watch <link|id> [below <price>] [above <price>] - track an item and alert on price")
ns.RegisterSlash("unwatch", SlashUnwatch, "unwatch <link|id> - stop watching an item")
ns.RegisterSlash("watchlist", SlashList, "watchlist - list watched items and prices")
