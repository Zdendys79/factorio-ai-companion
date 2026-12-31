-- The end of a look the controller sent the scout to (factorio-ai docs/second_helper.md, "The scout";
-- P28: she never stands still out there) -- for commands/scout_spiral.lua.
--
-- Why: the controller reads her at its cycles, thousands of ticks apart at times. At the end of the walk to
-- a look she stood in the open until the next one, and a crowd came upon her there.
-- What: from the walk's end on -- also of one that was refused or ended at once -- she goes home by the way
-- of every home call (home_recall.lua), until the controller sends her on; where she looked from is kept.
--   begins(cid, s) -- a look of the controller's is asked of `cid` (her spiral's record `s`), its walk to be
--                     told next: the call home of the one before ends, and her way home with it, so that
--                     the walk starts at once;
--   ends(cid, s, c) -- her looks are over, her spiral goes on: the same, nothing watched any more -- but a
--                     call home that stands goes on while she is unfit out there (sends_home): she walks home
--                     first, her arrival ends it;
--   tick(cid, s)   -- one look at her while her spiral is off (module header);
--   fit(cid, c)    -- whether she may go on from a look to the next one with no stop at the base: in no
--                     fight, flight or heal (her way home from the look is none), healed and with her
--                     whole keep of magazines, as she sets out from there, and not stranded: no safe way
--                     home is no calm;
--   sends_home(cid, c) -- why a look asked of her off the base (not combat_defend.is_home) does not begin:
--                     she is no fitter than that, but for the magazines, of which half her keep will do
--                     (arms_ready.LOW_SHARE: below it she crafts out there); she is called home then, by the
--                     call of a look's end. nil: it begins -- also at home, where arms_ready.waits holds her,
--                     and on a peaceful map, where nothing hurts her and no call home is answered.
-- s.look = {since = its tick}; s.looked = {x, y}: where the last one ended.
local u = require("commands.init")
local arms_ready = require("commands.arms_ready")
local combat_book = require("commands.combat_record")
local defend = require("commands.combat_defend")
local stranded = require("commands.combat_stranded")
local threat = require("commands.combat_threat")
local recall = require("commands.home_recall")
local requests = require("commands.controller_requests")
local scout_builds = require("commands.scout_builds")
local walks = require("commands.walk")

local M = {}

M.TELL_TICKS = 120 -- the controller's walk follows its look within this

local LOOK = "look" -- (the caller's kind in home_recall)
local HOME = "call:home" -- (the id of a call home with no danger at the base: combat_defend.lua)

-- Whether the fight record of `cid` is but her way home, with no danger there.
local function walks_home(cid)
  local rec = combat_book.all()[cid]
  return rec ~= nil and rec.state == "defend" and rec.wave == HOME
end

-- Why she is not fit to go on out there (module header: fit) with `share` of her keep of magazines, or nil.
local function unfit(cid, c, share)
  local e = c.entity
  local other = recall.stands(cid) and recall.kind(cid) ~= LOOK
  if stranded.stands(cid) then
    return "no safe way home"
  elseif combat_book.busy(cid) and (other or not walks_home(cid)) then
    return walks_home(cid) and "called home" or "a fight or a flight"
  elseif e.health < threat.HEAL_SHARE * e.max_health then
    return string.format("health %.0f of %.0f", e.health, e.max_health)
  end
  local short = arms_ready.short(c, share)
  return short > 0 and string.format("%d magazines short", short) or nil
end

function M.fit(cid, c)
  return unfit(cid, c, 1) == nil
end

function M.sends_home(cid, c)
  local e = c.entity
  if e.surface.peaceful_mode or defend.is_home(cid, e) then
    return nil
  end
  local why = unfit(cid, c, arms_ready.LOW_SHARE)
  if not why then
    return nil
  end
  if not recall.called_by(cid, LOOK) then
    local text = "[ai-companion] [WHY] scout: #%d goes home before her next look (%s)"
    log(string.format(text, cid, why))
  end
  recall.book(cid, "not fit for her next look: " .. why, LOOK, e.position)
  return why
end

-- Her way home ended, once nothing calls her there any more.
local function stays(cid)
  local body = u.body(cid)
  if body and walks_home(cid) and not recall.stands(cid) then
    combat_book.leave(cid, body, "her next look")
  end
end

-- Nothing of her last look watched any more, its call home ended.
local function forget(cid, s)
  s.look, s.looked = nil, nil
  recall.clear(cid, LOOK)
  stays(cid)
end

function M.ends(cid, s, c)
  if recall.called_by(cid, LOOK) and M.sends_home(cid, c) then
    s.look, s.looked = nil, nil
    return
  end
  forget(cid, s)
end

function M.begins(cid, s)
  forget(cid, s)
  s.look = { since = game.tick }
end

-- Whether her look goes on: its walk not told yet, running or waiting for her, or something of her own -- a
-- fight, an errand, a task -- that comes before it.
local function goes_on(cid, look)
  return game.tick - look.since < M.TELL_TICKS
    or walks.get(cid) ~= nil
    or requests.pending(cid) ~= nil
    or combat_book.all()[cid] ~= nil
    or scout_builds.at_work(cid)
end

function M.tick(cid, s)
  if not s.look or goes_on(cid, s.look) then
    return
  end
  local at = u.body(cid).position
  s.look, s.looked = nil, { x = at.x, y = at.y }
  recall.book(cid, "her look is over, the next one not told yet", LOOK, at)
end

return M
