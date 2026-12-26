-- The combat arena's trial of a worm technique (factorio-ai docs/combat.md 7).
--
-- Why: the judge refuses at a nest every fight at worms that the arena has not measured as won
-- (technique_measured), so what is not measured yet could never be measured.
-- What: the remote interface fac_trial, technique(kind) -- the arena's alone, on its throwaway map
-- (scripts/arena_fight.lua; nothing of a run may call it: guard_no_cheating.sh): from then on the judge goes
-- by its reckoning ("any": either technique; "circle", "grenade": that one alone, a throw with the grenades
-- each holds, however few); nil ends the trial.
local TRIALS = { any = true, circle = true, grenade = true }

local function technique(kind)
  if kind ~= nil and not TRIALS[kind] then
    error("no technique to try: " .. tostring(kind))
  end
  storage.technique_trial = kind
end

remote.add_interface("fac_trial", { technique = technique })
