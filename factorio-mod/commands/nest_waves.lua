-- The waves the nests sent at the base (factorio-ai docs/combat.md 3.6; P28: only what was seen counts).
--
-- Why: a wave leaves its nest nearly empty, so the crowd standing there says the least right after the
-- largest attack; and it strikes the base where its way ends, not where the base comes nearest the nest.
-- What each nest was seen to send, and where that struck, is the best word on its next wave.
-- What:
-- - note(id, attack, surface, hit): the wave `id` of the attack book hits the base at `hit`, a hit of its
--   record `attack`: booked with the first hit of each of its attacks, the most units seen at one look round
--   its hits (within the watch; a look every seen_map.EVERY) and its nest -- the seen spawner nearest its
--   first hit: worms send nobody, and of a unit on an attack the game names no spawner (its commandable's
--   is nil by then). None is its nest while ground nobody saw lies nearer on the side it came from: a nest
--   may stand there, which a look has to find (commands/scout_wave.lua); so with no spawner seen: the wave
--   waits in the book until its nest is known. Gives its record;
-- - struck(si, p, reach): the waves that struck the base within `reach` of `p`, those whose nest stands or is
--   not known yet;
-- - firsts(wave): where the waves of the record `wave` struck first ({{x, y, tick}});
-- - nest_of(wave): a structure of the nest the wave came from ({x, y}), or nil: it is not known, or it
--   stands no more;
-- - sent(si, parts): how many waves the nest of the structure records `parts` sent and where they struck
--   first ({{x, y, tick}}, the latest struck first), at least one place for each chunk of the base they
--   struck first in;
-- - crowd(si, parts): name -> the most units of each kind one of them showed.
-- storage.nest_waves = {{id, surface, x, y (its nest's spawner), hits = {{x, y, tick (none: before it was
-- booked)}}, crowd = {name -> count},
-- units, looked, sought (the tick its nest was looked for last), count, firsts}}: a wave leaves the book with
-- its nest. Of a wave that is over nobody asks
-- more than the above: as a new one comes, the waves over are one record for each place they came from
-- (absorb: `count` of them, struck first at hits[1] and `firsts`), so the book grows with the nests and the
-- places struck, never with the time played.
local u = require("commands.init")
local attack_hot = require("commands.attack_hot")
local CENTRE = require("commands.cleared_tally").CENTRE
local chunk_key = require("commands.map_keys").chunk_key
local nest_book = require("commands.nest_book")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")

local M = {}

local CHUNK_ACROSS = 32 * math.sqrt(2) -- tiles from a chunk's nearest corner to its farthest, at most

local function book()
  storage.nest_waves = storage.nest_waves or {}
  return storage.nest_waves
end

-- Whether a chunk nobody saw lies whole within `distance` tiles of `hit`, on the side of the base a wave that
-- struck there came from: nearer to the hit than to the base's centre.
local function is_unseen_nearer(si, hit, distance)
  for _, chunk in ipairs(seen_map.unseen_near(si, hit, distance - CHUNK_ACROSS, math.huge)) do
    local middle = { x = chunk.cx * 32 + 16, y = chunk.cy * 32 + 16 }
    if u.distance(middle, hit) < u.distance(middle, CENTRE)
      and seen_map.on_map(game.surfaces[si], chunk.cx, chunk.cy)
    then
      return true
    end
  end
  return false
end

-- The nest of `wave` booked once it is known (module header), looked for once a tick: every turret's and
-- every front's question of the same tick has the same answer.
local function locate(wave)
  if wave.x or wave.sought == game.tick then
    return
  end
  wave.sought = game.tick
  local hit = wave.hits[1]
  local spawner = nest_book.closest(wave.surface, hit, nest_book.SPAWNER)
  if spawner and not is_unseen_nearer(wave.surface, hit, u.distance(spawner, hit)) then
    wave.x, wave.y = spawner.x, spawner.y
  end
end

function M.nest_of(wave)
  locate(wave)
  return wave.x and nest_book.part_at(wave.surface, wave) or nil
end

-- Whether the nest `wave` came from stands no more.
local function is_over(wave)
  return M.nest_of(wave) == nil and wave.x ~= nil
end

-- Whether one of the wave's booked hits lies within `reach` of `p`.
local function struck_near(wave, p, reach)
  for _, hit in ipairs(wave.hits) do
    if u.distance(hit, p) <= reach then
      return true
    end
  end
  return false
end

-- Whether no hit of `wave` can come any more (its last look is at most seen_map.EVERY older than its last
-- hit).
local function is_past(wave)
  return game.tick - (wave.looked or 0) > attack_hot.GAP + seen_map.EVERY
end

-- Whether `one` and `other` came from one place: booked to the same spawner, or, their nest not known yet,
-- struck first in the same chunk, so the first one known is both's.
local function same_source(one, other)
  if one.surface ~= other.surface or one.x ~= other.x or one.y ~= other.y then
    return false
  end
  local here, there = one.hits[1], other.hits[1]
  return one.x ~= nil or chunk_key(here.x, here.y) == chunk_key(there.x, there.y)
end

function M.firsts(wave)
  local firsts = { wave.hits[1] }
  for _, hit in ipairs(wave.firsts or {}) do
    firsts[#firsts + 1] = hit
  end
  return firsts
end

-- The wave `other` told by the record `wave` from now on: every place struck, the first ones one a chunk with
-- the tick it was struck last, the most units of each kind.
local function absorb(wave, other)
  local firsts, chunks = M.firsts(wave), {}
  for _, hit in ipairs(firsts) do
    chunks[chunk_key(hit.x, hit.y)] = hit
  end
  wave.firsts = wave.firsts or {}
  for _, hit in ipairs(M.firsts(other)) do
    local chunk = chunk_key(hit.x, hit.y)
    local known = chunks[chunk]
    if known then
      known.tick = math.max(known.tick or 0, hit.tick or 0)
    else
      chunks[chunk] = hit
      wave.firsts[#wave.firsts + 1] = hit
    end
  end
  for _, hit in ipairs(other.hits) do
    if not struck_near(wave, hit, 0) then
      wave.hits[#wave.hits + 1] = hit
    end
  end
  for name, count in pairs(other.crowd) do
    wave.crowd[name] = math.max(wave.crowd[name] or 0, count)
  end
  wave.count = (wave.count or 1) + (other.count or 1)
end

-- The past one of `waves` that came from where the past `wave` did, or nil.
local function told_by(waves, wave)
  for _, other in ipairs(is_past(wave) and waves or {}) do
    if is_past(other) and same_source(other, wave) then
      return other
    end
  end
  return nil
end

-- The book's waves without those whose nest stands no more, the past ones of one source in one record.
local function tidied(waves)
  local out = {}
  for _, wave in ipairs(waves) do
    local told = not is_over(wave) and told_by(out, wave)
    if told then
      absorb(told, wave)
    elseif not is_over(wave) then
      out[#out + 1] = wave
    end
  end
  return out
end

local function find(id)
  for _, wave in ipairs(book()) do
    if wave.id == id then
      return wave
    end
  end
  return nil
end

local function enter(id, si)
  local waves = tidied(book())
  storage.nest_waves = waves
  local wave = { id = id, surface = si, hits = {}, crowd = {}, units = 0 }
  waves[#waves + 1] = wave
  return wave
end

local function look(wave, surface, hit)
  if wave.looked and game.tick - wave.looked < seen_map.EVERY then
    return
  end
  wave.looked = game.tick
  local seen, names = seen_map.seen_units(surface, hit, threat.WATCH), {}
  if #seen <= wave.units then
    return
  end
  for _, unit in ipairs(seen) do
    names[unit.name] = (names[unit.name] or 0) + 1
  end
  wave.crowd, wave.units = names, #seen
end

function M.note(id, attack, surface, hit)
  local wave = find(id) or enter(id, surface.index)
  local first = { x = attack.hx, y = attack.hy, tick = attack.first }
  if not struck_near(wave, first, 0) then
    wave.hits[#wave.hits + 1] = first
  end
  locate(wave)
  look(wave, surface, hit)
  return wave
end

function M.struck(si, p, reach)
  local out = {}
  for _, wave in ipairs(book()) do
    if wave.surface == si and struck_near(wave, p, reach) and not is_over(wave) then
      out[#out + 1] = wave
    end
  end
  return out
end

-- Whether the nest of `parts` is the one `wave` came from (nest_book.members' own bound: the very structure
-- booked may have fallen since).
local function came_from_one(wave, parts)
  for _, part in ipairs(parts) do
    if u.distance(part, wave) <= nest_book.NEST_GAP then
      return true
    end
  end
  return false
end

-- The booked waves the nest of `parts` sent (module header).
local function waves_of(si, parts)
  local out = {}
  for _, wave in ipairs(book()) do
    locate(wave)
    if wave.surface == si and wave.x and came_from_one(wave, parts) then
      out[#out + 1] = wave
    end
  end
  return out
end

-- Whether the place `one` was struck after `other` (of one tick: by their places, so the order stays).
local function struck_later(one, other)
  local here, there = one.tick or 0, other.tick or 0
  if here ~= there then
    return here > there
  end
  return one.x < other.x or (one.x == other.x and one.y < other.y)
end

function M.sent(si, parts)
  local count, firsts = 0, {}
  for _, wave in ipairs(waves_of(si, parts)) do
    count = count + (wave.count or 1)
    for _, hit in ipairs(M.firsts(wave)) do
      firsts[#firsts + 1] = hit
    end
  end
  table.sort(firsts, struck_later)
  return count, firsts
end

function M.crowd(si, parts)
  local most = {}
  for _, wave in ipairs(waves_of(si, parts)) do
    for name, count in pairs(wave.crowd) do
      most[name] = math.max(most[name] or 0, count)
    end
  end
  return most
end

return M
