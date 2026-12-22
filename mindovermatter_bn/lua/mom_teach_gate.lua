-- mom_teach_gate: psion NPCs can't open a new school by teaching (2026-12-17).
-- HAND-AUTHORED.
--
-- Exploit: BN's built-in "Can you teach me anything?" (TALK_TRAIN,
-- npctalk.cpp) offers every spell the NPC knows that passes
-- known_magic::can_learn_spell -- and that only rejects spells whose class has
-- an OPPOSITE trait (magic.cpp).  Learning a school's spell from an NPC then
-- grants the school trait, so Green Pin psions became an unlimited way to
-- collect schools without crystals.  User design: schools come from crystals,
-- each one harder than the last.
--
-- Fix (user decision 2026-12-17): an NPC can still teach spells in schools you
-- already have, never one in a school you lack.  There is no JSON or Lua hook
-- on the training list, so on_dialogue_start hides the NPC's off-school spells
-- (forget_spell) before any responses are built, and on_dialogue_end gives
-- them back at the same level and xp.  The training activity itself
-- (activity_handlers::train_finish -> magic_train) never looks at the NPC's
-- spellbook, so nothing the player can be taught depends on the hidden spells.
--
-- The stash lives in an NPC var, not a Lua table, so a stash that somehow
-- survives a conversation (error between hide and restore) is restored at the
-- start of the next one rather than lost.
return function(mod)
  local T = {}
  mod.teach_gate = T

  T.NPC_VAR = "mom_teach_hidden"   -- "spell_id:level:xp;..."
  local cast_map = mod.cast_map or require("lua/gen_cast_map")

  -- Spells the port wrote itself (fork_powers.json) are not in the generated
  -- cast map, so the gate didn't know their school and let NPCs teach them --
  -- opening the school (2026-12-19 report: Lightning Strike, Circuit Sense).
  -- BN's Lua has no binding for a spell's class, so list them here.  Any new
  -- hand-written classed SPELL must be added.
  local FORK_SCHOOLS = {
    electrokinetic_circuit_sense = "ELECTROKINETIC",
    electrokinetic_lightning_strike = "ELECTROKINETIC",
    telekinetic_nogozone = "TELEKINETIC",
    telekinetic_kinetic_trap = "TELEKINETIC",
    clair_see_mechanisms = "CLAIRSENTIENT",
    clair_locate_items_thoroughly = "CLAIRSENTIENT",
    pyrokinetic_aoe_blast = "PYROKINETIC",
    pyrokinetic_pyrolytic_trap = "PYROKINETIC",
  }
  local function school_of(id)
    local e = cast_map[id]
    return (e and e.school) or FORK_SCHOOLS[id]
  end

  local function km_of(who) return who:get_magic() end

  local function has_school(you, school)
    return you:has_trait(MutationBranchId.new(school))
  end

  -- Give back whatever a previous conversation hid.
  local function restore(npc)
    local s = npc:get_value(T.NPC_VAR)
    if not s or s == "" then return end
    npc:remove_value(T.NPC_VAR)
    local km = km_of(npc)
    for entry in string.gmatch(s, "[^;]+") do
      local id, lvl, xp = string.match(entry, "^([^:]+):(%-?%d+):(%-?%d+)$")
      if id then
        local ok, err = pcall(function()
          local sid = SpellTypeId.new(id)
          if not km:knows_spell(sid) then km:learn_spell(sid, npc, true) end
          local sp = km:get_spell(sid)
          sp:set_level(math.floor(tonumber(lvl)))
          sp:set_exp(math.floor(tonumber(xp)))
        end)
        if not ok then gdebug.log_error("MoM-BN teach_gate restore " .. id .. ": " .. tostring(err)) end
      end
    end
  end

  -- Hide the NPC's spells from schools the player doesn't have.
  local function hide(npc, you)
    local km = km_of(npc)
    local spells = km:get_spells()
    local stash, ids = {}, {}
    for i = 1, #spells do
      local sp = spells[i]
      local id = sp.id:str()
      local school = school_of(id)
      if school and not has_school(you, school) then
        stash[#stash + 1] = string.format("%s:%d:%d", id, sp:get_level(), sp:xp())
        ids[#ids + 1] = sp.id
      end
    end
    if #stash == 0 then return end
    -- Write the stash before forgetting anything, so a failure mid-loop is
    -- still recoverable on the next conversation.
    npc:set_value(T.NPC_VAR, table.concat(stash, ";"))
    for _, sid in ipairs(ids) do km:forget_spell(sid) end
  end

  function T.on_dialogue_start(params)
    local ok, err = pcall(function()
      local npc, you = params.npc, gapi.get_avatar()
      if not (npc and you) then return end
      restore(npc)
      hide(npc, you)
    end)
    if not ok then gdebug.log_error("MoM-BN teach_gate (start): " .. tostring(err)) end
  end

  function T.on_dialogue_option(params)
    if params.next_topic ~= "TALK_TRAIN" then return end
    local npc = params.npc
    if not npc then return end
    local s = npc:get_value(T.NPC_VAR)
    if s and s ~= "" then
      gapi.add_msg(MsgType.info,
        "Some of what this psion knows has no foothold in your mind.  A teacher can widen a path you already walk, not open a new one.")
    end
  end

  function T.on_dialogue_end(params)
    local ok, err = pcall(function()
      if params.npc then restore(params.npc) end
    end)
    if not ok then gdebug.log_error("MoM-BN teach_gate (end): " .. tostring(err)) end
  end
end
