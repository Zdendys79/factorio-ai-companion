-- The pieces of the try a submit resumes, the new task's from the start (factorio-ai
-- BuildRequest.resumes: a layout's task taken back or failed by no fault of its site keeps its stage;
-- its next try builds the same plan).
--
-- Why: what the resumed try put down is this build's, whatever its end, and stands: the next try
-- gathers and builds only what is missing (P2), its status lists the standing pieces too, so a failure's
-- pick-up takes them -- none is left standing unowned --, and no other build takes them (piece_owners:
-- an active task holds them).
-- What, `raw.resumes` the resumed task's id, an ended one (cancelled, failed, done) -- a live task or
-- anything else changes nothing:
--   missing(steps, raw, c) -- the plan's `steps` less the pieces of that try that stand as the plan has
--     them (piece_adopt.as_planned; `c`: the companion record) and the items of those; and the whole plan's
--     bounds (escape.bounds: a missing piece must not close her in among the standing ones);
--   keep(result, raw, whole) -- its `placed` records copied into the submitted task's (`result`: the
--     submit's reply), and those bounds.
local u = require("commands.init")
local escape = require("commands.escape")
local piece_adopt = require("commands.piece_adopt")
local rail_parts = require("commands.rail_parts")

local M = {}

-- The records of what the ended try `raw` resumes put down, or nil.
local function earlier_pieces(raw)
  local id = type(raw) == "table" and tonumber(raw.resumes)
  local earlier = id and storage.tasks[id]
  return earlier and earlier.status ~= "active" and earlier.placed or nil
end

-- Whether a record of `pieces` is the plan's piece `p`.
local function put_down(pieces, p)
  for _, rec in ipairs(pieces) do
    if rec.entity == p.entity and math.abs(rec.x - p.x) <= 0.01 and math.abs(rec.y - p.y) <= 0.01 then
      return true
    end
  end
  return false
end

-- Whether the plan's piece `p` (a place step's or a lay's) stands already, put down by the try of
-- `pieces`. Not asked of a tile, a rail or a piece the task keeps the place of (`which`): its own step
-- judges it.
local function stands(pieces, p, c)
  if p.tile or p.dir16 or p.which or not put_down(pieces, p) then
    return false
  end
  local dir = u.dir_map[p.dir or 0]
  local planned = { entity = p.entity, position = { x = p.x, y = p.y }, direction = dir, ug = p.ug }
  return piece_adopt.as_planned(c.entity.force, planned, c.entity.surface) ~= nil
end

-- `list` (pieces, or place steps) without those that stand, their items counted into `spared`.
local function without_standing(list, pieces, c, spared)
  local left = {}
  for _, p in ipairs(list) do
    if stands(pieces, p, c) then
      local item, count = rail_parts.item_of(p.entity)
      spared[item] = (spared[item] or 0) + count
    else
      left[#left + 1] = p
    end
  end
  return left
end

function M.missing(steps, raw, c)
  local pieces = earlier_pieces(raw)
  -- (a plan built piece by piece ensures each part with its piece: its steps judge what stands)
  if not pieces or #pieces == 0 or (raw.plan and raw.plan.by_piece) then
    return steps
  end
  local whole = escape.bounds(steps)
  local left, spared = {}, {}
  for _, step in ipairs(steps) do
    if step.type == "lay" then
      step.pieces = without_standing(step.pieces, pieces, c, spared)
    end
    local built = step.type == "lay" and #step.pieces == 0
      or step.type == "place" and #without_standing({ step }, pieces, c, spared) == 0
    if not built then
      left[#left + 1] = step
    end
  end
  for _, step in ipairs(left) do
    if step.type == "ensure_item" and not step.optional then
      step.count = math.max(0, step.count - (spared[step.item] or 0))
    end
  end
  return left, whole
end

function M.keep(result, raw, whole)
  local t = result.task_id and storage.tasks[result.task_id]
  if t then
    t.escape_bounds = whole
  end
  for _, rec in ipairs(t and earlier_pieces(raw) or {}) do
    t.placed[#t.placed + 1] = { entity = rec.entity, x = rec.x, y = rec.y, adopted = rec.adopted }
  end
end

return M
