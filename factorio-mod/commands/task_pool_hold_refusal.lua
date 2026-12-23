-- Whether a step a fight holds is refused rather than held again (factorio-ai docs/combat.md 3.7;
-- P4: no step walks her back into a danger she met, P8: a held step ends; commands/task_pool.lua
-- hold_for_fight). Its cause, or nil (held):
-- - its place lies in a seen nest's danger (the siting rule's, nest_book.danger_at) or a camp's
--   (roam_book.camp_at): at once;
-- - a flight from one structure held it again where a flight from that same structure held it
--   before (within u.ARRIVE; `cause`: flight_cause -- the same nest or worm, never any fight: two
--   waves at one place are no repeat; B2, a fault): at once, logged [FAULT], the structure named
--   last (freed when it dies: Python's ground_freed); another way (its walk planned anew from
--   where she stands: walk_nest_way) or another task follows;
-- - fights held it HOLD_LIMIT times (counted per task and step, with the places she stood at:
--   t.fight_holds[cursor]) -- named by the danger those places lay in, judged on the way she
--   really walked: a seen nest's, a camp's or a group's she fled from (the point test of
--   site_danger). A
--   hold by the group's clearing order (`ordered`: commands/nest_clear.lua) is not counted: the
--   order holds every step she has, none of them met a danger on its way.
--   why(e, t, place, ordered, cause) -- the cause, the hold counted when none
--   flight_cause(cid)          -- her flight's structure (combat_threat.FLIGHT_FROM) and why
--                                 ("nest at (x,y)"), or nil: a flight from units or a wave
--   place_danger(si, place)    -- the danger `place` lies in, as words (a seen nest's or a camp's),
--                                 or nil: the one test of a step's place
--   point_danger(si, p)        -- the danger point `p` lies in: place_danger's, or a group she
--                                 fled from (its pursuit danger) -- or nil: the one test of a
--                                 place she is sent to (a new site's points, a tile she mines)
--   site_danger(si, p, margin) -- the danger a new site's ground within `margin` of `p` lies in (its
--                                 centre and eight points on that circle): place_danger's, or a
--                                 group she fled from (a site is built there over minutes: a
--                                 roaming group's pursuit danger counts) -- or nil: the one test of
--                                 a new site (queues_gather_find /fac_ore_edge, /fac_site_danger)
--   site_dangers(si, points, margin) -- site_danger's answer for each of `points` ([i] = why, nil
--                                 when safe): the books' dangers that may touch the band's box
--                                 are picked once and its points tested against those alone (a
--                                 band far from every danger is answered at once)
--   reader(si, box)            -- the one danger test for points of `box`: {place = place_danger's,
--                                 point = point_danger's answer of a point, none = no danger of
--                                 the books touches the box}
local u = require("commands.init")
local geometry = require("commands.geometry")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")

local M = {}

M.HOLD_LIMIT = 3 -- holds of one step by fights before it is refused

function M.reader(si, box)
  local nests = nest_book.dangers_near(si, box)
  local camps = roam_book.camps_near(si, box)
  local groups = roam_book.groups_near(si, box)
  local function place(p)
    local nest = nest_book.danger_among(nests, p)
    if nest then
      return string.format("the danger of the seen %s at (%.0f,%.0f)", nest.name, nest.x, nest.y)
    end
    local camp = roam_book.camp_among(camps, p)
    if camp then
      return string.format("the danger of the camp of %d units at (%.0f,%.0f)",
        camp.units or 0, camp.x, camp.y)
    end
    return nil
  end
  local function point(p)
    local why = place(p)
    if why then
      return why
    end
    local group = roam_book.group_among(groups, p)
    return group and string.format("a group fled from at (%.0f,%.0f)", group.x, group.y)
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

-- The danger the places she was held at lie in, as words, or nil.
local function met(si, places)
  for _, p in ipairs(places) do
    local why = M.point_danger(si, p)
    if why then
      return why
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
  return string.format("%s at (%.0f,%.0f)", flight.why, flight.source.x, flight.source.y)
end

-- The danger the ground within `margin` of `p` lies in by `point` (a reader's): its centre and
-- eight points on that circle tested.
local function site_why(point, p, margin)
  for i = 0, 8 do
    local why = point(geometry.at_bearing(p, i == 8 and 0 or margin, i * math.pi / 4))
    if why then
      return why
    end
  end
  return nil
end

function M.site_dangers(si, points, margin)
  local out = {}
  local box = geometry.box_of(points)
  if box.x1 == nil then
    return out
  end
  box.x1, box.y1, box.x2, box.y2 = box.x1 - margin, box.y1 - margin, box.x2 + margin, box.y2 + margin
  local read = M.reader(si, box)
  if read.none then
    return out
  end
  for i, p in ipairs(points) do
    out[i] = site_why(read.point, p, margin)
  end
  return out
end

function M.site_danger(si, p, margin)
  return M.site_dangers(si, { p }, margin)[1]
end

function M.why(e, t, place, ordered, cause)
  local si = e.surface.index
  local lies_in = place and M.place_danger(si, place)
  if lies_in then
    return string.format("its place (%.0f,%.0f) lies in %s", place.x, place.y, lies_in)
  end
  if ordered then
    return nil
  end
  t.fight_holds = t.fight_holds or {}
  local holds = t.fight_holds[t.cursor] or { count = 0, places = {} }
  t.fight_holds[t.cursor] = holds
  local again = cause and again_at(holds.places, e.position, cause)
  holds.count = holds.count + 1
  holds.places[#holds.places + 1] = { x = e.position.x, y = e.position.y, cause = cause }
  if again then
    local why = string.format("a fight held it again at (%.0f,%.0f), where one held it before, "
      .. "fleeing the same %s", again.x, again.y, cause)
    log("[ai-companion] [FAULT] a step's walk met its flight twice: " .. why)
    return why
  end
  if holds.count < M.HOLD_LIMIT then
    return nil
  end
  local danger = met(si, holds.places)
  return string.format(
    "fights held it %d times%s",
    holds.count,
    danger and (" on its way, in " .. danger) or ""
  )
end

return M
