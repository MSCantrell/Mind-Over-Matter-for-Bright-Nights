-- mom_scapegoat: Telepathic Scapegoat (2026-12-29, user-picked fork power).
-- HAND-AUTHORED.  Pick one monster; every mind near it on the same floor decides
-- it's the enemy, and drops everything (you included) to tear it apart.
--
-- HOW IT WORKS IN BN.  Monsters attack another only if its faction is one they
-- don't get along with, and planning looks for the player first.  So while one
-- of the crowd acts, and only then (on_monster_do_turn):
--   * the player and NPCs are invisible (Obscurity's trick), so planning finds
--     nobody and keeps the target it is given;
--   * the scapegoat belongs to the faction mom_scapegoat, which nobody likes;
--   * the actor is furious.
-- Everything is put back before the next creature acts, so nothing odd can be
-- saved.  Attacks, damage, special attacks and corpses are all the engine's.
-- The scapegoat fights back the same way, against whoever is next to it.
-- Pets in sight are still targets: planning finds them on its own.
return function(mod)
  local S = {}
  mod.scapegoat = S
  local U, m = mod.u, mod.math
  S.ID = "telepathic_scapegoat"
  local GOAT = EffectTypeId.new("effect_mom_scapegoat")
  local HUNTER = EffectTypeId.new("effect_mom_scapegoat_crowd")
  local CONTROLLED = EffectTypeId.new("ai_controlled")
  local UNSEEN = EffectTypeId.new("mom_obscurity_unseen")
  local OUTCAST = "mom_scapegoat"
  local MAX_ACTIONS = 20

  local function tr(s) return locale.gettext(s) end
  local function try(fn, default)
    local ok, r = pcall(fn)
    if ok and r ~= nil then return r end
    return default
  end
  local warned = {}
  local function guard(what, fn, ...)
    local ok, r = pcall(fn, ...)
    if ok then return r end
    if not warned[what] then
      warned[what] = true
      gdebug.log_error("MoM-BN scapegoat " .. what .. ": " .. tostring(r))
    end
  end
  local function same(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end
  local function dist3(a, b)
    return math.max(math.abs(a.x - b.x), math.abs(a.y - b.y), math.abs(a.z - b.z))
  end

  function S.range(level) return 4 + math.max(level, 0) end
  function S.radius(level) return 5 + math.max(level, 0) end
  function S.seconds(level, int)
    return math.floor((12 + 3.2 * math.max(level, 0)) * (int + 10) / 20 + 0.5)
  end

  local function alive(mon) return not mon:is_dead_or_dying() and mon:get_hp() > 0 end

  -- Has a mind to fool, and isn't yours.  It needn't see the scapegoat: the lie
  -- goes straight to the mind, and most monsters are all but blind at night.
  function S.fooled(mon)
    return mon.friendly == 0 and not U.has_creature_flag(mon, "PSIPROOF")
  end

  function S.crowd(goat, radius)
    local out, gp = {}, goat:get_pos_ms()
    for _, mon in ipairs(gapi.get_all_monsters()) do
      local p = mon:get_pos_ms()
      if not same(p, gp) and dist3(p, gp) <= radius and alive(mon)
          and p.z == gp.z and S.fooled(mon) then
        out[#out + 1] = mon
      end
    end
    return out
  end

  -- ------------------------------------------------------------- the frenzy
  -- Who is marked, looked up once per round of monster turns.  Creatures are
  -- only freed after the round, so the handles hold that long and no longer.
  local seen = { turn = nil }
  S.active = false

  local function scan()
    local t = gapi.current_turn():to_turn()
    if seen.turn == t then return end
    seen = { turn = t, hunters = {} }
    for _, mon in ipairs(gapi.get_all_monsters()) do
      if mon:has_effect(GOAT) and alive(mon) then
        seen.goat = mon
      elseif mon:has_effect(HUNTER) then
        seen.hunters[#seen.hunters + 1] = mon
      end
    end
    if not seen.goat or #seen.hunters == 0 then S.stop() end
  end

  function S.stop()
    S.active = false
    for _, mon in ipairs(gapi.get_all_monsters()) do
      if mon:has_effect(GOAT) then mon:remove_effect(GOAT) end
      if mon:has_effect(HUNTER) then mon:remove_effect(HUNTER) end
    end
  end

  -- Let `mon` spend its turn on `victim`.
  function S.drive(mon, victim)
    local hidden, faction = {}, victim.faction:str_id():str()
    local anger, morale = mon.anger, mon.morale
    local function hide(who)
      if not who:has_effect(UNSEEN) then
        who:add_effect(UNSEEN, TimeDuration.from_turns(1))
        hidden[#hidden + 1] = who
      end
    end
    local ok, err = pcall(function()
      hide(gapi.get_avatar())
      for _, npc in ipairs(gapi.get_all_npcs()) do hide(npc) end
      victim.faction = MonsterFactionId.new(OUTCAST):int_id()
      mon.anger, mon.morale = math.max(anger, 100), math.max(morale, 100)
      for _ = 1, MAX_ACTIONS do
        local before = mon:get_moves()
        if before <= 0 or not alive(mon) or not alive(victim) then return end
        mon:clear_move_target()                      -- forgets the old path too
        mon:set_move_target(victim:get_pos_ms())
        mon:run_normal_ai_turn()
        if mon:get_moves() == before then break end
      end
      if mon:get_moves() > 0 then mon:set_moves(0) end
    end)
    victim.faction = MonsterFactionId.new(faction):int_id()
    mon.anger, mon.morale = anger, morale
    for _, who in ipairs(hidden) do who:remove_effect(UNSEEN) end
    if not ok then error(err, 0) end
  end

  -- preload.lua calls this before Obscurity's handler; true = turn taken.
  function S.on_monster_turn(params)
    if not S.active then return false end
    local mon = params and params.monster
    if not mon then return false end
    return guard("turn", function()
      scan()
      local goat = seen.goat
      if not S.active or not goat or not alive(goat) or mon:has_effect(CONTROLLED) then return false end
      if mon:has_effect(HUNTER) then
        S.drive(mon, goat)
        return true
      end
      if not mon:has_effect(GOAT) then return false end
      local p = mon:get_pos_ms()
      for _, h in ipairs(seen.hunters) do
        if alive(h) and dist3(h:get_pos_ms(), p) <= 1 then
          S.drive(mon, h)
          return true
        end
      end
      return false
    end) == true
  end

  -- ----------------------------------------------------------------- casting
  local pending = nil

  function S.choose(you)
    local level = m.spell_level(you, S.ID)
    local range, radius = S.range(level), S.radius(level)
    gapi.add_msg(MsgType.info, string.format(
      tr("Make a scapegoat of what?  (range %d; Esc cancels)"), range))
    while true do
      local pos = gapi.look_around()
      if not pos then return nil end
      local c = gapi.get_creature_at(pos)
      if not c or not c:is_monster() or not you:sees(pos) then
        U.popup(tr("Pick a creature you can see, or Esc to cancel.  People don't make good scapegoats; monsters do."))
      elseif dist3(you:get_pos_ms(), pos) > range then
        U.popup(string.format(tr("Too far (range %d).  Pick another, or Esc to cancel."), range))
      elseif #S.crowd(c:as_monster(), radius) == 0 then
        U.popup(tr("Nothing near it has a mind to turn against it.  Pick another, or Esc to cancel."))
      else
        return { pos = pos, name = c:disp_name(false, false) }
      end
    end
  end

  -- It may have moved a step or two during the cast.
  local function find(you, p)
    local best, best_d
    for dx = -2, 2 do
      for dy = -2, 2 do
        local q = TripointBubMs.new(p.pos.x + dx, p.pos.y + dy, p.pos.z)
        local c = gapi.get_creature_at(q)
        if c and c:is_monster() and c:disp_name(false, false) == p.name then
          local d = math.max(math.abs(dx), math.abs(dy))
          if not best_d or d < best_d then best, best_d = c, d end
        end
      end
    end
    return best and best:as_monster()
  end

  function S.begin(you, p)
    local goat = find(you, p)
    if not goat then
      U.msg(you, tr("Your scapegoat is gone before the lie takes hold."), MsgType.bad, nil)
      return 0
    end
    local level = m.spell_level(you, S.ID)
    local crowd = S.crowd(goat, S.radius(level))
    if #crowd == 0 then
      U.msg(you, tr("There's no one left near it to believe you."), MsgType.bad, nil)
      return 0
    end
    S.stop()                                         -- one scapegoat at a time
    local dur = TimeDuration.from_seconds(S.seconds(level, m.int(you)))
    goat:add_effect(GOAT, dur)
    for _, mon in ipairs(crowd) do mon:add_effect(HUNTER, dur) end
    S.active, seen = true, { turn = nil }
    U.msg(you, string.format(#crowd == 1 and tr("%d mind turns on %s!") or tr("%d minds turn on %s!"),
      #crowd, p.name), MsgType.good, nil)
    return #crowd
  end

  local function is_ours(params)
    return params and params.char and params.spell and try(function()
      return params.spell.id:str() == S.ID and U.is_avatar(params.char)
    end, false)
  end

  local try_cast = mod.on_spell_try_cast
  function mod.on_spell_try_cast(params)
    if try_cast and try_cast(params) == false then return false end
    if not is_ours(params) then return end
    pending = guard("choice", S.choose, params.char)
    if not pending then return false end
  end

  local on_cast = mod.on_spell_cast
  function mod.on_spell_cast(params)
    if is_ours(params) and pending then
      local p = pending
      pending = nil
      guard("cast", S.begin, params.char, p)
    end
    if on_cast then return on_cast(params) end
  end

  -- Effects are saved with the monsters; the first round after a load finds out
  -- whether anyone is still marked.
  local on_load = mod.on_game_load
  function mod.on_game_load(...)
    S.active, seen, pending = true, { turn = nil }, nil
    if on_load then return on_load(...) end
  end
end
