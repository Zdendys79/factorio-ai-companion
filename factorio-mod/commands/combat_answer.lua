-- The attack on the base a companion answers (factorio-ai docs/combat.md 3.6 "Seline answers an
-- attack"; P28: the defence in an attack comes first; commands/combat_defend.lua asks it for her goal).
--
-- Why: an attack hitting the base (commands/attack_book.lua) is hers to go to only when her gun
-- kills its units, and one she set out for stays hers until it is over: several attacks open at
-- once are hit in turn, and a goal chosen afresh at every look would send her to and fro.
-- What: an attack is open to her when every attacker kind is one she kills by the engage rule
-- (nest_safety.too_strong), her rounds cover the units standing at it now (rounds_for: no defend
-- runs her out of ammo) and she did not refuse it. A guard answers any such attack; a member no guard
-- only one hitting within her watch whose units seen now fall to her beside the gun turrets she
-- carries (combat_stand.wins: she sets them down there), judged once, before she sets out. An attacker
-- the game did not name (attack_book's "unknown") is judged by the engage rule once in her sight.
-- Her answer is bounded: the attack's last hit + its hot span + WALK_SLACK x her run, set when
-- she sets out; past it the attack is refused.
--   of(cid, e, nums, guard)   -- the record of the attack she answers now: the one she set out for
--                                while it is hot and open to her, else the newest she may answer;
--                                nil with none. A question: nothing is booked
--   goal(cid, e, nums, guard) -- that attack as her goal ({x, y, spread, id, deadline}), her
--                                answer to it booked; or nil
--   too_strong(e, nums, to)   -- whether an attack beyond her gun or her rounds hits her surface now;
--                                `to`: only one within her watch of her way to that place
--   attackers(e, place, nums) -- the units seen now at the attack's area `place` ({x, y, spread}), as
--                                a threat read's group with her numbers
--   refuse(cid, id)           -- attack `id` not answered again by her
--   walk_ticks(e, place)      -- the ticks her run to `place` may take
--   migrate()                 -- an older version's records dropped
-- storage.combat_defend_answer[cid] = {id, deadline, refused = {[id] = true}}: the attack she
--   answered last and until when (nil: none yet), and those she refused (of the book's last RING)
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local geometry = require("commands.geometry")
local safety = require("commands.nest_safety")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local stand = require("commands.combat_stand")
local seen_map = require("commands.seen_map")

local M = {}

-- Companion `cid`'s record (made on first use).
local function answer_of(cid)
  storage.combat_defend_answer = storage.combat_defend_answer or {}
  local answer = storage.combat_defend_answer[cid] or {}
  answer.refused = answer.refused or {}
  storage.combat_defend_answer[cid] = answer
  return answer
end

-- The rounds of her ammo (her `nums`) the attack `rec`'s units take: those standing within its
-- spread and her watch round its centre now (at the base: the base sees them).
local function rounds_for(rec, nums, e)
  local area = attack_book.area(rec)
  local near = { position = { x = area.x, y = area.y }, radius = area.spread + threat.WATCH }
  near.force, near.type = "enemy", "unit"
  local total = 0
  for _, unit in pairs(e.surface.find_entities_filtered(near)) do
    local row = nums.by_name[unit.name]
    total = total + (row and row.rounds or 0)
  end
  return total
end

-- Whether her gun (her `nums`) does not answer the attack `rec`: a kind too strong for her, or too
-- few rounds on her for its units.
local function beyond_her(rec, nums, e)
  for name in pairs(rec.kinds or {}) do
    if prototypes.entity[name] and safety.too_strong(name, nums, e.max_health) then
      return true
    end
  end
  local kit = arms.loadout(e)
  return not kit or kit.rounds < rounds_for(rec, nums, e)
end

-- Whether the area of the attack `rec` comes within her watch of the way from `from` to `to`.
local function on_way(rec, from, to)
  local area = attack_book.area(rec)
  local _, distance2 = geometry.leg_share(area.x, area.y, from.x, from.y, to.x, to.y)
  local reach = area.spread + threat.WATCH
  return distance2 <= reach * reach
end

function M.too_strong(e, nums, to)
  return attack_book.hot(e.surface.index, function(rec)
    return beyond_her(rec, nums, e) and (not to or on_way(rec, e.position, to))
  end) ~= nil
end

function M.walk_ticks(e, place)
  return math.ceil(threat.WALK_SLACK * u.distance(e.position, place) / threat.run_speed(e))
end

function M.attackers(e, place, nums)
  local units = {}
  for i, unit in ipairs(seen_map.seen_units(e.surface, place, place.spread + threat.WATCH)) do
    local distance = u.distance(e.position, unit.position)
    units[i] = { entity = unit, row = nums.by_name[unit.name] or {}, distance = distance }
  end
  return threat.group_of(units, 0)
end

-- Whether a member no guard goes to the attack `rec` (module header).
local function beats_beside(cid, e, nums, rec)
  local area, kit = attack_book.area(rec), arms.loadout(e)
  if not kit or u.distance(e.position, area) > area.spread + threat.WATCH then
    return false
  end
  local group = M.attackers(e, area, nums)
  return #group.units > 0 and stand.wins(cid, e, group, kit, nums)
end

-- Whether her answer in `answer` is past its deadline.
local function late(answer)
  return answer.deadline ~= nil and game.tick > answer.deadline
end

function M.of(cid, e, nums, guard)
  local answer, si = answer_of(cid), e.surface.index
  local function open_to_her(rec)
    local refused = answer.refused[rec.id] or (rec.id == answer.id and late(answer))
    return not refused and not beyond_her(rec, nums, e)
  end
  local kept = attack_book.hot(si, function(rec)
    return rec.id == answer.id and open_to_her(rec)
  end)
  return kept or attack_book.hot(si, function(rec)
    return open_to_her(rec) and (guard or beats_beside(cid, e, nums, rec))
  end)
end

function M.goal(cid, e, nums, guard)
  local rec = M.of(cid, e, nums, guard)
  if not rec then
    return nil
  end
  local goal, answer = attack_book.area(rec), answer_of(cid)
  if answer.id ~= rec.id then
    if late(answer) then
      M.refuse(cid, answer.id)
    end
    answer.id = rec.id
    answer.deadline = rec.last + attack_book.HOT_TICKS + M.walk_ticks(e, goal)
  end
  goal.id, goal.deadline = answer.id, answer.deadline
  return goal
end

function M.refuse(cid, id)
  local refused = answer_of(cid).refused
  refused[id] = true
  for known in pairs(refused) do
    if known <= attack_book.book().next_id - attack_book.RING then
      refused[known] = nil -- (the book keeps it no longer)
    end
  end
end

function M.migrate()
  storage.combat_defend_off, storage.combat_defend_until = nil, nil
  storage.combat_defend_answer = nil
end

return M
