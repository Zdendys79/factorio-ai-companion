-- The mod's errors and faults: the one place that tells them, in the game's log (which the run's log
-- carries) and as counts (/fac_get_errors). factorio-ai README "Running": a run with a code fault fails.
--
-- Why: an error kept in the save alone is one nobody reads, and one told at every look buries the log.
-- What, by kind (`ctx`: whose it is; each kind has counts of its own):
--   log_error(msg, ctx)         -- an error: something was refused or not done. A context of
--                                  INFO_CONTEXTS is a usual event: counted, no line
--   usual(msg, ctx)             -- a usual event a run is read by: counted beside those contexts and told
--                                  as [WHY], no error
--   fault(msg, ctx)             -- a code fault caught, so that the rest of the mod runs on
--   play_fault(msg, ctx)        -- a fault in play: a state no plan of ours should lead to
--   hold_fault(msg, kind)       -- ... a hold past its bound (commands/bounded_hold.lua)
--   try(ctx, what, fn, ...)     -- fn run, an error it raises told as `what`; the caller puts the
--                                  engine's words into its own answer
--   guarded(ctx, fn, ...)       -- fn run under a guard: its error is a code fault of `ctx`
--   traced(err)                 -- an error with its stack (a guard's xpcall message handler)
--   sweep()                     -- once a minute: the lines due for what was told before
--   start_run()                 -- a run starts: every count at zero
--   recent()                    -- the last errors and faults, the oldest first
--   rare_symptom_save(code)     -- the game saved when a rare symptom is recognised
-- One line, "[ai-companion] [WORD] ctx: msg (tick=T count=N, M since the last line)": a new one at once,
-- the same one again (its numbers aside) counted and told by the sweep after FIRST_PAUSE ticks, then
-- after twice as long each time; quiet for QUIET_TICKS it is forgotten and news the next time.
-- Everything it keeps lies in `storage`: every peer of the game must hold the same.
-- Re-exported by commands/init.lua: u.log_error, u.fault, u.guarded, u.rare_symptom_save.
local M = {}

-- Contexts that report what the mod does as usual, not an error: they are only counted
-- (storage.info_counts).
M.INFO_CONTEXTS = {
  companion_not_found = true, -- (whether a companion stands is asked before she is made: init.not_found)
  pole_route_forgotten = true, -- (an answer nobody read in time is asked for again: pole_route.lua)
  task_moved = true, -- (an idle helper took a task not started: task_pool_ledger.move_task)
  task_piece_gone = true, -- (a piece to take down was gone already: task_end_line.lua)
  walk_free_again = true, -- (what her route was to be cut through is gone: walk_clearing.lua)
  walk_inventory_full = true, -- (no room for what a tree on her way gives: walk_obstacles.lua)
  walk_path_clearing = true, -- (she mines what stands on her route: walk_clearing.lua)
  walk_path_needs_destroy = true, -- (her route leads through something she mines: walk_path.lua)
  walk_start_shifted = true, -- (her route begins on the free tile beside her: walk_path.lua)
  walk_target_retargeted = true, -- (her goal moved off a belt or a blocked tile: stand_spot.lua)
}

M.FIRST_PAUSE = 3600 -- ticks from an error's first line to its next one (a minute)
M.QUIET_TICKS = 36000 -- ticks without it after which an error is forgotten
M.TRACE_FRAMES = 6 -- stack frames a fault's line carries
local SAMPLES = 3 -- the last messages kept of each context

-- `msg` on one line: the run's log is read line by line.
local function one_line(msg)
  return (tostring(msg):gsub("%s*\n%s*", " | "))
end

-- One more of `ctx` in the counts storage[book].
local function add_one(book, ctx)
  storage[book] = storage[book] or {}
  storage[book][ctx] = (storage[book][ctx] or 0) + 1
end

-- `msg` among the last ones of `ctx` (storage.error_samples).
local function keep_sample(ctx, msg)
  storage.error_samples = storage.error_samples or {}
  local samples = storage.error_samples[ctx] or {}
  storage.error_samples[ctx] = samples
  samples[#samples + 1] = { tick = game.tick, error = msg }
  if #samples > SAMPLES then
    table.remove(samples, 1)
  end
end

local function write(line)
  local more = line.count > 1 and string.format(", %d since the last line", line.held) or ""
  log(string.format("[ai-companion] [%s] %s: %s (tick=%d count=%d%s)", line.word, line.ctx, line.msg,
    game.tick, line.count, more))
  line.told, line.held = game.tick, 0
end

-- `msg` of `ctx` told or, told before, counted for the sweep (module header).
local function tell(word, ctx, msg)
  storage.told_lines = storage.told_lines or {}
  local key = word .. "|" .. ctx .. "|" .. msg:gsub("%-?%d+%.?%d*", "#")
  local line = storage.told_lines[key]
  if not line then
    line = { word = word, ctx = ctx, count = 0, held = 0, pause = M.FIRST_PAUSE }
    storage.told_lines[key] = line
  end
  line.msg, line.seen = msg, game.tick
  line.count, line.held = line.count + 1, line.held + 1
  if line.count == 1 then
    write(line)
  end
end

-- One of `book`'s kind: counted, kept and told with `word`.
local function note(word, book, ctx, msg)
  msg = one_line(msg)
  add_one(book, ctx)
  keep_sample(ctx, msg)
  tell(word, ctx, msg)
end

function M.log_error(msg, ctx)
  ctx = ctx or "internal"
  if M.INFO_CONTEXTS[ctx] then
    add_one("info_counts", ctx)
    return
  end
  note("ERROR", "error_counts", ctx, msg)
end

function M.usual(msg, ctx)
  add_one("info_counts", ctx)
  tell("WHY", ctx, one_line(msg))
end

function M.fault(msg, ctx)
  note("FAULT", "fault_counts", ctx or "internal", msg)
end

function M.play_fault(msg, ctx)
  note("FAULT", "play_fault_counts", ctx, msg)
end

function M.hold_fault(msg, kind)
  note("HOLD FAULT", "play_fault_counts", kind, msg)
end

function M.sweep()
  local lines = storage.told_lines or {}
  for key, line in pairs(lines) do
    local quiet = game.tick - line.seen >= M.QUIET_TICKS
    if line.held > 0 and (quiet or game.tick - line.told >= line.pause) then
      write(line)
      line.pause = 2 * line.pause
    end
    if quiet then
      lines[key] = nil
    end
  end
end

-- Why: a saved game carries the counts of the run that made it, and a run is judged by its own.
function M.start_run()
  storage.error_counts, storage.fault_counts, storage.play_fault_counts = nil, nil, nil
  storage.info_counts, storage.error_samples, storage.told_lines = nil, nil, nil
end

-- [{context, error, tick}] of the samples kept.
function M.recent()
  local out = {}
  for ctx, samples in pairs(storage.error_samples or {}) do
    for _, sample in ipairs(samples) do
      out[#out + 1] = { context = ctx, error = sample.error, tick = sample.tick }
    end
  end
  table.sort(out, function(a, b)
    if a.tick ~= b.tick then
      return a.tick < b.tick
    end
    return a.context < b.context
  end)
  return out
end

-- The error `err` with the stack where it was raised (file:line), its first TRACE_FRAMES frames:
-- the message handler of a guard's xpcall.
function M.traced(err)
  local lines, kept = {}, 0
  for line in debug.traceback(tostring(err), 2):gmatch("[^\n]+") do
    local frame = line:match("^%s+(.+)")
    if frame and frame ~= "[C]: in function 'xpcall'" then
      kept = kept + 1
      if kept <= M.TRACE_FRAMES then
        lines[#lines + 1] = frame
      end
    elseif not frame and line ~= "stack traceback:" then
      lines[#lines + 1] = line
    end
  end
  return table.concat(lines, " | ")
end

-- `fn(...)` run: true and its result, or false and the engine's text, told as an error of `ctx` that names
-- `what` was tried.
function M.try(ctx, what, fn, ...)
  local ok, result = pcall(fn, ...)
  if ok then
    return true, result
  end
  local why = one_line(result)
  M.log_error(what .. " raised: " .. why, ctx)
  return false, why
end

-- `fn(...)` run guarded: ok and fn's first two results, or false and the error with its stack.
function M.guarded(ctx, fn, ...)
  local ok, first, second = xpcall(fn, M.traced, ...)
  if not ok then
    M.fault(first, ctx)
  end
  return ok, first, second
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
-- review; one held back by the cooldown answers false, one past RARE_SYMPTOM_MAX_SAVES
-- is told as an error too: that symptom leaves no state to look at.
local RARE_SYMPTOM_SAVE_COOLDOWN_TICKS = 3600 -- ~60s at 60 UPS, regardless of game.speed
-- At most this many saves per code per game: each save pauses the server, and the file of a
-- code is one (the next save replaces it), so more would only cost pauses.
local RARE_SYMPTOM_MAX_SAVES = 3
function M.rare_symptom_save(code)
  storage.rare_symptom_last_save = storage.rare_symptom_last_save or {}
  storage.rare_symptom_save_count = storage.rare_symptom_save_count or {}
  local count = storage.rare_symptom_save_count[code] or 0
  if count >= RARE_SYMPTOM_MAX_SAVES then
    local text = "no save made of the symptom %s: its %d saves are used up"
    M.log_error(string.format(text, code, RARE_SYMPTOM_MAX_SAVES), "rare_symptom")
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

return M
