-- mom_mosaic: the PATIENT MOSAIC personality editor (2026-12-10).  HAND-AUTHORED
-- except the OPTIONS table, which tools/mosaic_data.py writes from gen_eoc.lua.
--
-- Deliberate divergence from DDA (user decision 2026-12-10).  DDA: the 0 h
-- recipe "enact the PATIENT MOSAIC process" opens a menu, ONE edit is picked,
-- a trance runs (8 h - 135 s per summed Telepath level, min 30 min), then the
-- edit applies and a side effect is rolled.  One edit per trance.
-- Here: the menu queues ANY number of edits (adds and removals), one trance of
-- the same flat length applies them all, and ONE side-effect roll follows.
--
-- Flow: recipe -> M EOC_TELEPATHIC_MENTAL_ENGINEERING_SELECTOR (gate: Telepath
-- sum > 100) -> mosaic.open (this file) -> U.assign_activity with
-- data.picks = "n,n,..." -> on_finish (mom_u, completion only) -> M
-- ACT_PSI_TELEPATH_MENTAL_ENGINEERING_FINISH -> APPLY per pick + SIDE_EFFECTS.
-- Each option keeps its DDA eligibility gate (C[option] against your CURRENT
-- traits), and options in each other's `x` list can't share a trance.
return function(mod)
  local P = {}
  mod.mosaic = P
  local U, V = mod.u, mod.vars
  local PREFIX = "EOC_TELEPATH_MENTAL_ENGINEERING_"
  local ACT = "ACT_PSI_TELEPATH_ADJUSTING_MENTALITY"

  -- GENERATED from gen_eoc.lua by mosaic_data.py (2026-12-10): option EOC ->
  --   n = its mentality_picked number (the FINISH switch branch),
  --   x = options that can't share a trance with it (they touch the same
  --       trait, one gates on a trait the other changes, or BN marks the
  --       traits they add as mutually exclusive).
  local OPTIONS = {
    ['UNCARING_01'] = { n = 1, x = { 'NUMB_01', 'NUMB_02', 'PACIFIST_02', 'UNCARING_02' } },
    ['UNCARING_02'] = { n = 2, x = { 'NUMB_01', 'UNCARING_01' } },
    ['PACIFIST_02'] = { n = 3, x = { 'NUMB_01', 'UNCARING_01' } },
    ['NUMB_01'] = { n = 4, x = { 'NUMB_02', 'PACIFIST_02', 'UNCARING_01', 'UNCARING_02' } },
    ['NUMB_02'] = { n = 5, x = { 'NUMB_01', 'UNCARING_01' } },
    ['NYCTOPHOBIA_02'] = { n = 6, x = {  } },
    ['VANITY_02'] = { n = 7, x = {  } },
    ['PICKYEATER_02'] = { n = 8, x = {  } },
    ['SOCIAL1_01'] = { n = 9, x = { 'ASOCIAL1_01', 'ASOCIAL1_02', 'ASOCIAL2_01', 'ASOCIAL2_02', 'SOCIAL1_02', 'SOCIAL2_01', 'SOCIAL2_02' } },
    ['SOCIAL1_02'] = { n = 10, x = { 'ASOCIAL1_01', 'SOCIAL1_01', 'SOCIAL2_01', 'SOCIAL2_02' } },
    ['SOCIAL2_01'] = { n = 11, x = { 'ASOCIAL1_01', 'ASOCIAL2_01', 'ASOCIAL2_02', 'SOCIAL1_01', 'SOCIAL1_02', 'SOCIAL2_02' } },
    ['SOCIAL2_02'] = { n = 12, x = { 'ASOCIAL1_01', 'ASOCIAL2_01', 'ASOCIAL2_02', 'SOCIAL1_01', 'SOCIAL1_02', 'SOCIAL2_01' } },
    ['ASOCIAL1_01'] = { n = 13, x = { 'ASOCIAL1_02', 'ASOCIAL2_01', 'ASOCIAL2_02', 'SOCIAL1_01', 'SOCIAL1_02', 'SOCIAL2_01', 'SOCIAL2_02' } },
    ['ASOCIAL1_02'] = { n = 14, x = { 'ASOCIAL1_01', 'ASOCIAL2_01', 'ASOCIAL2_02', 'SOCIAL1_01' } },
    ['ASOCIAL2_01'] = { n = 15, x = { 'ASOCIAL1_01', 'ASOCIAL1_02', 'ASOCIAL2_02', 'SOCIAL1_01', 'SOCIAL2_01', 'SOCIAL2_02' } },
    ['ASOCIAL2_02'] = { n = 16, x = { 'ASOCIAL1_01', 'ASOCIAL1_02', 'ASOCIAL2_01', 'SOCIAL1_01', 'SOCIAL2_01', 'SOCIAL2_02' } },
    ['HATES_WATER_02'] = { n = 17, x = { 'OUTDOORSMAN_01' } },
    ['OUTDOORSMAN_01'] = { n = 18, x = { 'HATES_WATER_02' } },
    ['BRAWLER_02'] = { n = 19, x = {  } },
    ['WAYFARER_02'] = { n = 20, x = {  } },
    ['NOMAD_02'] = { n = 21, x = { 'NOMAD2_02' } },
    ['NOMAD2_02'] = { n = 22, x = { 'NOMAD3_02', 'NOMAD_02' } },
    ['NOMAD3_02'] = { n = 23, x = { 'NOMAD2_02' } },
    ['SQUEAMISH_02'] = { n = 24, x = {  } },
    ['PROF_DICEMASTER_01'] = { n = 25, x = {  } },
    ['PYROMANIA_01'] = { n = 26, x = { 'PYROMANIA_02' } },
    ['PYROMANIA_02'] = { n = 27, x = { 'PYROMANIA_01' } },
    ['TRUTHTELLER_02'] = { n = 28, x = { 'LIAR_01' } },
    ['LIAR_01'] = { n = 29, x = { 'TRUTHTELLER_02' } },
    ['VEGAN_02'] = { n = 31, x = { 'CANNIBAL_01', 'STRICT_HUMANITARIAN_01' } },
    ['STRICT_HUMANITARIAN_01'] = { n = 32, x = { 'CANNIBAL_01', 'CANNIBAL_02', 'STRICT_HUMANITARIAN_02', 'VEGAN_02' } },
    ['STRICT_HUMANITARIAN_02'] = { n = 33, x = { 'CANNIBAL_01', 'STRICT_HUMANITARIAN_01' } },
    ['CANNIBAL_01'] = { n = 34, x = { 'CANNIBAL_02', 'STRICT_HUMANITARIAN_01', 'STRICT_HUMANITARIAN_02', 'VEGAN_02' } },
    ['CANNIBAL_02'] = { n = 35, x = { 'CANNIBAL_01', 'STRICT_HUMANITARIAN_01' } },
    ['MOODSWINGS_02'] = { n = 36, x = {  } },
    ['SAVANT_01'] = { n = 37, x = { 'SAVANT_02' } },
    ['SAVANT_02'] = { n = 38, x = { 'SAVANT_01' } },
    ['HOARDER_02'] = { n = 39, x = {  } },
    ['SCHIZOPHRENIC_02'] = { n = 40, x = {  } },
    ['SLOWREADER_02'] = { n = 41, x = { 'FASTREADER_01' } },
    ['FASTREADER_01'] = { n = 42, x = { 'SLOWREADER_02' } },
    ['ADDICTIVE_02'] = { n = 43, x = { 'NONADDICTIVE_01' } },
    ['NONADDICTIVE_01'] = { n = 44, x = { 'ADDICTIVE_02' } },
    ['FORGETFUL_02'] = { n = 45, x = { 'GOODMEMORY_01' } },
    ['GOODMEMORY_01'] = { n = 46, x = { 'FORGETFUL_02' } },
    ['PROJUNK_01'] = { n = 47, x = { 'PROJUNK_02' } },
    ['PROJUNK_02'] = { n = 48, x = { 'PROJUNK_01' } },
    ['HATES_BOOKS_02'] = { n = 49, x = { 'LOVES_BOOKS_01' } },
    ['LOVES_BOOKS_01'] = { n = 50, x = { 'HATES_BOOKS_02' } },
    ['SLOWLEARNER_02'] = { n = 51, x = { 'FASTLEARNER_01' } },
    ['FASTLEARNER_01'] = { n = 52, x = { 'SLOWLEARNER_02' } },
    ['DISORGANIZED_02'] = { n = 53, x = { 'PACKMULE_01' } },
    ['PACKMULE_01'] = { n = 54, x = { 'DISORGANIZED_02' } },
    ['BADTEMPER_02'] = { n = 55, x = { 'OPTIMISTIC_01' } },
    ['OPTIMISTIC_01'] = { n = 56, x = { 'BADTEMPER_02', 'SEASONAL_AFFECTIVE_02' } },
    ['SEASONAL_AFFECTIVE_02'] = { n = 57, x = { 'OPTIMISTIC_01' } },
    ['UNOBSERVANT_02'] = { n = 58, x = { 'EAGLEEYED_01' } },
    ['EAGLEEYED_01'] = { n = 59, x = { 'UNOBSERVANT_02' } },
    ['MASOCHIST_01'] = { n = 60, x = { 'MASOCHIST_02' } },
    ['MASOCHIST_02'] = { n = 61, x = { 'MASOCHIST_01' } },
    ['SPIRITUAL_01'] = { n = 62, x = { 'SPIRITUAL_02' } },
    ['SPIRITUAL_02'] = { n = 63, x = { 'SPIRITUAL_01' } },
    ['TABLEMANNERS_02'] = { n = 64, x = {  } },
    ['INATTENTIVE_02'] = { n = 65, x = {  } },
  }

  local function duration(you)
    local sum = U.spell_level_sum(you, "TELEPATH")
    return 28800 - U.clamp(sum * 135, 0, 27000)
  end

  local function how_long(secs)
    if secs < 5400 then return "about " .. math.floor(secs / 60 + 0.5) .. " minutes" end
    return string.format("about %.1f hours", secs / 3600)
  end

  -- ids/names/descs: the DDA option lists, passed through from the selector.
  function P.open(you, npc, ctx, ids, names, descs)
    if not U.is_avatar(you) then return false end
    local C = mod.eoc_conds or {}
    -- Options you qualify for now, in DDA order.
    local opts = {}
    for i, id in ipairs(ids) do
      local key = id:sub(#PREFIX + 1)
      local o = OPTIONS[key]
      if o and id:sub(1, #PREFIX) == PREFIX then
        local ok, yes = pcall(C[id] or function() return false end, you, npc, ctx)
        if ok and yes then
          opts[#opts + 1] = { key = key, n = o.n, x = o.x, name = names[i], desc = descs[i] }
        end
      end
    end
    if #opts == 0 then
      U.msg(you, "You search your mind for something to change, but nothing you could reach is worth the risk right now.", MsgType.info, ctx)
      return false
    end
    local by_key = {}
    for _, o in ipairs(opts) do by_key[o.key] = o end
    local queued = {}            -- key -> true
    local secs = duration(you)

    while true do
      local count, qnames = 0, {}
      for _, o in ipairs(opts) do
        if queued[o.key] then count = count + 1; qnames[#qnames + 1] = "  " .. o.name end
      end
      local ui = UiList.new()
      ui:title("PATIENT MOSAIC: " .. count .. (count == 1 and " change" or " changes") .. " queued")
      ui:desc_enabled(true)
      ui:add_w_desc(1, "Begin the process (" .. how_long(secs) .. ")",
        count == 0 and "Choose at least one change first.  The trance takes the same time however many you make."
          or ("Sink into the trance and make these changes:\n" .. table.concat(qnames, "\n")
              .. "\n\nInterrupting the trance leaves your mind as it was."))
      ui:add_w_desc(2, "Leave your mind as it is", "Do something else.")
      local blocked = {}
      for i, o in ipairs(opts) do
        local by
        if not queued[o.key] then
          for _, k in ipairs(o.x) do
            if queued[k] and by_key[k] then by = by_key[k].name; break end
          end
        end
        blocked[i] = by
        local label = (queued[o.key] and "[x] " or (by and "[-] " or "[ ] ")) .. o.name
        local desc = o.desc or ""
        if by then desc = "Can't be done in the same trance as \"" .. by .. "\".\n\n" .. desc end
        ui:add_w_desc(i + 2, label, desc)
      end
      if count == 0 then ui.entries[1].enable = false end
      for i in pairs(blocked) do ui.entries[i + 2].enable = false end
      local r = ui:query()
      if not r or r < 1 or r == 2 then
        U.msg(you, "You let your mind settle, unchanged.", MsgType.info, ctx)
        return false
      elseif r == 1 then
        local picks = {}
        for _, o in ipairs(opts) do
          if queued[o.key] then picks[#picks + 1] = tostring(o.n) end
        end
        if #picks == 0 then return false end
        mod.eoc["EOC_TELEPATH_MENTAL_ENGINEERING_MESSAGE"](you, npc, ctx)
        V.uset(you, "mentality_picked", tonumber(picks[1]))
        U.assign_activity(you, ACT, secs, { picks = table.concat(picks, ",") })
        return true
      else
        local o = opts[r - 2]
        if o and not blocked[r - 2] then queued[o.key] = not queued[o.key] or nil end
      end
    end
  end

  return P
end
