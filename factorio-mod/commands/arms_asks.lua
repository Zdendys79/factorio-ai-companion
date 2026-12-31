-- What the fights not won yet ask the companions to have in hand (factorio-ai docs/combat.md 3.5 and
-- 3.7; P28: the arms for an attack are made and stay with her until it is fought).
--
-- Why: a kit is made over many trips, one member's before the other's, and an order that ended undone is
-- given again. What the fight takes of a member stays hers as long as its target stands, whether she has
-- it already or not, and is anybody's again when the target is gone. And the enemies grow while it is made:
-- the whole kit, fight_kit's share of the fight, is counted once and stays that number until the order is
-- given -- counted anew at each look it was never whole, and the group never went.
-- What:
-- - want(m, item, count, have): the judge's part (nest_safety, nest_backline, nest_technique): the fight it
--   judges takes `count` of `item` of member `m`, who has `have` (m.asks[item] = {count, have}: her record
--   of this one judge, no book -- a judge for a step's hold asks nothing of anybody);
-- - none(group): the fight is one no item wins: it asks nothing of the members any more; asks_none(group):
--   whether a judge said so of it;
-- - drop(target): `target` asks nothing any more (nobody makes its kit: /fac_arms_release);
-- - AMMO, TURRET: the magazines a kit is counted in, and the one item no fight uses up: it comes back with
--   them; kind_of(item): the kind of a refusal for want of it;
-- - note(target, group, whole): the asks of the judged `group` booked for `target` ({units =
--   {[unit] = true}}, a nest's structures, {camp = id}, or {attack = id, body = unit number}: the attack on
--   the base that body is kept from by her rounds alone) in place of its last ones -- those of a record
--   sharing a structure with it; a judge that came to no answer (no m.asks) leaves them. `whole`: judged
--   with the whole kit (fight_kit), the arms of the group it was counted for (nest_spent.arms): a judge of
--   the bare fight changes none of it;
-- - fixed(target, group): the record of the whole kit booked for `target` and just the bodies of `group`,
--   its order not given yet; or nil: none is, one of them fell or joined, or it knows not the arms it was
--   counted for;
-- - missing(record, group, held, strict): of a fixed kit why the group does not go yet: every member's part
--   of every item she holds less of than booked (`held(m, item)`), as the words of the first and their
--   records (step_cause.need, also) -- but not of one the group holds as many of as its kit has of it
--   together, where the others' hands serve hers (`own`: the least she holds herself), nor of magazines she
--   had whole while the kit was made and holds KEPT of still: what she loaded or shot since was made over and
--   over, and the group never went (not `strict`: where the bare fight is lost with them); nil: the kit is
--   whole. It is what the members' m.asks tell then. A
--   stronger kind of magazine booked beside the plain ones is told as itself alone, not once more as those
--   plain ones it counts for (plain_part);
-- - used(target): its order is given: what they hold is spent from now on, the next order's kit is counted
--   anew; until then it asks what it asked;
-- - booked(target, group): what `target` asks of each of `group` ({[cid] = {[item] = count}});
--   in_words(by_cid): such a table in words ("#1 65 firearm-magazine, #2 ...");
-- - apart(group): the members as a second judge takes them, whose asks change none of the first one's;
--   join(group, judged): what that judge asked of them (`judged`: apart's) asked of `group` too;
-- - most(id, item), fewest(id, item): the most and the fewest of `item` a booked target asks of the body `id`
--   (its unit number), 0 with none; defence(id, item): the most an attack on the base does;
-- - spends(target, group): why the fight just judged for `group` with its whole kit (m.asks) would use up
--   what its members hold for the booked `target`, whose kit is being made and goes before it, or nil: the
--   bare fight leaves one of them less than the target's own bare fight takes (the turrets left out: TURRET);
-- - keep(stands): the records whose target stands no more (`stands(target)` false) dropped.
-- storage.arms_keep.asks =
--   {{units | camp | attack, body, whole = its kit was judged whole, arms = the arms it was counted for (nil:
--     its order is given), of = {[body's unit number] = {[item] = count}}, had = {[body's unit number] =
--     true: she held all her magazines of it at a look} (nil: none yet)}, ...}
local combat_arms = require("commands.combat_arms")
local step_cause = require("commands.step_cause")
local SHARE = require("commands.fight_kit").SHARE

local M = {}

M.AMMO = "firearm-magazine"
M.TURRET = "gun-turret"
-- of a member's magazines, twice the fight's (fight_kit), what is left of them once whole goes too: one and a
-- half times a fight whose enemies proved no harder than reckoned
local KEPT = 0.75

-- what a refusal calls the lack of an item, in the order it names them, and which share of her part of it
-- a member is to hold herself (`own`): every member throws her grenades; whoever holds a turret
-- sets it, whoever holds a pack repairs; magazines are handed on, but each fires her part of the bare fight.
-- Any other item is one of her arms
local KINDS = {
  { item = "grenade", kind = "grenade", called = "grenades", own = 1 },
  { item = M.TURRET, kind = "turret", called = "gun turrets", own = 0 },
  { item = "repair-pack", kind = "repair", called = "repair packs", own = 0 },
  { item = M.AMMO, kind = "ammo", called = "magazines", own = 1 / SHARE },
}

local function book()
  return (storage.arms_keep or {}).asks or {}
end

-- What a refusal says of `item` (KINDS) and its turn there.
local function said_of(item)
  for turn, row in ipairs(KINDS) do
    if row.item == item then
      return { turn = turn, item = item, kind = row.kind, called = row.called, own = row.own }
    end
  end
  return { turn = #KINDS + 1, item = item, kind = "arms", called = item, own = 1 }
end

function M.kind_of(item)
  return said_of(item).kind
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
  if not (one.units and other.units) then
    return one.units == other.units
      and one.camp == other.camp
      and one.attack == other.attack
      and one.body == other.body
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

-- The record of the booked `target`, or nil.
local function record_of(target)
  for _, record in ipairs(book()) do
    if same(record, target) then
      return record
    end
  end
  return nil
end

-- Whether a judge came to an answer for `group`: what its fight asks of each.
local function is_judged(group)
  for _, m in ipairs(group) do
    if m.asks then
      return true
    end
  end
  return false
end

function M.asks_none(group)
  for _, m in ipairs(group) do
    if not m.asks or next(m.asks) then
      return false
    end
  end
  return true
end

function M.note(target, group, whole)
  local before = record_of(target)
  if not is_judged(group) or (before and before.whole and not whole) then
    return
  end
  local record, asks_any = { units = target.units, camp = target.camp, attack = target.attack,
    body = target.body, whole = whole and true or nil, arms = whole or nil, of = {} }, false
  for _, m in ipairs(group) do
    local of_her = {}
    for item, ask in pairs(m.asks or {}) do
      of_her[item] = ask.count > 0 and ask.count or nil
    end
    record.of[m.e.unit_number], asks_any = of_her, asks_any or next(of_her) ~= nil
  end
  M.drop(target)
  if asks_any then
    storage.arms_keep.asks = book()
    table.insert(storage.arms_keep.asks, record)
  end
end

function M.fixed(target, group)
  local record, bodies = record_of(target), 0
  if not (record and record.arms) then
    return nil
  end
  for _ in pairs(record.of) do
    bodies = bodies + 1
  end
  for _, m in ipairs(group) do
    if not record.of[m.e.unit_number] then
      return nil
    end
  end
  return bodies == #group and record or nil
end

-- The items `of_her` asks, as said_of tells them, in their turn.
local function in_turn(of_her)
  local out = {}
  for item in pairs(of_her) do
    out[#out + 1] = said_of(item)
  end
  table.sort(out, function(a, b)
    return a.turn < b.turn or (a.turn == b.turn and a.item < b.item)
  end)
  return out
end

-- The items `group` holds together at least as many of as `record` asks of it together, and what each member
-- holds of each: {[item] = true}, {[cid] = {[item] = count}}.
local function in_hand(record, group, held)
  local beyond, holds, enough = {}, {}, {}
  for _, m in ipairs(group) do
    holds[m.cid] = {}
    for _, other in ipairs(group) do
      for item in pairs(record.of[other.e.unit_number]) do
        holds[m.cid][item] = holds[m.cid][item] or held(m, item)
      end
    end
    for item, count in pairs(holds[m.cid]) do
      beyond[item] = (beyond[item] or 0) + count - (record.of[m.e.unit_number][item] or 0)
    end
  end
  for item, count in pairs(beyond) do
    enough[item] = count >= 0
  end
  return enough, holds
end

-- Whether the magazines `have` of the member of body `unit` serve for the `count` that `record` books of her:
-- all of them, or KEPT of them once she had all.
local function rounds_serve(record, unit, count, have)
  record.had = record.had or {}
  record.had[unit] = record.had[unit] or have >= count or nil
  return record.had[unit] ~= nil and have >= KEPT * count
end

-- The plain magazines `count` booked of member `m` and `have` she has of them (both count a stronger kind as
-- plain ones) without the stronger ones `of_her` books by themselves: what is made as plain ones.
local function plain_part(m, of_her, count, have, held)
  for item, booked in pairs(of_her) do
    local kind = item ~= M.AMMO and prototypes.item[item]
    if kind and kind.type == "ammo" then
      local function worth(wielded)
        return combat_arms.magazine_rounds(item, wielded) / combat_arms.magazine_rounds(M.AMMO, wielded)
      end
      count = count - booked * worth(item)
      have = have - math.min(booked, held(m, item)) * worth(m.kit.ammo)
    end
  end
  return math.ceil(count), math.max(0, math.ceil(have))
end

function M.missing(record, group, held, strict)
  local enough, holds = in_hand(record, group, held)
  local why, need
  for _, m in ipairs(group) do
    local of_her = record.of[m.e.unit_number]
    m.asks = {}
    for _, said in ipairs(in_turn(of_her)) do
      local item, count, have = said.item, of_her[said.item], holds[m.cid][said.item]
      M.want(m, item, count, have)
      local serves = item == M.AMMO and not strict and rounds_serve(record, m.e.unit_number, count, have)
      local short = have < count and not serves and not (enough[item] and have >= said.own * count)
      if short and item == M.AMMO then
        count, have = plain_part(m, of_her, count, have, held)
      end
      if short and have < count then
        local text = "%s: #%d needs %d %s, holds %d"
        why = why or string.format(text, said.kind, m.cid, count, said.called, have)
        need = step_cause.also(need, step_cause.need(said.kind, m.cid, item, count, have))
      end
    end
  end
  return why, need
end

function M.used(target)
  local record = record_of(target)
  if record then
    record.arms = nil
  end
end

function M.booked(target, group)
  local record, out = record_of(target), {}
  for _, m in ipairs(group) do
    out[m.cid] = record and record.of[m.e.unit_number] or nil
  end
  return out
end

function M.in_words(by_cid)
  local words = {}
  for cid, items in pairs(by_cid) do
    for item, count in pairs(items) do
      words[#words + 1] = string.format("#%d %d %s", cid, count, item)
    end
  end
  table.sort(words)
  return table.concat(words, ", ")
end

function M.apart(group)
  local out = {}
  for i, m in ipairs(group) do
    out[i] = { cid = m.cid, c = m.c, e = m.e, kit = m.kit, nums = m.nums }
  end
  return out
end

function M.join(group, judged)
  for i, m in ipairs(judged) do
    for item, ask in pairs(m.asks or {}) do
      M.want(group[i], item, ask.count, ask.have)
    end
  end
end

-- The part of `count` asked for a whole kit that the bare fight takes.
local function bare(count)
  return count / SHARE
end

-- Whether the bare fight of the ask `ask` leaves less of what the member has than `kept` for another fight,
-- or than she has of it while that is not whole yet.
local function takes_of(ask, kept)
  return ask ~= nil and ask.count > 0 and ask.have - bare(ask.count) < math.min(ask.have, kept)
end

function M.spends(target, group)
  local words = "#%d holds %d %s, this fight takes %d and %d are kept for the target before it"
  local record = record_of(target) or { of = {} }
  for _, m in ipairs(group) do
    for item, asked in pairs(record.of[m.e.unit_number] or {}) do
      local ask, kept = (m.asks or {})[item], record.whole and bare(asked) or asked
      if item ~= M.TURRET and takes_of(ask, kept) then
        return string.format(words, m.cid, ask.have, item, math.ceil(bare(ask.count)),
          math.ceil(kept))
      end
    end
  end
  return nil
end

-- The booked asks of `item` of the body `id` put into one by `pick` (0: none), `defence`: an attack's alone.
local function picked(id, item, pick, defence)
  local out
  for _, record in ipairs(book()) do
    local count = (not defence or record.attack) and (record.of[id] or {})[item]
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

function M.defence(id, item)
  return picked(id, item, math.max, true)
end

return M
