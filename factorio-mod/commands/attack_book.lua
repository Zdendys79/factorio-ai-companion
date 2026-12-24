-- The attack book (factorio-ai docs/combat.md 3.6): the enemies' attacks on the base, from the
-- game's own events -- a building of the players' forces (commands/base_map.lua's) damaged or
-- destroyed with the enemy force as the attacker. Damage in one chunk within GAP ticks of the
-- last is one attack: its chunk, first and last tick, damage, the attackers' kinds (hits by
-- name), the buildings lost (by name), the place of its first hit (hx, hy: the base's edge the
-- attack came at), the spawner it came from (sx, sy: its first attacker's that has one) and the
-- ruins -- each lost building as it stood (M.ruin: its settings in the words of a build plan's
-- piece, build_plan.lua), what the rebuild places again (Python, through the build queue; at most
-- RUINS_MAX, how many more it lost logged once it is over) --, the wave it belongs to (`wave`, the
-- id of the wave's first attack, and `began`, that attack's first tick: one wave hits several
-- chunks) and the box of every building it hit (x1, y1, x2, y2: the wave's area). The newest RING
-- attacks kept:
--   storage.attack_book = {next_id, attacks = {[id] = record}, order = {id...}, open = {[key] = id}}
--
-- A fight's own turret (clearing_turrets.units: a clearing's backline, a stand's, one waiting to be
-- picked up again) is no part of the base here: a hit on it books no attack, it is no guard.
--
-- /fac_threats [since_tick [id,id... [x,y]]] -> {base = {x, y}, attacks = {{id, surface, x, y,
--                               hx, hy, sx, sy, wave, began, first, last, over, damage, kinds,
--                               lost, ruins, turrets}}, gone, guards}:
--                               each attack whose last hit came after since_tick (at most
--                               REPLY_MAX, the newest) and every attack asked by id (the ones the
--                               controller holds open: always answered; gone: those asked the
--                               book no longer keeps, past RING); over: GAP passed since its
--                               last hit; ruins: those not standing again; turrets: the players'
--                               ammo turrets within a gun turret's range of its first hit; needs:
--                               the gun turrets that side needs against the crowd at the nest that
--                               faces it with the rounds in those turrets (commands/guard_need.lua; 0:
--                               none known), magazine: the one they are to fire, research: what makes even
--                               that one hurt the crowd (both none at 0); guards:
--                               the same count of turrets at the point x,y of surface 1, when one is asked
--                               ("-" stands for no ids); base: the players' force's spawn;
--                               polluted_nests: the seen nests' chunks of surface 1 the pollution
--                               reaches or nears within FRONT tiles (a wave is coming); fronts:
--                               one {x, y, ex, ey, turrets, needs, magazine,
--                               research} each -- the nest, the
--                               base's building nearest it (ex, ey: the edge a wave comes at) and the
--                               players' ammo turrets within a gun turret's range of that edge, needs against
--                               that nest's crowd
--
-- area(rec)                     -> where the attack `rec` stands: {x, y, spread}, the centre and
--                                  half-diagonal of the box of what it hit
-- wave_at(si, p, margin)        -> of the attacks with a hit within HOT_TICKS whose area plus
--                                  `margin` holds point p on surface si, the one whose centre is
--                                  nearest it (its area, wave = id, last), or nil
-- wave_on_way(si, a, b, margin) -> the same for any point of the straight way from a to b
-- hot(si, keep)                 -> the attack record hitting surface si now, the newest (of those
--                                  keep(rec) takes, when given), or nil
-- wave_of(id)                   -> the wave attack `id` belongs to: the id of its first attack
local u = require("commands.init")
local geometry = require("commands.geometry")
local base_map = require("commands.base_map")
local chest_roles = require("commands.chest_roles")
local clearing_turrets = require("commands.clearing_turrets")
local combat_threat = require("commands.combat_threat")
local command_args = require("commands.command_args")
local guard_need = require("commands.guard_need")

local M = {}

M.GAP = 1800 -- ticks: damage in a chunk within this of its last hit is the same attack
M.RING = 200 -- attacks kept
M.RUINS_MAX = 32 * 32 -- lost buildings an attack keeps as they stood: a chunk of one-tile ones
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

-- The open attacks' key of the chunk (cx, cy) on surface `si`.
local function chunk_key(si, cx, cy)
  return si .. ":" .. cx .. "," .. cy
end

-- The oldest attacks past RING dropped.
local function trim(b)
  while #b.order > M.RING do
    local id = table.remove(b.order, 1)
    local rec = b.attacks[id]
    b.attacks[id] = nil
    local key = rec and chunk_key(rec.surface, rec.cx, rec.cy)
    if key and b.open[key] == id then
      b.open[key] = nil
    end
  end
end

-- The attack going on now in the chunk of `key`, or nil.
local function going_on(b, key)
  local rec = b.attacks[b.open[key]]
  return rec and game.tick - rec.last <= M.GAP and rec or nil
end

-- The wave the attack `rec` belongs to and that wave's first tick (its own in an older save).
local function wave_of(rec)
  return rec.wave or rec.id
end

local function began_of(rec)
  return rec.began or rec.first
end

-- The attack going on now on surface `si` whose box grown by the watch holds the point `p`, the
-- last hit first: a new attack at `p` is of its wave. Nil when none does.
local function same_wave(b, si, p)
  local best
  for key in pairs(b.open) do
    local rec = going_on(b, key)
    local near = rec
      and rec.surface == si
      and rec.x1
      and geometry.box_gap(rec, p) <= combat_threat.WATCH
    if near and (not best or rec.last > best.last) then
      best = rec
    end
  end
  return best
end

-- The attack on `e`'s chunk going on now, or a new one.
local function attack_on(e)
  local b = M.book()
  local cx, cy = math.floor(e.position.x / 32), math.floor(e.position.y / 32)
  local key = chunk_key(e.surface.index, cx, cy)
  local rec = going_on(b, key)
  if rec then
    geometry.widen(rec, e.position.x, e.position.y)
    return rec
  end
  b.next_id = b.next_id + 1
  local of_wave = same_wave(b, e.surface.index, e.position)
  rec = {
    id = b.next_id,
    wave = of_wave and wave_of(of_wave) or b.next_id,
    began = of_wave and began_of(of_wave) or game.tick,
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
  geometry.widen(rec, e.position.x, e.position.y)
  b.attacks[rec.id] = rec
  b.order[#b.order + 1] = rec.id
  b.open[key] = rec.id
  trim(b)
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

function M.area(rec)
  local centre, spread = geometry.box_middle(rec)
  return { x = centre.x, y = centre.y, spread = spread }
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
      local area = M.area(rec)
      local d = (area.x - p.x) ^ 2 + (area.y - p.y) ^ 2
      if d < best_d then
        best_d, best = d, area
        best.wave, best.last = rec.id, rec.last
      end
    end
  end
  return best
end

-- The attack hitting surface `si` now whose last hit is the newest (an attack with damage within
-- HOT_TICKS) -- of those `keep(rec)` takes, when given --, or nil.
function M.hot(si, keep)
  local best
  for _, id in pairs((storage.attack_book or {}).open or {}) do
    local rec = storage.attack_book.attacks[id]
    if hot_on(rec, si) and (not best or rec.last > best.last) and (not keep or keep(rec)) then
      best = rec
    end
  end
  return best
end

function M.wave_of(id)
  local rec = M.book().attacks[id]
  return rec and wave_of(rec) or id -- (one trimmed: a wave of its own)
end

function M.wave_on_way(si, a, b, margin)
  local wave = M.wave_at(si, a, margin)
  if wave then
    return wave
  end
  for _, q in ipairs(geometry.leg_points(a, b, M.WAY_STEP)) do
    wave = M.wave_at(si, q, margin)
    if wave then
      return wave
    end
  end
  return nil
end

-- Whether `e` is a turret set down for a fight, not the base's (module header).
local function fights_own(e)
  return e.type == "ammo-turret" and clearing_turrets.units()[e.unit_number] == true
end

-- The attack event `ev` on a base building by the enemy force, or nil: only a hit whose cause is a
-- valid entity of the enemy force, dealt by the enemy force (a burning wreck, a fire with no cause
-- is no attack) to what is the base's.
local function enemy_hit(ev)
  local cause = ev.cause
  local by_enemy = cause ~= nil and cause.valid and cause.force ~= nil and cause.force.name == ENEMY
  local dealt = by_enemy and ev.force and ev.force.name == ENEMY
  if dealt and base_map.keeps(ev.entity) and not fights_own(ev.entity) then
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

-- The lost building `e` kept among the ruins of the attack `rec`, once a spot (one placed again and
-- lost again replaces its earlier ruin); past RUINS_MAX it is only counted (`unkept`).
local function keep_ruin(rec, e)
  rec.ruins = rec.ruins or {}
  local ruin = M.ruin(e)
  for i, known in ipairs(rec.ruins) do
    if known.name == ruin.name and known.x == ruin.x and known.y == ruin.y then
      rec.ruins[i] = ruin
      return
    end
  end
  if #rec.ruins >= M.RUINS_MAX then
    rec.unkept = (rec.unkept or 0) + 1
    return
  end
  rec.ruins[#rec.ruins + 1] = ruin
end

-- on_entity_died (events.lua dispatches): a base building the enemies destroyed.
function M.on_died(ev)
  local rec = enemy_hit(ev)
  if rec then
    rec.lost[ev.entity.name] = (rec.lost[ev.entity.name] or 0) + 1
    rec.last = game.tick
    keep_ruin(rec, ev.entity)
  end
end

-- The name of what a filter or a furnace's last recipe names (`one`: {name = its name or its
-- prototype}), or nil: none.
local function named(one)
  local name = one and one.name
  return type(name) == "string" and name or (name and name.name) or nil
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
  return named(e.type == "furnace" and e.previous_recipe)
end

-- The items the inserter `e` takes only, "a|b|..." (inserter_filter.items' form), or nil: no
-- inserter, no filter, or a blacklist (no build of hers sets one).
local function filter_of(e)
  if e.type ~= "inserter" or not e.use_filters or e.inserter_filter_mode == "blacklist" then
    return nil
  end
  local items = {}
  for slot = 1, e.filter_slot_count do
    items[#items + 1] = named(e.get_filter(slot))
  end
  return #items > 0 and table.concat(items, "|") or nil
end

-- The splitter `e`'s filter item and the side it leaves on, or nil: any other splitter, whose
-- settings no build takes (P20; splitter_settings.lua: a filter with no side is refused).
local function splitter_of(e)
  if e.type ~= "splitter" then
    return nil, nil
  end
  local item, side = named(e.splitter_filter), e.splitter_output_priority
  if not item or side == "none" then
    return nil, nil
  end
  return item, side
end

-- The building `e` as it stood, a setting it has none of left out: {name, x, y, dir (0-3), mirror,
-- recipe (an assembler's, a furnace's last), ug (an underground belt's side), filter (an
-- inserter's), splitter_filter, splitter_output, chest_role, chest_item, chest_at, chest_fed
-- (chest_roles)}.
-- `e` is still valid: its chest's role goes only with on_object_destroyed.
function M.ruin(e)
  local role = chest_roles.get(e) or {}
  local ruin = {
    name = e.name,
    x = e.position.x,
    y = e.position.y,
    dir = math.floor(e.direction / 4),
    mirror = e.mirroring or nil,
    recipe = recipe_of(e),
    ug = e.type == "underground-belt" and e.belt_to_ground_type or nil,
    filter = filter_of(e),
    chest_role = role.role,
    chest_item = role.item,
    chest_at = role.at,
    chest_fed = role.fed,
  }
  ruin.splitter_filter, ruin.splitter_output = splitter_of(e)
  return ruin
end

-- The ruins of the attack `rec` not standing again, the players' ammo turrets guarding it and its
-- need (guard_need.facing).
local function after(rec)
  local surface = game.surfaces[rec.surface]
  if not (surface and rec.hx) then
    return {}, 0, { turrets = 0 }
  end
  local fallen = {}
  for _, ruin in ipairs(rec.ruins or {}) do
    if not surface.find_entity(ruin.name, { x = ruin.x, y = ruin.y }) then
      fallen[#fallen + 1] = ruin
    end
  end
  local side = { x = rec.hx, y = rec.hy }
  local guards, fired = guard_need.guards_at(surface, side)
  return fallen, guards, guard_need.facing(surface, side, fired)
end

-- The buildings past RUINS_MAX the attack `rec`, over, lost: logged once, how many.
local function tell_unkept(rec)
  if rec.unkept then
    local text = "[ai-companion] attack %d: %d buildings lost past the %d kept: not rebuilt"
    log(string.format(text, rec.id, rec.unkept, M.RUINS_MAX))
    rec.unkept = nil
  end
end

-- An attack's record as /fac_threats replies it.
local function reply_of(rec)
  local ruins, turrets, need = after(rec)
  local over = game.tick - rec.last > M.GAP
  if over then
    tell_unkept(rec)
  end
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
    wave = wave_of(rec),
    began = began_of(rec),
    first = rec.first,
    last = rec.last,
    over = over,
    damage = math.floor(rec.damage + 0.5),
    kinds = rec.kinds,
    lost = rec.lost,
    ruins = ruins,
    turrets = turrets,
    needs = need.turrets,
    magazine = need.magazine,
    research = need.research,
  }
end

-- The attacks whose last hit came after tick `since`, oldest first.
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
  local guards, fired = guard_need.guards_at(surface, edge)
  local need = guard_need.of_nest(surface, { x = x, y = y }, fired)
  return {
    x = x,
    y = y,
    ex = edge.x,
    ey = edge.y,
    turrets = guards,
    needs = need.turrets,
    magazine = need.magazine,
    research = need.research,
  }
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
    local at = nil
    if words[3] then
      at = command_args.point_arg(words[3]:match("^([^,]+),([^,]+)$"))
      if not at then
        return -- (told by point_arg)
      end
    end
    local attacks, gone = M.answer(tonumber(words[1]) or -1, asked)
    local polluted, fronts = polluted_nests()
    u.json_response({
      base = { x = spawn.x, y = spawn.y },
      attacks = attacks,
      count = #attacks, -- (an empty list may come as {}: the count says how many)
      gone = gone,
      guards = at and (guard_need.guards_at(game.surfaces[1], at)) or nil,
      polluted_nests = polluted,
      fronts = fronts,
    })
  end)
end)

return M
