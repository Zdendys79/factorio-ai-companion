-- The belts the boilers take their fuel from (factorio-ai docs/game_principles.md P4, P15).
--
-- Why: what stands at the end of such a belt is the plant's reserve: a hand that emptied it would leave the
-- boilers waiting for the next coal, so whoever takes fuel off belts asks here whose end it is.
-- What: is_end(belt): whether `belt` is the last tile a belt leads to from which an inserter of a boiler of
--   its force on its surface picks up. Every place judged asks it, so the ends are kept for ENDS_TICKS.
local base_map = require("commands.base_map")
local belt_stock = require("commands.belt_stock")
local kinds = require("commands.entity_kinds")
local links = require("commands.machine_links")

local M = {}

M.ENDS_TICKS = 600 -- how long the ends found are kept

-- The last tiles the boilers' belts lead to: {[unit number] = true}.
local function find_ends(surface, force)
  local seen, lasts, ends = {}, {}, {}
  for _, boiler in ipairs(base_map.find { surface = surface, force = force, type = "boiler" }) do
    for _, server in ipairs(links.into(boiler)) do
      -- (a drill may drop into a boiler too: it picks up from nothing)
      local source = server.type == "inserter" and links.source_of(server)
      if source and kinds.IS_BELT[source.type] then
        belt_stock.ends_below(source, seen, lasts)
      end
    end
  end
  for _, last in ipairs(lasts) do
    ends[last.unit_number] = true
  end
  return ends
end

-- storage.boiler_belts = {["surface|force"] = {tick, ends = find_ends' answer}}
function M.is_end(belt)
  storage.boiler_belts = storage.boiler_belts or {}
  local key = belt.surface.index .. "|" .. belt.force.index
  local kept = storage.boiler_belts[key]
  if not kept or game.tick - kept.tick >= M.ENDS_TICKS then
    kept = { tick = game.tick, ends = find_ends(belt.surface, belt.force) }
    storage.boiler_belts[key] = kept
  end
  return kept.ends[belt.unit_number] == true
end

return M
