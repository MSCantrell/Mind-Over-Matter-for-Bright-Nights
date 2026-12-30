-- mom_psi_study: the quarry psions really know their powers (2026-12-24, user
-- design).  HAND-AUTHORED.
--
--   * Each one knows the power(s) behind their school's service (SERVICE).
--   * They learn the rest of their school on a schedule, easiest first, and have
--     all of it by the end of the first autumn.
--   * They'll teach it: "Can you teach me anything?" in npcs/psi_alliance.json
--     opens BN's TALK_TRAIN, which offers every spell the NPC knows.  The teach
--     gate (mom_teach_gate.lua) still keeps you to schools you already have.
--
-- Nothing runs in the background.  What a psion should know is worked out from
-- the date and topped up when you start talking to them, so time spent away from
-- camp counts.  BN NPCs never cast their own spells, so this can't change how
-- they fight.  Powers are known at level 1: BN's lesson for a spell you both
-- know is worth a few XP, so higher levels would only fill the menu with those.
--
-- People you brought home study from the day they settle (NPC value START_KEY),
-- and get at least one season, so a late arrival isn't an instant master.
return function(mod)
  local U = mod.u
  local S = {}
  mod.psi_study = S

  local DAY = 24 * 60 * 60
  local START_KEY = "mom_psi_study_start"

  -- The power behind each service in mom_psi_services.lua.
  S.SERVICE = {
    BIOKINETIC = { "vita_stop_bleeding", "vita_purge_rads", "vita_super_heal" },
    CLAIRSENTIENT = { "clair_see_map", "clair_locate_items_thoroughly" },
    ELECTROKINETIC = { "electrokinetic_personal_battery" },
    PHOTOKINETIC = { "photokinetic_light_local" },           -- closest fit
    PYROKINETIC = { "pyrokinetic_cloak" },
    TELEKINETIC = { "telekinetic_pull", "telekinetic_coinshot" }, -- closest fit
    TELEPATH = { "telepathic_morale" },
    TELEPORTER = { "teleport_gateway" },
  }

  -- Everything else in the school, in learning order (by difficulty).  A new
  -- power needs a line here.  Left out: internal helper spells, See Mechanisms
  -- (comes by itself from Heightened Senses) and Loci Technique (see the bottom).
  S.COURSE = {
    BIOKINETIC = { "biokin_overcome_pain", "vita_health_power", "biokin_breathe_skin",
      "biokin_dash", "vita_remove_poison", "biokin_adrenaline", "biokin_armor_skin",
      "biokin_climate_control", "biokin_enhance_mobility", "biokin_hammerhand",
      "biokin_physical_enhance", "biokin_reflex_enhance", "biokin_metabolism_enhance",
      "biokin_sealed_system", "biokin_combat_dance", "biokin_perfected_motion",
      "biokin_hurricane_blows" },
    CLAIRSENTIENT = { "clair_better_senses", "clair_danger_sense", "clair_speed_reading",
      "clair_night_vision", "clair_see_auras", "clair_sense_rads", "clair_examine_item",
      "clair_ranged_enhance", "clair_voyance", "clair_craft_bonus", "clair_dodge_power",
      "clair_perfect_shot", "clair_clear_sight", "clair_group_tactics", "clair_omniscience" },
    ELECTROKINETIC = { "electrokinetic_see_electric", "electrokinetic_circuit_sense",
      "electrokinetic_zap_enemies", "electrokinetic_lightning_strike",
      "electrokinetic_hacking_interface", "electrokinetic_paralysis",
      "electrokinetic_reduce_pain", "electrokinetic_lightning_bolt",
      "electrokinetic_pain_immune", "electrokinetic_speed_boost", "electrokinetic_kill_robot",
      "electrokinetic_lightning_aura", "electrokinetic_robot_interface",
      "electrokinetic_lightning_blast", "electrokinetic_revive" },
    PHOTOKINETIC = { "photokinetic_create_light", "photokinetic_light_dodge",
      "photokinetic_light_up_enemy", "photokinetic_snuff_light", "photokinetic_camouflage",
      "photokinetic_light_beam", "photokinetic_rad_immunity", "photokinetic_flash_bang",
      "photokinetic_hide_ugly", "photokinetic_light_arms", "photokinetic_light_image",
      "photokinetic_radio", "photokinetic_sterilize_food", "photokinetic_invisibility",
      "photokinetic_light_flash", "photokinetic_stun_robots", "photokinetic_blinding_glare",
      "photokinetic_light_disintegrate", "photokinetic_light_army" },
    PYROKINETIC = { "pyrokinetic_flash", "pyrokinetic_intensify_flames", "pyrokinetic_cauterize",
      "pyrokinetic_eruption", "pyrokinetic_call_flames", "pyrokinetic_quell_flames",
      "pyrokinetic_pyrolytic_trap", "pyrokinetic_flamethrower", "pyrokinetic_lance",
      "pyrokinetic_aura", "pyrokinetic_thermogenesis", "pyrokinetic_blast",
      "pyrokinetic_flame_immunity", "pyrokinetic_aoe_blast", "pyrokinetic_incineration" },
    TELEKINETIC = { "telekinetic_push", "telekinetic_noise", "telekinetic_slam_down",
      "telekinetic_momentum", "telekinetic_slowfall", "telekinetic_kinetic_trap",
      "telekinetic_lifting_field", "telekinetic_nogozone", "telekinetic_wave",
      "telekinetic_strength", "telekinetic_compactor", "telekinetic_shield",
      "telekinetic_vehicle_lift", "telekinetic_levitation", "telekinetic_parallel_armament",
      "telekinetic_move_large_weight" },
    TELEPATH = { "telepathic_concentration", "telepathic_mind_sense", "telepathic_shield",
      "telepathic_mesmerize", "telepathic_animal_mind_control", "telepathic_blast",
      "telepathic_confusion", "telepathic_fear", "telepathic_invisibility",
      "telepathic_scapegoat", "telepathic_beast_taming", "telepathic_blast_radius",
      "telepathic_network" },
    TELEPORTER = { "teleport_blink", "teleport_phase", "teleport_slow", "teleport_item_apport",
      "teleport_stride", "teleport_displacement", "teleport_transpose", "teleport_collapse",
      "teleport_reactive_displacement", "teleport_relocation", "teleport_warped_strikes",
      "teleport_farstep", "teleport_loci_establishment",
      "teleport_banish", "teleport_dilated_gateway", "teleport_summon",
      "teleport_warper_combat", "teleport_reality_tear" },
  }

  -- The nine founders have been at it since the start.
  local FOUNDERS = {}
  for _, n in ipairs({ "Constance Hale", "Wren Talbot", "Theo Lindqvist", "Priya Raman",
                       "Dana Okafor", "Eli Navarro", "Marcus Bell", "Ray Haskins",
                       "Jules Ferreira" }) do FOUNDERS[n] = true end

  local function season_turns()
    local ok, days = pcall(gapi.get_option_int, "SEASON_LENGTH")
    if not ok or not days or days < 1 then days = 91 end
    return days * DAY
  end

  -- Turn 0 is the first day of spring of year 1.
  local function now() return gapi.current_turn():to_turn() - gapi.turn_zero():to_turn() end

  -- 0..1: how far through the course someone who began on `start` is at `t`.
  function S.progress(start, t, season)
    local finish = 3 * season                       -- the end of the first autumn
    if start > 0 then finish = math.max(finish, start + season) end
    return math.max(0, math.min(1, (t - start) / (finish - start)))
  end

  -- What a psion of `school` knows at that progress: the service powers, the
  -- first power of the course, then the rest at an even pace.
  function S.known_at(school, progress)
    local out = {}
    for _, id in ipairs(S.SERVICE[school]) do out[#out + 1] = id end
    local course = S.COURSE[school]
    for i = 1, math.max(1, math.floor(progress * #course)) do out[#out + 1] = course[i] end
    return out
  end

  local function school_of(npc)
    for school in pairs(S.COURSE) do
      if npc:has_trait(MutationBranchId.new(school)) then return school end
    end
    return nil
  end

  local function start_of(npc, t)
    if FOUNDERS[tostring(npc.name)] then return 0 end
    local start = tonumber(npc:get_value(START_KEY) or "")
    if not start then
      start = t
      npc:set_value(START_KEY, tostring(math.floor(t)))
    end
    return start
  end

  -- Bring one psion up to date.  Safe to call on anyone, any time.
  function S.update(npc)
    if not npc or npc:get_faction_id():str() ~= "psi_alliance" then return end
    local school = school_of(npc)
    if not school then return end
    if mod.coinshot then mod.coinshot.migrate(npc) end   -- powers cut 2026-12-27
    local t = now()
    local km = npc:get_magic()
    local first = not km:knows_spell(SpellTypeId.new(S.SERVICE[school][1]))
    local new = {}
    for _, id in ipairs(S.known_at(school, S.progress(start_of(npc, t), t, season_turns()))) do
      local sid = SpellTypeId.new(id)
      if not km:knows_spell(sid) then
        U.set_spell_level(npc, id, 1)
        if km:knows_spell(sid) then new[#new + 1] = U.spell_name(id) end
      end
    end
    -- Only news if you could be taught it, and not the first time you meet.
    local you = gapi.get_avatar()
    if #new > 0 and not first and you and you:has_trait(MutationBranchId.new(school)) then
      gapi.add_msg(MsgType.info, string.format(
        locale.gettext("%s has learned something new since you last talked: %s."),
        tostring(npc.name), table.concat(new, ", ")))
    end
  end

  function S.on_dialogue_start(params)
    local ok, err = pcall(S.update, params and params.npc)
    if not ok then gdebug.log_error("MoM-BN psi_study: " .. tostring(err)) end
  end

  -- Settling into camp starts a recruit's studies that day, not at the next chat.
  local prev_record = mod.psi_record_green_pin
  if prev_record then
    function mod.psi_record_green_pin(guy, ...)
      local r = prev_record(guy, ...)
      S.on_dialogue_start({ npc = guy })
      return r
    end
  end

  -- Loci Establishment is useless without Loci Technique.  Working it out by
  -- yourself gives both; a teacher hands over one spell at a time, so the second
  -- follows here.
  mod.recurring["MOM_LOCI_PAIR"] = {
    min_turns = 60, max_turns = 60,
    fn = function(you)
      pcall(function()
        if not you then return end
        local km = you:get_magic()
        if km:knows_spell(SpellTypeId.new("teleport_loci_establishment"))
            and not km:knows_spell(SpellTypeId.new("teleport_loci_technique")) then
          U.set_spell_level(you, "teleport_loci_technique", 1)
        end
      end)
    end,
  }
end
