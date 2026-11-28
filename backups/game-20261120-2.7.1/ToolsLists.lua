-- ToolsLists.lua -- named shopping lists: items with a wanted quantity and a maximum unit price,
-- evaluated against the last scan into "buy now" lines and a total. Nothing is bought for you.
local ADDON, ns = ...
local Tools = ns.Tools
local I, K = Tools.I, Tools.K

local function Lists()
  local st = I.State()
  return st and st.lists or nil
end

local function CleanName(name)
  name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if name == "" then return nil end
  return string.sub(name, 1, 40)
end

-- Tools.ListNames() -> sorted array of list names
function Tools.ListNames()
  local L = Lists()
  local out = {}
  if L then for name in pairs(L) do out[#out + 1] = name end end
  table.sort(out)
  return out
end

-- The mutators return { ok, reason, reasonKey } and fire TOOLS_CHANGED "lists".
function Tools.ListCreate(name)
  local L = Lists()
  if not L then return I.Fail("nodb") end
  name = CleanName(name)
  if not name then return { ok = false, reason = "Give the list a name.", rows = {} } end
  if not L[name] then L[name] = { created = time(), items = {} } end
  Tools.Invalidate(); I.Changed("lists")
  return { ok = true, name = name, rows = {} }
end

-- Tools.ListRename(old, new): the list keeps its items and created time under the new name. Refuses an empty
-- name, an unknown list and a name another list already has (nothing changes then).
function Tools.ListRename(old, new)
  local L = Lists()
  if not L then return I.Fail("nodb") end
  if not L[old] then return I.Fail("nolist") end
  new = CleanName(new)
  if not new then return { ok = false, reason = "Give the list a name.", rows = {} } end
  if new == old then return { ok = true, name = new, rows = {} } end
  if L[new] then return { ok = false, reason = "A list called '" .. new .. "' already exists.", rows = {} } end
  L[new], L[old] = L[old], nil
  local st = I.State()
  local seen = st and st.listSeen[I.Realm()]
  if seen then seen[new], seen[old] = seen[old], nil end
  Tools.Invalidate(); I.Changed("lists")
  return { ok = true, name = new, rows = {} }
end

function Tools.ListDelete(name)
  local L = Lists()
  if not L then return I.Fail("nodb") end
  if not L[name] then return I.Fail("nolist") end
  L[name] = nil
  local st = I.State()
  local seen = st and st.listSeen[I.Realm()]
  if seen then seen[name] = nil end
  Tools.Invalidate(); I.Changed("lists")
  return { ok = true, rows = {} }
end

-- Tools.ListSet(name, itemID, qty, maxUnitPrice): add the item or update it; creates the list if needed.
function Tools.ListSet(name, id, qty, max)
  local L = Lists()
  if not L then return I.Fail("nodb") end
  id = ns.Util.ItemID(id)
  if not id then return I.Fail("noitem") end
  name = CleanName(name)
  if not name then return { ok = false, reason = "Give the list a name.", rows = {} } end
  qty, max = math.floor(tonumber(qty) or 0), math.floor(tonumber(max) or 0)
  if qty < 1 or max < 1 then return { ok = false, reason = "Quantity and maximum price must be positive.", rows = {} } end
  local list = L[name]
  if not list then list = { created = time(), items = {} }; L[name] = list end
  for _, it in ipairs(list.items) do
    if it.id == id then it.qty, it.max = qty, max; Tools.Invalidate(); I.Changed("lists"); return { ok = true, name = name, rows = {} } end
  end
  if #list.items >= K.LIST_MAX_ITEMS then return { ok = false, reason = "A list holds at most " .. K.LIST_MAX_ITEMS .. " items.", rows = {} } end
  list.items[#list.items + 1] = { id = id, qty = qty, max = max }
  Tools.Invalidate(); I.Changed("lists")
  return { ok = true, name = name, rows = {} }
end

function Tools.ListRemove(name, id)
  local L = Lists()
  if not L then return I.Fail("nodb") end
  local list = L[name]
  if not list then return I.Fail("nolist") end
  id = ns.Util.ItemID(id)
  for i, it in ipairs(list.items) do
    if it.id == id then table.remove(list.items, i); Tools.Invalidate(); I.Changed("lists"); return { ok = true, rows = {} } end
  end
  return I.Fail("noitem")
end

-- Tools.Shopping(name) -> {
--   ok, reason, reasonKey, name,
--   lines = { { id, want, max, available (units at or under the cap, exact levels), buy (min of want and available),
--               cost (cheapest-first), avgUnit, cheapest, short (want - buy), state = "buy"|"none under cap"|"no data",
--               reason (for "no data": a Tools.REASONS text), moreMaybe (a price bucket may hold more under the cap) } },
--   total (cost of every buy line), buyLines (count), wantedUnits, buyUnits }
local function Shopping(name)
  local L = Lists()
  if not L then return I.Fail("nodb") end
  local list = L[name]
  if not list then return I.Fail("nolist") end
  if not I.ScanInfo().items then local r = I.Fail("noscan"); r.name = name; return r end
  local lines, total, buyLines, wanted, bought = {}, 0, 0, 0, 0
  for _, it in ipairs(list.items) do
    local line = { id = it.id, want = it.qty, max = it.max, available = 0, buy = 0, cost = 0, short = it.qty }
    local book, why = I.Book(it.id)
    wanted = wanted + it.qty
    if not book then
      line.state, line.reason = "no data", Tools.REASONS[why] or why
    else
      local units, cost, more = I.Buyable(book, it.max, it.qty)
      local avail = I.Buyable(book, it.max, nil)
      line.available, line.buy, line.cost, line.moreMaybe = avail, units, cost, more
      line.cheapest, line.short = book.cheapest, it.qty - units
      if units > 0 then
        line.state, line.avgUnit = "buy", cost / units
        total, buyLines, bought = total + cost, buyLines + 1, bought + units
      else
        line.state = "none under cap"
      end
    end
    lines[#lines + 1] = line
  end
  return { ok = true, name = name, lines = lines, rows = lines, total = total, buyLines = buyLines, wantedUnits = wanted, buyUnits = bought }
end

function Tools.Shopping(name)
  return I.Cached("shop:" .. tostring(name), Shopping, name)
end

-- Tools.ShoppingAll() -> { ok, lists = { Shopping results by name order }, total, buyLines }
function Tools.ShoppingAll()
  local names = Tools.ListNames()
  local out, total, lines = {}, 0, 0
  for _, n in ipairs(names) do
    local r = Tools.Shopping(n)
    out[#out + 1] = r
    if r.ok then total, lines = total + r.total, lines + r.buyLines end
  end
  if #names == 0 then return { ok = true, lists = out, total = 0, buyLines = 0, rows = out, note = "No lists yet. /dm list add <name> <item> <qty> <max price>" } end
  return { ok = true, lists = out, rows = out, total = total, buyLines = lines }
end

function Tools.ShoppingLines(r)
  local out = {}
  if r.lists then
    if #r.lists == 0 then return { r.note } end
    for _, x in ipairs(r.lists) do
      local sub = Tools.ShoppingLines(x)
      for _, l in ipairs(sub) do out[#out + 1] = l end
    end
    return out
  end
  if not r.ok then return { I.NotOk(r) } end
  out[1] = string.format("List '%s': %d of %d lines buyable now, %d of %d units, total %s", r.name, r.buyLines, #r.lines, r.buyUnits, r.wantedUnits, I.Money(r.total))
  for _, l in ipairs(r.lines) do
    if l.state == "buy" then
      out[#out + 1] = string.format("  buy %d/%d %s for %s (avg %s, cap %s)%s", l.buy, l.want, I.Name(l.id), I.Money(l.cost), I.Money(l.avgUnit), I.Money(l.max), l.short > 0 and (" - short by " .. l.short) or "")
    elseif l.state == "none under cap" then
      out[#out + 1] = string.format("  %s: nothing under %s (cheapest %s)", I.Name(l.id), I.Money(l.max), I.Money(l.cheapest))
    else
      out[#out + 1] = string.format("  %s: %s", I.Name(l.id), l.reason)
    end
  end
  return out
end

-- after every fresh scan: one chat line per list whose buy-now state changed
I.hooks[#I.hooks + 1] = function(fresh)
  local st = I.State()
  if not st then return end
  local seen = I.Sub(st.listSeen, I.Realm())
  for _, name in ipairs(Tools.ListNames()) do
    local r = Tools.Shopping(name)
    if r.ok then
      local sig = ""
      for _, l in ipairs(r.lines) do if l.buy > 0 then sig = sig .. l.id .. ":" .. l.buy .. ":" .. l.cost .. ";" end end
      if sig == "" then
        seen[name] = nil
      elseif seen[name] ~= sig and fresh then
        local on = (not ns.db.settings or ns.db.settings.alerts ~= false) and st.settings.listAlerts ~= false
        if on then
          ns.Print(string.format("Shopping list '%s': %d line(s) buyable now for %s (/dm list show %s)", name, r.buyLines, I.Money(r.total), name))
        end
        seen[name] = sig
      end
    end
  end
end

-- /dm list [show <name>] | add <name> <item> <qty> <max> | remove <name> <item> | new <name> | delete <name>
I.Slash("list", function(rest)
  local cmd, tail = rest:match("^(%S*)%s*(.-)%s*$")
  cmd = string.lower(cmd or "")
  local function show(r)
    if not r.ok and r.reason then ns.Print(r.reason) end
  end
  if cmd == "" then
    I.Say(Tools.ShoppingLines(Tools.ShoppingAll()))
  elseif cmd == "show" then
    I.Say(Tools.ShoppingLines(Tools.Shopping(tail)))
  elseif cmd == "new" then
    local r = Tools.ListCreate(tail); show(r)
    if r.ok then ns.Print("list '" .. r.name .. "' ready") end
  elseif cmd == "delete" then
    local r = Tools.ListDelete(tail); show(r)
    if r.ok then ns.Print("list deleted") end
  elseif cmd == "add" or cmd == "remove" then
    -- the list name is one word, or quoted
    local name, after = tail:match('^"([^"]+)"%s*(.-)$')
    if not name then name, after = tail:match("^(%S+)%s*(.-)$") end
    local id, more = I.ParseItem(after or "")
    if not name or not id then ns.Print("usage: /dm list add <name> <item> <qty> <max price>   |   /dm list remove <name> <item>") return end
    if cmd == "remove" then
      local r = Tools.ListRemove(name, id); show(r)
      if r.ok then ns.Print("removed") end
    else
      local q, p = more:match("^(%d+)%s+(.+)$")
      local max = p and ns.Util.ParseMoney(p)
      if not q or not max then ns.Print("usage: /dm list add <name> <item> <qty> <max price>  (price like 12g50s)") return end
      local r = Tools.ListSet(name, id, tonumber(q), max); show(r)
      if r.ok then ns.Print(string.format("'%s': %s x%s up to %s each", name, I.Name(id), q, I.Money(max))) end
    end
  else
    ns.Print("usage: /dm list | show <name> | new <name> | delete <name> | add <name> <item> <qty> <max> | remove <name> <item>")
  end
end, "list - shopping lists (add/remove/show/new/delete)")
