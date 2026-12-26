-- The turrets an earlier order left standing at a nest, judged for a new backline (factorio-ai
-- docs/combat.md 3.5; P28; commands/nest_backline.lua judges the backline and moves it, both with
-- these).
--
-- Why: an order's turrets come back with her when she survives its end (nest_turret_left); the
-- next order on the nest takes the ones that serve its arc where they stand and picks up the rest
-- -- as its judge, so every move of the backline (resite) adopts them anew on its own arc.
-- What:
-- - left_at(own): the turrets an earlier order left standing at the nest (nest_turret_left.standing
--   of its structures `own`: {turret, holder}); of_order(placed): those an order adopted (its
--   order.placed: {turret, placer}) as such records, the ones still standing;
-- - standing(group, left, plan, sound, most): of the turrets `left` (left_at, of_order), one within a
--   spot's gap of the arc, its place as sound as a new spot's (`sound`) and holding its share of
--   magazines is a backline turret where it stands (kept: unit -> true, up to `most`; the new
--   spots fewer by them, kept apart from them); every other one of a member of the group standing
--   where a spot may (`sound`) is hers to pick up and set again (moving: unit -> its record) --
--   the group's turrets counted with them, so a kit makes only the shortfall; one nearer the nest
--   stays where it stands until the nest is done (her walk to it would rouse the units before the
--   backline stands, P28) -- no turret of the backline, picked up at the order's end; a judge
--   changes nothing; also the kept turrets themselves (their missing health);
-- - mark(backline, kept, moving): the judged turrets booked on the backline (kept: unit -> true;
--   moving: unit -> true).
local arms_kept = require("commands.arms_kept")
local u = require("commands.init")
local spots = require("commands.nest_turret_spots")
local turrets_left = require("commands.nest_turret_left")

local M = {}

-- Whether a standing turret `turret` serves the backline `plan` where it stands: within a spot's
-- gap of the arc, its place sound (`sound`: the spots' own checks), holding its share of
-- magazines, no weaker than the line's; any other is picked up (moving).
local function in_band(turret, plan, sound)
  local off = math.abs(u.distance(plan.centre, turret.position) - plan.radius)
  local magazines, kind = arms_kept.loaded(turret)
  return off <= spots.SPOT_GAP and sound(turret.position) and magazines >= plan.each
    and arms_kept.stronger(kind, plan.ammo) == kind
end

function M.standing(group, left, plan, sound, most)
  local members = {}
  for _, m in ipairs(group) do
    members[m.cid] = true
  end
  local kept, moving, taken, kept_turrets = {}, {}, {}, {}
  for _, rec in ipairs(left) do
    local turret = rec.turret
    if #taken < most and in_band(turret, plan, sound) then
      kept[turret.unit_number], taken[#taken + 1] = true, turret.position
      kept_turrets[#kept_turrets + 1] = turret
    elseif members[rec.holder] and sound(turret.position) then
      moving[turret.unit_number] = rec
    end
  end
  return kept, moving, taken, kept_turrets
end

function M.left_at(own)
  return turrets_left.standing(own)
end

function M.of_order(placed)
  local out = {}
  for _, rec in ipairs(placed or {}) do
    if rec.turret.valid then
      out[#out + 1] = { turret = rec.turret, holder = rec.placer }
    end
  end
  return out
end

function M.mark(backline, kept, moving)
  backline.kept, backline.moving = kept, {}
  for unit in pairs(moving) do
    backline.moving[unit] = true
  end
end

return M
