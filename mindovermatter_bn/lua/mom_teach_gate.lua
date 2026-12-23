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
-- on the training list, so for the length of the conversation the PLAYER gets
-- a hidden trait MOM_TEACH_BLOCK_<SCHOOL> (mutations/teach_gate.json) for each
-- school they lack.  It only "cancels" that school, which makes the school's
-- spells fail can_learn_spell.  BN reads the class off the spell itself, so
-- new spells need no entry here.
--
-- Until 2026-12-22-G this hid the spells instead, by making the NPC forget
-- them and relearn them afterwards.  BN's forget_spell prints "All knowledge
-- of X leaves you." whoever forgets, so it looked like the player's loss.
-- An NPC var (NPC_VAR) held the hidden spells; restore() still reads one left
-- behind by an older version.
return function(mod)
  local T = {}
  mod.teach_gate = T

  T.NPC_VAR = "mom_teach_hidden"   -- "spell_id:level:xp;..." (older versions)
  T.SCHOOLS = { "BIOKINETIC", "CLAIRSENTIENT", "ELECTROKINETIC", "PHOTOKINETIC",
                "PSYCHIC_KNACK", "PYROKINETIC", "TELEKINETIC", "TELEPATH", "TELEPORTER" }

  local function branch(id) return MutationBranchId.new(id) end
  local function block_of(school) return branch("MOM_TEACH_BLOCK_" .. school) end

  -- Give back whatever an older version's conversation hid.
  local function restore(npc)
    local s = npc:get_value(T.NPC_VAR)
    if not s or s == "" then return end
    npc:remove_value(T.NPC_VAR)
    local km = npc:get_magic()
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

  local function unblock(you)
    for _, school in ipairs(T.SCHOOLS) do
      local b = block_of(school)
      if you:has_trait(b) then you:unset_mutation(b) end
    end
  end

  local function block(you)
    for _, school in ipairs(T.SCHOOLS) do
      if not you:has_trait(branch(school)) then you:set_mutation(block_of(school)) end
    end
  end

  function T.on_dialogue_start(params)
    local ok, err = pcall(function()
      local npc, you = params.npc, gapi.get_avatar()
      if not (npc and you) then return end
      restore(npc)
      unblock(you)
      if npc:get_magic():knows_spell() then block(you) end
    end)
    if not ok then gdebug.log_error("MoM-BN teach_gate (start): " .. tostring(err)) end
  end

  function T.on_dialogue_option(params)
    if params.next_topic ~= "TALK_TRAIN" then return end
    local npc, you = params.npc, gapi.get_avatar()
    if not (npc and you) then return end
    local mine = you:get_magic()
    for _, sid in ipairs(npc:get_magic():spells()) do
      if not mine:can_learn_spell(you, sid) then
        gapi.add_msg(MsgType.info,
          "Some of what this psion knows has no foothold in your mind.  A teacher can widen a path you already walk, not open a new one.")
        return
      end
    end
  end

  function T.on_dialogue_end(_params)
    local ok, err = pcall(function()
      local you = gapi.get_avatar()
      if you then unblock(you) end
    end)
    if not ok then gdebug.log_error("MoM-BN teach_gate (end): " .. tostring(err)) end
  end

  -- The blocks last only as long as a conversation; clear any that outlived one.
  local prev_load = mod.on_game_load
  function mod.on_game_load(...)
    local r
    if prev_load then r = prev_load(...) end
    T.on_dialogue_end()
    return r
  end
end
