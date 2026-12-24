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
-- - sent(si, parts): the waves the nest of the structure records `parts` sent, in the order they came;
-- - crowd(si, parts): name -> the most units of each kind one of them showed.
-- storage.nest_waves = {{id, surface, x, y (its nest), sure (the one its spawner stands in), from (that
-- spawner's place), sought (the tick its nest was looked for), hits = {{x, y}}, crowd = {name -> count},
-- units, looked}}: a wave leaves the book with its nest.
local u = require("commands.init")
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

local function forget_gone(waves)
  for i = #waves, 1, -1 do
    if is_over(waves[i]) then
      table.remove(waves, i)
    end
  end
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
  local waves = book()
  forget_gone(waves)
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

-- Whether one of the wave's booked hits lies within `reach` of `p`.
local function struck_near(wave, p, reach)
  for _, hit in ipairs(wave.hits) do
    if u.distance(hit, p) <= reach then
      return true
    end
  end
  return false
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

function M.sent(si, parts)
  local out = {}
  for _, wave in ipairs(book()) do
    locate(wave)
    if wave.surface == si and wave.x and came_from_one(wave, parts) then
      out[#out + 1] = wave
    end
  end
  return out
end

function M.crowd(si, parts)
  local most = {}
  for _, wave in ipairs(M.sent(si, parts)) do
    for name, count in pairs(wave.crowd) do
      most[name] = math.max(most[name] or 0, count)
    end
  end
  return most
end

return M
