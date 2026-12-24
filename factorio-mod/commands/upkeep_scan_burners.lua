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
local Served = require("commands.upkeep_served")
local Logs = require("commands.upkeep_logs")
local back_off = require("commands.back_off")
local hold_refusal = require("commands.task_pool_hold_refusal")
local Dark = require("commands.upkeep_dark_plant")
local restart_fires = require("commands.restart_fires")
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
-- a plant's boilers stand side by side, one every 3 tiles (factorio-ai P15): the next one lies
-- within this many tiles
local NEXT_BOILER = 3.5

-- Whether the burner `e` keeps the hand rescue of a dry supply line: a burner drill standing
-- on its resource, until the electric mining drill is researched (factorio-ai P4, Zdendys's
-- answer 8b). From that research on, Python's electric replacement answers a dry burner line
-- (P5, P12), and no burner a belt leads to is fed by hand again (a boiler: belt_reached).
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

-- The places of the boilers a belt has brought fuel to, {[surface|place] = {si, x, y}}: their hand
-- feeding has ended for good (belt_reached), a boiler built again on its place included.
local function belt_fed_book()
  storage.upkeep.belt_fed = storage.upkeep.belt_fed or {}
  return storage.upkeep.belt_fed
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

-- Each need about to go dry marked when its fuel goes after an open restart (need.gives_way:
-- restart_fires.gives_way), the restarts read at every scan; the plant's own stays first.
local function mark_giving_way(needs)
  local restarts = restart_fires.open()
  for _, need in ipairs(needs) do
    local dry = not need.plant and need.t <= N.URGENT_FUEL_S
    need.gives_way = (dry and restart_fires.gives_way(need.e, restarts)) or nil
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

-- Whether the burner is held off after its task failed (upkeep.lua prune, back_off), or another
-- companion's upkeep task serves it.
local function is_off(s, e)
  local key = pos_key(e.position)
  if s.others[key] then
    return true
  end
  return back_off.held(s.off, key) ~= nil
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

-- Whether the boiler `e` stands beside one a belt has brought fuel to: a boiler of that plant, on
-- the belt that runs along them all.
local function beside_belt_fed(s, e)
  for _, place in pairs(s.belt_fed) do
    if place.si == s.si and u.distance(place, e.position) <= NEXT_BOILER then
      return true
    end
  end
  return false
end

-- Whether a belt has reached the boiler `e`, booked at the first reading `f` (upkeep_feeds.feeds)
-- in which its supply line delivers, or in which it has one beside a boiler booked already (a new
-- column on the plant's belt). Why: a hungry boiler is never fed by hand (factorio-ai P4, P15) --
-- its belt's fault is repaired, a source run dry replaced by another; only a plant no belt has
-- brought coal to yet, or a boiler no belt leads to yet, lives on her hand (and a base gone
-- dark: upkeep_dark_plant, judged before this). Other burners: false.
local function belt_reached(s, e, f)
  if e.type ~= "boiler" then
    return false
  end
  local key = s.si .. "|" .. pos_key(e.position)
  if not s.belt_fed[key] and (f.other_ok or (f.other and beside_belt_fed(s, e))) then
    s.belt_fed[key] = { si = s.si, x = e.position.x, y = e.position.y }
  end
  return s.belt_fed[key] ~= nil
end

-- Whether the hand feeding of the burner `e`, on a supply line that delivers nothing, is over
-- (factorio-ai P4): a belt reached the boiler, or the belt leading to any other burner ended it
-- (but for keeps_production).
local function hand_feed_over(s, e, f)
  if e.type == "boiler" then
    return belt_reached(s, e, f)
  end
  return not keeps_production(e)
end

-- The fault of a supply line that delivers nothing to the burner `e`, told once in a while
-- (`left`: its seconds of fuel; `answer`: what is done about it).
local function tell_line_down(s, e, f, left, answer)
  local key = pos_key(e.position)
  local tag = e.type == "boiler" and "[PLANT FAULT]" or "[UNDERFED]"
  log_once(
    "underfed",
    s.cid,
    key .. "|" .. answer,
    UNDERFED_LOG_TICKS,
    string.format(
      "%s %s at %s: its supply line delivers nothing (%s), %.0f s of fuel left -- %s",
      tag,
      e.name,
      key,
      f.why or "no inserter feeds it from a belt",
      left,
      answer
    )
  )
end

-- Whether a coal pair (`partner`: upkeep_feeds.feeds) goes on by itself: one of the two still has fuel,
-- and what it mines restarts the other (`own_t`: the judged one's seconds of fuel).
local function pair_lives(s, partner, own_t)
  return own_t > 0 or (N.fuel_seconds(partner, s.cfg.FUEL) or 0) > 0
end

-- A burner fed by a supply line of its own: its supply line feeds it while one of its
-- sources supplies (the insertion limit keeps only a few items in it -- a boiler's
-- ~12 s); down at two scans in a row (a sparse belt's inserter waits now and then), it
-- is named underfed, a boiler as the plant's fault, and is hers like an unfed one unless its
-- hand feeding is over (with LINE_DRY_S of fuel or more left the line is slow, not dead). A drill of
-- a coal pair makes no need while the pair lives; both dry, the restart is told as the pair's fault.
local function line_fed(s, e, f, own_t)
  local key = pos_key(e.position)
  local pair_goes_on = f.partner and pair_lives(s, f.partner, own_t)
  if f.other_ok or own_t >= s.cfg.LINE_DRY_S or pair_goes_on then
    s.down[key] = nil
    return
  end
  if is_off(s, e) or not down_twice(s, key, "line") then
    return
  end
  if hand_feed_over(s, e, f) then
    local over = "not fed by hand: its line's supply is to be repaired"
    tell_line_down(s, e, f, own_t, over)
    return
  end
  local need = need_of(s, e)
  if need then
    local pair = f.partner and "started by hand: both drills of its coal pair stand without fuel"
    tell_line_down(s, e, f, need.t, pair or "served by hand")
  end
  add(s, need, e)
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
-- that delivers nothing, and the surplus chest is never hers to fill; underfed only when
-- neither the line nor the chest delivers (line_fed). A boiler a belt reached stays its line's
-- when the line's last inserter is gone (belt_reached).
local function judge_feeds(s, e, k, own_t, calm)
  local f = F.feeds(e)
  local lined = belt_reached(s, e, f) or f.other
  if calm or (f.other and f.other_ok and own_t >= s.cfg.LINE_DRY_S) then
    s.seen_feeds[k] = {
      tick = game.tick,
      chest = f.chests[1],
      kind = lined and "other" or (#f.chests > 0 and "chest") or "none",
    }
  end
  if lined and f.chest_ok then
    s.down[pos_key(e.position)] = nil
  elseif lined then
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
  if (s.dark and e.type == "boiler") or s.dark_drills[e.unit_number] then -- (upkeep_dark_plant)
    return not is_off(s, e) and add(s, Dark.need(s.c, s.cid, e, s.promised), e)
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
    if need.e.type ~= "boiler" and not need.dark_fuel then -- (a dark need: of this scan only)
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
    c = c,
    promised = {}, -- (what this scan gave a dark base's boilers: upkeep_dark_plant.need)
    pos = c.entity.position,
    si = c.entity.surface.index,
    off = off,
    needs = {},
    down = down_book(cid, period),
    belt_fed = belt_fed_book(),
    fill = fill,
    seen_feeds = feeds_book(cfg, cid),
    chests = chests,
    fills = pending_fuel_fills(cid),
    others = Served.by_others(storage.upkeep.tasks or {}, cid),
  }
  s.period = cfg.SCAN_TICKS
  s.dark, s.dark_drills = Dark.judge(c, cid, plant, s.belt_fed), {}
  for _, e in ipairs(plant) do
    judge_burner(s, e)
  end
  for _, e in ipairs(Dark.starved_drills(c, cid, plant, s.belt_fed)) do -- (judged with the plant)
    s.dark_drills[e.unit_number] = true
    judge_burner(s, e)
  end
  s.period = period
  for _, e in ipairs(slice) do
    if not s.dark_drills[e.unit_number] then
      judge_burner(s, e)
    end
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
  mark_giving_way(s.needs)
  return s.needs, fill
end

return M
