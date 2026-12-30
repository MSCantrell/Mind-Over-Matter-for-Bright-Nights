gdebug.log_info("MoM-BN: preload.")

local mod = game.mod_runtime[game.current_mod]

-- Hook registrations only; implementations live in main.lua's requires.
-- Valid hook names: CBN src/catalua_hooks.cpp (there is NO "on_every_x" hook).
-- Requires a BN nightly from 2026-09-27 or later (on_spell_try_cast /
-- on_spell_cast, #10372; REACH_RANGE / PAIN enchantments, #10089).

-- Periodic dispatcher: recurring-EOC cadences + the queue_eocs scheduler.
-- Runs every turn; per-entry cadence is handled inside mod.on_every_x.
-- A callback that returns false would be unregistered, so never return false.
gapi.add_on_every_x_hook(TimeDuration.from_turns(1), function()
  if mod.on_every_x then mod.on_every_x() end
  if mod.obscurity then pcall(mod.obscurity.tick) end
  -- New-power popup (mom_u U.flush_power_news): its own pcall, so a failed
  -- tick above can't swallow it and a failed popup can't break the tick.
  if mod.u and mod.u.flush_power_news then pcall(mod.u.flush_power_news) end
end)

-- Effect-linked EOCs.  NOTE: these only fire for effects whose JSON carries
-- the EFFECT_LUA_ON_ADDED / EFFECT_LUA_ON_REMOVED flags — the transpiler must
-- add those flags to every ported effect_type that has attached EOCs.
game.add_hook("on_character_effect_added", function(params)
  if mod.on_effect_added then return mod.on_effect_added(params) end
end)
game.add_hook("on_character_effect_removed", function(params)
  if mod.on_effect_removed then return mod.on_effect_removed(params) end
end)

-- Monster-side twins (params: mon, effect).  Without these, EOC-backed
-- spells cast AT monsters never dispatch: the marker effect lands on the
-- monster and the character hooks stay silent (QA round 3 — Degenerating
-- Touch, Oubliette).
game.add_hook("on_mon_effect_added", function(params)
  if mod.on_mon_effect_added then return mod.on_mon_effect_added(params) end
end)
game.add_hook("on_mon_effect", function(params)
  if mod.on_mon_effect then return mod.on_mon_effect(params) end
end)
game.add_hook("on_mon_effect_removed", function(params)
  if mod.on_mon_effect_removed then return mod.on_mon_effect_removed(params) end
end)

-- Monster death-effect bridge (params: mon, killer; monster.cpp:3422).  DDA's
-- death_function object could cast a fake_spell / run an EOC / print a custom
-- message on death; BN's death_function is only a list of hardcoded C++ fns, so
-- port_monsters routes those to lua/gen_mon_death.lua and we dispatch here.
game.add_hook("on_mon_death", function(params)
  if mod.on_mon_death then return mod.on_mon_death(params) end
end)

-- Character deaths (params: char, killer; Character::die in character.cpp, which
-- npc::die calls).  The green pin map uses it to paint a dead psion's pin black.
game.add_hook("on_character_death", function(params)
  if mod.on_character_death then return mod.on_character_death(params) end
end)

-- Named weapons (lua/mom_named_weapons.lua): params shooter (Character), target_pos,
-- shots, gun (item), ammo.  Stamps the shooter so on_mon_death can credit the gun.
game.add_hook("on_shoot", function(params)
  if mod.on_shoot then return mod.on_shoot(params) end
end)

-- Melee combat auras (Blinding Radiance &c.): re-create the enchantment
-- hit_me_effect / hit_you_effect procs BN can't read off an effect_type.
-- params: char (attacker), target (victim), success (bool).
game.add_hook("on_creature_melee_attacked", function(params)
  if mod.on_melee_attacked then return mod.on_melee_attacked(params) end
end)

-- Weather tracking: BN has no current-weather getter binding, but this hook
-- reports every change (weather.cpp:1179).  U.is_weather reads mod.current_weather.
game.add_hook("on_weather_changed", function(params)
  mod.current_weather = params.weather_id
end)

-- EOC-activated items (matrix crystals, nether stones, zener deck...):
-- DDA use_action type effect_on_conditions -> BN Lua iuse actor.  Items carry
-- `"use_action": "MOM_EOC_ITEM"` (port_items.py); the per-item EOC spec lives
-- in lua/gen_iuse_map.lua; mom_hooks.iuse_eoc_item dispatches by item type id.
-- Must return charges-consumed (int); consumption is handled in Lua, so 0.
game.iuse_functions["MOM_EOC_ITEM"] = function(params)
  if mod.iuse_eoc_item then return mod.iuse_eoc_item(params) or 0 end
  return 0
end

-- Electrokinetic hacking interface: BN's native hacking is hardcoded to a
-- battery-powered electrohack item, so the psionic version reimplements the
-- card-reader / gun-safe outcomes in Lua (mom_hooks.iuse_hack).  Items carry
-- `"use_action": "MOM_HACK"` (port_items.py FORK_ITEM_OVERRIDES_PREFIX).
game.iuse_functions["MOM_HACK"] = function(params)
  if mod.iuse_hack then return mod.iuse_hack(params) or 0 end
  return 0
end

-- Remote noetic interference device (lua/mom_rnid.lua).  The unattuned device
-- attunes beside a fresh human corpse; hits from the attuned rifle (params:
-- char, target, success; creature.cpp ranged hit + melee.cpp) wipe the target.
game.iuse_functions["MOM_RNID_ATTUNE"] = function(params)
  if mod.rnid and mod.rnid.iuse_attune then return mod.rnid.iuse_attune(params) or 0 end
  return 0
end
game.add_hook("on_creature_attacked_by_character", function(params)
  if mod.rnid and mod.rnid.on_attacked then return mod.rnid.on_attacked(params) end
end)
-- Landing a hit cancels the "canceled by combat" powers (mom_hooks).
game.add_hook("on_creature_attacked_by_character", function(params)
  if mod.on_attacked_by_character then return mod.on_attacked_by_character(params) end
end)
-- Parallel Armament (lua/mom_parallel.lua) notes where your bullets land.
game.add_hook("on_creature_attacked_by_character", function(params)
  if mod.parallel then mod.parallel.on_hit(params) end
end)

-- Obscurity (lua/mom_obscurity.lua): hides you from affected creatures only,
-- by making you invisible for just their turns.
-- Scapegoat (lua/mom_scapegoat.lua) goes first: whoever it moves has no turn left.
game.add_hook("on_monster_do_turn", function(params)
  if mod.scapegoat and mod.scapegoat.on_monster_turn(params) then return end
  if mod.obscurity then return mod.obscurity.on_monster_turn(params) end
end)
game.add_hook("on_npc_do_turn", function(params)
  if mod.obscurity then return mod.obscurity.on_npc_turn(params) end
end)

-- Paired aperture device (lua/mom_portal_gun.lua): nobody runs across a portal
-- without going through it.
game.add_hook("on_monster_try_move", function(params)
  if mod.portal_gun and not mod.portal_gun.on_monster_move(params) then
    params.results.allowed = false
  end
end)
game.add_hook("on_player_try_move", function(params)
  if mod.portal_gun then mod.portal_gun.on_player_move(params) end
end)

-- Reporting failed missions (lua/mom_mission_fail.lua): BN's "I failed" line
-- is gated on an unimplemented condition, so flag the giver before responses
-- are built and mark the mission reported when you take the failure route.
-- on_dialogue_start MUST return "" (2026-11-22-E crash fix).  BN npctalk.cpp
-- reads every hook entry with get<std::string>("result") -- not get_or -- so a
-- hook returning nil (or erroring) is an unprotected sol type error = sol2
-- panic = hard crash the moment any NPC conversation opens.  "" is skipped by
-- the engine (empty = no topic change).  on_dialogue_option uses get_or, so
-- nil is safe there.
game.add_hook("on_dialogue_start", function(params)
  pcall(function()
    if mod.mission_fail then mod.mission_fail.on_dialogue_start(params) end
  end)
  -- Quarry psions learn their school over time (lua/mom_psi_study.lua).  Before
  -- the teaching gate, which looks at what the NPC knows.
  pcall(function()
    if mod.psi_study then mod.psi_study.on_dialogue_start(params) end
  end)
  -- Teaching gate (lua/mom_teach_gate.lua): block spells from schools
  -- you lack so "Can you teach me anything?" can't open a new school.
  pcall(function()
    if mod.teach_gate then mod.teach_gate.on_dialogue_start(params) end
  end)
  return ""
end)
game.add_hook("on_dialogue_option", function(params)
  if mod.mission_fail then mod.mission_fail.on_dialogue_option(params) end
  pcall(function()
    if mod.teach_gate then mod.teach_gate.on_dialogue_option(params) end
  end)
end)
game.add_hook("on_dialogue_end", function(params)
  pcall(function()
    if mod.teach_gate then mod.teach_gate.on_dialogue_end(params) end
  end)
end)

-- Contemplation recipes: crafting a "contemplation: <power>" recipe fires this
-- on completion; mod.on_craft_result runs the mapped study/learning EOC.
game.add_hook("on_craft_result", function(params)
  if mod.on_craft_result then return mod.on_craft_result(params) end
end)

-- See Mechanisms (Clairsentient): the lockpicking half is a real, timed,
-- interruptible activity (Character:assign_lua_activity, reusing the native
-- ACT_LOCKPICK activity_type) rather than an instant map edit, so it needs a
-- finish callback registered the same way vanilla's own Plumbing mod does
-- (CBN/data/json/lua/plumbing.lua -> game.activity_functions["PLUMBING_FINISH_WASH"]).
game.activity_functions["MOM_SEE_MECHANISMS_LOCKPICK_FINISH"] = function(params)
  if mod.see_mechanisms_lockpick_finish then return mod.see_mechanisms_lockpick_finish(params) end
end

-- DDA activity completion_eoc stand-in (mom_u U.assign_activity): channeled
-- activities that finish with an EOC (PATIENT MOSAIC, Radiation Sterilization).
game.activity_functions["MOM_ACTIVITY_COMPLETE"] = function(params)
  if mod.activity_complete then return mod.activity_complete(params) end
end

-- Spell-cast hooks (BN #10372, nightly 2026-09).  on_spell_try_cast runs when
-- the player starts a cast from the spell menu; returning false refuses it
-- (Nullification).  on_spell_cast runs after a SUCCESSFUL cast resolves
-- (activity_handlers spellcasting_finish), and drives the per-cast
-- opens_spellbook / spellcasting_finish event EOCs.  Only ever return false
-- from try_cast to block -- any other result is ignored.
game.add_hook("on_spell_try_cast", function(params)
  if mod.on_spell_try_cast then return mod.on_spell_try_cast(params) end
end)
game.add_hook("on_spell_cast", function(params)
  if mod.on_spell_cast then mod.on_spell_cast(params) end
end)

-- Bootstrap (power-list registration, save migration).
game.add_hook("on_game_started", function(...)
  if mod.on_game_started then return mod.on_game_started(...) end
end)
game.add_hook("on_game_load", function(...)
  if mod.on_game_load then return mod.on_game_load(...) end
end)
game.add_hook("on_game_save", function(...)
  if mod.on_game_save then return mod.on_game_save(...) end
end)
