-- A nest clearing's backline (zazemi) judged and planned (factorio-ai docs/combat.md 3.5; P28, his
-- words: far enough from the nest that its units are not triggered, at least three gun turrets --
-- more for more units -- in an arc whose centre lies about at the nest, each filled with
-- ammunition; the companions trigger the units and come back to it, its turrets kill them).
--
-- Why: the units are moving targets the turrets kill best; the companions' job is the fixed ones.
-- Where the turrets stand: commands/nest_backline_line.lua.
-- What:
-- - judge(group, parts, evo, gather, near, whole): the backline the group places, or nil, why not, what
--   the members lack for it -- turrets and repair packs at once (step_cause.need, also: every "needs N"
--   below has its record there) -- and the backline it lacks them for, its spots shared out evenly (their
--   magazines are asked with them: nest_safety); nil, nil when the fight meets no unit or the group
--   can have none (the gun turret neither researched nor held: the guns alone are judged then, nest_safety).
--   The turrets' count: the fewest, at least MIN_TURRETS, with which every unit the fight meets -- the nest's
--   defenders or the units seen near it, whichever more, and the camps booked there (`near`:
--   nest_crowd.near, at the strength they proved: nest_units_judge.fought) -- all at once neither take the
--   group below its reserve nor destroy a turret while the turrets and the guns kill them
--   (nest_units_judge.defenders_why), none: "gun: ..." the last count's cause; their magazines of the
--   strongest kind the members hold enough of for it, else of the one they hold most of: a line for a kind
--   nobody has stands empty; each turret's its share of the rounds they fire, `near.kit` times over
--   (fight_kit), as the packs for the damage they take;
--   their line and its home, or why there is none (nest_backline_line.site);
--   each spot given to the member who places it, by what she holds (cid order); short of turrets:
--   "turret: #cid needs N gun turrets, holds H" -- each member's share, short of it or not, what the fight
--   asks of her (arms_asks.want), `whole`: with the spare ones of a whole kit (oversized) -- and the
--   magazines are her ammo (nest_safety's ammo rule counts them);
--   with the repair packs usable (nest_backline_repair: the recipe unlocked or one held), the packs
--   the kept turrets' missing health and the damage the judge counts on each turret take; short:
--   "repair: #cid needs N repair packs, holds H" (each member's share, asked the same way);
--   {spots = {{x, y, placer}}, each, ammo, count, home, centre, radius, kept, moving, packs,
--   sight (the defenders' vision: nest_backline_place.set_hold)};
-- - MOST: the most gun turrets a companion sets down about her in one look: as many as surely fit side by
--   side behind her within her stand (combat_flight.STAND; the turrets' grid takes up to a tile);
-- - oversized(count, group, kit): the turrets of a whole kit for a fight `count` of them win: `kit` such
--   fights' (fight_kit), as far as the members of `group` set them down (MOST each) -- a reckoned win is an
--   inexact number, and the turrets come back;
-- - sized(group, parts, evo, turret, near): the fewest gun turrets `turret` that win, or nil and why none do;
-- - grown(parts, near): what it is sized for: the units of `near` and one more of each spawner of `parts` --
--   they breed on while the group walks there, and one unit past the reckoned ended the order;
-- - usable(group): whether the group may have gun turrets (the recipe unlocked, or one held);
-- - free_turrets(m): the gun turrets member `m` ({cid, e}) holds that no task of hers reserved (a
--   defence group's: free_stock.of_step) -- the one count of the turrets she may set down
--   at a nest or a camp: the backline and its forward turrets, a camp's kit and her stand;
-- - camp_kit(group, count, holds): why a member lacks her even share of the `count` gun turrets a camp's
--   kit takes (nest_camp_judge.judge; `holds(m)`: those she has for her stand, camp_stand.holds)
--   ("turret: #cid needs N gun turrets, holds H"), or nil, each member's share asked of her (arms_asks);
-- - the turrets an earlier order left standing at the nest: nest_backline_adopt (kept, moving);
-- - resite(group, parts, evo, gather, backline, placed): the backline moved whole before any turret stands,
--   by the judge's own tests (nest_backline_line.site) for its whole count -- the turrets the order adopted
--   (`placed`, nest_clear's order.placed) judged anew on the new arc (kept, moving), the new spots given as
--   the judge gives them, the forward spots kept as far as its members' turrets still fill them; true, or
--   false, why and whether its search carried on;
-- - give_spots(group, line, home, given, spare): the members who place the new spots `line.at` with their
--   home at `home` given (assign): each by her free gun turrets and the standing ones of hers she picks up
--   (`line.moving`: fetch_few), past `given` (cid -> her spots given already); why the group is short of them
--   and of `spare` more in its hands (nil: none; "turret: ...") and its need, or nil;
-- - magazines(backline, cid): the magazines member `cid` loads into her spots.
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")
local Asks = require("commands.arms_asks")
local Free = require("commands.free_stock")
local arms_kept = require("commands.arms_kept")
local adopting = require("commands.nest_backline_adopt")
local backline_line = require("commands.nest_backline_line")
local load = require("commands.nest_backline_load")
local repair = require("commands.nest_backline_repair")
local flight_way = require("commands.combat_flight")
local gap = require("commands.nest_turret_spots").SPOT_GAP
local step_cause = require("commands.step_cause")

-- what a member may lack of the backline: its refusal's kind and words
local TURRETS = { kind = "turret", text = "turret: #%d needs %d gun turrets, holds %d" }
local PACKS = { kind = "repair", text = "repair: #%d needs %d repair packs, holds %d" }

local M = {}

M.MIN_TURRETS = 3 -- his word: at least three gun turrets in the backline
M.STAND_TURRETS = 2 -- his word: one or two beside one who fights alone (combat_stand_judge)
M.MOST = 2 * math.floor(math.sqrt((flight_way.STAND - 1) ^ 2 - gap ^ 2) / gap) + 1

function M.oversized(count, group, kit)
  return math.max(count, math.min(math.ceil(kit * count), M.MOST * #group))
end

function M.free_turrets(m)
  local held = tools.held(m.e, tools.TURRET)
  return math.max(0, (Free.of_step({ cid = m.cid }, tools.TURRET, held)))
end

-- The gun turrets member `m` has for the backline: her free ones and those of an earlier order
-- she picks up to set again (`moving`: cid -> count).
local function turrets_of(m, moving)
  return M.free_turrets(m) + (moving[m.cid] or 0)
end

function M.usable(group)
  return tools.usable(group, tools.TURRET)
end

function M.grown(parts, near)
  local spawners = 0
  for _, rec in ipairs(parts) do
    spawners = spawners + (rec.type == "unit-spawner" and 1 or 0)
  end
  local out = {}
  for key, value in pairs(near or {}) do
    out[key] = value
  end
  out.live = math.max(units.defenders(parts), out.live or 0) + spawners
  return out
end

-- The fewest turrets (at least MIN_TURRETS) that win the fight of every unit it meets beside the
-- group (`near`: nest_crowd.near, `grown`), the rounds they fire and the damage each takes; or nil and
-- the last count's cause.
function M.sized(group, parts, evo, turret, near)
  local beside = { turret = turret, on_turret = units.on_turret(turret) }
  near = M.grown(parts, near)
  local last
  for count = M.MIN_TURRETS, M.MIN_TURRETS + units.fought(parts, near) do
    beside.count = count
    local why, rounds, on_each = units.defenders_why(group, parts, evo, beside, near)
    if not why then
      return count, rounds, on_each
    end
    last = why
  end
  return nil, last
end

-- Why the group lacks `count` of the backline's `item` (`has(m)`: what member `m` has of it;
-- `lacking`: the refusal's kind and words) and the records of all who do (step_cause.need, also), or nil;
-- what the fight takes of each, short of it or not, is asked of her (arms_asks.want).
local function short(group, item, count, has, lacking)
  local total, held = 0, {}
  for i, m in ipairs(group) do
    held[i] = has(m)
    total = total + held[i]
  end
  local share, why, need = math.ceil(count / #group), nil, nil
  for i, m in ipairs(group) do
    local have = held[i]
    Asks.want(m, item, total < count and share or math.min(have, count), have)
    if total < count and have < share then
      why = why or string.format(lacking.text, m.cid, share, have)
      need = step_cause.also(need, step_cause.need(lacking.kind, m.cid, item, share, have))
    end
  end
  return why, need
end

function M.camp_kit(group, count, holds)
  return short(group, tools.TURRET, count, holds, TURRETS)
end

-- The repair packs the backline takes (module header): the kept turrets' missing health and the
-- damage the judge counts on each turret; 0 when the group may have none.
local function packs_for(group, plan, on_each, kept_turrets)
  if not repair.usable(group) then
    return 0
  end
  local missing = (on_each or 0) * plan.count
  for _, turret in ipairs(kept_turrets) do
    missing = missing + turret.max_health - turret.health
  end
  return repair.packs(missing)
end

-- Each spot of `list` from the first without a placer given to a member, in cid order, up to
-- the free turrets she has beyond the spots she has (`taken`: cid -> spots given).
local function assign(group, list, taken, moving)
  local i = 1
  for _, m in ipairs(group) do
    local free = turrets_of(m, moving) - (taken[m.cid] or 0)
    while free > 0 and list[i] do
      if not list[i].placer then
        list[i].placer, free = m.cid, free - 1
        taken[m.cid] = (taken[m.cid] or 0) + 1
      end
      i = i + 1
    end
  end
end

-- Of the left turrets of `line` that can be set again only as many kept in line.moving as the group's free
-- ones, past those `given`, lack for its new spots: the nearest to `home` first. Why: each is a walk round
-- the nest while the other member waits; one not needed stands where it is till the nest is done -- how many
-- do.
local function fetch_few(group, line, given, home)
  local lacks, near = #line.at, {}
  for _, m in ipairs(group) do
    lacks = lacks - math.max(0, M.free_turrets(m) - (given[m.cid] or 0))
  end
  for unit, rec in pairs(line.moving) do
    near[#near + 1] = { unit = unit, distance = u.distance(rec.turret.position, home) }
  end
  table.sort(near, function(a, b)
    return a.distance < b.distance or a.distance == b.distance and a.unit < b.unit
  end)
  for i, one in ipairs(near) do
    line.moving[one.unit] = i <= lacks and line.moving[one.unit] or nil
  end
  return math.max(0, #near - math.max(0, lacks))
end

function M.give_spots(group, line, home, given, spare)
  local stay = fetch_few(group, line, given, home) -- (theirs still: of the spare)
  local at, by_cid = line.at, {}
  for _, rec in pairs(line.moving) do
    by_cid[rec.holder] = (by_cid[rec.holder] or 0) + 1
  end
  local function turrets_has(m)
    return turrets_of(m, by_cid) - (given[m.cid] or 0)
  end
  local why, need = short(group, tools.TURRET, #at + math.max(0, (spare or 0) - stay), turrets_has, TURRETS)
  if not why then
    assign(group, at, given, by_cid)
  end
  return why, need
end

-- The spots inside the nest (`spots`' forward ones) whose turrets their members still hold beyond those they
-- place in the backline (`given`: cid -> count): a help that takes the backline's turrets is none.
local function forward_kept(group, spots, given)
  local spare, out = {}, {}
  for _, m in ipairs(group) do
    spare[m.cid] = M.free_turrets(m) - (given[m.cid] or 0)
  end
  for _, spot in ipairs(spots) do
    if spot.forward and not spot.dropped and (spare[spot.placer] or 0) > 0 then
      out[#out + 1], spare[spot.placer] = spot, spare[spot.placer] - 1
    end
  end
  return out
end

function M.resite(group, parts, evo, gather, backline, placed)
  local _, centre = nest_book.extent(parts) -- (the nest may have grown)
  local plan = { count = backline.count, centre = centre, sight = backline.sight,
    ammo = backline.ammo, each = backline.each }
  local turret = tools.turret(group[1].e.force, backline.ammo)
  local line, unsited, carried =
    backline_line.site(group, parts, evo, plan, gather, turret, adopting.of_order(placed))
  if not line then
    return false, unsited, carried
  end
  local at, given = line.at, {}
  local why = M.give_spots(group, line, plan.home, given)
  if why then
    return false, why, false
  end
  for _, spot in ipairs(forward_kept(group, backline.spots, given)) do
    at[#at + 1] = spot
  end
  backline.spots, backline.home, backline.radius = at, plan.home, plan.radius
  backline.centre, backline.wide = plan.centre, plan.wide
  adopting.mark(backline, line.kept, line.moving)
  return true
end

-- The spots `at` of a backline short of turrets shared out evenly.
local function share_out(group, at)
  for i, spot in ipairs(at) do
    spot.placer = group[(i - 1) % #group + 1].cid
  end
end

-- The kinds of magazines the members of `group` carry, the strongest first, with how many ({ammo, held}).
local function kinds_held(group)
  local bodies, out = {}, {}
  for i, m in ipairs(group) do
    bodies[i] = m.e
  end
  for i = #arms_kept.FIRED, 1, -1 do
    local ammo = arms_kept.FIRED[i]
    local held = load.held(bodies, ammo)
    out[#out + 1] = held > 0 and { ammo = ammo, held = held } or nil
  end
  return #out > 0 and out or { { ammo = group[1].kit.ammo, held = 0 } }
end

-- The line of `ammo` that wins: {ammo, turret, count, each, on_each}, or nil and why none does.
local function line_with(group, parts, evo, near, ammo)
  local force = group[1].e.force
  local turret = tools.turret(force, ammo)
  if not turret then
    return nil, "turret: no gun turret fires " .. ammo
  end
  local count, rounds, on_each = M.sized(group, parts, evo, turret, near)
  if not count then
    return nil, rounds .. tools.lifts(force, ammo) -- (the refusal names what lifts it, B1)
  end
  local each = math.max(1, math.ceil((near.kit or 1) * rounds / count / turret.magazine - 1e-9))
  return { ammo = ammo, turret = turret, count = count, each = each, on_each = on_each }
end

-- The line that wins with the strongest kind of magazines the group holds enough of, else with the one it
-- holds the most of; or nil and why the strongest does not win.
local function line_of(group, parts, evo, near)
  local best, most, why = nil, -1, nil
  for _, kind in ipairs(kinds_held(group)) do
    local line, lost = line_with(group, parts, evo, near, kind.ammo)
    if line and kind.held >= line.count * line.each then
      return line
    elseif line and kind.held > most then
      best, most = line, kind.held
    end
    why = why or lost
  end
  return best, why
end

function M.judge(group, parts, evo, gather, near, whole)
  if units.fought(parts, near) == 0 or not M.usable(group) then
    return nil, nil
  end
  local chosen, lost = line_of(group, parts, evo, near)
  if not chosen then
    return nil, lost
  end
  local kit, turret = near.kit or 1, chosen.turret
  local _, centre = nest_book.extent(parts) -- (the arc's centre)
  local plan = { each = chosen.each, ammo = chosen.ammo, count = chosen.count, centre = centre,
    sight = backline_line.sight(units.kinds_of(parts, evo, near)) }
  local left = adopting.left_at(nest_book.units_of(parts))
  local line, unsited = backline_line.site(group, parts, evo, plan, gather, turret, left)
  if not line then
    return nil, unsited
  end
  local spare = whole and M.oversized(plan.count, group, kit) - plan.count or 0
  local why, need = M.give_spots(group, line, plan.home, {}, spare)
  if why then
    share_out(group, line.at)
  end
  plan.packs, plan.spots = packs_for(group, plan, kit * chosen.on_each, line.turrets), line.at
  local function packs_has(m)
    return tools.held(m.e, repair.PACK)
  end
  local no_packs, packs = short(group, repair.PACK, plan.packs, packs_has, PACKS)
  if why or no_packs then
    return nil, why or no_packs, step_cause.also(need, packs), plan
  end
  adopting.mark(plan, line.kept, line.moving)
  return plan
end

function M.magazines(backline, cid)
  local n = 0
  for _, spot in ipairs(backline and backline.spots or {}) do
    n = n + (spot.placer == cid and backline.each or 0)
  end
  return n
end

return M
