-- A camp's stands, one count of their turrets for the order and for the fight (factorio-ai docs/combat.md
-- 3.5; P28: gun turrets beside the companions' guns make a camp's fight surer).
--
-- Why: the order's judge (nest_camp_judge.judge) and each member's stand at the camp (combat_stand)
-- ask what the turrets do beside the same guns. Counted twice, by what she carries here and by what
-- stands there, a member walks on into a fight that only turrets she left behind win.
-- What:
-- - standing(cid, e): her turrets of this fight within STAND of her (combat_flight), and how many stand
--   farther off: her stand's (storage.combat_stand) and those of its earlier ones that her camp's order keeps
--   for her (nest_clear.keep_turrets);
-- - holds(m): the gun turrets member `m` ({cid, e}) has for her stand: those beside her, and of those she
--   holds free of her other tasks' reservations (nest_backline.free_turrets) as many as a stand still lacks
--   with all she set down, near or far (the most it has: nest_backline.MOST) -- a moving fight scatters
--   none;
-- - shares(group, count): member cid -> the turrets of `count` her stand has -- as even as what each holds
--   lets them be --, and how many of `count` the stands hold together;
-- - magazines(rounds, count, magazine): the magazines each of `count` turrets is loaded with for
--   its share of the `rounds` they fire;
-- - part(m, share, magazines): what `share` turrets of `magazines` each take of her now: {near = those
--   standing beside her, new = how many she sets down, tops = the magazines each of `near` lacks, load = the
--   magazines of all that}.
local u = require("commands.init")
local backline = require("commands.nest_backline")
local flight_way = require("commands.combat_flight")

local M = {}

function M.standing(cid, e)
  local near, off = {}, 0
  local function count(records, placer)
    for _, rec in ipairs(records or {}) do
      local hers = rec.placer == placer and rec.turret.valid
      if hers and u.distance(rec.turret.position, e.position) <= flight_way.STAND then
        near[#near + 1] = rec.turret
      elseif hers then
        off = off + 1
      end
    end
  end
  local stand = storage.combat_stand and storage.combat_stand[cid]
  local order = storage.nest_clear and storage.nest_clear[cid]
  count(stand and stand.turrets, nil)
  count(order and order.camp and order.placed, cid)
  return near, off
end

function M.holds(m)
  local near, off = M.standing(m.cid, m.e)
  return #near + math.max(0, math.min(backline.free_turrets(m), backline.MOST - #near - off))
end

function M.shares(group, count)
  local out, holds, total = {}, {}, 0
  for _, m in ipairs(group) do
    out[m.cid], holds[m.cid] = 0, M.holds(m)
    total = total + holds[m.cid]
  end
  local given, held = 0, math.min(count, total)
  while given < held do -- (one to each in turn who holds one more)
    for _, m in ipairs(group) do
      if given < held and out[m.cid] < holds[m.cid] then
        out[m.cid], given = out[m.cid] + 1, given + 1
      end
    end
  end
  return out, held
end

function M.magazines(rounds, count, magazine)
  return math.ceil(rounds / count / magazine - 1e-9)
end

function M.part(m, share, magazines)
  local near = M.standing(m.cid, m.e)
  local new = math.max(0, share - #near)
  local part = { near = near, new = new, tops = {}, load = new * magazines }
  for i, turret in ipairs(near) do
    part.tops[i] = math.max(0, magazines - turret.get_item_count(m.kit.ammo))
    part.load = part.load + part.tops[i]
  end
  return part
end

return M
