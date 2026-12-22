-- mom_contemplation: hand out "contemplation: <power>" recipes (2026-12-22).
-- HAND-AUTHORED.
--
-- Upstream taught each practice recipe from its own per-power EOC.  Two things
-- broke that here.  Auto-learn grants powers directly and strips the
-- _LEARNING_ EOCs that carried many of the learn_recipe calls, so ten recipes
-- (Megakinesis, Reality Tear, Dilated Gateway, ...) had no live teacher, and the
-- rest only appeared after the next save load.  And the vitakinesis powers moved
-- into Biokinesis still checked for the VITAKINETIC trait nobody can have.
--
-- So teach by one rule instead: if you know the power, you know its recipe.
-- The recipe -> power link is read from the <u_spell_level:X> tag every
-- contemplation description carries (gen_recipe_eoc `desc`), so a new recipe
-- needs no entry here.
return function(mod)
  local K = {}
  mod.contemplation = K

  local by_spell = {}      -- spell id -> list of recipe idents
  for ident, desc in pairs(mod.recipe_eoc.desc) do
    local spell = ident:sub(1, 9) == "practice_"
      and desc:match("<u_spell_level:([%w_]+)>")
    if spell then
      local list = by_spell[spell] or {}
      list[#list + 1] = ident
      by_spell[spell] = list
    end
  end

  local function guarded(what, fn)
    local ok, err = pcall(fn)
    if not ok then
      gdebug.log_error("MoM-BN: contemplation " .. what .. ": " .. tostring(err))
    end
  end

  -- Called from U.set_spell_level the moment the avatar gains a power.
  function K.teach_spell(you, spell)
    local list = by_spell[spell]
    if not list then return end
    guarded("teach " .. spell, function()
      for _, ident in ipairs(list) do you:learn_recipe(RecipeId.new(ident)) end
    end)
  end

  -- Catch-up for powers gained elsewhere (older saves, NPC teaching).
  function K.teach_known(you)
    if not you then return end
    guarded("catch-up", function()
      local km = you:get_magic()
      for spell in pairs(by_spell) do
        if km:knows_spell(SpellTypeId.new(spell)) then K.teach_spell(you, spell) end
      end
    end)
  end

  mod.recurring["MOM_CONTEMPLATION_CATCHUP"] = {
    min_turns = 1800, max_turns = 3600,
    fn = K.teach_known,
  }
end
