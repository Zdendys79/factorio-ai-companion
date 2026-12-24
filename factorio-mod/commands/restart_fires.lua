-- AI Companion -- the fires that go before the restart of an item none of our makers makes any more
-- (factorio-ai P25: the first failing link first; P4: the fires that feed it are the one work above it).
--
-- Why: a trip to a burner about to go dry is never held, but while a plate or the coal is dead only the
-- fuel that keeps the power, the coal or that restart going brings it back; any other trip delays it.
-- What: the open restarts are dead_restart's (t.restarts).
--
--   open() -> the open restarts, {{task, items, raws = the items and the ores they are smelted of}, ...}
--   gives_way(e, restarts) -> whether the fuel of `e` (a burner, or a fuel chest) goes after the open
--     `restarts`: some are open and it feeds neither the plant, the coal, a machine of theirs nor a
--     maker of their items (a drill on their ore, a furnace that holds it or is fed it)
local u = require("commands.init")
local task_book = require("commands.task_book")
local Makers = require("commands.smelt_makers")
local Feeds = require("commands.upkeep_feeds")
local links = require("commands.machine_links")
local FeedNeed = require("commands.upkeep_feed_need")
local Fit = require("commands.recipe_fit")

local M = {}

-- tiles between a step's spot and the centre of the machine it is for
local SPOT = 0.5
-- the machines with a place of their own their product drops into
local DROPS = { ["mining-drill"] = true, inserter = true }

function M.open()
  local out = {}
  for _, t in task_book.open_of() do
    local c = t.restarts and u.get_companion(t.cid)
    local body = c and c.entity
    if body and body.valid then
      local raws = Makers.ores_of(body.force, body.surface, t.restarts)
      for _, item in ipairs(t.restarts) do
        raws[item] = true
      end
      out[#out + 1] = { task = t, items = t.restarts, raws = raws }
    end
  end
  return out
end

-- The machines the fuel of `e` keeps going: a fuel chest's burners or `e` itself, each with the
-- machine it drops into.
local function kept_going(e)
  local machines = {}
  for _, burner in ipairs(e.burner and { e } or Feeds.chest_burners(e)) do
    machines[#machines + 1] = burner
    machines[#machines + 1] = DROPS[burner.type] and links.target_of(burner) or nil
  end
  return machines
end

-- Whether a step of task `t` is for `machine`: the machine it builds, feeds or empties.
local function is_worked_on(t, machine)
  local at = machine.position
  for _, step in ipairs(t.steps) do
    if step.x and step.y and math.max(math.abs(step.x - at.x), math.abs(step.y - at.y)) <= SPOT then
      return true
    end
  end
  return false
end

-- Whether `drill` mines a dead item of `restart` or the ore of one.
local function mines_for(drill, restart)
  for raw in pairs(restart.raws) do
    if Feeds.mines_item(drill, raw) then
      return true
    end
  end
  return false
end

-- Whether `furnace` holds what it makes a dead item of `restart` from.
local function holds_ore(furnace, restart)
  for _, item in ipairs(restart.items) do
    if Makers.loaded(furnace, item) then
      return true
    end
  end
  return false
end

-- Whether what `furnace` smelts, or smelted last, is a dead item of `restart`.
local function smelted(furnace, restart)
  local recipe = FeedNeed.recipe_of(furnace)
  for _, item in ipairs(restart.items) do
    if recipe and Fit.makes(recipe, item) then
      return true
    end
  end
  return false
end

-- Whether `furnace` is a maker of a dead item of `restart` its fuel alone starts: it holds the ore, a
-- drill on that ore drops into it, or it smelted the item and an inserter still serves it.
local function is_maker(furnace, restart)
  if holds_ore(furnace, restart) then
    return true
  end
  local by_inserter = smelted(furnace, restart)
  for _, source in ipairs(links.into(furnace)) do
    if
      source.type == "inserter" and by_inserter
      or source.type == "mining-drill" and mines_for(source, restart)
    then
      return true
    end
  end
  return false
end

-- Whether `machine` belongs to `restart`: its task works on it, or it is a maker of its items.
local function belongs_to(machine, restart)
  if is_worked_on(restart.task, machine) then
    return true
  elseif machine.type == "mining-drill" then
    return mines_for(machine, restart)
  end
  return machine.type == "furnace" and is_maker(machine, restart)
end

-- Whether `machine` feeds the plant or the coal, or belongs to one of `restarts`.
local function goes_first(machine, restarts)
  if machine.type == "boiler" or (machine.type == "mining-drill" and Feeds.mines_fuel(machine)) then
    return true
  end
  for _, restart in ipairs(restarts) do
    if belongs_to(machine, restart) then
      return true
    end
  end
  return false
end

function M.gives_way(e, restarts)
  if #restarts == 0 then
    return false
  end
  for _, machine in ipairs(kept_going(e)) do
    if goes_first(machine, restarts) then
      return false
    end
  end
  return true
end

return M
