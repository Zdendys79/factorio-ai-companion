-- The fuel upkeep scan's first half (commands/upkeep.lua, its module header has the
-- rules): every player burner of her surface judged -- its fuel, what feeds it -- and the
-- fuel chests she supplies judged; the result is the list of needs the upkeep makes its
-- tasks from. The whole surface, not a radius round her (factorio-ai P4, rule C: the
-- upkeep is the mod's alone -- the controller fuels nothing, so a burner beyond a radius
-- would be nobody's); the task pool ranks a far need below a near one. A burner another
-- companion's upkeep task already serves is left to her. Kept apart from upkeep.lua so
-- each file has one job; the upkeep's settings come in as `cfg` (the upkeep module
-- itself).
local u = require("commands.init")
local base_map = require("commands.base_map")
local task_book = require("commands.task_book")
local F = require("commands.upkeep_feeds")
local N = require("commands.upkeep_need")
local Chests = require("commands.upkeep_chests")
local Logs = require("commands.upkeep_logs")
local hold_refusal = require("commands.task_pool_hold_refusal")
local pos_key = require("commands.map_keys").pos_key

local M = {}

local log_once = Logs.log_once
local UNDERFED_LOG_TICKS = N.UNDERFED_LOG_TICKS
-- (an inserter only with a burner: a burner inserter -- electric ones have none)
local BURNER_TYPES = { "furnace", "mining-drill", "boiler", "inserter" }
-- a filling mark older than this is dropped (its burner gone or left alone)
local FILLING_KEEP_TICKS = 36000
-- the burners judged at one scan beside the plant's boilers (judged at every scan, P15):
-- the rest in turn, by a cursor, so a scan's reads stay bounded on a large base
M.BURNERS_PER_SCAN = 150

-- Whether the burner `e` keeps the hand rescue of a dry supply line: a burner drill standing
-- on its resource, until the electric mining drill is researched (factorio-ai P4, Zdendys's
-- answer 8b). From that research on, Python's electric replacement answers a dry burner line
-- (P5, P12), and no burner a belt leads to is fed by hand again -- a boiler neither (P4: its
-- line's supply is repaired; a boiler's side fuel chest is filled, P15).
local function keeps_production(e)
  if e.type ~= "mining-drill" then
    return false
  end
  local target = e.mining_target
  if not (target ~= nil and target.valid) then
    return false
  end
  local recipe = e.force.recipes["electric-mining-drill"]
  return not (recipe and recipe.enabled)
end

-- A burner whose supply line delivers nothing: {[key] = {first, last judged ticks,
-- path: "line" / "chest"}}; the records of burners that left the scan dropped (`period`:
-- the ticks between two judgements of one burner).
local function down_book(cid, period)
  storage.upkeep.down = storage.upkeep.down or {}
  storage.upkeep.down[cid] = storage.upkeep.down[cid] or {}
  local down = storage.upkeep.down[cid]
  for k, d in pairs(down) do
    if game.tick - d.last > period * 3 then
      down[k] = nil
    end -- left the scan
  end
  return down
end

-- The burners filled less than full (module header of upkeep.lua), stale marks dropped.
local function filling_book(cid)
  storage.upkeep.filling = storage.upkeep.filling or {}
  storage.upkeep.filling[cid] = storage.upkeep.filling[cid] or {}
  local fill = storage.upkeep.filling[cid]
  for k, tick in pairs(fill) do
    if game.tick - tick > FILLING_KEEP_TICKS then
      fill[k] = nil
    end
  end
  return fill
end

-- What feeds the burners whose fuel is not urgent (module header of upkeep.lua), the
-- records older than FEEDS_RECHECK_TICKS dropped.
local function feeds_book(cfg, cid)
  storage.upkeep.feeds_seen = storage.upkeep.feeds_seen or {}
  storage.upkeep.feeds_seen[cid] = storage.upkeep.feeds_seen[cid] or {}
  local seen_feeds = storage.upkeep.feeds_seen[cid]
  for k, v in pairs(seen_feeds) do
    if game.tick - (v.tick or 0) >= cfg.FEEDS_RECHECK_TICKS then
      seen_feeds[k] = nil
    end
  end
  return seen_feeds
end

-- A need of the burner `e` into the scan's list (nil: none).
local function add(s, need, e)
  local danger = need and hold_refusal.place_danger(s.si, e.position)
  if danger then -- (P4: no fuel walk into a danger -- as upkeep_feed's furnaces; the clearing frees it)
    local key = pos_key(e.position)
    log_once("underfed", s.cid, key .. "|danger", UNDERFED_LOG_TICKS,
      string.format("upkeep: the %s at %s is not fuelled: it lies in %s", e.name, key, danger))
    return
  end
  if need then
    N.plant_first(need, e.type == "boiler")
    need.e, need.key = e, pos_key(e.position)
    need.dist = u.distance(s.pos, e.position)
    s.needs[#s.needs + 1] = need
  end
end

-- The fuel fills an active task of hers still has to do ([{entity, x, y}]): a build
-- plan's fills come after all its pieces, so a burner it placed already stands, burner
-- and maybe fed with ore, before its fill -- the plan fuels it; served by hand first, its
-- slot would hold her wood and take none of the plan's coal.
local function pending_fuel_fills(cid)
  local fills = {}
  for _, t in task_book.open_of(cid) do
    for i = t.cursor or 1, #(t.steps or {}) do
      local step = t.steps[i]
      local item = step.type == "insert" and step.x and prototypes.item[step.item or ""]
      if item and (item.fuel_value or 0) > 0 then
        fills[#fills + 1] = { entity = step.entity, x = step.x, y = step.y }
      end
    end
  end
  return fills
end

-- Whether a fill of `fills` (pending_fuel_fills) is the burner's own: its entity at its place.
local function fill_pending(fills, e)
  for _, f in ipairs(fills) do
    if f.entity == e.name and u.distance(f, e.position) < 1 then
      return true
    end
  end
  return false
end

-- The keys another companion's open upkeep tasks serve (storage.upkeep.tasks of the
-- others): those burners and chests are hers, not a second walk.
local function served_by_others(cid)
  local keys = {}
  for other, mine in pairs(storage.upkeep.tasks or {}) do
    if other ~= cid then
      for key, task_id in pairs(mine) do
        local t = storage.tasks[task_id]
        if t and t.status == "active" then
          keys[key] = true
        end
      end
    end
  end
  return keys
end

-- Whether the burner is held off after its task failed (upkeep.lua prune), or another
-- companion's upkeep task serves it.
local function is_off(s, e)
  local key = pos_key(e.position)
  if s.others[key] then
    return true
  end
  return s.off[key] ~= nil and game.tick < s.off[key].until_tick
end

-- Whether the burner's supply (path: its "line" or its fuel "chest") was down at this
-- judgement and the one before (s.period apart; a record older than that, or of the
-- other path, starts afresh -- review: a burner flipping between paths).
local function down_twice(s, key, path)
  local down, period = s.down, s.period
  local d = down[key]
  if not d or d.path ~= path or game.tick - d.last > period * 3 / 2 then
    down[key] = { first = game.tick, last = game.tick, path = path }
    return false
  end
  d.last = game.tick
  return game.tick - d.first >= period
end

local function need_of(s, e)
  return s.cfg.burner_need(e, s.fill[pos_key(e.position)] ~= nil)
end

-- A burner inserter's need (live: one that picks up a fuel feeds itself from what it
-- carries and keeps ~1 item -- the 4-item rule of the other burners would flag it
-- forever; a fully drained one never restarts by itself, even with coal at its
-- pickup): a self-fed one is left alone until it stands without fuel at two scans in
-- a row, then served by hand (named underfed); any other one (it moves ore, plates or
-- nothing) has no fuel feed -- served by its fuel time like an unfed burner.
local function inserter_need(s, e)
  local key = pos_key(e.position)
  if not F.inserter_self_fed(e) then
    if not is_off(s, e) then
      add(s, need_of(s, e), e)
    end
  elseif e.status ~= defines.entity_status.no_fuel then
    s.down[key] = nil
  elseif not is_off(s, e) and down_twice(s, key, "self") then
    local need = need_of(s, e)
    if need then
      log_once(
        "underfed",
        s.cid,
        key,
        UNDERFED_LOG_TICKS,
        string.format(
          "[UNDERFED] %s at %s: it carries fuel yet stands without "
            .. "fuel (drained -- it never restarts by itself) -- served "
            .. "by hand",
          e.name,
          key
        )
      )
    end
    add(s, need, e)
  end
end

-- A burner fed by a supply line of its own: its supply line feeds it while one of its
-- sources supplies (the insertion limit keeps only a few items in it -- a boiler's
-- ~12 s); down at two scans in a row (a sparse belt's inserter waits now and then), it
-- is hers like an unfed one, named underfed
-- (a line delivering nothing while the burner still has LINE_DRY_S of fuel is a
-- slow line, not a dead one -- the wood smoke: a sparse coal belt sent her to
-- burners with 130 s of fuel 120 times; it is hers once its fuel runs low). A boiler whose
-- line is down is fed by hand directly and its line's fault told as an upkeep fault (P15: the
-- plant never goes dark; its surplus chest, an overflow buffer the belt fills, is never hers).
local function line_fed(s, e, f, own_t)
  if f.other_ok or own_t >= s.cfg.LINE_DRY_S then
    s.down[pos_key(e.position)] = nil
  elseif
    not is_off(s, e)
    and e.type ~= "boiler"
    and not keeps_production(e)
    and down_twice(s, pos_key(e.position), "line")
  then
    -- (factorio-ai game rule 99 (5): a belt leads to it, so no hand feeding -- its
    -- line's supply is what is repaired)
    log_once(
      "underfed",
      s.cid,
      pos_key(e.position),
      UNDERFED_LOG_TICKS,
      string.format(
        "[UNDERFED] %s at %s: its supply line delivers nothing "
          .. "(%s), %.0f s of fuel left -- not fed by hand (a belt "
          .. "leads to it): its line's supply is to be repaired",
        e.name,
        pos_key(e.position),
        tostring(f.why),
        own_t
      )
    )
  elseif not is_off(s, e) and down_twice(s, pos_key(e.position), "line") then
    local need = need_of(s, e)
    if need then
      log_once(
        "underfed",
        s.cid,
        pos_key(e.position),
        UNDERFED_LOG_TICKS,
        string.format(
          (e.type == "boiler" and "[PLANT FAULT]" or "[UNDERFED]")
            .. " %s at %s: its supply line delivers nothing "
            .. "(%s), %.0f s of fuel left -- served by hand",
          e.name,
          pos_key(e.position),
          tostring(f.why),
          need.t
        )
      )
    end
    add(s, need, e)
  end
end

-- A burner fed from a fuel chest by an inserter.
local function chest_fed(s, e, f, own_t)
  local chest = f.chests[1]
  local ck = pos_key(chest.position)
  -- (its chest judged at every scan: kept at CHEST_STACKS, upkeep_need.chest_need)
  Chests.remember(s.chests, chest)
  -- running dry with no inserter from its chest supplying it at two scans in a row
  -- (review: one scan's blip made a task the next one cancelled): served by hand
  -- (review: the chest's need alone left it dry), named underfed when its chest
  -- has fuel to give (an inserter from a chest with fuel waits for room in it at
  -- the insertion limit -- a boiler's ~12 s: no rescue then)
  if f.chest_ok or own_t >= s.cfg.FED_DRY_S then
    s.down[pos_key(e.position)] = nil
  elseif not is_off(s, e) and down_twice(s, pos_key(e.position), "chest") then
    local has_fuel = F.inventory_fuel(chest.get_inventory(defines.inventory.chest)) > 0
    if has_fuel and e.type == "boiler" then
      -- (P15: the plant restarts from its side chest by its burner inserter; a chest
      -- with coal and a dark plant is a fault -- the inserter and the boiler named; with no
      -- belt inserter at its front the side feed alone cannot keep a boiler at full load:
      -- the plant's coal belt along the boilers is what is missing)
      log_once(
        "underfed",
        s.cid,
        pos_key(e.position),
        UNDERFED_LOG_TICKS,
        string.format(
          "[PLANT FAULT] boiler at %s: %.0f s of fuel left though its fuel chest at %s "
            .. "holds fuel -- its chest's inserter: %s; the boiler: %s; no belt inserter feeds it "
            .. "from the front (its coal belt is missing)",
          pos_key(e.position),
          own_t,
          ck,
          tostring(f.chest_why),
          F.status_name(e)
        )
      )
    elseif has_fuel then
      log_once(
        "underfed",
        s.cid,
        pos_key(e.position),
        UNDERFED_LOG_TICKS,
        string.format(
          "[UNDERFED] %s at %s: %.0f s of fuel left though its "
            .. "fuel chest at %s holds fuel -- its chest's inserter "
            .. "does not deliver (%s)",
          e.name,
          pos_key(e.position),
          own_t,
          ck,
          tostring(f.chest_why)
        )
      )
    end
    add(s, need_of(s, e), e)
  end
end

-- A low burner's feeds read afresh: kept while calm (or its line supplies it), then the
-- burner judged by its line, its fuel chest or as fed by nothing. A burner with both is fed
-- while its chest's inserter supplies it: its line's inserter is then off by its circuit gate
-- (P15: the boiler's belt inserter works only while its surplus chest is empty) -- no line
-- that delivers nothing, and the surplus chest, an overflow buffer the belt fills, is never
-- hers to fill; underfed only when neither the line nor the chest delivers (line_fed).
local function judge_feeds(s, e, k, own_t, calm)
  local f = F.feeds(e)
  if calm or (f.other and f.other_ok and own_t >= s.cfg.LINE_DRY_S) then
    s.seen_feeds[k] = {
      tick = game.tick,
      chest = f.chests[1],
      kind = f.other and "other" or (#f.chests > 0 and "chest") or "none",
    }
  end
  if f.other and f.chest_ok then
    s.down[pos_key(e.position)] = nil
  elseif f.other then
    line_fed(s, e, f, own_t)
  elseif #f.chests > 0 then
    chest_fed(s, e, f, own_t)
  elseif not is_off(s, e) then
    add(s, need_of(s, e), e)
  end
end

-- What feeds a burner whose fuel is not urgent: kept FEEDS_RECHECK_TICKS (review of
-- 0.16.177: every line-fed burner passes the gate) -- one fed by a line is not hers
-- then; one fed from a chest has its chest judged; one fed by nothing is filled to
-- full. (a supplying line's burner is kept too while it has LINE_DRY_S of fuel --
-- review: a line-fed drill holds ~133 s, a boiler ~12 s, under TARGET_S / 2 -- its
-- line is judged only below LINE_DRY_S either way)
-- The kept record of the burner's feeds still valid now (nil: read them afresh).
local function kept_feeds(s, k, own_t, calm)
  local seen = s.seen_feeds[k]
  if seen and not (calm or (seen.kind == "other" and own_t >= s.cfg.LINE_DRY_S)) then
    seen = nil
  end
  if seen and seen.kind == "chest" and not (seen.chest and seen.chest.valid) then
    s.seen_feeds[k], seen = nil, nil
  end
  return seen
end

-- The burner's fuel: its seconds of fuel (false/nil: none judged), its key and whether
-- it is low (a fill of it still going on counts as low).
local function fuel_state(s, e)
  -- (cheap first: a burner whose fuel is not low -- more than half a stack in its slot
  -- and 5 minutes or more of it, Zdendys 2026-11-09, upkeep_need.fuel_low -- needs
  -- nothing either way unless a fill of it goes on (filling); own_t still judges a
  -- supply line's delivery)
  local fuel, fill = s.cfg.FUEL, s.fill
  local own_t = e.valid and e.burner and not N.no_need(e) and N.fuel_seconds(e, fuel)
  local k = own_t and pos_key(e.position)
  local share, room
  if own_t then
    share, room = N.fuel_slot_share(e, fuel)
  end
  -- (a fill goes on only while a batch still fits -- review: 2 coal walked to a slot
  -- of 48; upkeep_need.MIN_ROOM)
  if share and (share >= 1 or room < N.MIN_ROOM) then
    fill[k] = nil
  end
  local low = own_t and (N.fuel_low(share, own_t) or fill[k] ~= nil)
  return own_t, k, low
end

-- One burner of the scan judged: its fuel low and no task's fill of it pending, then its
-- feeds (kept or read afresh).
local function judge_burner(s, e)
  local own_t, k, low = fuel_state(s, e)
  if not low or fill_pending(s.fills, e) then
    return
  end
  local calm = own_t >= s.cfg.TARGET_S / 2
  local seen = kept_feeds(s, k, own_t, calm)
  if seen then
    if seen.kind == "none" and not is_off(s, e) then
      add(s, need_of(s, e), e)
    end
    if seen.kind == "chest" then
      Chests.remember(s.chests, seen.chest)
    end
  elseif e.type == "inserter" then
    inserter_need(s, e)
  else
    judge_feeds(s, e, k, own_t, calm)
  end
end

-- The companion's cursor over the burners: {next = the index the next slice starts at,
-- needs = {[key] = need} of the burners judged in turn, kept until judged again}.
local function cursor_book(cid)
  storage.upkeep.cursor = storage.upkeep.cursor or {}
  storage.upkeep.cursor[cid] = storage.upkeep.cursor[cid] or { next = 1, needs = {} }
  return storage.upkeep.cursor[cid]
end

-- The burners of her surface split for this scan: the plant's boilers (all), the rest's
-- slice of BURNERS_PER_SCAN from the cursor on (by unit number, wrapping round), and the
-- scans one round of the rest takes.
local function burner_slice(c, cur)
  local plant, rest = {}, {}
  for _, e in
    pairs(base_map.find {
      surface = c.entity.surface,
      force = c.entity.force,
      type = BURNER_TYPES,
    })
  do
    if e.valid then
      local list = e.type == "boiler" and plant or rest
      list[#list + 1] = e
    end
  end
  table.sort(rest, function(a, b)
    return a.unit_number < b.unit_number
  end)
  local slice, n = {}, #rest
  local start = (cur.next - 1) % math.max(1, n) + 1
  for i = 0, math.min(M.BURNERS_PER_SCAN, n) - 1 do
    slice[#slice + 1] = rest[(start - 1 + i) % n + 1]
  end
  cur.next = start + #slice
  return plant, slice, math.max(1, math.ceil(n / M.BURNERS_PER_SCAN))
end

-- The needs of the slice's burners kept in the cursor's book; those of burners judged in
-- an earlier slice of the round added (still standing, not held off; their distance from
-- where she stands now).
local function with_kept(s, slice, cur)
  for _, e in ipairs(slice) do
    cur.needs[pos_key(e.position)] = nil
  end
  local fresh = {}
  for _, need in ipairs(s.needs) do
    fresh[need.key] = true
    if need.e.type ~= "boiler" then
      cur.needs[need.key] = need
    end
  end
  for key, need in pairs(cur.needs) do
    if not (need.e and need.e.valid) or is_off(s, need.e) then
      cur.needs[key] = nil
    elseif not fresh[key] then
      need.dist = u.distance(s.pos, need.e.position)
      s.needs[#s.needs + 1] = need
    end
  end
end

-- The needs of the burners and fuel chests of the companion `c`'s surface (unsorted), and
-- her filling book. `off`: her back-off book ({[key] = {until_tick, n}}). The plant's
-- boilers are judged at every scan, the other burners a slice at a time (burner_slice).
function M.collect(cfg, cid, c, off)
  local cur = cursor_book(cid)
  local plant, slice, rounds = burner_slice(c, cur)
  local period = cfg.SCAN_TICKS * rounds
  local fill = filling_book(cid)
  -- the fuel chests she supplies (commands/upkeep_chests.lua)
  local chests = Chests.book(cid)
  local s = {
    cfg = cfg,
    cid = cid,
    pos = c.entity.position,
    si = c.entity.surface.index,
    off = off,
    needs = {},
    down = down_book(cid, period),
    fill = fill,
    seen_feeds = feeds_book(cfg, cid),
    chests = chests,
    fills = pending_fuel_fills(cid),
    others = served_by_others(cid),
  }
  s.period = cfg.SCAN_TICKS
  for _, e in ipairs(plant) do
    judge_burner(s, e)
  end
  s.period = period
  for _, e in ipairs(slice) do
    judge_burner(s, e)
  end
  with_kept(s, slice, cur)
  -- each fuel chest she supplies: one need for all the burners it feeds (commands/upkeep_chests.lua)
  Chests.judge(chests, {
    surface = c.entity.surface,
    recheck = cfg.FEEDS_RECHECK_TICKS,
    fuel = cfg.FUEL,
    wood = cfg.WOOD,
    target_s = cfg.TARGET_S,
    fill = fill,
    is_off = function(e)
      return is_off(s, e)
    end,
    add = function(need, e)
      add(s, need, e)
    end,
  })
  return s.needs, fill
end

return M
