-- The tries of the companions at a camp in the base's way (factorio-ai docs/combat.md 3.6; P28): which
-- camp each goes for, until when, and her wait after a try that left it standing.
--
-- Why: a camp is one companion's until her try ends, a try is bounded, and one that failed is not set
-- out for again at once. Who goes and when is commands/combat_defend.lua's.
-- What:
-- - at(cid, id): whether companion `cid`'s try at the camp `id` is under way; of(cid): the id of the camp
--   it goes for, or nil;
-- - begin(cid, camp, latest): her try at `camp` (a row of roam_book.camps), begun now with the deadline
--   `latest` unless it is under way already: its deadline;
-- - drop(cid): her try ended with no wait (she answers an attack);
-- - leave(cid, id, why): it ended with the camp standing, told with `why`: a wait before her next try at it
--   that doubles (back_off); waits(cid, id): whether that wait holds;
-- - sweep(stands): once a look, each try past its deadline left; one that no longer stands (`stands`(cid,
--   id)) left when the camp holds more units than it was judged by -- set out for again at once she would
--   turn back at the same crowd --, else dropped.
-- storage.combat_camp_try[cid] = {id, deadline, units}: `units` the camp's when she set out;
-- storage.combat_camp_off[cid] = {[camp id] = her wait (back_off)}
local attack_book = require("commands.attack_book")
local back_off = require("commands.back_off")
local roam_book = require("commands.roam_book")

local M = {}

-- a camp she failed to kill is tried again after the pause that ends an attack, doubled each time
local CAMP_RETRY = { base = attack_book.GAP, doublings = 3 }

local function tries()
  storage.combat_camp_try = storage.combat_camp_try or {}
  return storage.combat_camp_try
end

function M.of(cid)
  local try = tries()[cid]
  return try and try.id
end

function M.at(cid, id)
  return M.of(cid) == id
end

function M.begin(cid, camp, latest)
  if not M.at(cid, camp.id) then
    tries()[cid] = { id = camp.id, deadline = latest, units = camp.units }
  end
  return tries()[cid].deadline
end

function M.drop(cid)
  tries()[cid] = nil
end

function M.waits(cid, id)
  return back_off.held(storage.combat_camp_off and storage.combat_camp_off[cid], id)
end

function M.leave(cid, id, why)
  storage.combat_camp_off = storage.combat_camp_off or {}
  local waits = storage.combat_camp_off[cid] or {}
  storage.combat_camp_off[cid] = waits
  for known in pairs(waits) do
    if back_off.over(waits, known, CAMP_RETRY) then
      waits[known] = nil -- (no longer worth keeping)
    end
  end
  local wait = back_off.hold_off(waits, id, CAMP_RETRY)
  M.drop(cid) -- (the next try has its own deadline)
  local text = "[ai-companion] [WHY] defence: #%d leaves camp-fight:%d until tick %d (try %d: %s)"
  log(string.format(text, cid, id, wait.until_tick, wait.n, why or "ended"))
end

-- Whether the camp of `try` holds more units than when she set out.
local function outgrown(try)
  local camp = roam_book.camp_of(try.id)
  return camp ~= nil and camp.units > (try.units or camp.units)
end

function M.sweep(stands)
  for cid, try in pairs(tries()) do
    if game.tick > try.deadline then
      M.leave(cid, try.id, "past its deadline")
    elseif not stands(cid, try.id) then
      M.drop(cid)
      if outgrown(try) then
        M.leave(cid, try.id, "more units stand there than she beats")
      end
    end
  end
end

return M
