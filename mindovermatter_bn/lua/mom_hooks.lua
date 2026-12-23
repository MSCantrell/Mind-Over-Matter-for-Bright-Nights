-- mom_hooks: wires the hook stubs preload.lua registered to real handlers.
-- Called from main.lua as require("lua/mom_hooks")(mod).
return function(mod)
  local util = mod.util

  -- Intuitive Artisan (Clairsentient) polling ids, hoisted once -- see the
  -- on_every_x block below for why this is polled instead of event-dispatched.
  local CRAFT_BONUS_EID = mod.u.eid('effect_clair_craft_bonus')
  local CRAFT_BONUS_BLINDNESS_EID = mod.u.eid('effect_clair_craft_bonus_blindness')
  local ACT_CRAFT = ActivityTypeId.new('ACT_CRAFT')
  local ACT_MULTIPLE_CRAFT = ActivityTypeId.new('ACT_MULTIPLE_CRAFT')

  -- Recurring-EOC registry: id -> {fn, min_turns, max_turns, next_turn, deactivate}
  mod.recurring = mod.recurring or {}

  function mod.on_every_x()
    -- Integer turn numbers throughout: TimePoint has __lt/__eq but no __le,
    -- so >= on TimePoints is unsafe (catalua_bindings.cpp:971).
    local turn = gapi.current_turn():to_turn()
    local you = gapi.get_avatar()

    -- Drain the queue_eocs scheduler.  Entries bound to an activity run that has
    -- since been restarted are dropped (mom_util.entry_is_stale).
    local q = util.queue
    for i = #q, 1, -1 do
      if util.entry_is_stale(q[i]) then
        table.remove(q, i)
      elseif turn >= q[i].fire_turn then
        local entry = table.remove(q, i)
        entry.fn(entry.you or you)
      end
    end

    -- character_finished_activity (restored 2026-11-04).  BN has no Lua hook for an
    -- activity ending, so the six upstream "cancelling X cancels X" EOCs in
    -- mod.gen_events (Gateway attuning, healing trance, sterilization, vitaminosis,
    -- study/learning, Intuitive Artisan) never ran: cancelling a channel left its
    -- effect up, and the queued completion fired later anyway.  Poll the avatar's
    -- activity once a turn and fire the event on any change away from a real
    -- activity.  Runs AFTER the queue drain, so a completion EOC due on the same
    -- turn the activity naturally ends still sees its channeling effect.
    if you then
      local ok, cur = pcall(function()
        local a = you:get_activity()
        return a and a:id_str() or "ACT_NULL"
      end)
      if ok then
        if cur == "" then cur = "ACT_NULL" end
        local last = mod._mom_last_activity
        if last and last ~= cur and last ~= "ACT_NULL" and mod.fire_event_eocs then
          mod.fire_event_eocs("character_finished_activity", you, { activity = last })
        end
        mod._mom_last_activity = cur
      end
    end

    -- Fire due recurring EOCs on their randomized cadence.
    for id, r in pairs(mod.recurring) do
      if r.next_turn == nil then
        r.next_turn = turn + gapi.rng(r.min_turns, r.max_turns)
      elseif turn >= r.next_turn then
        if r.deactivate and r.deactivate(you) then
          mod.recurring[id] = nil
        else
          r.fn(you)
          r.next_turn = turn + gapi.rng(r.min_turns, r.max_turns)
        end
      end
    end

    -- BN's activity_type has no "do_turn_eoc" key (DDA-only); MoM has
    -- exactly one use of it (ACT_PSI_STUDYING_POWER -> EOC_PSI_STUDYING_POWER,
    -- the contemplation grind's per-turn spell-exp tick), so it's dispatched
    -- directly here rather than building a whole activity/EOC manifest for
    -- one entry. The EOC's own condition already gates on
    -- effect_psi_studying_power, so this is a no-op the rest of the time.
    if mod.eoc['EOC_PSI_STUDYING_POWER'] then
      mod.eoc['EOC_PSI_STUDYING_POWER'](you, nil, {})
    end

    -- Intuitive Artisan (Clairsentient): DDA drives "blind while crafting" off
    -- character_starts_activity / character_finished_activity EOC events.
    -- BN's Lua layer has no native hook for either at all (checked
    -- catalua_hooks.cpp -- neither exists), so the transpiled
    -- EOC_CLAIR_CRAFTING_ADD/REMOVE_BLINDNESS_WHEN_CRAFTING pair sat in
    -- mod.gen_events completely undispatched -- the same "remaining events
    -- ... stay dormant" gap noted by the event-dispatch comment further down
    -- (spec §12), not something specific to this power.  Polled here instead,
    -- the same way EOC_PSI_STUDYING_POWER above is: cheap, because it's
    -- gated on effect_clair_craft_bonus first, so it's a single has_effect
    -- check for every psion who isn't channeling Intuitive Artisan.
    -- Edge-triggered off the blindness effect itself so the ADD/REMOVE
    -- messages fire once per transition, not every tick at the workbench.
    if you:has_effect(CRAFT_BONUS_EID) then
      local crafting = you:has_activity(ACT_CRAFT) or you:has_activity(ACT_MULTIPLE_CRAFT)
      local blind = you:has_effect(CRAFT_BONUS_BLINDNESS_EID)
      if crafting and not blind and mod.eoc['EOC_CLAIR_CRAFTING_ADD_BLINDNESS_WHEN_CRAFTING'] then
        mod.eoc['EOC_CLAIR_CRAFTING_ADD_BLINDNESS_WHEN_CRAFTING'](you, nil, { activity = 'ACT_CRAFT' })
      elseif not crafting and blind and mod.eoc['EOC_CLAIR_CRAFTING_REMOVE_BLINDNESS_WHEN_DONE_CRAFTING'] then
        mod.eoc['EOC_CLAIR_CRAFTING_REMOVE_BLINDNESS_WHEN_DONE_CRAFTING'](you, nil, { activity = 'ACT_CRAFT' })
      end
    end

    -- No Go Zone (original fork power): per-turn telekinetic exclusion field.
    -- The tick self-gates on effect_telekinetic_nogozone, so it's a single
    -- has_effect check the rest of the time.
    if mod.eoc['EOC_TELEKIN_NOGOZONE_TICK'] then
      mod.eoc['EOC_TELEKIN_NOGOZONE_TICK'](you, nil, {})
    end

    -- Integrated armor (trait -> worn item): BN has no `integrated_armor`
    -- mutation field, so traits that work by granting a worn item need the
    -- garment put on from here.  Self-throttles to one sweep a minute and gates
    -- on a single has_trait, so it is ~free for non-Photokinetics.
    if mod.u and mod.u.integrated_armor_maintain then
      local ok, err = pcall(mod.u.integrated_armor_maintain, you)
      if not ok then gdebug.log_error("MoM-BN: integrated_armor: " .. tostring(err)) end
    end
    if mod.u and mod.u.psi_dampener_tick then
      local ok, err = pcall(mod.u.psi_dampener_tick, you)
      if not ok then gdebug.log_error("MoM-BN: psi_dampener: " .. tostring(err)) end
    end
    if mod.u and mod.u.telepathic_ward_tick then
      local ok, err = pcall(mod.u.telepathic_ward_tick, you)
      if not ok then gdebug.log_error("MoM-BN: telepathic_ward: " .. tostring(err)) end
    end

    -- Nullification is no longer polled here: since BN's on_spell_try_cast
    -- hook (nightly 2026-09, #10372) it is a cast-time gate -- see
    -- mod.on_spell_try_cast below.
  end

  -- effect_type-linked EOC dispatch tables, keyed by effect type id string.
  -- Hooks fire only for effects carrying the EFFECT_LUA_ON_ADDED /
  -- EFFECT_LUA_ON_REMOVED flags (see preload.lua).
  -- params keys per character_turn.cpp:609: char (Character), effect (Effect).
  mod.effect_added_handlers = mod.effect_added_handlers or {}
  mod.effect_removed_handlers = mod.effect_removed_handlers or {}

  local function effect_key(params)
    -- get_id() -> EffectTypeId; :str() for the bare id (tostring() would
    -- give "EffectTypeId[...]").  TODO 3 resolved: catalua_bindings_effect.cpp:20.
    return params.effect:get_id():str()
  end

  -- Every add/remove the hooks see invalidates mom_math's turn-scoped
  -- maintained_count cache (perf fix 2026-08-14) — this is what catches a
  -- flagged maintained effect expiring naturally, which no Lua write path sees.
  function mod.on_effect_added(params)
    mod.math.maintained_dirty()
    local h = mod.effect_added_handlers[effect_key(params)]
    if h then return h(params.char or params.character, params.effect) end
  end

  function mod.on_effect_removed(params)
    mod.math.maintained_dirty()
    local h = mod.effect_removed_handlers[effect_key(params)]
    if h then return h(params.char or params.character, params.effect) end
  end

  -- Monster twins (params key is `mon`, catalua_bindings.cpp:816); the same
  -- handler tables serve both, so a marker landing on a monster dispatches
  -- its EOC with you = the monster.
  function mod.on_mon_effect_added(params)
    mod.math.maintained_dirty()
    local h = mod.effect_added_handlers[effect_key(params)]
    if h then return h(params.mon, params.effect) end
  end

  -- Per-tick effect hook for monsters (effects flagged EFFECT_LUA_ON_TICK,
  -- monster.cpp process_one_effect).  Used by the monster-side carriers (mom_eoc).
  mod.effect_tick_handlers = mod.effect_tick_handlers or {}
  function mod.on_mon_effect(params)
    local h = mod.effect_tick_handlers[effect_key(params)]
    if h then return h(params.mon, params.effect) end
  end

  function mod.on_mon_effect_removed(params)
    mod.math.maintained_dirty()
    local h = mod.effect_removed_handlers[effect_key(params)]
    if h then return h(params.mon, params.effect) end
  end

  -- Monster death-effect bridge.  gen_mon_death: mon id -> { spell?, level?,
  -- eoc?, message?, one_in? } (from DDA death_function objects BN's loader can't hold).
  -- Fired by preload's on_mon_death hook; guarded so a dying-monster edge case
  -- never surfaces a debugmsg.
  -- `mod.u`, lowercase (main.lua).  This read `mod.U` -- nil -- from the first
  -- release until 2026-12-10, so every U.cast_spell below threw inside its
  -- pcall and NO death spell ever fired; only the messages printed.  The pcall
  -- also hid the error from debug.log.
  local U = mod.u
  local mon_death = require("lua/gen_mon_death")
  function mod.on_mon_death(params)
    local mon = params.mon
    if not mon then return end
    -- `:str()`, NOT tostring(): luna's to_string for a string_id is
    -- "%s[%s]" % (usertype name, id) (catalua_bindings_ids_common.h:55), so
    -- tostring() gives "MtypeId[mon_foo]" and misses every key in mon_death.
    -- This silently disabled all 22 death payloads until 2026-08-01.
    local ok, id = pcall(function() return mon:get_type():str() end)
    if not ok then return end
    local d = mon_death[id]
    if not d then return end
    -- Chance-gated payload: roll first, so the message only announces an
    -- effect that actually happens.
    if d.one_in and U.rng(1, d.one_in) ~= 1 then return end
    if d.message then
      local name = "creature"
      pcall(function() name = mon:get_name() end)
      -- DDA death messages use printf %s / %1$s for the monster's name.
      local msg = d.message:gsub("%%1%$s", name):gsub("%%s", name)
      pcall(function() gapi.add_msg(MsgType.warning, msg) end)
    end
    if d.spell then
      pcall(function() U.cast_spell(mon, d.spell, d.level or 0, nil) end)
    end
    if d.eoc then
      local fn = mod.eoc and mod.eoc[d.eoc]
      if fn then pcall(function() fn(mon, mon, {}) end) end
    end
  end

  -- Melee combat auras (Phase 4): upstream delivered "blind/zap/burn whoever
  -- attacks you (or whoever you attack)" via enchantment hit_me_effect /
  -- hit_you_effect procs attached to a maintained aura effect.  BN effect_types
  -- carry no enchantments, and the leaf attack spells were dropped from the
  -- port, so we re-create the procs off the on_creature_melee_attacked hook.
  --   params (melee.cpp:1762 / monster.cpp:2322): char = attacker,
  --   target = victim, success = did the blow land.
  -- hit_me: the avatar is the victim  -> proc centred on the attacker.
  -- hit_you: the avatar is the attacker -> proc centred on the victim.
  local m, U, J, V = mod.math, mod.u, mod.jmath, mod.vars
  -- Shared INT/nether scaling factor the upstream damage/aoe formulas multiply
  -- through (scaling_factor(int) * nether_attunement_power_scaling).
  local function power_scale(you)
    return J.scaling_factor(you, nil, {}, m.int(you))
         * (V.uget(you, "nether_attunement_power_scaling") or 1)
  end
  -- proc signature: (you, foe, hit_me).  `foe` is the other creature (the
  -- attacker for hit_me, the victim for hit_you); `hit_me` is true when the
  -- avatar was the one struck.
  mod.melee_auras = {
    -- Blinding Radiance (photokinetic_blinding_glare): blast-blind the foe and
    -- everything around it, radius scaled by level/INT/nether, 1-in-3 per hit
    -- (enchant_photokin_blinding_glare hit_you/hit_me, once_in 3).
    {
      effect = "effect_photokin_blinding_glare",
      once_in = 3, hit_me = true, hit_you = true,
      proc = function(you, foe)
        local lvl = math.max(m.spell_level(you, "photokinetic_blinding_glare"), 0)
        local radius = math.min((lvl * 1.2 + 5) * power_scale(you), 40)
        -- Blinding a monster is silent (its "You're blinded!" apply_message is
        -- player-only), so announce a fresh blind ourselves — otherwise the
        -- power looks inert even though effect_cache[VISION_IMPAIRED] is set.
        local fresh = not foe:has_effect(EffectTypeId.new("blind"))
        -- photokin_blinding_glare_attack applied `blind` for 500..2000 "moves"
        -- (add_effect_to_target divides by 100 -> 5..20 turns).
        U.effect_around(foe:get_pos_ms(), radius, "blind",
                        TimeDuration.from_turns(U.rng(5, 20)))
        if fresh then
          U.msg(you, string.format(locale.gettext("Your blinding radiance floods %s's eyes!"), tostring(foe:get_name())), MsgType.good)
        end
      end,
    },
    -- Electric Aura (effect_electrokin_zap_enemies): electric thorns when a
    -- foe hits you, 1-in-2 (enchant_electrokin_zap_enemies, range 1).  Damage
    -- uses upstream's exact level id `electrokinesis_zap_enemies` — which is
    -- unknown (-> level -1), so like upstream it stays a flat ~1-5 hit.
    {
      effect = "effect_electrokin_zap_enemies",
      once_in = 2, hit_me = true, hit_you = false,
      proc = function(you, foe)
        if foe:is_elec_immune() then return end
        local lvl = m.spell_level(you, "electrokinesis_zap_enemies")
        local sc = power_scale(you)
        U.deal_flat_damage(foe, U.rng((lvl / 4 + 1) * sc, (lvl / 2 + 5) * sc), you)
      end,
    },
    -- (Voltaic Strikes melee-electrify proc removed 2026-07-12: the power was
    -- cut in the Electrokinetic retune, replaced by electrokinetic_lightning_strike.)
    -- Fire Aura (effect_pyrokinetic_aura): heat damage + ignite on every hit,
    -- either direction (pyro_aura_attack/attacked, 5-15 / 5-20 * nether).
    {
      effect = "effect_pyrokinetic_aura",
      once_in = 1, hit_me = true, hit_you = true,
      proc = function(you, foe)
        local nether = V.uget(you, "nether_attunement_power_scaling") or 1
        U.deal_flat_damage(foe, U.rng(5, 18) * nether, you)
        foe:add_effect(EffectTypeId.new("onfire"),
                       TimeDuration.from_turns(U.rng(2, 4)), nil, nil)
      end,
    },
    -- Reactive Displacement (effect_teleport_reactive_displacement): blink the
    -- attacker away on every hit.  Reuses the ported EOC verbatim — foe as the
    -- teleport target (`you`), avatar as the caster (`npc`).
    {
      effect = "effect_teleport_reactive_displacement",
      once_in = 1, hit_me = true, hit_you = false,
      proc = function(you, foe)
        local fn = mod.eoc["EOC_TELEPORT_DISPLACEMENT_CHECK"]
        if fn then fn(foe, you, {}) end
      end,
    },
    -- Flickerflash Stance (effect_teleport_warper_combat): 1-in-3 micro-warps,
    -- upstream enchantment on effect_teleport_warper_combat.  2026-12-18: this
    -- entry used to be keyed to effect_teleport_loci_establishment (wrong
    -- effect since the initial release), so holding Loci Establishment blinked
    -- you/your foe 6-10 tiles on hit and Flickerflash never warped at all.
    --  * struck (hit_me_effect warp_chance_attacked, hit_self): YOU hop to a
    --    random spot within 1 tile (short_range_teleport, aoe 1 at level 0).
    --  * land a blow (hit_you_effect warp_chance_attacker, TARGET_TELEPORT):
    --    YOU flicker to a random open tile within 2 of the enemy; the enemy
    --    does not move.  That spell is picker-registered in mom_eoc (BN lacks
    --    TARGET_TELEPORT), so teleport_to the foe's tile with scatter 2 here.
    -- (The upstream DIMENSIONAL_ANCHOR guard is not modelled.)
    {
      effect = "effect_teleport_warper_combat",
      once_in = 3, hit_me = true, hit_you = true,
      proc = function(you, foe, hit_me)
        if hit_me then
          U.cast_spell(you, "teleport_warper_combat_warp_chance_attacked", 0, nil)
        else
          U.teleport_to(you, foe:get_pos_ms(), 2)
        end
      end,
    },
    -- Cyan Elixir shock-back (effect_electrokin_potion): the electrokinesis
    -- potion's `enchant_electrokin_potion` had a hit_me_effect (electro_potion_
    -- attacked: 3-7 * nether electric + a brief daze) that BN's enchantment-less
    -- effects dropped on the floor.  Reproduce it here — jolt + daze anything
    -- that melees you while the elixir is active, every hit.  Elec-immune foes
    -- shrug it off, matching the Electric Aura proc above.
    {
      effect = "effect_electrokin_potion",
      once_in = 1, hit_me = true, hit_you = false,
      proc = function(you, foe)
        if foe:is_elec_immune() then return end
        local nether = V.uget(you, "nether_attunement_power_scaling") or 1
        U.deal_flat_damage(foe, U.rng(3, 7) * nether, you)
        foe:add_effect(EffectTypeId.new("dazed"),
                       TimeDuration.from_turns(U.rng(1, 2)), nil, nil)
      end,
    },
    -- Red Elixir burn-back (effect_pyrokin_potion): the pyrokinesis potion's
    -- `enchant_pyrokin_potion` hit_me_effect (pyro_aura_attacked: 5-20 * nether
    -- heat + ignite) was likewise stripped.  Same shape as the Fire Aura proc
    -- above, but hit_me only (you don't burn things YOU hit with this one).
    {
      effect = "effect_pyrokin_potion",
      once_in = 1, hit_me = true, hit_you = false,
      proc = function(you, foe)
        local nether = V.uget(you, "nether_attunement_power_scaling") or 1
        U.deal_flat_damage(foe, U.rng(5, 20) * nether, you)
        foe:add_effect(EffectTypeId.new("onfire"),
                       TimeDuration.from_turns(U.rng(2, 4)), nil, nil)
      end,
    },
    -- Blue Elixir stutterstep (effect_teleport_potion): the teleportation
    -- potion's `enchant_teleport_potion` had a hit_you_effect (teleport_slow_
    -- monster -> effect_teleport_slow, "Stutterstepping") that warp-slows any
    -- enemy you strike.  BN stripped BOTH the enchant AND effect_teleport_slow's
    -- own SPEED penalty; port_effects.py now rebuilds the effect's speed_mod, so
    -- here we just apply it on each blow YOU land (hit_you, every hit).
    {
      effect = "effect_teleport_potion",
      once_in = 1, hit_me = false, hit_you = true,
      proc = function(you, foe)
        foe:add_effect(EffectTypeId.new("effect_teleport_slow"),
                       TimeDuration.from_turns(U.rng(20, 30)), nil, nil)
      end,
    },
  }
  -- Pre-resolve each aura's EffectTypeId once instead of on every landed
  -- blow (perf fix 2026-08-08).
  for _, aura in ipairs(mod.melee_auras) do aura.eid = EffectTypeId.new(aura.effect) end

  function mod.on_melee_attacked(params)
    if not params or not params.success then return end
    local ok, err = pcall(function()
      local you = gapi.get_avatar()
      if not you then return end
      local attacker, victim = params.char, params.target
      if not attacker or not victim then return end
      -- The avatar is the creature sharing the avatar's tile (exactly one does);
      -- U.is_avatar falls back to true on error, unsafe for monster operands.
      local yp = you:get_pos_ms()
      local function is_you(c)
        local p = c:get_pos_ms()
        return p.x == yp.x and p.y == yp.y and p.z == yp.z
      end
      local hit_me = is_you(victim)
      local hit_you = (not hit_me) and is_you(attacker)
      if not (hit_me or hit_you) then return end

      -- character_takes_damage event-EOC dispatch (2026-08-16).  DDA fires
      -- this for any damage source; BN has no such hook at all (checked
      -- catalua_hooks.cpp) so it stayed on the dead-events list ([[
      -- reference_mom_event_eoc_dispatch_gap]]).  This melee hit is the only
      -- damage source BN's Lua layer can see at all, so it's the only source
      -- covered here -- ranged, thrown, fire, falls, and monster special
      -- attacks still don't fire it.  Six EOCs key off this event: Mind Cry
      -- perk, Photokinetic Dodge cancel, the "canceled by engaging in
      -- combat" maintained-power group (Speed Reader/Aura Sight/Intuitive
      -- Artisan/etc, via EOC_CONDITION_LIST_OF_POWERS_CANCELLED_BY_COMBAT),
      -- Mesmerism/Obscurity breaking on the mesmerized-or-hidden party
      -- getting hit, and the Return From Death HP tracker -- all currently
      -- no-ops without this.  npc=you: two of the six gate on `npc ~= nil`
      -- then read npc's own effects, expecting u and npc to be the same
      -- character (see the doc comment above fire_event_eocs).  Avatar-only,
      -- matching this hook's existing melee-aura scope above -- an NPC or
      -- monster on the receiving end of a hit doesn't run any of this yet.
      if hit_me then
        mod.fire_event_eocs("character_takes_damage", you, {}, you)
      end

      local foe = hit_me and attacker or victim
      for _, aura in ipairs(mod.melee_auras) do
        local dir_ok = (hit_me and aura.hit_me) or (hit_you and aura.hit_you)
        if dir_ok and you:has_effect(aura.eid)
           and (aura.once_in <= 1 or gapi.rng(1, aura.once_in) == 1) then
          aura.proc(you, foe, hit_me)
        end
      end
    end)
    if not ok then
      gdebug.log_error("MoM-BN: on_melee_attacked: " .. tostring(err))
    end
  end

  -- "Canceled by combat" when YOU land a hit (2026-12-19, Discord report:
  -- Lift Vehicle's jack survived rifle fire).  Upstream cancels the
  -- maintained-power group (EOC_CONDITION_LIST_OF_POWERS_CANCELLED_BY_COMBAT:
  -- lifting jack, Enhance Strength, Levitation, Speed Reader, Aura Sight...)
  -- on character_takes_damage OR monster_takes_damage, run on the ATTACKER
  -- (alpha_talker npc).  BN fires neither event; the takes-damage half rides
  -- on_melee_attacked above, so landing a hit -- melee, gun, or thrown --
  -- never canceled anything.  BN's on_creature_attacked_by_character fires
  -- for every character hit (creature.cpp projectile hit, melee.cpp; params
  -- char/target/success), so dispatch here.  A miss deals no damage, so it
  -- doesn't count (as upstream).  The generated MONSTER_DAMAGE_CHECK would
  -- strip effects off the monster (the transpiler dropped alpha_talker), so
  -- call the toggle directly on the avatar.  Deferred to the turn tick: the
  -- toggle removes summoned tools (the jack) and must not run mid-attack.
  -- The same event also broke Mesmerism / Obscurity on the struck monster;
  -- those only touch effects, so they run now.
  function mod.on_attacked_by_character(params)
    if not params or not params.success then return end
    local ok, err = pcall(function()
      local you = gapi.get_avatar()
      local attacker, victim = params.char, params.target
      if not you or not attacker or not victim then return end
      local yp, ap = you:get_pos_ms(), attacker:get_pos_ms()
      if not (ap.x == yp.x and ap.y == yp.y and ap.z == yp.z) then return end
      if not mod.combat_cancel_queued then
        mod.combat_cancel_queued = true
        util.queue_eoc(function(y)
          mod.combat_cancel_queued = false
          local test = mod.eoc["EOC_CONDITION_LIST_OF_POWERS_CANCELLED_BY_COMBAT"]
          local toggle = mod.eoc["EOC_POWER_TOGGLE_REMOVE_EFFECTS"]
          if test and toggle and test(y, y, {}) then toggle(y, y, {}) end
        end, you, 0)
      end
      local mon = victim.as_monster and victim:as_monster() or nil
      if mon then
        for _, id in ipairs({ "EOC_TELEPATH_MESMERISM_REMOVAL_MONSTER",
                              "EOC_TELEPATH_OBSCURITY_REMOVAL_MONSTER" }) do
          local f = mod.eoc[id]
          if f then f(mon, you, {}) end
        end
      end
    end)
    if not ok then
      mod.combat_cancel_queued = false
      gdebug.log_error("MoM-BN: on_attacked_by_character: " .. tostring(err))
    end
  end

  -- Warped Strikes (teleport_warped_strikes) --------------------------------
  -- Now a native enchantment: BN nightly 2026-09 (#10089) added REACH_RANGE,
  -- and port_carriers maps DDA's MELEE_RANGE_MODIFIER onto REACH_RANGE_ARMED +
  -- REACH_RANGE_UNARMED on the power's carrier traits (+1..+4 tiles by level,
  -- armed AND unarmed, as upstream).  Until then this file stamped
  -- REACH_ATTACK/REACH3 onto the wielded weapon every turn and recorded what
  -- it added in the item var mom_warped_flags.  Saves from that era can still
  -- hold a weapon carrying our flags, so strip them once on load.
  local warped_flag_cache = {}
  local function warped_fid(name)
    local f = warped_flag_cache[name]
    if not f then f = JsonFlagId.new(name); warped_flag_cache[name] = f end
    return f
  end
  function mod.warped_strikes_legacy_cleanup(you)
    if not you or V.uget(you, "mom_warped_managing") ~= 1 then return end
    for _, it in ipairs(you:all_items(false)) do
      local rec = it:get_var_str("mom_warped_flags", "")
      if rec ~= "" then
        for name in rec:gmatch("[^,]+") do it:unset_flag(warped_fid(name)) end
        it:set_var_str("mom_warped_flags", "")
      end
    end
    V.uset(you, "mom_warped_managing", 0)
  end

  -- Marker-bridge dispatch (Phase 2): an EOC-backed spell applies its
  -- generated mom_cast_<spell_id> marker; when that lands, run the translated
  -- EOC from mod.eoc.  The lookup happens at fire time so Phase 3 transpiler
  -- output can fill mod.eoc without touching this wiring.  EOC signature is
  -- (you, npc, ctx); the cast-map entry rides in ctx.
  -- EOC signature is (you, npc, ctx) with DDA semantics you = spell TARGET,
  -- npc = CASTER.  The hook can't recover the caster, so we pass the avatar:
  -- correct for every player cast (self-casts included, where you == npc);
  -- an NPC psion's marker would misattribute to the player (accepted — MoM
  -- NPC enemies attack via monster spells, not these EOCs).
  -- A mom_cast_* marker is a one-shot dispatch token: the spell applies it, its
  -- EFFECT_LUA_ON_ADDED fires the INITIATE, and that's its whole job.  But BN
  -- only fires on_added when an effect is *newly* added (character_turn.cpp
  -- process_one_effect gates the hook on is_new); re-adding a marker that is
  -- still live -- its ~1-turn spell duration hasn't elapsed -- just bumps the
  -- duration and silently no-ops.  So a SECOND cast within the same turn never
  -- re-runs the INITIATE and the power looks dead.  Phase exposed this: cancel
  -- its target picker (an invalid/aborted cast leaves you standing in place with
  -- moves to spare) and immediately recast, and the recast offered no targeting
  -- UI at all.  Consume the token right after dispatch so every cast lands as a
  -- fresh add and re-fires.  remove_effect only flags is_removed (creature.cpp),
  -- and these markers carry no ON_REMOVED hook, so this can't recurse or
  -- invalidate the effect mid-add.
  local function consume_marker(you, marker)
    if you and marker then
      pcall(function() you:remove_effect(EffectTypeId.new(marker)) end)
    end
  end

  -- Invoke an INITIATE/dispatch EOC, swallowing the U.cancel_cast signal so an
  -- aborted target pick (Esc) runs no downstream effects/messages and logs
  -- nothing.  Real errors are still surfaced (once) rather than propagating into
  -- the C++ effect hook as an uncaught Lua error.
  local function dispatch_eoc(fn, you, ctx)
    if not fn then return nil end
    local ok, res = pcall(fn, you, gapi.get_avatar(), ctx or {})
    if ok then return res end
    if mod.u.is_cancel(res) then return nil end
    gdebug.log_warn("MoM-BN: EOC dispatch error: " .. tostring(res))
    return nil
  end

  -- Event-EOC dispatch (DDA `eoc_type: EVENT` keyed by `required_event`).  All
  -- such EOCs are transpiled into mod.eoc; the transpiler groups their ids by
  -- event in mod.gen_events.  DDA semantics: u = the avatar, no beta talker
  -- (npc is nil) for most events -- BUT a few single-actor events (confirmed
  -- for character_takes_damage, 2026-08-16: EOC_PSI_NO_COMBAT_POWER_CHARACTER_
  -- DAMAGE_CHECK and EOC_TELEPATH_OBSCURITY_REMOVAL_CHARACTER both gate on
  -- `npc ~= nil` then read npc:has_effect(...)) were authored expecting u and
  -- npc to be the SAME character, so callers for those pass npc=you.  Each EOC
  -- self-gates regardless.  Defined here (ahead of the cast-map loop) so the
  -- cast handlers below can fire per-cast events; the game_start/game_begin
  -- callers further down capture this same local.
  local function fire_event_eocs(event, you, ctx, npc)
    for _, id in ipairs((mod.gen_events or {})[event] or {}) do
      local fn = mod.eoc[id]
      if fn then
        local ok, err = pcall(fn, you, npc, ctx or {})
        if not ok then
          gdebug.log_error("MoM-BN: event " .. event .. " -> " .. id ..
                           ": " .. tostring(err))
        end
      end
    end
  end
  mod.fire_event_eocs = fire_event_eocs

  -- Synthesize DDA's per-cast events for one psi power.  BN has no spell-cast
  -- hook (catalua_hooks.cpp), so a top-level schooled psi cast is detected by a
  -- caster-side marker (a self buff's own INITIATE marker, or a generated
  -- finish-tag for offensive powers) and THIS fires the whole cost/attunement/
  -- metaphysics/consequence EOC class at once — opens_spellbook first (it sets
  -- the attunement power-scaling that spellcasting_finish's gain formula reads),
  -- then spellcasting_finish.  ctx mirrors event_spec<spellcasting_finish>:
  -- success = 1 (a psionic cast doesn't spell-fail; channeling failure is its
  -- own attunement/weather-gated roll), difficulty/school/spell from the cast
  -- map.  V.gget('false') is 0, so success = 1 makes the success paths fire and
  -- leaves the fail-only backfire paths quiet.
  local function fire_spell_cast_events(you, entry, spell_id)
    if not (you and entry and entry.finish and entry.school) then return end
    local ctx = { school = entry.school, difficulty = entry.difficulty or 0,
                  spell = spell_id, success = 1 }
    fire_event_eocs("opens_spellbook", you, ctx)
    fire_event_eocs("spellcasting_finish", you, ctx)
  end
  mod.fire_spell_cast_events = fire_spell_cast_events  -- for hand modules (mom_locate)

  mod.cast_map = require("lua/gen_cast_map")

  -- ---- Nullification: refuse psi casts while a NO_PSIONICS effect is on ----
  --
  -- "You can't use your powers."  Until BN nightly 2026-09 this was
  -- unenforceable: spell::can_cast checks only components and energy, and
  -- there was no spell-cast hook, so the port emptied the spellbook every turn
  -- (forget_spell + an xp stash restored on exit).  BN #10372 added the
  -- on_spell_try_cast hook (handle_action.cpp try_cast_spell): returning false
  -- refuses the cast before the casting activity starts.  So the powers simply
  -- stay in the book and the cast is refused -- no per-turn poll, no spellbook
  -- surgery, nothing to restore, nothing to lose on a crash.
  --
  -- Scope: only casts the player starts from the spell menu go through
  -- try_cast_spell; NPC and item/fake-spell casts don't.  That matches the old
  -- poll, which only ever ran on the avatar.
  mod.psi_powers = require("lua/gen_psi_powers")

  local NULLIFY_EFFECTS = {
    "effect_psi_null",         -- fd_nullifying_field / anti-psi zombies
    "effect_psi_null_unbound", -- same, minus the self-removal
    "effect_psi_neutralized",  -- 24h "something is interfering with your psionics"
  }
  -- The other NO_PSIONICS carriers are deliberately NOT here.
  -- effect_psi_too_much_pain_cant_channel has its own gate (PAIN_GATE_EOCS below).
  -- psi_stunned is NOT gated anywhere: its NO_SPELLCASTING/NO_PSIONICS flags are
  -- DDA engine flags BN doesn't have, so a psi-stunned player can still cast.
  -- Add it to NULLIFY_EFFECTS (with a stun message) if that should change.
  -- effect_clair_astral_projection is supposed to leave some powers usable,
  -- effect_psi_turn_off_powers lasts one second and only exists to drop
  -- maintained powers, and effect_monster_telekinetic_aegis is a monster effect.
  local NULLIFY_EIDS = {}
  for _, id in ipairs(NULLIFY_EFFECTS) do NULLIFY_EIDS[#NULLIFY_EIDS + 1] = EffectTypeId.new(id) end

  local function nullify_active(you)
    for _, eid in ipairs(NULLIFY_EIDS) do
      if you:has_effect(eid) then return true end
    end
    return false
  end

  -- Pain gate.  Upstream hangs EOC_PAIN_DISABLES_PSI (and the Heart of Fire
  -- scenario's variant) on opens_spellbook: past the pain threshold it adds the
  -- 0-second effect_psi_too_much_pain_cant_channel, whose NO_PSIONICS flag DDA's
  -- engine honors for the cast being started.  BN has no such flag, and the port
  -- fires opens_spellbook from on_spell_cast -- AFTER the cast resolves -- so the
  -- message appeared but the power went off anyway.  Run the gate EOCs here,
  -- before the cast, and refuse it if the effect is on.  The effect's own
  -- apply_message is the player-facing line; a 0-duration effect is still added
  -- (and shown) and BN clears it on the next turn.
  local PAIN_GATE_EOCS = { "EOC_PAIN_DISABLES_PSI",
                           "EOC_MOM_SCEN_HEART_OF_FIRE_PAIN_DISABLES_PSI" }
  local PAIN_EID = EffectTypeId.new("effect_psi_too_much_pain_cant_channel")

  local STOP_SPELLS = { classless_toggleable_concentration_end = true,
                        classless_specific_concentration_end = true }

  local function pain_blocks(who)
    -- Already on (a second try in the same turn): the gate EOCs skip, so say it.
    if who:has_effect(PAIN_EID) then
      mod.u.msg(who, "You're in so much pain you can't concentrate to use your powers!",
                MsgType.bad, nil)
      return true
    end
    for _, id in ipairs(PAIN_GATE_EOCS) do
      local fn = mod.eoc[id]
      if fn then
        local ok, err = pcall(fn, who, nil, {})
        if not ok then
          gdebug.log_error("MoM-BN: pain gate " .. id .. ": " .. tostring(err))
        end
      end
    end
    return who:has_effect(PAIN_EID)
  end

  -- params: char (the caster), spell (Spell).  Return false to refuse; return
  -- nothing otherwise (a non-false result never blocks).
  -- Extended Channeling's slow cast (user report 2026-11-20: "my spells still
  -- say 15 moves, no change with it on or off").  Upstream does it with
  -- u_spellcasting_adjustment('casting_time', PSIONIC) = 4 (x5 total) on
  -- opens_spellbook; BN has no spellcasting adjustments and no enchantment
  -- that touches spell::casting_time, so the port dropped it and the power
  -- was only ever faster-than-advertised.  Its other two halves (easier
  -- success roll, less Nether Attunement) are in gen_jmath / gen_eoc.
  -- BN fixes the casting activity's length from the spell type, and a cast
  -- under ~100 moves finishes before any per-turn tick could stretch it, so
  -- the extra 4x is spent here instead, as a move debt taken just before the
  -- casting activity starts: you wait first, then the power resolves, the same
  -- order as upstream.  The spell menu's time can't show it (no binding).
  -- Base time = spell::casting_time's leveled formula; encumbrance, the
  -- armed x1.5 and stat scaling are left out (psionic powers are mostly
  -- NO_HANDS/NO_LEGS).  This hook only sees casts from the spell menu.
  local EXT_CHANNEL = MutationBranchId.new("PSI_EXTENDED_CHANNELING_active")
  mod.EXTENDED_CHANNELING_EXTRA = 4   -- extra multiples of the cast time
  local function base_cast_moves(sp)
    local ty = sp.id:obj()
    local b, f = ty.base_casting_time, ty.final_casting_time
    local t = b + ty.casting_time_increment * sp:get_level()
    if b < f then t = math.min(f, t) elseif b > f then t = math.max(f, t) else t = b end
    return math.max(0, math.floor(t + 0.5))
  end
  local function extend_channeling(who, sp)
    local ok, err = pcall(function()
      if not who:has_trait(EXT_CHANNEL) then return end
      local extra = base_cast_moves(sp) * mod.EXTENDED_CHANNELING_EXTRA
      if extra > 0 then who:mod_moves(-extra) end
    end)
    if not ok then gdebug.log_error("MoM-BN: extended channeling: " .. tostring(err)) end
  end

  -- ---- Extended / Torrential Channeling toggles (2026-11-20 E) -------------
  -- Both are "active" traits the player switches on in the mutations menu.
  -- Upstream's activated_eocs / deactivated_eocs add or remove the hidden
  -- PSI_*_CHANNELING_active trait that every effect reads (gen_jmath success
  -- modifiers, attunement gain, consequence thresholds, power scaling, the
  -- Extended slow cast).  BN mutations have no activation EOCs, so the port's
  -- EOC_PSI_*_CHANNELING_ON/OFF were never called and neither mode ever did
  -- anything (only the Cascade Stone, which adds Torrential's _active trait
  -- directly, could switch it on).  This polls BN's own toggle state
  -- (has_active_mutation) every turn and at cast time and keeps the _active
  -- traits in step, with upstream's messages and rules:
  --   * the two are exclusive; the one switched on last wins;
  --   * the Cascade Stone holds Torrential open: it can't be cut off, and
  --     Extended can't start, until the stone's effect ends (its wear-off
  --     EOC drops the _active trait; the toggle puts it back if still on).
  local EXT_BASE = MutationBranchId.new("PSI_EXTENDED_CHANNELING")
  local TOR_BASE = MutationBranchId.new("PSI_TORRENTIAL_CHANNELING")
  local TOR_ACTIVE = MutationBranchId.new("PSI_TORRENTIAL_CHANNELING_active")
  local CASCADE = EffectTypeId.new("effect_mom_cascade_stone")
  local chan_prev = nil   -- { ext = bool, tor = bool }: toggle states last seen

  local function sync_channeling(you)
    if not you then return end
    local ok, err = pcall(function()
      local has_ext, has_tor = you:has_trait(EXT_BASE), you:has_trait(TOR_BASE)
      if not (has_ext or has_tor or you:has_trait(EXT_CHANNEL) or you:has_trait(TOR_ACTIVE)) then
        return
      end
      local ext = has_ext and you:has_active_mutation(EXT_BASE)
      local tor = has_tor and you:has_active_mutation(TOR_BASE)
      local cascade = you:has_effect(CASCADE)
      -- first look this session: take the toggles as they are (no transition
      -- messages for the cascade lock; the _active traits still get synced)
      local prev = chan_prev or { ext = ext, tor = tor }
      local msg = function(t, ty) mod.u.msg(you, t, ty, nil) end

      if ext and (tor or cascade) then
        if cascade and not prev.ext then
          you:deactivate_mutation(EXT_BASE); ext = false
          msg("The Nether is pouring through you too fast to slow it down.", MsgType.bad)
        elseif prev.tor and not prev.ext then
          you:deactivate_mutation(TOR_BASE); tor = false     -- Extended just switched on
        else
          you:deactivate_mutation(EXT_BASE); ext = false     -- Torrential just switched on
        end
      end
      if tor and cascade and not prev.tor and you:has_trait(TOR_ACTIVE) then
        msg("No matter how you try, you cannot draw more deeply on the Nether than you already are.", MsgType.mixed)
      end
      if prev.tor and not tor and cascade and has_tor then
        msg("You attempt to cut off the flow of Nether power but it's locked open!", MsgType.bad)
      end

      local ext_now = you:has_trait(EXT_CHANNEL)
      if ext and not ext_now then
        mod.u.set_mutation(you, "PSI_EXTENDED_CHANNELING_active")
        msg("You begin to take more care in channeling your powers.", MsgType.good)
      elseif not ext and ext_now then
        mod.u.unset_mutation(you, "PSI_EXTENDED_CHANNELING_active")
        msg("You return to your previous speed in channeling your powers.", MsgType.neutral)
      end
      local tor_now = you:has_trait(TOR_ACTIVE)
      if tor and not tor_now then
        mod.u.set_mutation(you, "PSI_TORRENTIAL_CHANNELING_active")
        msg("You begin drawing deeply on the Nether.", MsgType.good)
      elseif not tor and tor_now and not cascade then
        mod.u.unset_mutation(you, "PSI_TORRENTIAL_CHANNELING_active")
        msg("You cut off the overflow of Nether power.", MsgType.neutral)
      end
      chan_prev = { ext = ext, tor = tor }
    end)
    if not ok then gdebug.log_error("MoM-BN: channeling sync: " .. tostring(err)) end
  end
  mod.sync_channeling = sync_channeling
  mod.recurring["MOM_CHANNELING_SYNC"] = {
    min_turns = 1, max_turns = 1,
    fn = function(you) sync_channeling(you) end,
  }

  -- ---- Caster-level boosts: the Nether power boosts (2026-11-20) -----------
  -- Upstream raises caster level per school with u_spellcasting_adjustment
  -- ('caster_level', school) on opens_spellbook: +2 near a Nether-related site
  -- (EOC_YOU_ARE_NEAR_NETHER_POWER_BOOST), +4 inside one (..._IN_NETHER_...),
  -- +3 during a Nether Attunement power surge (EOC_NETHER_ATTUNEMENT_BOOST).
  -- DDA sums them and clamps to 0..max level (known_magic::
  -- evaluate_opens_spellbook_data).  The port dropped all of it ("Phase 4"):
  -- the location checks ran on every cast and changed nothing.
  -- BN has no temporary level adjustment, so the spell's real level is raised
  -- for the length of the cast: set_level(L + bonus) at try_cast (before the
  -- casting activity takes its length), held through spellcasting_finish (the
  -- fail roll, effects, stamina cost and XP all read it, as DDA's effective
  -- level did), and put back at on_spell_cast.  XP the cast earned is kept:
  -- restore = xp_before + (xp_now - xp_boosted).  Because the power's own Lua
  -- formulas read m.spell_level during the effect, the boost reaches them too;
  -- that is stronger than DDA, where u_spell_level ignored the adjustment.
  -- Learning must NOT see boosted levels, so the per-turn tick (autolearn and
  -- the other learn checks) and the post-cast learning events run with the
  -- real level.  A failed or interrupted cast never reaches on_spell_cast,
  -- so the tick restores once the casting activity is gone.  The pending
  -- restore is mirrored in a character value, so a save taken mid-cast is
  -- fixed up on the next tick after loading.
  local CL_SCHOOLS = {
    BIOKINETIC = true, CLAIRSENTIENT = true, ELECTROKINETIC = true,
    PHOTOKINETIC = true, PYROKINETIC = true, TELEKINETIC = true,
    TELEPATH = true, TELEPORTER = true, VITAKINETIC = true,
  }
  local MATRIX_FLAG = {
    BIOKINETIC = "MATRIX_CRYSTAL_BIOKINESIS", CLAIRSENTIENT = "MATRIX_CRYSTAL_CLAIRSENTIENCE",
    ELECTROKINETIC = "MATRIX_CRYSTAL_ELECTROKINESIS", PHOTOKINETIC = "MATRIX_CRYSTAL_PHOTOKINESIS",
    PYROKINETIC = "MATRIX_CRYSTAL_PYROKINESIS", TELEKINETIC = "MATRIX_CRYSTAL_TELEKINESIS",
    TELEPATH = "MATRIX_CRYSTAL_TELEPATHY", TELEPORTER = "MATRIX_CRYSTAL_TELEPORTATION",
    -- no VITAKINETIC: merged into Biokinesis, and there is no such crystal flag
  }
  local SURGE = EffectTypeId.new("effect_nether_attunement_power_surge")
  local BOOST_VAR = "mom_caster_boost"   -- "spell_id;xp_before;xp_boosted"
  local boost = nil                      -- { key, before, boosted, applied }

  local function cond(id, you)
    local C = mod.eoc_conds or {}
    local f = C[id]
    if not f then return false end
    local ok, r = pcall(f, you, nil, {})
    return ok and r and true or false
  end

  -- Total caster-level bonus for a school right now, plus what it came from.
  function mod.caster_level_bonus(you, school)
    if not CL_SCHOOLS[school] then return 0, "" end
    local b, why = 0, {}
    if you:has_effect(SURGE) then b = b + 3; why[#why + 1] = "surge+3" end
    if cond("EOC_CONDITION_NEAR_NETHER_RELATED_LOCATION", you) then
      b = b + 2; why[#why + 1] = "near+2"
    end
    if cond("EOC_CONDITION_YOU_ARE_IN_NETHER_LOCATION", you) then
      b = b + 4; why[#why + 1] = "in+4"
    end
    -- EOC_<SCHOOL>_MATRIX_BOOST (2026-11-20 C): +6 to a school while you
    -- WIELD its matrix crystal and have the school (u_has_wielded_with_flag;
    -- carrying it in the pack doesn't count).
    local flag = MATRIX_FLAG[school]
    if flag and you:has_trait(MutationBranchId.new(school)) then
      local ok, held = pcall(function()
        for _, it in ipairs(you:wielded_items()) do
          if mod.u.item_has_flag(it, flag) then return true end
        end
        return false
      end)
      if ok and held then b = b + 6; why[#why + 1] = "crystal+6" end
    end
    return b, table.concat(why, ",")
  end

  local function boost_spell(you, key)
    return you:get_magic():get_spell(SpellTypeId.new(key))
  end

  local function boost_restore(you)
    if not boost or not boost.applied then return end
    local ok, err = pcall(function()
      local s = boost_spell(you, boost.key)
      local earned = s:xp() - boost.boosted
      s:set_exp(math.floor(boost.before + math.max(earned, 0)))
    end)
    if not ok then gdebug.log_error("MoM-BN: caster boost restore: " .. tostring(err)) end
    boost.applied = false
  end

  local function boost_reapply(you)
    if not boost or boost.applied then return end
    pcall(function() boost_spell(you, boost.key):set_exp(boost.boosted) end)
    boost.applied = true
  end

  local function boost_clear(you)
    boost_restore(you)
    boost = nil
    pcall(function() you:set_value(BOOST_VAR, "") end)
  end

  local function apply_caster_boost(you, sp, key)
    if boost then boost_clear(you) end
    local entry = mod.cast_map[key]
    local school = entry and entry.school
    local bonus, why = mod.caster_level_bonus(you, school)
    if bonus <= 0 then return end
    local ok, err = pcall(function()
      local s = boost_spell(you, key)
      local lvl = s:get_level()
      local target = math.min(lvl + bonus, sp.id:obj().max_level)
      if target <= lvl then return end
      local before = s:xp()
      s:set_level(target)
      boost = { key = key, before = before, boosted = s:xp(), applied = true }
      you:set_value(BOOST_VAR, key .. ";" .. before .. ";" .. boost.boosted)
      gdebug.log_info(string.format("MoM-BN: caster boost %s %d->%d (%s)", key, lvl, target, why))
    end)
    if not ok then
      gdebug.log_error("MoM-BN: caster boost: " .. tostring(err))
      boost_clear(you)
    end
  end
  mod.caster_boost_state = function() return boost end   -- tests / console

  -- Learning reads real levels: unboost around the per-turn tick, and finish
  -- the restore once the casting activity has ended (fail/interrupt path).
  do
    local inner_tick = mod.on_every_x
    function mod.on_every_x(...)
      local you = gapi.get_avatar()
      if you and not boost then
        -- leftover from a save made mid-cast (or a crash): restore once
        local ok, v = pcall(function() return you:get_value(BOOST_VAR) end)
        if ok and v and v ~= "" then
          local key, before, boosted = v:match("^([^;]+);(%-?%d+);(%-?%d+)$")
          if key then
            boost = { key = key, before = tonumber(before), boosted = tonumber(boosted), applied = true }
          end
          boost_clear(you)
        end
      end
      if you and boost then
        local casting = false
        pcall(function()
          local a = you:get_activity()
          casting = a ~= nil and a:id_str() == "ACT_SPELLCASTING"
        end)
        if not casting then boost_clear(you) end
      end
      if you then boost_restore(you) end
      local ok, err = pcall(inner_tick, ...)
      if you then boost_reapply(you) end
      if not ok then error(err, 0) end
    end
  end

  -- The post-cast learning events (insights, "level N leads to X") also run
  -- on real levels.  Wraps the local used by every dispatch site below.
  do
    local inner_fire = fire_spell_cast_events
    fire_spell_cast_events = function(you, entry, spell_id)
      local had = boost and boost.applied
      if had then boost_restore(you) end
      inner_fire(you, entry, spell_id)
      if had then boost_reapply(you) end
    end
    mod.fire_spell_cast_events = fire_spell_cast_events
  end

  function mod.on_spell_try_cast(params)
    local who, sp = params.char, params.spell
    if not (who and sp) then return end
    local ok, key = pcall(function() return sp.id:str() end)
    if not ok or not mod.psi_powers[key] then return end
    -- 2026-11-22 (user): letting go is not using a power.  Stop Concentrating
    -- skips the pain and nullification gates ("You're in too much pain to stop
    -- concentrating?  No.").  It has no school, so none of the cast setup
    -- below applies to it either.
    if STOP_SPELLS[key] then return end
    if mod.u.psi_dampened(who) then
      mod.u.msg(who,
        locale.gettext("You reach for the power, but the crystal on your brow drinks it away.  You can't use psionics while wearing this."),
        MsgType.bad, nil)
      return false
    end
    if nullify_active(who) then
      mod.u.msg(who, "You reach for the power, but something smothers it.  "
        .. "Your psionics are nullified.", MsgType.bad, nil)
      return false
    end
    if pain_blocks(who) then return false end
    -- the mode toggled this turn counts for this cast, and the attunement
    -- power scaling is set BEFORE the cast as upstream's opens_spellbook did
    -- (fire_spell_cast_events runs it again after, which only matters for
    -- attunement gain)
    sync_channeling(who)
    pcall(mod.eoc["EOC_PSIONICS_SET_NETHER_ATTUNEMENT_BOOST"], who, nil, {})
    apply_caster_boost(who, sp, key)   -- first: the cast time below reads the level
    extend_channeling(who, sp)
  end

  -- Legacy migration: saves made under the old spellbook-emptying scheme may
  -- still hold a stash of forgotten powers (character value
  -- mom_nullified_powers, "spell=xp;...").  Hand them back once on load.
  -- spell::get_level() is derived purely from xp, so restoring the xp restores
  -- the level.  Clear the stash FIRST so a throw partway can't double-restore.
  local STASH_KEY = "mom_nullified_powers"
  function mod.nullification_restore_legacy(you)
    if not you or not you.get_magic then return end
    local stash = you:get_value(STASH_KEY) or ""
    if stash == "" then return end
    local km = you:get_magic()
    if not km then return end
    you:set_value(STASH_KEY, "")
    you:set_value("mom_nullified_grace", "")
    local n = 0
    for key, xp in stash:gmatch("([^=;]+)=(%-?%d+)") do
      local sid = SpellTypeId.new(key)
      if not km:knows_spell(sid) then
        km:learn_spell(sid, you, true)  -- force: skips the class-trait gate
      end
      if km:knows_spell(sid) then
        -- math.floor: set_exp binds void(int) and sol2 rejects decimals.
        km:get_spell(sid):set_exp(math.floor(tonumber(xp) or 0))
        n = n + 1
      end
    end
    if n > 0 then
      mod.u.msg(you, "Your powers settle back into place.", MsgType.good, nil)
    end
  end
  -- INITIATE dispatch: a cast marker landing runs the power's translated EOC.
  -- Registered for every markered entry (eoc may be nil — a finish="initiate"
  -- self buff with no INITIATE still needs the event fired).  For self buffs
  -- the marker lands on the caster, so `you` here is the caster.
  for spell_id, entry in pairs(mod.cast_map) do
    if entry.marker then
      mod.effect_added_handlers[entry.marker] = function(you, _eff)
        local ok
        if entry.eoc then
          local fn = mod.eoc[entry.eoc]
          if fn then
            ok = dispatch_eoc(fn, you, { spell_id = spell_id, entry = entry })
          else
            gdebug.log_info("MoM-BN: " .. spell_id .. " -> " .. entry.eoc .. " (not yet ported)")
            gapi.add_msg("[MoM] " .. spell_id .. ": this power is not yet ported.")
          end
        end
        consume_marker(you, entry.marker)
        if entry.finish == "initiate" then
          fire_spell_cast_events(you, entry, spell_id)
        end
        return ok
      end
    end
  end

  -- Path B: offensive / non-self top-level psi powers can't tag the caster via
  -- their INITIATE marker (it lands on the target, or there is none).  Until
  -- BN nightly 2026-09 the generator hung a hidden self-cast finish-tag spell
  -- (momfincast_<id>) off each one's extra_effects to land a momfin_<id>
  -- marker on the caster.  BN #10372's on_spell_cast hook reports every
  -- successful cast directly (after effects, cost and xp -- the same point the
  -- extra_effects tag used to fire), so the 72 tag spells + 72 marker effects
  -- are gone and this is a table lookup.  "initiate" entries are untouched:
  -- their marker also runs the power's INITIATE EOC, and the events must
  -- follow it (opens_spellbook/spellcasting_finish read state it sets).
  function mod.on_spell_cast(params)
    local who, sp = params.char, params.spell
    if not (who and sp) then return end
    local ok, key = pcall(function() return sp.id:str() end)
    if not ok then return end
    local entry = mod.cast_map[key]
    if entry and entry.finish == "tag" then
      fire_spell_cast_events(who, entry, key)
    end
    -- the cast is fully resolved (cost and XP included): drop the boost
    if boost and boost.key == key then boost_clear(who) end
  end

  -- No Go Zone (original fork power) isn't in the transpiled cast_map, so wire
  -- its cast marker to its INITIATE by hand -- same shape as the loop above.
  mod.effect_added_handlers["mom_cast_telekinetic_nogozone"] = function(you, _eff)
    local ok = dispatch_eoc(mod.eoc["EOC_TELEKIN_NOGOZONE_INITIATE"], you, {})
    consume_marker(you, "mom_cast_telekinetic_nogozone")
    return ok
  end

  -- Acquisition (original fork power): a Telekinetic who has developed some
  -- fine control -- Force Shove at level 3+ -- eventually intuits No Go Zone,
  -- granted once at a slow cadence.  Kept out of the transpiled RNG learning
  -- pool on purpose; pcall-guarded so a bad turn can never break on_every_x.
  mod.recurring["MOM_NOGOZONE_LEARN"] = {
    min_turns = 8000, max_turns = 18000,
    fn = function(you)
      pcall(function()
        if not you then return end
        local km = you:get_magic()
        if you:has_trait(MutationBranchId.new("TELEKINETIC"))
           and mod.math.spell_level(you, "telekinetic_push") >= 3
           and not km:knows_spell(SpellTypeId.new("telekinetic_nogozone")) then
          mod.u.set_spell_level(you, "telekinetic_nogozone", 1)
          mod.u.power_learned_msg(you, locale.gettext("A new configuration of force resolves in your mind: you could hold a clear space around yourself at will."), mod.u.spell_name("telekinetic_nogozone"))
        end
      end)
    end,
  }

  -- Circuit Sense (original fork power): cast marker -> INITIATE, by hand (not
  -- in the transpiled cast_map).
  mod.effect_added_handlers["mom_cast_electrokinetic_circuit_sense"] = function(you, _eff)
    local ok = dispatch_eoc(mod.eoc["EOC_ELECTROKIN_CIRCUIT_SENSE_INITIATE"], you, {})
    consume_marker(you, "mom_cast_electrokinetic_circuit_sense")
    return ok
  end

  -- Mass Hydrothermosis (original fork capstone; id pyrokinetic_aoe_blast, which
  -- REPLACES DDA "Hellfire").  Hand power in fork_powers.json, not in the
  -- transpiled cast_map, so wire its cast marker by hand: boil every monster in
  -- line of sight (U.mass_hydrothermosis), consume the marker, then fire the
  -- per-cast attunement/cost events -- it's a top-level offensive psi cast and
  -- should build nether pressure exactly like a generated finish="tag" power.
  -- The synthetic {school, difficulty, finish} entry is all fire_spell_cast_events
  -- reads.  Acquisition rides the auto-learn map (gen_learn_map keeps the
  -- inherited pyrokinetic_aoe_blast slot + prereqs), so no hand learner is needed.
  mod.effect_added_handlers["mom_cast_pyrokinetic_aoe_blast"] = function(you, _eff)
    local ok = pcall(mod.u.mass_hydrothermosis, you)
    consume_marker(you, "mom_cast_pyrokinetic_aoe_blast")
    fire_spell_cast_events(you,
      { school = "PYROKINETIC", difficulty = 9, finish = "tag" },
      "pyrokinetic_aoe_blast")
    return ok
  end

  -- Kinetic Trap / Pyrolytic Trap (original fork powers, 2026-11-07).
  --
  -- Cast: the spell is a do-nothing ground target_attack (range 1); its
  -- `components` requirement has already eaten the scrap / fuel by the time
  -- on_spell_cast fires.  Here we place the tier trap at target_pos and fire the
  -- per-cast attunement events (not in the transpiled cast_map, so by hand --
  -- same synthetic entry shape as Mass Hydrothermosis).
  --
  -- Trigger: the traps use BN's `spell` trap action, NOT `lua` -- trapfunc::lua
  -- dereferences target->as_character() unchecked, so a monster stepping on a
  -- lua trap would crash.  The trigger spell lands mom_primed_trap_hit on the
  -- victim; the handler below reads the trap under it, spares the avatar and
  -- anything Friendly to the avatar (followers, pets), and otherwise removes the
  -- trap and detonates.  The traps have no remove_on_trigger, so a spared ally
  -- leaves the trap armed.  Damage is a typed DamageInstance (armor applies);
  -- shrapnel is DT_BULLET, which is what BN's own explosion fragments deal.
  local PRIMED_TRAPS = {
    mom_tr_kinetic_1   = { kind = "kinetic", dmg = 20, name = "Kinetic Trap" },
    -- shrapnel = blast spell (fork_powers.json, aoe 1 / 2) that carries the
    -- bullet half of the damage to every hostile in the radius.
    mom_tr_kinetic_2   = { kind = "kinetic", dmg = 35, name = "Strong Kinetic Trap",
                           shrapnel = "mom_kinetic_trap_shrapnel_2" },
    mom_tr_kinetic_3   = { kind = "kinetic", dmg = 50, name = "Powerful Kinetic Trap",
                           shrapnel = "mom_kinetic_trap_shrapnel_3" },
    mom_tr_pyrolytic_1 = { kind = "pyrolytic", dmg = 20, fire = 1, name = "Pyrolytic Trap" },
    mom_tr_pyrolytic_2 = { kind = "pyrolytic", dmg = 35, fire = 2, name = "Strong Pyrolytic Trap" },
    mom_tr_pyrolytic_3 = { kind = "pyrolytic", dmg = 50, fire = 3, name = "Powerful Pyrolytic Trap" },
  }
  -- reach = marker search radius; keep it >= the spell's max_range in
  -- fork_powers.json (Kinetic Trap 3 + 1/level to 12; Pyrolytic adjacent-only).
  local TRAP_POWERS = {
    telekinetic_kinetic_trap = { kind = "kinetic", school = "TELEKINETIC",
      what = "scrap", reach = 12 },
    pyrokinetic_pyrolytic_trap = { kind = "pyrolytic", school = "PYROKINETIC",
      what = "fuel", reach = 1 },
  }
  -- Tiles a trap can't sit on (the cast's materials are already spent, so say so).
  local TRAP_BLOCK_FLAGS = { "WALL", "TREE", "NO_FLOOR", "DEEP_WATER" }

  local function place_primed_trap(you, spell_id, pos)
    local tp = TRAP_POWERS[spell_id]
    if not (tp and you and pos) then return end
    local map = gapi.get_map()
    local blocked = false
    for _, f in ipairs(TRAP_BLOCK_FLAGS) do
      if map:has_flag_at(f, pos) then blocked = true; break end
    end
    local existing = map:get_trap_at(pos):str_id():str()
    if blocked or (existing ~= "tr_null" and existing ~= "") then
      mod.u.msg(you, "The energy has nothing stable to settle into, and the " .. tp.what
        .. " is spent for nothing.", MsgType.bad, nil)
      return
    end
    local lvl = math.max(mod.math.spell_level(you, spell_id), 0)
    local tier = (lvl >= 10) and 3 or ((lvl >= 5) and 2 or 1)
    local trap_id = "mom_tr_" .. tp.kind .. "_" .. tier
    map:set_trap_at(pos, TrapId.new(trap_id):int_id())
    mod.u.msg(you, "The " .. PRIMED_TRAPS[trap_id].name
      .. " is set.  It will hold for you and your allies.", MsgType.good, nil)
  end

  -- Where the trap goes (also Molten Land).  Builds before BN commit 381f0a6
  -- (2026-11-17, PR #10920, fixing our issue #10845) push on_spell_cast's
  -- target_pos as a raw coord_point POINTER that the Lua coord wrapper doesn't
  -- cover: any index (.x) throws "attempt to index a sol.coords::coord_point<...>*".
  -- From 381f0a6 on it is a proper TripointBubMs.  Both supported play builds
  -- (CBN1112 = 84729ed, CBN1015 = ce8a10d) predate the fix, so:
  --   1. read target_pos (works on fixed builds), and clear the marker there;
  --   2. otherwise fall back to the marker: the trap / Molten Land marker spells
  --      drop an invisible fd_mom_trap_marker on their target tile (field_id;
  --      cast_all_effects runs before the hook), found within the power's reach
  --      of the caster (nearest first) and cleared.
  -- Once every supported build includes 381f0a6, step 2, the marker field and
  -- the marker spells' field_id can all go.
  local TRAP_MARKER = FieldTypeId.new("fd_mom_trap_marker"):int_id()
  local function find_trap_target(you, params, reach)
    local map = gapi.get_map()
    local ok, pos = pcall(function()
      local t = params.target_pos
      return TripointBubMs.new(t.x, t.y, t.z)
    end)
    if ok and pos then
      pcall(function()
        if map:has_field_at(pos, TRAP_MARKER) then map:remove_field_at(pos, TRAP_MARKER) end
      end)
      return pos
    end
    local c = you:get_pos_ms()
    local found, best
    reach = reach or 1
    -- BN spell targeting can pick a tile on another z-level (fixed 2026-11-10:
    -- this scanned only the caster's z, so up/down casts lost their marker).
    -- Walk z-layers outward from the caster's (0, -1, +1, -2, ...) within reach
    -- and BN's z bounds; stop once a layer is farther than the best hit.
    local zs = { c.z }
    for k = 1, reach do
      if c.z - k >= -10 then zs[#zs + 1] = c.z - k end
      if c.z + k <= 10 then zs[#zs + 1] = c.z + k end
    end
    for _, z in ipairs(zs) do
      local dz = math.abs(z - c.z)
      if best and dz > best then break end
      for dx = -reach, reach do
        for dy = -reach, reach do
          local p = TripointBubMs.new(c.x + dx, c.y + dy, z)
          if map:has_field_at(p, TRAP_MARKER) then
            map:remove_field_at(p, TRAP_MARKER)
            local d = math.max(math.abs(dx), math.abs(dy), dz)
            if not best or d < best then found, best = p, d end
          end
        end
      end
    end
    return found
  end

  do
    local prev_on_spell_cast = mod.on_spell_cast
    function mod.on_spell_cast(params)
      if prev_on_spell_cast then prev_on_spell_cast(params) end
      local who, sp = params.char, params.spell
      if not (who and sp) then return end
      local ok, key = pcall(function() return sp.id:str() end)
      if not ok or not TRAP_POWERS[key] then return end
      local placed, err = pcall(function()
        local pos = find_trap_target(who, params, TRAP_POWERS[key].reach)
        if not pos then
          mod.u.msg(who, "The energy finds nowhere to settle, and the " .. TRAP_POWERS[key].what
            .. " is spent for nothing.", MsgType.bad, nil)
          return
        end
        place_primed_trap(who, key, pos)
      end)
      if not placed then gdebug.log_error("MoM-BN: primed trap: " .. tostring(err)) end
      fire_spell_cast_events(who,
        { school = TRAP_POWERS[key].school, difficulty = 4, finish = "tag" }, key)
    end
  end

  -- Molten Land outcome (2026-11-12).  The native ter_transform melts only the
  -- ground ids in ter_transform/molten_land.json and silently skips anything else,
  -- while BN prints the spell message on every cast -- a downspout "ran molten" and
  -- stayed a downspout.  The spell now only says it's trying; its hidden
  -- extra_effects companion mom_molten_land_marker drops a marker on the target
  -- tile (any z within range), and here we look at what that tile became.
  local MOLTEN_LAND = { pyrokinetic_eruption = true, pyrokinetic_eruption_knack = true }
  local MOLTEN_REACH = 5   -- spell max_range (strip_spell_math._rewrite_molten_land)
  mod.molten_land_outcome = function(who, pos)
    local map = gapi.get_map()
    local ter = map:get_ter_at(pos)
    if ter:str_id():str() == "t_lava" then
      mod.u.msg(who, "The ground splits and runs molten!", MsgType.good, nil)
    else
      mod.u.msg(who, "The " .. ter:obj():name() .. " won't melt.  Molten Land unmakes "
        .. "bare ground, not what is built on it.", MsgType.bad, nil)
    end
  end
  do
    local prev_on_spell_cast = mod.on_spell_cast
    function mod.on_spell_cast(params)
      if prev_on_spell_cast then prev_on_spell_cast(params) end
      local who, sp = params.char, params.spell
      if not (who and sp) then return end
      local ok, key = pcall(function() return sp.id:str() end)
      if not ok or not MOLTEN_LAND[key] then return end
      local done, err = pcall(function()
        local pos = find_trap_target(who, params, MOLTEN_REACH)
        if pos then mod.molten_land_outcome(who, pos) end
      end)
      if not done then gdebug.log_error("MoM-BN: molten land outcome: " .. tostring(err)) end
    end
  end

  mod.effect_added_handlers["mom_primed_trap_hit"] = function(who, _eff)
    consume_marker(who, "mom_primed_trap_hit")
    if not who then return true end
    local ok, err = pcall(function()
      local map = gapi.get_map()
      local pos = who:get_pos_ms()
      local tid = map:get_trap_at(pos):str_id():str()
      local t = PRIMED_TRAPS[tid]
      if not t then return end
      local avatar = gapi.get_avatar()
      if who:is_avatar() or who:attitude_to(avatar) == Attitude.Friendly then
        mod.u.msg(who, "The primed trap shivers under your weight, then settles.  "
          .. "It knows you.", MsgType.info, nil)
        return
      end
      map:remove_trap_at(pos)
      local seen = avatar:sees(pos)
      local name = who:disp_name(false, false)
      local di
      if t.kind == "kinetic" then
        di = DamageInstance.new(DamageType.DT_BASH, t.dmg, 0, 1, 1)
        -- Tiers 2-3: the shrapnel spell (cast below, avatar as caster) hits
        -- every hostile in its radius, the triggerer included, so the direct
        -- hit is bash only.  Its "hostile" test is avatar:attitude_to(target);
        -- a non-hostile triggerer (neutral wildlife) would be skipped, so it
        -- gets its shrapnel directly instead.
        local spray = t.shrapnel and avatar:attitude_to(who) == Attitude.Hostile
        if not spray then
          di:add_damage(DamageType.DT_BULLET, t.dmg, 0, 1, 1)
        end
        if seen then
          gapi.add_msg(MsgType.good, "The primed scrap bursts apart under " .. name
            .. " in a blast of force and shrapnel!")
        end
      else
        -- Heat burst only; the fd_fire left on the tile (below) does its own damage.
        di = DamageInstance.new(DamageType.DT_HEAT, t.dmg, 0, 1, 1)
        if seen then
          gapi.add_msg(MsgType.good, "The primed fuel erupts around " .. name
            .. " in a flash of heat and flame!")
        end
      end
      pcall(function()
        Spell.new(SpellTypeId.new("mom_" .. t.kind .. "_trap_noise"), 0):cast(who, pos)
      end)
      who:deal_damage(avatar, BodyPartTypeId.new("torso"):int_id(), di)
      if t.shrapnel then
        local sok, serr = pcall(function()
          Spell.new(SpellTypeId.new(t.shrapnel), 0):cast(avatar, pos)
        end)
        if not sok then gdebug.log_error("MoM-BN: trap shrapnel: " .. tostring(serr)) end
      end
      if t.fire then
        map:add_field_at(pos, FieldTypeId.new("fd_fire"):int_id(), t.fire,
          TimeDuration.from_turns(0))
      end
    end)
    if not ok then gdebug.log_error("MoM-BN: primed trap hit: " .. tostring(err)) end
    return true
  end

  -- Quell Fire (fork repair 2026-07-24).  ONE handler for every caster: the
  -- player power's hit_self sub-spell (pyrokinetic_quell_flames_self) and the
  -- flamebreaker triffid's relay (mom_quell_fire_monster_trigger) both land the
  -- same marker, and the character/monster hooks above share this table -- so
  -- `who` is a Character on the player path and a monster on the triffid path.
  -- U.quell_fire strips the caster's own `onfire` and then quenches every tile
  -- the parent spell painted with fd_mom_quench_marker.  No fire_spell_cast_
  -- events call here: the player power is a finish="tag" cast_map entry, so
  -- mod.on_spell_cast fires them when the cast resolves.
  mod.effect_added_handlers["mom_cast_mom_quell_fire"] = function(who, _eff)
    local put_out = mod.u.quell_fire(who, 24)
    consume_marker(who, "mom_cast_mom_quell_fire")
    if put_out and put_out > 0 then
      -- U.msg self-gates on U.is_avatar, so the triffid path stays silent.
      mod.u.msg(who, "The flames gutter and die.", MsgType.good, nil)
    end
    return true
  end

  -- Dialogue-effect bridge (Phase 5B).  BN dialogue can't run inline math or
  -- run_eocs, so the psi-attack responses in npcs/dialogue/*.json apply a 1-turn
  -- marker (effects/mom_dialogue_bridge_effects.json) to the target NPC instead;
  -- port_npcs.py substitutes the marker for the stripped payload.  Here `you` is
  -- the marker-bearer (the NPC victim); the avatar is the caster.  For the two
  -- run_eoc bridges, dispatch_eoc passes (alpha = you = victim, beta = avatar),
  -- matching the upstream `alpha_talker:npc, beta_talker:u`.
  -- Resolved lazily inside the handlers (which run at gameplay time): calling
  -- :int_id() at hook-init could precede bodypart-registry finalization.
  local function head_id() return BodyPartTypeId.new("head"):int_id() end

  -- Synaptic Overload (telepathic_blast), scaled variant: reduce the victim's
  -- head HP by a percentage = ((blast_lvl*3)+5) * scaling_factor(caster INT) *
  -- attunement (power_scale is exactly that product), and cost the caster pain.
  mod.effect_added_handlers["mom_dlg_synaptic_overload"] = function(you, _eff)
    pcall(function()
      local caster = gapi.get_avatar()
      local lvl = math.max(mod.math.spell_level(caster, "telepathic_blast"), 0)
      local pct = ((lvl * 3) + 5) * power_scale(caster)
      local bp = head_id()
      local cur = you:get_part_hp_cur(bp)
      you:set_part_hp_cur(bp, math.max(0, math.floor(cur * ((100 - pct) / 100))))
      pcall(function() caster:mod_pain(5) end)
    end)
    consume_marker(you, "mom_dlg_synaptic_overload")
    return true
  end

  -- Synaptic Overload, flat variant (used against the refugee-center traitor):
  -- upstream SETS head HP to 80 - 6*blast_lvl.  Guarded to only ever reduce
  -- (never heal a wounded target back up to 80).
  mod.effect_added_handlers["mom_dlg_synaptic_overload_flat"] = function(you, _eff)
    pcall(function()
      local caster = gapi.get_avatar()
      local lvl = math.max(mod.math.spell_level(caster, "telepathic_blast"), 0)
      local bp = head_id()
      local cur = you:get_part_hp_cur(bp)
      you:set_part_hp_cur(bp, math.max(0, math.min(cur, 80 - (6 * lvl))))
    end)
    consume_marker(you, "mom_dlg_synaptic_overload_flat")
    return true
  end

  -- Neural Spasms -> the transpiled electrokinetic paralysis EOC on the victim.
  mod.effect_added_handlers["mom_dlg_paralysis"] = function(you, _eff)
    local ok = dispatch_eoc(mod.eoc["EOC_ELECTROKIN_PARALYSIS"], you, {})
    consume_marker(you, "mom_dlg_paralysis")
    return ok
  end

  -- Teleporter: banish the traitor into the between-worlds (transpiled EOC).
  mod.effect_added_handlers["mom_dlg_traitor_banish"] = function(you, _eff)
    local ok = dispatch_eoc(mod.eoc["EOC_REMOVE_REFUGEE_CENTER_TRAITOR_BANISHED"], you, {})
    consume_marker(you, "mom_dlg_traitor_banish")
    return ok
  end

  -- Portal-storm teleport-out (upstream string effect `u_die`): the character
  -- leaves their dying world -- a run-ending exit.  Marker is on the avatar
  -- (u_add_effect), so `you` is the player; massive armour-agnostic damage ends
  -- the run.  Deferred to the effect-add hook rather than killing mid-dialogue.
  mod.effect_added_handlers["mom_dlg_u_die"] = function(you, _eff)
    pcall(function() mod.u.deal_flat_damage(you, 100000) end)
    consume_marker(you, "mom_dlg_u_die")
    return true
  end

  -- Psionic Alliance "Green Pin" quest (npcs/psi_alliance.json): a recruit settling
  -- into the quarry.  The dialogue already moved them to psi_alliance and set them to
  -- guard; this drops them from the player's follower list, which no JSON effect can do
  -- without talk_function::leave's throwaway lone-wolf faction.
  mod.effect_added_handlers["mom_psi_alliance_settle"] = function(you, _eff)
    pcall(function()
      local guy = you and you:as_npc()
      if guy then gapi.remove_npc_follower(guy) end
    end)
    -- ...and a card on the green pin map (lua/mom_psi_alliance.lua).
    local ok, err = pcall(function()
      local guy = you and you:as_npc()
      if guy and mod.psi_record_green_pin then mod.psi_record_green_pin(guy) end
    end)
    if not ok then gdebug.log_warn("MoM-BN: green pin card record failed: " .. tostring(err)) end
    consume_marker(you, "mom_psi_alliance_settle")
    return true
  end

  -- When the Circuit Sense buff ends by ANY means (re-cast toggle, concentration
  -- break, or the 7-day stand-in expiring), strip the hidden +3 carrier trait so
  -- the Electronics bonus can never outlive the power.  (Effect carries
  -- EFFECT_LUA_ON_REMOVED.)
  mod.effect_removed_handlers["effect_electrokinetic_circuit_sense"] = function(you, _eff)
    if you then mod.u.unset_mutation(you, "MOM_CIRCUIT_SENSE") end
  end

  -- Acquisition (original fork power): an Electrokinetic who has developed See
  -- Electric (level 3+) -- already feeling the shape of current -- eventually
  -- intuits Circuit Sense.  Slow cadence, pcall-guarded, kept out of the
  -- transpiled RNG learning pool on purpose.
  mod.recurring["MOM_CIRCUIT_SENSE_LEARN"] = {
    min_turns = 8000, max_turns = 18000,
    fn = function(you)
      pcall(function()
        if not you then return end
        local km = you:get_magic()
        if you:has_trait(MutationBranchId.new("ELECTROKINETIC"))
           and mod.math.spell_level(you, "electrokinetic_see_electric") >= 3
           and not km:knows_spell(SpellTypeId.new("electrokinetic_circuit_sense")) then
          mod.u.set_spell_level(you, "electrokinetic_circuit_sense", 1)
          mod.u.power_learned_msg(you, locale.gettext("The current speaks to you more clearly now -- you find you can hold your senses open to the workings of any circuit at will."), mod.u.spell_name("electrokinetic_circuit_sense"))
        end
      end)
    end,
  }

  -- See Mechanisms (original fork power, 2026-07-13; single-target redesign
  -- 2026-08-15): "seeing" the tumblers only tells you the answer -- it can't
  -- move a physical mechanism for you, so both branches below still require
  -- a hand on the lock.  Lockpicking needs a real LOCKPICK-quality item and
  -- takes real time (a genuine ACT_LOCKPICK-typed activity); safecracking
  -- needs only your hand on the dial, so it's instant.  One target per cast,
  -- picked with gapi.choose_adjacent_highlight (the same UI vanilla
  -- lockpicking itself uses to prompt for a direction) -- adjacent only, no
  -- exceptions, since neither branch has any business working at a distance.
  -- No roll ever: once the tool/adjacency gate is cleared, both branches
  -- always succeed and never trip an alarm.  Single-level power (max_level 1
  -- in fork_powers.json) -- there's nothing left for mastery to scale.
  --
  -- BN can't edit map terrain/furniture from spell JSON, and the ter_t/furn_t
  -- Lua binding does not expose `lockpick_result`, so the locked->open remap
  -- is a hardcoded table mirroring each object's own lockpick/crack result
  -- (furniture_and_terrain/*.json; safes use their pry/oxytorch result
  -- f_safe_o).  Electronic card readers and keypads are deliberately left to
  -- the Electrokinetic's MOM_HACK bridge -- clean path separation, and a
  -- circuit has no moving mechanism to "see".  Follows the
  -- circuit_sense/nogozone marker template.
  -- Roster re-audited 2026-11-19 against every terrain/furniture carrying
  -- lockpick_result in CBN data/json (same on CBN1112 and CBN1015).  Fixed the
  -- user's report "fails on the metal door at Electronics Stores": s_electronics
  -- uses t_door_metal_pickable, which the 2026-08-17 audit added to the spell
  -- description but never to this table.  Also dropped t_door_metal_locked (no
  -- lockpick_result in BN: an electronic door, the MOM_HACK bridge's target) and
  -- moved f_gunsafe_ml / f_displaycase to the lockpick branch (they ARE
  -- lockpicked in BN, and the description always said so).  f_safe_l is the one
  -- dial safe: no lockpick_result, cracked by hand, opens to its pry result.
  local seem_ids
  local function get_seem_ids()
    if seem_ids then return seem_ids end
    local function T(a, b) return { kind = "ter", from = TerId.new(a):int_id(), to = TerId.new(b):int_id() } end
    local function F(a, b, dial)
      return { kind = "furn", from = FurnId.new(a):int_id(), to = FurnId.new(b):int_id(), dial = dial }
    end
    seem_ids = {
      T("t_door_locked",                "t_door_c"),
      T("t_door_locked_interior",       "t_door_c"),
      T("t_door_locked_peep",           "t_door_c_peep"),
      T("t_door_locked_alarm",          "t_door_c"),
      T("t_door_metal_pickable",        "t_door_metal_c"),
      T("t_door_metal_interior_locked", "t_door_metal_c"),
      T("t_door_bar_locked",            "t_door_bar_o"),
      T("t_chaingate_l",                "t_chaingate_c"),
      F("f_gunsafe_ml",  "f_gunsafe_o"),       -- mechanical gun safe: lockpick
      F("f_displaycase", "f_displaycase_o"),   -- locked display case: lockpick
      F("f_safe_l",      "f_safe_o", true),    -- dial safe: crack it by hand
    }
    return seem_ids
  end

  -- The lock at p (terrain first, then furniture), or nil.
  local function lock_at(map, p)
    local t = map:get_ter_at(p)
    local f = map:get_furn_at(p)
    for _, e in ipairs(get_seem_ids()) do
      if (e.kind == "ter" and t == e.from) or (e.kind == "furn" and f == e.from) then return e end
    end
    return nil
  end

  local function open_lock(map, p, e)
    if e.kind == "ter" then map:set_ter_at(p, e.to) else map:set_furn_at(p, e.to) end
  end

  -- Real BN items carrying LOCKPICK quality (tool_qualities.json items with
  -- "qualities":[["LOCKPICK",n]]).  Lua has no get_quality/get_use binding
  -- for items or Character at all (checked catalua_bindings_item.cpp -- both
  -- are absent), so this reimplements the check as an itype allow-list, the
  -- same workaround the Electrokinetic hacking bridge above uses for its own
  -- native-system gap.  Roster = every BN item with LOCKPICK (re-derived from
  -- CBN/data/json 2026-11-06): skewer_bone, hairpin_picklock, crude_picklock,
  -- picklocks (locksmith kit), pseudo_bio_picklock (bionic).  The old list had
  -- "bone_skewer" (DDA spelling -> "Missing item definition" debugmsg) and
  -- iceaxe (PRY/HAMMER only in BN, not a lockpick).
  local lockpick_itypes
  local function get_lockpick_itypes()
    if lockpick_itypes then return lockpick_itypes end
    lockpick_itypes = {
      ItypeId.new("skewer_bone"),
      ItypeId.new("hairpin_picklock"),
      ItypeId.new("crude_picklock"),
      ItypeId.new("picklocks"),
      ItypeId.new("pseudo_bio_picklock"),
    }
    return lockpick_itypes
  end

  local function has_lockpick(you)
    for _, it in ipairs(you:all_items(true)) do
      local t = it:get_type()
      for _, lp in ipairs(get_lockpick_itypes()) do
        if t == lp then return true end
      end
    end
    return false
  end

  local ACT_LOCKPICK = ActivityTypeId.new("ACT_LOCKPICK")

  local function crack_safe(you, map, p)
    local e = lock_at(map, p)
    if not (e and e.dial) then return end -- changed underfoot between pick and resolve
    open_lock(map, p, e)
    mod.u.msg(you,
      "You read the safe's dial like a book; the tumblers drop and it swings open.",
      MsgType.good, nil)
  end

  local function start_lockpick(you, map, p)
    if not has_lockpick(you) then
      mod.u.msg(you,
        locale.gettext("You see exactly how the pins would fall -- but seeing isn't turning.  You need something to actually work the lock with."), MsgType.info, nil)
      return
    end
    -- Reuses BN's real ACT_LOCKPICK activity_type (player_activities.json)
    -- purely for its verb/UI and its "rooted":true -- that field is what
    -- cancels the activity if you walk away, the same protection vanilla
    -- lockpicking gets against acting at a distance.  The finish callback
    -- below (not the native actor) is what actually resolves it, so there is
    -- no skill roll and no alarm path.
    you:assign_lua_activity({
      type = ACT_LOCKPICK,
      duration = TimeDuration.from_seconds(20),
      on_finish = "MOM_SEE_MECHANISMS_LOCKPICK_FINISH",
      pos = p,
      name = "clair_see_mechanisms",
    })
    mod.u.msg(you,
      locale.gettext("You set to work on the lock, guided by an inner eye that already knows exactly where every pin needs to fall."), MsgType.good, nil)
  end

  -- game.activity_functions trampoline target; registered in preload.lua.
  mod.see_mechanisms_lockpick_finish = function(params)
    local you = params.user
    local map = gapi.get_map()
    local p = params.pos and map:abs_to_bub(params.pos) or you:get_pos_ms()
    local e = lock_at(map, p)
    if not e or e.dial then return end -- lock changed underfoot; say nothing
    open_lock(map, p, e)
    mod.u.msg(you, (e.kind == "ter")
      and "The lock's pins align in your mind's eye and the door falls open."
      or "The lock's pins align in your mind's eye and it clicks open.",
      MsgType.good, nil)
  end

  local function see_mechanisms_pick(you)
    if not mod.u.is_avatar(you) then return end -- UI prompt: player-only
    local map = gapi.get_map()
    local target = gapi.choose_adjacent_highlight(
      "See which lock?",
      "There is no mechanical lock within your reach.",
      function(p) return lock_at(map, p) ~= nil end,
      false)
    if not target then return end
    local e = lock_at(map, target)
    if e and e.dial then
      crack_safe(you, map, target)
    else
      start_lockpick(you, map, target)
    end
  end

  mod.effect_added_handlers["mom_cast_clair_see_mechanisms"] = function(you, _eff)
    local ok, err = pcall(see_mechanisms_pick, you)
    if not ok then gdebug.log_error("MoM-BN: see_mechanisms: " .. tostring(err)) end
    consume_marker(you, "mom_cast_clair_see_mechanisms")
    return true
  end

  -- Acquisition: a Clairsentient who has developed Heightened Senses (level 3+)
  -- -- already reading the world past its surface -- intuits how to turn that
  -- sight on locks.  Slow cadence, pcall-guarded, kept out of the transpiled RNG
  -- learning pool on purpose (same as No Go Zone / Circuit Sense).
  mod.recurring["MOM_SEE_MECHANISMS_LEARN"] = {
    min_turns = 8000, max_turns = 18000,
    fn = function(you)
      pcall(function()
        if not you then return end
        local km = you:get_magic()
        if you:has_trait(MutationBranchId.new("CLAIRSENTIENT"))
           and mod.math.spell_level(you, "clair_better_senses") >= 3
           and not km:knows_spell(SpellTypeId.new("clair_see_mechanisms")) then
          mod.u.set_spell_level(you, "clair_see_mechanisms", 1)
          mod.u.power_learned_msg(you, locale.gettext("You turn your heightened senses inward on the world's locks and feel their hidden mechanisms lay themselves bare -- pins, wards, and tumblers, all plain to your inner eye."), mod.u.spell_name("clair_see_mechanisms"))
        end
      end)
    end,
  }

  -- Maintained-power manifest from the transpiler: every upstream EOC that
  -- runs EOC_POWER_MAINTENANCE_PLUS_ONE, mapped to the effect it sustains and
  -- how much concentration it costs.  Before this existed only the three
  -- hand-registered pilots counted, so mom_math.maintained_count read ~0 for
  -- a character holding a full stack of powers and every concentration
  -- consequence was skipped.  Registration is idempotent -- mom_eoc registers
  -- the pilots and the fork-original powers separately.
  for id, weight in pairs(mod.gen_maintenance or {}) do
    mod.math.register_maintenance(id, weight)
  end

  -- Recurring EOCs from the transpiler (upstream "recurrence"): randomized
  -- cadence handled by the on_every_x drainer above.
  --
  -- Cadence overrides (perf fix 2026-08-14) for upstream recurrence-1 EOCs
  -- whose effect is a status the player can't perceive at 1-second resolution.
  -- DDA runs these through its C++ EOC scheduler where a per-second no-op is
  -- cheap; here each firing is a Lua dispatch plus its full condition chain:
  --   * CONCENTRATION_LIMIT_INSTANT_UPDATER only toggles the
  --     effect_psi_intense_concentration warning marker (the real gameplay
  --     check, EOC_PSIONICS_CHANNEL_MAINTENANCE_CHECK, fires per cast, not
  --     here).  Its chain cost ~10 has_trait + three maintained_count walks +
  --     the ~35-term concentration_trait_bonuses formula EVERY turn for any
  --     psion maintaining a power.  A 5-turn cadence makes the warning appear
  --     or clear at most 5 seconds late — imperceptible.
  --   * GRANT_GROUNDING_MEDITATION is a one-shot recipe grant (metaphysics 4+
  --     psions), but once its condition held it called learn_recipe() every
  --     single turn forever.  Not deactivated outright (mod.recurring is
  --     per-VM: a new character in the same session must still be able to
  --     earn it) — a 10-minute cadence keeps the grant while removing the
  --     per-turn cost.
  local RECURRING_CADENCE = {
    EOC_CONCENTRATION_LIMIT_INSTANT_UPDATER = { min_turns = 5, max_turns = 5 },
    EOC_MOM_GRANT_GROUNDING_MEDITATION_TO_PSIONS = { min_turns = 500, max_turns = 700 },
  }
  for _, r in ipairs(mod.gen_recurring or {}) do
    if mod.eoc[r.id] then
      local o = RECURRING_CADENCE[r.id]
      mod.recurring[r.id] = {
        fn = function(you) return mod.eoc[r.id](you, nil, {}) end,
        min_turns = o and o.min_turns or r.min_turns,
        max_turns = o and o.max_turns or r.max_turns,
      }
    end
  end

  -- === Auto-learn: replace the DDA power-acquisition grind (2026-07-16) ======
  -- Upstream learns each power through three stacked timers (a 12h-7day "ready"
  -- counter, a per-power 12h-7day checker gated on a 1-in-20/40/80 roll OR the
  -- prerequisite spell levels) and then only hands you a `practice_<power>`
  -- RECIPE you still have to craft.  Design call: collapse it.  Auto-learn
  -- grants the spell DIRECTLY once you hold the school trait and have hit the
  -- prerequisite spell levels in the earlier powers, on a cadence scaled by
  -- Intelligence + Metaphysics.  No dice, no recipe stage, no crystal hunt --
  -- crystal AWAKENING (becoming a psion) is untouched.  Data (target, traits,
  -- prereqs, verbatim insight message) is harvested by tools/gen_learn_map.py;
  -- the three fork-original powers (No Go Zone / Circuit Sense / See Mechanisms)
  -- keep their own hand-authored learners above.

  -- Strip the old two-stage insight->practice-recipe machinery.  Matching
  -- "_LEARNING_" removes every per-school EOC_*_LEARNING_* checker AND
  -- EOC_PSI_LEARNING_VITAMIN_COUNTER; none of the recurring EOCs we keep (the
  -- attunement adjuster, portal/psyshield/telelixir ticks, ...) contain that
  -- token, and the fork learners above are "_LEARN" (no trailing "ING_").
  for id in pairs(mod.recurring) do
    if tostring(id):find("_LEARNING_", 1, true) then
      mod.recurring[id] = nil
    end
  end

  -- Dead recurring EOCs (perf fix 2026-08-09): upstream's crafting-proficiency
  -- auto-grant EOCs (min_turns=max_turns=1, so every tick for every character)
  -- had their body's actual write dropped during Phase 4 porting (BN has no
  -- proficiency system) but kept a real has_trait/has_any_trait/nested-EOC
  -- condition check upstream of that now-empty write.  They've been pure-cost
  -- no-ops ever since; strip the scheduler entries so the condition never runs.
  local DEAD_RECURRING = {
    EOC_MOM_GAME_ONGOING_GRANT_BIOKINETIC_CRAFTING_PROFICIENCY = true,
    EOC_MOM_GAME_ONGOING_GRANT_CRAFTING_PROFICIENICES = true,
    EOC_MOM_GAME_ONGOING_GRANT_PYROKINETIC_CRAFTING_PROFICIENCY = true,
    EOC_MOM_GAME_ONGOING_GRANT_TELEPORTATION_CRAFTING_PROFICIENCY = true,
    EOC_MOM_GAME_ONGOING_GRANT_VITAKINETIC_CRAFTING_PROFICIENCY = true,
    -- Portal-storm awakening pollers (perf fix 2026-08-14): BN has NO portal
    -- storms (see BN CONTENT GAPS in HANDOFF.md), so each condition's
    -- U.is_weather('[close_/distant_]portal_storm') can never be true — those
    -- weather ids never occur in BN, so mod.current_weather never matches.
    -- They were still paying a U.is_outside() map call every 1-10 minutes
    -- forever.  The rest of the dead awakening cluster (gen_jmath fns, the
    -- reducer/countup EOCs) stays in place per HANDOFF — nothing triggers it;
    -- these three were the only entries with a live scheduler registration.
    EOC_PORTAL_STORM_PSION_AWAKENING_CLOSE = true,
    EOC_PORTAL_STORM_PSION_AWAKENING_MEDIUM = true,
    EOC_PORTAL_STORM_PSION_AWAKENING_DISTANT = true,
  }
  for id in pairs(DEAD_RECURRING) do mod.recurring[id] = nil end

  local AUTOLEARN_POLL = 1000  -- nominal turns between polls (~17 game-minutes)

  -- Turns until the next power, once its prerequisites are met.  Linear in a
  -- "power score" P = (Int-8) + 1.5*Metaphysics: ~2 game-days at P=0 (Int 8,
  -- no Metaphysics) down to a 1-hour floor for a strong specialist (~2h around
  -- Int 12 / Metaphysics 8), matching the No Go Zone cadence.
  local function autolearn_interval(you)
    local P = math.max(mod.math.int(you) - 8, 0)
              + 1.5 * math.max(mod.math.skill(you, "metaphysics"), 0)
    local iv = 172800 - 10350 * P
    if iv < 3600 then iv = 3600 end
    if iv > 172800 then iv = 172800 end
    -- Integer, always: 1.5 * Metaphysics makes P (and iv) a float, and
    -- gapi.rng is bound as int(int, int) -- sol rejects 38250.0, so every poll
    -- between the clamps threw and auto-learn never fired (2026-11-05 player
    -- report; only the clamped 3600/172800 literals stayed integers).
    return math.floor(iv)
  end

  local function prereqs_met(you, e)
    if #e.prereqs == 0 then return true end          -- time-only power
    for _, set in ipairs(e.prereqs) do               -- OR of prerequisite sets
      local ok = true
      for _, p in ipairs(set) do                     -- AND within a set
        if mod.math.spell_level(you, p[1]) < p[2] then ok = false break end
      end
      if ok then return true end
    end
    return false
  end

  local function autolearn_eligible(you, e)
    local has = false
    for _, t in ipairs(e.traits) do
      if you:has_trait(MutationBranchId.new(t)) then has = true break end
    end
    if not has then return false end
    if you:get_magic():knows_spell(SpellTypeId.new(e.target)) then return false end
    return prereqs_met(you, e)
  end

  local function autolearn_grant(you, e)
    mod.u.set_spell_level(you, e.target, 1)
    if e.also then
      for _, s in ipairs(e.also) do mod.u.set_spell_level(you, s, 1) end
    end
    local nm = mod.u.spell_name(e.target)
    mod.u.power_learned_msg(you, e.msg(), nm)
  end

  -- Errors used to be swallowed by a bare pcall, so a broken grant looked exactly
  -- like bad luck (2026-11-05, player report).  Now logged, once per distinct
  -- message per session, so a per-poll failure can't flood debug.log.
  local autolearn_logged = {}
  mod.recurring["MOM_AUTOLEARN"] = {
    min_turns = 800, max_turns = 1200,
    fn = function(you)
      local ok, err = pcall(function()
        if not you then return end
        local map = mod.gen_learn_map
        if not map then return end
        local elig = {}
        for _, e in ipairs(map) do
          if autolearn_eligible(you, e) then elig[#elig + 1] = e end
        end
        if #elig == 0 then return end
        -- Memoryless timer: P(grant this poll) = poll / interval, so the mean
        -- wait once eligible is ~interval turns and responds to current stats.
        if gapi.rng(1, autolearn_interval(you)) <= AUTOLEARN_POLL then
          autolearn_grant(you, elig[gapi.rng(1, #elig)])
        end
      end)
      if not ok then
        local msg = tostring(err)
        if not autolearn_logged[msg] then
          autolearn_logged[msg] = true
          gdebug.log_error("MoM-BN: auto-learn poll failed: " .. msg)
        end
      end
    end,
  }

  -- === Nether Attunement: sustained pressure (2026-07-16) ===================
  -- Upstream only rolls the attunement consequences on spellcasting_finish, so
  -- a maxed-out psion who stops casting (idling while flying or invisible)
  -- feels nothing.  Run the same consequence dispatcher on a timer whenever
  -- attunement is high, so the downside bites the ENTIRE time you carry it.
  -- The dispatcher self-gates (>= 15) and picks one weighted consequence, each
  -- of which self-scales with attunement, so low-attunement psions are barely
  -- touched and the maxed ones pay for it continuously.
  mod.recurring["MOM_ATTUNEMENT_PRESSURE"] = {
    min_turns = 180, max_turns = 420,   -- ~5 game-minutes on average
    fn = function(you)
      pcall(function()
        if not you then return end
        if mod.math.attunement(you) < 15 then return end
        local fn = mod.eoc["EOC_PSIONICS_NETHER_ATTUNEMENT_CONSEQUENCES"]
        if fn then fn(you, nil, {}) end
      end)
    end,
  }

  -- Token recipes (Phase: recipes).  BN's recipe loader has no `result_eocs`
  -- (BN has no native EOC system), but it fires an on_craft_result Lua hook
  -- on completion.  gen_recipe_eoc carries three ident-keyed tables:
  --   eoc      -> the study/learning/unlock EOC that was the DDA result_eoc
  --               (already transpiled into mod.eoc); run with the crafter as
  --               both target and caster (self-study).
  --   practice -> DDA type:practice grinder grant: BN-native
  --               Character:practice(skill, amount, cap); cap = upstream
  --               skill_limit - 1 (practice() blocks at level > cap, so
  --               limit-1 trains TO the limit and no further — same as
  --               DDA recipe::get_skill_cap()).  Granted in 20 chunks:
  --               SkillLevel::train() zeroes exercise on level-up, so one
  --               lump would waste the overshoot (or, oversized, jump a
  --               whole level per cycle).  SET_FX drops C++ default args,
  --               so all four practice() args are mandatory.
  --   sweep    -> the weightless token item the recipe "crafts"; it only
  --               lands in inventory AFTER this hook returns, hence the
  --               next-turn queue rather than an inline remove.
  mod.recipe_eoc = require("lua/gen_recipe_eoc")

  local function sweep_token(you, token)
    if not you then return end
    local rm = {}
    -- all_items(false), NOT get_items(): get_items is a monster-only binding.
    for _, it in ipairs(you:all_items(false)) do
      if it:get_type():str() == token then rm[#rm + 1] = it end
    end
    for _, it in ipairs(rm) do you:remove_item(it) end
  end

  -- Concentration practice recipes -> proficiency-trait training. BN can't
  -- train proficiencies, so completing one of these feeds U.train_proficiency
  -- (grants the visible trait at 100%). pct-per-completion sets the crafting
  -- cost at 1 h/craft: basic 6 h -> 100/6, intermediate 8 h -> 100/8 (fork
  -- retune, down from upstream's steeper 16 h / 32 h). Intermediate gates on
  -- basic like the source recipe's prof requirement. Master has no practice
  -- recipe upstream -- power use only.
  local CONCENTRATION_RECIPES = {
    prac_concentration_basic = {
      trait = "PROF_CONCENTRATION_BASIC", pct = 100 / 6 },
    prac_concentration_intermediate = {
      trait = "PROF_CONCENTRATION_INTERMEDIATE", pct = 100 / 8,
      requires = "PROF_CONCENTRATION_BASIC" },
  }

  function mod.on_craft_result(params)
    local ok, err = pcall(function()
      -- BN never shows recipe.description in the crafting menu -- the info
      -- pane calls item::info() on the *result item*, which reads
      -- type->description (falling back from an item_vars_['description']
      -- override, checked first).  Every token recipe (practice/prac/psi)
      -- shares one result item id, so without this they'd all show the same
      -- generic token flavor text regardless of which power is selected.
      -- Runs on BOTH the preview dummy (menu browsing) and the real craft
      -- item -- unlike the XP/EOC/sweep logic below, decorating a preview is
      -- exactly the point here, so this runs BEFORE the params.craft guard.
      local rec = params and params.recipe
      local disp_item = params and params.item
      if rec and disp_item then
        local desc = mod.recipe_eoc.desc[rec:ident():str()]
        if desc then
          disp_item:set_var_str("description",
            mod.u.interp(params.crafter or gapi.get_avatar(), nil, desc))
        end
      end
      -- The crafting GUI ALSO fires this hook to decorate preview items
      -- (crafting_gui.cpp apply_craft_result_hooks: info pane + COMPARE).
      -- Only the real completion site (crafting.cpp complete_craft) passes
      -- the in-progress craft item — without this guard, merely browsing
      -- the menu grants XP / runs study EOCs / queues sweeps.
      if not (params and params.craft) then return end
      -- Psychometry: a crafted item's only impression is its maker's.
      if disp_item and mod.psy_stamp_crafted then
        mod.psy_stamp_crafted(disp_item, params.crafter)
      end
      if not rec then return end
      local ident = rec:ident():str()
      local you = params.crafter or gapi.get_avatar()
      if not you then return end
      local eoc_id = mod.recipe_eoc.eoc[ident]
      if eoc_id then
        local fn = mod.eoc[eoc_id]
        if fn then
          fn(you, you, {})                   -- DDA you=target, npc=caster; self
        else
          gdebug.log_info("MoM-BN: recipe " .. eoc_id .. " not in mod.eoc")
        end
      end
      local prac = mod.recipe_eoc.practice[ident]
      if prac then
        local skill = SkillId.new(prac.skill)
        local chunk = math.max(1, math.floor(prac.amount / 20))
        for _ = 1, 20 do
          you:practice(skill, chunk, prac.cap, true)
        end
      end
      -- The ordering gate + progress/gate messaging now lives in
      -- train_proficiency (announce=true = deliberate practice craft, so it
      -- talks; the per-turn power-use trickle passes 3 args and stays silent).
      local ct = CONCENTRATION_RECIPES[ident]
      if ct then
        mod.u.train_proficiency(you, ct.trait, ct.pct, ct.requires, true)
      end
      local token = mod.recipe_eoc.sweep[ident]
      if token then
        util.queue_eoc(function(w) sweep_token(w, token) end, you, 1)
      end
    end)
    if not ok then
      gdebug.log_error("MoM-BN: on_craft_result: " .. tostring(err))
    end
  end

  -- EOC-activated items (2026-07-10, playtest round 2: matrix crystals were
  -- inert).  DDA use_action type effect_on_conditions -> BN Lua iuse actor
  -- "MOM_EOC_ITEM" (registered in preload.lua); per-item spec generated by
  -- port_items.py.  Contract (catalua_icallback_actor.cpp): params = {user,
  -- item, pos}, return = charges consumed.  We always return 0 and handle
  -- `consume` ourselves NEXT TURN: the C++ caller still holds the item
  -- reference when this returns (inline removal = use-after-free risk), and
  -- remove_item() rejects wielded items, so unwield first.  Consumption is
  -- by type id, first match only (don't eat spare crystals).
  mod.iuse_eoc = require("lua/gen_iuse_map")

  -- Remove ONE item of the given type: prefer a non-wielded copy (safe for
  -- remove_item); a wielded copy needs unwield() first, but unwield can be
  -- REFUSED (e.g. the post-awakening meditation activity) or can DROP the
  -- item to the ground (pack full) — so re-locate after unwielding, check
  -- the floor, and if the item is still stuck in hand retry next turn
  -- (bounded).  Round-2 playtest: blind unwield-then-remove hit
  -- "Tried to remove a item not in inventory" (inventory.cpp:669).
  local function consume_one(you, tid, tries)
    if not you then return end
    local wielded = nil
    for _, it in ipairs(you:all_items(false)) do
      if it:get_type():str() == tid then
        if you:is_wielding(it) then
          wielded = it
        else
          you:remove_item(it)
          return
        end
      end
    end
    if wielded then
      you:unwield()
      -- find where it ended up: inventory (stowed) or the floor (dropped)
      for _, it in ipairs(you:all_items(false)) do
        if it:get_type():str() == tid and not you:is_wielding(it) then
          you:remove_item(it)
          return
        end
      end
      local map = gapi.get_map()
      local pos = you:get_pos_ms()
      for _, it in ipairs(map:get_items_at(pos):items()) do
        if it:get_type():str() == tid then
          map:detach_item_at(pos, it)   -- Lua drops the ref -> item destroyed
          return
        end
      end
      -- unwield refused (busy) — try again next turn, give up after ~30
      tries = (tries or 0) + 1
      if tries < 30 then
        util.queue_eoc(function(w) consume_one(w, tid, tries) end, you, 1)
      else
        gdebug.log_info("MoM-BN: consume_one gave up on " .. tid)
      end
    end
  end

  function mod.iuse_eoc_item(params)
    -- Elixirs (entry.drink) must return > 0: BN's Character::eat invokes the
    -- use_action first and cancels the drink on <= 0 (consumption.cpp:905).
    -- Decided up front so an EOC error still lets the drink go through.
    local used = 0
    do
      local it0 = params and params.item
      local okd, e0 = pcall(function() return mod.iuse_eoc[it0:get_type():str()] end)
      if okd and e0 and e0.drink then used = 1 end
    end
    local ok, err = pcall(function()
      local you = params and params.user
      local it = params and params.item
      if not (you and it) then return end
      local tid = it:get_type():str()
      local entry = mod.iuse_eoc[tid]
      if not entry then
        -- copy-from children can inherit the use_action without a map entry
        gdebug.log_info("MoM-BN: no iuse entry for " .. tid)
        return
      end
      if entry.need_wielding and not you:is_wielding(it) then
        gapi.add_msg("You need to be holding it to do that.")
        return
      end
      -- Which crystal was just used, for mom_eoc's spent-crystal drains
      -- (EOC_*_CRYSTAL_DRAINING): they pay the black crystal on this record
      -- instead of upstream's "still carrying it?" check, which consume_one
      -- (queued below, and drained first) always beat.
      mod._crystal_used = mod._crystal_used or {}
      mod._crystal_used[tid] = gapi.current_turn():to_turn()
      for _, id in ipairs(entry.eocs) do
        local fn = mod.eoc[id]
        if fn then
          fn(you, you, {})
        else
          gdebug.log_info("MoM-BN: iuse EOC " .. id .. " not in mod.eoc")
        end
      end
      if entry.consume then
        util.queue_eoc(function(w) consume_one(w, tid, 0) end, you, 1)
      end
    end)
    if not ok then
      gdebug.log_error("MoM-BN: iuse_eoc_item: " .. tostring(err))
    end
    return used
  end

  -- Electrokinetic "hacking interface" (fork Lua bridge, 2026-07-13).  BN's
  -- native hacking is hardcoded to itype_electrohack + 25 battery charges
  -- (iexamine.cpp / hacking_activity_actor) and DDA's HACK tool_quality doesn't
  -- exist here, so a psionic construct can't trip any of it.  We reimplement the
  -- two useful outcomes — card readers (unlock nearby metal doors) and gun safes
  -- (spring the lock) — in Lua, rolled against the power's own mastery instead
  -- of Computer skill.  (Gas-pump fuel theft is deliberately not reproduced.)
  -- Activated off the worn interface item; registered as iuse "MOM_HACK" in
  -- preload.lua and wired onto the electrohack items by port_items.py.
  local mmath = require("lua/mom_math")
  local hack_ids
  local function get_hack_ids()
    if hack_ids then return hack_ids end
    hack_ids = {
      readers = {
        TerId.new("t_card_science"):int_id(),
        TerId.new("t_card_military"):int_id(),
        TerId.new("t_card_industrial"):int_id(),
      },
      reader_broken = TerId.new("t_card_reader_broken"):int_id(),
      door_locked   = TerId.new("t_door_metal_locked"):int_id(),
      door_closed   = TerId.new("t_door_metal_c"):int_id(),
      gunsafe       = FurnId.new("f_gun_safe_el"):int_id(),
      gunsafe_open  = FurnId.new("f_gunsafe_o"):int_id(),
    }
    return hack_ids
  end

  local function is_reader(ids, tid)
    for _, r in ipairs(ids.readers) do
      if tid == r then return true end
    end
    return false
  end

  -- Unlock every locked metal door within radius 3 of the reader, mirroring
  -- iexamine::cardreader / hacking_activity_actor's HACK_DOOR success.
  local function unlock_doors(map, center, ids)
    local n = 0
    for dx = -3, 3 do
      for dy = -3, 3 do
        local p = TripointBubMs.new(center.x + dx, center.y + dy, center.z)
        if map:get_ter_at(p) == ids.door_locked then
          map:set_ter_at(p, ids.door_closed)
          n = n + 1
        end
      end
    end
    return n
  end

  function mod.iuse_hack(params)
    local ok, err = pcall(function()
      local you = params and params.user
      if not you then return end
      local ids = get_hack_ids()
      local map = gapi.get_map()
      local origin = you:get_pos_ms()

      -- find an adjacent hackable: card reader (terrain) or gun safe (furniture)
      local target, kind
      for dx = -1, 1 do
        for dy = -1, 1 do
          if not target then
            local p = TripointBubMs.new(origin.x + dx, origin.y + dy, origin.z)
            if is_reader(ids, map:get_ter_at(p)) then
              target, kind = p, "door"
            elseif map:get_furn_at(p) == ids.gunsafe then
              target, kind = p, "safe"
            end
          end
        end
      end
      if not target then
        gapi.add_msg(MsgType.info,
          "There's nothing here your hacking interface can reach.")
        return
      end

      -- Roll vs the power's combined mastery (not Computer skill), keeping BN's
      -- INT contribution; two rng draws give a rough normal-ish spread.
      local mastery =
        math.max(mmath.spell_level(you, "electrokinetic_hacking_interface"), 0) +
        math.max(mmath.spell_level(you, "electrokinetic_hacking_interface_knack"), 0)
      local skill = mastery + math.floor((you:get_int() - 8) / 4)
      local roll = skill + gapi.rng(-3, 3) + gapi.rng(-3, 3)
      you:mod_moves(-100)   -- a focused moment (channeling time is the spell's own)

      if roll < 0 then
        gapi.add_msg(MsgType.bad,
          "Your surge misfires — a short circuit, and an alarm blares!")
        pcall(function() gapi.play_variant_sound("environment", "alarm", 100) end)
        return
      elseif roll < 6 then
        gapi.add_msg(MsgType.warning,
          "You probe the circuits but can't crack them — no alarm, at least.")
        return
      end

      if kind == "safe" then
        map:set_furn_at(target, ids.gunsafe_open)
        gapi.add_msg(MsgType.good,
          "The safe's lock yields to your will and swings open.")
      else
        map:set_ter_at(target, ids.reader_broken)
        local n = unlock_doors(map, target, ids)
        if n > 0 then
          gapi.add_msg(MsgType.good,
            "The panel sparks dead and the nearby doors unlock.")
        else
          gapi.add_msg(MsgType.good,
            "The panel sparks dead — but there are no locked doors nearby.")
        end
      end
    end)
    if not ok then
      gdebug.log_error("MoM-BN: iuse_hack: " .. tostring(err))
    end
    return 0
  end

  -- Event-EOC dispatch (2026-07-09).  Upstream `eoc_type: EVENT` EOCs (keyed
  -- by `required_event`) are all transpiled into mod.eoc; the transpiler
  -- collects their ids into mod.gen_events.  Wired: game_start + game_begin
  -- (below — this makes the SECRET contemplation recipes reachable, their
  -- per-path teachers being game_begin EOCs) and, per cast, spellcasting_finish
  -- + opens_spellbook (2026-07-14, the Nether Attunement / power-cost /
  -- metaphysics-XP event class — see fire_spell_cast_events and the cast-map
  -- loop above, which detect casts via caster-side markers since BN fires no
  -- spell event) and, avatar-only and melee-hits-only, character_takes_damage
  -- (2026-08-16, from mod.on_melee_attacked's hit_me branch — see the comment
  -- there; BN has no generic "took damage" hook, so ranged/thrown/fire/fall
  -- damage still doesn't fire it).  Remaining events (avatar_moves, …) stay
  -- dormant until their dispatch lands (spec §12);
  -- [[reference_mom_event_eoc_dispatch_gap]] has the full dead-events list.
  -- DDA event semantics here: u = the avatar, no beta talker.  Each EOC
  -- carries its own trait/spell-level conditions, so dispatch is
  -- unconditional and pcall-guarded per EOC.
  local MOD_ID = game.current_mod   -- only valid at load time; capture now
  -- (fire_event_eocs is defined earlier, ahead of the cast-map loop.)

  -- game_start EOCs are NOT idempotent (u_awakening_countup += 1, the
  -- power-learning timer globals), so they fire exactly once per character,
  -- guarded by a persisted character var.  Checking the guard on load too
  -- retro-initializes characters created before this dispatch existed.
  local function fire_game_start_once(you)
    if V.uget(you, "gamestart_events_fired") == 1 then return end
    V.uset(you, "gamestart_events_fired", 1)
    fire_event_eocs("game_start", you)
    -- Heart of Fire challenge scenario: BN's scenario loader has no "eoc"
    -- field at all (scenario.cpp's mandatory/optional list), so the
    -- upstream scenario-select payload (bonus knack levels, recipe unlock,
    -- awakening countup) is bridged here instead, gated on the scenario's
    -- own SCEN_HEART_OF_FIRE marker (forced_traits) -- reuses this same
    -- once-only guard, so u_awakening_countup += 50 can't double-apply on a
    -- later save/load.
    if you:has_trait(MutationBranchId.new("SCEN_HEART_OF_FIRE")) then
      local fn = mod.eoc["EOC_MOM_SCEN_HEART_OF_FIRE_INITIATE"]
      if fn then
        local ok, err = pcall(fn, you, nil, {})
        if not ok then
          gdebug.log_error("MoM-BN: scenario eoc EOC_MOM_SCEN_HEART_OF_FIRE_INITIATE: " ..
                           tostring(err))
        end
      end
    end
  end

  -- ==========================================================================
  -- Mind Sonar  (fork replacement for DDA "Sense Minds")
  -- --------------------------------------------------------------------------
  -- DDA's telepathic_mind_sense revealed minded creatures on the map (the "?"
  -- glyph) through an `enchantments: special_vision` block.  BN's engine has NO
  -- special_vision and NO data-driven creature-detection hook at all
  -- (Character::sees_with_specials is hardcoded to a fixed trait/bionic list),
  -- so a 1:1 port is impossible.  Fork adaptation (user decision 2026-07-20):
  -- reframe the power as a periodic "sonar" that sweeps for nearby SAPIENT
  -- minds and reports each by compass direction + distance band in the message
  -- log.  It can't paint them on the map, but it tells you they're there and
  -- roughly where -- and a level-scaled sweep RANGE (vs DDA's short continuous
  -- vision) makes it real recon.  Full census on every pulse, log only.
  --
  -- "A mind" in BN == an NPC (is_npc) or any monster WITHOUT PSIPROOF (robots
  -- and psi-warded foes carry it; 2026-11-16 widened this from HUMAN-only to
  -- every living thing, user decision).  Telepathy-immune targets
  -- (eff_monster_immune_to_telepathy) are skipped.
  --
  -- Driven off effect_telepath_sense_minds (EFFECT_LUA_ON_ADDED/REMOVED, set by
  -- port_effects.apply_fork_overrides): add -> immediate census + install the
  -- recurring pulse; remove -> tear it down.  Cadence tightens as the power
  -- levels.  mod.recurring is runtime-only, so on_game_load reconciles the pulse
  -- after a reload (like re-casting would).
  local SONAR_EFF   = "effect_telepath_sense_minds"
  local SONAR_SPELL = "telepathic_mind_sense"
  local SONAR_KNACK = "telepathic_mind_sense_knack"
  local SONAR_PSIPROOF_FLAG = (MonsterFlag and MonsterFlag.PSIPROOF) or nil

  local function sonar_level(you)
    -- DDA summed the power's level and its knack level; clamp each to >= 0.
    local a = mod.math.spell_level(you, SONAR_SPELL)
    local b = mod.math.spell_level(you, SONAR_KNACK)
    return math.max(0, a) + math.max(0, b)
  end

  local function sonar_range(lvl)
    -- Generous, level-scaled sweep radius: ~11 tiles fresh, up to the reality
    -- bubble edge at mastery (vs DDA's stingy level*2 continuous vision).
    return math.max(8, math.min(60, U.round(8 + lvl * 3)))
  end

  local function sonar_period(lvl)
    -- Refresh cadence tightens with mastery: ~28 turns fresh -> ~8 at high level.
    return math.max(8, math.min(28, U.round(28 - lvl * 1.4)))
  end

  local function sonar_compass(dx, dy)
    if dx == 0 and dy == 0 then return "right here" end
    local ax, ay = math.abs(dx), math.abs(dy)
    local ns = (dy < 0) and "north" or "south"
    local ew = (dx > 0) and "east" or "west"
    if ax > ay * 2 then return ew end
    if ay > ax * 2 then return ns end
    return ns .. ew
  end

  -- band: 1 = adjacent, 2 = close, 3 = nearby, 4 = distant
  local function sonar_distance(band)
    if band == 1 then return locale.gettext("right beside you") end
    if band == 2 then return locale.gettext("close by") end
    if band == 4 then return locale.gettext("far off") end
    return locale.gettext("nearby")
  end

  local function sonar_direction(dir, dz)
    if dir == "right here" then
      if dz < 0 then return locale.gettext("directly below you") end
      if dz > 0 then return locale.gettext("directly above you") end
      return locale.gettext("right here")
    end
    local directions = {
      north = locale.pgettext("mind sonar direction", "north"),
      south = locale.pgettext("mind sonar direction", "south"),
      east = locale.pgettext("mind sonar direction", "east"),
      west = locale.pgettext("mind sonar direction", "west"),
      northeast = locale.pgettext("mind sonar direction", "northeast"),
      northwest = locale.pgettext("mind sonar direction", "northwest"),
      southeast = locale.pgettext("mind sonar direction", "southeast"),
      southwest = locale.pgettext("mind sonar direction", "southwest"),
    }
    local label = directions[dir]
    if dz < 0 then return string.format(locale.gettext("%s and below"), label) end
    if dz > 0 then return string.format(locale.gettext("%s and above"), label) end
    return label
  end
  local function sonar_band(d)
    if d <= 1 then return 1 elseif d <= 5 then return 2
    elseif d <= 12 then return 3 else return 4 end
  end

  local function sonar_is_mind(cr, you)
    if not cr then return false end
    local ok, res = pcall(function()
      if cr:is_avatar() then return false end
      if cr:is_hallucination() then return false end
      if cr:is_dead() then return false end
      if cr:has_effect(EffectTypeId.new("eff_monster_immune_to_telepathy")) then
        return false
      end
      if cr:is_npc() then return true end
      -- 2026-11-16 (user decision): every LIVING monster registers.  PSIPROOF
      -- now marks only robots and deliberate psi wards (port_monsters
      -- PSI_WARD_IDS / PSI_NULL species), and both stay off the sonar.
      if cr:is_monster() then
        if SONAR_PSIPROOF_FLAG ~= nil and cr:has_flag(SONAR_PSIPROOF_FLAG) then
          return false
        end
        return true
      end
      return false
    end)
    return ok and res == true
  end
  -- Shared "is this a mind telepathy can touch" test (2026-11-21): the noetic
  -- interference rifle (mom_rnid.lua) uses the same list as Mind Sonar.
  mod.is_psi_mind = sonar_is_mind

  local function sonar_census(you)
    you = you or gapi.get_avatar()
    if not you then return end
    pcall(function()
      local origin = you:get_pos_ms()
      local lvl = sonar_level(you)
      local R = sonar_range(lvl)
      local groups, order = {}, {}
      for _, cr in ipairs(gapi.get_all_creatures()) do
        if sonar_is_mind(cr, you) then
          local p = cr:get_pos_ms()
          local d = U.dist(origin, p)
          if d <= R then
            local dir = sonar_compass(p.x - origin.x, p.y - origin.y)
            local dz = p.z < origin.z and -1 or (p.z > origin.z and 1 or 0)
            local bnd = sonar_band(d)
            local key = dir .. "|" .. dz .. "|" .. bnd
            local g = groups[key]
            if not g then
              g = { count = 0, hostile = 0, dir = dir, dz = dz, band = bnd,
                    name = nil, named = 0 }
              groups[key] = g
              order[#order + 1] = { key = key, d = d }
            end
            g.count = g.count + 1
            local hostile = false
            pcall(function()
              hostile = (cr:attitude_to(you) == Attitude.Hostile)
            end)
            if hostile then g.hostile = g.hostile + 1 end
            if lvl >= 4 then  -- progressive detail: name lone NPCs at mastery
              pcall(function()
                if cr:is_npc() then g.name = cr:get_name(); g.named = g.named + 1 end
              end)
            end
          end
        end
      end
      if #order == 0 then
        gapi.add_msg(MsgType.info,
          locale.gettext("You cast your mind outward, but sense no other minds nearby."))
        return
      end
      table.sort(order, function(a, b) return a.d < b.d end)
      for _, e in ipairs(order) do
        local g = groups[e.key]
        local qualifier = ""
        if g.hostile > 0 then
          if g.count == 1 then qualifier = locale.gettext(" It is hostile.")
          elseif g.hostile == g.count then qualifier = locale.gettext(" All of them are hostile.")
          else
            qualifier = string.format(locale.vgettext(
              " %d of them is hostile.", " %d of them are hostile.", g.hostile), g.hostile)
          end
        end
        local direction = sonar_direction(g.dir, g.dz)
        local distance = sonar_distance(g.band)
        local text
        if g.count == 1 and g.name and g.named == 1 then
          text = string.format(
            locale.gettext("You sense a mind: %s. Direction: %s. Distance: %s.%s"),
            g.name, direction, distance, qualifier)
        else
          text = string.format(locale.vgettext(
            "You sense %d mind. Direction: %s. Distance: %s.%s",
            "You sense %d minds. Direction: %s. Distance: %s.%s", g.count),
            g.count, direction, distance, qualifier)
        end
        gapi.add_msg(g.hostile > 0 and MsgType.warning or MsgType.info, text)
      end
    end)
  end

  local function sonar_start(you)
    you = you or gapi.get_avatar()
    if not you then return end
    sonar_census(you)  -- immediate census on activation / reload
    local p = sonar_period(sonar_level(you))
    mod.recurring["mind_sonar"] = {
      fn = function(y)
        sonar_census(y)
        local np = sonar_period(sonar_level(y))
        local r = mod.recurring["mind_sonar"]
        if r then r.min_turns = np; r.max_turns = np + 6 end
      end,
      min_turns = p,
      max_turns = p + 6,
      next_turn = nil,
      deactivate = function(y)
        local ok, has = pcall(function()
          return y:has_effect(EffectTypeId.new(SONAR_EFF))
        end)
        return not (ok and has)
      end,
    }
  end

  local function sonar_reconcile(you)
    -- After a reload, mod.recurring is empty but the PERMANENT effect persists;
    -- restart the pulse so the sonar keeps working without a re-cast.
    if mod.recurring["mind_sonar"] then return end
    if not you then return end
    local ok, has = pcall(function()
      return you:has_effect(EffectTypeId.new(SONAR_EFF))
    end)
    if ok and has then pcall(sonar_start, you) end
  end

  mod.effect_added_handlers[SONAR_EFF] = function(who)
    pcall(sonar_start, who or gapi.get_avatar())
  end
  mod.effect_removed_handlers[SONAR_EFF] = function(_who)
    mod.recurring["mind_sonar"] = nil
  end

  -- Restart re-arm for maintained-power XP loops.  A channeled power's spell XP
  -- comes from a DRAIN loop that self-requeues through util.queue -- an IN-MEMORY
  -- table (mom_util).  main.lua runs once per PROCESS, so a full game restart
  -- (quit-to-desktop + relaunch) boots a fresh Lua VM with an empty queue: the
  -- PERMANENT effect + carrier survive (saved), but the XP loop is gone and the
  -- power never levels again until re-cast.  (In-session save/reload keeps the
  -- VM, so the queue and its live loops persist -- re-arming THEN would DOUBLE
  -- them.)  So re-arm exactly once per process boot, on the first game-entry:
  -- `drains_armed` is a per-VM upvalue (this factory runs once per VM).  A fresh
  -- character (on_game_started) has no active powers yet -> no-op; a loaded save
  -- restarts every active power's loop.
  --   Generated loops: mod.eoc keys ending `_DRAIN`, gated by their side-effect-
  --   free condition in mod.eoc_conds (has_effect / has_item / ctx).  Three
  --   one-shot `_DRAIN`s are NOT self-requeue loops (return-true, real side
  --   effects) -> excluded.  Hand pilots register in mod.rearm_drains (mom_eoc).
  local REARM_EXCLUDE = {
    EOC_EATER_DRAIN = true,
    EOC_FOOD_PHOTOKIN_DRAIN = true,
    EOC_VITA_SUPER_HEAL_DRAIN = true,
  }
  local drains_armed = false
  local function cold_boot_rearm(you)
    if drains_armed then return end
    drains_armed = true
    if not you then return end
    local conds = mod.eoc_conds or {}
    for name, mfn in pairs(mod.eoc) do
      if name:sub(-6) == "_DRAIN" and not REARM_EXCLUDE[name] then
        local cfn = conds[name]
        local active = false
        if cfn then
          local ok, r = pcall(cfn, you, nil, {})
          active = ok and r and true or false
        end
        if active then
          -- Kick with a short randomized delay: the drain body re-queues itself,
          -- so one kick restores the whole loop; the spread avoids ticking every
          -- restored power on the same turn.  npc = the avatar (== you for a
          -- self-power), matching the normal dispatch path (dispatch_eoc passes
          -- gapi.get_avatar()).  pcall-guarded: the queue drainer in on_every_x
          -- runs entries raw, so a post-load hiccup must not break the tick.
          util.queue_eoc(function(y) pcall(mfn, y, y, {}) end, you, gapi.rng(30, 120))
        end
      end
    end
    for _, d in ipairs(mod.rearm_drains or {}) do
      local ok, active = pcall(d.active, you)
      if ok and active then pcall(d.arm, you) end
    end
    -- Persistent delayed EOCs (U.queue_persistent_eoc: elixir comedowns).  Re-queue
    -- any whose stored fire turn is still pending; an overdue one fires shortly.
    local now = gapi.current_turn():to_turn()
    for name, _ in pairs(mod.eoc) do
      if name:sub(-9) == "_COMEDOWN" then
        local fire = mod.vars.uget(you, "pq_" .. name)
        if fire > 0 then
          local delay = math.max(fire - now, gapi.rng(30, 120))
          util.queue_eoc(function(y) mod.u.fire_persistent_eoc(y, name, fire) end, you, delay)
        end
      end
    end
  end

  function mod.on_game_started()
    local you = gapi.get_avatar()
    if not you then return end
    pcall(function() mod.math.enforce_skill_caps(you) end)  -- Metaphysics <= 15
    cold_boot_rearm(you)  -- claim the per-VM re-arm slot (no-op for a new char)
    fire_game_start_once(you)
    fire_event_eocs("game_begin", you)
    if mod.contemplation then mod.contemplation.teach_known(you) end
    mod.u.discard_power_news()  -- starting powers aren't news
  end

  function mod.on_game_load()
    -- Rebind global-var storage FIRST: loading a save deserializes nested
    -- mod_storage tables into fresh tables (catalua_serde.cpp:274), so the
    -- `globals` reference mom_vars captured at data-load time goes stale —
    -- reads would miss every loaded value and writes would vanish on the
    -- next save.
    mod.vars.bind_storage(game.mod_storage[MOD_ID])
    local you = gapi.get_avatar()
    if not you then return end
    pcall(function() mod.math.enforce_skill_caps(you) end)  -- Metaphysics <= 15
    cold_boot_rearm(you)  -- restart maintained-power XP loops after a full restart
    fire_game_start_once(you)
    fire_event_eocs("game_begin", you)
    if mod.contemplation then mod.contemplation.teach_known(you) end
    sonar_reconcile(you)  -- restart the Mind Sonar pulse if its effect survived
    pcall(mod.nullification_restore_legacy, you)  -- pre-2026-10 save migration
    pcall(mod.warped_strikes_legacy_cleanup, you) -- ditto
    mod.u.discard_power_news()  -- re-arms/migrations on load aren't news
  end

  function mod.on_game_save() end
end
