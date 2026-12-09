-- The keep-off register (/fac_keep_off): rectangles of tile centres, by owner, that no
-- pole route (pole_route.lua) and no pipeline (pathfind.lua) may take -- the tiles Python
-- plans for later parts.
-- /fac_keep_off <owner> add x1 y1 x2 y2 | remove | list; /fac_keep_off clear
--   (owner not "clear"; an identical rectangle is added once) -> {owner, rects} or
--   {cleared} or {error}
local u = require("commands.init")

local M = {}

-- Every rectangle of the register, of all owners.
function M.rects()
  local out = {}
  for _, rects in pairs(storage.keep_off or {}) do
    for _, r in ipairs(rects) do
      out[#out + 1] = r
    end
  end
  return out
end

-- The rectangle of the words w[3..6] added for `owner` (once); an error, or nil.
local function add_rect(owner, w)
  local r = { tonumber(w[3]), tonumber(w[4]), tonumber(w[5]), tonumber(w[6]) }
  if not (r[1] and r[2] and r[3] and r[4]) then
    return "add needs x1 y1 x2 y2"
  end
  r = { math.min(r[1], r[3]), math.min(r[2], r[4]), math.max(r[1], r[3]), math.max(r[2], r[4]) }
  storage.keep_off[owner] = storage.keep_off[owner] or {}
  for _, o in ipairs(storage.keep_off[owner]) do
    if o[1] == r[1] and o[2] == r[2] and o[3] == r[3] and o[4] == r[4] then
      return nil
    end
  end
  table.insert(storage.keep_off[owner], r)
  return nil
end

commands.add_command("fac_keep_off", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    storage.keep_off = storage.keep_off or {}
    if w[1] == "clear" and w[2] == nil then
      storage.keep_off = {}
      u.json_response({ cleared = true })
      return
    end
    local owner, op = w[1], w[2]
    if not owner or owner == "clear" or not (op == "add" or op == "remove" or op == "list") then
      u.json_response({ error = "usage: <owner> add x1 y1 x2 y2 | remove | list; clear" })
      return
    end
    if op == "add" then
      local err = add_rect(owner, w)
      if err then
        u.json_response({ error = err })
        return
      end
    elseif op == "remove" then
      storage.keep_off[owner] = nil
    end
    u.json_response({ owner = owner, rects = storage.keep_off[owner] or {} })
  end)
end)

return M
