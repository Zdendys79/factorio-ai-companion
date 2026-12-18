-- The attack book (factorio-ai docs/combat.md 3.6): the enemies' attacks on the base, from the
-- game's own events -- a building of the players' forces (commands/base_map.lua's) damaged or
-- destroyed with the enemy force as the attacker. Damage in one chunk within GAP ticks of the
-- last is one attack: its chunk, first and last tick, damage, the attackers' kinds (hits by
-- name) and the buildings lost (by name). The newest RING attacks kept:
--   storage.attack_book = {next_id, attacks = {[id] = record}, order = {id...}, open = {[key] = id}}
--
-- /fac_threats [since_tick]  -> {attacks = {{id, surface, x, y, first, last, damage, kinds,
--                               lost}}}: each attack whose last hit came after since_tick, once
local u = require("commands.init")
local base_map = require("commands.base_map")

local M = {}

M.GAP = 1800 -- ticks: damage in a chunk within this of its last hit is the same attack
M.RING = 200 -- attacks kept
local ENEMY = "enemy"
-- types no attack on the base hits (the enemies' own, characters, trees and rocks): left out of
-- on_entity_damaged by the game itself (base_map.keeps judges the rest)
local NOT_BASE =
  { "unit", "unit-spawner", "turret", "segmented-unit", "spider-unit", "character", "tree", "simple-entity" }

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
    return rec
  end
  b.next_id = b.next_id + 1
  rec = {
    id = b.next_id,
    surface = e.surface.index,
    cx = cx,
    cy = cy,
    first = game.tick,
    last = game.tick,
    damage = 0,
    kinds = {},
    lost = {},
  }
  b.attacks[rec.id] = rec
  b.order[#b.order + 1] = rec.id
  b.open[key] = rec.id
  trim(b)
  return rec
end

-- The attack event `ev` on a base building by the enemy force, or nil.
local function enemy_hit(ev)
  if ev.force and ev.force.name == ENEMY and base_map.keeps(ev.entity) then
    return attack_on(ev.entity)
  end
  return nil
end

local function attacker(ev)
  return ev.cause and ev.cause.valid and ev.cause.name or "unknown"
end

-- on_entity_damaged (filtered by DAMAGE_FILTERS).
function M.on_damaged(ev)
  local rec = enemy_hit(ev)
  if rec then
    local kind = attacker(ev)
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
  end
end

-- The attacks whose last hit came after tick `since`, oldest first.
function M.since(since)
  local b, out = M.book(), {}
  for _, id in ipairs(b.order) do
    local rec = b.attacks[id]
    if rec and rec.last > since then
      out[#out + 1] = {
        id = rec.id,
        surface = rec.surface,
        x = rec.cx * 32 + 16,
        y = rec.cy * 32 + 16,
        first = rec.first,
        last = rec.last,
        damage = math.floor(rec.damage + 0.5),
        kinds = rec.kinds,
        lost = rec.lost,
      }
    end
  end
  return out
end

commands.add_command("fac_threats", nil, function(cmd)
  u.safe_command(function()
    u.json_response({ attacks = M.since(tonumber(u.words(cmd.parameter)[1]) or -1) })
  end)
end)

return M
