-- Which standing piece of ours a build step may take as placed (factorio-ai B6: a repeated
-- failure must change the plan; commands/queues_build_place.lua adopt).
--
-- Why: what an earlier try left standing on its spot (its pick-up held by a fight) collides with
-- every new try of the same piece. Taken as placed, the build goes on.
-- But only a piece that IS the one the step builds and that nobody else holds: an underground
-- belt of the other side, an assembler of another recipe, a piece marked for deconstruction or
-- upgrade or with a ghost on its spot, or one another live task put down or will pick up (two
-- owners: its pick-up takes it from under this build) is no such piece.
-- What: as_planned(force, q, surf, own_task) -> the entity of ours as the plan's piece `q` puts it
-- down, whatever its recipe, or nil (and why not, for the log); standing(cid, c, q, surf) -> that of the
-- step she builds, its recipe the one its task sets.
local u = require("commands.init")
local piece_owners = require("commands.piece_owners")

local M = {}

-- the machines whose recipe a build sets (a set_recipe step; a furnace picks its own)
local RECIPE_TYPES = { ["assembling-machine"] = true, ["rocket-silo"] = true }

-- The recipe the step's task sets on the piece at `p` after it stands (its set_recipe step not
-- run yet), or nil.
local function wanted_recipe(t, name, p)
  for i = (t and t.cursor or 1), #(t and t.steps or {}) do
    local s = t.steps[i]
    if
      s.type == "set_recipe"
      and s.entity == name
      and tonumber(s.x)
      and tonumber(s.y)
      and math.abs(s.x - p.x) <= 0.01
      and math.abs(s.y - p.y) <= 0.01
    then
      return s.recipe
    end
  end
  return nil
end

-- Why `e` stands otherwise than the piece `q` (its turn, its side), or nil.
local function other_side(e, q)
  if e.supports_direction and q.direction ~= nil and e.direction ~= q.direction then
    return "turned otherwise"
  end
  if e.type == "underground-belt" and e.belt_to_ground_type ~= q.ug then
    return "an underground belt of the other side"
  end
  return nil
end

-- Why the machine `e` works otherwise than task `t` sets the piece `q`, or nil.
local function other_recipe(e, q, t)
  if not RECIPE_TYPES[e.type] then
    return nil
  end
  local recipe = e.get_recipe()
  local have = recipe and recipe.name or nil
  if have ~= wanted_recipe(t, q.entity, q.position) then
    return "another recipe (" .. tostring(have) .. ")"
  end
  return nil
end

-- Why `e` is marked for a change (deconstruction, upgrade, a ghost on its spot), or nil.
local function marked(e, surf)
  if e.to_be_deconstructed() then
    return "marked for deconstruction"
  end
  if e.to_be_upgraded() then
    return "marked for upgrade"
  end
  if #surf.find_entities_filtered({ position = e.position, type = "entity-ghost" }) > 0 then
    return "a ghost on its spot"
  end
  return nil
end

function M.as_planned(force, q, surf, own_task)
  local e = surf.find_entity(q.entity, q.position)
  if not (e and e.valid and e.force == force) or u.distance(e.position, q.position) > 0.01 then
    return nil
  end
  local owner = piece_owners.owner(e, own_task)
  local why = other_side(e, q) or marked(e, surf) or (owner and ("held by " .. owner))
  if why then
    return nil, why
  end
  return e
end

function M.standing(cid, c, q, surf)
  local active = storage.active_step and storage.active_step[cid]
  local task_id = active and active.task_id
  local t = task_id and storage.tasks and storage.tasks[task_id]
  local e, why = M.as_planned(c.entity.force, q, surf, task_id)
  why = why or (e and other_recipe(e, q, t))
  if why then
    return nil, why
  end
  return e
end

return M
