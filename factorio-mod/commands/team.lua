-- The team: Python names no helper (Zdendys: "Python need not know how many helpers solve its
-- tasks" -- the mod distributes, so that the helpers do not get in each other's way). A command
-- taking a companion id accepts the word "team" where the work is submitted
-- (/fac_task_submit team ...): the mod picks the helper at submit time, the task stays with
-- that helper (its reservations, its inventory). The pick, each point deciding only between those the one
-- before it left alike:
--   0. she reaches what a useful part of the hand packs is made of (parts_held.reaches: her bag and the
--      places she may take from): plates in one bag are out of the others' reach;
--   1. the fewest builds that go before the new one in her line -- those of its rank or a higher one: rank
--      decides what she builds next (P25). Where the task's parts lie counts here (parts_held.lua): a helper
--      without them has the whole gather to do as well, counted as open work of hers (GATHER_LOAD), and so
--      do the crafts still in her queue, which its parts would wait behind (CRAFT_LOAD_TICKS);
--   2. the fewest builds of its very rank: what is asked for together (the plant, the first lab, the
--      packs) is shared out, not given to one pair of hands;
--   3. the fewest builds at all;
--   4. she works within AREA_R tiles of the task's ANCHOR (the first place it works at; she stands there, or
--      has a build anchored there): two bodies in one spot pluck at each other;
--   5. the fewest chores (her upkeep makes way for a build: it is no load), the nearest, the lowest id.
-- A recalled helper (commands/home_recall.lua: out of the base, on her way home) is picked after every
-- helper who can begin now, a scout who builds at home alone (scout_builds.anywhere) for a task with a
-- place out of the base after her too (put_off): the
-- call of the one ends, the holds of the other's charting come back. An idle partner takes a recalled
-- helper's tasks not started whatever her load (may_take), and so those of one in a fight -- the work does
-- not wait for her walk home or the fight's end.
-- Home with the call standing, she is put off only for a task with a place that is no home of hers
-- (combat_defend.may_work_at, asked of every part it works at: begun, it would stay hers and wait there
-- for the call's end), and passes such a one of hers on (task_book.passed_over).
-- The helpers are INTERCHANGEABLE (Zdendys): any of them can do any task, so nothing is bound to
-- a named one -- a helper that is gone (dead, unavailable) is simply not picked, a task of it
-- that failed is submitted again and lands on another. Only two things tie a task to a helper:
-- its own inventory (its reservations) and its SURFACE: later each helper works on another
-- planet, so a task naming a surface ("surface": "nauvis" in the submit wrapper) goes only to a
-- helper standing on that surface (none: an error, never a helper on another planet).
-- A helper about to take a lower build takes a partner's waiting build that goes before it instead
-- (take_higher), and so does one about to take a chore that can wait: the rank decides for both, whoever's
-- list a build stands in. One a partner gathered for already passes once it waited out its turn
-- (task_pool_ledger.movable); a task passes once in its life, so none goes to and fro.
-- With one companion it is that one: nothing changes for a single helper.
local u = require("commands.init")
local activity = require("commands.activity")
local defend = require("commands.combat_defend")
local recall = require("commands.home_recall")
local task_book = require("commands.task_book")
local scout_builds = require("commands.scout_builds")
local parts_held = require("commands.parts_held")
local crafting_queue = require("commands.crafting_queue")
local priority = require("commands.priority")
local half_built = require("commands.half_built")

local M = {}

M.WORD = "team"
M.AREA_R = 14 -- tiles: the same area (their reach, a build's footprint and routes)
M.PART = 32 -- tiles: a chunk, one place of a task's places
M.GATHER_LOAD = 1.5 -- builds a gather still to do counts as: one more, and the holder on a tie
M.CRAFT_LOAD_TICKS = 3600 -- crafts in her queue that count as one more build, by halves
M.HAND_OVER_EVERY = 60 -- ticks between two looks of an idle helper at the others' tasks

-- The first place a step list works at ({x, y}), or nil: the first step with a position, the
-- first piece of an expanded plan.
function M.anchor_of(steps)
  if type(steps) ~= "table" then
    return nil
  end
  for _, s in ipairs(steps) do
    if type(s) == "table" and type(s.x) == "number" and type(s.y) == "number" then
      return { x = s.x, y = s.y }
    end
    if
      type(s) == "table"
      and type(s.pieces) == "table"
      and s.pieces[1]
      and type(s.pieces[1].x) == "number"
    then
      return { x = s.pieces[1].x, y = s.pieces[1].y }
    end
  end
  return nil
end

-- The places a step list works at, one a chunk (PART), each the first of it met: [{x, y}].
function M.places_of(steps)
  local places, met = {}, {}
  local function add(at)
    if type(at) ~= "table" or type(at.x) ~= "number" or type(at.y) ~= "number" then
      return
    end
    local part = math.floor(at.x / M.PART) .. "," .. math.floor(at.y / M.PART)
    if not met[part] then
      met[part] = true
      places[#places + 1] = { x = at.x, y = at.y }
    end
  end
  for _, step in ipairs(steps) do
    add(step)
    for _, piece in ipairs(type(step) == "table" and type(step.pieces) == "table" and step.pieces or {}) do
      add(piece)
    end
  end
  return places
end

-- The open tasks of each companion: {[cid] = {all = their count, builds = [task]}}, the builds what is no
-- chore of her upkeep.
local function open_tasks()
  local open = {}
  for _, t in task_book.open_of() do
    if t.cid then
      local hers = open[t.cid] or { all = 0, builds = {} }
      open[t.cid] = hers
      hers.all = hers.all + 1
      hers.builds[#hers.builds + 1] = t.kind ~= priority.UPKEEP_KIND and t or nil
    end
  end
  return open
end

-- The open tasks of companion `cid` among `open` (open_tasks).
local function tasks_of(cid, open)
  return open[cid] or { all = 0, builds = {} }
end

-- Whether companion `c` works within AREA_R of `anchor`: she stands there or has one of `builds` there.
local function works_near(c, anchor, builds)
  if u.distance(c.entity.position, anchor) <= M.AREA_R then
    return true
  end
  for _, t in ipairs(builds) do
    if t.anchor and u.distance(t.anchor, anchor) <= M.AREA_R then
      return true
    end
  end
  return false
end

-- Whether companion `cid` (record `c`) may take a team task on `surface` (nil = any): her body stands
-- there and she builds (a scout only while her spiral is held: scout_builds.takes).
local function eligible(cid, c, surface)
  return c.entity
    and c.entity.valid
    and (not surface or c.entity.surface.name == surface)
    and scout_builds.takes(cid, c)
end

-- Whether every one of `places` may be worked at by companion `cid` (record `c`) now -- by a scout only
-- at home, no call standing too: her charting's bound calls her home at any time (scout_spiral.lua), and
-- a build begun farther out would send her to and fro with each change of it. The base's first
-- building-up knows no home yet: held for it she works like any builder (scout_builds.anywhere).
local function may_work_at_all(cid, c, places)
  local fits = scout_builds.anywhere(cid, c) and defend.may_work_at or defend.is_home
  for _, place in ipairs(places) do
    if not fits(cid, c.entity, place) then
      return false
    end
  end
  return true
end

-- How far behind the other helpers `cid` is for a task at `places`: 0 -- she can begin it now; 1 -- once
-- her call home ends (she is not there yet, or one of them is no home of hers); 2 -- a scout who builds at
-- home alone, one of them out of the base: she would leave it half done at each hold of her charting.
local function put_off(cid, c, places)
  local fits = may_work_at_all(cid, c, places)
  if not (fits or scout_builds.anywhere(cid, c)) then
    return 2
  end
  return (recall.away(cid) or not fits) and 1 or 0
end

-- How many of `builds` go before a new one of `rank` (nil: not known, all of them), and how many are of that
-- very rank.
local function before_rank(builds, rank)
  if not rank then
    return #builds, 0
  end
  rank = priority.turn_of(rank)
  local before, alike = 0, 0
  for _, t in ipairs(builds) do
    local hers = priority.turn_rank(t)
    if hers >= rank then
      before = before + 1
    end
    if hers == rank then
      alike = alike + 1
    end
  end
  return before, alike
end

-- How many builds the crafts in the queue of companion `c` count as for `task`, which needs parts or gets
-- its item itself (module header, 1.): whole halves, so that a few crafts decide nothing.
local function craft_load(c, task)
  if next(task.needs) == nil and not task.gathers then
    return 0
  end
  return math.floor(2 * crafting_queue.ticks_for_builds(c) / M.CRAFT_LOAD_TICKS) / 2
end

-- What companion `cid` (record `c`, her tasks `hers`) has to do before a new task, the least the best (the
-- pick's points, module header, after put_off): numbers compared one after the other.
local function claim_of(cid, c, hers, task)
  local before, alike = before_rank(hers.builds, task.rank)
  local holds = parts_held.holds_most(cid, c, task.needs, task.asks)
  local near = task.anchor and works_near(c, task.anchor, hers.builds)
  return {
    put_off(cid, c, task.places),
    parts_held.reaches(cid, c, task.steps, task.rank) and 0 or 1,
    before + (holds and 0 or M.GATHER_LOAD + craft_load(c, task)),
    alike,
    #hers.builds,
    near and 0 or 1,
    hers.all - #hers.builds,
    task.anchor and u.distance(c.entity.position, task.anchor) or 0,
    cid,
  }
end

-- Whether the claim `a` comes before the claim `b` (claim_of; nil: nobody's yet).
local function goes_first(a, b)
  if not b then
    return true
  end
  for i, value in ipairs(a) do
    if value ~= b[i] then
      return value < b[i]
    end
  end
  return false
end

-- The primary body: the lowest id that stands on `surface` (nil = any) and builds.
-- @return number|nil, table|nil its id and record
local function primary_body(surface)
  local low, low_c = nil, nil
  for cid, c in pairs(storage.companions or {}) do
    if eligible(cid, c, surface) and (low == nil or cid < low) then
      low, low_c = cid, c
    end
  end
  return low, low_c
end

-- The helper for a new task anchored at `anchor` (or nil) that works at `places` (nil: there alone) by
-- `steps` (nil: not known, its parts then ask for nobody) with the right `asks` to their stock and its rank
-- (parts_held.holds_most): her id and record, or nil when no companion stands.
function M.pick(anchor, surface, primary, places, steps, asks)
  if primary then
    -- a task whose result the controller uses with its own direct commands (items fetched or
    -- crafted for it): it stays with the PRIMARY body -- the lowest id that stands on the
    -- surface -- until the controller's direct sequences are tasks of their own
    -- (docs/second_helper.md, S2b)
    return primary_body(surface)
  end
  local task = {
    anchor = anchor,
    places = places or { anchor },
    needs = parts_held.needs_of(steps),
    gathers = parts_held.gathers(steps),
    steps = steps,
    asks = asks,
    rank = asks and asks.priority,
  }
  local open = open_tasks()
  local best, best_claim = nil, nil
  for cid, c in pairs(storage.companions or {}) do
    local claim = eligible(cid, c, surface) and claim_of(cid, c, tasks_of(cid, open), task)
    if claim and goes_first(claim, best_claim) then
      best, best_claim = cid, claim
    end
  end
  if best then
    return best, storage.companions[best]
  end
  return nil
end

-- Whether companion `cid` has more to do than one task: a step of hers runs beside it, or a second waits.
local function has_more(cid, open)
  local running = storage.active_step and storage.active_step[cid]
  return tasks_of(cid, open).all + (running and 1 or 0) >= 2
end

-- Whether task `t` (id `task_id`) of another helper may pass to idle companion `cid` on
-- `surface`: its helper has more to do (has_more), fights (no step of hers runs then, so her tasks do not
-- tell it), is recalled or passes it over for a call, ledger.movable holds, and she reaches what its packs
-- are made of (parts_held.reaches).
local function may_take(cid, surface, task_id, t, open, ledger)
  return t.cid ~= cid
    and (
      has_more(t.cid, open)
      or activity.fighting(t.cid)
      or recall.away(t.cid)
      or task_book.passed_over(t)
    )
    and (not t.surface or t.surface == surface)
    and ledger.movable(task_id, t)
    and parts_held.reaches(cid, storage.companions[cid], t.steps, t.priority)
end

-- The distance from companion `c` to where a task works first (its `anchor`); without one the
-- farthest of all: a task whose place is not known is taken last.
local function task_distance(c, anchor)
  return anchor and u.distance(c.entity.position, anchor) or math.huge
end

-- Whether candidate (`id`, distance `d`, `t`) beats the best so far: the nearer, then the higher
-- priority, then the older task.
local function better(id, d, t, best_id, best_d, best)
  if best == nil then
    return true
  end
  if d ~= best_d then
    return d < best_d
  end
  local p, bp = t.priority or 0, best.priority or 0
  return p > bp or (p == bp and id < best_id)
end

-- An idle helper gets the next build (P2, P25: a helper standing idle is a bug): companion
-- `cid` (record `c`, no ready task of her own) takes the nearest task of another helper who has more to do,
-- fights or is recalled (may_take) -- a team task on her surface that nothing holds with that helper
-- (ledger.movable), however far; among equally near ones the
-- highest priority, then the oldest. A scout who charts, or a helper recalled or stranded out there
-- (home_recall.away), takes none. Returns the task id moved, or nil.
function M.hand_over(cid, c, ledger)
  if game.tick % M.HAND_OVER_EVERY ~= 0 or not eligible(cid, c) or recall.away(cid) then
    return nil
  end
  local open = open_tasks()
  local surface = c.entity.surface.name
  local best_id, best, best_d = nil, nil, nil
  for task_id, t in task_book.open_of() do
    local anchor = t.anchor or M.anchor_of(t.steps)
    if may_take(cid, surface, task_id, t, open, ledger) and may_work_at_all(cid, c, M.places_of(t.steps)) then
      local d = task_distance(c, anchor)
      if better(task_id, d, t, best_id, best_d, best) then
        best_id, best, best_d = task_id, t, d
      end
    end
  end
  if best_id and ledger.move_task(best_id, cid) then
    best.anchor = best.anchor or M.anchor_of(best.steps)
    return best_id
  end
  return nil
end

-- Whether task `t` waits behind what its helper does: a fight or her way home keeps her from all work, or
-- she is on a step of a task ranked as high or higher, or of one half built that goes before it. Not between
-- two of her steps: she picks by rank then.
local function behind_its_helper(t)
  if activity.fighting(t.cid) or recall.away(t.cid) then
    return true
  end
  local active = storage.active_step and storage.active_step[t.cid]
  local running = active and storage.tasks[active.task_id]
  return running ~= nil
    and (priority.turn_rank(running) >= priority.turn_rank(t) or half_built.before(running, t))
end

-- The partners' waiting builds that go before the task `own` of companion `cid` (record `c`) and may pass to
-- her, the highest rank first, the older on a tie: [task id].
local function higher_builds(cid, c, own, ledger, goes_before)
  local open, surface, ids = open_tasks(), c.entity.surface.name, {}
  for task_id, t in task_book.open_of() do
    local waits = t.cid ~= cid and t.kind == priority.DEFAULT_KIND and behind_its_helper(t)
    if waits and goes_before(task_id, t, own, c) and may_take(cid, surface, task_id, t, open, ledger) then
      ids[#ids + 1] = task_id
    end
  end
  table.sort(ids, function(a, b)
    local rank_a, rank_b = priority.task_rank(storage.tasks[a]), priority.task_rank(storage.tasks[b])
    if rank_a ~= rank_b then
      return rank_a > rank_b
    end
    return a < b
  end)
  return ids
end

-- Why: each helper picks by rank from her own tasks, so a build of a high rank waited behind others in the
-- list of one while the other built lower ones (P25: rank decides; P2: both helpers used). What: companion
-- `cid` (record `c`), about to take her task `own`, takes the first of a partner's waiting builds that go
-- before it (higher_builds; `goes_before`: task_pool_pick.goes_before_own, which keeps a chore that cannot
-- wait -- a burner about to go dry, the plant's fuel -- before every build) whose every place she may work
-- at. A task moves once in its life (ledger.movable), so none is passed to and fro. Returns
-- the task id moved, or nil.
function M.take_higher(cid, c, own, ledger, goes_before)
  if not own or not eligible(cid, c) or recall.away(cid) then
    return nil
  end
  for _, task_id in ipairs(higher_builds(cid, c, own, ledger, goes_before)) do
    local t = storage.tasks[task_id]
    if may_work_at_all(cid, c, M.places_of(t.steps)) then
      log(string.format("[ai-companion] [TURN] #%d takes task %d (rank %g) of #%d before her own of rank %g",
        cid, task_id, t.priority, t.cid, own.priority))
      return ledger.move_task(task_id, cid) and task_id or nil
    end
  end
  return nil
end

-- u.find_companion that also understands "team" (steps: the task's, or nil; surface: the planet's
-- name the task is for, or nil = any; primary: stay with the primary body; asks: the task's right to
-- their stock, or nil).
function M.find(identifier, steps, surface, primary, asks)
  if identifier == M.WORD then
    return M.pick(M.anchor_of(steps), surface, primary, steps and M.places_of(steps), steps, asks)
  end
  return u.find_companion(identifier)
end

-- What a helper does now, for the dashboard: "<task kind> #id: step k/n <step type> (<state>)",
-- or "idle" with no step in flight.
local function doing(cid)
  local active = storage.active_step and storage.active_step[cid]
  local t = active and storage.tasks and storage.tasks[active.task_id]
  if not t then
    return "idle"
  end
  local s = t.steps and t.steps[t.cursor]
  return string.format(
    "%s #%s: step %d/%d %s (%s)",
    tostring(t.kind or "task"),
    tostring(active.task_id),
    t.cursor or 0,
    #(t.steps or {}),
    tostring(s and s.type or "?"),
    tostring(active.state or "?")
  )
end

local TOP_ITEMS = 12 -- the items a helper's dashboard card lists (most first)

-- A helper's main inventory, its TOP_ITEMS largest counts: [{name, count}].
local function top_items(c)
  local inv = c.entity.get_inventory(defines.inventory.character_main)
  if not inv then
    return {}
  end
  local by_name, rows = {}, {}
  for _, it in pairs(inv.get_contents()) do -- (one entry per name and quality)
    local row = by_name[it.name]
    if not row then
      row = { name = it.name, count = 0 }
      by_name[it.name] = row
      rows[#rows + 1] = row
    end
    row.count = row.count + it.count
  end
  table.sort(rows, function(a, b)
    return a.count > b.count
  end)
  local out = {}
  for i = 1, math.min(TOP_ITEMS, #rows) do
    out[i] = rows[i]
  end
  return out
end

-- /fac_team_status -- the helpers for the dashboard (one light read): {helpers = [{id, name,
-- color "#rrggbb", x, y, surface, open_tasks, doing, items}]} -- one entry per companion that
-- stands.
commands.add_command("fac_team_status", nil, function()
  u.safe_command(function()
    local open = open_tasks()
    local out = {}
    for cid, c in pairs(storage.companions or {}) do
      if c.entity and c.entity.valid then
        local col = c.color or u.get_companion_color(cid)
        out[#out + 1] = {
          id = cid,
          name = c.name or ("#" .. cid),
          color = string.format(
            "#%02x%02x%02x",
            math.floor((col.r or 1) * 255),
            math.floor((col.g or 1) * 255),
            math.floor((col.b or 1) * 255)
          ),
          x = c.entity.position.x,
          y = c.entity.position.y,
          surface = c.entity.surface.name,
          open_tasks = tasks_of(cid, open).all,
          doing = doing(cid),
          items = top_items(c),
        }
      end
    end
    table.sort(out, function(a, b)
      return a.id < b.id
    end)
    u.json_response({ helpers = out })
  end)
end)

return M
