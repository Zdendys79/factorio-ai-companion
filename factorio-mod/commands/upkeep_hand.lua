-- The burners and fuel chests the base's fuel upkeep serves by hand (factorio-ai P4;
-- docs/architecture_roles.md Decided 8: the list goes to the controller, which plans supply lines
-- from it).
--
-- Why: whether anything is still fed by hand is a fact of the base, not of one companion -- a
-- stand-in's servings (upkeep_stand_in) count like any other's, and what every companion keeps of
-- the coal follows from the one answer.
-- What: one book for the base, storage.upkeep.hand_served[surface index][key] = {tick (of the last
-- serving), fills ("fuel" / "insert"), item, x, y, supply: "broken" -- its line delivered nothing
-- (the fuel upkeep's down book) -- or "none"}; an entry lives KEEP_TICKS past its last serving and
-- only while something still stands there.
-- - init(): the books an older version kept by companion taken into the base's one;
-- - note(cid, key, t, serving): a finished fuel task booked;
-- - hand_mode(surface): whether the base on `surface` is fed by hand now;
-- - status(cid): the list for /fac_upkeep, of her current surface.
local base_map = require("commands.base_map")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.KEEP_TICKS = 36000
-- what may stand at a served spot: a burner, or the fuel chest it was filled through
local TYPES = { "furnace", "mining-drill", "boiler", "inserter", "container" }
-- how far from the served spot its centre may lie
local SAME_SPOT = 0.6

-- The surface companion `cid` is on, or nil while she has no valid entity.
local function surface_of(cid)
  local c = storage.companions and storage.companions[cid]
  return c and c.entity and c.entity.valid and c.entity.surface or nil
end

-- The base's book for the surface index `si`, made on first use.
local function surface_book(si)
  local up = storage.upkeep
  up.hand_served = up.hand_served or {}
  up.hand_served[si] = up.hand_served[si] or {}
  return up.hand_served[si]
end

-- Why: a save of an older version holds its servings by companion (storage.upkeep.hand[cid][surface
-- index][key], the same entries); without them a base fed by hand would read as fed by belt until
-- its next servings. What: them taken into the base's book, each place's newest serving.
function M.init()
  local up = storage.upkeep
  for _, surfaces in pairs(up.hand or {}) do
    for si, served in pairs(surfaces) do
      local book = surface_book(si)
      for key, h in pairs(served) do
        local newer = h.tick and h.x and h.y and (not book[key] or book[key].tick < h.tick)
        book[key] = newer and h or book[key]
      end
    end
  end
  up.hand = nil
end

-- Whether the entry `key` of `surface`'s book still holds (module header); one that does not is
-- dropped.
local function still_served(surface, book, key)
  local h = book[key]
  local recent = game.tick - h.tick < M.KEEP_TICKS
  if recent and base_map.nearest(surface, h, SAME_SPOT, TYPES) then
    return true
  end
  book[key] = nil
  return false
end

-- Book a finished fuel task `t` of `cid` under its key (upkeep.lua prune; its last step fills,
-- a dark base's wood is got by a step before it). Only while she serves the base's upkeep
-- (`serving`: hers is on or she stands in -- switched off, her down book is gone: a broken line
-- would read "none").
function M.note(cid, key, t, serving)
  local s = t.steps and t.steps[#t.steps]
  local surface = surface_of(cid)
  if not (serving and surface and s and s.x and s.y) then
    return
  end
  local up = storage.upkeep
  local d = up.down and up.down[cid] and up.down[cid][key]
  surface_book(surface.index)[key] = {
    tick = game.tick,
    fills = s.type,
    item = s.item,
    x = s.x,
    y = s.y,
    supply = d and "broken" or "none",
  }
end

-- Whether the device served at `h` on `surface` is out of fuel now: a burner with nothing burning
-- and nothing in its fuel slots, a fuel chest empty -- what only her hand would end (the clearing
-- waits for it: factorio-ai src/rl/clear_base_hold.py).
local function out_of_fuel(surface, h)
  if h.fills == "insert" then
    local box = base_map.nearest(surface, h, SAME_SPOT, "container")
    local chest = box and box.get_inventory(defines.inventory.chest)
    return chest ~= nil and chest.is_empty()
  end
  local device = base_map.nearest(surface, h, SAME_SPOT, TYPES, nil, function(e)
    return e.burner ~= nil
  end)
  return device ~= nil and device.burner.inventory.is_empty() and device.burner.remaining_burning_fuel <= 0
end

-- Whether a companion's upkeep has a fuel task open for the device `key`: its scan judged that
-- she must feed it by hand now and can reach it (a device whose supply works again, or that
-- her walk could not reach -- held off: upkeep.lua hold_off --, gets no task).
local function tasked(key)
  for _, mine in pairs(storage.upkeep and storage.upkeep.tasks or {}) do
    if mine[key] then
      return true
    end
  end
  return false
end

-- Whether a companion on the surface index `si` has a fuel task or a coal fetch in the upkeep's
-- books: its load is for a burner served by hand though none is booked yet (the first round).
local function serving_now(si)
  local up = storage.upkeep
  for cid, mine in pairs(up.tasks or {}) do
    local surface = next(mine) and surface_of(cid)
    if surface and surface.index == si then
      return true
    end
  end
  for cid, fetch in pairs(up.fetch or {}) do
    local surface = fetch.task_id and surface_of(cid)
    if surface and surface.index == si then
      return true
    end
  end
  return false
end

-- Whether the base on `surface` is fed by hand (P4: the coal's common limit holds only once every
-- burner is fed by belt): a device served by hand still stands, or a load for one is under way.
function M.hand_mode(surface)
  if not storage.upkeep then
    return false
  end
  local book = surface_book(surface.index)
  for key in pairs(book) do
    if still_served(surface, book, key) then
      return true
    end
  end
  return serving_now(surface.index)
end

-- The report for /fac_upkeep: [{at "x,y", fills, item, tick, supply, empty}] of the base on her
-- current surface -- `empty`: out of fuel (out_of_fuel) while a companion must and can feed it
-- (tasked).
function M.status(cid)
  local out = {}
  local surface = surface_of(cid)
  if not (surface and storage.upkeep) then
    return out
  end
  local book = surface_book(surface.index)
  for key, h in pairs(book) do
    if still_served(surface, book, key) then
      out[#out + 1] = {
        at = pos_key(h),
        fills = h.fills,
        item = h.item,
        tick = h.tick,
        supply = h.supply,
        empty = tasked(key) and out_of_fuel(surface, h),
      }
    end
  end
  return out
end

return M
