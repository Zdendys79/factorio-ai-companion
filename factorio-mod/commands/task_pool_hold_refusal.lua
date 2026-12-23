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
--   flight_cause(cid)          -- her flight's structure and why ("nest at (x,y)"), or nil: a
--                                 flight from units or a wave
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
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")

local M = {}

M.HOLD_LIMIT = 3 -- holds of one step by fights before it is refused

function M.place_danger(si, place)
  local nest = nest_book.danger_at(si, place)
  if nest then
    return string.format("the danger of the seen %s at (%.0f,%.0f)", nest.name, nest.x, nest.y)
  end
  local camp = roam_book.camp_at(si, place)
  if camp then
    return string.format("the danger of the camp of %d units at (%.0f,%.0f)", camp.units or 0, camp.x, camp.y)
  end
  return nil
end

function M.point_danger(si, p)
  local why = M.place_danger(si, p)
  if why then
    return why
  end
  local group = roam_book.at(si, p)
  return group and string.format("a group fled from at (%.0f,%.0f)", group.x, group.y)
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

-- the flights from a structure: what holds a step from the same place again is the same nest
-- or worm (combat_unseen "nest", combat_worm_hit "worm hit", combat_still "still")
local STRUCTURE_FLIGHTS = { nest = true, ["worm hit"] = true, still = true }

function M.flight_cause(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local flight = rec and rec.flight
  if not (flight and STRUCTURE_FLIGHTS[flight.why] and flight.source) then
    return nil
  end
  return string.format("%s at (%.0f,%.0f)", flight.why, flight.source.x, flight.source.y)
end

function M.site_danger(si, p, margin)
  for i = 0, 8 do
    local a = i * math.pi / 4
    local r = i == 8 and 0 or margin
    local why = M.point_danger(si, { x = p.x + r * math.cos(a), y = p.y + r * math.sin(a) })
    if why then
      return why
    end
  end
  return nil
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
