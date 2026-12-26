-- The attack book (factorio-ai docs/combat.md 3.6): the enemies' attacks on the base, from the
-- game's own events -- a building of the players' forces (commands/base_map.lua's) damaged or
-- destroyed with the enemy force as the attacker. Damage in one chunk within GAP ticks of the
-- last is one attack: its chunk, first and last tick, damage, the attackers' kinds (hits by
-- name), the buildings lost (by name), the place of its first hit (hx, hy: the base's edge the
-- attack came at), the spawner it came from (sx, sy: its wave's, nest_waves; nil while none is seen) and the
-- ruins (commands/attack_ruins.lua: what the rebuild places again) --, the wave it belongs to (`wave`, the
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
--                               raided (raided), by_camps ({[camp id] = the last tick its units
--                               struck}), lost, ruins, turrets}}, gone, guards, group_stands}:
--                               each attack whose last hit came after since_tick (at most
--                               REPLY_MAX, the newest) and every attack asked by id (the ones the
--                               controller holds open: always answered; gone: those asked the
--                               book no longer keeps, past RING); over: GAP passed since its
--                               last hit; spent: over and its units dead: no threat of its own left
--                               (spent); waves: how many the nest it came from was seen to send, and front:
--                               that nest as the fronts name it ({x, y}), while it is a front (else
--                               none); ruins: those not standing again;
--                               turrets: the players'
--                               ammo turrets within a gun turret's range of its first hit; loaded: how
--                               many of them had their first load (first_group.had_load); needs:
--                               the gun turrets that side needs with the rounds in those turrets against
--                               the nests it faces, its wave's among them (commands/base_fronts.lua
--                               asked_at; none: not known), least: those it needs even once each fires
--                               the magazine asked for (guard_need.guard_of), magazine: that one, research:
--                               what makes even that one hurt the crowd; guards:
--                               the same count of turrets at the point x,y of surface 1, when one is asked
--                               ("-" stands for no ids); group_stands: whether the base's first whole
--                               turret group stands there (first_group.stands); base: the players'
--                               force's spawn;
--                               polluted_nests, fronts, works: commands/base_fronts.lua; facing: the side of
--                               the base toward the seen spawner nearest to it ({x, y, turrets}:
--                               base_fronts.nearest; none seen: nothing)
--
-- area(rec)                     -> where the attack `rec` stands: {x, y, spread}, the centre and
--                                  half-diagonal of the box of what it hit
-- wave_at(si, p, margin, except) -> of the attacks with a hit within HOT_TICKS whose area plus
--                                  `margin` holds point p on surface si, the one whose centre is
--                                  nearest it (its area, wave = id, last), or nil; none that
--                                  `except`(that answer) takes out
-- wave_on_way(si, a, b, margin, except) -> the same for any point of the straight way from a to b
-- units_at(surface, id)         -> the units seen within their watch of where the attack `id` hit, read
--                                  once a tick; nil: none, and nobody sees that place
-- stands(surface, id)           -> whether the attack `id` is a danger where it hit: a unit is seen there,
--                                  or (`true` second) nobody sees that place and it was not seen empty
--                                  since its last hit (rec.empty: the tick it was) -- asked anew of a place
--                                  no longer in sight, one step to and fro called her home over and over
-- hot(si, keep), HOT_TICKS      -> commands/attack_hot.lua: the attack hitting surface si now
-- raided(rec)                   -> the last tick a unit of no camp (roam_book.camp_with, asked now: one that
--                                  joined a camp since is the camp's) struck in the attack `rec` -- a real
--                                  wave, no camp's own attack --, or nil: the one answer to whose
--                                  attack it is. A camp's order goes on and is given while only camps
--                                  strike (clear_progress.base_hit; Python: defence_wave)
-- wave_of(id)                   -> the wave attack `id` belongs to: the id of its first attack
local u = require("commands.init")
local geometry = require("commands.geometry")
local attack_hot = require("commands.attack_hot")
local base_fronts = require("commands.base_fronts")
local base_map = require("commands.base_map")
local clearing_turrets = require("commands.clearing_turrets")
local combat_threat = require("commands.combat_threat")
local first_group = require("commands.first_group")
local command_args = require("commands.command_args")
local guard_need = require("commands.guard_need")
local nest_book = require("commands.nest_book")
local nest_waves = require("commands.nest_waves")
local roam_book = require("commands.roam_book")
local ruins = require("commands.attack_ruins")
local seen_map = require("commands.seen_map")

local M = {}

M.RING = 200 -- attacks kept
M.GAP, M.HOT_TICKS, M.hot = attack_hot.GAP, attack_hot.TICKS, attack_hot.hot -- (GAP: module header)
M.WAY_STEP = 16 -- tiles between the points of a way looked at
M.REPLY_MAX = 20 -- attacks one /fac_threats reply carries (RCON's reply stays small)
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

-- The book, made on first use.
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
    wave = of_wave and of_wave.wave or b.next_id,
    began = of_wave and of_wave.began or game.tick,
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
    by_camps = {},
  }
  geometry.widen(rec, e.position.x, e.position.y)
  b.attacks[rec.id] = rec
  b.order[#b.order + 1] = rec.id
  b.open[key] = rec.id
  trim(b)
  return rec
end

function M.area(rec)
  local centre, spread = geometry.box_middle(rec)
  return { x = centre.x, y = centre.y, spread = spread }
end

-- The area of the attack `rec` as wave_at answers it.
local function wave_area(rec)
  local area = M.area(rec)
  area.wave, area.last = rec.id, rec.last
  return area
end

function M.wave_at(si, p, margin, except)
  local best, best_d = nil, math.huge
  for _, id in pairs((storage.attack_book or {}).open or {}) do
    local rec = storage.attack_book.attacks[id]
    local holds = attack_hot.on(rec, si)
      and p.x >= rec.x1 - margin
      and p.x <= rec.x2 + margin
      and p.y >= rec.y1 - margin
      and p.y <= rec.y2 + margin
    local area = holds and wave_area(rec)
    if area and not (except and except(area)) then
      local d = (area.x - p.x) ^ 2 + (area.y - p.y) ^ 2
      if d < best_d then
        best_d, best = d, area
      end
    end
  end
  return best
end

function M.wave_of(id)
  local rec = M.book().attacks[id]
  return rec and rec.wave or id -- (one trimmed: a wave of its own)
end

local read = { tick = -1 } -- (this tick's units by attack: every step held and every place of a choice asks)

function M.units_at(surface, id)
  if read.tick ~= game.tick then
    read = { tick = game.tick }
  end
  if read[id] == nil then
    local area = M.area(M.book().attacks[id])
    local units = seen_map.seen_units(surface, area, area.spread + combat_threat.WATCH)
    local seen = #units > 0 or seen_map.in_sight(surface, area.x, area.y)
    read[id] = seen and units or false
  end
  return read[id] or nil
end

function M.stands(surface, id)
  local rec, units = M.book().attacks[id], M.units_at(surface, id)
  if not units then
    return not (rec.empty and rec.empty > rec.last), true
  end
  rec.empty = #units == 0 and game.tick or nil
  return #units > 0
end

function M.wave_on_way(si, a, b, margin, except)
  local wave = M.wave_at(si, a, margin, except)
  if wave then
    return wave
  end
  for _, q in ipairs(geometry.leg_points(a, b, M.WAY_STEP)) do
    wave = M.wave_at(si, q, margin, except)
    if wave then
      return wave
    end
  end
  return nil
end

-- Whether `e` is a turret set down for a fight, not the base's (module header).
local function fights_own(e)
  return e.type == "ammo-turret" and clearing_turrets.units()[e.unit_number] ~= nil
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

-- Whose unit struck last noted in the attack `rec`: a camp's that books it (`by_camps`), else its own
-- (`raider`) -- a worm is neither --, and each unit that struck (`strikers`: any_alive).
local function note_striker(rec, unit)
  if unit.type ~= "unit" then
    return
  end
  rec.strikers = rec.strikers or {}
  rec.strikers[unit.unit_number] = unit
  local camp = roam_book.camp_with(unit)
  if not camp then
    rec.raider = { unit = unit, tick = game.tick }
    return
  end
  rec.by_camps = rec.by_camps or {}
  rec.by_camps[tostring(camp)] = game.tick
end

-- Whether a unit that struck in the attack `rec` lives yet, the dead ones out of its book.
local function any_alive(rec)
  for id, unit in pairs(rec.strikers or {}) do
    if unit.valid then
      return true
    end
    rec.strikers[id] = nil
  end
  return false
end

-- Why: a few strays that bit the base and died there held its first turrets at that side while a nest was
-- about to send its wave at another. What: whether the attack `rec`, `over` or not, leaves its side no
-- threat of its own: every unit that struck is dead -- the next wave is a front's.
local function spent(rec, over)
  return over and not any_alive(rec)
end

-- The front of the seen nest the attack `rec` came from, or nil.
local function front_of(rec)
  local nest = rec.sx and nest_book.part_at(rec.surface, { x = rec.sx, y = rec.sy }) or nil
  return nest and base_fronts.faces(rec.surface, nest)
end

function M.raided(rec)
  local raider = rec.raider
  if not raider then
    return nil
  end
  local booked = raider.unit.valid and roam_book.camp_with(raider.unit)
  return not booked and raider.tick or nil
end

-- The guards of the side the attack `rec` struck and its need (guard_need.guard_of against every nest it
-- faces: base_fronts.asked_at).
local function guards_of(rec, surface)
  local side = { x = rec.hx, y = rec.hy }
  return guard_need.guard_of(surface, side, function(fired)
    return base_fronts.asked_at(surface, side, fired)
  end)
end

-- The companions within their watch of the place `p` on `surface`, "#1,#3" or "none".
local function companions_near(surface, p)
  local near = {}
  for cid in pairs(storage.companions or {}) do
    local body = u.body(cid)
    local here = body and body.surface.index == surface.index
    if here and u.distance(body.position, p) <= combat_threat.WATCH then
      near[#near + 1] = "#" .. cid
    end
  end
  table.sort(near)
  return #near > 0 and table.concat(near, ",") or "none"
end

-- Why: whether a wave broke in where turrets were missing or empty, or nobody stood, was in no log. What: one
-- line a wave, at its first hit `rec`, of what it met there; `wave`: its record (nest_waves).
local function tell_met(rec, wave, surface)
  local side = { x = rec.hx, y = rec.hy }
  local turrets, need = guards_of(rec, surface)
  local loaded, rounds = guard_need.loaded_at(surface, side)
  local source = wave.x and string.format("(%.0f,%.0f)", wave.x, wave.y) or "none seen"
  local text = "[ai-companion] [wave] %d tick=%d at (%.0f,%.0f): units=%d spawner=%s turrets=%d needed=%s "
    .. "loaded=%d rounds=%d companions=%s"
  log(string.format(text, rec.wave, game.tick, side.x, side.y, wave.units, source, turrets,
    need.turrets or "unknown", loaded, rounds, companions_near(surface, side)))
end

-- on_entity_damaged (filtered by DAMAGE_FILTERS).
function M.on_damaged(ev)
  local rec = (ev.final_damage_amount or 0) > 0 and enemy_hit(ev) or nil
  if rec then
    local kind = attacker(ev)
    note_striker(rec, ev.cause)
    rec.kinds[kind] = (rec.kinds[kind] or 0) + 1
    local is_first = rec.id == rec.wave and rec.damage == 0
    rec.damage = rec.damage + ev.final_damage_amount
    rec.last = game.tick
    local wave = nest_waves.note(rec.wave, rec, ev.entity.surface, ev.entity.position)
    rec.sx, rec.sy = wave.x, wave.y
    if is_first then
      tell_met(rec, wave, ev.entity.surface)
    end
  end
end

-- on_entity_died (events.lua dispatches): a base building the enemies destroyed.
function M.on_died(ev)
  local rec = enemy_hit(ev)
  if rec then
    rec.lost[ev.entity.name] = (rec.lost[ev.entity.name] or 0) + 1
    rec.last = game.tick
    ruins.keep(rec, ev.entity)
  end
end

-- The ruins of the attack `rec` not standing again, and its guards_of.
local function after(rec)
  local surface = game.surfaces[rec.surface]
  if not (surface and rec.hx) then
    return {}, 0, {}
  end
  return ruins.fallen(rec, surface), guards_of(rec, surface)
end

-- An attack's record as /fac_threats replies it.
local function reply_of(rec)
  local fallen, turrets, need = after(rec)
  local front = front_of(rec)
  local over = game.tick - rec.last > M.GAP
  if over then
    ruins.tell_unkept(rec)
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
    wave = rec.wave,
    began = rec.began,
    first = rec.first,
    last = rec.last,
    raided = M.raided(rec),
    by_camps = rec.by_camps,
    over = over,
    spent = spent(rec, over),
    waves = front and front.waves,
    front = front and front.nest,
    damage = math.floor(rec.damage + 0.5),
    kinds = rec.kinds,
    lost = rec.lost,
    ruins = fallen,
    turrets = turrets,
    loaded = need.loaded,
    needs = need.turrets,
    least = need.least,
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

commands.add_command("fac_threats", nil, function(cmd)
  u.safe_command(function()
    local home = { surface = game.surfaces[1], force = game.forces.player }
    local spawn = home.force.get_spawn_position(home.surface)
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
    local polluted, fronts = base_fronts.list(home.surface)
    local attacks, gone = M.answer(tonumber(words[1]) or -1, asked)
    u.json_response({
      base = { x = spawn.x, y = spawn.y },
      attacks = attacks,
      count = #attacks, -- (an empty list may come as {}: the count says how many)
      gone = gone,
      guards = at and (guard_need.guards_at(home.surface, at)) or nil,
      group_stands = first_group.stands(home),
      polluted_nests = polluted,
      fronts = fronts,
      works = base_fronts.works(home.surface),
      facing = base_fronts.nearest(home.surface, spawn),
    })
  end)
end)

return M
