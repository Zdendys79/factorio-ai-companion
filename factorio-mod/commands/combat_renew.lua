-- Each tick's renewal of a companion's fight states (commands/combat_loop.lua decides them every
-- look; the game takes a character's walking and shooting states afresh every tick).
--   WALKS              -- the states whose walk is a walking queue (her flight, a guard's errand, a
--                         clearing's walk), not a step
--   all()              -- every fighting companion's states renewed (on_tick)
--   renew(cid, e)      -- her shooting and stepping as the look decided
--   keep_flight(cid)   -- her flight's or errand's walk set again (a held step's stop cleared it)
local M = {}

M.WALKS = { flee = true, defend = true, clear = true }
local WALKS = M.WALKS

-- Every fighting guard's states renewed (on_tick: a character's walking state lasts one tick,
-- lua-api LuaControl.walking_state; her shooting state is renewed with it).
function M.all()
  for cid, rec in pairs(storage.combat_loop or {}) do
    local c = storage.companions and storage.companions[cid]
    local e = c and c.entity
    if rec and e and e.valid then
      M.renew(cid, e)
    end
  end
end

-- Her shooting and stepping as the look decided (the game takes a character's states afresh).
function M.renew(cid, e)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  if not rec then
    return
  end
  if rec.target and rec.target.valid then
    e.shooting_state = { state = defines.shooting.shooting_enemies, position = rec.target.position }
  else
    e.shooting_state = { state = defines.shooting.not_shooting }
  end
  if rec.step then
    e.walking_state = { walking = true, direction = rec.step }
  elseif not WALKS[rec.state] then
    e.walking_state = { walking = false }
  elseif e.walking_state.walking then
    e.walking_state = e.walking_state -- (her walk, steered every 5 ticks, kept between)
  end
end

-- Her flight's or errand's walk set again (a held step's stop cleared her walk: task_pool.lua).
function M.keep_flight(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local walk = rec and (rec.flight and rec.flight.queue or rec.walk)
  if walk then
    storage.walking_queues = storage.walking_queues or {}
    storage.walking_queues[cid] = walk
  end
end

return M
