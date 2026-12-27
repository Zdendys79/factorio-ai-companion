-- What a nest's order reckons with, and the nest grown under it (factorio-ai docs/combat.md 3.5; P28: the
-- companions clear a nest whole, never into units they do not win).
--
-- Why: the enemies build on -- an expansion group sets structure after structure, and ground out of sight
-- at the order shows more once they stand there. A structure the order does not know is none of its fight:
-- every look her own loop flees it and the order sends her back.
-- What:
-- - reckon(order, group, parts, evo, area): what `order` holds itself to till its end, from the
--   structures `parts` standing and the units known in `area` (nest_gather.nest_area): the units it reckons
--   with (order.near, order.reckoned: never fewer than before; order.in_parts, order.evo), what its loss
--   would teach (order.on_loss, order.on_dry: nest_strength);
-- - grown(order, e): the structures first seen since the order was given that its fight meets
--   (nest_gather.parts_of, `e` a member's body) or whose reach covers where the group gathers or its
--   backline's home made its own -- attacked in their turn, no danger to flee --
--   when the order's judge, asked anew with them, still wins: the order reckons anew, the gather point on the
--   walk there and a backline of which nothing stands yet are sited anew off them, as is one a new worm
--   reaches a place of -- with nowhere for it the fight begins with the turrets that stand, where it is won
--   so --; nil. Else why the order ends and what a member lacks ("units: the nest grew by ...; judged anew:
--   ..."): the next order is judged for the nest as it is.
-- order.joined: the structures that joined it so ({[unit] = true});
-- order.entered: the book's count (nest_book.entered) at the last look that found none; order.unsited:
-- the backline's search off the new ones goes on at the next look.
local nest_book = require("commands.nest_book")
local safety = require("commands.nest_safety")
local combat_log = require("commands.combat_log")
local fight = require("commands.nest_fight")
local gathering = require("commands.nest_gather")
local place = require("commands.nest_backline_place")
local threat = require("commands.combat_threat")
local backline_load = require("commands.nest_backline_load")
local backline_rule = require("commands.nest_backline")
local reads = require("commands.nest_clear_reads")
local units_judge = require("commands.nest_units_judge")
local crowds = require("commands.nest_crowd")
local strengths = require("commands.nest_strength")
local u = require("commands.init")

local M = {}

function M.reckon(order, group, parts, evo, area)
  local surface, backline, technique = group[1].e.surface, order.backline, order.technique
  local near = crowds.near(surface, area, parts)
  near.whole = strengths.won(evo, surface, area)
  order.near, order.evo = near, evo
  order.reckoned = math.max(order.reckoned or 0, units_judge.fought(parts, near))
  order.in_parts = units_judge.in_parts(parts, near)
  order.on_loss = strengths.lesson({ parts = parts }, group, evo, near, backline and backline.count or 0)
  order.on_dry = safety.dry(group, parts, evo, backline, technique)
end

-- The structures of `order` standing, as its parts' records.
local function standing(order)
  local parts = {}
  for _, rec in ipairs(order.parts) do
    parts[#parts + 1] = order.units[rec.unit] and nest_book.entity_of(rec.unit) and rec or nil
  end
  return parts
end

-- The structures first seen since `order` was given that a fight with its standing `parts` meets -- with
-- all it had, once none stands and the members are at their turrets there -- or that reach the places of
-- its own the members stand at.
local function newcomers(order, e, parts)
  local known, new = nest_book.units_of(order.parts), {}
  local function add(rec)
    if not known[rec.unit] and rec.seen >= order.started then
      known[rec.unit], new[#new + 1] = true, rec
    end
  end
  for _, rec in ipairs(gathering.parts_of(e, #parts > 0 and parts or order.parts)) do
    add(rec)
  end
  for _, own in ipairs({ order.gather, order.backline and order.backline.home }) do
    nest_book.each_near(order.si, own.x, own.y, threat.widest_reach(e), function(rec)
      if u.distance(rec, own) <= threat.structure_reach(rec.name, e) then
        add(rec)
      end
    end)
  end
  return new
end

-- `new` in words: "biter-spawner at (x,y), ...".
local function named(new)
  local names = {}
  for i, rec in ipairs(new) do
    names[i] = string.format("%s at (%.0f,%.0f)", rec.name, rec.x, rec.y)
  end
  return table.concat(names, ", ")
end

-- The structures `new` made parts of `order`; whether a worm is among them.
local function join(order, new)
  local worm = false
  order.joined = order.joined or {}
  for _, rec in ipairs(new) do
    order.parts[#order.parts + 1], order.units[rec.unit], order.joined[rec.unit] = rec, true, true
    worm = worm or rec.type == "turret"
  end
  local wide = order.backline and order.backline.wide
  if wide then -- (her ways round the nest keep off the new ones too)
    wide.radius = wide.clear + nest_book.spread(order.parts, order.backline.centre)
  end
  order.judged, order.needs = nil, nil -- (its answers for the units of a smaller nest)
  return worm
end

-- Why `order` does not win against its `parts` now and what a member lacks for it (`worm`: one joined, its
-- technique is judged anew); nil once it reckons with them.
local function judged(order, parts, worm)
  local group, evo, units = reads.now(order)
  if #group == 0 then
    return "unarmed: no member of the order"
  end
  if worm then
    local near = { live = #units, booked = 0, names = units_judge.counted(units) }
    local technique, uncovered, lacks = safety.technique_of(group, parts, evo, near)
    if uncovered then
      return uncovered, lacks
    end
    order.technique = technique
  end
  local why, need = reads.lost_beside(order, nil, units)
  if why then
    return why, need
  end
  local strength = strengths.of(parts, evo)
  local seconds, unwon = safety.fight_seconds(group, parts, evo, strength, order.technique)
  if not seconds then
    return unwon
  end
  local loads = backline_load.due(order)
  local shared = order.phase == "fight"
  local short, words, lacks = safety.reload_short(group, parts, evo, loads, order.technique, shared)
  if short then
    return words, lacks
  end
  M.reckon(order, group, parts, evo, gathering.nest_area(order.parts, order.x, order.y))
  return nil
end

-- The gather point of `order` moved off its new structures while the members walk to it: why a member has no
-- way there, or nil.
local function gather_moved(order, e)
  local point = order.phase == "gather" and gathering.order_point(order, e)
  if not point or u.distance(point, order.gather) < u.ARRIVE then
    return nil
  end
  order.gather = point
  return (gathering.reroute(order, safety.members()))
end

-- The fight of `order` begun with the turrets of its backline that stand armed, its other spots given up: why
-- it is not won so and what a member lacks, or nil; `why`: what else ends the order, where too few stand.
local function fight_on(order, why)
  local count = 0
  for _, rec in ipairs(order.placed or {}) do
    count = count + (place.armed_one(order, rec) and 1 or 0)
  end
  if count < backline_rule.MIN_TURRETS then
    return why
  end
  place.drop_open(order)
  strengths.begin(order)
  local _, _, units = reads.now(order)
  return reads.lost_beside(order, count, units)
end

-- Why the members of `order` do not hold the magazines of its longer line, now that each spot of it is
-- given to one of them, and what a member lacks for it, or nil.
local function unloaded(order)
  local group, evo = reads.now(order)
  local short, words, lacks =
    safety.reload_short(group, standing(order), evo, backline_load.due(order), order.technique)
  if short then
    return words, lacks
  end
  return nil
end

-- The places of `order` its members do not stand at yet found anew off its new structures: the gather point,
-- and the backline while nothing of it stands, once a worm reaches a place of it, or longer than it was
-- (nest_backline_longer.replan). Why there is none and what a member lacks, or nil: moved, its search goes on
-- (order.unsited), or the fight begins with what stands.
local function sited(order, e)
  local no_way = gather_moved(order, e)
  if no_way then
    return no_way
  end
  local is_longer = order.longer
  order.unsited, order.longer = nil, nil
  local stands = order.setting and not is_longer and not place.under_worms(order, e)
  if not order.backline or order.phase == "fight" or stands then
    return nil
  end
  order.setting = nil
  local moved, why, carried = place.resite(order, e)
  order.unsited, order.longer = carried or nil, carried and is_longer or nil
  if not (moved or carried) then
    return fight_on(order, why)
  elseif moved and is_longer then
    return unloaded(order)
  end
  return nil
end

function M.grown(order, e)
  if order.camp then
    return nil
  elseif order.unsited then
    return sited(order, e)
  elseif order.entered == nest_book.entered() then
    return nil
  end
  local parts = standing(order)
  local new = newcomers(order, e, parts)
  if #new == 0 then
    order.entered = nest_book.entered()
    return nil
  end
  local worm, told = join(order, new), "the nest grew by " .. named(new)
  local why, need = judged(order, standing(order), worm)
  if not why then
    why, need = sited(order, e)
  end
  if why then
    return string.format("units: %s; judged anew: %s", told, why), need
  end
  if order.phase == "fight" then
    fight.meets(order, nest_book.worms_of(new))
  end
  local about = string.format("nest=(%.0f,%.0f) parts=%d", order.x, order.y, #order.parts)
  for cid in pairs(order.members) do
    combat_log.change(cid, u.body(cid) or e, "clear", about, told)
  end
  return nil
end

return M
