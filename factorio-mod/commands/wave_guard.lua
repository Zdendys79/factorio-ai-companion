-- No step of hers goes into a wave at the base (factorio-ai docs/combat.md 3.6, 3.7): a step whose
-- place, or her straight way to it, lies within a wave's area plus her watch (attack_book.wave_on_way:
-- a hit there within HOT_TICKS) is not started, and one she walks to is held; she waits off the
-- wave (the combat loop moves her off it) until the area rests. The wait is bounded by the attack
-- itself: HOT_TICKS after its last hit.
--   blocks(cid, e, pos) -- the wave on her way to `pos` (logged with [WHY] once per wave), or nil;
--                          she is held from the pool RECHECK ticks
--   waiting(cid)        -- whether she is held from the pool now
--   on_way(e, pos)      -- the wave on her way to `pos`, or nil (read-only: blocks' test)
local attack_book = require("commands.attack_book")
local threat = require("commands.combat_threat")

local M = {}

M.RECHECK = 60 -- ticks between two looks at a held companion's next step

-- The wave at the base on `e`'s way to `pos` (its place or her straight way to it), or nil --
-- read-only.
function M.on_way(e, pos)
  return pos and attack_book.wave_on_way(e.surface.index, e.position, pos, threat.WATCH) or nil
end

function M.blocks(cid, e, pos)
  local wave = M.on_way(e, pos)
  storage.wave_wait = storage.wave_wait or {}
  if not wave then
    storage.wave_wait[cid] = nil
    return nil
  end
  local told = storage.wave_wait[cid]
  if not (told and told.wave == wave.wave) then
    log(
      string.format(
        "[ai-companion] [WHY] #%d holds her steps: a wave at the base (attack %d, its last hit at tick %d)",
        cid,
        wave.wave,
        wave.last
      )
    )
  end
  storage.wave_wait[cid] = { wave = wave.wave, until_tick = game.tick + M.RECHECK }
  return wave
end

function M.waiting(cid)
  local held = storage.wave_wait and storage.wave_wait[cid]
  return held ~= nil and game.tick < held.until_tick
end

return M
