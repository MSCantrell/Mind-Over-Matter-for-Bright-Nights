-- mom_portal_gun: the paired aperture device (2026-12-30, user design).
-- HAND-AUTHORED.  A battery rifle around a blue crystal, built after the remote
-- noetic interference device.  Its two gun modes are "blue" and "orange": each
-- shot opens that color's portal where it lands.  Whoever stands on one portal
-- goes to the other.  (It began as the never-released power Twin Doors.)
--
--   * The shot does no damage.  Its ammo effect MOM_APERTURE_SHOT drops the
--     invisible field fd_mom_aperture_mark on the tile where the projectile
--     really stopped; on_shoot (which only knows where you aimed) finds it.
--     The engine keeps the gun mode in item var "item::mode".
--   * Once a turn whoever is on a portal goes through.  A fast monster could
--     cross the tile inside one turn, so on_monster_try_move won't let anything
--     walk off a portal it hasn't been through; the player's step onto one ends
--     their turn instead.
--   * Arrivals carry mom_aperture_arrived (5 turns, renewed while they stand on
--     the exit), or they'd be sent straight back.
--   * Items land on a random open tile BESIDE the other portal, never on it, so
--     both directions work and nothing bounces (user's rule).
--   * The portals are plain fields repainted every turn with a short half-life,
--     so nothing can be left behind on a map that isn't loaded.
--   * Positions are kept in absolute coordinates on the player.  A portal closes
--     when you stop carrying the device or get too far from it.
return function(mod)
  local D = {}
  mod.portal_gun = D
  local U, V = mod.u, mod.vars
  D.GUN = "paired_aperture_device"
  D.MAX_DIST = 60
  D.SHOT_RADIUS = 30
  local ARRIVED = EffectTypeId.new("mom_aperture_arrived")
  local MARK = FieldTypeId.new("fd_mom_aperture_mark"):int_id()
  local BLUE, ORANGE = 1, 2
  D.MODES = { DEFAULT = BLUE, ORANGE = ORANGE }
  local VARS = { "mom_aperture_blue", "mom_aperture_orange" }
  local FIELDS = { FieldTypeId.new("fd_mom_aperture_blue"):int_id(),
                   FieldTypeId.new("fd_mom_aperture_orange"):int_id() }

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
      gdebug.log_error("MoM-BN portal gun " .. what .. ": " .. tostring(r))
    end
  end
  local function same(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end
  local function dist3(a, b)
    return math.max(math.abs(a.x - b.x), math.abs(a.y - b.y), math.abs(a.z - b.z))
  end

  -- ------------------------------------------------------------------ places
  local function in_map(p)
    local size = gapi.get_map():get_map_size()
    return p.x >= 1 and p.y >= 1 and p.x < size - 1 and p.y < size - 1 and p.z >= -10 and p.z <= 10
  end

  -- Portal i's tile on the loaded map, or nil when it's off it (or not open).  Worked out afresh
  -- every time: moving the player can shift the map.
  function D.at(you, i)
    local x, y, z = tostring(V.ustr(you, VARS[i])):match("(-?%d+),(-?%d+),(-?%d+)")
    if not x then return nil end
    local p = gapi.abs_to_bub(coords.tripoint_abs_ms(math.tointeger(tonumber(x)),
      math.tointeger(tonumber(y)), math.tointeger(tonumber(z))))
    return in_map(p) and p or nil
  end

  function D.open_tile(p)
    local map = gapi.get_map()
    if not in_map(p) or map:has_vehicle_part_with_feature_at(p, "OBSTACLE", true)
        or map:has_vehicle_part_with_feature_at(p, "BOARDABLE", false) then return false end
    return map:get_ter_at(p):obj():get_movecost() > 0 and map:get_furn_at(p):obj():get_movecost() >= 0
  end

  local function paint(p, i)
    local map = gapi.get_map()
    if map:has_field_at(p, FIELDS[i]) then
      map:set_field_age_at(p, FIELDS[i], TimeDuration.from_turns(0), false)
    else
      map:add_field_at(p, FIELDS[i], 1, TimeDuration.from_turns(0))
    end
  end

  -- ----------------------------------------------------------- going through
  local function mark(c, turns)
    c:remove_effect(ARRIVED)                         -- adding twice would add up
    c:add_effect(ARRIVED, TimeDuration.from_turns(turns))
  end

  -- NOT TELESTOP: every Teleporter has it (TELEPORTER_PROTECT).  It wards off
  -- teleports by others; it kept the user's own Teleporter out (2026-12-30).
  function D.anchored(c)
    for _, f in ipairs({ "TELEPORT_IMMUNE", "DIMENSIONAL_ANCHOR", "TELEPORT_LOCK" }) do
      if U.has_creature_flag(c, f) then return true end
    end
    return not c:is_monster() and U.has_item_flag(c, "DIMENSIONAL_ANCHOR") == true
  end

  -- The exit itself, or a free tile beside it.
  function D.landing(p)
    if D.open_tile(p) and not gapi.get_creature_at(p) then return p end
    for r = 1, 2 do
      local free = {}
      for dx = -r, r do
        for dy = -r, r do
          local q = TripointBubMs.new(p.x + dx, p.y + dy, p.z)
          if math.max(math.abs(dx), math.abs(dy)) == r and D.open_tile(q)
              and not gapi.get_creature_at(q) then free[#free + 1] = q end
        end
      end
      if #free > 0 then return free[gapi.rng(1, #free)] end
    end
    return nil
  end

  -- `c` is standing on a portal; send it to the tile `to`.
  function D.pass(you, c, to)
    local me = U.is_avatar(c)
    if D.anchored(c) then
      if me then U.msg(you, tr("You feel a strange, inward force.  The portal won't take you."), MsgType.bad, nil) end
      return mark(c, 5)
    end
    if me and try(function() return you:is_mounted() end, false) then
      U.msg(you, tr("The portal won't take you and your mount together."), MsgType.bad, nil)
      return mark(c, 5)
    end
    local spot = D.landing(to)
    if not spot then return mark(c, 2) end           -- the far side is packed
    mark(c, 5)
    if me then
      U.msg(you, tr("You fall through one portal and out of the other."), MsgType.good, nil)
      gapi.place_player_local_at(spot)               -- falls, traps and all
      return
    end
    local name, before = c:disp_name(false, true), you:sees(c:get_pos_ms())
    c:set_pos_ms(spot)
    if before then
      U.msg(you, string.format(tr("%s drops through the portal."), name), MsgType.neutral, nil)
    elseif you:sees(spot) then
      U.msg(you, string.format(tr("%s tumbles out of the portal."), name), MsgType.warning, nil)
    end
  end

  -- Somewhere beside the portal at `to`, but never on a portal.
  function D.beside(to, other)
    local free = {}
    for dx = -1, 1 do
      for dy = -1, 1 do
        local q = TripointBubMs.new(to.x + dx, to.y + dy, to.z)
        if (dx ~= 0 or dy ~= 0) and not same(q, other) and D.open_tile(q) then free[#free + 1] = q end
      end
    end
    return free
  end

  function D.move_items(from, to)
    local map = gapi.get_map()
    if not map:has_items_at(from) then return 0 end
    local free = D.beside(to, from)
    if #free == 0 then return 0 end
    local n = 0
    for _, it in ipairs(map:get_items_at(from):items()) do
      if try(function() return it:get_type():obj().phase end, 1) ~= 2 then      -- not puddles
        local q = free[gapi.rng(1, #free)]
        while map:has_ter_flag_at("NO_FLOOR", q) and q.z > -10 do
          q = TripointBubMs.new(q.x, q.y, q.z - 1)
        end
        local d = map:detach_item_at(from, it)
        local left = d and map:add_item(q, d)
        if left then map:add_item(from, left) else n = n + 1 end                 -- no room there
      end
    end
    return n
  end

  -- ------------------------------------------------------ opening and closing
  local function is_open(you, i) return V.ustr(you, VARS[i]) ~= "" end
  -- D.any gates the turn tick, D.linked the movement hooks: both are free
  -- while no portals are open.
  D.any, D.linked = false, false
  local function refresh(you)
    local a, b = is_open(you, BLUE), is_open(you, ORANGE)
    D.any, D.linked = a or b, a and b
  end

  function D.close(you, i)
    if not is_open(you, i) then return end
    local p = D.at(you, i)
    if p then gapi.get_map():remove_field_at(p, FIELDS[i]) end
    V.usets(you, VARS[i], "")
    refresh(you)
  end

  function D.open(you, i, p)
    local other = 3 - i
    local o = D.at(you, other)
    if o and same(o, p) then D.close(you, other) end
    D.close(you, i)
    local abs = gapi.bub_to_abs(p)
    V.usets(you, VARS[i], abs.x .. "," .. abs.y .. "," .. abs.z)
    paint(p, i)
    refresh(you)
    if D.linked then
      U.msg(you, i == BLUE and tr("A blue portal opens.  Through it you can see the orange one's surroundings.")
        or tr("An orange portal opens.  Through it you can see the blue one's surroundings."), MsgType.good, nil)
    else
      U.msg(you, i == BLUE and tr("A blue portal opens.  It leads nowhere until there's an orange one.")
        or tr("An orange portal opens.  It leads nowhere until there's a blue one."), MsgType.good, nil)
    end
  end

  function D.tick(you)
    if not U.has_item(you, D.GUN) then
      D.close(you, BLUE)
      D.close(you, ORANGE)
      U.msg(you, tr("Without the device nearby, the portals wink out."), MsgType.bad, nil)
      return
    end
    local me = you:get_pos_ms()
    for i = 1, 2 do
      if is_open(you, i) then
        local p = D.at(you, i)
        if not p or dist3(p, me) > D.MAX_DIST then
          D.close(you, i)
          U.msg(you, i == BLUE and tr("You're too far from the blue portal.  It closes.")
            or tr("You're too far from the orange portal.  It closes."), MsgType.bad, nil)
        else
          paint(p, i)
        end
      end
    end
    if not D.linked then return end
    for i = 1, 2 do
      local from, to = D.at(you, i), D.at(you, 3 - i)  -- your own trip can shift the map
      if not from or not to then return end
      if D.move_items(from, to) > 0 and (you:sees(from) or you:sees(to)) then
        U.msg(you, tr("Things tumble through the portals."), MsgType.neutral, nil)
      end
      local c = gapi.get_creature_at(from)
      if c then
        -- get_creature_at hands back a bare Creature, without the Character calls
        if c:is_monster() then c = c:as_monster()
        elseif U.is_avatar(c) then c = you
        else c = c:as_npc() or c end
        if c:has_effect(ARRIVED) then mark(c, 3) else D.pass(you, c, to) end
      end
    end
  end

  -- ------------------------------------------------------------ preload hooks
  local function on_portal(you, p)
    for i = 1, 2 do
      local q = D.at(you, i)
      if q and same(p, q) then return true end
    end
    return false
  end

  -- false = it may not walk off: it's on a portal and hasn't been through.
  function D.on_monster_move(params)
    if not D.linked then return true end
    return guard("monster step", function()
      local mon, you = params.monster, gapi.get_avatar()
      if params.force or mon:has_effect(ARRIVED) or not on_portal(you, params.from) then return true end
      mon:set_moves(0)
      return false
    end) ~= false
  end

  function D.on_player_move(params)
    if not D.linked then return end
    guard("player step", function()
      local you = gapi.get_avatar()
      if on_portal(you, params.to) and not you:has_effect(ARRIVED) and you:get_moves() > 25 then
        you:set_moves(25)
      end
    end)
  end

  -- ---------------------------------------------------------------- the shot
  -- Where the projectile stopped.  Clears every mark; the one nearest to where
  -- you aimed wins, in case an older one is still fading.
  function D.landing_mark(you, target)
    local map, me = gapi.get_map(), you:get_pos_ms()
    local best, best_d
    for z = math.min(me.z, target.z), math.max(me.z, target.z) do
      for dx = -D.SHOT_RADIUS, D.SHOT_RADIUS do
        for dy = -D.SHOT_RADIUS, D.SHOT_RADIUS do
          local q = TripointBubMs.new(me.x + dx, me.y + dy, z)
          if in_map(q) and map:has_field_at(q, MARK) then
            map:remove_field_at(q, MARK)
            local d = dist3(q, target)
            if not best_d or d < best_d then best, best_d = q, d end
          end
        end
      end
    end
    return best
  end

  function D.fired(params)
    local gun, shooter = params.gun, params.shooter
    if not (gun and shooter and gun:get_type():str() == D.GUN and U.is_avatar(shooter)) then return end
    local you = gapi.get_avatar()
    local p = D.landing_mark(you, params.target_pos)
    if not p or not D.open_tile(p) then
      U.msg(you, tr("The shot fizzles.  A portal needs open floor, clear of furniture that blocks the way and of vehicles."),
        MsgType.bad, nil)
      return
    end
    D.open(you, D.MODES[gun:get_var_str("item::mode", "DEFAULT")] or BLUE, p)
  end

  local on_shoot = mod.on_shoot
  function mod.on_shoot(params)
    if on_shoot then on_shoot(params) end
    guard("shot", D.fired, params)
  end

  local on_turn = mod.on_every_x
  function mod.on_every_x(...)
    if on_turn then on_turn(...) end
    if D.any then
      local you = gapi.get_avatar()
      if you then guard("turn", D.tick, you) end
    end
  end

  local on_load = mod.on_game_load
  function mod.on_game_load(...)
    D.any, D.linked = false, false
    guard("load", function() refresh(gapi.get_avatar()) end)
    if on_load then return on_load(...) end
  end
end
