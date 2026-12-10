-- mom_mission_fail: lets you report a FAILED mission to its giver (2026-11-22).
-- HAND-AUTHORED.
--
-- BN bug: data/json/npcs/TALK_COMMON_MISSION.json gates "I'm sorry...  I failed."
-- (and the matching lie) on the condition "mission_failed", but BN's condition
-- parser never implemented it (game/condition.cpp: unknown simple strings fall
-- through to `return false`).  A failed mission therefore stays assigned to its
-- giver forever with only "Not yet." / "I'll get back to it" on offer, and its
-- followup (talk_function::clear_mission) is never queued.  User report: a
-- Green Pin recruit died on the way and Wren had nothing but never-mind lines.
--
-- Fix: on_dialogue_start runs before any responses are built.  If the player
-- has a failed mission from this NPC that hasn't been reported yet, set npc var
-- npctalk_var_mom_mission_failed = "yes"; npcs/mission_failure_report.json adds
-- an "I failed" response to TALK_MISSION_INQUIRE gated on that var.  Choosing
-- any route into TALK_MISSION_FAILURE (whose reply runs clear_mission) marks
-- one of this giver's failed missions reported (avatar var, uid list).
--
-- Lua can't see npc chatbins, so "unreported" is tracked by uid.  No migration
-- is needed: no failed mission could ever be reported before this fix.
return function(mod)
  local V = mod.vars
  local F = {}
  mod.mission_fail = F

  F.NPC_VAR = "npctalk_var_mom_mission_failed"
  F.REPORTED = "reported_failed_missions"     -- comma list of mission uids

  local function reported_set(you)
    local set = {}
    for uid in string.gmatch(V.ustr(you, F.REPORTED) or "", "%d+") do
      set[tonumber(uid)] = true
    end
    return set
  end

  -- Failed missions given by `npc` that the player hasn't reported, oldest first.
  local function unreported(you, npc)
    local out, done = {}, reported_set(you)
    local nid = npc:getID():get_value()
    for _, m in ipairs(you:get_failed_missions()) do
      local uid = m:get_id()
      if not done[uid] and m:get_npc_id():get_value() == nid then
        out[#out + 1] = uid
      end
    end
    table.sort(out)
    return out
  end
  F._unreported = unreported

  local function refresh(you, npc)
    if #unreported(you, npc) > 0 then
      npc:set_value(F.NPC_VAR, "yes")
    else
      npc:remove_value(F.NPC_VAR)
    end
  end

  function F.on_dialogue_start(params)
    local ok, err = pcall(function()
      local npc, you = params.npc, gapi.get_avatar()
      if npc and you then refresh(you, npc) end
    end)
    if not ok then gdebug.log_error("MoM-BN mission_fail (start): " .. tostring(err)) end
  end

  function F.on_dialogue_option(params)
    if params.next_topic ~= "TALK_MISSION_FAILURE" then return end
    local ok, err = pcall(function()
      local npc, you = params.npc, gapi.get_avatar()
      if not (npc and you) then return end
      local list = unreported(you, npc)
      if #list == 0 then return end
      local cur = V.ustr(you, F.REPORTED) or ""
      V.usets(you, F.REPORTED, (cur == "" and "" or cur .. ",") .. tostring(list[1]))
      refresh(you, npc)
    end)
    if not ok then gdebug.log_error("MoM-BN mission_fail (option): " .. tostring(err)) end
  end
end
