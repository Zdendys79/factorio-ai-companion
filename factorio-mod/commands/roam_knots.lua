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

-- Where each of the threat entries `units` stands and how far it sees (vision_distance), read once each -- a
-- horde's every pair is compared --; one with no place read stands at the group's centre `centre`.
local function places(units, centre)
  local out = {}
  for i, one in ipairs(units) do
    local at, proto = one.entity.position or centre, prototypes.entity[one.entity.name]
    out[i] = { x = at.x, y = at.y, sight = proto and proto.vision_distance or 0 }
  end
  return out
end

-- Whether the units at the places `a` and `b` stand together: within the sight of one of them.
local function together(a, b)
  return u.distance(a, b) <= math.max(a.sight, b.sight)
end

-- The knots of `group`'s units: units that stand together (together), linked one to the next --
-- each a list of threat entries; units farther from every other than their sight stand apart.
function M.knots(group)
  local units, taken, out = group.units, {}, {}
  local at = places(units, group)
  for i = 1, #units do
    if not taken[i] then
      taken[i] = true
      local members, queue = {}, { i }
      while #queue > 0 do
        local j = table.remove(queue)
        members[#members + 1] = units[j]
        for k = 1, #units do
          if not taken[k] and together(at[j], at[k]) then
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
