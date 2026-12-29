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
--   ends(cid, s)   -- her looks are over, her spiral goes on: the same, nothing watched any more;
--   tick(cid, s)   -- one look at her while her spiral is off (module header).
-- s.look = {since = its tick}; s.looked = {x, y}: where the last one ended.
local u = require("commands.init")
local combat_book = require("commands.combat_record")
local recall = require("commands.home_recall")
local requests = require("commands.controller_requests")
local scout_builds = require("commands.scout_builds")
local walks = require("commands.walk")

local M = {}

M.TELL_TICKS = 120 -- the controller's walk follows its look within this

local LOOK = "look" -- (the caller's kind in home_recall)
local HOME = "call:home" -- (the id of a call home with no danger at the base: combat_defend.lua)

-- Her way home ended, once nothing calls her there any more.
local function stays(cid)
  local rec = combat_book.all()[cid]
  local body = u.body(cid)
  if body and rec and rec.state == "defend" and rec.wave == HOME and not recall.stands(cid) then
    combat_book.leave(cid, body, "her next look")
  end
end

function M.ends(cid, s)
  s.look, s.looked = nil, nil
  recall.clear(cid, LOOK)
  stays(cid)
end

function M.begins(cid, s)
  M.ends(cid, s)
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
