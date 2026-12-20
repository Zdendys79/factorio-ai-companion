-- A nest clearing by the companions together (factorio-ai docs/combat.md 3.5; P28: the companions
-- destroy the enemies' bases together, as one group, systematically): the controller picks the
-- nest and when (src/rl/clearing.py), the mod judges whether the group is safe there
-- (commands/nest_safety.lua) and carries it out as one errand of each member's combat loop
-- (commands/combat_errand.lua).
--
-- Why: one companion alone is never sent; the group's guns together clear what one cannot.
-- What:
-- - order(x, y): the nest at (x, y) ordered to every companion (nest_safety.members) when the
--   group is safe there, else why not -- "gun: ...", "ammo: ...", "unarmed: #cid", "peaceful",
--   "no nest", "no companion", "no gather point: ...";
-- - the order's phases: "gather" -- every member walks to the gather point (the nest's danger,
--   combat_numbers.danger, + WORM_MARGIN off its structures' box, on the side of the base, out of
--   every seen nest's danger); once
--   every one stands within her walk's arrival (u.ARRIVE) of it, "fight"; past the gather
--   deadline (WALK_SLACK x the farthest member's run) it ends "not gathered"; "fight" -- each
--   member: healed to HEAL_SHARE first, then the worms one by one, the nearest to her first,
--   then the spawners: she walks to her stand off it (nest_safety.stand_off) and shoots it; below
--   RESERVE she flees from it; the units that come are each loop's (engage, or flee: any
--   member's flight ends the order for all, `interrupt`); the order's deadline (ENGAGE_SLACK x the
--   fight's seconds) renewed at every structure killed and while a member's health rises as she
--   heals, past it with neither it ends "stalemate"; a member gone ends it; a worm the guns cannot
--   clear is fought by the order's technique (nest_safety's judge, commands/nest_worm_fight.lua:
--   grenades or turret creep, circling in its range), the turrets picked up before the order ends
--   (an order ending earlier books them for a pick-up of their own: commands/nest_turret_left.lua;
--   a member under the reserve flees before any pick-up);
-- - step(cid, c, nums): her next move ({walk}, {stand}, {target}, {flee}), nil with no order;
-- - sweep(): every open order's bounds kept at each look of the loop (combat_loop.tick), whether or
--   not a member reaches her errand; migrate(): what an older version saved in another shape
--   dropped (on_configuration_changed and every sweep);
-- - deadline(cid), owns(cid) (the order's structures by unit number: the loop reads them as the
--   step's, not as threats to keep off), interrupt(cid, c, why);
-- - storage.nest_clear[cid] = the group's order {x, y, units, members, phase, gather, left, health,
--   span, deadline} (one table, every member's key); storage.nest_cleared = {outcome =
--   done|interrupted, why, x, y, tick} (the last order's end).
--
-- /fac_clear <x> <y> | stop | status -> {ok, why} | {stopped} | {order, last}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local ArmsKeep = require("commands.arms_keep")
local combat_log = require("commands.combat_log")
local worm_fight = require("commands.nest_worm_fight")
local turrets_left = require("commands.nest_turret_left")

local M = {}

local function orders()
  storage.nest_clear = storage.nest_clear or {}
  return storage.nest_clear
end

-- Whether `order` has the shape this version writes (an order saved by an older one has not).
local function current(order)
  return type(order) == "table" and type(order.members) == "table" and order.phase ~= nil
end

-- The group's order `order` ended (`outcome`, `why`) for every member, their clearing keeps dropped.
local function finish(order, outcome, why)
  storage.nest_cleared = { outcome = outcome, why = why, x = order.x, y = order.y, tick = game.tick }
  worm_fight.check(order)
  turrets_left.book(order.placed, order.technique and order.technique.holder)
  for cid in pairs(order.members) do
    orders()[cid] = nil
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid then
      ArmsKeep.for_clearing(c, nil)
      ArmsKeep.for_items(c, nil)
      local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
      combat_log.change(cid, c.entity, "clear-" .. outcome, about, why)
    end
  end
end

-- The gather point of the nest `parts` on surface `si` (module header): off the box's centre
-- toward `base` by the danger, WORM_MARGIN and the box's half diagonal (its corners' reach), then
-- on toward the base by u.ARRIVE while it lies in any seen nest's danger; nil when no point on
-- that way to the base is out of every danger.
local function gather_point(si, parts, base)
  local x1, y1, x2, y2, danger = math.huge, math.huge, -math.huge, -math.huge, 0
  for _, rec in ipairs(parts) do
    x1, y1, x2, y2 = math.min(x1, rec.x), math.min(y1, rec.y), math.max(x2, rec.x), math.max(y2, rec.y)
    danger = math.max(danger, numbers.danger(rec.name))
  end
  local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
  local dx, dy = base.x - cx, base.y - cy
  local length = math.sqrt(dx * dx + dy * dy)
  dx, dy = length > 0 and dx / length or 1, length > 0 and dy / length or 0
  local off = danger + threat.WORM_MARGIN + math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2) / 2
  repeat
    local point = { x = cx + dx * off, y = cy + dy * off }
    if not nest_book.danger_at(si, point) then
      return point
    end
    off = off + u.ARRIVE
  until off > length
  return nil
end

function M.order(x, y)
  local group = safety.members()
  local first = group[1]
  if not first then
    return nil, "no companion"
  end
  local surface = first.e.surface
  if surface.peaceful_mode then
    return nil, "peaceful"
  end
  local parts = nest_book.members(surface.index, { x = x, y = y })
  if not parts then
    return nil, "no nest"
  end
  local why, seconds, technique = safety.judge(group, parts, game.forces.enemy.get_evolution_factor(surface))
  if why then
    return nil, why
  end
  local gather = gather_point(surface.index, parts, first.e.force.get_spawn_position(surface))
  if not gather then
    return nil, "no gather point: the way to the base lies in a seen nest's danger"
  end
  local order = { x = x, y = y, units = {}, members = {}, phase = "gather", gather = gather, left = #parts }
  order.technique = technique
  local run = 0
  for _, rec in ipairs(parts) do
    order.units[rec.unit] = true
  end
  order.placed = turrets_left.adopt(order.units) -- (an earlier order's turrets on this nest)
  for _, m in ipairs(group) do
    order.members[m.cid] = true
    orders()[m.cid] = order
    ArmsKeep.for_clearing(m.c, nil)
    ArmsKeep.for_items(m.c, nil)
    run = math.max(run, u.distance(m.e.position, gather) / prototypes.entity[m.e.name].running_speed)
    local about = string.format("nest=(%.0f,%.0f) parts=%d", x, y, #parts)
    combat_log.change(m.cid, m.e, "clear", about, "ordered")
  end
  order.span = math.ceil(threat.ENGAGE_SLACK * seconds * 60)
  order.deadline = game.tick + math.ceil(threat.WALK_SLACK * run)
  return true
end

function M.owns(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.units or nil
end

function M.deadline(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.deadline
end

function M.interrupt(cid, _c, why)
  local order = orders()[cid]
  if order and current(order) then
    finish(order, "interrupted", why)
  end
end

-- The order's structures standing: worms first, then spawners, each list nearest her first.
local function standing(order, e)
  local worms, spawners = {}, {}
  for unit in pairs(order.units) do
    local part = game.get_entity_by_unit_number(unit)
    if part and part.valid then
      local list = part.type == "turret" and worms or spawners
      list[#list + 1] = { entity = part, distance = u.distance(e.position, part.position) }
    else
      order.units[unit] = nil
    end
  end
  local function nearest(a, b)
    return a.distance < b.distance
  end
  table.sort(worms, nearest)
  table.sort(spawners, nearest)
  return worms[1] or spawners[1], #worms + #spawners
end

-- The members' characters, or nil when one is gone.
local function bodies(order)
  local out = {}
  for cid in pairs(order.members) do
    local c = storage.companions and storage.companions[cid]
    if not (c and c.entity and c.entity.valid) then
      return nil
    end
    out[#out + 1] = c.entity
  end
  return out
end

-- Whether every member stands at the gather point.
local function gathered(order, members)
  for _, body in ipairs(members) do
    if u.distance(body.position, order.gather) > u.ARRIVE then
      return false
    end
  end
  return true
end

-- Whether the fight's deadline is renewed now: a structure killed, a member's health rising, or a
-- technique's act (a grenade thrown, a turret placed: nest_worm_fight).
local function progress(order, left, members)
  local health = 0
  for _, body in ipairs(members) do
    health = health + body.health
  end
  local moved = left < order.left or health > (order.health or math.huge) or order.acted
  order.left, order.health, order.acted = left, health, nil
  return moved
end

-- The order's phase moved on and its bounds kept (module header): its members' characters, or
-- nil when it ended -- a member gone, every structure killed, or past its deadline.
local function settle(order)
  local members = bodies(order)
  if not members then
    finish(order, "interrupted", "a member is gone")
    return nil
  end
  if order.phase == "gather" then
    if gathered(order, members) then
      order.phase, order.deadline = "fight", game.tick + order.span
    elseif game.tick > order.deadline then
      finish(order, "interrupted", "not gathered")
      return nil
    end
    return members
  end
  local _, left = standing(order, members[1])
  if left == 0 and not worm_fight.pending(order) then
    finish(order, "done", "every structure killed")
    return nil
  end
  if progress(order, left, members) then
    order.deadline = game.tick + order.span
  end
  if game.tick > order.deadline then
    finish(order, "interrupted", "stalemate")
    return nil
  end
  return members
end

-- Her move in the fight (module header).
local function fight(order, cid, e, nums)
  local target = standing(order, e)
  if target and e.health < threat.RESERVE_SHARE * e.max_health then
    return { flee = target.entity.position }
  end
  local picking = worm_fight.pickup(order, cid, e)
  if picking then
    return picking
  end
  if not target then
    return { stand = true } -- (every structure killed: the holder picks up her turrets)
  end
  local range = safety.stand_off(nums)
  local move, why = worm_fight.move(order, cid, e, target)
  if move == false then
    finish(order, "interrupted", why)
    return nil
  end
  if move then
    return move
  end
  local reach = numbers.reach(target.entity.name) + threat.WORM_MARGIN
  if target.distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  if target.distance <= range then
    return { target = target.entity }
  end
  local p, q = e.position, target.entity.position
  local t = range / target.distance
  return { walk = { x = q.x + (p.x - q.x) * t, y = q.y + (p.y - q.y) * t } }
end

function M.step(cid, c, nums)
  local order = orders()[cid]
  if not (order and settle(order)) then
    return nil
  end
  if not nums then
    finish(order, "interrupted", "unarmed: #" .. cid)
    return nil
  end
  if order.phase == "gather" then
    local there = u.distance(c.entity.position, order.gather) <= u.ARRIVE
    return there and { stand = true } or { walk = order.gather }
  end
  return fight(order, cid, c.entity, nums)
end

-- What an older version saved and this one cannot carry on, dropped: an order of another shape
-- (each member's keep released) and a last end of another shape.
function M.migrate()
  local cleared = storage.nest_cleared
  if cleared ~= nil and (type(cleared) ~= "table" or cleared.outcome == nil) then
    storage.nest_cleared = nil
  end
  for cid, order in pairs(orders()) do
    if not current(order) then
      orders()[cid] = nil
      local c = storage.companions and storage.companions[cid]
      if c then
        ArmsKeep.for_clearing(c, nil)
        ArmsKeep.for_items(c, nil)
      end
    end
  end
end

-- Every open order's bounds kept at each look of the loop, whether or not a member reaches her
-- errand (an engagement or a defence comes first in her loop).
function M.sweep()
  M.migrate()
  turrets_left.sweep()
  local seen = {}
  for _, order in pairs(orders()) do
    if not seen[order] then
      seen[order] = true
      settle(order)
    end
  end
end

commands.add_command("fac_clear", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local _, order = next(orders())
    if w[1] == "stop" then
      if order then
        finish(order, "interrupted", "stopped")
      end
      u.json_response({ stopped = true })
      return
    end
    if w[1] == "status" then
      local open = order
        and { x = order.x, y = order.y, left = order.left, phase = order.phase, deadline = order.deadline }
      u.json_response({ order = open, last = storage.nest_cleared })
      return
    end
    local x, y = tonumber(w[1]), tonumber(w[2])
    if not (x and y) then
      u.json_response({ error = "usage: /fac_clear <x> <y> | stop | status" })
      return
    end
    if order then
      u.json_response({ ok = false, why = "an order is open" })
      return
    end
    local ok, why = M.order(x, y)
    u.json_response({ ok = ok == true, why = why })
  end)
end)

return M
