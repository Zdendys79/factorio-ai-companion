-- A nest clearing's backline placed, fought beside and picked up (factorio-ai docs/combat.md 3.5;
-- P28, his words: the mod places a turret, fills it with ammunition at once and moves on or places
-- the next; the companions come back to the backline and run round it so that its turrets destroy
-- the units). The plan:
-- commands/nest_backline.lua.
--
-- Why: the units are the turrets' targets, not hers; each turret stands where the judge counted it.
-- What:
-- - place_move(order, cid, e, forward): member `cid`'s next move placing her spots of the backline
--   (`forward` false) or inside the nest (true): her walk to her reach of the spot -- a backline
--   spot's from behind it, round the arc, never across its inside (nest_backline_way; a walk that
--   does not move her told, false and why once neither way round leads there) -- (off it to the
--   backline's home when she stands on it), what stands on it cleared
--   (P7: nest_backline_fell; what does not come away gives the spot up) -- every backline
--   spot's of every member before any turret is set, and none set -- nor, the first time, walked to from
--   the gather point -- while a seen unit is within a unit's sight of a spot -- the whole backline moved,
--   spots and home, by the judge's own tests with the units seen then (set_hold, looked_over,
--   nest_backline.resite; the order breaks off only when no place is left; P28, all placed and filled in
--   one go before anything rouses the nest) --,
--   another member
--   standing on it waited for (every wait told once a cause: "backline: #N at (x,y) waits: ..."),
--   the turret placed from her inventory and filled with its magazines
--   from her main inventory and her ammo slots, as the judge counts them (turret_place.place:
--   taken first, given back when it cannot stand; only what went in taken); a spot where it
--   cannot stand given up for the next one on its arc (false and why once TRIES x the spots were
--   given up; at once when she holds no turret; a spot inside the nest dropped instead); nil once
--   she has none left;
-- - work(order, e): the ticks the placing still takes -- every turret to be set again: her run to it round
--   the arc, its mining and a look; every spot not yet placed: her run to it (from there or the gather point,
--   spot to spot), what stands on it cleared (nest_turret_spots.fell_ticks; then a second run: all are
--   cleared before any is set) and a look each for its turret set and for its fill, and her run to every
--   standing one short of its magazines: less of it is the order's progress (clear_progress.idle);
-- - resite(order, e): the whole backline moved before any turret of it stands, by the judge's own tests
--   as the nest is seen now (nest_backline.resite; `e` a member's body): whether it moved, else why and
--   whether its search carried on;
-- - open(order, cid, forward): the indices of her spots of that kind no turret was set at (`cid` nil: every
--   member's); set_turret(order, cid, e, i): her turret set at spot `i` and filled, booked; or nil and why;
-- - drop_open(order): the backline spots no turret was set at given up: the fight begins with those that
--   stand;
-- - under_worms(order, e): whether a worm of the nest reaches the backline's home, a spot of it still open or
--   a turret of it set;
-- - placed(order, forward): whether every spot of that kind had its turret placed; unready(order): why the
--   backline cannot take the lure yet -- its place still searched, a spot not placed (what holds each
--   member), or a standing backline turret short of its magazines (each member fills her own from what she
--   carries: place_move, once her spots stand) -- or nil (P28: the lure never starts before the backline is
--   armed);
-- - armed(order): whether a turret of the backline (no forward one) stands holding ammo -- her
--   refuge (P28); none placed, or none armed, is no refuge;
-- - armed_one(order, rec): ... whether its turret `rec` of order.placed is such a one;
-- - counted(order): how many turrets of the backline (no forward one) stand, armed or empty, and how many
--   of all it had no enemy destroyed (those her side took back for their magazines too);
-- - by_home(order, e): whether she stands at the backline's home (within HOME_BACK: behind its arc);
--   at_backline(order, e): ... with an armed turret of it standing: only there is a fight hers to take, in
--   their range she is not yet (P28: the run back to them is a flight, never an engagement);
-- - round(order, cid, e, reach): her step round the backline's home (combat_dodge.orbit at a
--   spot's gap) once she is within `reach` (the combat loop's refuge reach) of it, armed
--   while she fights units there; nil away from it;
-- - pickup, pending, check, book, on_died, inside, loaded, driven_off: the turrets picked up
--   (commands/nest_backline_pickup.lua);
-- - adopted(order): an earlier order's turrets the order adopted (order.placed) marked as the
--   backline judged them (nest_backline_adopt.standing): a kept one stands as a backline turret, a moving
--   one is picked up by its placer before she places her spots (place_move), its turret set again;
--   any other (`left`: nearer the nest) stands where it is, no turret of the backline (neither
--   filled nor her refuge), picked up once the nest is done;
-- - order.placed = {{turret, spot, placer, move, left, died}} (died: the enemies destroyed it).
local u = require("commands.init")
local command_args = require("commands.command_args")
local tools = require("commands.combat_tools")
local spots = require("commands.nest_turret_spots")
local turret_place = require("commands.turret_place")
local dodge = require("commands.combat_dodge")
local fell = require("commands.nest_backline_fell")
local load = require("commands.nest_backline_load")
local rearm = require("commands.nest_backline_rearm")
local pickup = require("commands.nest_backline_pickup")
local seen_map = require("commands.seen_map")
local still_line = require("commands.combat_still_line")
local backline_of = require("commands.nest_backline")
local backline_line = require("commands.nest_backline_line")
local safety = require("commands.nest_safety")
local threat = require("commands.combat_threat")
local way = require("commands.nest_backline_way")
local waits = way.waits
local walks = require("commands.walk")
local arrival = require("commands.nest_arrival")
local closest_in = require("commands.nearest").closest_in
local HOME_BACK = backline_line.HOME_BACK

local M = {}

M.pickup, M.pending, M.check, M.book = pickup.pickup, pickup.pending, pickup.check, pickup.book
M.on_died, M.inside, M.loaded, M.driven_off = pickup.on_died, pickup.inside, pickup.loaded, pickup.driven_off

-- Whether spot `i` had its turret placed in this order, or was dropped (a spot inside the nest
-- that failed).
local function done_at(order, i)
  if order.backline.spots[i].dropped then
    return true
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.spot == i then
      return true
    end
  end
  return false
end

function M.open(order, cid, forward)
  local out = {}
  for i, spot in ipairs(order.backline and order.backline.spots or {}) do
    local hers = cid == nil or spot.placer == cid
    if hers and (spot.forward or false) == forward and not done_at(order, i) then
      out[#out + 1] = i
    end
  end
  return out
end

-- Spot `i` given up for the next one on its arc: true, or false and why once TRIES x the spots
-- were given up.
local function next_spot(order, e, i)
  local backline = order.backline
  local spot = backline.spots[i]
  backline.moved = (backline.moved or 0) + 1
  local taken = {}
  for _, other in ipairs(backline.spots) do
    taken[#taken + 1] = other
  end
  local radius = u.distance(backline.centre, spot)
  local found = backline.moved <= spots.TRIES * #backline.spots
    and spots.pick(e.surface, e.force, backline.centre, spot, radius, 1, taken)
  if not found then
    return false, string.format("place: no spot left for the backline (%d given up)", backline.moved)
  end
  found[1].placer, found[1].forward = spot.placer, spot.forward
  backline.spots[i] = found[1]
  return true
end

function M.resite(order, e)
  local group = {}
  for _, m in ipairs(safety.members()) do
    group[#group + 1] = order.members[m.cid] and m.nums and m or nil -- (no round: no gun judged)
  end
  local evo = game.forces.enemy.get_evolution_factor(e.surface)
  local moved, why, carried =
    backline_of.resite(group, order.parts, evo, order.gather, order.backline, order.placed)
  if moved then
    for _, rec in ipairs(order.placed or {}) do
      rec.spot = nil -- (the spots are others now)
    end
    M.adopted(order) -- (its adopted turrets judged anew: one off the new arc is set again)
  end
  return moved, why, carried
end

-- Why: the arc is judged before she sees the nest's resting units, and those by their nest are
-- expected -- they end no order (what ends it is a unit coming for her, or more units than the
-- order reckoned with: nest_clear); her placing in their sight would rouse them. What: the whole
-- backline moved -- its spots and home sited anew by the judge's own tests, the units seen now
-- among them (nest_backline.resite) -- at most TRIES times: "wait" (she walks on; its search
-- carried on: the next look goes on with it), or the refusal when no place is left.
local function out_of_sight(order, e, spot, seen)
  local backline = order.backline
  backline.resited = (backline.resited or 0) + 1
  local moved, why, carried = false, "moved " .. spots.TRIES .. " times", false
  if backline.resited <= spots.TRIES then
    moved, why, carried = M.resite(order, e)
  end
  if moved or carried then
    return "wait", string.format("%d unit(s) in sight of the spot at (%.0f,%.0f): the backline %s",
      #seen, spot.x, spot.y, moved and "moved" or "searched on")
  end
  local text = "place: %d unit(s) in sight of the backline's spot at (%.0f,%.0f), the nearest at "
    .. "(%.0f,%.0f): nothing set -- %s"
  return string.format(text, #seen, spot.x, spot.y, seen[1].position.x, seen[1].position.y, why)
end

-- The first backline spot no turret was set at that a seen unit is within a unit's sight of, and the units
-- that are; nil with none.
local function sighted(order, e)
  for _, i in ipairs(M.open(order, nil, false)) do
    local spot = order.backline.spots[i]
    local seen = seen_map.seen_units(e.surface, spot, order.backline.sight or 0)
    if #seen > 0 then
      return spot, seen
    end
  end
  return nil
end

-- Why no member leaves for the backline yet, as set_hold: its spots lie in the units' sight as they are seen
-- from the gather point -- a walk along the arc to find that out is what wakes them. Asked till it is clear
-- once: from then on where a turret is to stand (set_hold).
local function looked_over(order, e)
  if order.backline.clear or order.setting then
    return nil
  end
  local spot, seen = sighted(order, e)
  if spot then
    return out_of_sight(order, e, spot, seen)
  end
  order.backline.clear = true
  return nil
end

-- Why the backline is not set yet (P28: every turret placed and filled in one go, before anything
-- rouses the nest): a backline spot of the order -- any member's -- still holding trees or rocks,
-- or an earlier order's turret still to be picked up and set again ("wait" and what it waits for:
-- they come first), or seen units within a unit's sight of a spot (out_of_sight: the backline
-- moved, "wait" and why; no place left: its refusal); nil once its first turret may stand -- kept
-- for the order (order.setting): the rest follow at once.
local function set_hold(order, e)
  if order.setting then
    return nil
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.move and rec.turret.valid then
      local p = rec.turret.position
      return "wait", string.format("#%d's turret at (%.0f,%.0f) to be set again first", rec.placer, p.x, p.y)
    end
  end
  for _, i in ipairs(M.open(order, nil, false)) do
    local spot = order.backline.spots[i]
    if #spots.blockers(e.surface, spot) > 0 then
      return "wait", string.format("the trees or rocks on #%d's spot at (%.0f,%.0f) first",
        spot.placer or 0, spot.x, spot.y)
    end
  end
  local spot, seen = sighted(order, e)
  if spot then
    return out_of_sight(order, e, spot, seen)
  end
  order.setting = true
  return nil
end

-- Her move under the hold `hold`, `cause` (set_hold, looked_over): her wait, or the refusal.
local function held_by(order, cid, e, hold, cause)
  if hold == "wait" then
    return waits(order, cid, e, cause)
  end
  return false, hold
end

-- Spot `i` cannot take her turret for the cause `why`: the next one on its arc is hers and she looks
-- on, or false and the cause that ends her placing.
local function give_up(order, e, i, why)
  local moved, none = next_spot(order, e, i)
  return moved and { stand = true } or false, why or none
end

-- Her clearing of `obstacle` off spot `i` (commands/nest_backline_fell.lua): her walk to it, then her
-- work on it; the spot given up when it does not come away.
local function clear_spot(order, cid, e, i, obstacle)
  local spot = order.backline.spots[i]
  local stand = fell.stand(order.backline, e, spot, obstacle)
  if stand then
    if spot.forward then
      return { walk = stand }
    end
    return way.go(order, cid, e, stand)
  end
  local move, why = fell.move(order, cid, e, obstacle)
  if move then
    return move
  end
  why = string.format("place: the spot at (%.0f,%.0f) not cleared: %s", spot.x, spot.y, why)
  log(string.format("[ai-companion] backline: #%d gives a spot up -- %s", cid, why))
  return give_up(order, e, i, why)
end

function M.set_turret(order, cid, e, i)
  local backline = order.backline
  local spot = backline.spots[i]
  local turret, why = turret_place.place(e, spot, backline.ammo, backline.each)
  if not turret then
    return nil, why
  end
  order.placed = order.placed or {}
  order.placed[#order.placed + 1] = { turret = turret, spot = i, placer = cid }
  local text = "[ai-companion] backline: #%d set a turret at (%.1f,%.1f) holding %d of %d magazines"
  log(string.format(text, cid, spot.x, spot.y, turret.get_item_count(backline.ammo), backline.each))
  return turret
end

-- Her move at spot `i` within her reach (module header); nil once its turret stands.
local function at_spot(order, cid, e, i)
  local backline = order.backline
  local spot = backline.spots[i]
  local obstacle = closest_in(spots.blockers(e.surface, spot), e.position)
  if obstacle then
    return clear_spot(order, cid, e, i, obstacle)
  end
  if u.distance(e.position, spot) < spots.SPOT_GAP then -- (she stands on it: gathered on the arc)
    return { walk = way.stand(backline, e, spot, command_args.reach(e) - 0.5) }
  end
  local ready = spots.state(e.surface, e.force, spot)
  if ready == "fell" then
    return waits(order, cid, e, string.format("a member stands on the spot at (%.0f,%.0f)", spot.x, spot.y))
  end
  if backline_of.free_turrets({ cid = cid, e = e }) < 1 then
    return false, "turret: none left in her inventory" -- (no spot's fault: the order cannot go on)
  end
  local hold, cause = nil, nil
  if not spot.forward then
    hold, cause = set_hold(order, e)
  end
  if hold then
    return held_by(order, cid, e, hold, cause)
  end
  local turret, why
  if ready then
    turret, why = M.set_turret(order, cid, e, i)
  end
  if not turret then
    return give_up(order, e, i, why)
  end
  return nil
end

function M.work(order, e)
  local run, from, look = 0, order.gather, threat.LOOK_TICKS
  for _, rec in ipairs(order.placed or {}) do
    if rec.move and rec.turret.valid then
      local route = way.route(order.backline, from, rec.turret.position)
      run = run + walks.way_length(from, route) / threat.run_speed(e) + look
        + spots.mine_ticks(e, rec.turret, look)
      from = rec.turret.position
    end
  end
  for i, spot in ipairs(order.backline.spots) do
    if not done_at(order, i) then
      local walk = walks.way_length(from, way.route(order.backline, from, spot)) / threat.run_speed(e)
      local clears = spots.fell_ticks(e, spot, look)
      run, from = run + (clears > 0 and 2 or 1) * walk + clears + 2 * look, spot
    end
  end
  local short = {}
  for _, rec in ipairs(order.placed or {}) do
    if load.lacks(order, rec, order.backline.each) > 0 then
      short[#short + 1] = rec.turret.position
    end
  end
  return math.ceil(run + walks.way_length(from, short) / threat.run_speed(e) + 2 * look * #short)
end

-- The backline spots no turret was set at, each with its placer and her last step for it (order.steps).
local function open_spots(order)
  local out = {}
  for _, i in ipairs(M.open(order, nil, false)) do
    local spot = order.backline.spots[i]
    local step = (order.steps or {})[spot.placer] or "no step"
    out[#out + 1] = string.format("(%.0f,%.0f) of #%s: %s", spot.x, spot.y, tostring(spot.placer), step)
  end
  return table.concat(out, ", ")
end

function M.unready(order)
  if order.unsited then
    return "the backline not placed (its place is searched anew)"
  elseif not M.placed(order, false) then
    local at = arrival.each(order, way.held(order))
    return string.format("the backline not placed (%s; open spots %s)", at, open_spots(order))
  end
  for _, rec in ipairs(order.placed or {}) do
    local each = order.backline.each
    local short = load.lacks(order, rec, each)
    if short > 0 then
      local p = rec.turret.position
      local text = "the backline not armed: its turret at (%.1f,%.1f) holds %d of %d magazines"
      return string.format(text, p.x, p.y, each - short, each)
    end
  end
  return nil
end

function M.adopted(order)
  local moving = order.backline and order.backline.moving or {}
  local kept = order.backline and order.backline.kept or {}
  for _, rec in ipairs(order.placed or {}) do
    local unit = rec.turret.valid and rec.turret.unit_number -- (one picked up: gone)
    rec.move = unit and moving[unit] or nil
    rec.left = unit and rec.spot == nil and not (moving[unit] or kept[unit]) or nil
  end
end

-- Her spots of that kind not yet placed, by index: those still holding trees or rocks first (all
-- felled before any is set: set_hold), then the rest; of each the one she went to before, then the nearest
-- to her first -- in the judge's order she crossed the whole arc, its set turrets in her way, for each.
local function due_spots(order, cid, e, forward)
  local uncleared, rest = {}, {}
  local going = (order.going or {})[cid]
  local function sooner(a, b)
    if a == going or b == going then
      return a == going and b ~= going
    end
    local all, at = order.backline.spots, e.position
    local da, db = u.distance(at, all[a]), u.distance(at, all[b])
    return da < db or da == db and a < b
  end
  for _, i in ipairs(M.open(order, cid, forward)) do
    local list = #spots.blockers(e.surface, order.backline.spots[i]) > 0 and uncleared or rest
    list[#list + 1] = i
  end
  table.sort(uncleared, sooner)
  table.sort(rest, sooner)
  for _, i in ipairs(rest) do
    uncleared[#uncleared + 1] = i
  end
  return uncleared
end

-- Her step `move` at spot `i`: the spot she goes on with (due_spots), told at the order's end (open_spots).
local function note_step(order, cid, i, move)
  local goal, kind = move and move.walk, move and next(move) or "refused"
  order.steps, order.going = order.steps or {}, order.going or {}
  order.going[cid] = i
  order.steps[cid] = string.format("spot %d, %s%s", i, kind,
    goal and string.format(" to (%.1f,%.1f), %s", goal.x, goal.y, still_line.walk_of(cid)) or "")
end

-- Her move at the next spot of hers of that kind not yet placed (place_move), nil with none.
local function spot_move(order, cid, e, forward)
  local reach = command_args.reach(e) - 0.5
  for _, i in ipairs(due_spots(order, cid, e, forward)) do
    local spot = order.backline.spots[i]
    local far = u.distance(e.position, spot) > reach
    if far and not forward then
      local move, why = way.go(order, cid, e, way.place_stand(order.backline, e, spot))
      note_step(order, cid, i, move)
      return move, why
    end
    local move, why
    if far then -- (a danger on her way: a worm that joined the nest since the spot was chosen falls first)
      move = way.safe_walk(order, e, u.toward(spot, e.position, reach - u.ARRIVE))
    else
      move, why = at_spot(order, cid, e, i)
    end
    if move == false and forward then
      spot.dropped = true -- (a turret inside the nest is optional: never the order's end)
      log(string.format("[ai-companion] backline: #%d's spot inside the nest dropped: %s", cid, why))
    elseif move ~= nil then
      note_step(order, cid, i, move)
      return move, why
    end
  end
  return nil
end

function M.place_move(order, cid, e, forward)
  if forward then
    return spot_move(order, cid, e, true)
  elseif order.unsited then
    return waits(order, cid, e, "its place is searched anew off the nest's new structures")
  end
  local move, why = M.pickup(order, cid, e, "moving") -- (off the arc: picked up to be set again)
  if move ~= nil then
    return move, why
  end
  local hold, cause = looked_over(order, e)
  if hold then
    return held_by(order, cid, e, hold, cause)
  end
  move, why = spot_move(order, cid, e, false)
  if move ~= nil then
    return move, why
  end
  return rearm.fill(order, cid, e)
end

function M.drop_open(order)
  for _, i in ipairs(M.open(order, nil, false)) do
    order.backline.spots[i].dropped = true
  end
end

function M.under_worms(order, e)
  local at, worms = { order.backline.home }, way.standing_worms(order)
  for _, i in ipairs(M.open(order, nil, false)) do
    at[#at + 1] = order.backline.spots[i]
  end
  for _, rec in ipairs(order.placed or {}) do
    at[#at + 1] = load.stands(order, rec) and rec.turret.position or nil
  end
  for _, place in ipairs(at) do
    if not threat.off_worms(e, place, worms) then
      return true
    end
  end
  return false
end

function M.placed(order, forward)
  return #M.open(order, nil, forward) == 0
end

-- Whether `rec` is a backline turret of the order (nest_backline_load.stands) and armed (combat_tools.armed).
function M.armed_one(order, rec)
  return load.stands(order, rec) and tools.armed(rec.turret)
end

function M.counted(order)
  local standing, undestroyed = 0, 0
  for _, rec in ipairs(order.placed or {}) do
    standing = standing + (load.stands(order, rec) and 1 or 0)
    undestroyed = undestroyed + (load.of_line(order, rec) and not rec.died and 1 or 0)
  end
  return standing, undestroyed
end

-- The backline's turrets as read (place, valid, ammo), logged once when an armed backline reads
-- unarmed: what took her refuge (the next run's evidence).
local function lost_refuge(order)
  local parts = {}
  for _, rec in ipairs(order.placed or {}) do
    local t = rec.turret
    parts[#parts + 1] = t.valid and string.format("(%.0f,%.0f) %d", t.position.x, t.position.y,
      load.magazines_in(t)) or "gone"
  end
  log("[ai-companion] backline: its armed turrets read unarmed: " .. table.concat(parts, ", "))
end

function M.armed(order)
  local backline = order.backline
  if not backline then
    return false
  end
  for _, rec in ipairs(order.placed or {}) do
    if M.armed_one(order, rec) then
      order.was_armed = true
      return true
    end
  end
  if order.was_armed then
    order.was_armed = nil
    lost_refuge(order)
  end
  return false
end

function M.by_home(order, e)
  return u.distance(e.position, order.backline.home) <= HOME_BACK
end

function M.at_backline(order, e)
  return M.armed(order) and M.by_home(order, e)
end

function M.round(order, cid, e, reach)
  if not (M.armed(order) and u.distance(e.position, order.backline.home) <= math.max(reach, HOME_BACK)) then
    return nil
  end
  return { step = dodge.round_refuge(cid, e, order.backline.home) }
end

return M
