-- No step of hers goes into a wave at the base (factorio-ai docs/combat.md 3.6, 3.7): a step whose
-- place, or her straight way to it, lies within a wave's area plus her watch (attack_book.wave_on_way:
-- a hit there within HOT_TICKS -- or the sight of a group of units a member fled from: roam_book)
-- is not started, and one she walks to is held; she waits off the
-- wave until the area rests -- HOT_TICKS after its last hit. The hold is bounded (B2: the defence
-- comes first): waves that do not rest end only when the defence and the repairs stand, so once the
-- base has had no rest for BOUND_TICKS her watch is no longer kept off it -- a [HOLD FAULT] logged
-- once a restless span --: she works up to the wave's own area (the hits' box: the defence and the
-- repairs on its safe side), never a step in it or a way through it, and the wave's units she meets
-- are her combat loop's (fought as judged, or fled); the full hold comes back only once the area
-- rested and a new wave hits.
--   blocks(cid, e, pos) -- the wave on her way to `pos` (logged with [WHY] once per wave), or nil;
--                          she is held from the pool RECHECK ticks
--   waiting(cid)        -- whether she is held from the pool now
--   on_way(e, pos)      -- the wave on her way to `pos`, or nil (blocks' test; past the bound only
--                          the wave's own area, without her watch round it)
-- storage.wave_rest[si] = {since, seen, told}: the tick the base's waves began without rest, the
-- last look that saw one, and whether the bound's fault was logged
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")

local M = {}

M.RECHECK = 60 -- ticks between two looks at a held companion's next step
-- the longest span of waves without rest that holds her steps: five of a wave's hot spans
M.BOUND_TICKS = 5 * attack_book.HOT_TICKS

-- Whether the base on surface `si` has had waves without rest past BOUND_TICKS (module header);
-- a look that sees none, or none for a whole hot span, starts the span afresh.
local function restless(si)
  storage.wave_rest = storage.wave_rest or {}
  local rest = storage.wave_rest[si]
  if not attack_book.hot(si) then
    storage.wave_rest[si] = nil
    return false
  end
  if not rest or game.tick - rest.seen > attack_book.HOT_TICKS then
    rest = { since = game.tick }
    storage.wave_rest[si] = rest
  end
  rest.seen = game.tick
  local held = game.tick - rest.since
  if held <= M.BOUND_TICKS then
    return false
  end
  if not rest.told then
    rest.told = true
    log(string.format("[ai-companion] [HOLD FAULT] wave: the base's waves held her steps %d ticks, past "
      .. "their bound (%d): the steps go on, the defence and the repairs first", held, M.BOUND_TICKS))
  end
  return true
end

-- The units a member saw on `e`'s straight way to `pos` (sampled every attack_book.WAY_STEP): a
-- group she fled from whose units' sight the way enters (roam_book.in_sight_at: what a player saw,
-- never units out of sight) -- a wave's units move off its hits (run 1221-14 walked a lab fill
-- into 18 of them by the lab); a still group farther off is a place to avoid, never a hold of
-- every step near it; as a wave record, or nil.
local function seen_on_way(e, pos)
  local si, a = e.surface.index, e.position
  local samples = math.max(1, math.ceil(u.distance(a, pos) / attack_book.WAY_STEP))
  for k = 0, samples do
    local q = { x = a.x + (pos.x - a.x) * k / samples, y = a.y + (pos.y - a.y) * k / samples }
    local group = roam_book.in_sight_at(si, q)
    if group then
      local hot = attack_book.hot(si)
      return { wave = hot and hot.id or 0, last = hot and hot.last or game.tick, x = group.x, y = group.y }
    end
  end
  return nil
end

-- The wave at the base on `e`'s way to `pos` (its place or her straight way to it) -- within her
-- watch of its alerted area (attack_book: the hits on our buildings), or of units a member saw
-- (seen_on_way), only its area itself once the waves have held past their bound (restless) --,
-- or nil.
function M.on_way(e, pos)
  local si = e.surface.index
  local wave = pos and (attack_book.wave_on_way(si, e.position, pos, threat.WATCH) or seen_on_way(e, pos))
  if not wave or not restless(si) then
    return wave
  end
  return attack_book.wave_on_way(si, e.position, pos, 0)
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
    local what = wave.x and string.format("units seen at (%.0f,%.0f)", wave.x, wave.y)
      or string.format("a wave at the base (attack %d, its last hit at tick %d)", wave.wave, wave.last)
    log(string.format("[ai-companion] [WHY] #%d holds her steps: %s", cid, what))
  end
  storage.wave_wait[cid] = { wave = wave.wave, until_tick = game.tick + M.RECHECK }
  return wave
end

function M.waiting(cid)
  local held = storage.wave_wait and storage.wave_wait[cid]
  return held ~= nil and game.tick < held.until_tick
end

return M
