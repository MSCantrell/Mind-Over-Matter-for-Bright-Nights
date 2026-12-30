-- mom_crystal_guns: the atmospheric discharge device (cyan, Lightning Strike)
-- and the kinetic displacement device (yellow, Force Shove).  2026-12-30, user
-- design.  HAND-AUTHORED.
--
--   * Built like the paired aperture device: the shot does nothing by itself.
--     Its ammo effect drops an invisible mark where the projectile stopped, and
--     on_shoot acts on that tile.  So a wild shot strikes (or grabs) whatever is
--     where it landed, not what you aimed at.
--   * Anyone can fire them, so their strength is fixed and ignores your powers,
--     Int and Nether Attunement.
--   * Lightning is the spell mom_discharge_strike (items/crystal_guns.json).
--   * The throw is Force Shove's own code (mod.tk_throw in mom_eoc.lua), with
--     its direction prompt: 8 ways, up, down, '.' pulls.  NPCs throw straight away from them.
return function(mod)
  local G = {}
  mod.crystal_guns = G
  local U = mod.u
  G.LIGHTNING = "atmospheric_discharge_device"
  G.THROWER = "kinetic_displacement_device"
  G.STRIKE = "mom_discharge_strike"
  G.THROW_POWER = 15 * 25          -- Force Shove: level 15 x its strength, Int 10

  local function tr(s) return locale.gettext(s) end

  function G.strike(shooter, p)
    U.cast_spell(shooter, G.STRIKE, 0, p)
  end

  function G.throw(shooter, p)
    local c = gapi.get_creature_at(p)
    if c then
      -- get_creature_at hands back a bare Creature
      if c:is_monster() then c = c:as_monster()
      elseif U.is_avatar(c) then c = gapi.get_avatar()
      else c = c:as_npc() or c end
    end
    local at = shooter:get_pos_ms()
    if not c or (p.x == at.x and p.y == at.y and p.z == at.z) then
      if U.is_avatar(shooter) then
        U.msg(shooter, tr("The shot takes hold of nothing."), MsgType.neutral, nil)
      end
      return
    end
    mod.tk_throw(c, shooter, {}, "telekinetic_push", nil, G.THROW_POWER)
  end

  function G.fired(params)
    local gun, shooter = params.gun, params.shooter
    if not (gun and shooter) then return end
    local id = gun:get_type():str()
    if id ~= G.LIGHTNING and id ~= G.THROWER then return end
    local p = mod.portal_gun.landing_mark(shooter, params.target_pos)
    if not p then return end
    if id == G.LIGHTNING then G.strike(shooter, p) else G.throw(shooter, p) end
  end

  local warned = false
  local on_shoot = mod.on_shoot
  function mod.on_shoot(params)
    if on_shoot then on_shoot(params) end
    local ok, err = pcall(G.fired, params)
    if not ok and not warned then
      warned = true
      gdebug.log_error("MoM-BN crystal guns: " .. tostring(err))
    end
  end
end
