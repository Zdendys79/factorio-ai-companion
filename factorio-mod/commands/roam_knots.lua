-- The knots of a group of units and the joining of two camp records of the same units
-- (commands/roam_book.lua note; factorio-ai docs/combat.md 3.7).
-- Why: a group read in her watch may be units far apart -- knots, or one unit that wandered off --
-- and one danger round their common centre would be a scattered set's; and one look may find the
-- same units booked twice. What:
-- - knots(group): its units that stand together (each within the sight of the next), each knot a
--   list of threat entries;
-- - absorb(rec, old): the record `old` joined into `rec` (below).
local u = require("commands.init")
local roam_members = require("commands.roam_members")

local M = {}

-- Whether the units `a` and `b` (threat entries) stand together: within the sight of one of them
-- (vision_distance) -- a unit with no place read stands at the group's centre `centre`.
local function together(a, b, centre)
  local pa, pb = a.entity.position or centre, b.entity.position or centre
  local proto_a, proto_b = prototypes.entity[a.entity.name], prototypes.entity[b.entity.name]
  local sight = math.max(proto_a and proto_a.vision_distance or 0, proto_b and proto_b.vision_distance or 0)
  return u.distance(pa, pb) <= sight
end

-- The knots of `group`'s units: units that stand together (together), linked one to the next --
-- each a list of threat entries; units farther from every other than their sight stand apart.
function M.knots(group)
  local units, taken, out = group.units, {}, {}
  for i = 1, #units do
    if not taken[i] then
      taken[i] = true
      local members, queue = {}, { i }
      while #queue > 0 do
        local j = table.remove(queue)
        members[#members + 1] = units[j]
        for k = 1, #units do
          if not taken[k] and together(units[j], units[k], group) then
            taken[k], queue[#queue + 1] = true, k
          end
        end
      end
      out[#out + 1] = members
    end
  end
  return out
end

-- The camp record `old` dropped into `rec` (the same units, seen again as one knot): the older id
-- kept -- but a fought camp keeps its own, its order's --, its units and past ones, the companions' marks and
-- past holds and the refused steps carried over (rec's own first).
function M.absorb(rec, old)
  if old.id and not rec.fought and (not rec.id or old.id < rec.id) then
    rec.id = old.id
  end
  for _, field in ipairs({ "holds", "past_holds", "refused", "members", "past" }) do
    for key, value in pairs(old[field] or {}) do
      rec[field] = rec[field] or {}
      rec[field][key] = rec[field][key] or value
    end
  end
  roam_members.tally(rec)
end

return M
