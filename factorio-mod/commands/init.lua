-- AI Companion v0.9.0
local activity = require("commands.activity")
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
  local function mark(name, qs)
    if qs and qs[cid] then
      out = out or {}
      out[name] = true
    end
  end
  mark("walking", storage.walking_queues)
  mark("harvest", storage.harvest_queues)
  mark("gather", storage.gather_queues)
  mark("fuel", storage.fuel_queues)
  mark("craft", storage.craft_queues)
  mark("build", storage.build_queues)
  mark("belt", storage.belt_queues)
  mark("combat", storage.combat_queues)
  -- walk_result (2026-07-16, Zdendys's fast-giveup directive): read-AND-CLEAR --
  -- control.lua's process_walking_queues stashes "approx_arrived"/"unreachable"
  -- here the moment it gives up early on a fac_move_to()-driven walk (see that
  -- function's own giveup_enabled block). Consumed exactly ONCE, by whichever
  -- companion_queue_status(cid) call happens first after the stash is set --
  -- Factorio's single-threaded scripting model makes this safe (no concurrent
  -- callers can race on the same cid) -- so a LATER, unrelated poll never sees a
  -- stale outcome from a walk that already ended. companion.py's wait_arrive()
  -- already polls position (which carries this queues dict for free) every ~0.05s
  -- while blocked on a walk, so it will see this on its very next poll, well
  -- before it could possibly have moved on to any other walk.
  local outcome = storage.walk_last_outcome and storage.walk_last_outcome[cid]
  if outcome then
    storage.walk_last_outcome[cid] = nil
    out = out or {}
    out.walk_result = outcome.result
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
  local ok, result = pcall(helpers.table_to_json, data)
  if not ok then
    rcon.print('{"error":"JSON failed"}')
    return
  end
  local ok2, cleaned = pcall(clean_json_numbers, result)
  rcon.print(ok2 and cleaned or result)
end

-- Tick-safe logging: appends to the storage.errors ring buffer WITHOUT rcon.print (which is
-- only valid inside an active RCON command context, not from a tick handler like queues.lua).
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
-- entity that does not count as an obstacle (the walking character herself).
function M.dry_char_spot(surf, p, radius, ignore)
  local cx, cy = math.floor(p.x), math.floor(p.y)
  local r = math.ceil(radius)
  local cands = {}
  for dx = -r, r do
    for dy = -r, r do
      local c = { x = cx + dx + 0.5, y = cy + dy + 0.5 }
      local d2 = (c.x - p.x) ^ 2 + (c.y - p.y) ^ 2
      if d2 <= radius * radius then
        cands[#cands + 1] = { c = c, d2 = d2 }
      end
    end
  end
  table.sort(cands, function(a, b)
    return a.d2 < b.d2
  end)
  for _, cand in ipairs(cands) do
    local c = cand.c
    if not M.char_spot_blocked(surf, c) and not M.char_spot_taken(surf, c, ignore) then
      return c
    end
  end
  return nil
end

-- Whether an entity a character collides with stands on the box (half 0.3) round the tile
-- centre c, `ignore` left out: its collision mask shares a layer with the character's
-- (player, train, is_object -- an offshore pump on the shore has no "player" layer, a
-- train neither), the game's own rule for two colliding masks.
function M.char_spot_taken(surf, c, ignore)
  local mine = prototypes.entity["character"].collision_mask.layers
  for _, e in
    pairs(surf.find_entities_filtered({
      area = { { c.x - 0.3, c.y - 0.3 }, { c.x + 0.3, c.y + 0.3 } },
    }))
  do
    if e ~= ignore then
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

-- Contexts that report what the mod does as usual, not a fault: they are only counted
-- (storage.info_counts), never put in the error ring or the error counts.
local INFO_CONTEXTS = { walk_target_retargeted = true, walk_start_shifted = true, walk_inventory_full = true }

function M.log_error(msg, ctx)
  local key = ctx or "internal"
  if INFO_CONTEXTS[key] then
    storage.info_counts = storage.info_counts or {}
    storage.info_counts[key] = (storage.info_counts[key] or 0) + 1
    return
  end
  storage.errors = storage.errors or {}
  storage.error_counts = storage.error_counts or {}
  storage.error_counts[key] = (storage.error_counts[key] or 0) + 1 -- (all of them: the ring keeps 50)
  -- (the last 3 messages of each context: the ring is crowded out by a frequent one)
  storage.error_samples = storage.error_samples or {}
  local samples = storage.error_samples[key] or {}
  samples[#samples + 1] = { tick = game.tick, error = tostring(msg) }
  if #samples > 3 then
    table.remove(samples, 1)
  end
  storage.error_samples[key] = samples
  table.insert(storage.errors, { context = key, error = tostring(msg), tick = game.tick })
  if #storage.errors > 50 then
    table.remove(storage.errors, 1)
  end
end

-- RARE-SYMPTOM SAVE-FOR-LATER-REVIEW (2026-07-19/20, Zdendys's own decision --
-- see STATUS.md's "Rare/hard-to-reproduce symptoms" section for the full code
-- table): for a small set of low-frequency, hard-to-repro bugs, don't chase them
-- live -- instead, save the game the MOMENT detection code recognizes one
-- happening, named after the symptom's code, so Zdendys can load that exact
-- state later and inspect it visually at his own pace. `game.server_save(name)`
-- (confirmed live, 2026-07-19/20: works under this headless/RCON-driven setup,
-- completes effectively synchronously for a normal-sized save, and a slash in
-- the name genuinely creates a real subdirectory under ~/.factorio/saves/ --
-- not silently flattened/sanitized as originally suspected).
--
-- DEBOUNCED per code (not per call): a genuinely rare symptom firing twice in
-- quick succession (e.g. the SAME stall being logged on consecutive ticks by
-- more than one check) must not spam a save every single time -- one save per
-- code per RARE_SYMPTOM_SAVE_COOLDOWN_TICKS is enough to capture the state for
-- review; repeats within the cooldown window are silently skipped (returns
-- false so a caller COULD log that distinctly if it ever mattered, though no
-- current caller does).
local RARE_SYMPTOM_SAVE_COOLDOWN_TICKS = 3600 -- ~60s at 60 UPS, regardless of game.speed
-- At most this many saves per code per game: each save pauses the server, and the file of a
-- code is one (the next save replaces it), so more would only cost pauses.
local RARE_SYMPTOM_MAX_SAVES = 3
function M.rare_symptom_save(code)
  storage.rare_symptom_last_save = storage.rare_symptom_last_save or {}
  storage.rare_symptom_save_count = storage.rare_symptom_save_count or {}
  local count = storage.rare_symptom_save_count[code] or 0
  if count >= RARE_SYMPTOM_MAX_SAVES then
    return false
  end
  local last = storage.rare_symptom_last_save[code]
  if last and (game.tick - last) < RARE_SYMPTOM_SAVE_COOLDOWN_TICKS then
    return false
  end
  storage.rare_symptom_last_save[code] = game.tick
  storage.rare_symptom_save_count[code] = count + 1
  game.server_save("rare_symptoms/" .. code) -- (one file per code: the next save replaces it)
  return true
end

-- dump_context (2026-07-12, task #46): shared forensic snapshot for on-failure
-- diagnostics -- consolidates the find_entities_filtered{position,radius} + nearby-name
-- list + get_tile name pattern of the on-failure diagnostics. Returns a plain TABLE, not a
-- pre-formatted string -- callers compose their own log_error/error_response message text
-- from these fields.
-- opts (optional): {radius = <number, default 1.5>, companion = <LuaEntity to mark
-- specially in `nearby` via unit_number match>}.
function M.dump_context(surf, position, opts)
  opts = opts or {}
  local radius = opts.radius or 1.5
  local near = surf.find_entities_filtered({ position = position, radius = radius })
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

function M.error_response(msg, ctx)
  M.log_error(msg, ctx)
  -- Routed through json_response (not a hand-built string) so error replies ALSO
  -- get tick=game.tick for free, AND so a quote/backslash inside msg gets properly
  -- JSON-escaped instead of producing invalid JSON that json.loads() would choke on.
  M.json_response({ error = tostring(msg) })
end

function M.safe_command(callback)
  local ok, err = pcall(callback)
  if not ok then
    M.error_response(err)
  end
end

function M.get_companion(id)
  local c = storage.companions[id]
  if c and c.entity and c.entity.valid then
    return c
  end
  -- Record exists but the character entity is gone => the companion DIED (e.g. biters).
  -- Remember that so EVERY subsequent request can report it as dead instead of a vague
  -- "not found", letting the orchestrator/recorder react (discard/respawn) immediately.
  if c then
    storage.dead_companions = storage.dead_companions or {}
    storage.dead_companions[id] = game.tick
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
    M.error_response("Companion not found")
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
    if c.name and c.name:lower() == identifier:lower() and c.entity and c.entity.valid then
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

-- Distance-scaled approach/walk deadline: 25 ticks/tile (~3.7x the expected walk speed)
-- so a legitimately long walk is never aborted, but a companion genuinely STUCK on an
-- obstacle (standable != path-reachable) bails fast instead of hanging indefinitely.
-- floor(1800) is the minimum grace for a short/adjacent walk. Extracted 2026-07-15
-- (duplicate-code consolidation pass, Zdendys: "Jak v Py, tak v Modu!") -- this exact
-- formula was hand-copied 9 times across queues.lua/task_pool.lua before this; callers
-- just do `q.approach_deadline = u.approach_deadline(c.entity.position, target_pos)`
-- (or assign the return value to whatever deadline field they use, e.g.
-- step_away_deadline) instead of repeating the math.max/math.floor expression.
M.APPROACH_TICKS_PER_TILE = 25
function M.approach_deadline(from_pos, to_pos)
  local walk = math.floor(M.distance(from_pos, to_pos) * M.APPROACH_TICKS_PER_TILE)
  return game.tick + math.max(1800, walk)
end

-- The ticks a walk's approach deadline moves on by: the time she spent mining obstacles
-- on the way that came down (control.lua's walker, walking_queues[cid].clearing_ticks --
-- progress, not a stall; one that never comes down counts nothing). For every approach
-- whose walk is her walking queue (factorio-ai live_verify_forest_walk_2026_11_19).
function M.clearing_grace(cid)
  local q = storage.walking_queues and storage.walking_queues[cid]
  return (q and q.clearing_ticks) or 0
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

-- The 8-way walking direction from `from` toward `to`, or nil when `to` lies within
-- `dead` (default 0.5) on both axes. A walker steering onto a precise spot passes a
-- smaller `dead` (control.lua: the shifted walk start, which can lie under 0.5 away).
-- With `lateral` (control.lua: a tight waypoint) an axis counts only when `to` lies more
-- than `lateral` off on it: a goal 0.4 aside and 2 ahead is a diagonal (she squares up
-- before a gap), one 0.2 aside is straight on.
function M.get_direction(from, to, dead, lateral)
  local dx, dy = to.x - from.x, to.y - from.y
  local dz = dead or 0.5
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

-- Count a companion's hand crafts per recipe (docs/production_for_every_item.md, factorio-ai:
-- hand crafting is to be minimised -- the count per episode is its metric; /fac_item_
-- hand_crafts reads it): storage.hand_crafts = {[cid] = {[recipe] = crafts begun}}.
function M.note_hand_craft(cid, recipe, crafted)
  if not cid or not recipe or (crafted or 0) < 1 then
    return
  end
  storage.hand_crafts = storage.hand_crafts or {}
  storage.hand_crafts[cid] = storage.hand_crafts[cid] or {}
  local book = storage.hand_crafts[cid]
  book[recipe] = (book[recipe] or 0) + crafted
end

-- The "craft-item" research trigger of a tech still open (enabled, not researched), or nil.
local function open_craft_trigger(tech)
  if not tech.enabled or tech.researched then
    return nil
  end
  local rt = tech.prototype.research_trigger
  if rt and rt.type == "craft-item" then
    return rt
  end
  return nil
end

-- The item name a craft-item trigger names (an item id table or a plain name).
local function craft_trigger_item(rt)
  return type(rt.item) == "table" and (rt.item.name or rt.item[1]) or rt.item
end

-- Factorio 2.0 "craft-item" research triggers fire only when a PLAYER completes a
-- craft; a headless scripted companion's begin_crafting does NOT fire them, so a
-- crafted item that should unlock a technology (e.g. crafting a lab unlocks the
-- automation-science-pack recipe) leaves the tech enabled-but-unresearched. This
-- compensates: after the companion REALLY crafts an item (ingredients consumed via
-- begin_crafting), research any matching craft-item trigger tech whose prereqs are
-- met. NOT a cheat -- the item was genuinely produced through game mechanics; this
-- only replicates the craft event a connected player would have generated. Items
-- producible by machines (plates from furnaces) already fire their triggers normally.
function M.fire_craft_triggers(force, item_name, crafted)
  if not item_name or (crafted or 0) < 1 then
    return
  end
  for _, tech in pairs(force.technologies) do
    local rt = open_craft_trigger(tech)
    if rt and craft_trigger_item(rt) == item_name then
      -- Only THIS hand-craft counts. Do NOT read item_production_statistics: that is CUMULATIVE
      -- MACHINE output (plates from furnaces, etc.) and would complete a craft-item trigger from
      -- production the player never hand-crafted = a cheat. Machine-produced trigger items already
      -- fire their triggers via the engine; this path only replicates the on_player_crafted_item
      -- trigger the engine skips for a SCRIPTED companion craft.
      if (crafted or 0) >= (rt.count or 1) then
        tech.researched = true
        game.print(
          "[companion] crafted " .. item_name .. " -> trigger tech researched: " .. tech.name,
          M.print_color(M.COLORS.system)
        )
      end
    end
  end
end

return M
