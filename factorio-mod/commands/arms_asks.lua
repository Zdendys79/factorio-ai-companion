-- What the fights not won yet ask the companions to have in hand (factorio-ai docs/combat.md 3.5 and
-- 3.7; P28: the arms for an attack are made and stay with her until it is fought).
--
-- Why: a kit is made over many trips, one member's before the other's, and an order that ended undone is
-- given again. What the fight takes of a member stays hers as long as its target stands, whether she has
-- it already or not, and is anybody's again when the target is gone.
-- What:
-- - want(m, item, count, have): the judge's part (nest_safety, nest_backline, nest_technique): the fight it
--   judges takes `count` of `item` of member `m`, who has `have` (m.asks[item] = {count, have}: her record
--   of this one judge, no book -- a judge in a fight or for a step's hold asks nothing of anybody);
-- - none(group): the fight is one no item wins: it asks nothing of the members any more;
-- - drop(target): `target` asks nothing any more (nobody makes its kit: /fac_arms_release);
-- - note(target, group): the asks of the judged `group` booked for `target` ({units = {[unit] = true}}, a
--   nest's structures, or {camp = id}) in place of its last ones -- those of a record sharing a structure
--   with it; a judge that came to no answer (no m.asks) leaves them;
-- - most(id, item), fewest(id, item): the most and the fewest of `item` a booked target asks of the body `id`
--   (its unit number), 0 with none;
-- - keep(stands): the records whose target stands no more (`stands(target)` false) dropped.
-- storage.arms_keep.asks = {{units | camp, of = {[body's unit number] = {[item] = count}}}, ...}
local M = {}

local function book()
  return (storage.arms_keep or {}).asks or {}
end

function M.want(m, item, count, have)
  m.asks = m.asks or {}
  m.asks[item] = { count = count, have = have }
end

function M.none(group)
  for _, m in ipairs(group) do
    m.asks = {}
  end
end

-- Whether the records `one` and `other` are of one target.
local function same(one, other)
  if one.camp or other.camp then
    return one.camp == other.camp
  end
  for unit in pairs(one.units) do
    if other.units[unit] then
      return true
    end
  end
  return false
end

function M.keep(stands)
  local list = book()
  for i = #list, 1, -1 do
    if not stands(list[i]) then
      table.remove(list, i)
    end
  end
end

function M.drop(target)
  M.keep(function(old)
    return not same(old, target)
  end)
end

function M.note(target, group)
  local of, judged = {}, false
  for _, m in ipairs(group) do
    judged = judged or m.asks ~= nil
    for item, ask in pairs(m.asks or {}) do
      if ask.count > 0 then
        local id = m.e.unit_number
        of[id] = of[id] or {}
        of[id][item] = ask.count
      end
    end
  end
  if not judged then
    return
  end
  M.drop(target)
  if next(of) then
    storage.arms_keep.asks = book()
    table.insert(storage.arms_keep.asks, { units = target.units, camp = target.camp, of = of })
  end
end

-- The booked asks of `item` of the body `id` put into one by `pick` (0: none).
local function picked(id, item, pick)
  local out
  for _, record in ipairs(book()) do
    local count = (record.of[id] or {})[item]
    out = count and (out and pick(out, count) or count) or out
  end
  return out or 0
end

function M.most(id, item)
  return picked(id, item, math.max)
end

function M.fewest(id, item)
  return picked(id, item, math.min)
end

return M
