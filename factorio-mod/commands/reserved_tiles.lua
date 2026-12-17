-- Reserved tiles: ground a later build must find free (a block's join tile a later route
-- arrives at, a site a build waits for). factorio-ai's route planning reads them (`all`) and
-- treats a reserved tile as blocked unless it is that route's own start or destination; the
-- pole route search (commands/pole_route.lua) keeps off them too, but a prepared pole place
-- (owner prefix M.POLE_SITE) a pole may take.
--
-- storage.reserved_tiles = {["x:y"] = owner} (whole tiles, "floor(x):floor(y)").
-- /fac_reserve_tiles <owner> add x1 y1 [x2 y2 ...] -- reserve (every pair checked
--   first; a tile reserved by another owner stays theirs: listed in "taken");
-- /fac_reserve_tiles <owner> remove -- release every tile of the owner;
-- /fac_reserve_tiles <owner> list -- the owner's tiles;
-- /fac_reserve_tiles <any> all -- every reserved tile, of any owner.
-- Replies {owner, tiles = n (the owner's count), taken = ["x:y", ...], holders = {owner = n}
-- (add only: whose tiles the taken ones are, so a refused reservation names who holds them),
-- at = [[x, y], ...] (tile centres; list / all only), by = [owner, ...] (all only: each tile's
-- owner, in at's order)} or {error}. No game state is
-- touched.
local u = require("commands.init")

local M = {}

local function key(x, y)
  return math.floor(x) .. ":" .. math.floor(y)
end

-- The owner prefix of a build's prepared pole places (factorio-ai: the power plant's places
-- between its generators, P15): kept off by every route, offered to the network's poles.
M.POLE_SITE = "pole-site:"

-- Whether whole tile (tx, ty) is reserved (by any owner) -- one look-up, for a search
-- that checks each tile once (commands/pole_route.lua caches it).
function M.reserved_at(tx, ty)
  local book = storage.reserved_tiles
  return book ~= nil and book[key(tx, ty)] ~= nil
end

-- Whether whole tile (tx, ty) is reserved against a pole: reserved by any owner but a
-- prepared pole place (M.POLE_SITE), which the network's pole may take.
function M.bars_pole(tx, ty)
  local book = storage.reserved_tiles
  local owner = book and book[key(tx, ty)]
  return owner ~= nil and owner:sub(1, #M.POLE_SITE) ~= M.POLE_SITE
end

-- The reserved whole tiles as a lookup {[x] = {[y] = true}} (integers), or nil when
-- none is reserved -- built once per route search, so the search's tile checks make no
-- strings.
function M.lookup()
  local book = storage.reserved_tiles
  if not book or next(book) == nil then
    return nil
  end
  local res = {}
  for k in pairs(book) do
    local x, y = k:match("^(-?%d+):(-?%d+)$")
    x, y = tonumber(x), tonumber(y)
    if x and y then
      res[x] = res[x] or {}
      res[x][y] = true
    end
  end
  return res
end

-- The centres of the book's tiles whose owner `keep` accepts, and their owners (same order).
local function centres(book, keep)
  local at, by = {}, {}
  for k, o in pairs(book) do
    local x, y = k:match("^(-?%d+):(-?%d+)$")
    if x and keep(o) then
      at[#at + 1] = { tonumber(x) + 0.5, tonumber(y) + 0.5 }
      by[#by + 1] = o
    end
  end
  return at, by
end

-- The add's tiles ("x:y" keys) from its words (x y pairs from the third word on); nil and
-- the error when the words are no such pairs.
local function add_keys(words)
  if #words < 4 or (#words - 2) % 2 ~= 0 then
    return nil, "add needs x y pairs"
  end
  local keys = {}
  for i = 3, #words, 2 do
    local x, y = tonumber(words[i]), tonumber(words[i + 1])
    if not (x and y) then
      return nil, "bad tile " .. words[i] .. " " .. words[i + 1]
    end
    keys[#keys + 1] = key(x, y)
  end
  return keys
end

-- The `keys` booked for `owner` where free or its own; the ones another owner holds are
-- left and returned (taken) with how many each holder has of them (holders).
local function add_tiles(book, owner, keys)
  local taken, holders = {}, {}
  for _, k in ipairs(keys) do
    if book[k] and book[k] ~= owner then
      taken[#taken + 1] = k
      holders[book[k]] = (holders[book[k]] or 0) + 1
    else
      book[k] = owner
    end
  end
  return taken, holders
end

-- How many tiles of the book `owner` holds.
local function count_of(book, owner)
  local n = 0
  for _, o in pairs(book) do
    if o == owner then
      n = n + 1
    end
  end
  return n
end

-- The reply of one operation on the book: {taken, holders, at, by} (an unused one nil or
-- empty), or nil and the error.
local function run_op(book, owner, op, words)
  if op == "add" then
    local keys, err = add_keys(words)
    if not keys then
      return nil, err
    end
    local taken, holders = add_tiles(book, owner, keys)
    return { taken = taken, holders = holders }
  end
  if op == "remove" then
    for k, o in pairs(book) do
      if o == owner then
        book[k] = nil
      end
    end
    return { taken = {}, holders = {} }
  end
  if op == "list" then
    local at = centres(book, function(o)
      return o == owner
    end)
    return { taken = {}, holders = {}, at = at }
  end
  local at, by = centres(book, function()
    return true
  end)
  return { taken = {}, holders = {}, at = at, by = by }
end

local OPS = { add = true, remove = true, list = true, all = true }

commands.add_command("fac_reserve_tiles", nil, function(cmd)
  u.safe_command(function()
    local words = {}
    for w in (cmd.parameter or ""):gmatch("%S+") do
      words[#words + 1] = w
    end
    local owner, op = words[1], words[2]
    if not owner or not OPS[op] then
      u.json_response({ error = "usage: <owner> add|remove|list|all [x y ...]" })
      return
    end
    storage.reserved_tiles = storage.reserved_tiles or {}
    local book = storage.reserved_tiles
    local reply, err = run_op(book, owner, op, words)
    if not reply then
      u.json_response({ error = err })
      return
    end
    reply.owner, reply.tiles = owner, count_of(book, owner)
    u.json_response(reply)
  end)
end)

return M
