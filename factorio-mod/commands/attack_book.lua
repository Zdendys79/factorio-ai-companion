-- The attack book (factorio-ai docs/combat.md 3.6): the enemies' attacks on the base, from the
-- game's own events -- a building of the players' forces (commands/base_map.lua's) damaged or
-- destroyed with the enemy force as the attacker. Damage in one chunk within GAP ticks of the
-- last is one attack: its chunk, first and last tick, damage, the attackers' kinds (hits by
-- name), the buildings lost (by name), the place of its first hit (hx, hy: the base's edge the
-- attack came at), the spawner it came from (sx, sy: its first attacker's that has one) and the
-- ruins -- each lost building as it stood (name, x, y, dir 0-3, recipe, ug), what the rebuild
-- places again (Python, through the build queue), and the box of every building it hit (x1, y1,
-- x2, y2: the wave's area). The newest RING attacks kept:
--   storage.attack_book = {next_id, attacks = {[id] = record}, order = {id...}, open = {[key] = id}}
--
-- /fac_threats [since_tick [id,id...]] -> {base = {x, y}, attacks = {{id, surface, x, y, hx, hy,
--                               sx, sy, first, last, over, damage, kinds, lost, ruins, turrets}},
--                               gone}:
--                               each attack whose last hit came after since_tick (at most
--                               REPLY_MAX, the newest) and every attack asked by id (the ones the
--                               controller holds open: always answered; gone: those asked the
--                               book no longer keeps, past RING); over: GAP passed since its
--                               last hit; ruins: those not standing again; turrets: the players'
--                               ammo turrets within a gun turret's range of its first hit (a stand's
--                               short-lived ones left out: turret_place.marked_near); base: the
--                               players' force's spawn;
--                               polluted_nests: the seen nests' chunks of surface 1 the pollution
--                               reaches or nears within FRONT tiles (a wave is coming); fronts:
--                               one {x, y, ex, ey, turrets} each -- the nest, the base's building
--                               nearest it (ex, ey: the edge a wave comes at) and the players' ammo
--                               turrets within a gun turret's range of that edge (a stand's left out)
--
-- wave_at(si, p, margin)        -> of the attacks with a hit within HOT_TICKS whose area plus
--                                  `margin` holds point p on surface si, the one whose centre is
--                                  nearest it ({x, y, spread, wave = id, last}: its centre and
--                                  half-diagonal), or nil
-- wave_on_way(si, a, b, margin) -> the same for any point of the straight way from a to b
-- hot(si)                       -> the attack record hitting surface si now, the newest, or nil
local u = require("commands.init")
local base_map = require("commands.base_map")
local turret_place = require("commands.turret_place")

local M = {}

M.GAP = 1800 -- ticks: damage in a chunk within this of its last hit is the same attack
M.RING = 200 -- attacks kept
M.RUINS_MAX = 64 -- lost buildings an attack keeps as they stood
M.HOT_TICKS = 1200 -- a wave is at the base while its last hit is this recent
M.WAY_STEP = 16 -- tiles between the points of a way looked at
M.REPLY_MAX = 20 -- attacks one /fac_threats reply carries (RCON's reply stays small)
M.FRONT = 64 -- tiles: a nest this near the pollution's edge (two chunks) is reached within minutes
local ENEMY = "enemy"
-- types no attack on the base hits (the enemies' own, trees and rocks): left out of
-- on_entity_damaged by the game itself (base_map.keeps judges the rest); a character's damage
-- passes for combat_log.on_hit, events.lua routes it there and never here
local NOT_BASE =
  { "unit", "unit-spawner", "turret", "segmented-unit", "spider-unit", "tree", "simple-entity" }

M.DAMAGE_FILTERS = {}
for i, kind in ipairs(NOT_BASE) do
  M.DAMAGE_FILTERS[i] = { filter = "type", type = kind, invert = true, mode = i > 1 and "and" or nil }
end

-- The book (made, and its parts added, on first use: nil-safe for any older save).
function M.book()
  local b = storage.attack_book or {}
  b.next_id = b.next_id or 0
  for _, part in ipairs({ "attacks", "order", "open" }) do
    b[part] = b[part] or {}
  end
  storage.attack_book = b
  return b
end

-- The oldest attacks past RING dropped.
local function trim(b)
  while #b.order > M.RING do
    local id = table.remove(b.order, 1)
    local rec = b.attacks[id]
    b.attacks[id] = nil
    local key = rec and (rec.surface .. ":" .. rec.cx .. "," .. rec.cy)
    if key and b.open[key] == id then
      b.open[key] = nil
    end
  end
end

-- The attack on `e`'s chunk going on now, or a new one.
local function attack_on(e)
  local b = M.book()
  local cx, cy = math.floor(e.position.x / 32), math.floor(e.position.y / 32)
  local key = e.surface.index .. ":" .. cx .. "," .. cy
  local rec = b.attacks[b.open[key]]
  if rec and game.tick - rec.last <= M.GAP then
    return M.widen(rec, e.position)
  end
  b.next_id = b.next_id + 1
  rec = {
    id = b.next_id,
    surface = e.surface.index,
    cx = cx,
    cy = cy,
    first = game.tick,
    last = game.tick,
    hx = e.position.x,
    hy = e.position.y,
    damage = 0,
    kinds = {},
    lost = {},
    ruins = {},
  }
  M.widen(rec, e.position)
  b.attacks[rec.id] = rec
  b.order[#b.order + 1] = rec.id
  b.open[key] = rec.id
  trim(b)
  return rec
end

-- The attack `rec`'s area widened to the hit point `p`; the record.
function M.widen(rec, p)
  rec.x1, rec.y1 = math.min(rec.x1 or p.x, p.x), math.min(rec.y1 or p.y, p.y)
  rec.x2, rec.y2 = math.max(rec.x2 or p.x, p.x), math.max(rec.y2 or p.y, p.y)
  return rec
end

-- Whether attack `rec` hits surface `si` now: damage dealt, its last hit within HOT_TICKS.
local function hot_on(rec, si)
  return rec ~= nil
    and rec.surface == si
    and rec.x1 ~= nil
    and (rec.damage or 0) > 0
    and game.tick - rec.last <= M.HOT_TICKS
end

function M.wave_at(si, p, margin)
  local best, best_d = nil, math.huge
  for _, id in pairs((storage.attack_book or {}).open or {}) do
    local rec = storage.attack_book.attacks[id]
    local holds = hot_on(rec, si)
      and p.x >= rec.x1 - margin
      and p.x <= rec.x2 + margin
      and p.y >= rec.y1 - margin
      and p.y <= rec.y2 + margin
    if holds then
      local x, y = (rec.x1 + rec.x2) / 2, (rec.y1 + rec.y2) / 2
      local d = (x - p.x) ^ 2 + (y - p.y) ^ 2
      if d < best_d then
        best_d = d
        best = {
          x = x,
          y = y,
          spread = math.sqrt((rec.x2 - rec.x1) ^ 2 + (rec.y2 - rec.y1) ^ 2) / 2,
          wave = rec.id,
          last = rec.last,
        }
      end
    end
  end
  return best
end

-- The attack hitting surface `si` now whose last hit is the newest (an attack with damage within
-- HOT_TICKS), or nil.
function M.hot(si)
  local best
  for _, id in pairs((storage.attack_book or {}).open or {}) do
    local rec = storage.attack_book.attacks[id]
    if hot_on(rec, si) and (not best or rec.last > best.last) then
      best = rec
    end
  end
  return best
end

function M.wave_on_way(si, a, b, margin)
  local length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
  local samples = math.max(1, math.ceil(length / M.WAY_STEP))
  for k = 0, samples do
    local t = k / samples
    local wave = M.wave_at(si, { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t }, margin)
    if wave then
      return wave
    end
  end
  return nil
end

-- The attack event `ev` on a base building by the enemy force, or nil: only a hit whose cause is a
-- valid entity of the enemy force, dealt by the enemy force (a burning wreck, a fire with no cause
-- is no attack).
local function enemy_hit(ev)
  local cause = ev.cause
  local by_enemy = cause ~= nil and cause.valid and cause.force ~= nil and cause.force.name == ENEMY
  if by_enemy and ev.force and ev.force.name == ENEMY and base_map.keeps(ev.entity) then
    return attack_on(ev.entity)
  end
  return nil
end

local function attacker(ev)
  return ev.cause and ev.cause.valid and ev.cause.name or "unknown"
end

-- The spawner the attack `rec` came from noted once (sx, sy): the spawner of the first attacker
-- that has one (LuaCommandable.spawner of a unit; a worm or a unit with none has none).
local function note_source(rec, ev)
  if rec.sx or not (ev.cause and ev.cause.valid) then
    return
  end
  local commandable = ev.cause.commandable
  local spawner = commandable and commandable.spawner
  if spawner and spawner.valid then
    rec.sx, rec.sy = spawner.position.x, spawner.position.y
  end
end

-- on_entity_damaged (filtered by DAMAGE_FILTERS).
function M.on_damaged(ev)
  local rec = (ev.final_damage_amount or 0) > 0 and enemy_hit(ev) or nil
  if rec then
    local kind = attacker(ev)
    note_source(rec, ev)
    rec.kinds[kind] = (rec.kinds[kind] or 0) + 1
    rec.damage = rec.damage + ev.final_damage_amount
    rec.last = game.tick
  end
end

-- on_entity_died (events.lua dispatches): a base building the enemies destroyed.
function M.on_died(ev)
  local rec = enemy_hit(ev)
  if rec then
    rec.lost[ev.entity.name] = (rec.lost[ev.entity.name] or 0) + 1
    rec.last = game.tick
    rec.ruins = rec.ruins or {}
    if #rec.ruins < M.RUINS_MAX then
      rec.ruins[#rec.ruins + 1] = M.ruin(ev.entity)
    end
  end
end

-- The recipe machine `e` works or (a furnace) last worked, by name, or nil.
local function recipe_of(e)
  if e.type ~= "assembling-machine" and e.type ~= "furnace" then
    return nil
  end
  local recipe = e.get_recipe()
  if recipe then
    return recipe.name
  end
  local before = e.type == "furnace" and e.previous_recipe
  local name = before and before.name
  return type(name) == "string" and name or (name and name.name) or nil
end

-- The building `e` as it stood: {name, x, y, dir (0-3), recipe (an assembler's, a furnace's last;
-- or nil), ug (an underground belt's side, or nil)}.
function M.ruin(e)
  return {
    name = e.name,
    x = e.position.x,
    y = e.position.y,
    dir = math.floor(e.direction / 4),
    recipe = recipe_of(e),
    ug = e.type == "underground-belt" and e.belt_to_ground_type or nil,
  }
end

-- The tiles round a place a gun turret guards: its range, the prototype's the game loaded.
local function guard_radius()
  return prototypes.entity["gun-turret"].attack_parameters.range
end

-- The players' ammo turrets that reach `p` (guard_radius) -- a stand's short-lived ones left out
-- (they are picked up after her fight: no guard).
local function guards_at(surface, p)
  local radius = guard_radius()
  local count = surface.count_entities_filtered({
    type = "ammo-turret",
    force = "player",
    position = { x = p.x, y = p.y },
    radius = radius,
  })
  return count - turret_place.marked_near(surface, p, radius)
end

-- The ruins of the attack `rec` not standing again, and the players' ammo turrets guarding it.
local function after(rec)
  local surface = game.surfaces[rec.surface]
  if not (surface and rec.hx) then
    return {}, 0
  end
  local fallen = {}
  for _, ruin in ipairs(rec.ruins or {}) do
    if not surface.find_entity(ruin.name, { x = ruin.x, y = ruin.y }) then
      fallen[#fallen + 1] = ruin
    end
  end
  return fallen, guards_at(surface, { x = rec.hx, y = rec.hy })
end

-- The attacks whose last hit came after tick `since`, oldest first.
-- An attack's record as /fac_threats replies it.
local function reply_of(rec)
  local ruins, turrets = after(rec)
  return {
    id = rec.id,
    surface = rec.surface,
    x = rec.cx * 32 + 16,
    y = rec.cy * 32 + 16,
    hx = rec.hx,
    hy = rec.hy,
    sx = rec.sx,
    sy = rec.sy,
    box = rec.x1 and { rec.x1, rec.y1, rec.x2, rec.y2 } or nil,
    first = rec.first,
    last = rec.last,
    over = game.tick - rec.last > M.GAP,
    damage = math.floor(rec.damage + 0.5),
    kinds = rec.kinds,
    lost = rec.lost,
    ruins = ruins,
    turrets = turrets,
  }
end

function M.since(since)
  local b, out = M.book(), {}
  for _, id in ipairs(b.order) do
    local rec = b.attacks[id]
    if rec and rec.last > since then
      out[#out + 1] = reply_of(rec)
    end
  end
  return out
end

-- The reply's attacks: the newest REPLY_MAX hit after `since`, and every attack of `asked` (ids
-- the controller holds open) that the book still keeps -- never trimmed; the asked ones it no
-- longer keeps (past RING) in `gone`.
function M.answer(since, asked)
  local attacks = M.since(since)
  while #attacks > M.REPLY_MAX do
    table.remove(attacks, 1)
  end
  local listed, gone = {}, {}
  for _, a in ipairs(attacks) do
    listed[a.id] = true
  end
  local b = M.book()
  for _, id in ipairs(asked) do
    local rec = b.attacks[id]
    if not rec then
      gone[#gone + 1] = id
    elseif not listed[id] then
      listed[id] = true
      attacks[#attacks + 1] = reply_of(rec)
    end
  end
  return attacks, gone
end

-- Whether the pollution stands within FRONT tiles of (x, y): one look a chunk.
local function polluted_near(surface, x, y)
  for dx = -M.FRONT, M.FRONT, 32 do
    for dy = -M.FRONT, M.FRONT, 32 do
      if surface.get_pollution({ x + dx, y + dy }) > 0 then
        return true
      end
    end
  end
  return false
end

-- The base's building on surface 1 nearest (x, y) (base_map's entries), or nil.
local function edge_toward(x, y)
  local best, nearest = nil, math.huge
  for _, entry in pairs((storage.base_map or {}).entries or {}) do
    local d = (entry.x - x) ^ 2 + (entry.y - y) ^ 2
    if entry.surface == 1 and entry.type ~= "ammo-turret" and d < nearest then
      best, nearest = entry, d
    end
  end
  return best
end

-- The front of a nest at (x, y) (module header), or nil when the base has no building yet.
local function front_of(surface, x, y)
  local edge = edge_toward(x, y)
  if not edge then
    return nil
  end
  return { x = x, y = y, ex = edge.x, ey = edge.y, turrets = guards_at(surface, edge) }
end

-- The seen nests' chunks of surface 1 the pollution reaches or nears within FRONT (a wave is
-- coming), one structure a chunk looked at: their count and their fronts.
local function polluted_nests()
  local surface, fronts = game.surfaces[1], {}
  local n = 0
  for _, chunk in pairs((storage.nest_book or {})[1] or {}) do
    local _, rec = next(chunk)
    if rec and polluted_near(surface, rec.x, rec.y) then
      n = n + 1
      fronts[#fronts + 1] = front_of(surface, rec.x, rec.y)
    end
  end
  return n, fronts
end

commands.add_command("fac_threats", nil, function(cmd)
  u.safe_command(function()
    local spawn = game.forces.player.get_spawn_position(game.surfaces[1])
    local words = u.words(cmd.parameter)
    local asked = {}
    for id in string.gmatch(words[2] or "", "%d+") do
      asked[#asked + 1] = tonumber(id)
    end
    local attacks, gone = M.answer(tonumber(words[1]) or -1, asked)
    local polluted, fronts = polluted_nests()
    u.json_response({
      base = { x = spawn.x, y = spawn.y },
      attacks = attacks,
      count = #attacks, -- (an empty list may come as {}: the count says how many)
      gone = gone,
      polluted_nests = polluted,
      fronts = fronts,
    })
  end)
end)

return M
