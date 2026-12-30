gdebug.log_info("MoM-BN: main.")

local mod = game.mod_runtime[game.current_mod]

-- Load order matters: math shim and util first, then var storage and the U
-- runtime, then generated jmath, then generated EOCs, then hand-written EOC
-- overrides, hooks last.  Each step is pcall-wrapped: --check-mods swallows
-- Lua errors silently, so we log them explicitly.
local function step(name, fn)
  local ok, err = pcall(fn)
  if not ok then
    gdebug.log_error("MoM-BN: FAILED loading " .. name .. ": " .. tostring(err))
  end
  return ok
end

step("mom_math", function() mod.math = require("lua/mom_math") end)
step("mom_util", function() mod.util = require("lua/mom_util") end)
step("mom_vars", function() mod.vars = require("lua/mom_vars")(mod) end)
step("mom_u", function() mod.u = require("lua/mom_u")(mod) end)
step("gen_jmath", function() require("lua/gen_jmath")(mod) end)
step("gen_eoc", function()
  local gen_eocs, gen_conds = require("lua/gen_eoc")(mod)
  mod.eoc = gen_eocs
  mod.eoc_conds = gen_conds
end)
mod.eoc = mod.eoc or {}
step("mom_eoc", function()
  local hand = require("lua/mom_eoc")(mod)
  for k, v in pairs(hand) do
    mod.eoc[k] = v                      -- hand-finished versions win
  end
end)
step("gen_learn_map", function() require("lua/gen_learn_map")(mod) end)
step("mom_hooks", function() require("lua/mom_hooks")(mod) end)
step("mom_contemplation", function() require("lua/mom_contemplation")(mod) end)
step("mom_pack", function() require("lua/mom_pack")(mod) end)
step("mom_psi_alliance", function() require("lua/mom_psi_alliance")(mod) end)
step("mom_psi_services", function() require("lua/mom_psi_services")(mod) end)
step("mom_psychometry", function() require("lua/mom_psychometry")(mod) end)
step("mom_named_weapons", function() require("lua/mom_named_weapons")(mod) end)
step("mom_rnid", function() require("lua/mom_rnid")(mod) end)
step("mom_mission_fail", function() require("lua/mom_mission_fail")(mod) end)
step("mom_teach_gate", function() require("lua/mom_teach_gate")(mod) end)
step("mom_psi_study", function() require("lua/mom_psi_study")(mod) end)
step("mom_locate", function() require("lua/mom_locate")(mod) end)
step("mom_coinshot", function() require("lua/mom_coinshot")(mod) end)
step("mom_parallel", function() require("lua/mom_parallel")(mod) end)
step("mom_compactor", function() require("lua/mom_compactor")(mod) end)
step("mom_scapegoat", function() require("lua/mom_scapegoat")(mod) end)
step("mom_portal_gun", function() require("lua/mom_portal_gun")(mod) end)
step("mom_crystal_guns", function() require("lua/mom_crystal_guns")(mod) end)
step("mom_mosaic", function() require("lua/mom_mosaic")(mod) end)
step("mom_prof", function() require("lua/mom_prof")(mod) end)
step("mom_obscurity", function() require("lua/mom_obscurity")(mod) end)
step("mom_spacial", function() require("lua/mom_spacial")(mod) end)
step("storage", function()
  mod.vars.bind_storage(game.mod_storage[game.current_mod])
end)

local n = 0
for _ in pairs(mod.eoc) do n = n + 1 end
gdebug.log_info("MoM-BN: main loaded (" .. n .. " EOC handlers).")

-- Force the Lua GC's first full mark/sweep pass NOW, on the loading screen,
-- instead of letting it happen organically mid-play.  gen_eoc.lua alone
-- roots ~1800 live EOC-handler closures plus the cast/learn/carrier maps --
-- a large live object graph that the collector's first cycle has to walk in
-- full regardless of incremental pacing.  Measured 2026-08-08: a fresh
-- character's very first psi cast froze the game (Windows "(Not
-- Responding)") for ~30s, precisely bracketed in debug.log between two
-- condition-check warnings in the same EOC chain with nothing logged
-- between them -- the signature of one big stop-the-world GC pause, not a
-- logic stall. Every cast after the first was merely slow (~3s), never
-- freeze-slow again, consistent with "first-ever collection" rather than
-- anything cast- or spell-specific. Paying that first pass here is
-- invisible (the loading screen is already multiple seconds); paying it on
-- the player's first cast isn't.
collectgarbage("collect")
