-- A clearing's backline made longer under its order (factorio-ai docs/combat.md 3.5; P28: the companions
-- clear a nest whole; an attack ends for want of rounds or health, never for turrets they hold).
--
-- Why: the line has the turrets the nest took at the order. A nest that takes more of them now is lost with
-- that line and won with a longer one, whose turrets the members mostly carry.
-- What:
-- - wanted(order, group, parts, evo, near, turret): the turrets `turret` the line takes now against the units
--   `near` (nest_crowd.near) of the nest `parts` (nest_backline.sized): {count, rounds = what they fire,
--   more = the turrets each member of the `group` adds to those that stand (cid -> count)}; or nil, what a
--   member lacks of them ("turret: ...", nil: no number wins) and its need;
-- - replan(order, count, each): before the fight: the line planned with `count` turrets of `each`
--   magazines, its place searched anew at the next look (order.unsited, order.longer: nest_reckoning.grown);
-- - set(order, cid, e): in the fight: the turrets she adds (order.loads.more: nest_backline_rearm.load_up)
--   set and filled where she stands, at the line's home; why not all of them, or nil;
-- - rows(order, e, count, taken): up to `count` spots about her body `e`, each free now, in her reach and out
--   of every worm's, added to those `taken`; those she sets. In a row on the nest's side as far before her as
--   a backline's stand lies behind its spot, then in one a spot's gap behind it and one before it; where the
--   ground there takes fewer, any other place in her reach, the nearest to the nest first.
local u = require("commands.init")
local command_args = require("commands.command_args")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local backline_rule = require("commands.nest_backline")
local load = require("commands.nest_backline_load")
local place = require("commands.nest_backline_place")
local spots = require("commands.nest_turret_spots")

local M = {}

-- The turrets of the line of `order` that stand, or that their members pick up to set again in it.
local function in_line(order)
  local count = 0
  for _, rec in ipairs(order.placed or {}) do
    count = count + ((load.stands(order, rec) or (rec.move and rec.turret.valid)) and 1 or 0)
  end
  return count
end

function M.wanted(order, group, parts, evo, near, turret)
  local count, rounds = backline_rule.sized(group, parts, evo, turret, near)
  if not count then
    return nil
  end
  local added, more = {}, {}
  for i = 1, count - in_line(order) do
    added[i] = {}
  end
  local lack, need = backline_rule.give_spots(group, { at = added, moving = {} }, nil, {})
  if lack then
    return nil, lack, need
  end
  for _, spot in ipairs(added) do
    more[spot.placer] = (more[spot.placer] or 0) + 1
  end
  return { count = count, rounds = rounds, more = more }
end

function M.replan(order, count, each)
  order.backline.count, order.backline.each = count, each
  order.unsited, order.longer = true, true
end

-- As many of `count` spots as fit side by side `off` tiles from `centre` before the body `e`.
local function side_by_side(e, centre, off, count, taken, fits)
  for wanted = count, 1, -1 do
    local row = spots.pick(e.surface, e.force, centre, e.position, off, wanted, taken, fits)
    if row then
      return row
    end
  end
  return {}
end

function M.rows(order, e, count, taken)
  local centre, reach = order.backline.centre, command_args.reach(e) - 0.5
  local worms = nest_book.worms_of(order.parts)
  local function fits(spot)
    return u.distance(spot, e.position) <= reach and threat.off_worms(e, spot, worms)
      and spots.state(e.surface, e.force, spot) == "free"
  end
  local off, own = u.distance(centre, e.position) - (reach - 2 * u.ARRIVE), {}
  for _, row in ipairs({ 0, 1, -1 }) do
    for _, spot in ipairs(side_by_side(e, centre, off + row * spots.SPOT_GAP, count - #own, taken, fits)) do
      own[#own + 1], taken[#taken + 1] = spot, spot
    end
  end
  if #own == count then
    return own
  end
  for _, spot in ipairs(spots.first_of(spots.around(e.position, centre, reach), count - #own, taken, fits)) do
    own[#own + 1], taken[#taken + 1] = spot, spot
  end
  return own
end

function M.set(order, cid, e)
  local count, taken = (order.loads.more or {})[cid] or 0, {} -- (an older order's loads: none)
  if count == 0 then
    return nil
  end
  for _, rec in ipairs(order.placed or {}) do
    taken[#taken + 1] = rec.turret.valid and rec.turret.position or nil
  end
  local own, all = M.rows(order, e, count, taken), order.backline.spots
  for i, spot in ipairs(own) do
    spot.placer, all[#all + 1] = cid, spot
    local turret, why = place.set_turret(order, cid, e, #all)
    if not turret then
      spot.dropped = true
      return string.format("place: %d of #%d's %d more gun turrets set: %s", i - 1, cid, count, why)
    end
  end
  order.loads.more[cid] = nil
  if #own == count then
    return nil
  end
  local text = "place: ground for %d of #%d's %d more gun turrets of the backline at (%.0f,%.0f)"
  return string.format(text, #own, cid, count, e.position.x, e.position.y)
end

return M
