-- /fac_splitter_set <cid> <x> <y> <output> <filter> -- sets a STANDING splitter's output side and
-- filter (factorio-ai game principle P20: splitters only split; the filter splitter stays, parting
-- one item from a mixed belt). Until now a splitter's settings were set only as it was placed
-- (splitter_settings.apply); a standing plain splitter whose branch brings a foreign item had no
-- answer but a tap swap (factorio-ai tap_swap, SET_FORK_EXCEPTION).
-- `output`: left | right | none; `filter`: an item name, or "-" for none. A side other than none
-- only together with a filter (P20: no priority is part of any design; the game routes a filtered
-- item to the output side); its input priority is left as it is.
-- The nearest splitter within 1 tile of (x, y) is taken; it must be of her force, stand within
-- her reach (as a player sets it in its window), have no settings a build set on purpose
-- (splitter_settings.set_on_purpose: a sorter's filter, a priority -- never fought) and no player
-- as its last user. Reply {id, set, entity, position, output, filter} or {error}.
local u = require("commands.init")
local splitter_settings = require("commands.splitter_settings")

local SIDES = { left = true, none = true, right = true }

-- The nearest splitter to (x, y) within 1 tile, or nil.
local function nearest_splitter(surface, x, y)
  local best, bd = nil, math.huge
  local found = surface.find_entities_filtered({ type = "splitter", position = { x = x, y = y }, radius = 1 })
  for _, e in ipairs(found) do
    local d = (e.position.x - x) ^ 2 + (e.position.y - y) ^ 2
    if e.valid and d < bd then
      best, bd = e, d
    end
  end
  return best
end

-- The settings asked for, or nil and the problem.
local function wanted(output, filter)
  if not SIDES[output] then
    return nil, "output must be left, none or right"
  end
  if filter == "-" then
    if output ~= "none" then
      return nil, "a priority needs a filter (P20: no priority in any design)"
    end
    return { output = "none", filter = false }
  end
  if not prototypes.item[filter] then
    return nil, "unknown item " .. filter
  end
  if output == "none" then
    return nil, "a splitter filter needs an output side (its item goes there)"
  end
  return { output = output, filter = filter }
end

commands.add_command("fac_splitter_set", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s+(%S+)%s+(%S+)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local x, y = tonumber(args[2]), tonumber(args[3])
    if not (x and y) then
      u.error_response("Invalid arguments")
      return
    end
    local s, problem = wanted(args[4], args[5])
    if not s then
      u.json_response({ id = id, error = problem })
      return
    end
    local splitter = nearest_splitter(c.entity.surface, x, y)
    if not splitter then
      u.json_response({ id = id, error = "No splitter" })
      return
    end
    if splitter.force ~= c.entity.force then
      u.json_response({ id = id, error = "Not her force" })
      return
    end
    -- (never against a build's own settings, nor a player's splitter: factorio-ai P20)
    if splitter_settings.set_on_purpose(splitter) then
      u.json_response({ id = id, error = "set on purpose by its build" })
      return
    end
    if splitter.last_user ~= nil then
      u.json_response({ id = id, error = "placed by a player" })
      return
    end
    if u.distance(c.entity.position, splitter.position) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return
    end
    local err = splitter_settings.set(splitter, s)
    if err then
      u.log_error("splitter_set on " .. splitter.name .. " failed: " .. err, "splitter_set")
    end
    u.json_response({
      id = id,
      set = err == nil,
      error = err,
      entity = splitter.name,
      position = { x = splitter.position.x, y = splitter.position.y },
      output = splitter.splitter_output_priority,
      filter = splitter_settings.filter_name(splitter),
    })
  end)
end)
