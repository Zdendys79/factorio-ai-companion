-- A guard's defence of the base (factorio-ai docs/combat.md 3.6 "Seline answers an attack"; P28:
-- she keeps the base safe). An attack hitting the base (commands/attack_book.lua hot) pulls an
-- armed guard out of a fight's calm back to it -- the combat loop's "defend" state, her spiral
-- and her clearing held -- when every attacker kind is one she kills by the engage rule
-- (nest_clear.too_strong); once its units are in her sight the loop's engage rule decides on the
-- group itself, and a flight from it leaves that attack to the turrets (`refuse`). An attacker
-- the game did not name (attack_book's "unknown") is judged by the engage rule once in her sight.
-- Her answer is bounded: the attack's last hit + its hot span + WALK_SLACK x her run, set when
-- she first answers it; past it the attack is refused.
--   goal(cid, e, nums) -- the attack she answers now ({x, y, spread, id, deadline}), or nil
--   refuse(cid, id)    -- attack `id` not answered again by her
--   storage.combat_defend_off[cid] = id; storage.combat_defend_until[cid] = {id, deadline}
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local nest_clear = require("commands.nest_clear")
local threat = require("commands.combat_threat")

local M = {}

-- Why her gun does not answer the attack `rec` (her `nums`), or nil.
local function beyond_her(rec, nums, e)
  for name in pairs(rec.kinds or {}) do
    local why = prototypes.entity[name] and nest_clear.too_strong(name, nums, e.max_health)
    if why then
      return why
    end
  end
  return nil
end

-- The deadline of her answer to attack `rec` (module header), set at her first answer.
local function deadline_of(cid, e, rec, x, y)
  storage.combat_defend_until = storage.combat_defend_until or {}
  local kept = storage.combat_defend_until[cid]
  if kept and kept.id == rec.id then
    return kept.deadline
  end
  local run = u.distance(e.position, { x = x, y = y }) / prototypes.entity[e.name].running_speed
  local deadline = rec.last + attack_book.HOT_TICKS + math.ceil(threat.WALK_SLACK * run)
  storage.combat_defend_until[cid] = { id = rec.id, deadline = deadline }
  return deadline
end

function M.goal(cid, e, nums)
  if not nums then
    return nil
  end
  local rec = attack_book.hot(e.surface.index)
  local off = storage.combat_defend_off and storage.combat_defend_off[cid]
  if not rec or rec.id == off or beyond_her(rec, nums, e) then
    return nil
  end
  local x, y = (rec.x1 + rec.x2) / 2, (rec.y1 + rec.y2) / 2
  local deadline = deadline_of(cid, e, rec, x, y)
  if game.tick > deadline then
    M.refuse(cid, rec.id)
    return nil
  end
  return {
    id = rec.id,
    x = x,
    y = y,
    spread = math.sqrt((rec.x2 - rec.x1) ^ 2 + (rec.y2 - rec.y1) ^ 2) / 2,
    deadline = deadline,
  }
end

function M.refuse(cid, id)
  storage.combat_defend_off = storage.combat_defend_off or {}
  storage.combat_defend_off[cid] = id
end

return M
