-- The team: Python names no helper (Zdendys: "Python need not know how many helpers solve its
-- tasks" -- the mod distributes, so that the helpers do not get in each other's way). A command
-- taking a companion id accepts the word "team" where the work is submitted
-- (/fac_task_submit team ...): the mod picks the helper at submit time, the task stays with
-- that helper (its reservations, its inventory). The pick, by the task's ANCHOR (the first
-- place it works at):
--   1. a helper that already works within AREA_R tiles of the anchor (standing there, or an
--      open task anchored there) takes it -- two bodies, two walk queues and two sets of
--      reserved tiles in one spot are what makes them pluck at each other;
--   2. else the helper with the fewest open tasks (an active step counts), the nearest to the
--      anchor on a tie, the lowest id after that.
-- A recalled helper (commands/home_recall.lua: out of the base, on her way home) is picked after every
-- helper who can begin now, a scout for a task with a place out of the base after her too (put_off): the
-- call of the one ends, the holds of the other's charting come back. An idle partner takes a recalled
-- helper's tasks not started whatever her load (hand_over) -- her work does not wait for her walk home.
-- Home with the call standing, she is put off only for a task with a place that is no home of hers
-- (combat_defend.may_work_at, asked of every part it works at: begun, it would stay hers and wait there
-- for the call's end), and passes such a one of hers on (task_book.passed_over).
-- The helpers are INTERCHANGEABLE (Zdendys): any of them can do any task, so nothing is bound to
-- a named one -- a helper that is gone (dead, unavailable) is simply not picked, a task of it
-- that failed is submitted again and lands on another. Only two things tie a task to a helper:
-- its own inventory (its reservations) and its SURFACE: later each helper works on another
-- planet, so a task naming a surface ("surface": "nauvis" in the submit wrapper) goes only to a
-- helper standing on that surface (none: an error, never a helper on another planet).
-- With one companion it is that one: nothing changes for a single helper.
local u = require("commands.init")
local defend = require("commands.combat_defend")
local recall = require("commands.home_recall")
local task_book = require("commands.task_book")
local scout_builds = require("commands.scout_builds")

local M = {}

M.WORD = "team"
M.AREA_R = 14 -- tiles: the same area (their reach, a build's footprint and routes)
M.PART = 32 -- tiles: a chunk, one place of a task's places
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

-- Open (active) tasks of each companion: {[cid] = n}, and the anchors of those tasks.
local function open_tasks()
  local n, anchors = {}, {}
  for _, t in task_book.open_of() do
    if t.cid then
      n[t.cid] = (n[t.cid] or 0) + 1
      if t.anchor then
        anchors[t.cid] = anchors[t.cid] or {}
        anchors[t.cid][#anchors[t.cid] + 1] = t.anchor
      end
    end
  end
  return n, anchors
end

-- Whether companion `cid` works within AREA_R of `anchor` (stands there or has a task there).
local function works_near(cid, c, anchor, anchors)
  if u.distance(c.entity.position, anchor) <= M.AREA_R then
    return true
  end
  for _, a in ipairs(anchors[cid] or {}) do
    if u.distance(a, anchor) <= M.AREA_R then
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

-- The open tasks of companion `cid` (`open`: open_tasks()), her active step counted.
local function load_of(cid, open)
  return (open[cid] or 0) + ((storage.active_step and storage.active_step[cid]) and 1 or 0)
end

-- Whether every one of `places` may be worked at by companion `cid` (record `c`) now -- by a scout only
-- at home, no call standing too: her charting's bound calls her home at any time (scout_spiral.lua), and
-- a build begun farther out would send her to and fro with each change of it.
local function may_work_at_all(cid, c, places)
  local fits = c.role == "scout" and defend.is_home or defend.may_work_at
  for _, place in ipairs(places) do
    if not fits(cid, c.entity, place) then
      return false
    end
  end
  return true
end

-- How far behind the other helpers `cid` is for a task at `places`: 0 -- she can begin it now; 1 -- once
-- her call home ends (she is not there yet, or one of them is no home of hers); 2 -- a scout, one of them out
-- of the base: she would leave it half done at each hold of her charting.
local function put_off(cid, c, places)
  local fits = may_work_at_all(cid, c, places)
  if c.role == "scout" and not fits then
    return 2
  end
  return (recall.away(cid) or not fits) and 1 or 0
end

-- Scan the helpers for a task anchored at `anchor`: the nearest one already working in that
-- area, and the one with the fewest open tasks (then the nearest, then the lowest id); `places`:
-- all it works at.
-- @return number|nil, table|nil, number|nil, table|nil near_id, near_c, best_id, best
local function scan(anchor, surface, places)
  local open, anchors = open_tasks()
  local best, best_id, best_key = nil, nil, nil
  local near_id, near_c, near_d = nil, nil, math.huge
  for cid, c in pairs(storage.companions or {}) do
    if eligible(cid, c, surface) then
      local n = load_of(cid, open)
      local d = anchor and u.distance(c.entity.position, anchor) or 0
      -- 1. already working in that area (with something open): it keeps the area
      local off = put_off(cid, c, places)
      if off == 0 and anchor and n > 0 and works_near(cid, c, anchor, anchors) and d < near_d then
        near_id, near_c, near_d = cid, c, d
      end
      -- 2. the fewest open tasks, then the nearest, then the lowest id, each rank of put_off apart
      local key = off * 1e15 + n * 1e9 + d * 1e3 + cid
      if best_key == nil or key < best_key then
        best, best_id, best_key = c, cid, key
      end
    end
  end
  return near_id, near_c, best_id, best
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

-- The helper for a new task anchored at `anchor` (or nil) that works at `places` (nil: there alone): its
-- id and record, or nil when no companion stands.
function M.pick(anchor, surface, primary, places)
  local near_id, near_c, best_id, best = scan(anchor, surface, places or { anchor })
  if primary then
    -- a task whose result the controller uses with its own direct commands (items fetched or
    -- crafted for it): it stays with the PRIMARY body -- the lowest id that stands on the
    -- surface -- until the controller's direct sequences are tasks of their own
    -- (docs/second_helper_serine.md, S2b)
    return primary_body(surface)
  end
  if near_id then
    return near_id, near_c
  end
  return best_id, best
end

-- Whether task `t` (id `task_id`) of another helper may pass to idle companion `cid` on
-- `surface`: its helper has more to do (load 2 or more), is recalled or passes it over for a call, and
-- ledger.movable holds.
local function may_take(cid, surface, task_id, t, open, ledger)
  return t.cid ~= cid
    and (load_of(t.cid, open) >= 2 or recall.away(t.cid) or task_book.passed_over(t))
    and (not t.surface or t.surface == surface)
    and ledger.movable(task_id, t)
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
-- `cid` (record `c`, no ready task of her own) takes the nearest task not started of another
-- helper who has more to do (her load at least 2) or is recalled -- a team task on her surface with
-- nothing of it in that helper's hands (ledger.movable), however far; among equally near ones the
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

-- u.find_companion that also understands "team" (steps: the task's, or nil; surface: the planet's
-- name the task is for, or nil = any; primary: stay with the primary body).
function M.find(identifier, steps, surface, primary)
  if identifier == M.WORD then
    return M.pick(M.anchor_of(steps), surface, primary, steps and M.places_of(steps))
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
          open_tasks = open[cid] or 0,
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
