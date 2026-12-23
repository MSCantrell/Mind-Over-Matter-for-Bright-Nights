-- Obscurity (2026-12-22).  Upstream's engine makes Creature::sees() fail when
-- the watcher has telepathic_ignorance and the watched has
-- telepathic_ignorance_self, unless they are adjacent.  BN's sees() has no such
-- check, so both effects were inert and the power did nothing.
--
-- BN does honour EFFECT_INVISIBLE on the player, for everyone.  So it is put on
-- only while an affected creature acts:
--   * monsters: monmove plans for every monster BEFORE on_monster_do_turn, so
--     the plan in hand already targets the player.  Run the whole turn here
--     (plan + act) and leave no moves; the engine's own loop then does nothing.
--   * NPCs: they plan inside their own move(), right after on_npc_do_turn, so
--     the flag stays up until the next creature's hook or the next turn.
return function(mod)
  local SELF = EffectTypeId.new("telepathic_ignorance_self")
  local FOOLED = EffectTypeId.new("telepathic_ignorance")
  local UNSEEN = EffectTypeId.new("mom_obscurity_unseen")
  local CONTROLLED = EffectTypeId.new("ai_controlled")
  local RIDDEN = EffectTypeId.new("ridden")
  local MAX_ACTIONS = 20
  local unseen_up = false
  local ob = {}
  mod.obscurity = ob

  local function show(you)
    if unseen_up then
      unseen_up = false
      you:remove_effect(UNSEEN)
    end
  end
  local function hide(you)
    you:add_effect(UNSEEN, TimeDuration.from_turns(1))
    unseen_up = true
  end

  -- Upstream: something right next to you still notices you.
  local function fooled(who, you)
    if not who:has_effect(FOOLED) then return false end
    local a, b = who:get_pos_ms(), you:get_pos_ms()
    return math.max(math.abs(a.x - b.x), math.abs(a.y - b.y), math.abs(a.z - b.z)) > 1
  end

  local function act_blind(mon)
    -- It has forgotten you: drop the chase, or it walks to where it last saw
    -- you and notices you again.  A target it can still see is kept.
    if not mon:is_wandering() and not mon:attack_target() then mon:clear_move_target() end
    for _ = 1, MAX_ACTIONS do
      local before = mon:get_moves()
      if before <= 0 or mon:is_dead_or_dying() then return end
      mon:run_normal_ai_turn()
      if mon:get_moves() == before then break end
    end
    if mon:get_moves() > 0 then mon:set_moves(0) end
  end

  local warned = false
  local function guard(ok, err)
    if ok or warned then return end
    warned = true
    gdebug.log_error("MoM-BN: obscurity: " .. tostring(err))
  end

  function ob.on_monster_turn(params)
    local you = gapi.get_avatar()
    if not you then return end
    show(you)
    if not you:has_effect(SELF) then return end
    local mon = params and params.monster
    if not mon then return end
    guard(pcall(function()
      if mon.friendly ~= 0 or mon:has_effect(CONTROLLED) or mon:has_effect(RIDDEN)
          or not fooled(mon, you) then return end
      hide(you)
      act_blind(mon)
    end))
    show(you)
  end

  function ob.on_npc_turn(params)
    local you = gapi.get_avatar()
    if not you then return end
    show(you)
    if not you:has_effect(SELF) then return end
    local who = params and params.npc
    if who then guard(pcall(function() if fooled(who, you) then hide(you) end end)) end
  end

  function ob.tick()
    local you = unseen_up and gapi.get_avatar()
    if you then show(you) end
  end
end
