-- The lay-time lane check (factorio-ai docs/belt_lane_record.md step 5, P18): a belt piece
-- of a plan carries "lanes" ({left = {items}, right = {items}}: what Python plans to run on
-- it), checked against the world at the tick the piece is placed -- Python's own check is
-- made when the plan is made, and another belt may come ahead of the piece before it is
-- laid. Before a belt, an underground exit or a splitter is placed, each belt the piece's
-- output faces is found and the lanes it feeds are read live, by the rule of factorio-ai
-- belt_lanes._into: straight on, or into a belt fed from no other side nor from behind (the
-- game turns it into a curve), left onto left and right onto right; from a side both onto the
-- lane of that side, but onto an underground entrance only the one lane that passes it
-- (line_gate.passing_lane); a splitter ahead is not judged. An item on a fed
-- lane that the piece does not bring, and that is not one of its "accepts" where it brings one
-- (a burner's coal network carries every fuel: fuel_filter.taken_as), refuses the piece.
-- Nothing is stored: the transport lines are read at the check. A piece without "lanes" is not
-- checked.
local M = {}

-- the unit vector of a plan piece's dir (0 north, 1 east, 2 south, 3 west)
local VEC = { [0] = { 0, -1 }, [1] = { 1, 0 }, [2] = { 0, 1 }, [3] = { -1, 0 } }
-- the transport line index of a lane on a belt (the game's left_line 1, right_line 2)
local LINE = { left = 1, right = 2 }
-- the belts whose lanes a piece may feed: a splitter ahead is not judged -- which of its
-- transport lines are its inputs the API does not document (lua-api.factorio.com: LuaEntity.
-- get_transport_line, defines.transport_line name them only)
local FED_TYPES = { "transport-belt", "underground-belt" }
-- the entities that may feed a belt (a splitter's half outputs ahead of it)
local FEEDER_TYPES = { "transport-belt", "underground-belt", "splitter" }
-- each lane onto its own
local STRAIGHT = { left = { "left" }, right = { "right" } }

-- Whether `brings` (a set of items) takes `name` as its own: the same item, or one of
-- `accepts` (a set) where it brings one of them.
local function accepted(brings, accepts, name)
  if brings[name] then
    return true
  end
  if not accepts[name] then
    return false
  end
  for item in pairs(brings) do
    if accepts[item] then
      return true
    end
  end
  return false
end

-- The one belt-like entity of `types` whose tile centre is `point`, or nil.
local function entity_at(surface, point, types)
  local area = { { point.x - 0.1, point.y - 0.1 }, { point.x + 0.1, point.y + 0.1 } }
  return surface.find_entities_filtered({ area = area, type = types, limit = 1 })[1]
end

-- Whether what stands at `point` outputs into the tile centre `target` (an underground
-- entrance never does: it goes under) -- factorio-ai belt_lanes.feeds_into.
local function feeds(surface, point, target)
  local f = entity_at(surface, point, FEEDER_TYPES)
  if not f or (f.type == "underground-belt" and f.belt_to_ground_type == "input") then
    return false
  end
  local v = VEC[math.floor(f.direction / 4) % 4]
  return math.abs(point.x + v[1] - target.x) < 0.5 and math.abs(point.y + v[2] - target.y) < 0.5
end

-- The output ends of piece `p`: {from = the point it leaves, ahead = the tile centre ahead};
-- one for a belt or an underground exit, two for a splitter, none for an underground entrance
-- (its lanes go to its exit).
local function outputs(p)
  local v = VEC[p.dir or 0]
  if p.ug == "input" then
    return {}
  end
  local proto = prototypes.entity[p.entity]
  local halves = { 0 }
  if proto and proto.type == "splitter" then
    halves = { -0.5, 0.5 }
  end
  local out = {}
  for _, h in ipairs(halves) do
    -- (the left of the facing: v turned a quarter counter-clockwise, y down)
    local fx, fy = p.x + h * v[2], p.y - h * v[1]
    out[#out + 1] = { from = { x = fx, y = fy }, ahead = { x = fx + v[1], y = fy + v[2] } }
  end
  return out
end

-- The set of the items under `names` in the piece's "lanes" (its lanes, or its "accepts").
local function brought(p, names)
  local set = {}
  for _, name in ipairs(names) do
    for _, item in ipairs(p.lanes[name] or {}) do
      set[item] = true
    end
  end
  return set
end

-- {fed lane name = the piece's lanes feeding it} of the belt `e` ahead of the output leaving
-- at `from` (the piece facing `dir`): the module header's rule.
local function fed_lanes(surface, e, from, dir)
  local card = math.floor(e.direction / 4) % 4
  local ug_side = e.type == "underground-belt" and e.belt_to_ground_type
  if card == dir then
    -- (an underground exit takes nothing from behind)
    return ug_side == "output" and {} or STRAIGHT
  end
  if card == (dir + 2) % 4 then
    return {}
  end
  local at, ve = e.position, VEC[card]
  local behind = { x = at.x - ve[1], y = at.y - ve[2] }
  local other = { x = 2 * at.x - from.x, y = 2 * at.y - from.y }
  if e.type == "transport-belt" and not feeds(surface, behind, at) and not feeds(surface, other, at) then
    return STRAIGHT
  end
  local near = (from.x - at.x) * ve[2] - (from.y - at.y) * ve[1] > 0 and "left" or "right"
  if ug_side == "input" then
    return { [near] = { (card - dir) % 4 == 1 and "left" or "right" } }
  end
  return { [near] = { "left", "right" } }
end

-- The sorted keys of the set `set`.
local function sorted_keys(set)
  local out = {}
  for key in pairs(set) do
    out[#out + 1] = key
  end
  table.sort(out)
  return out
end

-- The sorted names of the items in `contents` (a transport line's get_contents) when one of
-- them is not taken by the piece (`brings`, `accepts`), else nil.
local function foreign(contents, brings, accepts)
  local has, wrong = {}, false
  for _, stack in pairs(contents) do
    has[stack.name] = true
    wrong = wrong or not accepted(brings, accepts, stack.name)
  end
  return wrong and sorted_keys(has) or nil
end

-- The refusal of one output end of piece `p` (outputs), or nil.
local function end_refusal(surface, p, out)
  local e = entity_at(surface, out.ahead, FED_TYPES)
  if not e then
    return nil
  end
  local accepts = brought(p, { "accepts" })
  for lane, from_lanes in pairs(fed_lanes(surface, e, out.from, p.dir or 0)) do
    local brings = brought(p, from_lanes)
    local line = e.get_transport_line(LINE[lane])
    local has = next(brings) and foreign(line.get_contents(), brings, accepts)
    if has then
      local at, dir = e.position, math.floor(e.direction / 4) % 4
      return { x = at.x, y = at.y, dir = dir, lane = lane, has = has, brings = sorted_keys(brings) }
    end
  end
  return nil
end

-- The first refusal among `pieces` (plan pieces, each with its "lanes" or none), or nil:
-- {x, y, dir (0-3), lane, has = [items on it now], brings = [items the piece brings onto it]}.
function M.first(surface, pieces)
  for _, p in ipairs(pieces) do
    if type(p.lanes) == "table" then
      for _, out in ipairs(outputs(p)) do
        local r = end_refusal(surface, p, out)
        if r then
          return r
        end
      end
    end
  end
  return nil
end

-- A refusal as a step's failure reason (the task's error; the refusal itself is the status'
-- "lane": task_pool_ledger.get_task_status).
function M.reason(r)
  return string.format(
    "lane: the %s lane of the belt at (%s,%s) carries %s, the piece brings %s",
    r.lane,
    r.x,
    r.y,
    table.concat(r.has, ","),
    table.concat(r.brings, ",")
  )
end

return M
