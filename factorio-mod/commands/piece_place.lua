-- One piece set down from a companion's inventory (factorio-ai docs/architecture_roles.md: one
-- problem, one owner).
--
-- Why: every executor that puts a building down -- the build queue, the lay, the belt swap, a
-- fight's turret, the direct command -- owes the same things: never on a spot the game refuses a
-- player, never a building for nothing (no cheating), never an item lost over a refusal, and the
-- mod's own map told, because a create_entity raises no event. A player builds over loose items and has them:
-- so does she, for the engine leaves them under a piece a script makes.
-- What:
-- - put(char, spec, item, count): the piece stands and its items are gone, or nothing stands and
--   she holds what she held, the reason and its cause with it;
-- - may_stand(char, spec): whether the ground takes the piece there now (clearable.fits);
-- - put_back(char, spec, item, count): the same for a building of hers taken off that spot this very
--   tick: the ground is not asked, because what refuses its successor there would refuse it too, and
--   the plant would lose what it had;
-- - take(char, item, count), create(char, args), hand_back(char, item, count): the parts of that promise,
--   for the one placement the engine does in its own way (task_pool_replace.lua: a fast replace); every
--   piece is made by create, which takes the loose items under it into her inventory in the same tick and
--   lays what has no room beside the piece, as the game does it for a player;
-- - refused_spot(char, name, position, direction): what stands where a piece is refused, in words and
--   as the refusal's cause (step_cause.lua).
-- The build area's bound (build_area.lua) is not asked here: the scout's chest, the rails and a
-- fight's turrets may stand outside it, so the callers it holds for ask it.
local u = require("commands.init")
local faults = require("commands.faults")
local base_map = require("commands.base_map")
local clearable = require("commands.clearable")
local give_back = require("commands.give_back")
local ground_pick = require("commands.ground_pick")
local body_collision = require("commands.body_collision")
local step_cause = require("commands.step_cause")

local M = {}

-- the longest list of what stands round a refused spot a reason carries
local NEARBY_CHARS = 200
-- a tile no building stands on, whoever stands there: every water tile's name holds "water"
local NOT_LAND = { "water", "out-of-map" }

-- The area a build at `position` covers (its collision box, as a square of its larger half side:
-- any direction) plus her body's half side: a neighbour whose box overlaps the footprint is found
-- even when its centre lies farther off.
local function footprint_area(name, position)
  local proto = prototypes.entity[name]
  local half = 1.5
  if proto and proto.collision_box then
    local bb = proto.collision_box
    half = math.max(
      math.abs(bb.left_top.x),
      math.abs(bb.right_bottom.x),
      math.abs(bb.left_top.y),
      math.abs(bb.right_bottom.y)
    ) + 0.2
  end
  return { { position.x - half, position.y - half }, { position.x + half, position.y + half } }
end

-- Whether of all that stands in `area` her body alone can bar a `name`: ore, a corpse or a fire there never
-- does. Why: a spot the game refuses with nothing else in its way is refused for her, even where her box as
-- this mod reads it (body_collision.lua) ends just off the footprint.
local function only_she(char, name, area)
  if not body_collision.blocks_characters(char, name) then
    return false
  end
  local mask, she = prototypes.entity[name].collision_mask, false
  for _, one in ipairs(char.surface.find_entities_filtered({ area = area })) do
    if one.unit_number == char.unit_number then
      she = true
    elseif body_collision.share_layer(mask, one.prototype.collision_mask) then
      return false
    end
  end
  return she
end

-- Whose body alone keeps a piece off land (step_cause.HERS when `hers`: her own lies on its footprint;
-- OTHERS: another character stands there), or nil: the ground's own fault, or no land.
local function body_on(around, hers)
  for _, water in ipairs(NOT_LAND) do
    if around.tile:find(water, 1, true) then
      return nil
    end
  end
  if hers then
    return step_cause.HERS
  end
  for _, one in ipairs(around.nearby) do
    if one == "character" then -- (her own is marked: dump_context)
      return step_cause.OTHERS
    end
  end
  return nil
end

-- What the character `char` builds as of `spec`, for the game's check.
local function ask_of(char, spec)
  return {
    name = spec.name,
    position = spec.position,
    direction = spec.direction,
    mirror = spec.mirror,
    force = char.force,
  }
end

-- The refused spot in words -- the piece, its place, the tile, whether her body lies on it and what
-- stands there (a tile alone may refuse it: water, the map's edge) -- and its cause.
function M.refused_spot(char, name, position, direction)
  local area = footprint_area(name, position)
  local around = u.dump_context(char.surface, position, { area = area, companion = char })
  local hers = body_collision.blocks(char, name, position, direction) or only_she(char, name, area)
  local text = string.format(
    "%s at (%.1f,%.1f) tile=%s body=%s nearby: %s",
    name,
    position.x,
    position.y,
    around.tile,
    tostring(hers),
    table.concat(around.nearby, ","):sub(1, NEARBY_CHARS)
  )
  return text, step_cause.collision(name, position, body_on(around, hers))
end

-- What was taken for a piece that does not stand, in her hands again.
function M.hand_back(char, item, count)
  give_back.give(char, { name = item, count = count }, char.position, "piece_place")
end

-- The items of one piece taken from her main inventory: true, or false, the reason and its cause with
-- nothing taken.
function M.take(char, item, count)
  local got = char.get_main_inventory().remove { name = item, count = count }
  if got >= count then
    return true, nil
  end
  if got > 0 then
    M.hand_back(char, item, got)
  end
  return false, string.format("only %d of %d %s in her inventory", got, count, item),
    step_cause.short(item, count - got)
end

function M.may_stand(char, spec)
  return clearable.fits(char.surface, ask_of(char, spec))
end

-- The loose items under the standing `piece` in her inventory, told; what has no room there laid beside it.
local function take_from_under(char, piece)
  local at, taken, beside = piece.position, 0, 0
  for _, item in ipairs(clearable.under(char.surface, piece)) do
    local moved, gone = ground_pick.take(char.get_main_inventory(), item)
    taken = taken + moved
    if not gone then
      beside = beside + item.stack.count
      give_back.give(char, item.stack, at, "piece_place")
      item.destroy()
    end
  end
  if taken + beside > 0 then
    local text = "[ai-companion] %s at (%.1f,%.1f) set down over %d loose item(s): %d hers, %d laid beside it"
    log(string.format(text, piece.name, at.x, at.y, taken + beside, taken, beside))
  end
end

-- The entity the engine makes of `args` (create_entity's), or nil, why -- its own error, else what stands
-- at the place -- and the cause in fields (nil: none known).
function M.create(char, args)
  local ok, piece = faults.try("piece_place", "create_entity " .. args.name, char.surface.create_entity, args)
  if ok and piece and piece.valid then
    take_from_under(char, piece)
    return piece, nil, nil
  end
  local failed = "the " .. args.name .. " was not built: "
  if not ok then
    return nil, failed .. piece, nil
  end
  local spot, cause = M.refused_spot(char, args.name, args.position, args.direction)
  return nil, failed .. "the game made none of it, " .. spot, cause
end

-- The entity of `spec` created, or nil, why and its cause (an underground belt that stood as the other
-- end of its pair is no belt of the plan: it goes).
local function create(char, spec)
  local piece, why, cause = M.create(char, {
    name = spec.name,
    position = spec.position,
    direction = spec.direction,
    mirror = spec.mirror,
    type = spec.type,
    force = char.force,
  })
  if not piece then
    return nil, why, cause
  end
  local stood_as = spec.type and piece.belt_to_ground_type
  if stood_as ~= spec.type then
    piece.destroy()
    return nil, string.format("underground belt stood as %s, not %s", tostring(stood_as), spec.type)
  end
  return piece
end

-- The piece paid for, created and told to the map, the ground not asked: it, or nil, why and its
-- cause (nil: none known).
local function set_down(char, spec, item, count)
  local taken, missing, cause = M.take(char, item, count)
  if not taken then
    return nil, missing, cause
  end
  local piece, why, refused = create(char, spec)
  if not piece then
    M.hand_back(char, item, count)
    return nil, why, refused
  end
  base_map.add(piece)
  return piece, nil
end

-- One piece set down for `count` of her `item`.
-- @param char LuaEntity her character body
-- @param spec table {name, position = {x, y}, direction, mirror, type} -- direction, mirror and
--   type (an underground belt's side, "input" | "output") nil where the piece has none
-- @param item string the item that places it
-- @param count number how many of it one placement takes
-- @return LuaEntity|nil, string|nil, table|nil the piece standing, or nil, why and its cause
function M.put(char, spec, item, count)
  if not M.may_stand(char, spec) then
    local spot, cause = M.refused_spot(char, spec.name, spec.position, spec.direction)
    return nil, "Cannot place " .. spot, cause
  end
  return set_down(char, spec, item, count)
end

-- A building of hers that stood at `spec` until this tick, standing there again (put's arguments
-- and answer).
function M.put_back(char, spec, item, count)
  return set_down(char, spec, item, count)
end

return M
