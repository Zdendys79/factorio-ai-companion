-- What the combat loop tells (factorio-ai docs/combat.md 3.4, 3.7): one log line per change of a
-- companion's fight -- engage, kite, flee, heal, resume -- and her death booked with its cause.
-- Read by Python through remote.call("fac_companions", "watch") (commands/companion_remote.lua):
-- the fights for the hold registry (B2), the deaths to end the run with their cause.
--   change(cid, e, state, about, why) -- "[combat] #cid STATE tick=T at (x,y) ABOUT why=WHY"; where a
--                                        fight begins or ends (ARMED), ABOUT tells her arms too
--                                        (at her death those of her last look, the loop's rec.kit: her body
--                                        is emptied by then)
--   about(group)                      -- the target, or the count of the threats
--   progress(cid, e, word, detail, moved, group) -- a fight's progress line (module body)
--   on_died(ev)                       -- on_entity_died (events.lua): a companion's death booked;
--                                        a nest structure's death one "[combat] nest part died"
--                                        line (name, place, by=#cid or the killer's name, force)
--   on_hit(ev)                        -- on_entity_damaged of a character (events.lua): a worm's
--                                        spit that hit a companion, one "[combat] #cid hit" line
--                                        (by, distance, damage, health) -- the live measure of the
--                                        judge's shares (worm_toll) --
--                                        and booked for her next look (combat_worm_hit)
--   watch()                           -- {fights = {[cid] = {state, why, doing (what her clearing has
--                                        her do: nest_clear.doing), until}} and every
--                                        bounded wait of hers (bounded_hold.all: "arms:<cid>",
--                                        "camp:<cid>", "wave:<surface>") and every camp that
--                                        refuses a step (camp_hold.refusals: "refusal:<camp>"),
--                                        deaths = {[cid] = {tick, x, y, cause, force,
--                                        damage_type, state, step}}}
--   storage.dead_companions[cid] = the death's record -- the one death book (init.get_companion
--   books a body found gone with its tick only); a respawn clears it (companion.lua)
local worm_hit = require("commands.combat_worm_hit")
local bounded_hold = require("commands.bounded_hold")
local camp_hold = require("commands.camp_hold")

local arms = require("commands.combat_arms")

local M = {}

-- the states whose line tells what she fights with: a fight is judged by it
local ARMED = { engage = true, flee = true }

-- The gun, its rounds and the armour of `kit` (combat_arms.loadout).
local function arms_of(kit)
  if not kit then
    return " gun=none"
  end
  return string.format(" gun=%s rounds=%d armour=%s", kit.gun, kit.rounds, kit.armor or "none")
end

-- One line of a change of companion `cid`'s fight (never per tick: the loop calls it on a change).
function M.change(cid, e, state, about, why)
  local p = e.position
  log(
    string.format(
      "[ai-companion] [combat] #%d %s tick=%d at (%.1f,%.1f) %s why=%s",
      cid,
      state,
      game.tick,
      p.x,
      p.y,
      (about or "") .. (ARMED[state] and arms_of(arms.loadout(e)) or ""),
      why or ""
    )
  )
end

-- The target she shoots, else the count of the threats of `group` (nil: none read).
function M.about(group, target)
  if target and target.valid then
    return string.format("target=%s@(%.1f,%.1f)", target.name, target.position.x, target.position.y)
  end
  if not group then
    return "threats=0"
  end
  return string.format("threats=%d units+%d worms", #group.units, #group.worms)
end

-- A fight's progress line (combat_flight_check: at every check of a flight, every TOLD_TICKS of an
-- engagement: no fight goes unseen between its changes): `word` (fleeing, engaged), her place,
-- `detail` (a flight's walk, an engagement's why), the tiles she moved since the last line, her
-- health and the threats.
function M.progress(cid, e, word, detail, moved, group)
  log(
    string.format(
      "[ai-companion] [combat] #%d %s tick=%d at (%.1f,%.1f) %s moved=%.1f health=%d/%d %s",
      cid,
      word,
      game.tick,
      e.position.x,
      e.position.y,
      detail,
      moved,
      e.health,
      e.max_health,
      M.about(group)
    )
  )
end

-- The companion whose body `entity` is, or nil.
local function companion_of(entity)
  for cid, c in pairs(storage.companions or {}) do
    if c.entity == entity then
      return cid
    end
  end
  return nil
end

function M.on_hit(ev)
  local entity, cause = ev.entity, ev.cause
  if not (cause and cause.valid and cause.type == "turret" and cause.force.name == "enemy") then
    return
  end
  local cid = companion_of(entity)
  if not cid then
    return
  end
  local burn = worm_hit.burns(ev.source)
  worm_hit.note(cid, cause, burn) -- (her next look leaves its range: combat_loop)
  local p, w = entity.position, cause.position
  local distance = math.sqrt((p.x - w.x) ^ 2 + (p.y - w.y) ^ 2)
  log(
    string.format(
      "[ai-companion] [combat] #%d hit tick=%d at (%.1f,%.1f) by=%s@(%.1f,%.1f) distance=%.1f"
        .. " damage=%.1f%s health=%d/%d",
      cid,
      game.tick,
      p.x,
      p.y,
      cause.name,
      w.x,
      w.y,
      distance,
      ev.final_damage_amount or 0,
      burn and " (burn)" or "",
      entity.health,
      entity.max_health
    )
  )
end

-- The type of the step `cid`'s task pool runs now, or "none".
local function step_of(cid)
  local active = storage.active_step and storage.active_step[cid]
  local task = active and storage.tasks and storage.tasks[active.task_id]
  local step = task and task.steps[task.cursor]
  return step and step.type or "none"
end

-- The record of companion `cid`'s death by `ev`.
local function death_of(cid, ev)
  local fight = storage.combat_loop and storage.combat_loop[cid]
  local cause = ev.cause and ev.cause.valid and ev.cause
  return {
    tick = game.tick,
    x = ev.entity.position.x,
    y = ev.entity.position.y,
    cause = cause and cause.name or "unknown",
    force = ev.force and ev.force.name or "unknown",
    damage_type = ev.damage_type and ev.damage_type.name or "unknown",
    state = fight and fight.state or "idle",
    move = fight and fight.move or "none", -- (her last fight move: kite, close, circle, round)
    step = step_of(cid),
  }
end

-- the enemy structures of a nest (a worm is the enemy's turret)
local NEST_PARTS = { ["unit-spawner"] = true, turret = true }

-- A nest structure's death told with its killer -- "#cid" for a companion, else the killing
-- entity's name and force (a backline's or the base's turret, ...) -- the measure of who destroys
-- the nests (P28: the near ones cleared early). True when `ev` was one.
local function nest_part_died(ev)
  local entity = ev.entity
  if not (entity and entity.valid and NEST_PARTS[entity.type] and entity.force.name == "enemy") then
    return false
  end
  local cause = ev.cause and ev.cause.valid and ev.cause
  local cid = cause and cause.type == "character" and companion_of(cause)
  local by = cid and ("#" .. cid) or (cause and cause.name) or "unknown"
  local p = entity.position
  log(
    string.format(
      "[ai-companion] [combat] nest part died tick=%d %s at (%.1f,%.1f) by=%s force=%s",
      game.tick,
      entity.name,
      p.x,
      p.y,
      by,
      ev.force and ev.force.name or "unknown"
    )
  )
  return true
end

-- Her death booked and logged: who killed her, where, the arms of her last look (none read out of a fight),
-- her fight's state, her last fight move and her task pool's step (not a move: "none" is no task step under
-- way); a nest structure's death told (nest_part_died).
function M.on_died(ev)
  if nest_part_died(ev) then
    return
  end
  local entity = ev.entity
  local cid = entity and entity.valid and entity.type == "character" and companion_of(entity)
  if not cid then
    return
  end
  local death = death_of(cid, ev)
  storage.dead_companions = storage.dead_companions or {}
  storage.dead_companions[cid] = death
  local fight = storage.combat_loop and storage.combat_loop[cid]
  local held = fight and arms_of(fight.kit) or " gun=unread"
  local by = "killed by " .. death.cause .. " (" .. death.force .. ")" .. held
  M.change(cid, entity, "death", by, death.state .. ", move " .. death.move .. ", task step " .. death.step)
end

-- The fights and the deaths for Python (string keys: a JSON object); every bounded wait of hers
-- (bounded_hold.all) and every camp's refusal (camp_hold.refusals) reported with the fights: holds
-- in Python's registry.
function M.watch()
  local fights, deaths = bounded_hold.all(), {}
  for key, row in pairs(camp_hold.refusals()) do
    fights[key] = row
  end
  for cid, rec in pairs(storage.combat_loop or {}) do
    fights[tostring(cid)] = { state = rec.state, why = rec.why, doing = rec.doing,
      ["until"] = rec.deadline }
  end
  for cid, death in pairs(storage.dead_companions or {}) do
    deaths[tostring(cid)] = death
  end
  return { fights = fights, deaths = deaths }
end

return M
