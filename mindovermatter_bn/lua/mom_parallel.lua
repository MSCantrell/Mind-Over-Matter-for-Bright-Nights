-- mom_parallel: Parallel Armament (2026-12-28, user design: Magneto's traincar
-- of guns).  HAND-AUTHORED Telekinetic concentration power.
--
-- Wield a gun, cast, tick off 1-8 more guns.  They float beside you, and every
-- time the wielded gun fires, so do they: when its bullet hits, theirs hit the
-- same creature; when it misses, they all miss.
--
-- HOW IT WORKS IN BN
--   * Lua can't fire a gun or see a bullet's roll.  It does get told when one
--     of your projectiles connects (on_creature_attacked_by_character) and when
--     the whole burst is over (on_shoot).  So hits are noted by POSITION as they
--     come in, and the floating guns' shots are worked out in on_shoot.  Never
--     keep the creature itself: it may be freed before the next shot.
--   * Floating guns stay in the inventory (so BN's own reload menu works on
--     them) with item vars weight = 0 and volume = 0, which override the real
--     ones.  Any earlier value is kept in mom_parallel_w / _v and put back.
--   * Damage is BN's gun_damage(): gun + ammo + ranged bonus - wear.  Lua can't
--     see gunmods, so their damage and a silencer's quiet are not counted.
--     Pellet counts aren't readable either: P.PELLETS is copied from the JSON.
return function(mod)
  local P = {}
  mod.parallel = P
  local U, m, util = mod.u, mod.math, mod.util or require("lua/mom_util")
  P.ID = "telekinetic_parallel_armament"
  P.EFFECT = "effect_telekinetic_parallel_armament"
  P.DIFFICULTY = 7
  local EID = EffectTypeId.new(P.EFFECT)
  local PICK, FLOAT, LEAD = "mom_parallel_pick", "mom_parallel", "mom_parallel_lead"
  local OLD = { weight = "mom_parallel_w", volume = "mom_parallel_v" }
  m.register_maintenance(P.EFFECT)

  -- { pellets, half the spread in degrees }; every BN and bundled-mod shell
  P.PELLETS = {
    ["120mm_usable_shot"] = { 25, 15 }, ["155mm_shot"] = { 25, 15 }, ["20ga_shot_arcana"] = { 5, 5 },
    ["20x66_flechette"] = { 10, 2 }, ["20x66_flechette_reloaded"] = { 10, 2 }, ["20x66_inc"] = { 5, 3 },
    ["20x66_shot"] = { 5, 3 }, ["20x66_shot_reloaded"] = { 5, 3 }, ["22_ratshot"] = { 10, 15 },
    ["40x46mm_flechette"] = { 15, 5 }, ["40x46mm_m576"] = { 10, 5 }, ["40x53mm_buckshot_m169"] = { 10, 5 },
    ["40x53mm_m1001"] = { 15, 5 }, ["410shot_000"] = { 5, 4 }, ["410shot_000_arcana"] = { 5, 4 },
    ["blun_flechette"] = { 10, 10 }, ["blun_shot"] = { 5, 10 }, ["blun_shot_arcana"] = { 6, 5 },
    ["bp_120mm_usable_shot"] = { 25, 15 }, ["bp_155mm_shot"] = { 25, 15 }, ["bp_410shot_000"] = { 5, 4 },
    ["bp_shot_00"] = { 5, 3 }, ["bp_shot_bird"] = { 10, 5 }, ["bp_shot_flechette"] = { 10, 2 },
    ["bp_shot_scrap"] = { 5, 6 }, ["cannon_canister_shot"] = { 10, 10 }, ["cannon_scrap_shot"] = { 10, 10 },
    ["flintlock_shot"] = { 5, 5 }, ["flintlock_shot_arcana"] = { 5, 5 }, ["lance_charge"] = { 5, 5 },
    ["lance_charge_shot"] = { 5, 4 }, ["reloaded_shot_00_arcana"] = { 5, 3 }, ["shot_00"] = { 5, 3 },
    ["shot_bird"] = { 10, 5 }, ["shot_flechette"] = { 10, 2 }, ["shot_paper_00"] = { 5, 5 },
    ["shot_paper_bird"] = { 10, 6 }, ["shot_scrap"] = { 5, 6 }, ["shotcanister_bearing"] = { 5, 5 },
    ["shotcanister_flechette"] = { 10, 5 }, ["shotcanister_pebble"] = { 5, 5 }, ["shotcanister_scrap"] = { 5, 5 },
  }

  local function tr(s) return locale.gettext(s) end
  local function try(fn, default)
    local ok, r = pcall(fn)
    if ok and r ~= nil then return r end
    return default
  end
  local function guard(what, fn, ...)
    local ok, r = pcall(fn, ...)
    if not ok then gdebug.log_error("MoM-BN parallel armament (" .. what .. "): " .. tostring(r)) end
    return ok and r or nil
  end
  local function rndf(a, b) return a + (b - a) * gapi.rng(0, 10000) / 10000 end
  local function strip(s) return (tostring(s):gsub("</?color[^>]*>", "")) end
  local function name_of(it) return strip(U.item_name(it)) end
  -- "M4A1", not "▁M4A1+4": no wear bar, no count of attachments
  function P.short_name(it)
    return (name_of(it):gsub("^\226\150[\128-\159]%s*", ""):gsub("%+%d+$", ""))
  end
  local function has(it, var) return it:has_var(var) end

  -- 1 more gun at level 1, 8 at 15
  function P.capacity(level) return math.min(8, 1 + math.max(level, 0) // 2) end

  -- ------------------------------------------------------------------ guns
  -- Things that lob, spray or need a hand on the string stay on the ground.
  local NO_SKILL = { launcher = true, archery = true, throw = true }
  function P.is_plain_gun(it)
    if not it:is_gun() or it:is_gunmod() then return false end
    for _, f in ipairs({ "RELOAD_AND_SHOOT", "USES_BIONIC_POWER", "PSEUDO", "NO_UNWIELD" }) do
      if U.item_has_flag(it, f) then return false end
    end
    if try(function() return it:is_irremovable() end, false) then return false end
    return not NO_SKILL[it:get_type():obj():slot_gun().skill_used:str()]
  end

  local function wielded(you)
    for _, it in ipairs(you:all_items(false)) do
      if you:is_wielding(it) then return it end
    end
    return nil
  end

  -- One trigger pull of this gun with what's loaded now.
  function P.shot_of(it)
    local gun, ammo = it:get_type():obj():slot_gun(), it:ammo_current()
    local s = { need = math.max(0, it:ammo_required()), ups = gun.ups_charges or 0,
                pellets = 1, angle = 0, loud = gun.loudness }
    local units, by_type = {}, {}
    local function add(di)
      for _, du in pairs(di.damage_units) do
        local u = by_type[du.type]
        if u then
          u.amount, u.pen = u.amount + du.amount, u.pen + du.res_pen
          u.mult, u.armor = u.mult * du.damage_multiplier, u.armor * du.res_mult
        else
          u = { type = du.type, amount = du.amount, pen = du.res_pen,
                armor = du.res_mult, mult = du.damage_multiplier }
          by_type[du.type] = u
          units[#units + 1] = u
        end
      end
    end
    add(gun.damage)
    if ammo:str() ~= "null" then
      local a = ammo:obj():slot_ammo()
      add(a.damage)
      s.loud = s.loud + a.loudness
      local shell = P.PELLETS[ammo:str()]
      if shell then s.pellets, s.angle = shell[1], shell[2] end
    end
    add(it:get_ranged_damage_bonus())
    local worn = math.max(0, try(function() return it:get_damage_level(4) end, 0))
    s.total = 0
    for _, u in ipairs(units) do
      if u.amount > 1 then u.amount = math.max(1, u.amount - 2 * worn) end
      s.total = s.total + u.amount * u.mult
    end
    s.units = units
    return s
  end

  function P.rounds(it)
    local need = it:ammo_required()
    if need <= 0 then return nil end                 -- runs on a UPS alone
    return it:ammo_remaining() // need
  end

  -- ------------------------------------------------- floating and unfloating
  function P.float(it)
    if has(it, FLOAT) then return end
    for var, keep in pairs(OLD) do
      if has(it, var) then it:set_var_str(keep, it:get_var_str(var, "")) end
      it:set_var_str(var, "0")
    end
    it:set_var_str(FLOAT, "1")
  end

  function P.unfloat(it)
    if not has(it, FLOAT) then return end
    for var, keep in pairs(OLD) do
      if has(it, keep) then
        it:set_var_str(var, it:get_var_str(keep, ""))
        it:erase_var(keep)
      else
        it:erase_var(var)
      end
    end
    it:erase_var(FLOAT)
  end

  function P.floating(you)
    local out = {}
    for _, it in ipairs(you:all_items(false)) do
      if has(it, FLOAT) and not you:is_wielding(it) then out[#out + 1] = it end
    end
    return out
  end

  local function near_items(you, r, fn)
    local map, p = gapi.get_map(), you:get_pos_ms()
    for dy = -r, r do
      for dx = -r, r do
        local q = TripointBubMs.new(p.x + dx, p.y + dy, p.z)
        if map:has_items_at(q) then
          for _, it in ipairs(map:get_items_at(q):items()) do fn(it, q) end
        end
      end
    end
  end

  -- A floating gun you dropped is an ordinary gun again.
  local function sweep_ground(you)
    local n = 0
    near_items(you, 2, function(it)
      if has(it, FLOAT) then P.unfloat(it); n = n + 1 end
      if has(it, LEAD) then it:erase_var(LEAD) end
    end)
    return n
  end

  local function overloaded(you)
    return you:volume_carried():to_milliliter() > you:volume_capacity():to_milliliter()
      or you:weight_carried():to_gram() * 1000 > you:get_weight_capacity()
  end

  -- Give every gun its size back.  BN would drop random belongings to make
  -- room, so the guns that no longer fit go to the ground first.
  function P.release(you)
    P.count = nil
    local top = mod.coinshot.carried(you)
    for _, it in ipairs(you:all_items(false)) do
      if has(it, LEAD) then it:erase_var(LEAD) end
    end
    for _, it in ipairs(top) do
      if has(it, FLOAT) then
        P.unfloat(it)
        if not you:is_wielding(it) and overloaded(you) then
          local name, d = name_of(it), you:remove_item(it)
          if d then
            gapi.get_map():add_item(you:get_pos_ms(), d)
            U.msg(you, string.format(tr("You have no room for the %s; it drops at your feet."), name),
              MsgType.warning, nil)
          end
        end
      end
    end
    for _, it in ipairs(P.floating(you)) do P.unfloat(it) end      -- holstered ones
    local w = wielded(you)
    if w then P.unfloat(w) end
    sweep_ground(you)
  end

  -- ------------------------------------------------------------- the window
  function P.gather(you)
    local rows = {}
    local function add(it, pos)
      if not try(function() return P.is_plain_gun(it) end, false) then return end
      local s = P.shot_of(it)
      local r = { item = it, name = name_of(it), rounds = P.rounds(it), s = s,
                  picked = has(it, PICK) }
      if pos then
        r.pos = pos
        r.owned = not try(function() return it:is_owned_by(you, true) end, true)
      end
      rows[#rows + 1] = r
    end
    for _, it in ipairs(mod.coinshot.carried(you)) do
      if not you:is_wielding(it) then add(it, nil) end
    end
    local map = gapi.get_map()
    near_items(you, 1, function(it, q)
      if not map:has_furn_flag_at("SEALED", q) then add(it, q) end
    end)
    table.sort(rows, function(a, b)
      if (a.owned or false) ~= (b.owned or false) then return not a.owned end
      if a.s.total * a.s.pellets ~= b.s.total * b.s.pellets then
        return a.s.total * a.s.pellets > b.s.total * b.s.pellets
      end
      return a.name < b.name
    end)
    return rows
  end

  local function chars(s) return #(s:gsub("[\128-\191]", "")) end
  local function pad(s, w, right)
    local n = chars(s)
    if n > w then
      local out, k = {}, 0
      for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        k = k + 1
        if k > w - 3 then break end
        out[k] = ch
      end
      return table.concat(out) .. "..."
    end
    return right and (string.rep(" ", w - n) .. s) or (s .. string.rep(" ", w - n))
  end
  local function columns(mark, name, rounds, dmg)
    return pad(mark, 3) .. " " .. pad(name, 40) .. " " .. pad(rounds, 6, true) .. "  " .. pad(dmg, 10)
  end

  local function row_text(r)
    local dmg = tostring(math.floor(r.s.total + 0.5))
    if r.s.pellets > 1 then dmg = dmg .. " x" .. r.s.pellets end
    return columns(r.picked and "[x]" or "[ ]", r.name,
      r.rounds and tostring(r.rounds) or "UPS", dmg)
  end

  local function row_desc(r)
    if r.owned then return tr("It belongs to someone else.") end
    local s = r.pos and tr("Lying within reach.") or tr("You're carrying it.")
    if r.rounds == 0 then s = s .. "  " .. tr("It's empty; you can reload it while it floats.") end
    if r.s.ups > 0 then s = s .. "  " .. tr("Each shot draws on your UPS.") end
    return s
  end

  -- Returns the list of chosen rows, or nil.
  function P.choose(you, rows, max)
    local n = 0
    for _, r in ipairs(rows) do              -- last time's choice, as far as it goes
      if r.picked and (r.owned or n >= max) then r.picked = false end
      if r.picked then n = n + 1 end
    end
    while true do
      local ui = UiList.new()
      ui:title(tr("PARALLEL ARMAMENT"))
      ui:desc_enabled(true)
      ui:text("  " .. columns("", tr("gun"), tr("rounds"), tr("damage")))
      ui:add_w_desc(1, string.format(tr("Raise the chosen guns (%d of %d)"), n, max),
        tr("Damage is one trigger pull, before armor, with the ammunition loaded now."))
      -- left enabled with nothing chosen: greyed rows take no hotkey, and the
      -- guns' numbers would shift after the first tick
      for i, r in ipairs(rows) do ui:add_w_desc(i + 1, row_text(r), row_desc(r)) end
      for i, r in ipairs(rows) do
        if r.owned or (n >= max and not r.picked) then ui.entries[i + 1].enable = false end
      end
      local pick = ui:query()
      if not pick or pick < 1 then return nil end
      if pick == 1 then
        if n > 0 then return rows end
      else
        local r = rows[pick - 1]
        if r.picked then
          r.picked, n = false, n - 1
        elseif n < max and not r.owned then
          r.picked, n = true, n + 1
        end
      end
    end
  end

  -- ----------------------------------------------------------------- casting
  local function is_ours(params)
    return params and params.char and params.spell and try(function()
      return params.spell.id:str() == P.ID and U.is_avatar(params.char)
    end, false)
  end

  -- More guns, more to hold in mind: 1-3 count as one power, 4-7 two, 8 three.
  local function set_weight(n)
    m.maintenance_weight[P.EFFECT] = 1 + n // 4
    m.maintained_dirty()
  end

  local function drain_delay(level)
    level = math.max(level, 0)
    return gapi.rng(level * 4 + 20, level * 4 + 200)
  end
  local function drain(you)
    if not you:has_effect(EID) then return end
    util.channel_surge(you, P.DIFFICULTY + (P.count or 0), m)
    m.gain_spell_exp(you, P.ID, 50)
    util.queue_eoc(drain, you, drain_delay(m.spell_level(you, P.ID)))
  end
  mod.rearm_drains = mod.rearm_drains or {}
  mod.rearm_drains[#mod.rearm_drains + 1] = {
    active = function(you) return you:has_effect(EID) end,
    arm = function(you) util.queue_eoc(drain, you, drain_delay(m.spell_level(you, P.ID))) end,
  }

  -- Everything is chosen before the cast starts, so backing out is free.
  local ready = false
  function P.prepare(you)
    ready = false
    if you:has_effect(EID) then              -- cast again to put them away
      mod.eoc["EOC_TELEKIN_REMOVE_PARALLEL_ARMAMENT"](you, nil, {})
      return
    end
    local gun = wielded(you)
    if not (gun and try(function() return P.is_plain_gun(gun) end, false)) then
      if gun and gun:is_gun() then
        U.popup(tr("That weapon can't lead the others.  Bows, launchers and sprayers don't work with this power."))
      else
        U.popup(tr("First wield the gun with which you'd like to align your additional guns."))
      end
      return
    end
    local rows = P.gather(you)
    if #rows == 0 then
      U.popup(tr("You have no other guns to raise.  Carry some, or stand next to them; a holstered gun has to be drawn first."))
      return
    end
    if not P.choose(you, rows, P.capacity(m.spell_level(you, P.ID))) then return end
    -- item handles don't survive the cast, so the choice is written on the guns
    for _, r in ipairs(rows) do
      if r.picked then r.item:set_var_str(PICK, "1")
      elseif has(r.item, PICK) then r.item:erase_var(PICK) end
    end
    ready = true
  end

  function P.begin(you)
    local gun = wielded(you)
    if not (gun and try(function() return P.is_plain_gun(gun) end, false)) then
      U.msg(you, tr("Without a gun in your hands to follow, the others stay where they are."), MsgType.bad, nil)
      return false
    end
    local max, n = P.capacity(m.spell_level(you, P.ID)), 0
    local map = gapi.get_map()
    for _, r in ipairs(P.gather(you)) do
      if r.picked and not r.owned and n < max then
        if r.pos then
          local d = map:detach_item_at(r.pos, r.item)
          if d then P.float(d); you:add_item(d); n = n + 1 end
        else
          P.float(r.item)
          n = n + 1
        end
      end
    end
    if n == 0 then
      U.msg(you, tr("The guns you chose aren't there any more."), MsgType.bad, nil)
      return false
    end
    gun:set_var_str(LEAD, "1")
    P.count = n
    set_weight(n)
    you:add_effect(EID, TimeDuration.from_days(7), nil, 1)
    util.queue_eoc(drain, you, drain_delay(m.spell_level(you, P.ID)))
    if n == 1 then
      U.msg(you, string.format(tr("A second gun rises beside you, following the aim of your %s."), name_of(gun)),
        MsgType.good, nil)
    else
      U.msg(you, string.format(tr("%d guns rise around you, following the aim of your %s."), n, name_of(gun)),
        MsgType.good, nil)
    end
    return true
  end

  local try_cast = mod.on_spell_try_cast
  function mod.on_spell_try_cast(params)
    if try_cast and try_cast(params) == false then return false end
    if not is_ours(params) then return end
    guard("choice", P.prepare, params.char)
    if not ready then return false end
  end

  local on_cast = mod.on_spell_cast
  function mod.on_spell_cast(params)
    if ready and is_ours(params) then
      ready = false
      guard("cast", P.begin, params.char)
    end
    if on_cast then return on_cast(params) end
  end

  -- ------------------------------------------------------------ ending it
  -- EOC_TELEKIN_REMOVE_PARALLEL_ARMAMENT and its menu condition: mom_eoc.lua.
  -- However it ends: stopped, broken concentration, a dampener, expiry.
  mod.effect_removed_handlers[P.EFFECT] = function(you)
    if you and U.is_avatar(you) then guard("release", P.release, you) end
  end

  function P.tick(you)
    if not you:has_effect(EID) then return end
    local n, lead = 0, false
    for _, it in ipairs(you:all_items(false)) do
      if you:is_wielding(it) then
        lead = has(it, LEAD)
      elseif has(it, FLOAT) then
        n = n + 1
      end
    end
    if not lead then return mod.eoc["EOC_TELEKIN_REMOVE_PARALLEL_ARMAMENT"](you) end
    if n == P.count then return end
    if P.count and n < P.count then sweep_ground(you) end
    P.count = n
    set_weight(n)
    if n == 0 then mod.eoc["EOC_TELEKIN_REMOVE_PARALLEL_ARMAMENT"](you) end
  end

  local on_turn = mod.on_every_x
  function mod.on_every_x(...)
    if on_turn then on_turn(...) end
    local you = gapi.get_avatar()
    if you then guard("turn", P.tick, you) end
  end

  -- A gun that got away while floating (sold, left in a car) is put right on
  -- the next load if you have it back.
  local on_load = mod.on_game_load
  function mod.on_game_load(...)
    P.count, P.hits, ready = nil, nil, false
    guard("load", function()
      local you = gapi.get_avatar()
      if you and not you:has_effect(EID) and #P.floating(you) > 0 then P.release(you) end
    end)
    if on_load then return on_load(...) end
  end

  -- ----------------------------------------------------------------- firing
  local function now() return gapi.current_turn():to_turn() end

  -- preload.lua: one of your projectiles (or melee blows) connected.
  function P.on_hit(params)
    local c = params.target
    if not P.count or not c or not params.char or not U.is_avatar(params.char) then return end
    local you = gapi.get_avatar()            -- params.char is a bare Creature: no items
    guard("hit", function()
      local t, moves = now(), you:get_moves()
      -- a burst spends no moves until it's over: other moves, other attack
      if not P.hits or P.hits.turn ~= t or P.hits.moves ~= moves then
        local gun = wielded(you)
        -- read now: firing the last round makes the gun forget its ammunition
        P.hits = { turn = t, moves = moves, list = {},
                   ammo = gun and gun:is_gun() and gun:ammo_current():str() or nil }
      end
      local p = c:get_pos_ms()
      local key = p.x .. "," .. p.y .. "," .. p.z
      for _, h in ipairs(P.hits.list) do
        if h.key == key then h.n = h.n + 1; return end
      end
      table.insert(P.hits.list, { key = key, x = p.x, y = p.y, z = p.z, n = 1 })
    end)
  end

  local PARTS = { "torso", "torso", "torso", "torso", "head", "arm_l", "arm_r", "leg_l", "leg_r" }
  local function part_for(c)
    if c:is_monster() then return "torso" end
    return PARTS[gapi.rng(1, #PARTS)]
  end

  -- How many pellets of one shell land on a man-sized target at this range.
  function P.pellets_on(s, dist)
    if s.pellets <= 1 then return 1 end
    local half = dist * math.tan(math.rad(s.angle))      -- tiles, either side
    local chance = math.min(1, 0.5 / math.max(half, 0.01))
    local n = 0
    for _ = 1, s.pellets do if rndf(0, 1) <= chance then n = n + 1 end end
    return math.max(1, n)
  end

  local function hurt(you, c, s, dist)
    local total = 0
    for _ = 1, P.pellets_on(s, dist) do
      local q = mod.coinshot.severity(rndf(0, 0.95))
      local di = DamageInstance.new()
      for _, u in ipairs(s.units) do
        di:add_damage(u.type, u.amount * q, u.pen, u.armor, u.mult)
      end
      total = total + c:deal_damage(you, BodyPartTypeId.new(part_for(c)):int_id(), di):total_damage()
    end
    return total
  end

  -- Which creature each round of the burst hit (nil = that round missed).
  function P.spread_hits(list, shots, pellets)
    local rounds, slots = {}, {}
    for i = 1, shots do slots[i] = i end
    for _, h in ipairs(list) do
      for _ = 1, math.ceil(h.n / math.max(1, pellets)) do
        if #slots == 0 then return rounds end
        rounds[table.remove(slots, gapi.rng(1, #slots))] = h
      end
    end
    return rounds
  end

  function P.make_noise(you, level)
    level = math.max(0, math.min(30, math.ceil((level - 90) / 2)))
    if level <= 0 then return end
    local sp = Spell.new(SpellTypeId.new("telekinetic_parallel_noise"), 0)
    sp:set_level(level)
    sp:cast(you, you:get_pos_ms())
  end

  -- The word item::gun_noise would use: { below this loudness, single, burst }.
  local LOUD = math.huge
  local BANGS = {
    MAGNETIC = { { 20, "tzk!", "tz-tz-tzk!" }, { 80, "tz-Zing!", "Brzzip!" },
                 { 160, "tz-CRACKck!", "tzz-CR-CR-CRAck!" }, { LOUD, "tzk-BLAM!", "tzz-BOOOM!" } },
    PNEUMATIC = { { 10, "pft!", "P-p-p-pft!" }, { 20, "Foomp!", "F-F-Foomp!" },
                  { 40, "Thunk!", "Thk-Thk-Thunk!" }, { LOUD, "Chunk!", "Chuk-chunk!" } },
    ENERGY_WEAPONS = { { 40, "Fzzt!", "Fzzt!" }, { 60, "Pew!", "Pew!" },
                       { 80, "Tsewww!", "Tsewww!" }, { LOUD, "Kra-kow!", "Kra-kow!" } },
    plain = { { 100, "plink!", "Brrrip!" }, { 120, "bang!", "Brrrap!" },
              { 160, "blam!", "P-p-p-pow!" }, { LOUD, "kerblam!", "Kaboom!" } },
  }
  function P.bang(it, loud, burst)
    if loud <= 0 then return nil end
    local set = BANGS.plain
    try(function()
      for _, c in pairs(it:weapon_categories()) do set = BANGS[c:str()] or set end
    end)
    for _, row in ipairs(set) do
      if loud < row[1] then return tr(burst and row[3] or row[2]) end
    end
  end

  function P.volley(you, shots)
    local hits = P.hits
    P.hits = nil
    if hits and hits.turn ~= now() then hits = nil end
    local main = hits and P.PELLETS[hits.ammo or ""] or { 1, 0 }
    local from = you:get_pos_ms()
    local rounds = P.spread_hits(hits and hits.list or {}, shots, main[1])
    local fired, power = 0, 0
    for _, it in ipairs(P.floating(you)) do
      -- one line for the gun, then one per target, however long the burst
      local name, loud, shot, tally, order = P.short_name(it), 0, 0, {}, {}
      for r = 1, shots do
        local s = P.shot_of(it)
        if s.need > 0 and it:ammo_remaining() < s.need
          or s.ups > 0 and not you:use_charges_if_avail(ItypeId.new("UPS"), s.ups) then break end
        if s.need > 0 then it:ammo_consume(s.need, from) end
        shot, loud = shot + 1, math.max(loud, s.loud)
        power = power + 10 ^ (s.loud / 10)
        local h = rounds[r]
        local c = h and gapi.get_creature_at(TripointBubMs.new(h.x, h.y, h.z))
        if c and not U.is_avatar(c) then
          local e = tally[h.key]
          if not e then
            e = { name = c:disp_name(false, false) }
            tally[h.key] = e
            order[#order + 1] = e
          end
          if c:get_hp() > 0 then             -- else an earlier shot killed it
            e.damage = (e.damage or 0) + hurt(you, c, s, math.max(1, U.dist(from, h)))
          end
        end
      end
      if shot == 0 then
        U.msg(you, string.format(tr("Your floating %s clicks, empty."), name), MsgType.warning, nil)
      else
        fired = fired + 1
        local bang = P.bang(it, loud, shot > 1)
        U.msg(you, bang and string.format(tr("You fire your floating %s, %s"), name, bang)
                   or string.format(tr("You fire your floating %s!"), name), MsgType.warning, nil)
        for _, e in ipairs(order) do
          U.msg(you, e.damage and string.format(tr("You hit %s for %d damage."), e.name, e.damage)
                     or string.format(tr("You hit %s, already dead."), e.name), MsgType.good, nil)
        end
      end
    end
    if power > 0 then P.make_noise(you, 10 * math.log(power / shots, 10)) end
    return fired
  end

  local on_shoot = mod.on_shoot
  function mod.on_shoot(params)
    if on_shoot then on_shoot(params) end
    local you, gun = params.shooter, params.gun
    if not you or not gun or not U.is_avatar(you) or not you:has_effect(EID) then return end
    -- the leading gun itself: not its underbarrel launcher, not a turret
    if not has(gun, LEAD) then P.hits = nil return end
    guard("volley", P.volley, you, math.max(1, params.shots or 1))
  end
end
