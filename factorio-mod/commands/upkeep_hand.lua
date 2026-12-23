-- The burners and fuel chests the fuel upkeep served by hand (0.16.189; factorio-ai
-- docs/architecture_roles.md Decided 8: the list goes to the controller, which plans
-- supply lines from it). storage.upkeep.hand[cid][surface index][key] = {tick (of the
-- last serving), fills ("fuel" / "insert"), item, x, y, supply: "broken" -- its line
-- delivered nothing (the fuel upkeep's down book) -- or "none"}; kept KEEP_TICKS after
-- the last serving, reported for her current surface only and only while something
-- still stands there (a device taken down leaves the list).
local base_map = require("commands.base_map")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.KEEP_TICKS = 36000
-- what may stand at a served spot: a burner, or the fuel chest it was filled through
local TYPES = { "furnace", "mining-drill", "boiler", "inserter", "container" }
-- how far from the served spot its centre may lie
local SAME_SPOT = 0.6

-- The index of her current surface, or nil while she has no valid entity.
local function surface_index(cid)
  local c = storage.companions and storage.companions[cid]
  return c and c.entity and c.entity.valid and c.entity.surface.index
end

-- Her book for one surface, made on first use; entries past KEEP_TICKS dropped.
local function surface_book(up, cid, surface)
  up.hand = up.hand or {}
  up.hand[cid] = up.hand[cid] or {}
  up.hand[cid][surface] = up.hand[cid][surface] or {}
  local book = up.hand[cid][surface]
  for k, h in pairs(book) do
    if game.tick - (h.tick or 0) >= M.KEEP_TICKS then
      book[k] = nil
    end
  end
  return book
end

-- Book a finished fuel task `t` of `cid` under its key (upkeep.lua prune; its last step fills,
-- a dark base's wood is got by a step before it). Only while
-- her upkeep is on (switched off, its down book is gone: a broken line would read
-- "none").
function M.note(cid, key, t)
  local up = storage.upkeep
  if not (up and up.enabled and up.enabled[cid]) then
    return
  end
  local s = t.steps and t.steps[#t.steps]
  if not (s and s.x and s.y) then
    return
  end
  local surface = surface_index(cid)
  if not surface then
    return
  end
  local book = surface_book(up, cid, surface)
  local d = up.down and up.down[cid] and up.down[cid][key]
  book[key] = {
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

-- The report for /fac_upkeep: [{at "x,y", fills, item, tick, supply, empty}] of her current
-- surface -- `empty`: out of fuel (out_of_fuel) while a companion must and can feed it (tasked);
-- an entry past KEEP_TICKS or whose spot holds nothing any more is dropped.
function M.status(cid)
  local out = {}
  local c = storage.companions and storage.companions[cid]
  if not (c and c.entity and c.entity.valid) then
    return out
  end
  local surface = c.entity.surface
  local up = storage.upkeep
  local book = up and up.hand and up.hand[cid] and up.hand[cid][surface.index]
  for key, h in pairs(book or {}) do
    local stands = h.x and base_map.nearest(surface, h, SAME_SPOT, TYPES) ~= nil
    if game.tick - (h.tick or 0) >= M.KEEP_TICKS or not stands then
      book[key] = nil
    else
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
