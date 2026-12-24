-- What stands still at the full end of a belt of ours is hers to take, as a player picks it up
-- (factorio-ai docs/game_principles.md P4: a hand feeding takes from the productions' outputs).
--
-- Why: what reached a belt's last tile passed every consumer upstream, and a lane standing full
-- there brings more than they take: the drills or machines behind it wait for room. The coal trip,
-- a build's fetch and her stock band take from such a belt by one rule; a belt that still moves is
-- its consumers' alone.
-- What:
-- - belt_end(belt): whether it is a belt's last tile;
-- - ends_below(belt, seen, ends): the last tiles the belts from `belt` on lead to, added to the list
--   `ends`; `seen` holds the belts already followed, by unit number;
-- - count(last, item): how much of `item` stands at the full end `last`, as far back as she reaches
--   from within STAND tiles of it;
-- - standing_lanes(last, at, reach): the lanes it stands on, within `reach` of `at` -- what a take
--   lifts from (machine_empty.from_belt). Each of the belt's two lanes is judged by itself: the one
--   that still moves is its consumers', however full the other stands.
local belt_steps = require("commands.belt_steps")
local u = require("commands.init")

local M = {}

-- a full lane holds 4 items on each tile of its length (one straight belt tile: 4)
M.FULL_LANE = 4
-- how near a belt's end she goes for what stands on it, and how far back from the end all of it
-- then lies within her reach (10)
M.STAND = 4
local RUN = 6

function M.belt_end(belt)
  return belt.type == "transport-belt" and #belt.belt_neighbours.outputs == 0
end

function M.ends_below(belt, seen, ends)
  local queue = { belt }
  while #queue > 0 do
    local at = table.remove(queue)
    if not seen[at.unit_number] then
      seen[at.unit_number] = true
      if M.belt_end(at) then
        ends[#ends + 1] = at
      end
      for _, next_belt in ipairs(belt_steps.next_belts(at)) do
        queue[#queue + 1] = next_belt
      end
    end
  end
end

-- The lanes of `belt` that are full, whatever lies on them, added to `lanes`; the others entered in
-- `moving` by their index, and one entered there already left out. Returns whether any was added.
local function add_full_lanes(belt, moving, lanes)
  local before = #lanes
  for i = 1, belt.get_max_transport_line_index() do
    local lane = belt.get_transport_line(i)
    if lane.get_item_count() < math.max(1, math.floor(lane.line_length * M.FULL_LANE)) then
      moving[i] = true
    end
    if not moving[i] then
      lanes[#lanes + 1] = lane
    end
  end
  return #lanes > before
end

-- The belt whose two lanes run on into those of `belt`, or nil: the one behind it, in a bend its one
-- feeder. (One that joins from the side fills a single lane with both of its own.)
local function belt_behind(belt)
  for _, prev in ipairs(belt_steps.prev_belts(belt)) do
    local runs_on = prev.direction == belt.direction or belt.belt_shape ~= "straight"
    if prev.type == "transport-belt" and runs_on then
      return prev
    end
  end
  return nil
end

-- The full lanes that stand still at the belt end `last`, the nearest to it first: each lane as far
-- back as it is full without a gap, on the tiles within `reach` of `at`.
function M.standing_lanes(last, at, reach)
  local lanes, moving = {}, {}
  local belt = M.belt_end(last) and last or nil
  while belt and u.distance(at, belt.position) <= reach and add_full_lanes(belt, moving, lanes) do
    belt = belt_behind(belt)
  end
  return lanes
end

function M.count(last, item)
  local total = 0
  for _, lane in ipairs(M.standing_lanes(last, last.position, RUN)) do
    total = total + lane.get_item_count(item)
  end
  return total
end

return M
