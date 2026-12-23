-- The mod's own home call of a member left out of the base (factorio-ai docs/combat.md 3.6; P28:
-- the helpers come home to guard the base; B2: every hold is bounded).
--
-- Why: a member whose task's step was refused with no way round a seen nest's keep-off, or whose
-- clearing ended unfinished out there, stood where she was -- her tasks refused one after another
-- and no home call of the controller's to bring her back; her flight then went wherever the
-- units left room, deeper among the nests. A recall makes her walk home exactly as a home call
-- does (commands/combat_defend.lua's home goal; with no safe way, the bounded stranding of
-- commands/combat_stranded.lua), and her flights while it stands lead towards home
-- (commands/combat_flight.lua's homeward flight).
-- What:
-- - book(cid, why): the recall of `cid` set -- the same home call as the controller's, its end
--   the one home test (combat_defend.at_home), told by her combat loop's walk home ("defend ...
--   why=recalled: <why>") or her stranding's [WHY] (bounded there, B2);
-- - stands(cid), why(cid): whether it stands, and why;
-- - away(cid): whether she is recalled or stranded (commands/combat_stranded.lua's record, by any
--   home call): a step refused for its way is then passed over and kept, not failed, and she
--   takes no partner's task (task_pool_dispatch, team);
-- - clear(cid): the recall over -- she is home, a clearing owns her, or no fight is possible (a
--   peaceful map, a role that does not fight: commands/combat_loop.lua).
-- Her walk home holds her pool steps as any walk does; while she has no walk (a stranding's hold)
-- steps with a clear way go on. A recalled helper gets a new team task only with no other helper
-- standing, and an idle partner takes her tasks not started (commands/team.lua).
-- - since(cid): the recall's first tick -- its one bound counts from it (commands/combat_stranded.lua
--   overdue): nothing on her way restarts it (a flight, a heal, a resume), nor a recall booked
--   again for the same cause after one ended (its first tick kept: storage.home_recall_last).
-- storage.home_recall[cid] = {why, since}; storage.home_recall_last[cid] = the last ended one
local M = {}

-- The recalls by companion id.
local function records()
  storage.home_recall = storage.home_recall or {}
  return storage.home_recall
end

function M.book(cid, why)
  if records()[cid] then
    return
  end
  local last = storage.home_recall_last and storage.home_recall_last[cid]
  records()[cid] = { why = why, since = last and last.why == why and last.since or game.tick }
end

function M.since(cid)
  local rec = storage.home_recall and storage.home_recall[cid]
  return rec and (rec.since or game.tick) or nil
end

function M.stands(cid)
  return storage.home_recall ~= nil and storage.home_recall[cid] ~= nil
end

function M.away(cid)
  return M.stands(cid) or (storage.combat_stranded ~= nil and storage.combat_stranded[cid] ~= nil)
end

function M.why(cid)
  local rec = storage.home_recall and storage.home_recall[cid]
  return rec and rec.why or nil
end

function M.clear(cid)
  local rec = storage.home_recall and storage.home_recall[cid]
  if rec then
    storage.home_recall_last = storage.home_recall_last or {}
    storage.home_recall_last[cid] = rec
    storage.home_recall[cid] = nil
  end
end

return M
