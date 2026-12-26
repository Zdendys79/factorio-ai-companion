-- The ground a wave came from while nobody saw its nest (factorio-ai docs/second_helper.md, "When she looks
-- and when she builds"; P28).
--
-- Why: such a wave tells that a nest nobody knows of reaches the base: no order clears it, no side faces it,
-- and its next wave finds the base as this one did.
-- What: ground(surface) -> the one look the newest wave asks for once it is over: {cx, cy (the chunk nobody
-- saw nearest to where the wave struck first), x, y (seen ground she can stand on and see it from:
-- look_stand; none known: absent), hx, hy (where it struck), tick (when)}; nil with no wave, while a newer
-- one is at the base, with its nest seen (nest_waves) and once that chunk was seen: the next wave asks for
-- ground farther out.
-- storage.scout_wave = {[surface index] = {id (the wave's), cx, cy}}: the chunk its look goes to -- by the
-- seen map alone it would be another one after each look, and one wave would ask without end.
local GAP = require("commands.attack_hot").GAP
local cleared_tally = require("commands.cleared_tally")
local look_stand = require("commands.look_stand")
local nest_waves = require("commands.nest_waves")
local seen_map = require("commands.seen_map")

local M = {}

M.CHOICE = 8 -- the unseen chunks nearest to where it struck, of which the first she can see is taken

-- The newest wave of surface `si` whose nest nobody saw, over by now; or nil.
local function newest(si)
  local waves = nest_waves.struck(si, cleared_tally.CENTRE, math.huge)
  local wave = waves[#waves]
  local asks = wave and not wave.x and game.tick - (wave.looked or 0) > GAP
  return asks and wave or nil
end

-- The unseen chunk the look for a wave that struck at `hit` goes to: the nearest she can see from a safe
-- place, with none the nearest; nil: all of the map is seen.
local function chosen(surface, hit)
  local first
  for _, chunk in ipairs(seen_map.unseen_near(surface.index, hit, nil, M.CHOICE)) do
    if not chunk.unread and seen_map.on_map(surface, chunk.cx, chunk.cy) then
      if look_stand.toward(surface, chunk, cleared_tally.CENTRE) then
        return chunk
      end
      first = first or chunk
    end
  end
  return first
end

-- The chunk the look for `wave` goes to, chosen once a wave; or nil.
local function chunk_of(surface, wave)
  storage.scout_wave = storage.scout_wave or {}
  local kept = storage.scout_wave[surface.index]
  if not kept or kept.id ~= wave.id then
    local chunk = chosen(surface, wave.hits[1]) or {}
    kept = { id = wave.id, cx = chunk.cx, cy = chunk.cy }
    storage.scout_wave[surface.index] = kept
  end
  return kept.cx and kept or nil
end

function M.ground(surface)
  local wave = newest(surface.index)
  local chunk = wave and chunk_of(surface, wave)
  if not chunk or seen_map.is_seen(surface.index, chunk.cx * 32, chunk.cy * 32) then
    return nil
  end
  local spot = look_stand.toward(surface, chunk, cleared_tally.CENTRE) or {}
  local hit = wave.hits[1]
  return { cx = chunk.cx, cy = chunk.cy, x = spot.x, y = spot.y, hx = hit.x, hy = hit.y, tick = hit.tick }
end

return M
