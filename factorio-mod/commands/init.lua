-- AI Companion v0.9.0
local activity = require("commands.activity")
local faults = require("commands.faults")
local geometry = require("commands.geometry")
local M = {}

M.COLORS = {
  player = { r = 0.4, g = 0.8, b = 1 },
  orchestrator = { r = 0.3, g = 1, b = 0.3 },
  system = { r = 1, g = 0.5, b = 0 },
  error = { r = 1, g = 0, b = 0 },
}

M.COMPANION_COLORS = {
  { r = 1, g = 0.6, b = 0.2 },
  { r = 0.8, g = 0.4, b = 1 },
  { r = 1, g = 1, b = 0.3 },
  { r = 0.4, g = 1, b = 0.8 },
  { r = 1, g = 0.4, b = 0.6 },
  { r = 0.6, g = 0.8, b = 1 },
  { r = 1, g = 0.8, b = 0.4 },
  { r = 0.7, g = 1, b = 0.5 },
}

M.dir_map = {
  -- Simple 0-3 convention (MCP tools API)
  [0] = defines.direction.north,
  [1] = defines.direction.east,
  [2] = defines.direction.south,
  [3] = defines.direction.west,
  -- Factorio native 16-direction values (aliases)
  [4] = defines.direction.east,
  [8] = defines.direction.south,
  [12] = defines.direction.west,
}

function M.print_color(c)
  return { color = c }
end

function M.get_companion_color(id)
  return M.COMPANION_COLORS[((id - 1) % #M.COMPANION_COLORS) + 1]
end

-- Same idea as the tick=game.tick trick below, one step further (2026-07-05, Zdendys: RCON
-- is request/response only, a mod can never push a message on its own -- but that just means
-- whichever command Python happens to send next can carry the completion status of OTHER
-- in-flight async jobs for free, instead of needing a DEDICATED status poll for each one).
-- Returns nil (not an empty table) when nothing is in flight -- Lua can't tell an empty table
-- apart from an empty array, so helpers.table_to_json could encode `{}` as JSON `[]`, which a
-- Python `.get("queues", {}).get(...)` would then crash on (list has no .get). Only ever
-- attaching a genuinely non-empty table sidesteps that ambiguity entirely.
function M.companion_queue_status(cid)
  if not cid then
    return nil
  end
  local out = nil
  local function mark(name, entries)
    if entries and entries[cid] then
      out = out or {}
      out[name] = true
    end
  end
  for _, job in ipairs(activity.JOB_BOOKS) do
    mark(job.name, storage[job.book])
  end
  mark("craft", storage.craft_queues) -- (she crafts beside any job: no job book)
  -- walk_result, walk_why: how and why the controller's own walk was given up ("approx_arrived" /
  -- "unreachable", or "taken" by a walk of the mod's own: walk_end.lua; "moved": a queued walk's goal
  -- moved off a danger when it started, move.lua) and the danger's place where one took it (walk_flees),
  -- in every reply until its next walk is asked for (walk_end.forget_outcome): whichever reader polls first.
  local outcome = storage.walk_last_outcome and storage.walk_last_outcome[cid]
  if outcome then
    out = out or {}
    out.walk_result, out.walk_why, out.walk_flees = outcome.result, outcome.why, outcome.flees
  end
  return out
end

-- tick=game.tick is injected into EVERY response (unless the caller already set
-- one) so Python-side callers get the current tick for free on any command that
-- already returns JSON, instead of needing a SEPARATE RCON round-trip just to
-- read game.tick (2026-07-04, Zdendys: avoid the redundant query the BC recorder
-- was making after every action).
-- Optional `cid` (2026-07-05): when a caller passes the companion id, ANY response also
-- carries `queues` (which async job types are still in flight for that companion), unless
-- the caller already set data.queues itself. `cid` is a NEW, backward-compatible optional
-- 2nd parameter -- every one of the ~120 existing single-arg call sites still works
-- unchanged (Lua gives an unpassed parameter `nil`, not an arity error).
-- Factorio's helpers.table_to_json serializes every float with FULL round-trip binary
-- precision (2026-07-11, Zdendys live-caught: a position of -34.2 came back as
-- "-34.2000000000000028421709430404007434844970703125") -- confirmed this happens for
-- ANY non-power-of-2 fraction regardless of pre-rounding the Lua number first (a rounded
-- value is still an inexact binary double, so the encoder still prints its exact decimal
-- expansion). The underlying VALUE is correct either way (Python's json.loads parses both
-- forms to the identical float), so this is purely a log/RCON-payload verbosity problem,
-- not a data-correctness one -- but tile-grid positions never need more than a few decimal
-- digits, so cleaning this up is a pure readability win. Scans the ENCODED JSON string
-- char-by-char, tracking quoted-string boundaries (handling backslash-escapes) so a
-- number-looking substring INSIDE a string value (e.g. an error message that embeds
-- "best_d=45.6789012345", or a tile-key string like "-75.5,23.5") is never touched --
-- only reformats genuine bare numeric tokens. Live-tested against exactly these cases
-- before shipping (embedded numbers in error strings, escaped quotes, array-of-strings
-- blacklist responses) to confirm no corruption.
local function clean_json_numbers(raw)
  local out = {}
  local i = 1
  local len = #raw
  while i <= len do
    local c = raw:sub(i, i)
    if c == '"' then
      local j = i + 1
      while j <= len do
        local cj = raw:sub(j, j)
        if cj == "\\" then
          j = j + 2
        elseif cj == '"' then
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = raw:sub(i, j)
      i = j + 1
    else
      local numstr = raw:match("^%-?%d+%.%d+", i)
      if numstr then
        out[#out + 1] = string.format("%.4g", tonumber(numstr))
        i = i + #numstr
      else
        out[#out + 1] = c
        i = i + 1
      end
    end
  end
  return table.concat(out)
end

function M.json_response(data, cid)
  if data.tick == nil then
    data.tick = game.tick
  end
  if cid and data.queues == nil then
    local qs = M.companion_queue_status(cid)
    if qs then
      data.queues = qs
    end
  end
  -- her busy / idle tick counters (commands/activity.lua), free on every reply that names
  -- her -- Python splits a cycle's game ticks by them
  if cid and data.activity == nil then
    data.activity = activity.counters(cid)
  end
  local ok, result = M.guarded("json_response", helpers.table_to_json, data)
  if not ok then
    rcon.print(helpers.table_to_json({ error = "JSON failed: " .. result, tick = data.tick }))
    return
  end
  local clean, cleaned = M.guarded("json_numbers", clean_json_numbers, result)
  rcon.print(clean and cleaned or result) -- (not cleaned: the reply sent as made)
end

-- Whether a character standing at p (box half-size `half`, default 0.3: her collision box
-- 0.2 plus a margin) would overlap a tile that blocks characters (the "player" collision
-- layer: water, out-of-map). Her own movement is transition-aware and lets her partly
-- into a shore tile; the pathfinder is not, and then finds no path from there (live
-- RARE-WALK-01, factorio-ai: ~400k ticks on the plant's shore). The one shared check for
-- walk starts, walk targets and build approach / step-away spots.
function M.char_spot_blocked(surf, p, half)
  local h = half or 0.3
  return surf.count_tiles_filtered({
    area = { { p.x - h, p.y - h }, { p.x + h, p.y + h } },
    collision_mask = "player",
  }) > 0
end

-- The nearest free spot for a character within `radius` of p that is a dry tile centre
-- (her box then lies inside one tile), or nil. Every tile centre within the radius is
-- tried, nearest first: the engine's find_non_colliding_position is transition-aware and
-- answers a shore WATER tile's centre as free, and one answer rejected as wet left the
-- dry tile beside it unused (a walk from a lake shore then had no start). `ignore`: an
-- entity that does not count as an obstacle (the walking character herself); `accept`: a
-- further test of a candidate (commands/stand_spot.lua: no belt, no rail), nil for none.
function M.dry_char_spot(surf, p, radius, ignore, accept)
  for _, c in ipairs(geometry.tiles_round(p, radius)) do
    if
      not M.char_spot_blocked(surf, c)
      and not M.char_spot_taken(surf, c, ignore)
      and (accept == nil or accept(c))
    then
      return c
    end
  end
  return nil
end

-- Whether an entity a character collides with stands on the box (half-size `half`, default 0.3: her
-- box 0.2 plus a margin) round c, `ignore` left out: its collision mask shares a layer with the character's
-- (player, train, is_object -- an offshore pump on the shore has no "player" layer, a
-- train neither), the game's own rule for two colliding masks. `for_good`: only by what stays there --
-- another character moves on.
function M.char_spot_taken(surf, c, ignore, half, for_good)
  local h = half or 0.3
  local mine = prototypes.entity["character"].collision_mask.layers
  for _, e in
    pairs(surf.find_entities_filtered({
      area = { { c.x - h, c.y - h }, { c.x + h, c.y + h } },
    }))
  do
    if e ~= ignore and not (for_good and e.type == "character") then
      local mask = e.prototype.collision_mask
      for layer in pairs(mask and mask.layers or {}) do
        if mine[layer] then
          return true
        end
      end
    end
  end
  return false
end

-- Whether the centre of the tile a character `e` stands on is taken by an entity she collides
-- with (char_spot_taken, herself left out): squeezed into a gap between two entities her box
-- fits, yet the pathfinder answers NO PATH from there (walk_path.walk_start).
function M.own_tile_taken(e)
  local p = e.position
  return M.char_spot_taken(e.surface, { x = math.floor(p.x) + 0.5, y = math.floor(p.y) + 0.5 }, e)
end

-- The errors and faults told and counted, the guards, the rare-symptom saves (commands/faults.lua).
M.log_error, M.fault, M.guarded = faults.log_error, faults.fault, faults.guarded
M.rare_symptom_save = faults.rare_symptom_save

-- dump_context (2026-07-12, task #46): shared forensic snapshot for on-failure
-- diagnostics -- consolidates the find_entities_filtered{position,radius} + nearby-name
-- list + get_tile name pattern of the on-failure diagnostics. Returns a plain TABLE, not a
-- pre-formatted string -- callers compose their own log_error/error_response message text
-- from these fields.
-- opts (optional): {radius = <number, default 1.5: entities whose CENTRE lies within it>,
-- area = <BoundingBox: entities whose box overlaps it, in place of the radius>, companion =
-- <LuaEntity to mark specially in `nearby` via unit_number match>}.
function M.dump_context(surf, position, opts)
  opts = opts or {}
  local near = opts.area and surf.find_entities_filtered({ area = opts.area })
    or surf.find_entities_filtered({ position = position, radius = opts.radius or 1.5 })
  local nearby = {}
  for _, e in ipairs(near) do
    local mark = (opts.companion and e.unit_number == opts.companion.unit_number) and "(COMPANION)" or ""
    nearby[#nearby + 1] = e.name .. mark
  end
  local tile = surf.get_tile(math.floor(position.x), math.floor(position.y))
  return {
    tile = tile and tile.name or "?",
    nearby = nearby,
    companion_pos = opts.companion and opts.companion.position or nil,
  }
end

-- The answer to a command that went wrong, told as an error too (`ctx`, default "command"): the caller of
-- it may drop its reply. A lookup that found nothing is no error: json_response.
function M.error_response(msg, ctx)
  M.log_error(msg, ctx or "command")
  -- Routed through json_response (not a hand-built string) so error replies ALSO
  -- get tick=game.tick for free, AND so a quote/backslash inside msg gets properly
  -- JSON-escaped instead of producing invalid JSON that json.loads() would choke on.
  M.json_response({ error = tostring(msg) })
end

-- The body of every command: a crash of it is a code fault with its stack, answered as an error.
-- @return boolean whether it ran to its end
function M.safe_command(callback)
  local ok, err = M.guarded("command", callback)
  if not ok then
    M.json_response({ error = err })
  end
  return ok
end

-- The table a command's JSON `text` holds, or nil once the caller was answered what is wrong with it.
-- @param ctx string whose command it is, for the error's line
function M.json_param(text, ctx)
  local ok, value = faults.try(ctx, "bad json: reading it", helpers.json_to_table, text or "")
  if not ok then
    M.json_response({ error = "bad json: " .. value })
    return nil
  end
  if type(value) ~= "table" then
    M.error_response("bad json: no table in " .. tostring(text):sub(1, 80), ctx)
    return nil
  end
  return value
end

-- The living, valid entity of companion `cid`, nil else: a read that changes nothing (get_companion
-- books a death).
function M.body(cid)
  local c = storage.companions and storage.companions[cid]
  return c and c.entity and c.entity.valid and c.entity or nil
end

function M.get_companion(id)
  local c = storage.companions[id]
  if M.body(id) then
    return c
  end
  -- Record exists but the character entity is gone => the companion DIED (e.g. biters).
  -- Remember that so EVERY subsequent request can report it as dead instead of a vague
  -- "not found", letting the orchestrator/recorder react (discard/respawn) immediately.
  if c then
    storage.dead_companions = storage.dead_companions or {}
    -- (her death's record when the game told it -- commands/combat_log.lua -- else its tick)
    storage.dead_companions[id] = storage.dead_companions[id] or { tick = game.tick }
  end
  return nil
end

-- Death-aware failure response: if the requested (or any known) companion has died, say so
-- explicitly on EVERY request; otherwise fall back to the generic not-found message.
function M.not_found(identifier)
  local dc = storage.dead_companions or {}
  local id = tonumber(identifier)
  if id and dc[id] then
    M.error_response("companion #" .. id .. " is dead", "dead")
  elseif next(dc) then
    local ids = {}
    for k in pairs(dc) do
      ids[#ids + 1] = "#" .. k
    end
    M.error_response("companion " .. table.concat(ids, ",") .. " is dead", "dead")
  else
    M.error_response("Companion not found", "companion_not_found")
  end
end

function M.find_companion(identifier)
  local id = tonumber(identifier)
  if id then
    local c = M.get_companion(id)
    if c then
      return id, c
    end
  end
  for cid, c in pairs(storage.companions) do
    if identifier and c.name and c.name:lower() == identifier:lower() and c.entity and c.entity.valid then
      return cid, c
    end
  end
  return nil, nil
end

function M.get_companion_display(id)
  local c = storage.companions[id]
  return c and c.name and (c.name .. "(#" .. id .. ")") or ("#" .. id)
end

function M.parse_args(pattern, args)
  return args and { args:match(pattern) } or {}
end

-- Whether `p` is a point of two finite numbers (no NaN, no infinity).
function M.finite_point(p)
  local x, y = p and p.x, p and p.y
  return type(x) == "number" and type(y) == "number" and x == x and y == y
    and math.abs(x) ~= math.huge and math.abs(y) ~= math.huge
end

-- The words of a command parameter (nil: none).
function M.words(param)
  local w = {}
  for x in (param or ""):gmatch("%S+") do
    w[#w + 1] = x
  end
  return w
end

function M.distance(a, b)
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- The eight sides of a point, as steps {dx, dy}, clockwise from east -- read only; whoever ranks
-- them takes the first of equals, so the order is part of the choice.
M.SIDES = {
  { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 },
}

-- The direction (dx, dy) turned by `angle` radians (clockwise on the map: y grows southward).
function M.turned(dx, dy, angle)
  local cosine, sine = math.cos(angle), math.sin(angle)
  return dx * cosine - dy * sine, dx * sine + dy * cosine
end

-- The point `off` tiles from `from` towards `to` (`from` itself when they coincide).
function M.toward(from, to, off)
  local dx, dy = geometry.unit(to.x - from.x, to.y - from.y)
  return { x = from.x + dx * off, y = from.y + dy * off }
end

-- Distance-scaled approach/walk deadline: 25 ticks/tile (~3.7x the expected walk speed)
-- so a legitimately long walk is never aborted, but a companion genuinely STUCK on an
-- obstacle (standable != path-reachable) bails fast instead of hanging indefinitely.
-- floor(1800) is the minimum grace for a short/adjacent walk. Extracted 2026-07-15
-- (duplicate-code consolidation pass, Zdendys: "Jak v Py, tak v Modu!") -- this exact
-- formula was hand-copied 9 times across queues.lua/task_pool.lua before this; callers
-- just do `q.approach_deadline = u.approach_deadline(c.entity.position, target_pos)`
-- (or assign the return value to whatever deadline field they use, e.g.
-- step_away_deadline) instead of repeating the math.max/math.floor expression. `length`: the
-- planned walk's length where it is no straight line (a way round: walk.lua's way_length).
M.APPROACH_TICKS_PER_TILE = 25
-- Tiles from a walking queue's goal within which she has arrived (walk_tick.lua).
M.ARRIVE = 2
function M.approach_deadline(from_pos, to_pos, length)
  local walk = math.floor((length or M.distance(from_pos, to_pos)) * M.APPROACH_TICKS_PER_TILE)
  return game.tick + math.max(1800, walk)
end

-- The ticks her walk's approach deadline moves on by, the same for every job that waits for a walk
-- of hers: the time she spent mining obstacles on the way that came down (walk_clearing.lua:
-- clearing_ticks -- progress, not a stall; one that never comes down counts nothing) and what the
-- real routes of its legs are longer than the straight way the deadline was set by (walk_path.lua:
-- route_ticks).
function M.walk_grace(cid)
  local q = storage.walking_queues and storage.walking_queues[cid]
  return q and (q.clearing_ticks or 0) + (q.route_ticks or 0) or 0
end

-- the 8-way direction by the signs of a step on x and y (get_direction's `lateral`)
local DIR_BY_SIGNS = {
  ["1,0"] = defines.direction.east,
  ["1,1"] = defines.direction.southeast,
  ["0,1"] = defines.direction.south,
  ["-1,1"] = defines.direction.southwest,
  ["-1,0"] = defines.direction.west,
  ["-1,-1"] = defines.direction.northwest,
  ["0,-1"] = defines.direction.north,
  ["1,-1"] = defines.direction.northeast,
}

-- The 8-way direction sectors by angle (degrees clockwise from east, y down): {from, to, dir}.
local DIR_SECTORS = {
  { 337.5, 22.5, defines.direction.east },
  { 22.5, 67.5, defines.direction.southeast },
  { 67.5, 112.5, defines.direction.south },
  { 112.5, 157.5, defines.direction.southwest },
  { 157.5, 202.5, defines.direction.west },
  { 202.5, 247.5, defines.direction.northwest },
  { 247.5, 292.5, defines.direction.north },
  { 292.5, 337.5, defines.direction.northeast },
}

-- The direction by the axes on which the offset exceeds `lateral` (nil when on neither).
local function lateral_direction(dx, dy, lateral)
  local sx = math.abs(dx) > lateral and (dx > 0 and 1 or -1) or 0
  local sy = math.abs(dy) > lateral and (dy > 0 and 1 or -1) or 0
  return DIR_BY_SIGNS[sx .. "," .. sy]
end

-- The 8-way direction of the offset's angle.
local function angle_direction(dx, dy)
  local deg = math.atan2(dy, dx) * 180 / math.pi
  if deg < 0 then
    deg = deg + 360
  end
  for _, d in ipairs(DIR_SECTORS) do
    if d[1] > d[2] then
      if deg >= d[1] or deg < d[2] then
        return d[3]
      end
    elseif deg >= d[1] and deg < d[2] then
      return d[3]
    end
  end
  return defines.direction.east
end

-- The walker's dead zone: she stops once her goal lies within it on both axes -- anywhere in
-- the goal's tile, up to 0.71 from its centre (stand_spot.serves).
M.WALK_DEAD = 0.5
-- The ticks between two steerings of a walk (control.lua's on_nth_tick(5)): she covers this many
-- ticks of her running speed before her direction is looked at again (stand_spot.serves).
M.WALK_UPDATE_TICKS = 5

-- The 8-way walking direction from `from` toward `to`, or nil when `to` lies within
-- `dead` (default WALK_DEAD) on both axes. A walker steering onto a precise spot passes a
-- smaller `dead` (walk_waypoints.lua: the shifted walk start, which can lie under 0.5 away).
-- With `lateral` (walk_waypoints.lua: a tight waypoint) an axis counts only when `to` lies more
-- than `lateral` off on it: a goal 0.4 aside and 2 ahead is a diagonal (she squares up
-- before a gap), one 0.2 aside is straight on.
function M.get_direction(from, to, dead, lateral)
  local dx, dy = to.x - from.x, to.y - from.y
  local dz = dead or M.WALK_DEAD
  if math.abs(dx) < dz and math.abs(dy) < dz then
    return nil
  end
  if lateral then
    local d = lateral_direction(dx, dy, lateral)
    if d then
      return d
    end
  end
  return angle_direction(dx, dy)
end

function M.render_label(entity, text, color)
  if not rendering then
    return nil
  end
  return rendering.draw_text({
    text = text,
    surface = entity.surface,
    target = entity,
    target_offset = { 0, -2.5 },
    color = color,
    scale = 1.5,
    alignment = "center",
    use_rich_text = false,
  })
end

return M
