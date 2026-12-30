-- mom_eoc: translated effect_on_condition functions.
-- Populated by tools/eoc_transpile.py output + hand-finished cases.
-- Naming: M.EOC_<UPSTREAM_ID>(you, npc, ctx) — same signature as the
-- generated EOCs in gen_eoc.lua (these hand versions override them); keep
-- upstream IDs literal so
-- run_eocs chains read the same as the JSON they came from.  mom_hooks
-- dispatches into this table when a cast-marker effect lands (looked up at
-- fire time, so transpiler output can extend it later).
-- Called from main.lua as require("lua/mom_eoc")(mod) so all modules share
-- one mod.math / mod.util instance.
return function(mod)
  local m = mod.math
  local util = mod.util
  local U = mod.u
  local M = {}

  -- ==========================================================================
  -- Phase 2 pilot: Physical Enhancement (maintained concentration power).
  -- Upstream chain (powers/biokinesis_concentration_eocs.json):
  --   INITIATE: toggle on -> message, effect PERMANENT, maintenance +1,
  --             schedule DRAIN; toggle off -> REMOVE.
  --   DRAIN:    attunement roll + spell XP + concentration check, reschedule.
  --   REMOVE:   lose effect, maintenance -1.
  -- Maintenance count is derived (mom_math.maintained_count), not stored.
  -- ==========================================================================

  local PHYS_EFFECT = "effect_biokin_physical"
  local PHYS_SPELL = "biokin_physical_enhance"

  m.register_maintenance(PHYS_EFFECT)

  -- Upstream drain cadence: rng(level*15+90, level*90+450) seconds.
  local function phys_drain_delay(lvl)
    lvl = math.max(lvl, 0)
    return gapi.rng(lvl * 15 + 90, lvl * 90 + 450)
  end

  local function phys_drain(you)
    local eid = EffectTypeId.new(PHYS_EFFECT)
    if not you:has_effect(eid) then return end  -- power ended; stop rescheduling
    util.channel_surge(you, 4, m)  -- fork: raised 2 -> 4, this super-buff costs more to hold
    -- TODO(phase3): psionic_power_experience_formula(); flat stand-in for now.
    m.gain_spell_exp(you, PHYS_SPELL, 50)
    -- TODO(phase4): calorie cost + concentration check
    -- (EOC_PSI_MAINTENANCE_CALORIE_COST_CALCULATOR, EOC_POWER_MAINTENANCE_CONCENTRATION_CHECK).
    util.queue_eoc(phys_drain, you, phys_drain_delay(m.spell_level(you, PHYS_SPELL)))
  end

  M.EOC_BIOKIN_PHYSICAL_ENHANCE_INITIATE = function(you, npc, ctx)
    local eid = EffectTypeId.new(PHYS_EFFECT)
    if you:has_effect(eid) then
      return M.EOC_BIOKIN_REMOVE_PHYSICAL_ENHANCE(you, npc, ctx)
    end
    gapi.add_msg(MsgType.good, "You suffuse your body with focused psionic energy.")
    local lvl = math.max(m.spell_level(you, PHYS_SPELL), 0)
    -- FORK 'Personal Enhancement': boost all four stats (STR/DEX/INT/PER) by an
    -- amount scaling with BOTH power level and Intelligence.  Target design
    -- anchors: +1 each at (level 1, INT 8) and +10 each at (level 15, INT 12) =>
    --   bonus = round((level + INT - 7) / 2), clamped to [1, 10].
    -- The effect JSON adds +1 to every stat per intensity step, so bonus ==
    -- intensity.  7-day duration stands in for PERMANENT until concentration
    -- checks land.
    local bonus = math.floor((lvl + m.int(you) - 7) / 2 + 0.5)
    local intensity = math.max(1, math.min(bonus, 10))
    you:add_effect(eid, TimeDuration.from_days(7), nil, intensity)
    util.queue_eoc(phys_drain, you, phys_drain_delay(lvl))
  end

  M.EOC_BIOKIN_REMOVE_PHYSICAL_ENHANCE = function(you, npc, ctx)
    local eid = EffectTypeId.new(PHYS_EFFECT)
    if you:has_effect(eid) then
      you:remove_effect(eid)  -- remove_message comes from the effect JSON
    end
  end

  -- ==========================================================================
  -- No Go Zone (C) -- ORIGINAL Bright Nights fork power (NOT in upstream MoM).
  -- A maintained telekinetic exclusion field.  Every turn, any non-allied
  -- monster standing in one of the 8 tiles adjacent to the caster is shoved
  -- one tile outward (range 1 -> range 2).  Enemies may loiter at range 2 and
  -- use reach/ranged attacks, but cannot hold a melee tile.  Contrast with the
  -- teleporter's Reactive Displacement, which only yanks an attacker away
  -- AFTER it lands a hit: this refuses adjacency outright and continuously.
  -- Structure mirrors the Physical Enhancement maintained-power pilot above
  -- (INITIATE toggles; a slow DRAIN accrues XP + reschedules; REMOVE ends it).
  -- The per-turn enforcement is EOC_TELEKIN_NOGOZONE_TICK, dispatched from
  -- mom_hooks' on_every_x (like the contemplation grind's per-turn tick).
  -- ==========================================================================
  local NOGO_EFFECT = "effect_telekinetic_nogozone"
  -- Pre-resolved: the TICK below runs from on_every_x EVERY turn, and a fresh
  -- EffectTypeId.new() per turn is a needless boundary cost (perf 2026-08-14).
  local NOGO_EID = EffectTypeId.new(NOGO_EFFECT)
  local NOGO_SPELL = "telekinetic_nogozone"
  m.register_maintenance(NOGO_EFFECT)

  -- Slow upkeep cadence (seconds), same shape as Reactive Displacement's drain.
  local function nogo_drain_delay(lvl)
    lvl = math.max(lvl, 0)
    return gapi.rng(lvl * 4 + 20, lvl * 4 + 200)
  end

  local function nogo_drain(you)
    if not you:has_effect(NOGO_EID) then return end  -- ended
    util.channel_surge(you, 3, m)          -- channeled-power difficulty = 3
    m.gain_spell_exp(you, NOGO_SPELL, 50)  -- maintaining it trains the power
    util.queue_eoc(nogo_drain, you, nogo_drain_delay(m.spell_level(you, NOGO_SPELL)))
  end

  -- Per-turn field enforcement: shove every adjacent non-ally out to range 2.
  -- friendly ~= 0 marks the player's own pets/allies (CDDA convention) -- never
  -- shove those.  U.shove is obstacle-aware: a monster backed against a wall
  -- simply isn't moved that turn (rare corner case, acceptable).
  M.EOC_TELEKIN_NOGOZONE_TICK = function(you, npc, ctx)
    if not you:has_effect(NOGO_EID) then return false end
    local origin = you:get_pos_ms()
    for _, mon in ipairs(gapi.get_all_monsters()) do
      if mon:get_hp() > 0 and mon.friendly == 0
         and U.dist(origin, mon:get_pos_ms()) == 1 then
        U.shove(mon, you, 1)               -- one step away: range 1 -> range 2
      end
    end
    return true
  end

  M.EOC_TELEKIN_NOGOZONE_INITIATE = function(you, npc, ctx)
    local eid = NOGO_EID
    if you:has_effect(eid) then            -- re-cast toggles the power off
      return M.EOC_TELEKIN_REMOVE_NOGOZONE(you, npc, ctx)
    end
    U.msg(you, "You raise a telekinetic cordon; nothing will crowd you now.",
          MsgType.good, ctx)
    you:add_effect(eid, TimeDuration.from_days(7), nil, 1)  -- PERMANENT stand-in
    util.queue_eoc(nogo_drain, you, nogo_drain_delay(m.spell_level(you, NOGO_SPELL)))
    M.EOC_TELEKIN_NOGOZONE_TICK(you, npc, ctx)  -- clear your space immediately
    return true
  end

  M.EOC_TELEKIN_REMOVE_NOGOZONE = function(you, npc, ctx)
    local eid = NOGO_EID
    if you:has_effect(eid) then
      you:remove_effect(eid)  -- remove_message comes from the effect JSON
    end
    return true
  end
  -- "Stop concentrating" menu condition (eoc_transpile _add_menu_entry): list
  -- No Go Zone only while it's up, like the transpiled REMOVE entries.
  mod.eoc_conds = mod.eoc_conds or {}
  mod.eoc_conds.EOC_TELEKIN_REMOVE_NOGOZONE = function(you)
    return you:has_effect(NOGO_EID)
  end

  -- Parallel Armament (C): the rest is in mom_parallel.lua, whose effect-removed
  -- handler gives the floating guns their weight back.
  local PARALLEL_EID = EffectTypeId.new("effect_telekinetic_parallel_armament")
  M.EOC_TELEKIN_REMOVE_PARALLEL_ARMAMENT = function(you)
    if you:has_effect(PARALLEL_EID) then you:remove_effect(PARALLEL_EID) end
    return true
  end
  mod.eoc_conds.EOC_TELEKIN_REMOVE_PARALLEL_ARMAMENT = function(you)
    return you:has_effect(PARALLEL_EID)
  end

  -- ==========================================================================
  -- [Ψ]Circuit Sense (C): ORIGINAL fork power (NOT upstream MoM).  A maintained
  -- Electrokinetic buff that raises effective Electronics skill by +3 while up
  -- (crafting, repair, any Electronics check) -- Electronics-only, no speed
  -- component (BN crafting speed is global-only; user chose the pure version
  -- 2026-07-13).  The +3 is carried by the hidden trait MOM_CIRCUIT_SENSE
  -- (mut_enchantments SKILL_LEVEL_ELECTRONICS); INITIATE grants it, and
  -- mom_hooks' effect-removed handler strips it whenever the buff ends by ANY
  -- means (re-cast toggle, concentration break, or expiry) so the +3 can never
  -- outlive the power.  No per-turn tick -- the enchantment is passive while the
  -- trait is held.
  -- ==========================================================================
  local CIRCUIT_EFFECT = "effect_electrokinetic_circuit_sense"
  local CIRCUIT_SPELL = "electrokinetic_circuit_sense"
  local CIRCUIT_TRAIT = "MOM_CIRCUIT_SENSE"
  m.register_maintenance(CIRCUIT_EFFECT)

  local function circuit_drain_delay(lvl)
    lvl = math.max(lvl, 0)
    return gapi.rng(lvl * 4 + 20, lvl * 4 + 200)
  end

  local function circuit_drain(you)
    if not you:has_effect(EffectTypeId.new(CIRCUIT_EFFECT)) then return end  -- ended
    util.channel_surge(you, 2, m)          -- channeled-power difficulty = 2
    m.gain_spell_exp(you, CIRCUIT_SPELL, 50)
    util.queue_eoc(circuit_drain, you, circuit_drain_delay(m.spell_level(you, CIRCUIT_SPELL)))
  end

  M.EOC_ELECTROKIN_CIRCUIT_SENSE_INITIATE = function(you, npc, ctx)
    local eid = EffectTypeId.new(CIRCUIT_EFFECT)
    if you:has_effect(eid) then            -- re-cast toggles the power off
      return M.EOC_ELECTROKIN_REMOVE_CIRCUIT_SENSE(you, npc, ctx)
    end
    U.msg(you, locale.gettext("You open your senses to the flow of current; the workings of every circuit feel obvious."), MsgType.good, ctx)
    you:add_effect(eid, TimeDuration.from_days(7), nil, 1)  -- PERMANENT stand-in
    U.set_mutation(you, CIRCUIT_TRAIT)     -- carries +3 SKILL_LEVEL_ELECTRONICS
    util.queue_eoc(circuit_drain, you, circuit_drain_delay(m.spell_level(you, CIRCUIT_SPELL)))
    return true
  end

  M.EOC_ELECTROKIN_REMOVE_CIRCUIT_SENSE = function(you, npc, ctx)
    local eid = EffectTypeId.new(CIRCUIT_EFFECT)
    if you:has_effect(eid) then
      you:remove_effect(eid)  -- fires the effect-removed handler -> strips trait
    end
    U.unset_mutation(you, CIRCUIT_TRAIT)  -- belt-and-suspenders (idempotent)
    return true
  end
  -- "Stop concentrating" menu condition (eoc_transpile _add_menu_entry): list
  -- Circuit Sense only while it's up, like the transpiled REMOVE entries.
  mod.eoc_conds = mod.eoc_conds or {}
  mod.eoc_conds.EOC_ELECTROKIN_REMOVE_CIRCUIT_SENSE = function(you)
    return you:has_effect(EffectTypeId.new(CIRCUIT_EFFECT))
  end

  -- Restart re-arm registration.  These three hand pilots drive their XP DRAIN
  -- through LOCAL closures queued in util.queue (in-memory), not through a
  -- generated `EOC_*_DRAIN` in mod.eoc -- so mom_hooks' generated-drain scan
  -- can't see them.  Register each as { active, arm } in the shared
  -- mod.rearm_drains list; mom_hooks.cold_boot_rearm re-queues the active ones
  -- once per process boot (see the reload/restart note there).
  mod.rearm_drains = mod.rearm_drains or {}
  local function reg_hand_drain(effect_id, drain_fn, delay_fn, spell)
    mod.rearm_drains[#mod.rearm_drains + 1] = {
      active = function(you) return you:has_effect(EffectTypeId.new(effect_id)) end,
      arm = function(you) util.queue_eoc(drain_fn, you, delay_fn(m.spell_level(you, spell))) end,
    }
  end
  reg_hand_drain(PHYS_EFFECT, phys_drain, phys_drain_delay, PHYS_SPELL)
  reg_hand_drain(NOGO_EFFECT, nogo_drain, nogo_drain_delay, NOGO_SPELL)
  reg_hand_drain(CIRCUIT_EFFECT, circuit_drain, circuit_drain_delay, CIRCUIT_SPELL)

  -- ==========================================================================
  -- [Ψ]Clairvoyance (C): reworked from upstream's remote fd_clairvoyant field
  -- (no BN equivalent) to a SELF see-through-walls buff (user decision, QA
  -- round 4).  Toggle: cast to open the inner eye, cast again to close it.
  -- The self-effect effect_clair_voyance carries BN's CLAIRVOYANCE (radius)
  -- via the MOM_CLAIRVOYANCE carrier trait (TRAIT_BRIDGE above).
  -- strip_spell_math rewrites clair_voyance to the effect_on_condition marker
  -- bridge that dispatches here.
  -- ==========================================================================
  local CLAIR_EFFECT = "effect_clair_voyance"
  M.EOC_MOM_CLAIRVOYANCE_TOGGLE = function(you, npc, ctx)
    local eid = EffectTypeId.new(CLAIR_EFFECT)
    if you:has_effect(eid) then
      you:remove_effect(eid)  -- remove_message from the effect JSON
      return
    end
    you:add_effect(eid, TimeDuration.from_minutes(30))
  end

  -- ==========================================================================
  -- Teleport-to-target spells.  Upstream these carry DDA's TARGET_TELEPORT
  -- spell flag (short_range_teleport to the aimed tile); BN has no such flag,
  -- so U.cast_spell intercepts these ids and teleports via Lua.  Range/scatter
  -- expressions mirror the upstream spell JSON math.
  -- ==========================================================================
  local U = mod.u
  local J = mod.jmath
  local function ppm(you)
    if J and J.psionic_power_modifiers then
      return J.psionic_power_modifiers(you)
    end
    return 1.0
  end

  -- teleport_phase: exact tile, range clamp((lvl*0.1 + 2) * ppm, 2, 4)
  U.teleport_spells["teleport_phase_real"] = {
    msg = "Phase to where?",
    range = function(you)
      return U.clamp((math.max(m.spell_level(you, "teleport_phase"), 0) * 0.1
                      + 2) * ppm(you), 2, 4)
    end,
  }

  -- teleport_farstep: range min((lvl*2 + 1) * ppm, 80), scatter ~1
  -- (upstream RANDOM_AOE rng(1, min(4 - 0.2*lvl, 1)) is effectively 1)
  U.teleport_spells["teleport_farstep_real"] = {
    msg = "Farstep to where?",
    range = function(you)
      return math.min((math.max(m.spell_level(you, "teleport_farstep"), 0) * 2
                       + 1) * ppm(you), 80)
    end,
    scatter = function(you) return 1 end,
  }

  -- warped strikes reactive warp: range 4, scatter ~2 (upstream aoe ternary
  -- always evaluates to 1 + 2 once the maintenance effect is up)
  U.teleport_spells["teleport_warper_combat_warp_chance_attacker"] = {
    msg = "Warp to where?",
    range = function(you) return 4 end,
    scatter = function(you) return 2 end,
  }

  -- Far Hand item pull: DDA effect "pickup" (area loot menu) has no BN
  -- equivalent — the ported spell carries effect:"none" (= BN's
  -- invalid-effect debugmsg).  Adapted to tile pick + drag-to-feet
  -- (U.pull_items_to).  Range = upstream min_range math:
  -- min(((pull_lvl + pull_knack_lvl) * 0.9 + 2) * ppm, 40).
  U.pickup_spells["telekinetic_item_pull_real"] = {
    msg = "Pull items from where?",
    range = function(you)
      local lvl = math.max(m.spell_level(you, "telekinetic_pull"), 0)
                  + math.max(m.spell_level(you, "telekinetic_pull_knack"), 0)
      return math.min((lvl * 0.9 + 2) * ppm(you), 40)
    end,
  }

  -- ==========================================================================
  -- [Ψ]Apportation (teleport_item_apport).  Upstream teleports the WIELDED ITEM
  -- to an aimed tile: inside a u_run_inv_eocs search the item is the beta ("n")
  -- talker, and npc_teleport moves that talker.  BN's Lua has no item-as-talker
  -- teleport, so the transpiler rendered npc_teleport as U.teleport_to_pos(npc,
  -- ...) -- which moved the CASTER ("it's teleporting me, not my object").  The
  -- "inside a solid object" guard also fell to a dead U.badcond (map_terrain_
  -- with_flag on a loc context_val was unportable).
  --
  -- BINDING WALL (user decision 2026-07-16): BN exposes NO non-interactive way to
  -- pull the WIELDED item out of your hand -- unwield() always pops the drop/stash
  -- dispose menu, and remove_primary_weapon() isn't bound to Lua.  remove_item()
  -- only silently detaches INVENTORY items.  So the fork apports a carried item
  -- you pick from a menu (real object moved intact, no dupe, no prompts) rather
  -- than the item in your hand -- stow a held item first to send it.  Overrides
  -- the transpiled EOC via main.lua's merge.  you = caster, npc unused.
  -- ==========================================================================
  M.EOC_TELEPORT_ITEM_APPORT = function(you, npc, ctx)
    ctx = ctx or {}
    you = you or gapi.get_avatar()
    if not you then return false end

    local lvl = math.max(m.spell_level(you, "teleport_item_apport"), 0)
    local cap = ((lvl * 2500) + 2000) * ppm(you)   -- volume cap, mL (upstream)

    -- Apportable = carried items remove_item can silently detach: your pack,
    -- including things inside worn containers.  The WIELDED item and WORN armor
    -- are excluded (the wielded one can't be freed without the dispose prompt;
    -- worn armor isn't loot to send).  volume > 0 only.
    local candidates, names = {}, {}
    for _, it in ipairs(you:all_items(false)) do
      if not you:is_wielding(it) and not you:is_worn(it)
         and U.item_volume(it) > 0 then
        candidates[#candidates + 1] = it
        names[#names + 1] = U.item_name(it)
      end
    end
    if #candidates == 0 then
      U.msg(you, locale.gettext("You have nothing you can apport.  (An item held in your hand can't be apported -- stow it in a pocket or pack first.)"),
            MsgType.neutral, ctx)
      return true
    end

    -- Pick which item (auto-select when there's only one).
    local pick = 1
    if #candidates > 1 then
      pick = U.select_menu("Apport which item?", names, nil, you, ctx)
      if not pick then return false end            -- cancelled the menu
    end
    local chosen = candidates[pick]
    local nm = U.item_name(chosen)                 -- capture before detach

    -- Size gate: item volume <= (lvl*2500 + 2000) mL * power modifiers.
    if U.item_volume(chosen) > cap then
      U.msg(you, string.format(locale.gettext("The air around %s wavers, but nothing happens.  It is too large to apport."), tostring(nm)), MsgType.neutral, ctx)
      return true
    end

    -- Aim the destination (line-of-sight, ranged): min((lvl*1.25 + 2)*ppm, 80).
    local range = math.min(((lvl * 1.25) + 2) * ppm(you), 80)
    local dest = U.query_tile(you, { range = range, msg = "Apport it to where?" })
    if not dest then
      U.msg(you, "Canceled", MsgType.neutral, ctx)
      return true
    end

    local map = gapi.get_map()
    if map:has_flag_at("WALL", dest) or map:has_flag_at("DOOR", dest) then
      U.msg(you, "You cannot apport an item inside a solid object.", MsgType.bad, ctx)
      return true
    end

    -- Detach the picked item and hand it to the map.  BINDING LIMIT: the only
    -- Lua detach we have, you:remove_item, is inv_remove_item -- it pulls loose
    -- items out of your inventory but NOT an item installed inside another item
    -- (a battery/magazine in a tool or gun, liquid sealed in a container).
    -- all_items() lists those internals, so the menu can offer one, but on a
    -- miss remove_item doesn't error cleanly: it strips the item's location
    -- first, then hands back a null-item stub -- which, passed to add_item,
    -- spams "null item to map" and drops nothing.  So validate the detached
    -- item (a real one has volume > 0; the null stub is 0 / unreadable) before
    -- placing it, and fail gracefully when it's a locked-in component.
    local ok, detached = pcall(function() return you:remove_item(chosen) end)
    local got_it = false
    if ok and detached then
      local vok, v = pcall(function() return U.item_volume(detached) end)
      got_it = vok and type(v) == "number" and v > 0
    end
    if not got_it then
      U.msg(you, string.format(locale.gettext("%s won't come loose -- it's installed inside another item (like a battery in a tool or ammo in a gun).  Take it out first, then apport it as a loose item."), tostring(nm)), MsgType.bad, ctx)
      return true
    end
    local leftover = map:add_item(dest, detached)
    if leftover then
      map:add_item(you:get_pos_ms(), leftover)
      U.msg(you, string.format(locale.gettext("%s resists the pull and reappears at your feet."), tostring(nm)),
            MsgType.bad, ctx)
      return true
    end
    U.msg(you, string.format(locale.gettext("%s grows freezing cold for a moment before vanishing."), tostring(nm)),
          MsgType.neutral, ctx)
    return true
  end

  -- ==========================================================================
  -- [Ψ]Relocation (teleport_relocation).  Upstream sends the WIELDED item to a
  -- Gateway-attuned destination.  The transpiled chain (PRE_CHECK -> SELECTOR
  -- -> SELECT_01..10) teleported the caster instead (2026-11-28).  The wielded
  -- item can't be taken silently either (see U.teleport_item_to_saved), so,
  -- like Apportation above, Relocation sends a CARRIED item you pick.
  -- Upstream order: destination first, then the size gate
  -- (lvl*10000 + 10000 mL) * power modifiers.  you = caster, npc unused.
  -- ==========================================================================
  M.EOC_TELEPORT_RELOCATION_PRE_CHECK = function(you, npc, ctx)
    ctx = ctx or {}
    you = you or gapi.get_avatar()
    if not you then return false end
    local Vr = mod.vars

    local keys, dnames = {}, {}
    for i = 1, 10 do
      local key = "gateway_destination_" .. i
      if Vr.uhas(you, key) then
        local nm = Vr.ustr(you, "gateway_destination_name_" .. i)
        if not nm or nm == "" then nm = "Destination " .. i end
        keys[#keys + 1] = key
        dnames[#dnames + 1] = "Item Portal: " .. nm
      end
    end
    if #keys == 0 then
      U.msg(you, "You have no attuned destination to send anything to.  "
            .. "(Attune one with Gateway first.)", MsgType.neutral, ctx)
      return true
    end

    local candidates, names = {}, {}
    for _, it in ipairs(you:all_items(false)) do
      if not you:is_wielding(it) and not you:is_worn(it)
         and U.item_volume(it) > 0 then
        candidates[#candidates + 1] = it
        names[#names + 1] = U.item_name(it)
      end
    end
    if #candidates == 0 then
      U.msg(you, "Try as you might, you cannot teleport nothing.  (An item held "
            .. "in your hand can't be relocated -- stow it in a pocket or pack first.)",
            MsgType.neutral, ctx)
      return true
    end

    local d = U.select_menu("Relocate to where?", dnames, nil, you, ctx)
    if not d then return false end
    local pick = 1
    if #candidates > 1 then
      pick = U.select_menu("Relocate which item?", names, nil, you, ctx)
      if not pick then return false end
    end
    local chosen = candidates[pick]
    local nm = U.item_name(chosen)

    local lvl = math.max(m.spell_level(you, "teleport_relocation"), 0)
    local cap = ((lvl * 10000) + 10000) * ppm(you)
    if U.item_volume(chosen) > cap then
      U.msg(you, nm .. " flickers and appears to shrink before returning to "
            .. "normal.  Nothing else happens.", MsgType.neutral, ctx)
      return true
    end

    local r = U.teleport_item_to_saved(you, chosen, you, keys[d])
    if r == true then
      U.msg(you, nm .. " vanishes with a faint pop sound.", MsgType.neutral, ctx)
    elseif r == "blocked" then
      U.msg(you, "The Nether will not open a way that far while you are "
            .. "mounted or aboard a vehicle.", MsgType.bad, ctx)
    elseif r == "stuck" then
      U.msg(you, nm .. " won't come loose -- it's installed inside another item "
            .. "(like a battery in a tool or ammo in a gun).  Take it out first.",
            MsgType.bad, ctx)
    elseif r == "home" then
      U.msg(you, nm .. " resists the pull and reappears at your feet.",
            MsgType.bad, ctx)
    else
      U.msg(you, "The way through the Nether won't open.", MsgType.bad, ctx)
    end
    return true
  end

  -- ==========================================================================
  -- Nether Attunement decay (QA round 3 meter redesign): the meter is a
  -- vitamin-scale char var (mom_math); upstream's vitamin decayed 1 per
  -- 5 minutes ("rate": "5 m").  The old int_decay path no longer applies —
  -- attunement_set resyncs the display effect on every write.
  -- ==========================================================================
  local V = mod.vars
  mod.recurring = mod.recurring or {}
  mod.recurring["mom_attunement_decay"] = {
    min_turns = 300, max_turns = 300,
    fn = function(you)
      local v = m.attunement(you)
      if v > 0 then U.attunement_set(you, v - 1) end
    end,
  }

  -- Crystalline elixir "nether boost" cost (fork restore).  DDA's potions carried
  -- a hidden vitamin (effect_matrix_potion_nether_boost) that raised psionic drain
  -- 1-2 every 5 minutes for the elixir's whole 30h — the corruption price of the
  -- drug.  Vitamins are designed out here, so the boost effect ported inert; re-add
  -- the cost as an attunement tick while ANY elixir is active.  At +1..2 vs the
  -- decay's -1 per 5 min, the meter climbs the entire time you're dosed, so leaning
  -- on elixirs pushes you toward Nether Attunement backlash — the intended tradeoff.
  local NETHER_BOOST_EID = EffectTypeId.new("effect_matrix_potion_nether_boost")
  mod.recurring["mom_potion_nether_boost"] = {
    min_turns = 300, max_turns = 300,
    fn = function(you)
      if you:has_effect(NETHER_BOOST_EID) then
        U.attunement_set(you, m.attunement(you) + U.rng(1, 2))
      end
    end,
  }

  -- ==========================================================================
  -- Effect-flag -> trait bridge.  BN implements some capabilities MoM grants
  -- via effect flags as TRAITS only (drowning checks trait_GILLS literally,
  -- character.cpp:8745).  port_effects.py stamps the Lua hook flags on these
  -- effects; here the real trait is granted while the effect is active.
  -- ==========================================================================
  mod.effect_added_handlers = mod.effect_added_handlers or {}
  mod.effect_removed_handlers = mod.effect_removed_handlers or {}
  -- Only the capabilities the generated carrier system does NOT cover stay
  -- here: GILLS is a trait-FLAG capability (not an enchantment), and
  -- Clairvoyance was hand-reworked (SPELL_REWRITE, no upstream enchantment).
  -- Perfected Motion / Marksman's Eye are now generated per-level carriers
  -- (see the generalized bridge below), so their hand entries are retired.
  -- Literal-trait capabilities (GILLS, NOPAIN, DEAF, HYPEROPIC) are generated:
  -- port_carriers EFFECT_FLAG_MAP real_traits -> lua/gen_trait_bridge.lua,
  -- merged in below.  Only hand-built bridges stay in this table.
  local TRAIT_BRIDGE = {
    -- [Ψ]Clairvoyance: self see-through-walls (CLAIRVOYANCE=radius enchantment).
    effect_clair_voyance = { "MOM_CLAIRVOYANCE" },
    -- [Ψ]Levitation: BN's can_fly() reads MUTATION_FLIGHT off traits only, so
    -- the effect's DDA LEVITATION/CLIMB_FLYING flags do nothing — grant a
    -- hidden MUTATION_FLIGHT carrier for real (limited) flight, like Bird Wings.
    effect_telekinetic_levitation = { "MOM_LEVITATION_FLIGHT" },
    -- Levitation artifact: same DDA LEVITATION/CLIMB_FLYING flags, same fix
    -- (it flew in DDA and did nothing here before 2026-11-06).
    effect_mom_artifact_levitation = { "MOM_LEVITATION_FLIGHT" },
  }
  for eff_id, traits in pairs(require("lua/gen_trait_bridge")) do
    local merged = TRAIT_BRIDGE[eff_id] or {}
    for _, t in ipairs(traits) do merged[#merged + 1] = t end
    TRAIT_BRIDGE[eff_id] = merged
  end
  -- Ownership: a bridged trait is only granted if the character lacks it, and
  -- only removed if WE granted it and no other bridged effect still needs it.
  -- Before 2026-11-06 the removal was unconditional, so a mutant with real
  -- GILLS lost them when Oxygen Absorption ended, and ending one of two
  -- GILLS-bridging powers stripped the other's.
  local bridge_eid = {}
  for eff_id in pairs(TRAIT_BRIDGE) do bridge_eid[eff_id] = EffectTypeId.new(eff_id) end
  local function bridge_still_needed(who, trait, except)
    for other, ts in pairs(TRAIT_BRIDGE) do
      if other ~= except and who:has_effect(bridge_eid[other]) then
        for _, t in ipairs(ts) do if t == trait then return true end end
      end
    end
    return false
  end
  for eff_id, traits in pairs(TRAIT_BRIDGE) do
    mod.effect_added_handlers[eff_id] = function(who)
      if who:is_monster() then return end  -- monsters can't hold traits
      for _, t in ipairs(traits) do
        if not who:has_trait(MutationBranchId.new(t)) then
          U.set_mutation(who, t)
          V.usets(who, "_br_" .. t, "1")
        end
      end
    end
    mod.effect_removed_handlers[eff_id] = function(who)
      if who:is_monster() then return end
      for _, t in ipairs(traits) do
        if V.uhas(who, "_br_" .. t) and not bridge_still_needed(who, t, eff_id) then
          U.unset_mutation(who, t)
          V.usets(who, "_br_" .. t, "")
        end
      end
    end
  end

  -- Neural Spasms paralysis (effect_electrokin_paralysis).  DDA's CANNOT_MOVE /
  -- CANNOT_ATTACK flags have no BN counterpart, so the effect did nothing;
  -- per user call 2026-11-06 it now stuns (BN's native random-movement stun,
  -- works on monsters and NPCs) for the paralysis duration.  Only tops the stun
  -- up to that length, so repeat zaps don't stack it beyond one paralysis.
  local PARALYSIS_EID = EffectTypeId.new("effect_electrokin_paralysis")
  local STUNNED_EID = EffectTypeId.new("stunned")
  mod.effect_added_handlers["effect_electrokin_paralysis"] = function(who, eff)
    if not who then return end
    local ok, err = pcall(function()
      local want = (eff and eff:get_duration() or who:get_effect_dur(PARALYSIS_EID)):to_turns()
      local have = who:get_effect_dur(STUNNED_EID):to_turns()
      if want > have then
        who:add_effect(STUNNED_EID, TimeDuration.from_turns(math.floor(want - have)))
      end
    end)
    if not ok then gdebug.log_error("MoM-BN: paralysis stun: " .. tostring(err)) end
  end

  -- Sealed System RAD_RESIST.  BN reads RAD_RESIST off worn items only
  -- (suffer.cpp:1300/1788: rads /= 4), never effects or traits, so filter in
  -- Lua: while sealed, keep only a quarter of any radiation gain (remainder
  -- carried so slow +1 trickles still quarter correctly).  Decreases (Purge
  -- Radiation, Prussian blue) pass through untouched.  Avatar only.
  local SEALED_EID = EffectTypeId.new("effect_biokin_sealed")
  mod.recurring = mod.recurring or {}
  mod.recurring["_mom_sealed_rad"] = {
    min_turns = 5, max_turns = 5,
    fn = function(you)
      if not you:has_effect(SEALED_EID) then
        if V.uhas(you, "_sealed_rad") then V.usets(you, "_sealed_rad", "") end
        return
      end
      local rad = you:get_rad()
      if not V.uhas(you, "_sealed_rad") then
        V.uset(you, "_sealed_rad", rad)
        V.uset(you, "_sealed_rad_acc", 0)
        return
      end
      local base = math.floor(V.uget(you, "_sealed_rad"))
      if rad > base then
        local acc = V.uget(you, "_sealed_rad_acc") + (rad - base)
        local keep = math.floor(acc / 4)
        V.uset(you, "_sealed_rad_acc", acc - keep * 4)
        rad = base + keep
        you:set_rad(math.floor(rad))
      end
      V.uset(you, "_sealed_rad", rad)
    end,
  }

  -- ==========================================================================
  -- Generalized carrier-trait bridge (Phase 4, SCALED-CARRIER-TRAITS-SPEC.md).
  -- gen_carrier_map: effect id -> { spell, max_level, prefix }.  port_carriers
  -- generated one hidden trait per spell level (MOM_CAR_<effect>_L<n>) holding
  -- that level's fitted enchantments / native members; port_effects stamps
  -- EFFECT_LUA_ON_ADDED/REMOVED on the source effect.  When the effect lands we
  -- grant the tier matching the caster's current spell level, stash it for an
  -- exact later removal, and a periodic sweep swaps the tier if a maintained
  -- power levels up while active.
  -- ==========================================================================
  local carriers = require("lua/gen_carrier_map")
  mod.carriers = carriers

  -- Pre-resolve each carrier's EffectTypeId once at load instead of on every
  -- retier-sweep tick (105 entries x fresh EffectTypeId.new() every 30 turns,
  -- for EVERY character regardless of school -- perf fix 2026-08-08).
  local carrier_eid = {}
  for eff in pairs(carriers) do carrier_eid[eff] = EffectTypeId.new(eff) end

  local function carrier_level(who, ent)
    if not ent.spell then return 0 end  -- constant effect: single L0 tier
    local lvl = 0
    -- spell_level needs a Character with magic; monster markers (rare) skip.
    pcall(function() lvl = math.max(m.spell_level(who, ent.spell), 0) end)
    return U.clamp(U.round(lvl), 0, ent.max_level)
  end

  -- BN monsters can't hold mutations (U.set_mutation on one errors).  Monster-side
  -- carriers (gen_carrier_map `mon` entries, port_carriers.MONSTER_EFFECT_FILES)
  -- get their speed from the effect's native speed_mod and their armor/heat from
  -- the per-tick handler below; nothing to grant here.
  local function is_monster(who)
    local ok, yes = pcall(function() return who:is_monster() end)
    return ok and yes
  end

  local function grant_carrier(who, eff, ent)
    if is_monster(who) then return end
    local lvl = carrier_level(who, ent)
    U.set_mutation(who, ent.prefix .. lvl)
    V.uset(who, "_car_" .. eff, lvl)
  end

  local function remove_carrier(who, eff, ent)
    if is_monster(who) then return end
    local lvl = V.uget(who, "_car_" .. eff)
    if lvl == nil then lvl = carrier_level(who, ent) end
    U.unset_mutation(who, ent.prefix .. U.round(lvl))
    V.uset(who, "_car_" .. eff, nil)
  end

  -- Track which carriers are live on the avatar right now, so the re-tier
  -- sweep below doesn't have to brute-force all 105 entries every cadence
  -- (perf fix 2026-08-09).  mod.recurring only ever drives `you` = the
  -- avatar (mom_hooks.on_every_x), so a single flat set keyed by effect id
  -- is enough -- no per-character indexing needed.
  local avatar_carriers = {}
  -- Chain onto any TRAIT_BRIDGE handler for the same effect (Sealed System
  -- has both a carrier tier and a real GILLS grant) instead of replacing it.
  for eff, ent in pairs(carriers) do
    local prev_add = mod.effect_added_handlers[eff]
    local prev_rem = mod.effect_removed_handlers[eff]
    mod.effect_added_handlers[eff] = function(who, e)
      if prev_add then prev_add(who, e) end
      grant_carrier(who, eff, ent)
      if ent.spell and U.is_avatar(who) then avatar_carriers[eff] = true end
    end
    mod.effect_removed_handlers[eff] = function(who, e)
      if prev_rem then prev_rem(who, e) end
      remove_carrier(who, eff, ent)
      if U.is_avatar(who) then avatar_carriers[eff] = nil end
    end
  end

  -- Monster-side carriers, re-applied every turn (EFFECT_LUA_ON_TICK ->
  -- on_mon_effect).  Creature::process_turn runs reset_bonuses() BEFORE
  -- process_effects(), so the armor bonuses start each turn at 0 and this sets
  -- the TOTAL across every monster carrier the monster holds -- idempotent when two
  -- effects tick in the same turn.  Covers bash/cut/bullet (the only monster armor
  -- bonus fields; stab has none).  heat_immune approximates fire immunity: BN has no
  -- Lua path to MF_FIREPROOF (monster_flags is unbound), so strip `onfire` and refund
  -- HP lost since the last tick while standing in fire (capped per turn).
  mod.effect_tick_handlers = mod.effect_tick_handlers or {}
  local mon_carriers = {}
  for eff, ent in pairs(carriers) do
    if ent.mon and next(ent.mon) then mon_carriers[eff] = ent.mon end
  end
  local ONFIRE = EffectTypeId.new("onfire")
  local FIRE_REFUND_CAP = 60
  local function apply_monster_carriers(mon)
    local bash, cut, bullet, heat = 0, 0, 0, false
    for eff, st in pairs(mon_carriers) do
      if mon:has_effect(carrier_eid[eff]) then
        bash = bash + (st.bash or 0)
        cut = cut + (st.cut or 0)
        bullet = bullet + (st.bullet or 0)
        heat = heat or st.heat_immune == true
      end
    end
    mon:set_armor_bash_bonus(bash)
    mon:set_armor_cut_bonus(cut)
    mon:set_armor_bullet_bonus(bullet)
    if heat then
      if mon:has_effect(ONFIRE) then mon:remove_effect(ONFIRE) end
      local hp = mon:get_hp()
      local prev = tonumber(mon:get_value("mom_fireimm_hp") or "")
      if prev and hp < prev and U.has_field(mon:get_pos_ms(), "fd_fire") then
        local m2 = mon:as_monster()
        if m2 then
          hp = math.min(prev, hp + FIRE_REFUND_CAP)
          m2:set_hp(hp)
        end
      end
      mon:set_value("mom_fireimm_hp", tostring(hp))
    end
  end
  local mon_tick_warned = false
  for eff in pairs(mon_carriers) do
    mod.effect_tick_handlers[eff] = function(mon)
      local ok, err = pcall(apply_monster_carriers, mon)
      if not ok and not mon_tick_warned then
        mon_tick_warned = true
        gdebug.log_warn("MoM-BN: monster carrier tick failed: " .. tostring(err))
      end
    end
  end

  -- Re-tier sweep: a maintained power can gain levels while active.  Runs on
  -- mod.recurring (drained by mom_hooks.on_every_x); ~30 s cadence.  mom_hooks
  -- does `mod.recurring = mod.recurring or {}` after us, so this entry survives.
  mod.recurring = mod.recurring or {}
  mod.recurring["_mom_carrier_retier"] = {
    min_turns = 30, max_turns = 30,
    fn = function(you)
      for eff in pairs(avatar_carriers) do
        local ent = carriers[eff]
        -- has_effect stays as a defensive check against tracking/effect
        -- desync (e.g. an effect cleared through a path that skips our
        -- removed-handler); cheap now that this only walks active entries
        -- instead of all 105.
        if you:has_effect(carrier_eid[eff]) then
          local cur = carrier_level(you, ent)
          local old = V.uget(you, "_car_" .. eff)
          if old == nil or U.round(old) ~= cur then
            if old ~= nil then U.unset_mutation(you, ent.prefix .. U.round(old)) end
            U.set_mutation(you, ent.prefix .. cur)
            V.uset(you, "_car_" .. eff, cur)
          end
        else
          avatar_carriers[eff] = nil
        end
      end
    end,
  }

  -- Pain Suppression (electrokinetic_reduce_pain): upstream's main effect is a
  -- PAIN multiply (-15%..-50% by level) on pain GAINED.  BN had no PAIN
  -- enchantment value, so this file used to hold painkiller at pain*factor
  -- every turn to fake it.  BN nightly 2026-09 (#10089) added PAIN_GAIN -- the
  -- same hook as DDA's (Character::mod_pain, increases only) -- and
  -- port_carriers now emits it on the power's carrier traits, so the per-turn
  -- mask is gone.  (Behaviour note: the native value blunts NEW pain as it
  -- arrives, as upstream does, rather than masking pain already taken.)

  -- ==========================================================================
  -- Hand ports for monster-target EOC spells whose numbers can't be fitted
  -- into spell JSON (they read runtime caster vars).  Signature reminder:
  -- you = spell TARGET, npc = CASTER (the marker bridge passes the avatar).
  -- ==========================================================================

  -- [Ψ]Oubliette: banish, don't damage.  Upstream compares a damage roll to
  -- the target's total HP; a win is u_die { remove_corpse } — in BN,
  -- death_drops = false makes monster::die() bail before drops, corpse and
  -- kill credit (monster.cpp:3263), which is exactly a clean banish.
  -- Upstream's TELESTOP/TELEPORT_IMMUNE/DIMENSIONAL_ANCHOR gates stay
  -- unported (Phase 4, needs monster-flag bindings).
  M.EOC_TELEPORTER_OUBLIETTE_HANDLING = function(you, npc, ctx)
    npc = npc or gapi.get_avatar()
    local sf = (m.int(npc) + 10) / 20
    local scale = V.uget(npc, "nether_attunement_power_scaling")
    local lvl = math.max(m.spell_level(npc, "teleport_banish"), 0)
    local dmg = U.rng((15 + lvl * 15) * sf * scale, (350 + lvl * 35) * sf * scale)
    local mon = you.as_monster and you:as_monster() or nil
    if not mon then
      -- character targets use limb-average HP upstream; rare, Phase 4
      U.msg(npc, "Your target wavers for a moment, but nothing happens.", MsgType.neutral)
      return true
    end
    if dmg > you:get_hp() then
      U.msg(npc, "With a tremendous mental exertion, you hurl your target…elsewhere.", MsgType.good)
      mon.death_drops = false
      mon:set_hp(0)
    end
    -- upstream is silent when the target resists — too strong to hurl
    return true
  end

  -- [Ψ]Force Shove / Megakinesis: an aimed telekinetic THROW (2026-12-18-F,
  -- user design).  Before: U.shove stepped the target straight away from the
  -- caster with knock_back_to, which only hurts on a collision (size-class
  -- damage, 3 for a zombie), so neither power did real damage.  Now:
  --   * distance is upstream's weight-ratio math (EOC_TELEKINETIC_THROW_WEIGHT_
  --     HANDLER, verbatim): spell level x strength constant (Force Shove 25,
  --     Megakinesis 150) x (Int+10)/20 x nether scaling, divided by the
  --     target's weight in kg; tiles = (ratio - 1) x 2.  Force Shove keeps
  --     upstream's 30-tile cap; Megakinesis has NO cap (user call: it's a
  --     late capstone, splatting hulks is fine).
  --   * the throw is BN's own creature throw (U.fling), so damage comes from
  --     speed (10/tile) and what the target hits: walls/cars by sturdiness,
  --     doors/windows smashed through, a monster on the path hurts both.
  --   * the avatar AIMS with BN's 8-direction prompt (user choice after
  --     playtest): the target flies that way as far as the power allows.
  --     '<' and '>' throw straight up or down (throw_vertical below).
  --     '.' is a PULL: the old no-damage U.shove that stops adjacent.  This
  --     replaces upstream's Shove/Pull menu.
  --   * NPC/monster casters throw straight away from themselves.
  --   * too heavy (< 1 tile): only the knockdown roll, as upstream.
  local THROW_W = { telekinetic_push = 25, telekinetic_move_large_weight = 150 }

  -- BN's grabbed-throw knockdown (avatar_action.cpp apply_thrown_creature_
  -- downed_effect): 3 turns, not on the dead or on fliers, no message.
  local function thrown_down(you)
    local ok, dead = pcall(function() return you:is_dead() end)
    if ok and dead then return end
    if U.has_creature_flag(you, "FLIES") then return end
    U.add_effect(you, "downed", TimeDuration.from_turns(3), nil, nil)
  end

  -- Straight up or down (2026-12-30-D, user idea).  One floor up per 4 tiles
  -- of throw.  The target is set in midair and BN's own throw code drops it: a
  -- throw too slow to move a tile still ends by letting whatever hangs over
  -- open air fall, with the usual fall damage.  Speed it can't spend (a
  -- ceiling, too little for one floor, or thrown at the ground) is a slam worth
  -- what the same speed does when a sideways throw lands: rng(v, 2v)/9, x6 and
  -- scaled by size for monsters like monster::impact, less bash armor.
  local TILES_PER_FLOOR = 4
  local SIZE_MOD = { 0.2, 0.6, 1.0, 1.4, 2.0 }      -- monster::fall_damage_mod, tiny (0) to huge (4)
  local function slam(you, npc, tiles)
    local v = math.max(U.round(tiles * 10), 0)
    if v < 1 then return end
    pcall(function()
      local dmg = gapi.rng(v, v * 2) / 9
      if you:is_monster() then
        if U.has_creature_flag(you, "FLIES") then return end
        dmg = dmg * 6 * (SIZE_MOD[math.max(0, math.min(4, U.round(U.size(you)))) + 1] or 1)
      end
      you:deal_damage(npc, BodyPartTypeId.new("torso"):int_id(),
        DamageInstance.new(DamageType.DT_BASH, dmg, 0, 1, 1))
    end)
  end

  local function throw_vertical(you, npc, tiles, up)
    local map, p = gapi.get_map(), you:get_pos_ms()
    local seen = U.is_avatar(npc) and npc:sees(p)
    local name = you:disp_name(false, true)
    local floors = up and tiles // TILES_PER_FLOOR or 0
    local h, blocked = 0, false
    if map:has_vehicle_part_with_feature_at(p, "ROOF", true) then blocked = floors > 0 end
    while not blocked and h < floors and p.z + h < 10 do
      local q = TripointBubMs.new(p.x, p.y, p.z + h + 1)
      if not map:has_ter_flag_at("NO_FLOOR", q) or gapi.get_creature_at(q) then
        blocked = true
      else
        h = h + 1
      end
    end
    local over_air = map:has_ter_flag_at("NO_FLOOR", p)
    if blocked then
      if seen then U.msg(npc, string.format(locale.gettext("%s slams into the ceiling!"), name), MsgType.good) end
      slam(you, npc, tiles - h * TILES_PER_FLOOR)
    elseif h > 0 then
      if seen then U.msg(npc, string.format(locale.gettext("%s shoots up into the air."), name), MsgType.good) end
    elseif not over_air then
      if seen then U.msg(npc, string.format(locale.gettext("%s slams into the ground!"), name), MsgType.good) end
      slam(you, npc, tiles)
    end
    if you:is_dead() or (h == 0 and not over_air) then return end
    if h > 0 then you:set_pos_ms(TripointBubMs.new(p.x, p.y, p.z + h)) end
    -- under 10 = no tiles sideways, straight to the fall
    gapi.fling_creature(you, Angle.from_degrees(0), 5.0, false)
  end

  -- `power` (optional) replaces spell level x strength x Int: the kinetic
  -- displacement device (mom_crystal_guns.lua) throws with a fixed one.
  local function tk_throw(you, npc, ctx, spell, knack, power)
    ctx = ctx or {}
    npc = npc or gapi.get_avatar()
    local W = THROW_W[spell]
    if not power then
      local level = math.max(m.spell_level(npc, spell), 0)
      if knack then level = level + math.max(m.spell_level(npc, knack), 0) end
      power = level * W * (m.int(npc) + 10) / 20 * V.uget(npc, "nether_attunement_power_scaling")
    end
    local kg = U.weight(you) / 1000000
    if not (kg > 0) then return true end  -- weight lookup failed: do nothing
    local ratio = (power + (W / 2)) / kg
    V.uset(you, "weight_ratio", ratio)
    local tiles = math.max((ratio - 1) * 2, 0)
    if spell ~= "telekinetic_move_large_weight" then tiles = math.min(tiles, 30) end
    tiles = U.round(tiles)
    local down = mod.eoc and mod.eoc["EOC_TELEKINETIC_PUSH_DOWN_CHECKER"]
    if tiles < 1 then
      if down then down(you, npc, ctx) end
      return true
    end
    local cpos = npc:get_pos_ms()
    if U.is_avatar(npc) then
      -- BN's direction prompt (action.cpp choose_direction): a popup on top
      -- of the map, 8 directions, '.' = pause -> (0,0).  Lua can't reach the
      -- spell/throw targeting UI (no binding), and look_around hid the prompt
      -- under its panel (playtest 2026-12-18), so the throw takes one of 8
      -- directions at full distance instead of a free tile.
      local floors = tiles // TILES_PER_FLOOR
      local dir = gapi.choose_direction(
        "Throw it which way?  " .. tiles .. (tiles == 1 and " tile" or " tiles") .. " in any direction.\n"
        .. (floors > 1 and "'<' up " .. floors .. " floors" or floors == 1 and "'<' up 1 floor" or "'<' up")
        .. ",  '>' down,  '.' pull it to you", true)
      if not dir then return false end
      if dir.z ~= 0 then
        throw_vertical(you, npc, tiles, dir.z > 0)
        thrown_down(you)
        return true
      end
      if dir.x == 0 and dir.y == 0 then
        U.shove(you, npc, -tiles)
        if down then down(you, npc, ctx) end
        return true
      end
      local tpos = you:get_pos_ms()
      local aim = TripointBubMs.new(tpos.x + dir.x, tpos.y + dir.y, tpos.z)
      U.msg(npc, "You hurl your target.", MsgType.good)
      U.fling(you, aim, tiles)
      thrown_down(you)
    else
      -- away from the caster: aim one step past the target on that line
      local tpos = you:get_pos_ms()
      local away = TripointBubMs.new(2 * tpos.x - cpos.x, 2 * tpos.y - cpos.y, tpos.z)
      U.fling(you, away, tiles)
      thrown_down(you)
    end
    return true
  end

  mod.tk_throw = tk_throw

  M.EOC_TELEKINETIC_FORCE_SHOVE_SELECTOR = function(you, npc, ctx)
    return tk_throw(you, npc, ctx, "telekinetic_push", "telekinetic_push_knack")
  end
  M.EOC_TELEKINETIC_MOVE_LARGE_WEIGHT_SELECTOR = function(you, npc, ctx)
    return tk_throw(you, npc, ctx, "telekinetic_move_large_weight", nil)
  end
  -- Upstream's Shove/Pull menu steps and weight handler are unreachable now,
  -- but the generated versions fall back to telekinetic_force_shove_real
  -- (directed_push, the tracker-corrupting spell below), so route any stray
  -- call to the throw.  Strength constant 150 = Megakinesis, else Force Shove.
  local function tk_throw_from_var(you, npc, ctx)
    local mega = V.uget(you, "telekinesis_weight_ratio") == 150
    return tk_throw(you, npc, ctx,
      mega and "telekinetic_move_large_weight" or "telekinetic_push",
      (not mega) and "telekinetic_push_knack" or nil)
  end
  M.EOC_TELEKINETIC_THROW_WEIGHT_HANDLER = tk_throw_from_var
  M.EOC_TELEKINETIC_FORCE_SHOVE_SELECTOR_PUSH = tk_throw_from_var
  M.EOC_TELEKINETIC_FORCE_SHOVE_SELECTOR_PULL = tk_throw_from_var

  -- [Ψ]Wave of Force: upstream math and direction (straight away from the
  -- caster, 30-tile cap; strength constant retuned below), but the push is now BN's
  -- creature throw instead of knock_back_to steps, so targets take the same
  -- speed/obstacle/landing damage as a thrown creature (2026-12-18-F, user
  -- request).  Still hits allies in the radius, as upstream ("indiscriminately").
  M.EOC_TELEKIN_WAVE_TARGETS = function(you, npc, ctx)
    ctx = ctx or {}
    if you == nil then return false end
    npc = npc or gapi.get_avatar()
    local cpos = npc:get_pos_ms()
    local level = math.max(m.spell_level(npc, "telekinetic_wave"), 0)
                + math.max(m.spell_level(npc, "telekinetic_wave_knack"), 0)
    local sf = (m.int(npc) + 10) / 20
    local scale = V.uget(npc, "nether_attunement_power_scaling")
    -- Strength constant: upstream 55; user retune 2026-12-19 to 20 (just under
    -- Force Shove's 25) -- with real throw damage on every target in the
    -- radius, 55 flattened crowds.
    local W = 20
    local kg = U.weight(you) / 1000000
    if not (kg > 0) then return true end  -- weight lookup failed: do nothing
    local ratio = ((level * W * sf * scale) + (W / 2)) / kg
    V.uset(you, "weight_ratio", ratio)
    local tiles = U.round(U.clamp((ratio - 1) * 2, 0, 30))
    if U.x_in_y(ratio * 1000, 1000) then
      U.add_effect(you, "downed", TimeDuration.from_turns(2), nil, nil)
    end
    if tiles >= 1 then
      local tpos = you:get_pos_ms()
      local away = TripointBubMs.new(2 * tpos.x - cpos.x, 2 * tpos.y - cpos.y, tpos.z)
      U.fling(you, away, tiles)
    end
    U.add_effect(you, "stunned", TimeDuration.from_turns(2))
    return true
  end

  -- ==========================================================================
  -- directed_push corrupts the creature tracker (2026-08-01, player report).
  --
  -- BN's directed_push moves a monster with `mon->setpos( push_dest )`
  -- (magic_spell_effect.cpp:776) after checking ONLY map::impassable along the
  -- path -- it never asks critter_at() whether the destination is occupied.
  -- monster::setpos (monster.cpp:475) then calls update_zombie_pos and assigns
  -- pos_abs REGARDLESS of the false return, so the engine's own refusal is
  -- cosmetic: the monster relocates while Creature_tracker still indexes it at
  -- its old tile, and the next setpos erases the OTHER monster's entry
  -- (creature_tracker.cpp:171).  That monster stays alive but drops out of
  -- every critter_at lookup -- unattackable, walk-through-able, still able to
  -- attack -- and the state is saved.  Reported as:
  --   "wanted to move the deer to 305,1833,0, but new location already has the
  --    feral PKer"
  --
  -- strip_spell_math now reroutes the two creature-moving directed_push spells
  -- here (SPELL_REWRITE -> _rewrite_monster_pull / _rewrite_telelixir_push).
  -- U.shove steps with Creature::knock_back_to, which DOES check critter_at at
  -- every tile and bounces off an occupant, so a blocked push stops short.
  --
  -- Fix the engine and this whole block goes away; see
  -- docs/upstream-bn-directed-push.md.
  -- ==========================================================================

  -- mtypes carrying telekinetic_pull_monster.  BN's effect hooks pass only
  -- (mon, effect) -- no caster (monster.cpp:3792) -- and mom_hooks' marker
  -- dispatch fills `npc` with the avatar, which is wrong for a monster cast.
  -- So the puller is inferred.  Keep in sync with monsters/feral_psychics.json,
  -- monsters/bosses.json, monsters/monster_overrides.json; check_refs would
  -- catch a renamed id, not a newly added caster, so an unlisted puller simply
  -- fizzles rather than misbehaving.
  local TK_PULLERS = {
    mon_feral_human_telekin = true,
    mon_feral_human_telekin2 = true,
    mon_feral_human_telekin3 = true,
    mon_transcendant_alpha_psion = true,
    mon_zombie_nemesis = true,
  }

  -- The nearest TK_PULLERS monster that can see `target` and is within the
  -- spell's own max_range (20).  nil when nothing plausible is in reach.
  local function find_tk_puller(target)
    local tp = target:get_pos_ms()
    local best, best_d = nil, nil
    for _, mon in ipairs(gapi.get_all_monsters()) do
      local mp = mon:get_pos_ms()
      -- Position equality doubles as "not the target itself": two creatures
      -- never legitimately share a tile, and if they do we are already in the
      -- corrupted state this function exists to avoid creating.
      if not (mp.x == tp.x and mp.y == tp.y and mp.z == tp.z) then
        -- `:str()`, NOT tostring().  luna registers to_string on every
        -- string_id as "%s[%s]" % (usertype name, id)
        -- (catalua_bindings_ids_common.h:55), so tostring() yields
        -- "MtypeId[mon_feral_human_telekin]" and never matches a bare id key --
        -- find_tk_puller returned nil on every call, and since a nil puller
        -- fizzles silently the pull did nothing with no error to show for it.
        -- `str` is bound to string_id::c_str on the same usertype (:53).
        local ok, id = pcall(function() return mon:get_type():str() end)
        if ok and TK_PULLERS[id] and mon:get_hp() > 0 then
          local d = U.dist(mp, tp)
          if d <= 20 and (not best_d or d < best_d) and mon:sees(tp) then
            best, best_d = mon, d
          end
        end
      end
    end
    return best
  end

  -- telekinetic_pull_monster.  Upstream is DDA `pull_target`, which the
  -- pull_target branch of transpile_spell encoded as directed_push with damage
  -- -(max_range); directed_push clamps a negative distance to exactly
  -- rl_dist(caster, target), so every cast inside 20 tiles dropped the target
  -- on the caster's own tile.  U.shove's `toward` loop breaks at range 1, so
  -- the pull now correctly ends ADJACENT to the puller.
  M.EOC_MOM_MONSTER_TK_PULL = function(you, npc, ctx)
    local caster = find_tk_puller(you)
    -- No identifiable puller: fizzle.  A silent no-op is strictly better than
    -- guessing a direction, and far better than the tracker corruption.
    if not caster then return true end
    U.shove(you, caster, -20)
    return true
  end

  -- telelixir_push: the telekinesis elixir surge (EOC_TELELIXIR_CAST fires it
  -- every 2-5 turns while TELELIXIRDOWN_active).  Player-cast, so mom_hooks'
  -- avatar `npc` is the correct caster here.  3-8 tiles is upstream's
  -- min_damage/max_damage, which the marker bridge strips off the spell.
  M.EOC_MOM_TELELIXIR_PUSH = function(you, npc, ctx)
    npc = npc or gapi.get_avatar()
    U.shove(you, npc, U.rng(3, 8))
    return true
  end

  -- Font of vitality (mon_feral_human_vita3) death revival.  Upstream, in
  -- CDDA/data/mods/MindOverMatter/monsters/death_effects.json:
  --   npc_location_variable -> spawn_place
  --   npc_spawn_monster mon_feral_human_vita3_revived, real_count 1, radius 0..0
  --   run_eocs EOC_VITAKIN3_DEATH_EFFECT_2 with alpha_loc = spawn_place
  --     -> u_hp('ALL') = 25, u_add_effect effect_feral_regeneration 15-30 s
  --
  -- The transpiler has no `npc_spawn_monster` verb (only `u_spawn_monster`, as
  -- U.spawn_monster), so gen_eoc's version called U.unported() and the font
  -- announced its revival without ever rising.  _2 was wrong twice over: it
  -- cannot write hp at all, and `alpha_loc` means its `u` is the NEWLY SPAWNED
  -- monster -- the generated version would have put the regen on the corpse.
  --
  -- U.spawn_monster is unusable here: it floors radius at 1 (`math.max(1, ...)`)
  -- and discards the monster it placed, and we need both the exact tile and a
  -- handle to set hp on.  gapi.place_monster_at is place_critter_around(.., 0),
  -- which gates the tile on can_place_monster and returns nil rather than
  -- stacking -- the safe primitive, unlike setpos (see EOC_MOM_MONSTER_TK_PULL).
  --
  -- The radius-1 fallback is not belt-and-braces: `on_mon_death` fires at the end
  -- of monster::die (monster.cpp:3565) but the corpse is not unregistered until
  -- the game loop's later cleanup_dead, so its own tile is usually still occupied
  -- and the exact-tile attempt is expected to fail more often than not.
  local function vita3_spawn(where)
    local id = MonsterTypeId.new('mon_feral_human_vita3_revived')
    local mon = gapi.place_monster_at(id, where)
    if mon == nil then mon = gapi.place_monster_around(id, where, 1) end
    return mon
  end

  M.EOC_VITAKIN3_DEATH_EFFECT = function(you, npc, ctx)
    ctx = ctx or {}
    -- on_mon_death dispatches as fn(mon, mon, {}), so either arg is the corpse.
    local who = npc or you
    if not who then return true end
    local ok, where = pcall(function() return who:get_pos_ms() end)
    if not ok or not where then return true end
    ctx['spawn_place'] = where
    local sok, mon = pcall(vita3_spawn, where)
    -- Nowhere free to rise: stay dead.  Better a missed revival than a debugmsg.
    if not sok or not mon then return true end
    M.EOC_VITAKIN3_DEATH_EFFECT_2(mon, npc, ctx)
    return true
  end

  M.EOC_VITAKIN3_DEATH_EFFECT_2 = function(you, npc, ctx)
    ctx = ctx or {}
    if not you then return true end
    -- monster:set_hp is bound (catalua_bindings_creature.cpp:569); Character has
    -- no such setter, but `you` here is always the spawned monster.
    pcall(function() you:set_hp(25) end)
    U.add_effect(you, 'effect_feral_regeneration',
                 U.rng_dur(TimeDuration.from_seconds(15),
                           TimeDuration.from_seconds(30)), nil, nil)
    return true
  end

  -- [Ψ]Degenerating Touch: damage-over-time driven entirely by caster math
  -- (the fitted vita_degenerating_touch_self_* spells read runtime vars and
  -- fit to 0).  Total damage spread over the duration, 1 tick per second
  -- via util.queue; the visible effect is applied for the same duration.
  M.EOC_VITAKIN_DEGENERATING_TOUCH = function(you, npc, ctx)
    npc = npc or gapi.get_avatar()
    local sf = (m.int(npc) + 10) / 20
    local scale = V.uget(npc, "nether_attunement_power_scaling")
    local lvl = math.max(m.spell_level(npc, "vita_degenerating_touch"), 0)
    local total = U.rng((lvl * 17 + 25) * sf * scale, (lvl * 32 + 55) * sf * scale)
    local dur = U.round(U.rng(math.max(30 - lvl * sf * scale, 15),
                              math.max(75 - lvl * 2 * sf * scale, 15)))
    U.msg(npc, "Your target's flesh begins decaying before your eyes!", MsgType.good)
    U.add_effect(you, "effect_vita_degenerating_touch",
                 TimeDuration.from_turns(dur), nil, nil)
    local per_tick = total / dur
    local torso = BodyPartTypeId.new("torso"):int_id()
    local carry = 0
    for t = 1, dur do
      util.queue_eoc(function(target)
        -- pcall: ticks run raw in the on_every_x drainer, and the target
        -- reference can go stale mid-DOT (death, despawn)
        pcall(function()
          carry = carry + per_tick
          local hit = math.floor(carry)
          carry = carry - hit
          if hit > 0 and target and target:get_hp() > 0 then
            target:apply_damage(nil, torso, hit, false)
          end
        end)
      end, you, t)
    end
    return true
  end

  -- ==========================================================================
  -- [Ψ]Anabolic Rejuvenation (vita_super_heal): "heal a hundredfold."  The heal
  -- tick (EOC_VITAKIN_SUPER_HEAL_EFFECTS) was DEAD in the transpile — BN's Lua
  -- can't express u_hp()/u_vitamin() reads+writes, so all 13 branches came out
  -- as U.unported stubs (0 real heals).  The rest of the chain is fine: INITIATE
  -- applies effect_vita_super_heal + schedules the RUN_HEALING loop, RUN_HEALING
  -- reschedules and pays the (working) kcal cost, and it calls this EOC through
  -- the shared mod.eoc table — so overriding it here (main.lua merges over
  -- gen_eoc) is all that's needed.  Reproduce upstream's per-limb regen: every
  -- damaged part gains max(1 * psionic_power_modifiers, 1) HP per tick (scales up
  -- with nether attunement; upstream also accelerates the tick with power level,
  -- which the surviving RUN_HEALING reschedule already does).  DROPPED (user,
  -- 2026-07-17): the blood/redcells vitamin replenishment and the bleed-intensity
  -- scrub — BN has no anemia and treats bleeding as flat HP loss, which this
  -- regen already offsets, so neither needs separate handling.
  -- ==========================================================================
  local SUPER_HEAL_PARTS
  M.EOC_VITAKIN_SUPER_HEAL_EFFECTS = function(you, npc, ctx)
    you = you or gapi.get_avatar()
    if not you then return true end
    if not SUPER_HEAL_PARTS then
      SUPER_HEAL_PARTS = {}
      for _, p in ipairs({ "arm_l", "arm_r", "leg_l", "leg_r", "torso", "head" }) do
        SUPER_HEAL_PARTS[#SUPER_HEAL_PARTS + 1] = BodyPartTypeId.new(p):int_id()
      end
    end
    local heal = math.max(U.round(ppm(you)), 1)   -- upstream max(1 * ppm, 1)
    for _, bp in ipairs(SUPER_HEAL_PARTS) do
      local cur, mx = you:get_part_hp_cur(bp), you:get_part_hp_max(bp)
      if cur < mx then
        you:set_part_hp_cur(bp, math.min(cur + heal, mx))
      end
    end
    return true
  end

  -- ==========================================================================
  -- Short Circuit (electrokinetic_kill_robot).  Upstream is PERCENTAGE_DAMAGE
  -- 150 (removes 150% of max HP -> always kills) restricted to
  -- targeted_monster_species [CYBORG, ROBOT, ROBOT_FLYING].  CBN honors neither
  -- percentage damage nor monster-species targeting, so the flat-150 port hit
  -- everything.  strip_spell_math now reroutes the spell through the marker
  -- bridge (SPELL_REWRITE); here we gate on species and deliver the real
  -- effect only to robots.  CBN tags cyborgs as species ROBOT, so ROBOT +
  -- ROBOT_FLYING covers the upstream CYBORG/ROBOT/ROBOT_FLYING set.
  -- you = target creature, npc = caster (avatar).
  -- ==========================================================================
  M.EOC_MOM_SHORT_CIRCUIT = function(you, npc, ctx)
    local caster = npc or gapi.get_avatar()
    local is_robot = false
    pcall(function()
      is_robot = you:in_species(SpeciesTypeId.new("ROBOT"))
                 or you:in_species(SpeciesTypeId.new("ROBOT_FLYING"))
    end)
    if not is_robot then
      U.msg(caster, string.format(locale.gettext("Your power surge crackles over %s to no effect; there's no circuitry to overload."), tostring(you:get_name())), MsgType.warning)
      return false
    end
    -- Flavor: the LOUD spark burst (fd_electricity field + "zzzzaaaaaapp!").
    U.cast_spell(caster, "electrokinetic_kill_robot_sparks",
                 math.max(m.spell_level(caster, "electrokinetic_kill_robot"), 0),
                 you:get_pos_ms())
    -- The disabling surge: upstream 150% of max HP, a guaranteed disable.
    U.msg(caster, string.format(locale.gettext("You channel a massive power surge into %s -- its systems overload and fail!"), tostring(you:get_name())), MsgType.good)
    U.deal_flat_damage(you, U.round(U.hp_max(you) * 1.5))
    return true
  end

  -- ==========================================================================
  -- Abjuration Stone (mom_abjuration_stone_effects).  Upstream banishes Nether
  -- creatures in a 15-25 tile radius: valid_targets [hostile, ally] narrowed by
  -- targeted_monster_species [NETHER, NETHER_EMANATION, NETHER_BURROWING], and
  -- its EOC is a bare `u_die` on whatever survives that filter.  BN's spell
  -- engine has no species filter (the same gap as Short Circuit above), so the
  -- ported spell runs through the marker bridge and the filter lives HERE.
  -- Without it the stone would instantly kill every hostile and every ally
  -- within 25 tiles -- not a port, a nuke.  NETHER_BURROWING is not in the port
  -- (nothing in BN core or this mod carries it), so NETHER + NETHER_EMANATION is
  -- the whole reachable set.
  -- Deliberately silent, like upstream: the creatures visibly dying is the
  -- feedback, and a nether breach would otherwise spam a line per corpse.  The
  -- one upstream detail BN can't honor is `remove_corpse` -- `die()` leaves
  -- whatever corpse the monster type would normally leave, which for most nether
  -- creatures is none anyway (they carry NO_CORPSE / "melts away").
  -- you = target creature, npc = caster (avatar).
  -- ==========================================================================
  M.EOC_MOM_ABJURATION_STONE_SPELL_EFFECTS = function(you, npc, ctx)
    local nether = false
    pcall(function()
      nether = you:in_species(SpeciesTypeId.new("NETHER"))
               or you:in_species(SpeciesTypeId.new("NETHER_EMANATION"))
    end)
    if not nether then return false end
    U.die(you)
    return true
  end

  -- ==========================================================================
  -- Beastmaster (telepathic_animal_mind_control [+_knack]) / Beast Tamer
  -- (telepathic_beast_taming), user backlog 2026-08-06.  Upstream is BN-
  -- native charm_monster gated by targeted_monster_species [MAMMAL, BIRD,
  -- AMPHIBIAN, REPTILE, FISH] / ignored_monster_species [ZOMBIE, ROBOT,
  -- ROBOT_FLYING, NETHER, NETHER_EMANATION, LEECH_PLANT, WORM, FUNGUS, SLIME,
  -- PSI_NULL].  BN's spell engine has no species filter at all (same gap as
  -- Short Circuit / Abjuration Stone above), so as ported BOTH spells already
  -- had zero species gate -- they'd already charm a zombie today.  Separately,
  -- BN's native charm_monster (magic_spell_effect.cpp:1071) never reads
  -- spell_flag::RECHARM/CHARM_PET at all -- unlike DDA's real version
  -- (CDDA/src/magic_spell_effect.cpp:1604), it hard-requires friendly==0, so
  -- Beast Tamer's whole premise ("must already be friendly, this extends it")
  -- could never fire, for animals either, before today.
  -- Rerouted through the marker bridge (strip_spell_math.SPELL_REWRITE) to
  -- fix both: gate on MF_PSIPROOF (this mod's existing, already-verified
  -- stand-in for the upstream exclusion set -- TEEP_IMMUNE->PSIPROOF, see
  -- port_monsters -- landing on ZOMBIE/ROBOT/NETHER/plant/slime, the same set
  -- upstream cared about, and correctly still resisting the handful of
  -- high-tier feral Telepaths that carry PSIPROOF as their own psi ward) and
  -- a hand port of DDA's real charm_monster logic, RECHARM/CHARM_PET
  -- included.  The upstream animal-only species WHITELIST is not rebuilt: BN
  -- has no mechanism to enforce one, and PSIPROOF already keeps out
  -- everything upstream excluded for a reason, so nothing that used to be
  -- blocked on purpose becomes targetable just because ferals now are.
  -- UPDATE 2026-11-16 (user decision): PSIPROOF no longer lands on ZOMBIE/
  -- NETHER/plant/slime; only robots and deliberate psi wards keep it (see
  -- port_monsters.PSI_WARD_IDS), so this gate now lets every living thing in.
  -- you = target creature, npc = caster (avatar).
  -- ==========================================================================
  local MOM_CHARM_PSIPROOF_FLAG = (MonsterFlag and MonsterFlag.PSIPROOF) or nil
  local function mom_charm_is_mindless(you)
    if MOM_CHARM_PSIPROOF_FLAG == nil then return false end
    local ok, res = pcall(function() return you:has_flag(MOM_CHARM_PSIPROOF_FLAG) end)
    return ok and res == true
  end
  -- Shared charm-attempt logic (DDA magic_spell_effect.cpp:1604, hand port).
  -- recharm: allow success when already friendly (spell_flag::RECHARM).
  -- charm_pet: on success, override to permanent friendly=-1 + effect_pet
  -- (spell_flag::CHARM_PET) -- this is what actually makes Beast Tamer
  -- permanent; the duration roll below is otherwise moot once it fires.
  local function mom_charm_attempt(you, caster, min_dmg, max_dmg,
                                    min_dur, max_dur, recharm, charm_pet)
    if mom_charm_is_mindless(you) then
      -- 2026-11-16: PSIPROOF now means robot OR psi ward (zombies etc. lost
      -- it), so say which one the caster just ran into.
      local robot = false
      pcall(function()
        robot = you:in_species(SpeciesTypeId.new("ROBOT"))
             or you:in_species(SpeciesTypeId.new("ROBOT_FLYING"))
      end)
      if robot then
        U.msg(caster, string.format(locale.gettext("You reach for %s's mind and find nothing there to seize."), tostring(you:get_name())), MsgType.warning)
      else
        U.msg(caster, string.format(locale.gettext("You reach for %s's mind and it slams shut against you."), tostring(you:get_name())), MsgType.warning)
      end
      return false
    end
    local friendly = you.friendly or 0
    if not (friendly == 0 or (friendly ~= 0 and recharm)) then
      U.msg(caster, string.format(locale.gettext("Something about %s resists your reach."), tostring(you:get_name())), MsgType.warning)
      return false
    end
    local threshold = U.rng(min_dmg, max_dmg)
    if you:get_hp() > threshold then
      U.msg(caster, string.format(locale.gettext("The %s resists your charm attempt."), tostring(you:get_name())), MsgType.bad)
      return false
    end
    local dur_turns = U.round(U.rng(min_dur, max_dur) / 100)
    you.friendly = you.friendly + dur_turns
    if charm_pet and you.friendly ~= -1 then
      you.friendly = -1
      U.add_effect(you, 'pet', TimeDuration.from_turns(1), nil, nil)
    end
    U.msg(caster, string.format(locale.gettext("You charm the %s!"), tostring(you:get_name())), MsgType.good)
    return true
  end

  M.EOC_MOM_BEASTMASTER_CHARM = function(you, npc, ctx)
    local caster = npc or gapi.get_avatar()
    local lvl = math.max(m.spell_level(caster, 'telepathic_animal_mind_control'), 0)
              + math.max(m.spell_level(caster, 'telepathic_animal_mind_control_knack'), 0)
    local p = ppm(caster)
    return mom_charm_attempt(you, caster,
      (lvl * 8 + 40) * p, (lvl * 15 + 200) * p,
      (lvl * 1125 + 18000) * p, (lvl * 2800 + 47000) * p,
      false, false)
  end

  M.EOC_MOM_BEAST_TAMER_CHARM = function(you, npc, ctx)
    local caster = npc or gapi.get_avatar()
    local lvl = math.max(m.spell_level(caster, 'telepathic_beast_taming'), 0)
    local p = ppm(caster)
    return mom_charm_attempt(you, caster,
      (lvl * 15 + 200) * p, (lvl * 35 + 500) * p,
      (lvl * 8640000 + 241920000) * p, (lvl * 25920000 + 483840000) * p,
      true, true)
  end

  -- ==========================================================================
  -- Psychometry (clair_examine_item).  Upstream reads artifact_resonance + the
  -- FIFTH_SUN_TECHNOLOGY flag off the chosen item; BN has neither (resonance is
  -- a DDA-only enchant value; the Fifth-Sun lore was cut from the BN mod
  -- 2026-11-19, and the unregistered-flag lookup was crashing).  Reworked to the BN-native relic
  -- readout: pick a carried item; if it's an artifact, show the same analysis
  -- CBN's artifact-analyzer console gives (U.artifact_report); else report
  -- nothing unusual.  (User request, 2026-07-09.)  Overrides the generated EOC.
  -- ==========================================================================
  M.EOC_CLAIR_EXAMINE_ITEM_INITIATE = function(you, npc, ctx)
    local items = you:all_items(false)
    if not items or #items == 0 then
      U.msg(you, "You have nothing on you to read.", MsgType.neutral)
      return true
    end
    local names = {}
    for i, it in ipairs(items) do names[i] = U.item_name(it) end
    local pick = U.select_menu("Read the impressions from which object?",
                               names, nil, you, ctx)
    if not pick then return false end
    local it = items[pick]
    local report = U.item_is_artifact(it) and U.artifact_report(it) or nil
    if report then
      U.popup(report)
    elseif mod.psychometry_read then
      -- Item history (lua/mom_psychometry.lua, 2026-11-04): who carried it before.
      local ok, text = pcall(mod.psychometry_read, you, it)
      if ok then
        U.popup(text)
      else
        gdebug.log_warn("MoM-BN: psychometry read failed: " .. tostring(text))
        U.msg(you, "You focus on " .. U.item_name(it) ..
              ", but the impressions slip away.", MsgType.neutral)
      end
    else
      U.msg(you, string.format(locale.gettext("You focus on %s, but sense nothing unusual about it."), tostring(U.item_name(it))), MsgType.neutral)
    end
    return true
  end

  -- ==========================================================================
  -- Galvanic Aura -- 3D line-of-sight strike.  *** UPGRADE vs upstream DDA. ***
  -- Overrides the transpiled gen_eoc version (main.lua merges this table over
  -- gen_eoc's, and every internal call -- INITIATE and the 5s self-reschedule
  -- -- routes through the shared mod.eoc table, so this wins the whole loop).
  --
  -- Upstream (and the literal transpile) picked ANY monster in a flat 3D
  -- radius with NO line-of-sight test, then cast a 2D `line`/attack spell at
  -- it.  Two consequences: it zapped through solid walls on your own floor,
  -- and any target on another z-level silently fizzled (BN spell projection
  -- is 2D -- the upstream JSON even flags the attack "not fully functional").
  --
  -- Now target selection is gated on Creature:sees() -- BN's gun/vision LOS:
  -- clear through open air (incl. up a tree or down a stair-hole to another
  -- z-level), blocked by walls, floors and ceilings.  A same-z target still
  -- takes the real attack spell (full armour/field/effect pipeline, byte-for-
  -- byte upstream).  A target reached across z through open air takes a direct
  -- flat electric hit rolled from the SAME damage formula the spell uses
  -- (BN exposes no resistance-aware damage binding to Lua, so cross-z damage
  -- is armour-agnostic -- identical to the mod's existing electric/pyro
  -- aura-thorn procs).  Net: Galvanic Aura strikes like a gun, not a spear.
  -- ==========================================================================
  local AURA_EFFECT = "effect_electrokinetic_lightning_aura"
  M["EOC_ELECTROKIN_LIGHTNING_AURA_EFFECTS"] = function(you, npc, ctx)
    ctx = ctx or {}
    if not you:has_effect(EffectTypeId.new(AURA_EFFECT)) then
      return false
    end
    local lvl = m.spell_level(you, "electrokinetic_lightning_aura")
    local radius = math.min(((lvl * 0.33) + 2) *
                            J.psionic_power_modifiers(you, npc, ctx), 10)
    local target = U.find_visible_monster(you, 0, radius)
    if target then
      -- One damage roll for both deliveries (2026-12-18 user decision): scales
      -- only with Galvanic Aura's own level and Int.  It used to be 8-22 flat
      -- on your floor (the bolt spell was cast at level 0) and, across floors,
      -- capped by ELECTROCUTIONER's level.  Int factor = (Int+10)/20.
      local L = math.max(lvl, 0)
      local sf = J.scaling_factor(you, npc, ctx, m.int(you))
      local lo = U.round((L + 5) * sf)
      local hi = U.round((L * 1.5 + 20) * sf)
      local dmg = gapi.rng(lo, math.max(hi, lo))
      if target:get_pos_ms().z == you:get_pos_ms().z then
        -- same floor: the real line spell (armour, resistance, field, arc).
        -- Its damage = its level (see the spell's "//"), so cast it at
        -- level dmg.  Spell.new's 2nd arg is XP, not level -- set_level is
        -- the only way to get a real level onto a fresh Spell.
        local ok, err = pcall(function()
          local sp = Spell.new(SpellTypeId.new(
            "electrokinetic_lightning_aura_attack_placeholder"), 0)
          sp:set_level(dmg)
          sp:cast(you, target:get_pos_ms())
        end)
        if not ok then
          gdebug.log_error("MoM-BN Galvanic Aura bolt: " .. tostring(err))
        end
      else
        -- clear-air cross-z: 2D spell would fizzle, so deliver it directly
        -- (armour-agnostic: Lua has no resistance-aware damage binding).
        -- pass `you` as the source so a cross-z kill CREDITS the caster + fires
        -- the kill message (a nil source is sourceless like field damage -> the
        -- long-standing "aura kills give no credit up a tree" bug).
        U.deal_flat_damage(target, dmg, you)
      end
    end
    U.cast_spell(you, "electrokinetic_lightning_aura_spark", nil, nil)
    util.queue_eoc(function(y)
      mod.eoc["EOC_ELECTROKIN_LIGHTNING_AURA_EFFECTS"](y, npc, ctx)
    end, you, 5)
    return true
  end

  -- ==========================================================================
  -- Fork addition (2026-07-17): serious hunger/thirst breaks ongoing channeling.
  -- Upstream never guards its per-tick calorie drain, so a player maintaining a
  -- power (e.g. Anabolic Rejuvenation) could quietly starve to death mid-heal —
  -- killed by their own healing power.  Both channeling loops self-reschedule and
  -- pass through one universal hook apiece, so we wrap those hooks:
  --   * maintained/concentration powers -> EOC_POWER_MAINTENANCE_CONCENTRATION_CHECK
  --   * contemplation / power study      -> EOC_PSI_STUDYING_POWER_NETHER_ATTUNEMENT
  -- Thresholds mirror BN's own alarm bands: thirst >= 480 (thirst_levels::
  -- dehydrated, the band just before damage-dealing "Parched" at 600) and stored
  -- kcal <= 14% of max (roughly the "Starving" description, ~1 day of food left).
  -- This is a forced physical cutout, NOT a psychic concentration failure, so we
  -- deliberately skip the nether-attunement backlash and failure-XP that a real
  -- concentration break carries — your body gave out, the Nether didn't bite.
  local NEED_THIRST_BREAK = 480      -- thirst_levels::dehydrated (character.h)
  local NEED_KCAL_PCT_BREAK = 0.14   -- ~"Starving": one day of calories left
  local function channeling_need_break(you)
    if not you or you.get_thirst == nil then return nil end  -- monster/ no body
    if you:get_thirst() >= NEED_THIRST_BREAK then return "thirst" end
    if you:get_kcal_percent() <= NEED_KCAL_PCT_BREAK then return "hunger" end
    return nil
  end

  -- Capture the generated originals BEFORE main.lua merges these overrides back
  -- over mod.eoc (gen_eoc's own M table), so we can delegate the normal case.
  local gen_conc_check = mod.eoc and mod.eoc["EOC_POWER_MAINTENANCE_CONCENTRATION_CHECK"]
  local gen_study_drain = mod.eoc and mod.eoc["EOC_PSI_STUDYING_POWER_NETHER_ATTUNEMENT"]

  M["EOC_POWER_MAINTENANCE_CONCENTRATION_CHECK"] = function(you, npc, ctx)
    ctx = ctx or {}
    if you and m.maintained_count(you) >= 1 then
      local why = channeling_need_break(you)
      if why then
        U.msg(you, (why == "thirst")
          and "You're too parched to keep channeling — your concentration collapses."
          or  "You're too starved to keep channeling — your concentration collapses.",
          MsgType.bad, ctx)
        mod.eoc["EOC_END_PSI_POWERS_MAINTAINED"](you, npc, ctx)
        mod.eoc["EOC_CONCENTRATION_FAILURE_REDUCE_FOCUS"](you, npc, ctx)
        U.cancel_activity(you)
        return true
      end
    end
    return gen_conc_check(you, npc, ctx)
  end

  M["EOC_PSI_STUDYING_POWER_NETHER_ATTUNEMENT"] = function(you, npc, ctx)
    ctx = ctx or {}
    if you and you:has_effect(EffectTypeId.new("effect_psi_studying_power")) then
      local why = channeling_need_break(you)
      if why then
        U.msg(you, (why == "thirst")
          and "Thirst shatters your contemplation; you can channel no further."
          or  "Hunger shatters your contemplation; you can channel no further.",
          MsgType.bad, ctx)
        you:remove_effect(EffectTypeId.new("effect_psi_studying_power"))
        you:remove_effect(EffectTypeId.new("effect_psi_learning_new_power"))
        U.cancel_activity(you)
        return true   -- do not reschedule: the drain loop halts
      end
    end
    return gen_study_drain(you, npc, ctx)
  end

  -- ==========================================================================
  -- Sensor Jamming (photokinetic_stun_robots) -> effect `sensor_stun` (2026-11-05).
  -- DDA's sensor_stun is a base-game effect BN lacks (debugmsg "Invalid effect,
  -- ID: sensor_stun"); the mod now defines it (effects/mom_engine_effects.json).
  -- DDA's engine reads it in gun_actor::call (mattack_actors.cpp: a jammed
  -- monster can't fire) -- robots and turrets lose their guns, keep moving and
  -- meleeing; on anything else it does nothing.  BN has no such gate, so: while a
  -- ROBOT / ROBOT_FLYING carries the effect, its special attacks are disabled
  -- (Monster:set_special_attack_enabled, serialized with the save).  On removal
  -- every special is re-enabled: nothing else in the mod disables them, and that
  -- stays correct across a save/load mid-jam, which a remembered list wouldn't.
  local SENSOR_STUN = "sensor_stun"
  local function jam_robot(mon, on)
    local ok, robot = pcall(function()
      return mon:in_species(SpeciesTypeId.new("ROBOT"))
          or mon:in_species(SpeciesTypeId.new("ROBOT_FLYING"))
    end)
    if not (ok and robot) then return false end
    local ids = mon:get_special_attack_ids()
    for _, id in ipairs(ids) do mon:set_special_attack_enabled(id, not on) end
    return #ids > 0
  end
  mod.effect_added_handlers[SENSOR_STUN] = function(mon)
    if not mon or not mon.get_special_attack_ids then return true end
    local ok, jammed = pcall(jam_robot, mon, true)
    if ok and jammed then
      pcall(function()
        if gapi.get_avatar():sees(mon:get_pos_ms()) then
          gapi.add_msg(MsgType.good, "The " .. mon:get_name() .. "'s sensors flood with static.")
        end
      end)
    elseif not ok then
      gdebug.log_warn("MoM-BN: sensor jamming failed: " .. tostring(jammed))
    end
    return true
  end
  mod.effect_removed_handlers[SENSOR_STUN] = function(mon)
    if mon and mon.get_special_attack_ids then pcall(jam_robot, mon, false) end
    return true
  end

  -- ==========================================================================
  -- Psionic stun / blind / deafen bridge (2026-11-17).  DDA's ENGINE hard-codes
  -- `psi_stunned` next to `stunned` (monmove, avatar_action, npcmove...), and
  -- DDA monsters read the BLIND effect flag; BN does neither.  BN monsters only
  -- react to the built-in `stunned` (stumble, monmove.cpp:1145), `blind`
  -- (VISION_IMPAIRED, monster.cpp:4092) and `deaf` (can_hear).  So every
  -- telepathic stun in the mod printed "You're stunned!" and did nothing --
  -- Sensory Deprivation, the feral esper's scream, Mesmerize, the death scream.
  -- Fix: mirror each psi effect onto its BN twin for the same duration.
  --   psi_stunned -> stunned   (characters + monsters)
  --   psi_deaf    -> deaf      (characters + monsters)
  --   psi_blind   -> blind+deaf on MONSTERS (the avatar's blindness already
  --                  works through its BLIND carrier trait).  While it lasts the
  --                  monster is also steered to a random nearby tile every turn:
  --                  BN monsters with no target follow SCENT, and nothing in BN
  --                  can switch a monster's nose off, but a live wander goal
  --                  outranks scent (monmove.cpp:1244).  So a deprived zombie
  --                  stops homing in on you by smell.
  -- Psi wards resist, like DDA's immune_flags: PSIPROOF monsters, and
  -- characters with TEEPSHIELD (Telepathic Shield) shed the psi effect itself.
  -- Removing the psi effect early (Mesmerize breaking on a hit) also ends the
  -- twin; BN defers removal (Creature::remove_effect -> set_removed), so doing
  -- it from inside these hooks is safe.
  local PSI_TWINS = {
    psi_stunned = { "stunned" },
    psi_deaf    = { "deaf" },
    psi_blind   = { "blind", "deaf", monsters_only = true },
  }
  local DEPRIVED_WANDER = 3   -- > wandf after its per-turn decrement; fades in ~3 turns
  local function psi_warded(who)
    if who:is_monster() then return U.has_creature_flag(who, "PSIPROOF") end
    return U.has_creature_flag(who, "TEEPSHIELD")
  end
  for psi_id, twins in pairs(PSI_TWINS) do
    local psi_eid = EffectTypeId.new(psi_id)
    local twin_eids = {}
    for _, t in ipairs(twins) do twin_eids[#twin_eids + 1] = EffectTypeId.new(t) end
    local prev_add = mod.effect_added_handlers[psi_id]
    local prev_rem = mod.effect_removed_handlers[psi_id]
    mod.effect_added_handlers[psi_id] = function(who, eff)
      if prev_add then prev_add(who, eff) end
      if not who then return end
      local ok, err = pcall(function()
        if psi_warded(who) then
          who:remove_effect(psi_eid)
          if U.is_avatar(who) then
            gapi.add_msg(MsgType.good, "Your telepathic shield turns the assault aside.")
          end
          return
        end
        if twins.monsters_only and not who:is_monster() then return end
        local want = (eff and eff:get_duration() or who:get_effect_dur(psi_eid)):to_turns()
        for _, teid in ipairs(twin_eids) do
          local have = who:get_effect_dur(teid):to_turns()
          if want > have then
            who:add_effect(teid, TimeDuration.from_turns(math.floor(want - have)))
          end
        end
      end)
      if not ok then gdebug.log_error("MoM-BN: psi twin " .. psi_id .. ": " .. tostring(err)) end
    end
    mod.effect_removed_handlers[psi_id] = function(who, eff)
      if prev_rem then prev_rem(who, eff) end
      if not who or (twins.monsters_only and not who:is_monster()) then return end
      pcall(function()
        for _, teid in ipairs(twin_eids) do who:remove_effect(teid) end
      end)
    end
  end
  mod.effect_tick_handlers["psi_blind"] = function(mon)
    if not mon or not mon.wander_to then return end
    pcall(function()
      local p = mon:get_pos_ms()
      mon:wander_to(TripointBubMs.new(p.x + U.rng(-4, 4), p.y + U.rng(-4, 4), p.z),
                    DEPRIVED_WANDER)
    end)
  end

  -- ==========================================================================
  -- Network Effect ally gate (fixed 2026-11-08).  Upstream gates the cast on
  -- DDA's `npc_allies: 1`, which the transpiler couldn't express, so the
  -- generated handler hit U.badcond -> false and the power ALWAYS failed with
  -- "no nearby allies".  Hand version: count NPCs Friendly to the caster within
  -- the real spell's blast radius (telepathic_network_real aoe 60), same
  -- z-level.  Friendly is exactly BN's spell `ally` test (magic_spell_effect.cpp
  -- A_FRIENDLY), so the gate passes iff the blast will link someone.
  --
  -- Pets count too (user, 2026-11-18).  With telepathy reaching every living
  -- thing, a telepath's allies are mostly a Beastmaster pack, so the capstone
  -- must work with one.  Monsters can't hold the carrier traits (Per, dodges,
  -- gun range), so each linked pet gets mom_network_pack instead: speed and
  -- dodge/hit mods, which monster::process_one_effect does apply.  Same pet
  -- test as Pack Leader (mod.pack.is_pack_pet: friendly, not PSIPROOF, not
  -- telepathy-immune); it lasts as long as the caster's own link.
  -- ==========================================================================
  local NETWORK_RADIUS = 60
  local NETWORK_EID = EffectTypeId.new("effect_telepath_network_effect")
  local NETWORK_PACK_EID = EffectTypeId.new("mom_network_pack")

  local function in_network_range(origin, cr)
    local p = cr:get_pos_ms()
    return p.z == origin.z and U.dist(origin, p) <= NETWORK_RADIUS
  end

  local function is_network_pet(mon)
    local pk = mod.pack
    if pk and pk.is_pack_pet then return pk.is_pack_pet(mon) end
    return mon.friendly ~= 0 and not mon:is_dead() and not mon:is_hallucination()
  end

  local function network_has_ally(you)
    local origin = you:get_pos_ms()
    for _, cr in ipairs(gapi.get_all_creatures()) do
      local ok, yes = pcall(function()
        if not cr:is_npc() then return false end
        return in_network_range(origin, cr) and cr:attitude_to(you) == Attitude.Friendly
      end)
      if ok and yes then return true end
    end
    for _, mon in ipairs(gapi.get_all_monsters()) do
      local ok, yes = pcall(function()
        return is_network_pet(mon) and in_network_range(origin, mon)
      end)
      if ok and yes then return true end
    end
    return false
  end

  -- Link every pet in range.  Intensity = spell level + 1 (speed +10 at
  -- level 0, +25 at 15; see effects/mom_engine_effects.json).  Returns count.
  local function link_pets(you)
    local origin = you:get_pos_ms()
    local dur = you:get_effect_dur(NETWORK_EID)
    if dur:to_turns() < 1 then dur = TimeDuration.from_seconds(200) end
    local lvl = 0
    pcall(function() lvl = math.max(m.spell_level(you, "telepathic_network"), 0) end)
    local inten = U.clamp(math.floor(lvl), 0, 15) + 1
    local n = 0
    for _, mon in ipairs(gapi.get_all_monsters()) do
      local ok, yes = pcall(function()
        return is_network_pet(mon) and in_network_range(origin, mon)
      end)
      if ok and yes then
        pcall(function()
          if mon:has_effect(NETWORK_PACK_EID) then mon:remove_effect(NETWORK_PACK_EID) end
          mon:add_effect(NETWORK_PACK_EID, dur, nil, inten)
          n = n + 1
        end)
      end
    end
    return n
  end
  M._network_link_pets = link_pets

  -- Spent crystals (2026-12-18).  Upstream EOC_<SCHOOL>_CRYSTAL_DRAINING runs
  -- a turn after a success/failure: "if you still carry the crystal, consume
  -- it and spawn a black one".  Here mom_hooks' consume_one (queued later,
  -- but util.queue drains newest first) had always removed it already, so no
  -- black crystal ever appeared.  Pay on mom_hooks' record of the crystal just
  -- used instead (consume_one does the removing).  Keyed per crystal so the
  -- coruscating crystal, which chains into a school's SUCCESS/FAILURE, still
  -- pays once; the already-have-the-school path never drains (upstream: no husk).
  local DRAIN_CRYSTAL = {
    BIOKIN = "matrix_crystal_biokinesis", CLAIR = "matrix_crystal_clairsentience",
    ELECTRO = "matrix_crystal_electrokinesis", PHOTOKIN = "matrix_crystal_photokinesis",
    PYROKIN = "matrix_crystal_pyrokinesis", TELEKIN = "matrix_crystal_telekinesis",
    TELEPATH = "matrix_crystal_telepathy", TELEPORT = "matrix_crystal_teleportation",
    VITAKIN = "matrix_crystal_vitakinesis", CORUSCATING = "matrix_crystal_coruscating",
  }
  for school, crystal in pairs(DRAIN_CRYSTAL) do
    M["EOC_" .. school .. "_CRYSTAL_DRAINING"] = function(you, npc, ctx)
      local used = mod._crystal_used and mod._crystal_used[crystal]
      if not used or gapi.current_turn():to_turn() - used > 5 then return false end
      mod._crystal_used[crystal] = nil
      U.give_item(you, "matrix_crystal_drained", 1)
      return true
    end
  end

  M.EOC_TELEPATH_NETWORK_ALLY_CHECK = function(you, npc, ctx)
    ctx = ctx or {}
    local ok, has = pcall(network_has_ally, you)
    if not ok then
      gdebug.log_warn("MoM-BN: network ally scan failed: " .. tostring(has))
      has = false
    end
    if not has then
      U.msg(you, "With no nearby allies, there is no one to network with.", MsgType.bad, ctx)
      return false
    end
    U.cast_spell(you, "telepathic_network_real", nil, nil)
    local okp, err = pcall(link_pets, you)
    if not okp then gdebug.log_warn("MoM-BN: network pet link failed: " .. tostring(err)) end
    U.msg(you, "You now have an instinctive awareness of your allies, and they of you.",
      MsgType.neutral, ctx)
    return true
  end


  -- Robotic Interface (2026-12-21).  Each cast spawns electro_robot_interface
  -- and activates it once (ROBOTCONTROL), but nothing ever removed the item,
  -- so a faux tool piled up in the inventory per cast.  BN's ACT_ROBOT_CONTROL
  -- activity holds only the target monster, never the tool, so the item can go
  -- the moment its use-action returns -- picked, cancelled or not.  Removing
  -- every copy also clears ones left over from earlier casts.
  M.EOC_ELECTROKIN_USE_ROBOT_INTERFACE = function(you, npc, ctx)
    ctx = ctx or {}
    U.run_inv_eocs(you, ctx, 'random', {ids = {'electro_robot_interface'}}, function(_it)
      U.activate_item(you, _it)
    end)
    U.remove_item_with(you, 'electro_robot_interface')
    return true
  end

  -- Contemplation for powers whose upstream study EOC can't work (2026-12-22):
  -- the port's own powers never had one, and the vitakinesis powers folded into
  -- Biokinesis still required the VITAKINETIC trait.  Knowing the power is the
  -- only condition; everything after that is the shared upstream study chain.
  local function contemplate(spell)
    return function(you, npc, ctx)
      ctx = ctx or {}
      if m.spell_level(you, spell) < 0 then return false end
      V.usets(you, 'latest_studied_power_name', spell)
      V.uset(you, 'latest_studied_power_difficulty', U.spell_difficulty(spell))
      if mod.eoc['EOC_PSI_STUDYING_POWER_BEGIN'](you, npc, ctx) == false then return false end
      mod.eoc['EOC_PSI_STUDYING_POWER_SIDE_EFFECTS'](you, npc, ctx)
      return true
    end
  end
  M.EOC_PRACTICE_ELECTROKIN_CIRCUIT_SENSE = contemplate('electrokinetic_circuit_sense')
  M.EOC_PRACTICE_ELECTROKIN_LIGHTNING_STRIKE = contemplate('electrokinetic_lightning_strike')
  M.EOC_PRACTICE_TELEKIN_COMPACTOR = contemplate('telekinetic_compactor')
  M.EOC_PRACTICE_TELEPATH_SCAPEGOAT = contemplate('telepathic_scapegoat')
  M.EOC_PRACTICE_TELEKIN_NOGOZONE = contemplate('telekinetic_nogozone')
  M.EOC_PRACTICE_TELEKIN_KINETIC_TRAP = contemplate('telekinetic_kinetic_trap')
  M.EOC_PRACTICE_TELEKIN_PARALLEL_ARMAMENT = contemplate('telekinetic_parallel_armament')
  M.EOC_PRACTICE_CLAIR_LOCATE_ITEMS = contemplate('clair_locate_items_thoroughly')
  M.EOC_PRACTICE_PYROKIN_PYROLYTIC_TRAP = contemplate('pyrokinetic_pyrolytic_trap')
  M.EOC_PRACTICE_VITAKIN_HEALTH = contemplate('vita_health_power')
  M.EOC_PRACTICE_VITAKIN_STAUNCHING = contemplate('vita_stop_bleeding')
  M.EOC_PRACTICE_VITAKIN_REMOVE_POISON = contemplate('vita_remove_poison')
  M.EOC_PRACTICE_VITAKIN_PURGE_RADS = contemplate('vita_purge_rads')
  M.EOC_PRACTICE_VITAKIN_SUPER_HEAL = contemplate('vita_super_heal')
  return M
end
