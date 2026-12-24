-- The way to a nest or a camp judged before the companions are sent (factorio-ai docs/combat.md
-- 3.5; P28: the danger of a way is judged before it is walked; P25: a failed step is never
-- repeated with nothing changed) -- for commands/nest_clear.lua.
--
-- Why: an order whose way turns out barred only on the walk takes every companion from her work and
-- back for nothing, and the same order given again ends at the same place. Nothing is ordered to a
-- gather point a way of the order cannot lead to or on from; the target is gathered for at another
-- point round it, and with none left it waits until the ground's answer is another.
-- What:
-- - site(order, group): the gather point of `order` ({si, x, y, base, parts | camp}) for `group`: the
--   first of TURNS round the target (nest_gather.order_point) that no kept bar holds, whose leg on
--   to the target enters no reach of a structure outside its fight, and every member has a way to;
--   none: the first one a way leads to from the base (its members without a way are called home).
--   order.gather and order.turn set, no kept bar changed; {ways, cannot, why} (nest_gather.ways'), or
--   nil and why: "no gather point: ..." (none out of every danger), "barred: ..." (no way leads to any
--   of them from the base itself: only another structure's end, another place of the target, a group
--   moved on or another backline changes it);
-- - refused(plan, why): the answer to an order refused with `why`. A refusal for the backline's place
--   (RESTS_ON_POINT: its home, the lure's run to it, its arc) rests on the side the group gathers on:
--   the point is kept as barred and the next order is judged for another one ("gather: ..."; an arc
--   with no place answers as it is: the controller goes past such a nest meanwhile). With every
--   point barred the target's bars that rest on a backline are dropped, so the next order is judged
--   afresh -- the backline follows the turrets and units of its time;
-- - onward(order, group): after the judge -- nil, or why the order is not given ("gather: ..."): a
--   member's walk from the gather point to her turrets' places or to the backline's home, by the
--   way she goes there (nest_backline_way), enters the reach of a structure that is a danger while
--   the backline is placed (every one but the order's own spawners: nest_clear_reads.fighting); the
--   point is kept as barred, so the next order is judged for another one, till every point was;
-- - note(order, cid, e, rests, why): the order ended for member `cid`'s way (`why` and what it rests
--   on: nest_gather.move's refusal, or `true` for no way to a gather point moved back): the point it
--   was given to kept as barred, with the way that failed;
-- - storage.clear_barred = {{si, x, y, turn, gather, base, walk, cid, why, route | from | units, skip}}:
--   the gather points kept as barred, each by its target (x, y) and its turn round it -- an order's
--   point moves back, and its place shifts with her speed --, with the test that failed: the way's
--   points `route` (the structures `skip` holds by unit aside), a member's way from the place `from`
--   to `gather`, or the judge's refusal of the backline there, which stands while every part `units`
--   of the fight does -- asked again at every order: one whose answer changed bars nothing, and is
--   dropped as the next one is kept.
local u = require("commands.init")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local backline_way = require("commands.nest_backline_way")
local command_args = require("commands.command_args")
local nest_book = require("commands.nest_book")

local M = {}

-- degrees round the target its gather point is tried at, off the side of the base: nearest first
M.TURNS = { 0, 30, -30, 60, -60 }
-- the head of the answer that the next order goes on with (src/rl/clear_refusal.py carried_on)
local CARRIED = "gather: another point is judged at the next order: "
-- the judge's refusals of the backline's place (commands/nest_backline.lua)
local RESTS_ON_POINT = { "^home: ", "^lure: ", "^place: none " }
local ARC_LEGS = 16 -- the most legs of a walk round a backline's arc (half a circle takes fewer)

-- The structure or group the way through `route` enters for her body `e` (the exact leg test of her
-- walks: combat_flight), the structures `skip` holds aside, or nil.
local function entered(e, route, walk, skip)
  if not skip then
    return flight_way.way_enters(e, route, walk)
  end
  for i = 2, #route do
    local rec = flight_way.nest_on_leg(e, route[i - 1], route[i], skip)
    if rec then
      return rec
    end
  end
  return nil
end

-- Whether the kept bar `bar` still stands for her body `e`: the test that failed fails again.
local function stands(bar, e)
  if bar.route then
    return entered(e, bar.route, bar.walk, bar.skip) ~= nil
  end
  if bar.units then
    for _, unit in ipairs(bar.units) do
      if not nest_book.entity_of(unit) then
        return false
      end
    end
    return true
  end
  local member = { cid = bar.cid, e = e, at = bar.from }
  local _, cannot = gathering.ways({ member }, bar.base, bar.gather, bar.walk)
  return #cannot > 0
end

-- Whether the kept bar `bar` is one of the target of `order`.
local function of_target(bar, order)
  return bar.si == order.si and u.distance(bar, order) < u.ARRIVE
end

-- Whether the kept bar `bar` is one of the gather point `order` starts from.
local function of_point(bar, order)
  return of_target(bar, order) and bar.turn == (order.turn or 0)
end

-- Why the gather point `order` starts from is kept as barred for her body `e`, or nil.
local function kept(order, e)
  for _, bar in ipairs(storage.clear_barred or {}) do
    if of_point(bar, order) and stands(bar, e) then
      return bar.why
    end
  end
  return nil
end

-- The kept bars `drops` holds for taken out.
local function drop(drops)
  local bars = storage.clear_barred or {}
  for i = #bars, 1, -1 do
    if drops(bars[i]) then
      table.remove(bars, i)
    end
  end
  storage.clear_barred = bars
end

-- The gather point of `order` kept as barred by `bar` ({cid, why, route | from | units, skip}), the
-- bars of that point and those whose answer changed for her body `e` dropped.
local function keep(order, bar, e)
  bar.si, bar.x, bar.y, bar.turn = order.si, order.x, order.y, order.turn or 0
  bar.gather, bar.base, bar.walk = order.gather, order.base, gathering.walk_of(order)
  drop(function(old)
    return of_point(old, order) or (old.si == bar.si and not stands(old, e))
  end)
  storage.clear_barred[#storage.clear_barred + 1] = bar
end

-- Why the straight leg from the gather point of `order` on to its target enters the reach of a
-- structure that is none of its fight's (a camp's fight has none, its walk goes to the camp's centre:
-- commands/nest_fight.lua), or nil.
local function onward_barred(order, e)
  local own = {}
  for _, rec in ipairs(order.parts) do
    own[rec.unit] = true
  end
  local rec = entered(e, { order.gather, { x = order.x, y = order.y } }, nil, own)
  local text = "way: the way on from (%.0f,%.0f) enters the reach of %s at (%.0f,%.0f)"
  return rec and string.format(text, order.gather.x, order.gather.y, rec.name, rec.x, rec.y) or nil
end

-- `group` as if every member stood at the base.
local function from_base(group, base)
  local out = {}
  for i, m in ipairs(group) do
    out[i] = { cid = m.cid, e = m.e, at = base }
  end
  return out
end

-- One gather point of `order` (order.turn) judged for `group`: its ways (nest_gather.ways'), or nil
-- and why it is barred.
local function judged(order, group)
  local e = group[1].e
  local barred = kept(order, e) or onward_barred(order, e)
  if barred then
    return nil, barred
  end
  local walk = gathering.walk_of(order)
  local ways, cannot, why = gathering.ways(group, order.base, order.gather, walk)
  if #cannot > 0 then
    local _, never, base_why = gathering.ways(from_base(group, order.base), order.base, order.gather, walk)
    if #never > 0 then
      return nil, base_why
    end
  end
  return { ways = ways, cannot = cannot, why = why }
end

function M.site(order, group)
  local e, found, barred = group[1].e, nil, nil
  for _, turn in ipairs(M.TURNS) do
    order.turn = turn
    order.gather = gathering.order_point(order, e)
    local answer, why
    if order.gather then
      answer, why = judged(order, group)
    end
    if answer and #answer.cannot == 0 then
      return answer
    end
    found = found or (answer and { answer = answer, turn = turn, gather = order.gather })
    barred = barred or why
  end
  if found then
    order.turn, order.gather = found.turn, found.gather
    return found.answer
  end
  order.turn, order.gather = nil, nil
  if barred then
    -- (its own head: no call home changes it; the first member's reason alone)
    return nil, "barred: " .. barred:gsub("; also: .*", ""):gsub("^%a+: ", "")
  end
  return nil, "no gather point: every point toward the base, no farther from it than the nest, is in danger"
end

-- Whether the judge's refusal `why` rests on the gather point its backline faces.
local function rests_on_point(why)
  for _, head in ipairs(RESTS_ON_POINT) do
    if why:find(head) then
      return true
    end
  end
  return false
end

function M.refused(plan, why)
  if why:find("^barred: ") then
    drop(function(bar)
      return of_target(bar, plan) and (bar.skip or bar.units) ~= nil
    end)
    return why
  end
  if not rests_on_point(why) then
    return why
  end
  local units = {}
  for i, rec in ipairs(plan.parts) do
    units[i] = rec.unit
  end
  keep(plan, { why = why, units = units }, plan.group[1].e)
  return why:find("^place: ") and why or CARRIED .. why
end

-- The walk of a member from the gather point of `order` to `target` as she goes there: round the
-- backline's arc, never across it.
local function arc_route(order, target)
  local route = { order.gather }
  repeat
    route[#route + 1] = backline_way.toward(order.backline, route[#route], target)
  until route[#route] == target or #route > ARC_LEGS
  return route
end

-- Where member `m` goes from the gather point of `order` while its backline is placed: the places she
-- sets its turrets from, and its home. A turret inside the nest (nest_backline_forward) is set in the
-- fight, from the nest's own ground: no part of this way.
local function stands_of(order, m)
  local reach = command_args.reach(m.e) - 0.5
  local out = { order.backline.home }
  for _, spot in ipairs(order.backline.spots) do
    if spot.placer == m.cid and not spot.forward then
      out[#out + 1] = backline_way.stand(order.backline, m.e, spot, reach)
    end
  end
  return out
end

-- The spawners of `order` by unit: no danger to her while its backline is placed.
local function own_spawners(order)
  local out = {}
  for _, rec in ipairs(order.parts) do
    out[rec.unit] = rec.type ~= "turret" or nil
  end
  return out
end

function M.onward(order, group)
  if not order.backline then
    return nil
  end
  local skip = own_spawners(order)
  for _, m in ipairs(group) do
    for _, target in ipairs(stands_of(order, m)) do
      local route = arc_route(order, target)
      local rec = entered(m.e, route, nil, skip)
      if rec then
        local why = string.format("#%d at (%.0f,%.0f): her way to the backline enters the reach of %s at "
          .. "(%.0f,%.0f)", m.cid, order.gather.x, order.gather.y, rec.name, rec.x, rec.y)
        keep(order, { cid = m.cid, why = "way: " .. why, route = route, skip = skip }, m.e)
        return CARRIED .. why
      end
    end
  end
  return nil
end

function M.note(order, cid, e, rests, why)
  if rests == nil then
    return -- (her walk given up by the walker: no way judged)
  end
  local bar = { cid = cid, why = why }
  if type(rests) == "table" then
    bar.route = rests
  else
    bar.from = { x = e.position.x, y = e.position.y }
  end
  keep(order, bar, e)
end

return M
