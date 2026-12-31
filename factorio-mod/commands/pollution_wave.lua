-- The wave a nest gathers now, by the pollution its spawners absorb (factorio-ai docs/combat.md 3.6; P28).
--
-- Why: a wave gathers out of sight. A side reckoned by the units seen alone met 75 small biters with one
-- turret: the pollution that fed them was known all the while. The game counts what each kind of spawner
-- absorbs (its own pollution statistics, open to a player), and a unit joins an attack for a fixed amount
-- of it.
-- What: crowd(surface, parts) -> unit name -> how many of it the nest of the structure records `parts`
-- (nest_book) sends in one wave at today's pollution, {} where none reaches it:
-- - absorbed: a minute, by the surface's spawners of each kind, over the last ten minutes -- the longest a
--   group gathers --, for the time a group gathers on the mean (map_settings.unit_group);
-- - the nest's share of it: its spawners' pollution against that of every seen spawner of the kind;
-- - the units it buys: the kinds the spawner makes now (spawn_mix), each at its prototype's
--   absorptions_to_join_attack by the map's own modifier of that price.
-- A floor under what was seen (guard_need), rounded down: more is only ever seen, never guessed.
-- unseen_nest(surface) -> whether a nest nobody saw absorbs the pollution now: spawners of a kind absorbed
-- some in the last minute while no seen one of that kind can have: a spawner takes all a chunk at the edge of
-- the pollution gets, so at one look there is often none left at its feet, and what it took between the look
-- that saw some there and the next one counts in the flow for a minute from that next one;
-- unseen_crowd(surface) -> as crowd: the wave that nest sends, all its kinds absorb being its own;
-- clouded(surface, centre) -> where that nest lies: the chunks nobody saw beside those seen ones the
-- pollution lies on (a player reads it on the seen map), as seen_map.unseen_near lists them (`gap` from
-- `centre`), beside the most pollution first: what the nest absorbs came over that edge, whereas the nearest
-- to the centre lay on the far side of it from the base. None while no such nest absorbs any.
local seen_map = require("commands.seen_map")
local spawn_mix = require("commands.spawn_mix")

local M = {}

local TICKS_PER_MIN = 3600

-- The minutes a group gathers before it sets off, on the mean.
local function gathering_minutes()
  local group = game.map_settings.unit_group
  return (group.min_group_gathering_time + group.max_group_gathering_time) / 2 / TICKS_PER_MIN
end

-- Spawner kind -> the pollution at the places of the spawners among `records`, summed.
local function pollution_at(surface, records, into)
  for _, rec in pairs(records) do
    if rec.type == "unit-spawner" then
      into[rec.name] = (into[rec.name] or 0) + surface.get_pollution({ rec.x, rec.y })
    end
  end
  return into
end

-- The same of every seen spawner of the surface.
local function pollution_at_all(surface)
  local out = {}
  for _, chunk in pairs((storage.nest_book or {})[surface.index] or {}) do
    pollution_at(surface, chunk, out)
  end
  return out
end

-- The pollution a minute the spawners of kind `name` absorbed on `surface` over the last `span`.
local function absorbed_a_minute(surface, name, span)
  return game.get_pollution_statistics(surface).get_flow_count({
    name = name,
    category = "output",
    precision_index = defines.flow_precision_index[span],
  })
end

-- The units `amount` of the pollutant `kind` buys at a spawner `name`, added to `out`.
local function buy(out, name, kind, amount, evo)
  local shares, weights, cost = spawn_mix.of(name, evo), 0, 0
  local modifier = game.map_settings.pollution.enemy_attack_pollution_consumption_modifier
  for unit, weight in pairs(shares) do
    local price = (prototypes.entity[unit].absorptions_to_join_attack or {})[kind]
    shares[unit] = price and weight or nil -- (a unit no pollution calls joins no attack)
    weights, cost = weights + (price and weight or 0), cost + (price or 0) * modifier * weight
  end
  for unit, weight in pairs(cost > 0 and shares or {}) do
    -- (amount / the mean price is the units in all, weight / weights this kind's share of them)
    out[unit] = (out[unit] or 0) + amount / (cost / weights) * weight / weights
  end
end

-- `units` (unit name -> how many, in parts) as whole units, {} for less than one of each.
local function whole(units)
  local out = {}
  for unit, count in pairs(units) do
    out[unit] = count >= 1 and math.floor(count) or nil
  end
  return out
end

function M.crowd(surface, parts)
  local pollutant = surface.pollutant_type
  if not pollutant then
    return {}
  end
  local evo, minutes = game.forces.enemy.get_evolution_factor(surface), gathering_minutes()
  local every, units = pollution_at_all(surface), {}
  for name, own in pairs(pollution_at(surface, parts, {})) do
    if own > 0 then
      -- (the records asked about may be fewer than the book's, never more)
      local share = own / math.max(every[name] or 0, own)
      buy(units, name, pollutant.name, absorbed_a_minute(surface, name, "ten_minutes") * minutes * share, evo)
    end
  end
  return whole(units)
end

-- Whether a seen spawner of the kind `name` can have absorbed pollution in the last minute (module header).
-- Each look is noted in its record: polluted, pollution stood there at the last look; drained, the tick up to
-- which it can have absorbed any.
local function seen_absorbed(surface, name)
  local found = false
  for _, chunk in pairs((storage.nest_book or {})[surface.index] or {}) do
    for _, rec in pairs(chunk) do
      if rec.name == name then
        local polluted = surface.get_pollution({ rec.x, rec.y }) > 0
        if polluted or rec.polluted then
          rec.drained = game.tick
        end
        rec.polluted = polluted or nil
        found = found or (rec.drained ~= nil and game.tick - rec.drained <= TICKS_PER_MIN)
      end
    end
  end
  return found
end

-- The kinds of spawner of which one nobody saw absorbs the pollution now (module header).
local function unseen_kinds(surface)
  local kinds = {}
  if not surface.pollutant_type then
    return kinds
  end
  for name in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "unit-spawner" } })) do
    -- (the last minute: what a nest destroyed since took before is no sign of another)
    if not seen_absorbed(surface, name) and absorbed_a_minute(surface, name, "one_minute") > 0 then
      kinds[#kinds + 1] = name
    end
  end
  return kinds
end

function M.unseen_nest(surface)
  return #unseen_kinds(surface) > 0
end

function M.unseen_crowd(surface)
  local evo, minutes, units = game.forces.enemy.get_evolution_factor(surface), gathering_minutes(), {}
  for _, name in ipairs(unseen_kinds(surface)) do
    local absorbed = absorbed_a_minute(surface, name, "ten_minutes") * minutes
    buy(units, name, surface.pollutant_type.name, absorbed, evo)
  end
  return whole(units)
end

-- Whether the unseen chunk `a` is listed before `b`: beside the more pollution, else the nearer one.
local function more_clouded(a, b)
  if a.beside ~= b.beside then
    return a.beside > b.beside
  end
  return seen_map.nearer(a, b)
end

function M.clouded(surface, centre)
  if not M.unseen_nest(surface) then
    return {}
  end
  local listed, found = {}, {}
  for _, chunk in ipairs(seen_map.seen_before(surface.index, math.huge)) do
    local pollution = surface.get_pollution({ chunk.cx * 32 + 16, chunk.cy * 32 + 16 })
    if pollution > 0 then
      for _, hole in ipairs(seen_map.unseen_beside(surface.index, chunk, centre)) do
        local key = hole.cx .. "," .. hole.cy
        -- (one seen and not read yet needs no look, one off the map holds nothing)
        if not (listed[key] or hole.unread) and seen_map.on_map(surface, hole.cx, hole.cy) then
          found[#found + 1], hole.beside = hole, 0
          listed[key] = hole
        end
        if listed[key] then
          listed[key].beside = math.max(listed[key].beside, pollution)
        end
      end
    end
  end
  table.sort(found, more_clouded)
  return found
end

return M
