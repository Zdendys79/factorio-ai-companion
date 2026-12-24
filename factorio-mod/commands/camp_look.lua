-- A camp that holds base work looked at again (factorio-ai docs/combat.md 3.7; P28: a camp seen gone is
-- no danger more, B2: a hold ends when its cause does).
--
-- Why: a camp stays booked until her look sees its ground empty, and every step and walk of hers keeps
-- out of its sight -- so where its units have left, nothing of hers would ever come near enough to see
-- it, and the work it holds would wait for units long gone.
-- What: tick(), every EVERY ticks: for each camp with a mark of held or refused base work
-- (roam_book.marked), not fought and with no unit of it seen for its pursuit time, the first who can go is
-- sent to look, a marked companion before any other (the one it refused may be gone for good): a walk of
-- the pool to a spot just outside the sight of what of its ground was not seen empty yet (roam_look), from
-- which she sees more of that -- seen ground she can stand on, her way there, straight or by a point
-- beside the camp, free of every wave, group and nest. She looks on her way and there (roam_book.look):
-- units that still stand keep the camp booked; ground seen empty is free at once, so the next look goes
-- from farther in, and a camp of any width ends by looks from outside its sight. One look at a time for a
-- camp, the next at once after one that saw ground empty, else after a wait of RETRY_TICKS, doubled while
-- nothing more is seen. With no ground to look from, the hold ends at its own bound (camp_hold) and what
-- is refused past it is told as it was.
local u = require("commands.init")
local back_off = require("commands.back_off")
local camp_hold = require("commands.camp_hold")
local geometry = require("commands.geometry")
local ground = require("commands.combat_flight_ground")
local ledger = require("commands.task_pool_ledger")
local nest_way = require("commands.walk_nest_way")
local roam_book = require("commands.roam_book")
local roam_look = require("commands.roam_look")
local seen_map = require("commands.seen_map")
local wave_guard = require("commands.wave_guard")

local M = {}

M.EVERY = 60 -- ticks between two rounds over the marked camps
M.RETRY_TICKS = 600 -- the wait after a look that saw nothing more, doubled while none does
M.BEARINGS = 12 -- the spots tried round a camp
M.REACH = 2 -- tiles: how near to its spot a look's walk ends
local LOOK = { base = M.RETRY_TICKS, doublings = 3 }
local OFF = M.REACH + u.ARRIVE -- tiles she may stop from a spot asked for: moved to free ground, short of it

-- The body of companion `cid` free to be sent on surface `si`: she is there and in no fight, or nil.
local function sent(cid, si)
  local c = u.get_companion(cid)
  local fights = storage.combat_loop and storage.combat_loop[cid]
  return c and not fights and c.entity.surface.index == si and c.entity or nil
end

-- Whether the last look at the camp `rec` left less of its ground unseen than there was.
local function saw_more(rec)
  return rec.left ~= nil and #rec.left < (rec.look_left or math.huge)
end

-- Whether a look at the camp `rec` is due: no fight for it, none of its units seen for their pursuit
-- time, no look under way, its wait over or the last one worth it, and more to be told by one.
local function due(rec)
  local t = rec.look_task and storage.tasks and storage.tasks[rec.look_task]
  return rec.still == true
    and not rec.fought
    and game.tick - (rec.noted or 0) >= (rec.pursue or 0)
    and not (t and t.status == "active")
    and (saw_more(rec) or not back_off.held(rec, "look"))
    and not roam_look.waits(rec)
end

-- The nearest point to the camp `rec` on its bearing `angle` that keeps out of the sight of its ground not
-- seen empty yet, wherever near it she stops: walked in from outside its whole circle.
local function edge(rec, angle)
  local keep, spread = (rec.sight or 0) + OFF + u.ARRIVE, rec.spread or 0
  local function clear_at(away)
    local q = geometry.at_bearing(rec, away, angle)
    return roam_look.gap(rec, rec, q.x, q.y, q.x, q.y) >= keep
  end
  local away = spread + keep
  while away - u.ARRIVE >= -spread and clear_at(away - u.ARRIVE) do
    away = away - u.ARRIVE
  end
  return geometry.at_bearing(rec, away, angle)
end

-- The points of her way to look at the camp `rec` from `q`, `q` the last: straight or by one beside the
-- camp; nil when a wave, a group or a nest bars both.
local function way_to(cid, e, rec, q)
  local way = { q }
  if wave_guard.on_way(e, q, M.REACH, cid) then
    local via = camp_hold.beside(e, q, M.REACH, rec)
    if not via or wave_guard.on_way(e, via, M.REACH, cid) then
      return nil
    end
    way = { via, q }
  end
  return nest_way.plan(e, q, way[2] and way[1]) and way or nil
end

-- Her way to the nearest spot from which companion `cid` (body `e`) sees more of the camp `rec`, or nil.
local function look_way(cid, e, rec)
  local best, nearest = nil, math.huge
  for i = 0, M.BEARINGS - 1 do
    local q = ground.stand_near(e, edge(rec, 2 * math.pi * i / M.BEARINGS))
    local d = q and u.distance(e.position, q) or math.huge
    if d < nearest and seen_map.is_seen(rec.si, q.x, q.y) and roam_look.sees_more(rec, q, M.REACH) then
      local way = way_to(cid, e, rec, q)
      best, nearest = way or best, way and d or nearest
    end
  end
  return best
end

-- The look at the camp `rec` booked, its wait begun, and told: companion `cid` sent by `way`, or nobody
-- (`way` nil).
local function book(cid, rec, way)
  local steps = {}
  for i, q in ipairs(way or {}) do
    steps[i] = { type = "walk", x = q.x, y = q.y, reach = M.REACH }
  end
  -- (a dismantling's rank: over a build as near and as old, not over every task of hers)
  local r = way and ledger.submit_task(cid, steps, "dismantle") or { error = "no spot to look from now" }
  if saw_more(rec) then
    rec.look = nil -- (the last one was worth it: no try in vain in a row)
  end
  rec.look_task, rec.look_left = r.task_id, rec.left and #rec.left
  back_off.hold_off(rec, "look", LOOK)
  local q = way and way[#way]
  local how = r.task_id and string.format("task %d to (%.0f,%.0f)", r.task_id, q.x, q.y) or tostring(r.error)
  log(string.format("[ai-companion] [camp] #%d looks whether the camp of %d units at (%.0f,%.0f) that holds "
    .. "base work still stands: %s", cid, rec.units or 0, rec.x, rec.y, how))
end

-- The ids of the companions to ask for a look, each once: those of `marks` (roam_marks.of) in their order,
-- then the others, the lowest first.
local function lookers(marks)
  local out, others, listed = {}, {}, {}
  for _, one in ipairs(marks) do
    if not listed[one.cid] then
      out[#out + 1], listed[one.cid] = one.cid, true
    end
  end
  for cid in pairs(storage.companions or {}) do
    others[#others + 1] = not listed[cid] and cid or nil
  end
  table.sort(others)
  for _, cid in ipairs(others) do
    out[#out + 1] = cid
  end
  return out
end

-- The first of the lookers who can go sent to look at the camp `rec` with the marks `marks`; with one free
-- but no way for any, the look booked as tried.
local function send(rec, marks)
  local tried
  for _, cid in ipairs(lookers(marks)) do
    local e = sent(cid, rec.si)
    local way = e and look_way(cid, e, rec)
    if way then
      return book(cid, rec, way)
    end
    tried = tried or e and cid
  end
  if tried then
    book(tried, rec, nil)
  end
end

function M.tick()
  if game.tick % M.EVERY ~= 0 then
    return
  end
  for _, one in ipairs(roam_book.marked()) do
    if due(one.rec) then
      send(one.rec, one.marks)
    end
  end
end

return M
