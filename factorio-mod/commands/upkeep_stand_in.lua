-- The stand-in of the base's hand upkeep (factorio-ai docs/mod_upkeep_supply.md; P4: upkeep is
-- the helpers' own -- fuel, the feeds, collecting the outputs; P25: a plate nobody makes or
-- collects is dead, and its restart comes before everything else).
--
-- Why: the hand upkeep is the job of the companions whose upkeep is on; the scout's keeps only
-- her arms (upkeep.set_arms_only) while she charts. When every companion with upkeep on was away
-- or fighting -- a nest clearing far out -- nobody fuelled a burner or emptied a full furnace, and
-- the base's plates stopped while the scout, free, served nothing. While a plate or the coal has no
-- maker, its restart takes the builder's time from the hand upkeep, and charting gains nothing. And
-- while she builds for the base, to the end of her last task, she is a helper as any other: its upkeep,
-- and the put-away of what her builds leave with her, are hers too.
-- What:
-- - due(cid): whether the arms-only companion `cid` does the whole upkeep now -- she is in no fight
--   herself and every companion with upkeep on is unable (in a fight, away from the base:
--   arms_ready.at_base -- a clearing's backline is no base --, or dead), or the restart of an item
--   nobody makes is open (dead_restart.items), or she builds or finishes a build
--   (scout_builds.works); once begun it lasts KEEP_TICKS past the last scan that
--   found it due (no switching at each short fight); logged when it begins. A look an attack waits for is
--   walked in one go (scout_builds.undisturbed): but for such a restart she stands in for nobody then, and a
--   stand-in begun before ends with its start;
-- - ended(cid): whether her stand-in ended at this scan (logged): her upkeep's tasks are then
--   stopped as an arms-only companion's (upkeep.lua).
-- - on(cid): whether she stands in now (the upkeep's stop of the parts of a companion whose upkeep
--   is off leaves hers).
-- storage.upkeep.stand_in = {[cid] = tick until which she stands in}
local combat_loop = require("commands.combat_loop")
local arms_ready = require("commands.arms_ready")
local dead_restart = require("commands.dead_restart")
local scout_builds = require("commands.scout_builds")
local u = require("commands.init")

local M = {}

-- the stand-in's span past the last scan that found it due: the upkeep's own retry window
-- (upkeep.lua FAIL_BACKOFF_TICKS), time for one fuel round or one emptying
M.KEEP_TICKS = 3600

local function book()
  storage.upkeep.stand_in = storage.upkeep.stand_in or {}
  return storage.upkeep.stand_in
end

-- Whether companion `cid` (body `c`) cannot do the hand upkeep now (module header).
local function unable(cid, c)
  return combat_loop.busy(cid) or not arms_ready.at_base(c.entity)
end

-- Whether some companion has upkeep on and none of those can do it now (one dead -- no valid body --
-- is away).
local function nobody_serves()
  local any = false
  for cid, on in pairs(storage.upkeep.enabled) do
    local c = on and u.get_companion(cid)
    local alive = c and c.entity and c.entity.valid
    if alive and not unable(cid, c) then
      return false
    end
    any = any or on == true
  end
  return any
end

-- Why the arms-only companion `cid` does the whole upkeep now (module header), or nil.
local function why_due(cid)
  if combat_loop.busy(cid) then
    return nil
  end
  local dead = dead_restart.items()
  if #dead > 0 then
    return "nobody makes " .. table.concat(dead, ", ") .. ", its restart is open"
  end
  if scout_builds.undisturbed(cid) then
    return nil
  end
  if nobody_serves() then
    return "every companion with upkeep on is away or fighting"
  end
  return scout_builds.works(cid) and "she builds for the base" or nil
end

function M.due(cid)
  local stand = book()
  local why = why_due(cid)
  if why then
    if not stand[cid] then
      log(string.format("[ai-companion] upkeep: #%d stands in for the base's upkeep -- %s", cid, why))
    end
    stand[cid] = game.tick + M.KEEP_TICKS
    return true
  end
  if stand[cid] and scout_builds.undisturbed(cid) then
    stand[cid] = math.min(stand[cid], game.tick)
  end
  return stand[cid] ~= nil and game.tick < stand[cid]
end

function M.ended(cid)
  local stand = book()
  if stand[cid] == nil or game.tick < stand[cid] then
    return false
  end
  stand[cid] = nil
  local why = scout_builds.undisturbed(cid) or "the base's upkeep is served and no restart is open"
  log(string.format("[ai-companion] upkeep: #%d's stand-in ended -- %s", cid, why))
  return true
end

function M.on(cid)
  local until_tick = storage.upkeep and storage.upkeep.stand_in and storage.upkeep.stand_in[cid]
  return until_tick ~= nil and game.tick < until_tick
end

return M
