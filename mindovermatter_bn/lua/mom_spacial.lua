-- mom_spacial: Spacial Recalibration's "instinctively teleport" (2026-12-18).
-- HAND-AUTHORED.
--
-- Upstream TELEPORTER_PROTECT carries an EVASION enchantment (a flat chance to
-- auto-dodge) that BN can't express: effect dodge_mod is monster-only, Lua has
-- no dodge-bonus setter and no hook can cancel a hit.  User design instead
-- (2026-12-18), after the Teleporter flavor text ("I accidentally blinked away
-- to a safe place"):
--
--   * When a single hit takes more than 25% of a limb's max HP, 25% chance to
--     blink away.
--   * Destination: somewhere you've already been, within 150 tiles, with no
--     hostiles within 15 tiles of it.  If no such place, the FARTHEST place
--     you've been (within 150), hostiles or not.
--
-- "Places you've been" = a breadcrumb trail: an absolute position is recorded
-- whenever you stand 8+ tiles from every crumb already kept (newest 120 kept,
-- persisted in a character var so it survives save/load).
--
-- Hostiles can only be checked inside the loaded reality bubble, so a far
-- crumb outside it is never "known safe" -- it is only reached by the
-- farthest-place fallback.
--
-- Timing: melee hits are judged per blow in on_creature_melee_attacked, but the
-- blink itself waits for the end-of-turn tick (after monsters move) -- moving
-- the avatar / reloading the map in the middle of a monster's attack could
-- leave the monster loop holding stale pointers.  Other damage (shots,
-- explosions, falls) is judged once per turn on the tick, as total limb loss
-- since the last check.
return function(mod)
  local U = mod.u
  local V = mod.vars

  local S = {}
  mod.spacial = S

  S.TRAIT = "TELEPORTER_PROTECT"
  S.HIT_FRACTION = 0.25     -- a hit over 25% of the limb's max HP
  S.CHANCE = 25             -- percent
  S.RANGE = 150             -- tiles (horizontal)
  S.SAFE_RADIUS = 15        -- no hostiles within this of the destination
  S.CRUMB_SPACING = 8
  S.MAX_CRUMBS = 120
  S.VAR = "spacial_trail"   -- "x,y,z;x,y,z;..." absolute ms

  local crumbs = nil        -- loaded lazily from the char var
  local snapshot = nil      -- per-limb HP after the last check
  local pending = false     -- a melee blow earned a roll this turn
  local tid = nil

  local function has_trait(you)
    tid = tid or MutationBranchId.new(S.TRAIT)
    return you:has_trait(tid)
  end

  local function blocked(you)
    return U.has_creature_flag(you, "NO_PSIONICS")
        or U.has_creature_flag(you, "TELEPORT_LOCK")
        or U.has_creature_flag(you, "DIMENSIONAL_ANCHOR")
        or U.has_item_flag(you, "DIMENSIONAL_ANCHOR")
        or U.psi_dampened(you)
  end

  -- ---- breadcrumb trail ----------------------------------------------------
  local function load_trail(you)
    crumbs = {}
    local s = V.ustr(you, S.VAR)
    for x, y, z in tostring(s):gmatch("(-?%d+),(-?%d+),(-?%d+)") do
      crumbs[#crumbs + 1] = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
    end
  end

  local function save_trail(you)
    local parts = {}
    for i, c in ipairs(crumbs) do parts[i] = c.x .. "," .. c.y .. "," .. c.z end
    V.usets(you, S.VAR, table.concat(parts, ";"))
  end

  local function hdist(a, b)
    return math.max(math.abs(a.x - b.x), math.abs(a.y - b.y))
  end

  local function record_crumb(you)
    if not crumbs then load_trail(you) end
    local a = gapi.bub_to_abs(you:get_pos_ms())
    local here = { x = a.x, y = a.y, z = a.z }
    for _, c in ipairs(crumbs) do
      if c.z == here.z and hdist(c, here) < S.CRUMB_SPACING then return end
    end
    crumbs[#crumbs + 1] = here
    while #crumbs > S.MAX_CRUMBS do table.remove(crumbs, 1) end
    save_trail(you)
  end

  -- ---- hard-hit detection --------------------------------------------------
  local function read_hp(you)
    local hp = {}
    for i, bp in ipairs(you:get_all_body_parts(true)) do
      hp[i] = { cur = you:get_part_hp_cur(bp), max = you:get_part_hp_max(bp) }
    end
    return hp
  end

  -- true if any limb lost more than HIT_FRACTION of its max since the
  -- snapshot; always refreshes the snapshot.
  local function hit_hard(you)
    local now = read_hp(you)
    local prev = snapshot
    snapshot = now
    if not prev or #prev ~= #now then return false end
    for i, p in ipairs(now) do
      local lost = prev[i].cur - p.cur
      if p.max > 0 and lost > p.max * S.HIT_FRACTION then return true end
    end
    return false
  end

  -- ---- destination ---------------------------------------------------------
  local function in_bubble(map, p)
    local size = map:get_map_size()
    return p.x >= 0 and p.y >= 0 and p.x < size and p.y < size
  end

  local function open_tile(map, p)
    local ok, res = pcall(function()
      return map:get_ter_at(p):obj():get_movecost() > 0 and not gapi.get_creature_at(p)
    end)
    return ok and res
  end

  local function hostile_positions(you)
    local list = {}
    for _, mon in ipairs(gapi.get_all_monsters()) do
      pcall(function()
        if mon:get_hp() > 0 and mon:attitude_to(you) == Attitude.Hostile then
          list[#list + 1] = mon:get_pos_ms()
        end
      end)
    end
    for _, guy in ipairs(gapi.get_all_npcs()) do
      pcall(function()
        if guy:get_hp() > 0 and guy:attitude_to(you) == Attitude.Hostile then
          list[#list + 1] = guy:get_pos_ms()
        end
      end)
    end
    return list
  end

  local function pick_destination(you)
    if not crumbs then load_trail(you) end
    local map = gapi.get_map()
    local here = gapi.bub_to_abs(you:get_pos_ms())
    local hostiles = hostile_positions(you)
    local safe, far = {}, {}
    for _, c in ipairs(crumbs) do
      local d = hdist(c, here)
      if d >= 2 and d <= S.RANGE then
        local abs = coords.tripoint_abs_ms(c.x, c.y, c.z)
        local bub = gapi.abs_to_bub(abs)
        local loaded = in_bubble(map, bub)
        if not loaded or open_tile(map, bub) then
          far[#far + 1] = { abs = abs, d = d }
          if loaded then
            local clear = true
            for _, h in ipairs(hostiles) do
              if U.dist(h, bub) <= S.SAFE_RADIUS then clear = false; break end
            end
            if clear then safe[#safe + 1] = abs end
          end
        end
      end
    end
    if #safe > 0 then return safe[gapi.rng(1, #safe)], true end
    if #far == 0 then return nil end
    table.sort(far, function(a, b) return a.d > b.d end)
    return far[1].abs, false
  end

  local function blink(you)
    local dest, safe = pick_destination(you)
    if not dest then return end
    if U.place_avatar_at_abs(you, dest) then
      if safe then
        U.msg(you, "The blow lands and something in you flinches sideways through space.  "
          .. "You're somewhere you've been before, and nothing here is hunting you.", MsgType.good)
      else
        U.msg(you, "The blow lands and something in you flinches sideways through space, "
          .. "as far as it can reach, to somewhere you've been before.", MsgType.mixed)
      end
      gdebug.log_info("MoM-BN: Spacial Recalibration blink (safe=" .. tostring(safe) .. ")")
    end
  end

  local function eligible(you)
    return you and has_trait(you) and not blocked(you)
  end

  -- ---- hooks ---------------------------------------------------------------
  -- melee: judge each blow on the avatar as it lands
  local inner_melee = mod.on_melee_attacked
  function mod.on_melee_attacked(params)
    local r
    if inner_melee then r = inner_melee(params) end
    local ok, err = pcall(function()
      if not (params and params.success) then return end
      local you = gapi.get_avatar()
      if not eligible(you) or pending then return end
      local victim = params.target
      if not victim then return end
      local yp, vp = you:get_pos_ms(), victim:get_pos_ms()
      if yp.x ~= vp.x or yp.y ~= vp.y or yp.z ~= vp.z then return end
      if hit_hard(you) and gapi.rng(1, 100) <= S.CHANCE then pending = true end
    end)
    if not ok then gdebug.log_error("MoM-BN: spacial melee: " .. tostring(err)) end
    return r
  end

  -- end of turn: other damage, the deferred blink, the trail
  local inner_tick = mod.on_every_x
  function mod.on_every_x(...)
    local ok_inner, err_inner = pcall(inner_tick, ...)
    local ok, err = pcall(function()
      local you = gapi.get_avatar()
      if not you then return end
      if eligible(you) then
        local roll = pending
        if not roll and hit_hard(you) and gapi.rng(1, 100) <= S.CHANCE then roll = true end
        pending = false
        if roll then blink(you) end
        snapshot = read_hp(you)
      else
        pending = false
        snapshot = nil
      end
      record_crumb(you)
    end)
    if not ok then gdebug.log_error("MoM-BN: spacial tick: " .. tostring(err)) end
    if not ok_inner then error(err_inner, 0) end
  end

  -- a save loaded (or a new game started) mid-session must not inherit the
  -- last character's trail
  local inner_load = mod.on_game_load
  function mod.on_game_load(...)
    crumbs, snapshot, pending = nil, nil, false
    if inner_load then return inner_load(...) end
  end
  local inner_start = mod.on_game_started
  function mod.on_game_started(...)
    crumbs, snapshot, pending = nil, nil, false
    if inner_start then return inner_start(...) end
  end

  return S
end
