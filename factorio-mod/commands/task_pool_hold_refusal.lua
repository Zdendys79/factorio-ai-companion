-- Whether a step a fight holds is refused rather than held again (factorio-ai docs/combat.md 3.7;
-- P4: no step walks her back into a danger she met, P8: a held step ends; commands/task_pool.lua
-- hold_for_fight). Its cause, or nil (held):
-- - its place lies in a seen nest's danger (the siting rule's, nest_book.danger_at) or a camp's
--   (roam_book.camp_at): at once -- the camp a refusal names marked as holding base work
--   while it is booked (roam_marks.lua), so its clearing takes it first (P28); in the danger of a
--   camp being cleared now (`cleared`(camp)) it is held instead, for that fight;
-- - a flight from one structure held it again where a flight from that same structure held it
--   before (within u.ARRIVE; `cause`, `source`: flight_cause's -- the same nest or worm, never any fight: two
--   waves at one place are no repeat; B2, a fault): at once, logged [FAULT], the structure named
--   last (freed when it dies: Python's ground_freed); another way (its walk planned anew from
--   where she stands: walk_nest_way) or another task follows;
-- - fights held it HOLD_LIMIT times (counted per task and step, with the places she stood at:
--   t.fight_holds[cursor]) -- named by the danger those places lay in, judged on the way she
--   really walked: a seen nest's, a camp's or a group's she fled from (the point test of
--   site_danger). One fight of the base's defence (a wave, over how many chunks ever:
--   attack_book.wave_of; a camp in the base: errand_fight) counts once, however often she sets
--   out for it anew. A hold by the group's clearing order (`ordered`: commands/nest_clear.lua) is
--   not counted: the order holds every step she has, none of them met a danger on its way.
--   why(e, t, place, ordered, cause, source, cleared) -- the cause in words and as its record
--                                 (step_cause.lua), the hold counted when none
--   flight_cause(cid)          -- her flight's structure (combat_threat.FLIGHT_FROM) and why
--                                 ("nest at (x,y)") and its centre, or nil: a flight from units or a
--                                 wave
--   place_danger(si, place)    -- the danger `place` lies in, as words (a seen nest's or a camp's), as
--                                 a cause names it (step_cause.source), and that camp's record when it
--                                 is a camp's, or nil: the one test of a step's place
--   point_danger(si, p)        -- the danger point `p` lies in: place_danger's, or a group she
--                                 fled from (its pursuit danger) -- or nil: the one test of a
--                                 place she is sent to (a new site's points, a tile she mines)
--   refusal_stands(si, p)      -- whether the danger a step's refusal named at `p` (its centre) is
--                                 still there: a seen nest, a booked camp -- whatever of its ground
--                                 was seen empty since: the rest may bar the step --, a group she
--                                 fled from, or a wave at the base whose hits' area holds `p`
--                                 (attack_book, as wave_guard refused by it)
--   site_danger(si, p, margin) -- the danger a new site's ground within `margin` of `p` lies in (its
--                                 centre and eight points on that circle): place_danger's, or a
--                                 group she fled from (a site is built there over minutes: a
--                                 roaming group's pursuit danger counts) -- or nil: the one test of
--                                 a new site (/fac_site_danger)
--   site_dangers(si, points, margin) -- site_danger's answer for each of `points` ([i] = why, nil
--                                 when safe) and each one's danger ([i] = step_cause.source's): the
--                                 books' dangers that may touch the band's box
--                                 are picked once and its points tested against those alone (a
--                                 band far from every danger is answered at once)
--   reader(si, box)            -- the one danger test for points of `box`: {place = place_danger's,
--                                 point = point_danger's answer of a point, none = no danger of
--                                 the books touches the box}
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local geometry = require("commands.geometry")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")
local marks = require("commands.roam_marks")
local threat = require("commands.combat_threat")
local step_cause = require("commands.step_cause")

local M = {}

M.HOLD_LIMIT = 3 -- holds of one step by fights before it is refused
-- tiles a refusal's words lose of the danger's place (whole tiles: "%.0f"); the hits of one building
-- or of a straight row have no width of their own to hold the rounded place
local ROUNDED = 0.5

function M.reader(si, box)
  local nests = nest_book.dangers_near(si, box)
  local camps = roam_book.camps_near(si, box)
  local groups = roam_book.groups_near(si, box)
  local function place(p)
    local nest = nest_book.danger_among(nests, p)
    if nest then
      return string.format("the danger of the seen %s at (%.0f,%.0f)", nest.name, nest.x, nest.y),
        step_cause.source(nest, step_cause.NEST)
    end
    local camp = roam_book.camp_among(camps, p)
    if camp then
      return string.format("the danger of the camp of %d units at (%.0f,%.0f)",
        camp.units or 0, camp.x, camp.y), step_cause.source(camp, step_cause.CAMP), camp
    end
    return nil
  end
  local function point(p)
    local why, danger, camp = place(p)
    if why then
      return why, danger, camp
    end
    local group = roam_book.group_among(groups, p)
    if not group then
      return nil
    end
    return string.format("a group fled from at (%.0f,%.0f)", group.x, group.y),
      step_cause.source(group, step_cause.GROUP)
  end
  return { place = place, point = point, none = #nests + #camps + #groups == 0 }
end

local function point_box(p)
  return { x1 = p.x, y1 = p.y, x2 = p.x, y2 = p.y }
end

function M.place_danger(si, place)
  return M.reader(si, point_box(place)).place(place)
end

function M.point_danger(si, p)
  return M.reader(si, point_box(p)).point(p)
end

function M.refusal_stands(si, p)
  return not M.reader(si, point_box(p)).none or attack_book.wave_at(si, p, ROUNDED) ~= nil
end

-- The danger the places she was held at lie in (point_danger's answer), or nil.
local function met(si, places)
  for _, p in ipairs(places) do
    local why, danger, camp = M.point_danger(si, p)
    if why then
      return why, danger, camp
    end
  end
  return nil
end

-- The earlier hold place within u.ARRIVE of `p` held for the same `cause`, or nil.
local function again_at(places, p, cause)
  for _, place in ipairs(places) do
    if place.cause == cause and u.distance(place, p) <= u.ARRIVE then
      return place
    end
  end
  return nil
end

function M.flight_cause(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local flight = rec and rec.flight
  if not (flight and threat.FLIGHT_FROM[flight.why] == "structure" and flight.source) then
    return nil
  end
  return string.format("%s at (%.0f,%.0f)", flight.why, flight.source.x, flight.source.y), flight.source
end

-- The danger the ground within `margin` of `p` lies in by `point` (a reader's), in words and as a
-- cause names it: its centre and eight points on that circle tested.
local function site_why(point, p, margin)
  for i = 0, 8 do
    local why, danger = point(geometry.at_bearing(p, i == 8 and 0 or margin, i * math.pi / 4))
    if why then
      return why, danger
    end
  end
  return nil
end

function M.site_dangers(si, points, margin)
  local out, dangers = {}, {}
  local box = geometry.box_of(points)
  if box.x1 == nil then
    return out, dangers
  end
  box.x1, box.y1, box.x2, box.y2 = box.x1 - margin, box.y1 - margin, box.x2 + margin, box.y2 + margin
  local read = M.reader(si, box)
  if read.none then
    return out, dangers
  end
  for i, p in ipairs(points) do
    out[i], dangers[i] = site_why(read.point, p, margin)
  end
  return out, dangers
end

function M.site_danger(si, p, margin)
  return M.site_dangers(si, { p }, margin)[1]
end

-- The fight of the base's defence companion `cid` walks to (her loop's errand: an attack's wave, a
-- camp's whatever its place now -- combat_defend.goal), as a key, or nil: a walk home, a
-- companion's call (one id for each of its caller's fights), a flight or an engagement.
local function errand_fight(cid)
  local rec = cid and storage.combat_loop and storage.combat_loop[cid]
  local goal = rec and rec.state == "defend" and rec.wave
  if type(goal) == "number" then
    return "attack:" .. attack_book.wave_of(goal)
  end
  return type(goal) == "string" and goal:match("^camp%-fight:%d+") or nil
end

-- The camp `camp` (nil: none) that task `t`'s step at `place` is refused for marked (module header).
local function mark(camp, t, place)
  if camp and t.cid then
    marks.refuse(camp, t.cid, place)
  end
end

-- Whether the holds' record `holds` counted the fight `fight` already (nil: a fight of its own,
-- never counted before); counted from now on.
local function counted(holds, fight)
  if not fight or holds.fights[fight] then
    return fight ~= nil
  end
  holds.fights[fight] = true
  return false
end

-- The fights that held task `t`'s step (at `place`, nil: none) HOLD_LIMIT times, in words and as their
-- cause: a danger on her way when a place she stood at lay in one, else fights alone.
local function held_too_often(si, t, holds, place)
  local met_in, danger, camp = met(si, holds.places)
  mark(camp, t, place or holds.places[#holds.places])
  local why = string.format("fights held it %d times", holds.count)
  if not met_in then
    return why, step_cause.fight()
  end
  return why .. " on its way, in " .. met_in, step_cause.danger(step_cause.ON_WAY, place, danger)
end

function M.why(e, t, place, ordered, cause, source, cleared)
  local si = e.surface.index
  local lies_in, danger, camp = nil, nil, nil
  if place then
    lies_in, danger, camp = M.place_danger(si, place)
  end
  if lies_in and not (camp and cleared and cleared(camp)) then
    mark(camp, t, place)
    return string.format("its place (%.0f,%.0f) lies in %s", place.x, place.y, lies_in),
      step_cause.danger(step_cause.IN_IT, place, danger)
  end
  if ordered then
    return nil
  end
  t.fight_holds = t.fight_holds or {}
  local holds = t.fight_holds[t.cursor] or { count = 0, places = {}, fights = {} }
  t.fight_holds[t.cursor] = holds
  if counted(holds, errand_fight(t.cid)) then
    return nil
  end
  local again = cause and again_at(holds.places, e.position, cause)
  holds.count = holds.count + 1
  holds.places[#holds.places + 1] = { x = e.position.x, y = e.position.y, cause = cause }
  if again then
    local why = string.format("a fight held it again at (%.0f,%.0f), where one held it before, "
      .. "fleeing the same %s", again.x, again.y, cause)
    log("[ai-companion] [FAULT] a step's walk met its flight twice: " .. why)
    return why, step_cause.danger(step_cause.ON_WAY, place, step_cause.source(source, step_cause.NEST))
  end
  if holds.count < M.HOLD_LIMIT then
    return nil
  end
  return held_too_often(si, t, holds, place)
end

return M
