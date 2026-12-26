-- Her body's running speed, the one read of it: the walk's stop margin (stand_spot) and the
-- combat's run times (combat_threat.run_speed) take it from here.
local M = {}

-- Her body `e`'s running speed with nothing on her: what she may run again once a slowdown ends.
function M.unslowed(e)
  return prototypes.entity[e.name].running_speed
end

-- Her body `e`'s running speed now (tiles a tick: her modifiers, exoskeletons, the tile and
-- stickers in it); the prototype's while a slowdown holds her still.
function M.run_speed(e)
  local live = e.character_running_speed
  return live > 0 and live or M.unslowed(e)
end

return M
