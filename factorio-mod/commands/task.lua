-- AI Companion -- RCON entry points for the generic task pool (2026-07-07)
local u = require("commands.init")
local task_book = require("commands.task_book")
local task_pool = require("commands.task_pool")
local priority = require("commands.priority")
local build_plan = require("commands.build_plan")
local upkeep = require("commands.upkeep")
local feed_regs = require("commands.upkeep_feed_regs")
local hold = require("commands.controller_hold")
local reservations = require("commands.reservations")
local room = require("commands.upkeep_room")
local upkeep_status = require("commands.upkeep_status")
local team = require("commands.team")
local enemies = require("commands.enemies")
local faults = require("commands.faults")
local pick = require("commands.task_pool_pick")
local task_resumes = require("commands.task_resumes")
local dead_restart = require("commands.dead_restart")

-- Usage: /fac_upkeep <id> [on|off|arms] -- the mod's own upkeep for the companion
-- (commands/upkeep.lua: fuel, feed, stock): switched on / off / off but for her arms (the
-- scout: upkeep.set_arms_only), or (no argument) its
-- state (commands/upkeep_status.lua: enabled, the fuel tasks, short, fetch, feed,
-- stock).
commands.add_command("fac_upkeep", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s*(%S*)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    if args[2] == "on" then
      upkeep.set_enabled(id, true)
    elseif args[2] == "off" then
      upkeep.set_enabled(id, false)
    elseif args[2] == "arms" then
      upkeep.set_arms_only(id)
    elseif args[2] ~= "" then
      u.error_response("Usage: fac_upkeep <id> [on|off|arms]")
      return
    end
    local out = upkeep_status.status(id)
    out.id = id
    u.json_response(out, id)
  end)
end)

-- Usage: /fac_upkeep_feed <id> <x> <y> <recipe> -- what a fresh furnace at (x, y) smelts, for the
-- feed upkeep (commands/upkeep_feed_regs.lua) until the furnace knows it itself (its previous
-- recipe, once it ran).
local FEED_USAGE = "Usage: fac_upkeep_feed <id> <x> <y> <recipe>"
commands.add_command("fac_upkeep_feed", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s+(%S+)$", cmd.parameter)
    -- (arguments that do not parse: the usage -- review: find_companion(nil) failed)
    if not args[1] then
      u.error_response(FEED_USAGE)
      return
    end
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local x, y = tonumber(args[2]), tonumber(args[3])
    if not x or not y then
      u.error_response(FEED_USAGE)
      return
    end
    local out = feed_regs.register(c, x, y, args[4])
    out.id = id
    u.json_response(out, id)
  end)
end)

-- Usage: /fac_upkeep_hold <id> <item> <count> <ticks> [<owner> [<rank>]] -- the controller's job
-- `owner` (default controller_hold.DEFAULT_OWNER) holds `count` of `item` in her inventory
-- for a build of its own, for `ticks` ticks (the hold's deadline): the surplus and room
-- put-away (commands/controller_hold.lua, upkeep_surplus.lua) leave it alone meanwhile; a
-- count of 0 drops that owner's hold (other owners' holds of the item stay). `rank`: its build's
-- rank in the queue (a task ranked above it may craft from the stock: controller_hold.held_stock).
local HOLD_USAGE = "Usage: fac_upkeep_hold <id> <item> <count> <ticks> [<owner> [<rank>]]"
commands.add_command("fac_upkeep_hold", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s+(%d+)%s+(%d+)%s*(%S*)%s*([%d%.]*)$", cmd.parameter)
    if not args[1] then
      u.error_response(HOLD_USAGE)
      return
    end
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local count, ticks = tonumber(args[3]), tonumber(args[4])
    if not prototypes.item[args[2]] then
      u.error_response("fac_upkeep_hold: no item " .. args[2])
      return
    end
    if count > 0 and ticks <= 0 then
      u.error_response("fac_upkeep_hold: a hold needs a deadline (ticks > 0)")
      return
    end
    local owner = args[5] ~= "" and args[5] or hold.DEFAULT_OWNER
    local out = hold.hold(id, args[2], count, ticks, owner, tonumber(args[6]))
    out.id = id
    u.json_response(out, id)
  end)
end)

-- Usage: /fac_make_room <id> <slots> <ticks> [<x> <y>] -- the controller asks for `slots`
-- empty slots in her inventory within `ticks` ticks (commands/upkeep_room.lua: her
-- surplus scan puts away what she holds most of until then); with a chest at (x, y)
-- (one to be lifted) its used slots are added to the request; none is filed while her
-- empty slots reach it already. Reply {slots, until (absent: no request), empty (her empty
-- slots now), chest_slots, chest_found (with x, y: whether a chest stands there -- none:
-- nothing filed)} or {error}; an x without a y is refused (logged).
local ROOM_USAGE = "Usage: fac_make_room <id> <slots> <ticks> [<x> <y>]"
commands.add_command("fac_make_room", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%d+)%s+(%d+)%s*(%-?[%d%.]*)%s*(%-?[%d%.]*)$", cmd.parameter)
    if not args[1] then
      u.error_response(ROOM_USAGE)
      return
    end
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local slots, ticks = tonumber(args[2]), tonumber(args[3])
    if ticks <= 0 then
      u.error_response("fac_make_room: a request needs a deadline (ticks > 0)")
      return
    end
    local x, y = tonumber(args[4]), tonumber(args[5])
    if (args[4] ~= "") ~= (args[5] ~= "") or (args[4] ~= "" and not (x and y)) then
      u.log_error("fac_make_room: a chest position needs both x and y: " .. tostring(cmd.parameter), "task")
      u.error_response(ROOM_USAGE)
      return
    end
    local chest_slots, chest_found = 0, nil
    if x then
      chest_slots, chest_found = room.chest_slots(c.entity.surface, x, y)
    end
    -- (no request while she has the room already, nor for a chest that is gone)
    local want, empty = slots + chest_slots, c.entity.get_main_inventory().count_empty_stacks()
    local out = { slots = want }
    if empty < want and chest_found ~= false then
      out = room.request(id, want, ticks, "the controller")
    end
    out.empty, out.chest_slots, out.chest_found, out.id = empty, chest_slots, chest_found, id
    u.json_response(out, id)
  end)
end)

-- The options a submit carries beside its steps.
-- @param steps any the parsed JSON
-- @return any, string|nil, boolean the requested priority, the surface, primary
local function submit_options(steps)
  local requested = nil
  if type(steps) == "table" then
    requested = steps.priority
  end
  local surface = type(steps) == "table" and type(steps.surface) == "string" and steps.surface or nil
  local primary = type(steps) == "table" and steps.primary == true
  return requested, surface, primary
end

-- The task's steps, kind and name from the submitted value: {"kind": ..., "plan": {...}}
-- expanded by build_plan, {"kind": ..., "steps": [...]} unwrapped, a plain array as is.
-- @param steps table the parsed JSON
-- @param c table the companion record (her force and surface expand the plan)
-- @param id number the companion id (for the error reply)
-- @return table|nil, string|nil, string|nil steps (nil: refused, replied), kind, name
local function unwrap_steps(steps, c, id)
  if type(steps) == "table" and type(steps.plan) == "table" then
    local kind, name = steps.kind, steps.plan.name
    local expanded, err = build_plan.expand(steps.plan, c.entity.force, c.entity.surface)
    if not expanded then
      u.error_response(err .. " (companion #" .. id .. ")", "task_submit")
      return nil
    end
    return expanded, kind, name
  elseif type(steps) == "table" and type(steps.steps) == "table" then
    return steps.steps, steps.kind, nil
  end
  return steps, nil, nil
end

-- The build priority a submit asks for (none asked: nil).
-- @param kind string|nil the task's kind
-- @param requested any the submitted "priority"
-- @param id number the companion id (for the error reply)
-- @return boolean, number|nil ok (false: refused, replied), the priority
local function requested_priority(kind, requested, id)
  if requested == nil then
    return true, nil
  end
  local build_p, err = priority.build_request(kind, requested)
  if not build_p then
    u.error_response(err .. " (companion #" .. id .. ")", "task_submit")
    return false, nil
  end
  return true, build_p
end

-- The strings of a parsed JSON list, whatever else it holds left out.
local function strings_of(list)
  local out = {}
  for _, value in ipairs(list) do
    if type(value) == "string" then
      out[#out + 1] = value
    end
  end
  return out
end

-- The fetched stocks a submit takes over (its "stock_owners": the owner names of the holds
-- factorio-ai hands over to this task), nil for none: its own steps may use them
-- (free_stock.lua).
-- @param raw any the parsed JSON
-- @return table|nil the owner names
local function stock_owners_of(raw)
  if not (type(raw) == "table" and type(raw.stock_owners) == "table") then
    return nil
  end
  return strings_of(raw.stock_owners)
end

-- The tick the build a submit goes on with ages from (its "since": now, less the time its earlier
-- stages were in the mod, factorio-ai BuildRequest.aged_ticks), nil for none, a tick to come or no
-- number: the task ages from its own submit then.
-- @param raw any the parsed JSON
-- @return number|nil
local function given_tick_of(raw)
  local since = type(raw) == "table" and tonumber(raw.since)
  return since and since >= 0 and since <= game.tick and since or nil
end

-- The counts of a parsed JSON table {item: count}: known items, counts above 0 alone.
local function counts_of(raw)
  local out = {}
  for item, count in pairs(raw) do
    if type(count) == "number" and count > 0 and prototypes.item[item] then
      out[item] = count
    end
  end
  return out
end

-- What a submit tells of its build that decides its right to her stock (task_pool_ledger.submit_task,
-- `claim`): the fetched stocks it takes over; the tick it ages from; the items it makes ("makes": the
-- plates of a plate line, factorio-ai BuildRequest.plates): no claim of a higher-ranked task on such an
-- item holds it (task_pool_claims -- it raises the supply the claim waits for) --, and those of them nobody
-- makes now ("restarts": dead_restart); and the parts of the build that follows it ("later":
-- factorio-ai BuildRequest.follow_parts), claimed at its rank beside its own needs (task_pool_claims); and
-- whether an earlier stage of the build stands, no use without this one ("goes_on": half_built); and the
-- parts of what she goes on with, brought along from the stores she stands at ("along": stock_along).
-- With it the rank, by which the team's pick counts the parts a helper holds for it (parts_held.lua).
-- @param raw table the parsed JSON
-- @param rank number|nil the task's priority (nil: an unknown kind, refused at the submit)
-- @return table
local function claim_of(raw, rank)
  return {
    priority = rank,
    stock_owners = stock_owners_of(raw),
    given_tick = given_tick_of(raw),
    makes = type(raw.makes) == "table" and strings_of(raw.makes) or nil,
    later = type(raw.later) == "table" and counts_of(raw.later) or nil,
    along = type(raw.along) == "table" and counts_of(raw.along) or nil,
    goes_on = raw.goes_on == true or nil,
    restarts = type(raw.restarts) == "table" and strings_of(raw.restarts) or nil,
  }
end

-- A task of the team's is marked so (scout_builds.works); one no body is named for (no primary, no stock
-- of one helper's) is shared too: an idle helper on its `surface` may take it while it has not started
-- (team.hand_over).
-- @param result table the submit_task reply (of a task the team's pick placed)
-- @param shared boolean whether any helper may run it
-- @param surface string|nil the planet it is for
local function keep_team_task(result, shared, surface)
  local t = result.task_id and storage.tasks[result.task_id]
  if not t then
    return
  end
  t.team = true
  if shared then
    t.shared, t.surface = true, surface
  end
end

-- Name and anchor kept on the task the submit made.
-- @param result table the submit_task reply (mutated: name)
-- @param name string|nil the plan's name
-- @param anchor table|nil the anchor the team pick used
local function keep_name_anchor(result, name, anchor)
  if result.task_id and type(name) == "string" then
    storage.tasks[result.task_id].name = name
    result.name = name
  end
  if result.task_id and anchor and storage.tasks[result.task_id] then
    storage.tasks[result.task_id].anchor = anchor
  end
end

-- Usage: /fac_task_submit <id | team> <json_step_list | {"kind": KIND, "steps": json_step_list}
--                              | {"kind": KIND, "plan": build_plan}>
-- build_plan: a whole build, split into steps by the mod (commands/build_plan.lua).
-- KIND: build (the default), relocate, dismantle -- the task's base priority
-- (commands/priority.lua). An optional "priority": p beside "kind" (kind build only; a
-- finite number, clamped to [2, 2.9], commands/priority.lua build_request) raises a
-- build above the plain build; anything else is refused. Echoed by fac_task_status. An optional
-- "makes": [item, ...] names what the build makes and "restarts": [item, ...] what of it nobody makes
-- now, "later": {item: count} the parts of the build that follows it (claim_of), "along":
-- {item: count} what she brings along from the stores for the build she goes on with (claim_of); an optional
-- "resumes": task_id the
-- try it resumes, ended whatever its end -- cancelled, failed (task_resumes: only what is missing of
-- the plan is gathered and built); an optional
-- "since": tick the build it goes on with ages from (given_tick_of); an optional "goes_on": true -- the next
-- stage of a build that stands in part (claim_of).
-- json_step_list is a JSON array of step objects, e.g.
--   [{"type":"set_position","x":10.5,"y":20.5},
--    {"type":"verify_tile","resource":"iron-ore"},
--    {"type":"place","which":"primary","entity":"burner-mining-drill","x":10.5,"y":20.5,"dir":0},
--    {"type":"fuel","which":"primary","item":"coal","count":10}]
commands.add_command("fac_task_submit", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(.+)$", cmd.parameter)
    -- ("team": the mod picks the helper -- commands/team.lua; Python names none. The pick needs
    -- the task's anchor, so it is made again below once the steps are expanded.)
    local id, c = team.find(args[1])
    if not id then
      u.not_found()
      return
    end
    enemies.note_decision()
    local steps = u.json_param(args[2], "task_submit")
    if not steps then
      return
    end
    -- {"kind": "relocate", "steps": [...]} gives the task its kind (its base priority,
    -- commands/priority.lua); a plain step array is a build. {"kind": ..., "plan":
    -- {...}}: a whole build plan, split into the task's steps by the mod itself
    -- (commands/build_plan.lua); the plan's name names the task.
    local anchor = nil
    local requested, surface, primary = submit_options(steps)
    local raw = steps
    local kind, name
    steps, kind, name = unwrap_steps(steps, c, id)
    if not steps then
      return
    end
    local whole
    steps, whole = task_resumes.missing(steps, raw, c)
    if kind == priority.UPKEEP_KIND then
      u.error_response('kind "upkeep" is the mod\'s own (commands/upkeep.lua)', "task_submit")
      return
    end
    local p_ok, build_p = requested_priority(kind, requested, id)
    if not p_ok then
      return
    end
    local claim = claim_of(raw, build_p or priority.base(kind))
    if args[1] == team.WORD then
      -- the helper by where the task works (the same area -> the same helper: they must not
      -- get in each other's way); the anchor kept on the task for the next pick
      anchor = team.anchor_of(steps)
      id = team.find(args[1], steps, surface, primary, claim)
      if not id then
        u.error_response("no helper" .. (surface and (" on " .. surface) or ""), "task_submit")
        return
      end
    end
    local result = task_pool.submit_task(id, steps, kind, build_p, claim)
    keep_name_anchor(result, name, anchor)
    task_resumes.keep(result, raw, whole)
    if args[1] == team.WORD then
      keep_team_task(result, not primary and not raw.stock_owners, surface)
    end
    result.id = id
    u.json_response(result)
  end)
end)

-- Usage: /fac_task_status <task_id>
commands.add_command("fac_task_status", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%d+)$", cmd.parameter)
    local task_id = tonumber(args[1])
    if not task_id then
      u.error_response("Usage: fac_task_status <task_id>")
      return
    end
    u.json_response(task_pool.get_task_status(task_id))
  end)
end)

-- Every active task a submitter outside the mod left in the pool withdrawn, oldest first
-- (task_pool.cancel_task each); the mod's own upkeep tasks stay. For a controller that starts
-- on a loaded save: it goes on with none of the builds the save carries. Each one's end stays to be
-- read by a record of the run context that names it; the long ended ones go (task_book.forget_old).
-- @return number how many were withdrawn
local function cancel_submitted()
  local ids = {}
  for task_id, t in task_book.open_of() do
    if t.kind ~= priority.UPKEEP_KIND then
      ids[#ids + 1] = task_id
    end
  end
  table.sort(ids)
  local cancelled = 0
  for _, task_id in ipairs(ids) do
    if task_pool.cancel_task(task_id, "cancelled: a run starts on the loaded game").cancelled then
      cancelled = cancelled + 1
    end
  end
  task_book.forget_old()
  return cancelled
end

-- What a task withdrawn by /fac_task_cancel ends with: its submitter's own reason. One that names none
-- still withdraws it -- left in the pool it would run on -- and is told as an error of its caller.
local function submitters_reason(task_id, reason)
  if reason ~= "" then
    return "cancelled by its submitter: " .. reason
  end
  u.log_error("fac_task_cancel: task " .. task_id .. " cancelled without a reason", "command")
  return "cancelled by its submitter, which named no reason"
end

-- Usage: /fac_task_cancel <task_id> <reason> -- withdraw a task (task_pool.cancel_task); the reason, in
--          words, is its end's in the status, the event and the journal.
--        /fac_task_cancel all -- a run starts: every submitted task withdrawn (cancel_submitted), the
--          errors and faults counted from zero (commands/faults.lua).
commands.add_command("fac_task_cancel", nil, function(cmd)
  u.safe_command(function()
    if cmd.parameter == "all" then
      enemies.note_run_start() -- (a run on a loaded save starts here)
      faults.start_run()
      u.json_response({ all = true, cancelled = cancel_submitted() })
      return
    end
    local args = u.parse_args("^(%d+)%s*(.*)$", cmd.parameter)
    local task_id = tonumber(args[1])
    if not task_id then
      u.error_response("Usage: fac_task_cancel <task_id> <reason>|all")
      return
    end
    u.json_response(task_pool.cancel_task(task_id, submitters_reason(task_id, args[2])))
  end)
end)

-- Usage: /fac_task_turn <task_id> [over] -- the task waited for its turn past its submitter's
-- bound, or is a turret group's in an attack: her upkeep chores below it in the one order
-- (priority.chore_below; `over`: it goes over every chore but a burner about to go dry -- P23's power
-- and lab) and the builds of a lower rank, or of its own she has not begun (task_pool_pick.goes_after), go
-- only when nothing else is ready, until its step starts, and her running chore below it is ended -- a
-- hand-mining one, or any with `over` (what she carries she keeps; task_pool_pick.chore_to_end; factorio-ai
-- build_queue_cancel). {turn_due = true, ended = the ended chore's id or nil, why = why the chore
-- that holds her now ends its one trip first, or nil}, or {turn_due = false, why}, nothing marked:
-- that chore does not go below it, or it is not active.
commands.add_command("fac_task_turn", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%d+)%s*(%a*)$", cmd.parameter)
    local task_id = tonumber(args[1])
    if not task_id or not ({ [""] = true, over = true })[args[2]] then
      u.error_response("Usage: fac_task_turn <task_id> [over]")
      return
    end
    local due, why = pick.mark_turn_due(task_id, args[2] == "over")
    local ended = due and pick.chore_to_end(task_id) or nil
    if ended then
      task_pool.cancel_task(ended, "cancelled: task " .. task_id .. " waited past its bound for its turn")
      log("[ai-companion] [WHY] task turn: upkeep chore " .. ended .. " ended for task " .. task_id)
    end
    u.json_response({ turn_due = due, ended = ended, why = why })
  end)
end)

-- Usage: /fac_task_rank <task_id> <priority> [goes_on] -- an active task's base priority set to its
-- submitter's new rank (a turret group whose rank rose in a wave): what it gathered, placed and
-- reserved stays -- a cancel and a new submit would start it from nothing. Its claims are ranked
-- anew at the next refresh (the reservation epoch). The rank is validated and clamped as a submit's
-- (priority.build_request: a build's alone). "goes_on": the submit's (half_built) as it is by
-- now -- the last part of a build that stands --, left out: no longer.
-- {ranked = true, priority}, {ranked = false} for a task that is not active, or an error.
commands.add_command("fac_task_rank", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%d+)%s+([%d%.]+)%s*([%a_]*)$", cmd.parameter)
    local task_id, rank, last = tonumber(args[1]), tonumber(args[2]), args[3] or ""
    if not task_id or not rank or not (last == "" or last == "goes_on") then
      u.error_response("Usage: fac_task_rank <task_id> <priority> [goes_on]")
      return
    end
    local t = storage.tasks[task_id]
    if not (t and t.status == "active") then
      u.json_response({ ranked = false })
      return
    end
    local build_p, err = priority.build_request(t.kind, rank)
    if not build_p then
      u.error_response(err .. " (task " .. task_id .. ")", "task_rank")
      return
    end
    t.priority = build_p
    t.goes_on = last == "goes_on" or nil
    reservations.look_again()
    u.json_response({ ranked = true, priority = build_p })
  end)
end)

-- Usage: /fac_task_restarts <task_id> <json_item_list> -- the items an active task restarts now, as its
-- submitter reads them (the submit's "restarts" kept up to date: a plate made again, or dead again,
-- while the task goes on). {told = true} or {told = false} for a task that is not active.
commands.add_command("fac_task_restarts", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%d+)%s+(%[.*%])$", cmd.parameter)
    local task_id = tonumber(args[1])
    if not task_id then
      u.error_response("Usage: fac_task_restarts <task_id> <json_item_list>")
      return
    end
    local items = u.json_param(args[2], "fac_task_restarts")
    if not items then
      return
    end
    local t = storage.tasks[task_id]
    local active = t ~= nil and t.status == "active"
    if active then
      dead_restart.keep(t, strings_of(items))
    end
    u.json_response({ told = active })
  end)
end)

-- Usage: /fac_task_pool_diag <cid>
-- Read-only diagnostic (2026-07-09): dumps active_step/task/walking_queue/busy_elsewhere
-- state for a companion, to root-cause a stuck task-pool job without guessing.
commands.add_command("fac_task_pool_diag", nil, function(cmd)
  u.safe_command(function()
    local id = u.find_companion(cmd.parameter)
    if not id then
      u.not_found()
      return
    end
    u.json_response(task_pool.get_diag(id))
  end)
end)
