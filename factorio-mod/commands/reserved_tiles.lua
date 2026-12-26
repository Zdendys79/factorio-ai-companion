-- Reserved tiles: ground a later build must find free (a block's join tile a later route
-- arrives at, a site a build waits for). A search asks for them together with the keep-off
-- rectangles, less its own (commands/kept_ground.lua); a prepared pole place (is_pole_site) is
-- kept off by every route and build, but a pole may take it. This file owns the book.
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

-- The whole tile (x, y) of a book key, or nil for a key that is none.
local function tile_of(k)
  local x, y = k:match("^(-?%d+):(-?%d+)$")
  return tonumber(x), tonumber(y)
end

-- The owner prefix of a build's prepared pole places (factorio-ai: the power plant's places
-- between its generators, P15).
local POLE_SITE = "pole-site:"

-- Whether `owner` keeps prepared pole places: ground the network's own poles may take.
function M.is_pole_site(owner)
  return owner:sub(1, #POLE_SITE) == POLE_SITE
end

-- The owner the tile of (x, y) is reserved for, or nil.
function M.owner_at(x, y)
  local book = storage.reserved_tiles
  return book and book[key(x, y)]
end

-- The reserved whole tiles by owner {[owner] = {{x, y}, ...}}, those `passes(owner)` accepts
-- left out.
function M.by_owner(passes)
  local out = {}
  for k, owner in pairs(storage.reserved_tiles or {}) do
    local x, y = tile_of(k)
    if x and not passes(owner) then
      out[owner] = out[owner] or {}
      table.insert(out[owner], { x, y })
    end
  end
  return out
end

-- The centres of the book's tiles whose owner `keep` accepts, and their owners (same order).
local function centres(book, keep)
  local at, by = {}, {}
  for k, o in pairs(book) do
    local x, y = tile_of(k)
    if x and keep(o) then
      at[#at + 1] = { x + 0.5, y + 0.5 }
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
    local words = u.words(cmd.parameter)
    local owner, op = words[1], words[2]
    if not owner or not OPS[op] then
      u.error_response("usage: <owner> add|remove|list|all [x y ...]", "fac_reserve_tiles")
      return
    end
    storage.reserved_tiles = storage.reserved_tiles or {}
    local book = storage.reserved_tiles
    local reply, err = run_op(book, owner, op, words)
    if not reply then
      u.error_response(err, "fac_reserve_tiles")
      return
    end
    reply.owner, reply.tiles = owner, count_of(book, owner)
    u.json_response(reply)
  end)
end)

return M
