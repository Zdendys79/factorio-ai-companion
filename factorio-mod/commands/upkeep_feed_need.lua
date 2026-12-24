-- What a furnace needs fed by hand (the feed upkeep, commands/upkeep_feed.lua -- its
-- module header has the rules; factorio-ai docs/mod_upkeep_supply.md A): its recipe,
-- its input's seconds left and their priority, the reasons it stands out of the feed,
-- the line that feeds it and whether that ended its hand feeding for good (P4: judge_line),
-- a wrong item jamming its output.
local u = require("commands.init")
local R = require("commands.reservations")
local Free = require("commands.free_stock")
local lines = require("commands.upkeep_lines")
local N = require("commands.upkeep_need")
local Regs = require("commands.upkeep_feed_regs")
local Logs = require("commands.upkeep_logs")
local Fit = require("commands.recipe_fit")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.LINE_RECHECK_TICKS = 600 -- a furnace seen fed by a line: judged again after this
M.OUTPUT_STOP_SHARE = 0.5 -- an output this full (of a stack): no feed
-- Zdendys 2026-11-09: a device whose input holds more than this share of a stack is not
-- fed; below it, it is fed to full
M.FEED_SKIP_SHARE = 0.5

-- Whether `item` is a raw input -- some resource's product (ore, stone, coal): she
-- mines it; the rest (plates) she does not make by hand. Cached per item.
local raw_cache = {}
local function is_raw(item)
  if raw_cache[item] == nil then
    raw_cache[item] = false
    for _, res in pairs(prototypes.get_entity_filtered { { filter = "type", type = "resource" } }) do
      for _, p in pairs((res.mineable_properties and res.mineable_properties.products) or {}) do
        if p.name == item then
          raw_cache[item] = true
        end
      end
    end
  end
  return raw_cache[item]
end

-- The recipe a furnace smelts: get_recipe(), else previous_recipe (live 2.1: a furnace
-- that ran keeps it -- {name, quality}), else the controller's registration; nil when
-- unknown. (Also ore_furnace.lua: what a furnace smelts.)
function M.recipe_of(e)
  local ok, r = pcall(e.get_recipe)
  if not ok then
    u.log_error(
      string.format("upkeep feed: get_recipe of the %s at %s failed: %s", e.name, pos_key(e.position),
        tostring(r)),
      "upkeep"
    )
  elseif r then
    return r
  end
  local pr = e.previous_recipe
  local name = nil
  if type(pr) == "table" then
    name = type(pr.name) == "string" and pr.name or (pr.name and pr.name.name)
  elseif type(pr) == "string" then
    name = pr
  end
  name = name or Regs.get(e)
  return name and prototypes.recipe[name] or nil
end

-- The one item ingredient of a furnace recipe and its amount per craft, or nil.
local function input_of(recipe)
  for _, ing in pairs(recipe.ingredients) do
    if ing.type == "item" then
      return ing.name, ing.amount
    end
  end
  return nil
end

-- A wrong item in a furnace's output: name, count -- or nil.
local function wrong_output(e, recipe)
  local inv = e.get_inventory(defines.inventory.crafter_output)
  for _, it in pairs((inv and inv.get_contents()) or {}) do
    if not Fit.makes(recipe, it.name) then
      return it.name, it.count
    end
  end
  return nil
end

-- What she may feed a furnace of `item`: free of the builds' stock, not of the controller's own
-- holds (ore it made for the hand-fed furnace is what this feed inserts).
function M.free_of(c, item)
  return Free.free(R.cid_of(c.entity), c, item, { hold = "builds" })
end

-- What a feed's ensure_item step counts of `item` beyond the `free` she may feed (free_of): what the
-- queued builds claim. Asked for on top of the feed's own count, else the step would end on it and
-- the feed put it into the furnace.
function M.kept_for_builds(c, item, free)
  return math.max(0, Free.free(R.cid_of(c.entity), c, item, { hold = "stock" })) - free
end

-- A furnace recipe's seconds per craft in `e` and its target seconds of input:
-- (secs, target = min(TARGET_S, what a full input stack lasts), stack) for its input
-- `item` taken `amount` per craft; nil when the furnace does not craft (a crafting
-- speed of 0).
local function timing(e, recipe, item, amount)
  local speed = e.crafting_speed or 0
  if speed <= 0 then
    return nil
  end
  local secs = recipe.energy / speed
  local stack = prototypes.item[item].stack_size
  return secs, math.min(N.TARGET_S, stack / amount * secs), stack
end

-- Whether the furnace `e` stands out of the feed now: a full output, no power or an
-- output nobody takes from (OUTPUT_STOP_SHARE). (A burner one without fuel is fed: the
-- fuel upkeep fuels every burner of her surface.)
local function idle_by_choice(e)
  local s = e.status
  if s == defines.entity_status.full_output or s == defines.entity_status.no_power then
    return true
  end
  return N.output_fill(e) >= M.OUTPUT_STOP_SHARE
end

-- The furnace's input `held` against its stack: true when it is not fed now (above
-- FEED_SKIP_SHARE of a stack and no fill in chunks going on).
local function full_enough(b, key, held, stack)
  -- (a fill in chunks -- her ore mined MINE_CHUNK at a time -- goes on to full past half
  -- a stack: b.filling, set by the feed when a task brought less than full -- review)
  if held >= stack then
    b.filling[key] = nil
  end
  if held > M.FEED_SKIP_SHARE * stack and not b.filling[key] then
    -- (above half a stack: not fed -- an earlier dry mark is stale -- review: a much
    -- later single dry scan counted as two in a row)
    b.down[key] = nil
    return true
  end
  return false
end

-- A line feeds it now: no fill of hers goes on -- review.
local function on_line(b, key)
  b.down[key], b.filling[key] = nil, nil
  if b.mined then
    b.mined[key] = nil
  end
  if b.foreign then
    b.foreign[key] = nil
  end
  b.lines[key] = game.tick
end

-- (its drill's resource is gone: not fed by hand -- the controller's to replace (a
-- base unit relocated, a plate row's drill not yet); judged again after
-- LINE_RECHECK_TICKS, logged once while it lasts)
local function on_mined_out(b, key, e)
  b.down[key], b.filling[key] = nil, nil
  b.lines[key] = game.tick
  if b.mined and not b.mined[key] then
    b.mined[key] = true
    log(
      string.format(
        "[ai-companion] upkeep feed: the drill into the %s at %s is mined "
          .. "out -- not fed by hand (the controller's to replace)",
        e.name,
        pos_key(e.position)
      )
    )
  end
end

-- (a drill of another ore drops into it: not fed by hand -- that item there goes
-- onto the line's belt as the wrong plate; judged again after LINE_RECHECK_TICKS,
-- logged once while it lasts)
local function on_foreign(b, key, e, item, why)
  b.down[key], b.filling[key] = nil, nil
  b.lines[key] = game.tick
  if b.foreign and not b.foreign[key] then
    b.foreign[key] = true
    log(
      string.format(
        "[ai-companion] upkeep feed: a drill of another ore drops into the "
          .. "%s at %s -- no %s fed by hand (%s)",
        e.name,
        pos_key(e.position),
        item,
        table.concat(why or {}, " ")
      )
    )
  end
end

-- Whether a belt ended the hand feeding of the furnace's input `key` for good (P4): marked once one is
-- seen bringing the item (`belt`: lines.input_line's answer) -- a sparse belt is empty at many a scan
-- --, and unmarked once no inserter into the furnace picks from a belt any more.
local function belt_ended_it(b, key, belt)
  if belt == lines.BRINGS then
    b.brought[key] = true
  elseif not belt then
    b.brought[key] = nil
  end
  return b.brought[key] == true
end

-- Why: a save of an older version keeps the end of a furnace's hand feeding (P4) as a registration, not
-- as the mark judge_line reads. What: that registration of the furnace `e`, smelting `item`, made its
-- mark, whatever keeps it from being judged at this scan.
local function carry_over_end(e, item, b)
  if item and Regs.belt_ended(e) then
    b.brought[pos_key(e.position) .. "|" .. item] = true
  end
end

-- The fault of a line that delivers nothing into the furnace `e` whose hand feeding is over, told once
-- in a while (`t`: the seconds its input lasts).
local function tell_underfed(e, item, b, key, t, why)
  Logs.log_once("underfed", b.cid, key, N.UNDERFED_LOG_TICKS, string.format(
    "[UNDERFED] %s at %s: its %s line delivers nothing (%s), %.0f s of input left -- "
      .. "not fed by hand: its line is to be repaired",
    e.name, pos_key(e.position), item, table.concat(why, " "), t))
end

-- What feeds the furnace's input by line (lines.input_line): the verdict, its why and
-- whether she feeds it by hand. `t`: the seconds its input lasts. A line that delivers nothing leaves
-- the furnace to her hands only while no belt has brought the item yet and no drill of it drops into
-- the furnace (P4: a furnace whose drill is dead is given a source, never hand-mined ore).
local function judge_line(e, item, b, key, t)
  local seen_line = b.lines[key]
  if seen_line and game.tick - seen_line < M.LINE_RECHECK_TICKS then
    return nil, nil, false
  end
  b.lines[key] = nil
  local line, why, belt = lines.input_line(e, item, b.picks)
  local over = belt_ended_it(b, key, belt) or line == "drill_dry"
  if line == "line" or line == "surplus" then
    -- (its own surplus chest feeds it -- P9: it smelts only what is put away, not hers)
    on_line(b, key)
    return line, why, false
  elseif line == "mined_out" then
    on_mined_out(b, key, e)
    return line, why, false
  elseif line == "foreign" then
    on_foreign(b, key, e, item, why)
    return line, why, false
  elseif line ~= "dry" and not over then
    b.down[key] = nil
    return line, why, true
  end
  b.down[key] = b.down[key] or game.tick
  -- (two scans in a row delivering nothing, and its input running low)
  if b.down[key] == game.tick or t >= N.LINE_DRY_S then
    return line, why, false
  end
  if over then
    tell_underfed(e, item, b, key, t, why)
  end
  return line, why, not over
end

-- A furnace's feed need {key, e, item, p, t, want, gap (what it lacks to full), raw,
-- line, why} or nil. `b`: the companion's books {down, lines, mine, picks, filling,
-- mined, foreign}, her id (cid) and the surface's marks of the inputs a belt brought (brought);
-- `seen`: the keys judged this scan; `c`: the companion (her free stock
-- of a smelted input).
local function feed_need(e, recipe, b, seen, c)
  local item, amount = input_of(recipe)
  if not item then
    return nil
  end
  local key = pos_key(e.position) .. "|" .. item
  seen[key] = true
  local secs, target, stack = timing(e, recipe, item, amount)
  if not secs or idle_by_choice(e) then
    -- (an earlier dry mark is stale once it stands out -- review)
    b.down[key] = nil
    return nil
  end
  local inv = e.get_inventory(defines.inventory.crafter_input)
  if not inv then
    return nil
  end
  local held = inv.get_item_count(item)
  if full_enough(b, key, held, stack) then
    return nil
  end
  local t = held / amount * secs
  -- (at least MIN_P: a slow recipe's input may still last longer than its target)
  local p = math.max(N.MIN_P, N.priority_of(t, target, N.output_fill(e)) or N.MIN_P)
  local line, why, by_hand = judge_line(e, item, b, key, t)
  if not by_hand then
    return nil
  end
  local raw = is_raw(item)
  -- to full (Zdendys 2026-11-09: "always to full" -- no batch floor, none of her stock
  -- kept back); a smelted input (a steel furnace's plates) from her free stock (an open
  -- task keeps what it reserved)
  local want = stack - held
  if not raw and not b.mine[key] then
    want = math.min(want, M.free_of(c, item))
  end
  if want < 1 then
    return nil
  end
  return {
    key = key,
    e = e,
    item = item,
    p = p,
    t = t,
    want = want,
    gap = stack - held,
    raw = raw,
    line = line,
    why = why and table.concat(why, " ") or "",
  }
end

-- the recipes whose furnace is fed by its belt only (P4: a steel furnace is never fed by
-- hand -- its plates come by belt, P17)
local NEVER_BY_HAND = { ["steel-plate"] = true }

-- The furnace `e`'s need: a clear of a wrong output item, a feed, or nil. Registers the
-- furnace in `unknown` when it cannot tell what it smelts. `inv`: her main inventory.
function M.need_of(e, b, seen, c, inv, unknown)
  local recipe = M.recipe_of(e)
  if recipe == nil then
    unknown[pos_key(e.position)] = game.tick
    return nil
  end
  carry_over_end(e, input_of(recipe), b)
  local bad, n = wrong_output(e, recipe)
  if bad then
    local key = pos_key(e.position) .. "|clear"
    local item, amount = input_of(recipe)
    seen[key] = true
    -- (its feed key stays judged too: its back-off and its marks are kept -- review)
    if item then
      seen[pos_key(e.position) .. "|" .. item] = true
    end
    if inv.get_insertable_count(bad) < 1 then
      return nil
    end
    local _, target = timing(e, recipe, item or bad, amount or 1)
    if not target then
      return nil
    end
    return { key = key, e = e, item = bad, p = math.log(target, 2), want = n, clear = true }
  end
  if NEVER_BY_HAND[recipe.name] then
    return nil
  end
  return feed_need(e, recipe, b, seen, c)
end

return M
