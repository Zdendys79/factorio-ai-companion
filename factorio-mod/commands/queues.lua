-- AI Companion v0.9.0 - Tick-based queue system
--
-- Pure facade (2026-07-19 size-refactor, completed): this file used to hold every
-- queue type's own implementation directly (2249 lines). Each queue type now lives
-- in its own file (queues_<name>.lua), plus shared infrastructure in
-- queues_core.lua (process_queue/valid_companion/tile_key/TICK_INTERVAL/
-- MINE_ADJACENT_RANGE). This file only
-- requires them and re-exports their public functions under the SAME M.<name> API
-- every external caller (control.lua, commands/building.lua,
-- commands/resource.lua, commands/companion.lua, commands/item.lua, task_pool.lua,
-- task_pool_ensure_item.lua) already used -- zero external caller needed any change
-- across the whole refactor. See ~/.claude/plans/jaunty-wishing-thimble.md for the
-- full batch-by-batch history.
local gather = require("commands.queues_gather")
local build = require("commands.queues_build")
local harvest = require("commands.queues_harvest")
local craft = require("commands.queues_craft")

local M = {}

-- GATHER (see queues_gather.lua)
M.start_gather = gather.start_gather
M.tick_gather_queues = gather.tick_gather_queues
M.get_gather_status = gather.get_gather_status
M.debug_respawn_entity = gather.debug_respawn_entity

-- BUILD (see queues_build.lua)
M.start_build = build.start_build
M.tick_build_queues = build.tick_build_queues
M.get_build_status = build.get_build_status
M.migrate_builds = build.migrate

-- HARVEST + ORPHANED MINING SAFETY NET (see queues_harvest.lua)
M.start_harvest = harvest.start_harvest
M.tick_harvest_queues = harvest.tick_harvest_queues
M.get_harvest_status = harvest.get_harvest_status
M.stop_harvest = harvest.stop_harvest
M.tick_orphan_mining_cleanup = harvest.tick_orphan_mining_cleanup

-- CRAFT (see queues_craft.lua)
M.start_craft = craft.start_craft
M.tick_craft_queues = craft.tick_craft_queues
M.get_craft_status = craft.get_craft_status
M.stop_craft = craft.stop_craft
M.queued_of = craft.queued_of

function M.init()
  storage.harvest_queues = storage.harvest_queues or {}
  storage.gather_queues = storage.gather_queues or {}
  storage.craft_queues = storage.craft_queues or {}
  storage.build_queues = storage.build_queues or {}
  storage.fuel_queues = nil -- (the fuel round is gone: her upkeep refuels, commands/upkeep.lua)
  storage.combat_queues = nil -- (the old attack queue is gone: commands/combat_loop.lua)
  storage.belt_queues = nil -- (the pipe route queue is gone: Python plans and lays pipes)
  storage.splitters_on_purpose = nil -- (a splitter's settings are its placing's: no record of them)
  storage.mine_diag = nil -- (the gather's per-cycle mining trace is gone)
  storage.stand_turrets = nil -- (a fight's turrets are read from their owners' books: clearing_turrets.lua)
end

return M
