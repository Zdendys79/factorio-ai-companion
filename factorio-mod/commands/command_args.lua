-- The opening of a direct command and the reach she acts within: which companion is asked for and
-- the command's other words, the point it names, how far her hands reach. Why one place: every
-- /fac_* command begins with these questions, and each answers a bad request in the same words.
--
-- - companion_args(cmd, pattern) -> id, c, args: the companion the command names and its words by
--   `pattern` (args[1]: the companion); nil after the reply when there is no such companion.
-- - point_arg(x, y) -> {x, y}: the point two words name; nil after the reply when they are no numbers.
-- - reach(entity) -> number: how far (tiles) a character's hands reach.
-- - in_reach(entity, position) -> boolean: whether `position` lies within them.
local u = require("commands.init")

local M = {}

-- (a character's own reach in the game's data; asked only of a body that does not tell its own)
local CHARACTER_REACH = 10

-- The refusal of a request for the companion `identifier`: dead only when she is the one asked for --
-- another one's death is no answer to a mistyped id.
local function refuse_companion(identifier)
  local id = tonumber(identifier)
  if id and (storage.dead_companions or {})[id] then
    u.not_found(identifier)
    return
  end
  u.error_response("Companion not found")
end

function M.companion_args(cmd, pattern)
  local args = u.parse_args(pattern, cmd.parameter)
  local id, c = u.find_companion(args[1]) -- (words that do not fit name nobody)
  if not id then
    refuse_companion(args[1])
    return nil
  end
  return id, c, args
end

function M.point_arg(x, y)
  local point = { x = tonumber(x), y = tonumber(y) }
  if not (point.x and point.y) then
    u.error_response("Invalid coordinates")
    return nil
  end
  return point
end

function M.reach(entity)
  return entity.reach_distance or CHARACTER_REACH
end

function M.in_reach(entity, position)
  return u.distance(entity.position, position) <= M.reach(entity)
end

return M
