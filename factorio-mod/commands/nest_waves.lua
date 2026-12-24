-- The waves the nests sent at the base (factorio-ai docs/combat.md 3.6; P28: only what was seen counts).
--
-- Why: a wave leaves its nest nearly empty, so the crowd standing there says the least right after the
-- largest attack; and it strikes the base where its way ends, not where the base comes nearest the nest.
-- What each nest was seen to send, and where that struck, is the best word on its next wave.
-- What:
-- - note(id, attack, surface, hit): the wave `id` of the attack book hits the base at `hit`, a hit of its
--   record `attack`: booked with the first hit of each of its attacks, the most units seen at one look round
--   its hits (within the watch; a look every seen_map.EVERY) and its nest -- the seen structure nearest the
--   spawner an attacker of it came from (when the game tells one), else nearest its first hit; with no nest
--   seen yet it waits in the book for the first one that is, and with none seen where that spawner stands
--   the nearest one is its nest only until that one is seen;
-- - struck(si, p, reach): the waves that struck the base within `reach` of `p`, those whose nest stands or is
--   not seen yet;
-- - nest_of(wave): a structure of the nest the wave came from ({x, y}), or nil: none was seen, or it stands
--   no more;
-- - sent(si, parts): how many waves the nest of the structure records `parts` sent and where they struck
--   first ({{x, y}}), at least one place for each chunk of the base they struck first in;
-- - crowd(si, parts): name -> the most units of each kind one of them showed.
-- storage.nest_waves = {{id, surface, x, y (its nest), sure (the one its spawner stands in), from (that
-- spawner's place), sought (the tick its nest was looked for), hits = {{x, y}}, crowd = {name -> count},
-- units, looked, count, firsts}}: a wave leaves the book with its nest. Of a wave that is over nobody asks
-- more than the above: as a new one comes, the waves over are one record for each place they came from
-- (absorb: `count` of them, struck first at hits[1] and `firsts`), so the book grows with the nests and the
-- places struck, never with the time played.
local u = require("commands.init")
local attack_hot = require("commands.attack_hot")
local chunk_key = require("commands.map_keys").chunk_key
local nest_book = require("commands.nest_book")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")

local M = {}

local function book()
  storage.nest_waves = storage.nest_waves or {}
  return storage.nest_waves
end

-- Whether the nest booked for `wave` stays its own: the one its spawner stands in, or no spawner is told.
local function is_settled(wave)
  return wave.x ~= nil and (wave.sure or not wave.from)
end

-- The nest of `wave` booked once one is seen, looked for again once a tick until it is settled (module
-- header).
local function locate(wave)
  if is_settled(wave) or (wave.x and wave.sought == game.tick) then
    return
  end
  local own = wave.from and nest_book.part_at(wave.surface, wave.from)
  local nest = own or nest_book.closest(wave.surface, wave.from or wave.hits[1]) or {}
  wave.x, wave.y, wave.sure, wave.sought = nest.x, nest.y, own ~= nil, game.tick
end

function M.nest_of(wave)
  locate(wave)
  return wave.x and nest_book.part_at(wave.surface, wave) or nil
end

-- Whether the nest `wave` came from stands no more.
local function is_over(wave)
  return M.nest_of(wave) == nil and is_settled(wave)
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

-- Whether `one` and `other` came from one place, whatever nest is seen later: booked to the same structure
-- for good, or sent by the same spawner, no seen nest's yet.
local function same_source(one, other)
  if one.surface ~= other.surface or is_settled(one) ~= is_settled(other) then
    return false
  end
  if is_settled(one) then
    return one.x == other.x and one.y == other.y
  end
  return one.from ~= nil and other.from ~= nil and u.distance(one.from, other.from) == 0
end

-- Where the waves of the record `wave` struck first.
local function firsts_of(wave)
  local firsts = { wave.hits[1] }
  for _, hit in ipairs(wave.firsts or {}) do
    firsts[#firsts + 1] = hit
  end
  return firsts
end

-- The wave `other` told by the record `wave` from now on: every place struck, the first ones one a chunk, the
-- most units of each kind.
local function absorb(wave, other)
  local firsts, chunks = firsts_of(wave), {}
  for _, hit in ipairs(firsts) do
    chunks[chunk_key(hit.x, hit.y)] = true
  end
  wave.firsts = wave.firsts or {}
  for _, hit in ipairs(firsts_of(other)) do
    local chunk = chunk_key(hit.x, hit.y)
    if not chunks[chunk] then
      chunks[chunk] = true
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
  local first = { x = attack.hx, y = attack.hy }
  if not struck_near(wave, first, 0) then
    wave.hits[#wave.hits + 1] = first
  end
  wave.from = wave.from or (attack.sx and { x = attack.sx, y = attack.sy }) or nil
  locate(wave)
  look(wave, surface, hit)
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

function M.sent(si, parts)
  local count, firsts = 0, {}
  for _, wave in ipairs(waves_of(si, parts)) do
    count = count + (wave.count or 1)
    for _, hit in ipairs(firsts_of(wave)) do
      firsts[#firsts + 1] = hit
    end
  end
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
