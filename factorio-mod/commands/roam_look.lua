-- Whether a camp's ground was seen empty (commands/roam_book.lua: a camp stays a danger until a look
-- sees it gone; factorio-ai docs/combat.md 3.7).
--
-- Why: no one look need see a camp's whole ground, and a camp judged by a part of it alone would be
-- dropped while its units stand beside.
-- What: seen_empty(rec, p, units) -- the camp record `rec` judged by a look from `p` that sees the
-- enemy units `units` (threat entries): its ground is the map chunks its spread round its centre
-- touches, each seen whole within her watch counted, adding up over looks (rec.seen); true once
-- every one was seen empty, for EMPTY_PURSUITS of its units' pursuit times from the first
-- (rec.empty_since). A unit seen in its danger, off its chunks too, starts it all afresh.
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

M.CHUNK = 32 -- the game's map chunk, in tiles: the parts of a camp's ground a look sees
M.EMPTY_PURSUITS = 1 -- pursuit times a camp's place is seen empty before it is gone

-- The keys and corners of the chunks the camp `rec`'s ground touches (its spread round its
-- centre), as {key, x1, y1} -- the chunk's top-left corner.
local function ground(rec)
  local out, r = {}, rec.spread or 0
  for cx = math.floor((rec.x - r) / M.CHUNK), math.floor((rec.x + r) / M.CHUNK) do
    for cy = math.floor((rec.y - r) / M.CHUNK), math.floor((rec.y + r) / M.CHUNK) do
      local x1, y1 = cx * M.CHUNK, cy * M.CHUNK
      local nx = math.max(x1, math.min(rec.x, x1 + M.CHUNK))
      local ny = math.max(y1, math.min(rec.y, y1 + M.CHUNK))
      if u.distance({ x = nx, y = ny }, rec) <= r then
        out[#out + 1] = { key = cx .. "," .. cy, x1 = x1, y1 = y1 }
      end
    end
  end
  return out
end

-- Whether the chunk {x1, y1} lies whole within her watch from `p`.
local function seen_whole(chunk, p)
  for _, dx in ipairs({ 0, M.CHUNK }) do
    for _, dy in ipairs({ 0, M.CHUNK }) do
      if u.distance({ x = chunk.x1 + dx, y = chunk.y1 + dy }, p) > threat.WATCH then
        return false
      end
    end
  end
  return true
end

-- Whether one of `units` (threat entries) stands in the camp `rec`'s danger: its own, drifted
-- off its ground's chunks or not.
local function occupied(rec, units)
  for _, one in ipairs(units) do
    local e = one.entity
    if e and e.valid and u.distance(e.position, rec) <= rec.radius then
      return true
    end
  end
  return false
end

function M.seen_empty(rec, p, units)
  local chunks, keys, seen_now = ground(rec), {}, {}
  for _, chunk in ipairs(chunks) do
    keys[chunk.key] = true
    if seen_whole(chunk, p) then
      seen_now[#seen_now + 1] = chunk.key
    end
  end
  if #seen_now == 0 then
    return false
  end
  if occupied(rec, units) then
    rec.empty_since, rec.seen = nil, nil
    return false
  end
  rec.seen = rec.seen or {}
  for _, key in ipairs(seen_now) do
    rec.seen[key] = true
  end
  rec.empty_since = rec.empty_since or game.tick
  for key in pairs(keys) do
    if not rec.seen[key] then
      return false
    end
  end
  return game.tick - rec.empty_since >= M.EMPTY_PURSUITS * (rec.pursue or 1)
end

return M
