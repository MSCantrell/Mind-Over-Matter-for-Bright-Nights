-- mom_rnid: the remote noetic interference device (2026-11-21, user design).
-- HAND-AUTHORED.
--
-- A non-psion's telepathic rifle.  A white (telepathy) matrix crystal behind
-- focusing lenses, fed by a medium battery (40 per shot), silent, NO damage.
-- A hit on a mind telepathy can touch (mod.is_psi_mind -- the Mind Sonar list:
-- NPCs and every living monster except PSIPROOF robots/psi wards) wipes it:
-- BN `stunned`, permanent.  A stunned monster stumbles at random every turn
-- (monmove.cpp: monster_action_kind::stumble) and never attacks or pursues.
--
-- Hit detection: on_creature_attacked_by_character fires for projectile hits
-- (creature.cpp:1259, after damage, even 0 damage) AND for player/NPC melee
-- (melee.cpp:1784).  melee.cpp fires on_creature_melee_attacked immediately
-- before it, so a character's melee sets `melee_pending` and the very next
-- attacked-by call consumes it -- clubbing someone with the rifle does nothing.
-- (Monsters' melee also fires the melee hook, monster.cpp:2633, but with a
-- monster as `char`, so it never sets the flag.)
--
-- Crafting makes an UNATTUNED device.  Activating it next to the corpse of a
-- human who died < 2 hours ago attunes it (item convert -> rnid_rifle); the
-- corpse is not used up.  BN can't read a corpse's age from Lua, so we stamp
-- human corpses at death with item var mom_rnid_died = death turn:
--   * monsters: the corpse already exists when on_mon_death runs (death
--     functions run first, monster.cpp:3811 vs 3865) -> stamp on the spot.
--     "Human" = the live monster has MF_HUMAN (mtype flags aren't bound).
--   * NPCs: npc::die places the corpse AFTER Character::die's hook
--     (npc.cpp:2843), so stamp from the queue drain; position kept absolute.
-- Corpses from before this feature have no stamp and never qualify.
return function(mod)
  local util = mod.util
  local R = {}
  mod.rnid = R

  R.RIFLE = "rnid_rifle"
  R.UNATTUNED = "rnid_rifle_unattuned"
  R.STAMP = "mom_rnid_died"
  R.FRESH_TURNS = 2 * 60 * 60        -- 2 hours (1 turn = 1 second)

  local function now() return gapi.current_turn():to_turn() end

  local function wielded(ch)
    for _, it in ipairs(ch:all_items(false)) do
      if ch:is_wielding(it) then return it end
    end
    return nil
  end

  -- ------------------------------------------------------------ the shot
  R.melee_pending = false

  local prev_melee = mod.on_melee_attacked
  function mod.on_melee_attacked(params)
    pcall(function()
      local ch = params.char
      if ch and not ch:is_monster() then R.melee_pending = true end
    end)
    if prev_melee then return prev_melee(params) end
  end

  function R.on_attacked(params)
    if R.melee_pending then
      R.melee_pending = false
      return
    end
    local ok, err = pcall(function()
      if not params.success then return end
      -- `char` arrives typed as Creature (creature.cpp passes `source`): it has
      -- no all_items/is_wielding until cast.  Playtest 2026-11-21: without the
      -- cast every shot errored inside the pcall and nothing was stunned.
      local ch = params.char and params.char:as_character()
      local target = params.target
      if not (ch and target) then return end
      local gun = wielded(ch)
      if not (gun and gun:get_type():str() == R.RIFLE) then return end
      if target:is_dead() then return end
      local shooter_is_you = ch:is_avatar()
      local name = (target:get_name():gsub("^%l", string.upper))
      if mod.is_psi_mind and mod.is_psi_mind(target) then
        mod.u.add_effect(target, "stunned", "PERMANENT", nil, nil)
        if shooter_is_you then
          gapi.add_msg(MsgType.good, string.format(
            "%s goes slack and begins to stagger aimlessly.", name))
        end
      elseif shooter_is_you then
        gapi.add_msg(MsgType.neutral, string.format(
          "%s seems entirely unaffected.", name))
      end
    end)
    if not ok then gdebug.log_error("MoM-BN rnid (shot): " .. tostring(err)) end
  end

  -- ------------------------------------------------------- death stamps
  -- Stamp at most one unstamped corpse matching `mtype_str`, preferring the
  -- death tile itself over its neighbours (so an old body lying next to a
  -- fresh kill isn't mistaken for it).
  local function stamp_near(bub, mtype_str, died)
    local map = gapi.get_map()
    local function try(p)
      for _, it in ipairs(map:get_items_at(p):items()) do
        if it:is_corpse() and it:get_mtype():str() == mtype_str
            and it:get_var_num(R.STAMP, -1) < 0 then
          it:set_var_num(R.STAMP, died)
          return true
        end
      end
      return false
    end
    if try(bub) then return true end
    for dx = -1, 1 do
      for dy = -1, 1 do
        if (dx ~= 0 or dy ~= 0)
            and try(TripointBubMs.new(bub.x + dx, bub.y + dy, bub.z)) then
          return true
        end
      end
    end
    return false
  end
  R._stamp_near = stamp_near

  local prev_mon_death = mod.on_mon_death
  function mod.on_mon_death(params)
    if prev_mon_death then prev_mon_death(params) end
    local ok, err = pcall(function()
      local mon = params.mon
      if not mon or mon:is_hallucination() then return end
      if not (MonsterFlag and MonsterFlag.HUMAN and mon:has_flag(MonsterFlag.HUMAN)) then
        return
      end
      stamp_near(mon:get_pos_ms(), mon:get_type():str(), now())
    end)
    if not ok then gdebug.log_error("MoM-BN rnid (mon death): " .. tostring(err)) end
  end

  local prev_char_death = mod.on_character_death
  function mod.on_character_death(params)
    pcall(function()
      local guy = params.char and params.char:as_npc()
      if not guy then return end
      local abs, died = guy:abs_pos(), now()
      local you = gapi.get_avatar()
      util.queue_eoc(function()
        pcall(function()
          local bub = gapi.get_map():abs_to_bub(abs)
          stamp_near(bub, "mon_null", died)   -- NPC corpses carry no mtype
        end)
      end, you, 0)
    end)
    if prev_char_death then return prev_char_death(params) end
  end

  -- ----------------------------------------------------------- attunement
  -- Fresh human corpse adjacent to (or under) the user?  Returns the corpse.
  local function fresh_corpse_near(you)
    local map, t = gapi.get_map(), now()
    local pos = you:get_pos_ms()
    for dx = -1, 1 do
      for dy = -1, 1 do
        local p = TripointBubMs.new(pos.x + dx, pos.y + dy, pos.z)
        for _, it in ipairs(map:get_items_at(p):items()) do
          if it:is_corpse() then
            local died = it:get_var_num(R.STAMP, -1)
            if died >= 0 and t - died < R.FRESH_TURNS then return it end
          end
        end
      end
    end
    return nil
  end

  function R.iuse_attune(params)
    local ok, err = pcall(function()
      local you, it = params and params.user, params and params.item
      if not (you and it) then return end
      local body = fresh_corpse_near(you)
      if not body then
        gapi.add_msg(MsgType.bad,
          "The white crystal stays dull.  It needs the body of someone who died within the last two hours, right beside you.")
        return
      end
      it:convert(ItypeId.new(R.RIFLE))
      you:mod_moves(-100)
      gapi.add_msg(MsgType.good, string.format(
        "You hold the device over %s.  Something in the white crystal stirs, catches, and settles into a faint, steady glow.",
        body:tname(1, false, 0)))
    end)
    if not ok then gdebug.log_error("MoM-BN rnid (attune): " .. tostring(err)) end
    return 0
  end
end
