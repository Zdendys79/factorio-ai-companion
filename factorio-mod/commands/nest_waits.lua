-- A clearing's order that waits at its gather point for what its fight lacks (factorio-ai docs/combat.md 3.5;
-- P28: an attack ends only by lack of ammunition or health, never by the clock, and its supplies are
-- oversized) -- for commands/nest_clear.lua.
--
-- Why: more units at the nest than reckoned ended the order for a few magazines or turrets; everybody walked
-- home, the kit was made, all walked back, and the nest had grown meanwhile.
-- What:
-- - starts(order, why, need): the order waits from now on, its members out of the units' sight at the gather
--   point: what each of them is short of (`need`: step_cause.need) and the others have no spare of is fetched
--   by one of them for all -- magazines and turrets, handed on there -- or, what cannot be handed on, by her
--   who lacks it. Whether it does: not where a recipe of it is locked, nobody makes it, nobody would stay
--   there, or no way leads there. Once one has left for it, the others wait for her at the base (elsewhere):
--   fewer than the attack takes, they are caught in the open by the units they came for. From inside the nest
--   (phase "fight") all leave it together, its units on their heels, and she goes once they are at the gather
--   point. No `need`: it has what it waited for and its judge is not done yet (nest_arc_search): nobody goes,
--   it is judged anew at the next look;
-- - elsewhere(order): its wait goes to the gather point nearest to the base that every member has a way to;
--   whether there is one: asked when one leaves to fetch and when the way of one is barred meanwhile;
-- - look(order): asked at every look: true once all are back together with it -- the attack is judged
--   anew --, false and why when nobody makes it (its asks were released: arms_release) or she has no way
--   back; nil: it waits on, for as long as that takes;
-- - move(order, cid, e): her move there: magazines handed on through a gun turret (nest_supply); nil: none
--   due; false and why when that fails;
-- - still_short(need): what the companions the record `need` names still lack of it now, as such a record;
--   nil: nothing;
-- - is_asked(order): whether the fight of `order` still asks its members for their kit: released
--   (arms_release), nobody makes it;
-- - told(order): why it waits and the needs of those who fetch, as the controller asks for their kits
--   (/fac_clear status; src/rl/clearing.py); nil: it does not wait.
-- One who fetches is let go of the order (storage.nest_clear) but stays its member: her kit is a task of
-- hers.
-- order.short = {why, rows = the needs, out = {[cid] = {[item] = how many she comes back with}}, fetched =
-- the same in words, together = true until all who left the nest are at the gather point}.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local combat_arms = require("commands.combat_arms")
local arrival = require("commands.nest_arrival")
local Asks = require("commands.arms_asks")
local gathering = require("commands.nest_gather")
local giving = require("commands.nest_order")
local safety = require("commands.nest_safety")
local step_cause = require("commands.step_cause")
local supply = require("commands.nest_supply")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local turrets_left = require("commands.nest_turret_left")

local M = {}

M.UNMADE = "; the base does not make it"

local AMMO, TURRET = arms_kept.AMMO, arms_kept.TURRET

-- The needs of the record `need`, its first and the further ones.
local function rows_of(need)
  local rows = { need }
  for _, row in ipairs(need.more or {}) do
    rows[#rows + 1] = row
  end
  return rows
end

-- The members of `order` who stand, by cid.
local function members_of(order)
  local out = {}
  for _, m in ipairs(safety.members()) do
    out[m.cid] = order.members[m.cid] and m or nil
  end
  return out
end

-- How many of `item` each member of `rows` who is short of it still lacks, by cid.
local function lacks_of(rows, members, item)
  local out = {}
  for _, row in ipairs(rows) do
    local m = row.item == item and members[row.member]
    local lacks = m and row.count - safety.held(m, item) or 0
    if lacks > 0 then
      out[row.member] = lacks
    end
  end
  return out
end

-- How many magazines of one kind her body `e` has in its bag at most, that kind, and how many magazines of a
-- kit (safety.held) one of it is worth: what is loaded in her gun stays hers.
local function most_in_bag(e)
  local main, most, kind = e.get_main_inventory(), 0, nil
  for _, magazine in ipairs(arms_kept.FIRED) do
    local held = main.get_item_count(magazine)
    if held > most then
      most, kind = held, magazine
    end
  end
  kind = kind or AMMO
  return most, kind, combat_arms.magazine_rounds(kind, kind) / combat_arms.magazine_rounds(AMMO, kind)
end

function M.still_short(need)
  local members, short = {}, nil
  for _, m in ipairs(safety.members()) do
    members[m.cid] = m
  end
  for _, row in ipairs(rows_of(need)) do
    local lacks = lacks_of({ row }, members, row.item)[row.member]
    if lacks then
      local left = step_cause.need(row.kind, row.member, row.item, row.count, row.count - lacks)
      short = step_cause.also(short, left)
    end
  end
  return short
end

-- What the others of `members` can hand on of `item`, by cid: what each holds beyond what a fight and the
-- needs `rows` ask of her (`lacks`: lacks_of) -- of magazines those in her bag, where she has a turret to put
-- them into.
local function spare_of(order, rows, members, item, lacks)
  local asked, out = {}, {}
  for _, row in ipairs(rows) do
    asked[row.member] = row.item == item and row.count or asked[row.member]
  end
  for cid, m in pairs(members) do
    local spare = safety.held(m, item) - math.max(Asks.most(m.e.unit_number, item), asked[cid] or 0)
    if item == AMMO then
      local count, _, worth = most_in_bag(m.e)
      spare = supply.can_lay(order, cid, order.gather) and math.min(spare, math.floor(count * worth)) or 0
    end
    out[cid] = not lacks[cid] and spare > 0 and spare or nil
  end
  return out
end

-- How many entries the table `set` has.
local function size_of(set)
  local entries = 0
  for _ in pairs(set) do
    entries = entries + 1
  end
  return entries
end

-- The sum of `counts`.
local function sum_of(counts)
  local sum = 0
  for _, count in pairs(counts) do
    sum = sum + count
  end
  return sum
end

-- Whether every item of `rows` can be made by `force`.
local function is_makeable(rows, force)
  for _, row in ipairs(rows) do
    if not tools.enabled(force, row.item) then
      return false
    end
  end
  return true
end

-- What is to be fetched by `fetcher` for all of `members`, by item: the magazines and turrets they are short
-- of together -- one magazine more for each handed on: it stays in the turret --, and a turret to hand the
-- magazines through where she has none.
local function fetched_for_all(order, rows, members, fetcher)
  local out = {}
  for _, item in ipairs({ TURRET, AMMO }) do
    local lacks = lacks_of(rows, members, item)
    local handed = item == AMMO and size_of(lacks) or 0
    local count = sum_of(lacks) + handed - sum_of(spare_of(order, rows, members, item, lacks))
    out[item] = count > 0 and count or nil
  end
  if out[AMMO] and not supply.can_lay(order, fetcher, order.gather) then
    out[TURRET] = out[TURRET] or 1
  end
  return out
end

-- The one of `members` who fetches for all: one who goes anyway (`out`), else the nearest to the base of
-- `order`.
local function carrier(order, members, out)
  local best, least
  for cid, m in pairs(members) do
    local way = out[cid] and -1 or u.distance(m.e.position, order.base)
    if not best or way < least or (way == least and cid < best) then
      best, least = cid, way
    end
  end
  return best
end

-- Who of `members` fetches what for the needs `rows` ({[cid] = {[item] = how many she comes back with}}).
local function fetching(order, rows, members)
  local out = {}
  for _, row in ipairs(rows) do
    if row.item ~= AMMO and row.item ~= TURRET and members[row.member] then
      out[row.member] = out[row.member] or {}
      out[row.member][row.item] = row.count
    end
  end
  local cid = carrier(order, members, out)
  local for_all = fetched_for_all(order, rows, members, cid)
  if next(for_all) then
    out[cid] = out[cid] or {}
    for item, count in pairs(for_all) do
      out[cid][item] = arms_kept.carried(members[cid].e, item) + count
    end
  end
  return out
end

-- The members of `order` who fetch let go, the others bound to it.
local function bind(order)
  for cid in pairs(order.members) do
    giving.orders()[cid] = not order.short.out[cid] and order or nil
  end
end

function M.is_asked(order)
  local asked = false
  Asks.keep(function(record)
    asked = asked or (order.camp ~= nil and record.camp == order.camp.id)
    for unit in pairs(record.units or {}) do
      asked = asked or order.units[unit] == true
    end
    return true
  end)
  return asked
end

-- The gather point of `order` moved back toward the base, watch by watch, to the last one no farther off it
-- than the one before that every member has a way to; whether there is one -- with none it stays.
function M.elsewhere(order)
  local gather, back = order.gather, order.back
  local _, m = next(members_of(order))
  local found, nearest, tried = false, math.huge, 0
  while m do
    tried = tried + threat.WATCH
    order.back = tried
    local point = gathering.order_point(order, m.e)
    local gap = point and u.distance(point, order.base)
    if not point or gap > nearest then
      break
    end
    order.gather, nearest = point, gap
    if not gathering.reroute(order, safety.members()) then
      gather, back, found = point, tried, true
    end
  end
  order.gather, order.back = gather, back
  return found
end

-- Those of `members` who fetch for the wait of `order` (`out`: fetching) let go, told once.
local function send(order, out)
  if next(out) and M.elsewhere(order) then
    -- (handed on there: a turret laid by the old point is of no use)
    out = fetching(order, order.short.rows, members_of(order))
  end
  local short, fetched = order.short, next(out) and Asks.in_words(out) or "nothing, handed on among them"
  if fetched ~= short.fetched then
    log(string.format("[ai-companion] clearing: tick=%d the attack on (%.0f,%.0f) waits at (%.0f,%.0f): "
      .. "%s -- fetched: %s", game.tick, order.x, order.y, order.gather.x, order.gather.y, short.why,
      fetched))
  end
  short.out, short.fetched, short.together = out, fetched, nil
  bind(order)
end

function M.starts(order, why, need)
  if not need then
    order.short.why, order.short.out = why, {}
    order.placed = turrets_left.adopt(order.units) -- (booked as its members were let go)
    bind(order)
    return true
  end
  local members, rows = members_of(order), rows_of(need)
  local cid, m = next(members)
  if not (cid and need.item and M.is_asked(order)) or not is_makeable(rows, m.e.force) then
    return false
  end
  local out = fetching(order, rows, members)
  if size_of(out) >= size_of(members) or gathering.reroute(order, safety.members()) then
    return false
  end
  local inside, before = order.phase == "fight", order.short and order.short.fetched
  order.short = { why = why, rows = rows, out = {}, fetched = before, together = inside or nil }
  order.phase, order.placed, order.handed = "gather", turrets_left.adopt(order.units), nil
  if inside then
    bind(order)
  else
    send(order, out)
  end
  return true
end

-- Whether body `e` holds all of `items` ({[item] = count}).
local function holds_all(e, items)
  for item, count in pairs(items) do
    if arms_kept.carried(e, item) < count then
      return false
    end
  end
  return true
end

-- The members of `order` who have what they fetched bound to it again -- a gather point one of them has no
-- way to any more gives way to another --; why one of them has no way back, or nil.
local function back_in(order)
  local back = false
  for cid, items in pairs(order.short.out) do
    if holds_all(u.body(cid), items) then
      order.short.out[cid], back = nil, true
    end
  end
  if not back then
    return nil
  end
  bind(order)
  local refused = gathering.reroute(order, safety.members())
  return refused and not M.elsewhere(order) and refused or nil
end

-- The member who hands magazines on now -- who has the most to spare --, and what she lays for whom
-- (nest_supply.lay's `due`); nil: nobody is short whom another can supply.
local function handing(order)
  local members = members_of(order)
  local lacks = lacks_of(order.short.rows, members, AMMO)
  local giver, spare
  for cid, count in pairs(spare_of(order, order.short.rows, members, AMMO, lacks)) do
    if not giver or count > spare or (count == spare and cid < giver) then
      giver, spare = cid, count
    end
  end
  if not giver then
    return nil
  end
  local _, kind, worth = most_in_bag(members[giver].e)
  local most = math.floor(spare / worth)
  for cid, count in pairs(most >= supply.FEWEST and lacks or {}) do
    if not supply.ready_for(order, cid) then
      local laid = math.min(most, math.ceil(count / worth) + 1) -- (one stays in the turret)
      return giver, { cid = cid, count = laid, ammo = kind }
    end
  end
  return nil
end

-- Whether magazines laid ready for a member of `order` wait to be taken.
local function lies_ready(order)
  for cid in pairs(order.members) do
    if supply.ready_for(order, cid) then
      return true
    end
  end
  return false
end

function M.look(order)
  if not M.is_asked(order) then
    return false, order.short.why .. M.UNMADE
  end
  if order.short.together then
    if arrival.gathered(order) then
      send(order, fetching(order, order.short.rows, members_of(order)))
    end
    return nil
  end
  local no_way = back_in(order)
  if no_way then
    return false, no_way
  elseif next(order.short.out) or not arrival.gathered(order) or lies_ready(order) or handing(order) then
    return nil
  end
  return true
end

function M.move(order, cid, e)
  if not arrival.gathered(order) then
    return nil
  end
  local taken = supply.take(order, cid, e, order.gather)
  if taken then
    return taken
  end
  local giver, due = handing(order)
  if giver ~= cid then
    return nil
  end
  return supply.lay(order, cid, e, order.gather, due)
end

function M.told(order)
  if not order.short then
    return nil
  end
  local need
  for cid, items in pairs(order.short.out) do
    local e = u.body(cid)
    for item, count in pairs(e and items or {}) do
      local held = arms_kept.carried(e, item)
      need = step_cause.also(need, step_cause.need(Asks.kind_of(item), cid, item, count, held))
    end
  end
  return order.short.why, need
end

return M
