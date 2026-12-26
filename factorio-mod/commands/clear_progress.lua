-- The progress of a clearing order (factorio-ai docs/combat.md 3.5; P28: an attack goes on while its members
-- have rounds and health for it) -- for commands/nest_clear.lua.
--
-- Why: a clock ended fights nobody had lost; what ends an attack is spent rounds, spent health or a member's
-- fall. A stretch in which none of that is spent and nothing falls is a fault of ours, never a defeat nor an
-- end: it is told with what each member did, and the attack goes on planned anew
-- (nest_order_end.stands_still).
-- What:
-- - camp(order): a camp's fight read now -- the units standing in its danger at the fight's first
--   look tracked by their unit numbers (a unit passing through later is none of the camp's), each
--   with where it was last seen; a tracked one no longer valid whose last place lay in the fight's
--   area (the camp's danger plus her watch: where she fights it) a kill, one that died elsewhere
--   none: the units alive of them and the kills;
-- - idle(order, pauses): one look at the order: whether its stretch with nothing gained is past IDLE_TICKS.
--   A gain is a structure or a unit fallen, a round fired, a grenade thrown, or less than at any look since
--   the last of those (measures: hurt and healed, loaded and shot empty over and over gains once) of the
--   members' health together, of the way to the gather point, of the backline's placing, of its turrets to
--   pick up, of the magazines it still takes (a line planned for more starts these anew: planned_more); the
--   time a member heals (`pauses`: nest_fight) counts for nothing, one whole heal of each member a stretch
--   (combat_threat.heal_ticks): a heal broken off by a flight again and again is no pause.
--   order.stretch = {phase, since, look, fell, acts, least, healed, at, count, loads}; order.deadline: the
--   tick the stretch ends by;
-- - away(order, members): one companion at the base is enough for its upkeep and research; an order that
--   holds every one (`members`: its bodies) past one no-progress window (nest_gather.BUSY_BOUND_TICKS) from
--   its start (order.first: of one planned anew the first one's) is told once with what the base lacks
--   meanwhile (base_lacks): a [HOLD FAULT], never its end;
-- - outnumbered(order, cid, why): the flight of `cid` for `why` noted: whether the members fled units they do
--   not win more often than they are since something fell last -- those units do not follow to the turrets,
--   and the attack as planned does not win them (order.flights = {fell, count, last = {[cid] = tick}}; one
--   begun again within the quiet after her last is the same flight);
-- - waits_for(order): what its phase waits for, or nil;
-- - told(order): what each member did in the stretch and what its phase waits for, for the fault's line;
-- - on_died(ev): a unit killed near a member of an open order counted (order.unit_kills; events.lua's died
--   hooks), but one the base's own turret killed: that is no gain of the attack;
-- - base_hit(order): an attack on the base proper (a building of ours that is no turret, wall,
--   gate or chest within her watch of its first hit: arms_ready.at_base -- her backline's turrets are no
--   base) hit after the order began, that is a danger there still (attack_book.stands): the order pauses,
--   its members at the defence (P28: the defence of the base first, always), until this is over
--   (nest_order_end.pause, resume); its why, or nil -- none for units that fell to the base's turrets, none
--   for the defence itself (order.defends:
--   commands/base_defence.lua), and what the order's own fight does is no attack: for a camp's order only
--   the hits of a real wave count (attack_book.raided), for a nest's none whose attack
--   began in the danger of one of its structures (combat_numbers.danger).
local u = require("commands.init")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")
local arms = require("commands.combat_arms")
local arrival = require("commands.nest_arrival")
local attack_book = require("commands.attack_book")
local backline_load = require("commands.nest_backline_load")
local base_lacks = require("commands.base_lacks")
local bounded_hold = require("commands.bounded_hold")
local gathering = require("commands.nest_gather")
local arms_ready = require("commands.arms_ready")
local numbers = require("commands.combat_numbers")
local place = require("commands.nest_backline_place")
local strengths = require("commands.nest_strength")
local walks = require("commands.walk")

local M = {}

M.OUTNUMBERED = "fled: outnumbered" -- (the loop's word for a flight from units she does not win)
-- the longest an attack rightly gains nothing but time to heal: a flight past its pursuit, the quiet after it
-- (combat_rest), the way back round the nest and the others gathered for the next round -- twice over
M.IDLE_TICKS = 3600
local QUIET_TICKS = 600 -- (combat_loop's: none seen so long, she resumes after a flight)

function M.camp(order)
  if not order.tracked then
    order.tracked = {}
    for _, unit in ipairs(roam_book.units(game.surfaces[order.si], order.camp)) do
      if unit.unit_number then
        order.tracked[unit.unit_number] = { unit = unit, at = unit.position }
      end
    end
  end
  local area = order.camp.radius + threat.WATCH
  local alive, killed = 0, 0
  for _, rec in pairs(order.tracked) do
    if rec.unit.valid then
      alive, rec.at = alive + 1, rec.unit.position
    elseif u.distance(rec.at, order.camp) <= area then
      killed = killed + 1
    end
  end
  return alive, killed
end

-- What fell for `order` so far: structures and units.
local function fallen(order)
  return (order.killed or 0) + (order.unit_kills or 0)
end

-- What the phase of `order` still has before it that no shot brings nearer (module header: idle).
local function ahead(order)
  if order.phase == "backline" then
    return place.work(order, u.body((next(order.members))))
  end
  local left = 0
  if order.phase == "gather" then
    for cid in pairs(order.members) do
      local e = u.body(cid)
      left = left + (e and walks.way_length(e.position, (order.ways or {})[cid] or { order.gather }) or 0)
    end
    return math.floor(left)
  end
  for _, rec in ipairs(order.placed or {}) do
    left = left + (rec.turret.valid and 1 or 0)
  end
  return left
end

-- The magazines the backline's turrets, and those its members still set beside them, take while it is loaded
-- in the fight, or nil.
local function to_load(order)
  local loads = order.loads
  if not loads then
    return nil
  end
  local left = 0
  for _, magazines in pairs(backline_load.left(order, loads.each)) do
    left = left + magazines
  end
  for _, turrets in pairs(loads.more or {}) do
    left = left + turrets * loads.each
  end
  return left
end

-- Whether the backline of `order` is planned for more than in the stretch `mark`: a load of it begun, or a
-- longer line. Its least is no measure of that work; each is asked for by more units than ever reckoned.
local function planned_more(order, mark)
  local count = order.backline and order.backline.count or 0
  local more = count > mark.count or (order.loads ~= nil and order.loads ~= mark.loads)
  mark.count, mark.loads = math.max(count, mark.count), order.loads or mark.loads
  return more
end

-- What only falls while `order` goes on (module header: idle), where each member stands, and the ticks a
-- whole heal of each of them takes.
local function measures(order)
  local health, at, heals = 0, {}, 0
  for cid in pairs(order.members) do
    local e = u.body(cid)
    if e then
      health, at[cid] = health + e.health, { x = e.position.x, y = e.position.y }
      heals = heals + threat.heal_ticks(e)
    end
  end
  return { ahead = ahead(order), health = health, loads = to_load(order) }, at, heals
end

-- Whether one of `now` (measures) is less than ever in the stretch `mark`, its least kept.
local function lowered(mark, now)
  local lower = false
  for name, value in pairs(now) do
    local least = mark.least[name]
    lower = lower or (least ~= nil and value < least)
    mark.least[name] = math.min(value, least or value)
  end
  return lower
end

function M.idle(order, pauses)
  local fires, fell, acts = strengths.look(order), fallen(order), order.acts or 0
  local now, at, heals = measures(order)
  local mark = order.stretch
  if not mark or mark.phase ~= order.phase or fires or fell > mark.fell or acts > mark.acts then
    order.again = not (mark and fell > mark.fell) and order.again or nil
    mark = { phase = order.phase, since = game.tick, fell = fell, acts = acts, least = now, healed = 0,
      at = at, count = order.backline and order.backline.count or 0, loads = order.loads }
    order.stretch = mark
  elseif planned_more(order, mark) then
    mark.since, mark.at, mark.least = game.tick, at, now
  elseif lowered(mark, now) then
    mark.since, mark.at = game.tick, at
  elseif pauses then
    local rest = math.min(game.tick - mark.look, heals - mark.healed)
    mark.since, mark.healed = mark.since + rest, mark.healed + rest
  end
  mark.look = game.tick
  order.deadline = mark.since + M.IDLE_TICKS
  return game.tick > order.deadline
end

function M.outnumbered(order, cid, why)
  if order.phase ~= "fight" or why ~= M.OUTNUMBERED then
    return false
  end
  local fell, flights, members = fallen(order), order.flights, 0
  if not flights or flights.fell ~= fell then
    flights = { fell = fell, count = 0, last = {} }
    order.flights = flights
  end
  if game.tick - (flights.last[cid] or -M.IDLE_TICKS) < QUIET_TICKS then
    return false
  end
  flights.count, flights.last[cid] = flights.count + 1, game.tick
  for _ in pairs(order.members) do
    members = members + 1
  end
  return flights.count > members
end

-- What the phase of `order` waits for, or nil: its members' walks, its backline's open spots.
function M.waits_for(order)
  if order.phase == "gather" then
    return arrival.ungathered(order)
  end
  return order.phase == "backline" and place.unready(order) or nil
end

function M.told(order)
  local at = order.stretch and order.stretch.at or {}
  local each = arrival.each(order, function(cid, e)
    local kit, rec = arms.armed(e), storage.combat_loop and storage.combat_loop[cid] or {}
    return string.format("%s at (%.0f,%.0f), %.0f tiles from her place at its start, %d rounds, %.0f health",
      rec.doing or rec.state or "nothing", e.position.x, e.position.y,
      at[cid] and u.distance(at[cid], e.position) or 0, kit and kit.rounds or 0, e.health)
  end)
  local waits = M.waits_for(order)
  return waits and each .. "; " .. waits or each
end

-- Whether a companion who stands is no member of `order`.
local function one_at_the_base(order)
  for cid in pairs(storage.companions or {}) do
    if u.body(cid) and not order.members[cid] then
      return true
    end
  end
  return false
end

function M.away(order, members)
  local held = game.tick - (order.first or order.started)
  if order.told or held <= gathering.BUSY_BOUND_TICKS or one_at_the_base(order) then
    return
  end
  local holds = "every companion (%d) away on the order at (%.0f,%.0f)"
  local lacks = base_lacks.told(members[1].force, members[1].surface)
  bounded_hold.fault_once(order, "clearing", string.format(holds, #members, order.x, order.y), held,
    gathering.BUSY_BOUND_TICKS, "the attack goes on; the base lacks meanwhile: " .. lacks)
end

-- Whether point `p` lies within her watch of a member of `order`.
local function near_member(order, p)
  for cid in pairs(order.members) do
    local e = u.body(cid)
    if e and u.distance(e.position, p) <= threat.WATCH then
      return true
    end
  end
  return false
end

-- Whether `killer` (nil: unknown) is a turret that is none of those `order` placed.
local function by_the_base(order, killer)
  if not (killer and killer.valid and killer.type:find("turret", 1, true)) then
    return false
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.turret.valid and rec.turret.unit_number == killer.unit_number then
      return false
    end
  end
  return true
end

function M.on_died(ev)
  local e = ev.entity
  if not (e and e.valid and e.type == "unit" and ev.force and ev.force.name == "player") then
    return
  end
  local seen = {}
  for _, order in pairs(storage.nest_clear or {}) do
    if not seen[order] and near_member(order, e.position) and not by_the_base(order, ev.cause) then
      order.unit_kills = (order.unit_kills or 0) + 1
    end
    seen[order] = true
  end
end

-- The last tick the attack `rec`, begun at the place `first`, was no part of the order's own fight
-- (base_hit), or nil.
local function foreign_hit(order, rec, first)
  if order.camp then
    return attack_book.raided(rec)
  end
  for _, part in ipairs(order.parts or {}) do
    if u.distance(first, part) <= numbers.danger(part.name) then
      return nil
    end
  end
  return rec.last
end

function M.base_hit(order)
  local surface = game.surfaces[order.si]
  local hit = surface and not order.defends and attack_book.hot(order.si, function(rec)
    local first = { surface = surface, position = { x = rec.hx, y = rec.hy } }
    local tick = foreign_hit(order, rec, first.position)
    return tick ~= nil and tick > order.started and game.tick - tick <= attack_book.HOT_TICKS
      and arms_ready.at_base(first) and attack_book.stands(surface, rec.id)
  end)
  local text = "the base is attacked at (%.0f,%.0f): its defence first (P28)"
  return hit and string.format(text, hit.hx, hit.hy) or nil
end

return M
