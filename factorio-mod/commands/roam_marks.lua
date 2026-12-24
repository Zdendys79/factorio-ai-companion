-- What a booked group (commands/roam_book.lua) holds of the companions' base work, kept on its record
-- (factorio-ai docs/combat.md 3.6, 3.7; B2: a hold is bounded, P28: a camp in the way is cleared first).
--
-- Why: a camp in the way of base work comes first in the clearing and is looked at again, for as long
-- as it holds that work and no longer; a refused step waits in Python's queue for the camp's end, whatever
-- becomes of the companion it was refused to; and a camp's hold of a companion ends once for all her steps,
-- not once for each.
-- What:
-- - step_words(cid, pos): whose step, where: the words of every mark;
-- - hold_work(rec, cid, text, until_tick): `rec` holds companion `cid`'s step `text` (step_words) until
--   `until_tick`: one such mark a companion, the latest step's;
-- - refuse(rec, cid, pos, ended): `rec` refused companion `cid`'s step at `pos`: that step's own mark, kept
--   as long as `rec` is booked; `ended`: the tick the hold's bound ended, for a step refused past it
--   (the first refusal's kept), nil for one refused at once for its place;
-- - let_go(rec, cid, pos): a way round was found for the step at `pos`: its marks ended, another's kept;
-- - of(rec): the marks that last now, {{cid, text, ended}...}: the held steps (the lowest companion
--   first; one of a companion no longer there dropped), then the refused ones;
-- - refusal(rec): of the steps refused past a hold's bound {text, ended} with the first such end, or nil;
-- - past(rec, cid): whether the bound of `rec`'s hold of companion `cid` ended -- kept while `rec` is
--   booked; pass(rec, cid, kind): it ended now: how a step of hers goes on is `kind`, "round" (a way
--   round its sight) or "fault" (none: refused); whether that is the first of its kind (told once);
-- - forget(cid): companion `cid`'s holds, lasting and ended, dropped from every group (she is removed);
-- - migrate(): the records of an older version carried over (on_configuration_changed).
-- rec.holds = {[cid] = {text, until_tick}}, rec.refused = {[place words] = {cid, text, ended}},
-- rec.past_holds = {[cid] = {round, fault}}
local M = {}

local REFUSED = " (refused)" -- what the text of a refused step's mark ends with

local function place_words(pos)
  return string.format("(%.0f,%.0f)", pos.x, pos.y)
end

function M.step_words(cid, pos)
  return string.format("#%d's step at %s", cid, place_words(pos))
end

function M.hold_work(rec, cid, text, until_tick)
  rec.holds = rec.holds or {}
  rec.holds[cid] = { text = text, until_tick = until_tick }
end

function M.refuse(rec, cid, pos, ended)
  rec.refused = rec.refused or {}
  local place = place_words(pos)
  local before = rec.refused[place]
  rec.refused[place] = {
    cid = cid,
    text = M.step_words(cid, pos) .. REFUSED,
    ended = before and before.ended or ended,
  }
end

function M.let_go(rec, cid, pos)
  if rec.refused then
    rec.refused[place_words(pos)] = nil
  end
  local mark = rec.holds and rec.holds[cid]
  if mark and mark.text == M.step_words(cid, pos) then
    rec.holds[cid] = nil
  end
end

-- The marks `out` ({cid, text}) the lowest companion first, one companion's by their words.
local function ordered(out)
  table.sort(out, function(a, b)
    if a.cid ~= b.cid then
      return a.cid < b.cid
    end
    return a.text < b.text
  end)
  return out
end

function M.of(rec)
  local held, refused = {}, {}
  for cid, mark in pairs(rec.holds or {}) do
    if not (storage.companions and storage.companions[cid]) then
      rec.holds[cid] = nil
    elseif mark.until_tick >= game.tick then
      held[#held + 1] = { cid = cid, text = mark.text }
    end
  end
  for _, mark in pairs(rec.refused or {}) do
    refused[#refused + 1] = mark
  end
  ordered(held)
  for _, mark in ipairs(ordered(refused)) do
    held[#held + 1] = mark
  end
  return held
end

function M.refusal(rec)
  local first
  for _, mark in ipairs(M.of(rec)) do
    if mark.ended and (not first or mark.ended < first.ended) then
      first = mark
    end
  end
  return first
end

function M.past(rec, cid)
  return rec.past_holds ~= nil and rec.past_holds[cid] ~= nil
end

function M.pass(rec, cid, kind)
  rec.past_holds = rec.past_holds or {}
  local told = rec.past_holds[cid] or {}
  rec.past_holds[cid] = told
  local first = not told[kind]
  told[kind] = true
  return first
end

function M.forget(cid)
  for _, rec in ipairs(storage.roam_book or {}) do
    for _, book in ipairs({ rec.holds or {}, rec.past_holds or {} }) do
      book[cid] = nil
    end
  end
end

-- The one mark a group of an older version had, as its companion's.
local function carry_mark(rec)
  local cid = rec.holds_work and tonumber(rec.holds_work:match("^#(%d+)'s"))
  if cid and (rec.holds_until or 0) >= game.tick then
    rec.holds = rec.holds or {}
    rec.holds[cid] = rec.holds[cid] or { text = rec.holds_work, until_tick = rec.holds_until }
  end
  rec.holds_work, rec.holds_until = nil, nil
end

-- The refused steps an older version kept among the holds, with no end: each a mark of its own.
local function carry_refused(rec)
  for cid, mark in pairs(rec.holds or {}) do
    if mark.until_tick == math.huge then
      local x, y = mark.text:match("%((%-?%d+),(%-?%d+)%)")
      if x then
        M.refuse(rec, cid, { x = tonumber(x), y = tonumber(y) }, mark.ended)
      end
      rec.holds[cid] = nil
    end
  end
end

function M.migrate()
  for _, rec in ipairs(storage.roam_book or {}) do
    carry_mark(rec)
    carry_refused(rec)
    for cid, kind in pairs(rec.past_holds or {}) do
      if type(kind) == "string" then
        rec.past_holds[cid] = { [kind] = true }
      end
    end
  end
end

return M
