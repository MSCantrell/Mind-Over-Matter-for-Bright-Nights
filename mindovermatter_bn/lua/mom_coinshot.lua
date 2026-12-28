-- mom_coinshot: Telekinetic item launching (2026-12-27, user design; the name is
-- from Brandon Sanderson's novels).  HAND-AUTHORED.
--
-- Replaces Mindhammer, Wrecking Ball and Earthshaker.  Cast -> a window lists
-- what you carry and what lies on your tile and the 8 around it -> pick one ->
-- aim -> it flies.  Both choices happen in on_spell_try_cast, BEFORE BN starts
-- the casting activity, so backing out costs nothing.  The launch itself runs
-- from on_spell_cast (cost and XP are the engine's).
--
-- Why not BN's own throw or explosion fling: neither is reachable from Lua, a
-- throw barely moves heavy things, and the fling is unaimed and wildly strong
-- (an empty casing did 155 damage).  So the numbers are ours and the hit rules
-- copy BN's projectiles (ballistics.cpp projectile_attack, creature.cpp
-- deal_projectile_attack): dispersion, graze..dead center, body part, dodge.
--
-- THE NUMBERS (all in C.stats; calibration: HANDOFF.md 2026-12-27)
--   power  = (0.8 + 14.2 * (level/15)^1.78) * (Int+10)/20 * nether scaling
--   speed  = 17 * power m/s, less for anything over 0.263 kg (x sqrt(0.263/kg))
--   damage = (kinetic energy)^0.6 * sqrt(sectional density), capped at 3
--   sharp things add their point, up to x3 with speed, and pierce armor
--   glass shatters: 30% of that plus a small cut.  Soft things do 10%.
--   range  = speed / 2 tiles, 60 at most.  Under 6 m/s it's too heavy.
return function(mod)
  local C = {}
  mod.coinshot = C
  local U, V, m = mod.u, mod.vars, mod.math
  C.ID = "telekinetic_coinshot"
  local SORT_KEY = "mom_coinshot_sort"

  C.MIN_SPEED = 6
  C.MAX_RANGE = 60
  C.SHARP = 12          -- the point of a blade BN gives no throwing damage

  local function tr(s) return locale.gettext(s) end
  local function try(fn, default)
    local ok, r = pcall(fn)
    if ok and r ~= nil then return r end
    return default
  end
  local function rndf(a, b) return a + (b - a) * gapi.rng(0, 10000) / 10000 end

  -- ------------------------------------------------------------- the numbers
  function C.power(level, int, scale)
    return (0.8 + 14.2 * (math.max(level, 0) / 15) ^ 1.78) * (int + 10) / 20 * (scale or 1)
  end

  -- it = { kg, l (litres), sharp (number or nil), glass, soft }
  function C.stats(it, power)
    local kg, l = math.max(it.kg, 0.0005), math.max(it.l, 0.0005)
    local v = 17 * power * math.min(1, math.sqrt(0.263 / kg))
    local dmg = (0.5 * kg * v * v) ^ 0.6 * math.min(3, math.sqrt(kg / l ^ (2 / 3)))
    local edge = 0        -- the part that cuts or stabs; the rest is blunt
    if it.soft then dmg = dmg * 0.1 end
    if it.glass then
      dmg, edge = dmg * 0.3, l * 2
    elseif it.sharp then
      edge = it.sharp * math.min(3, math.max(1, math.sqrt(v / 15)))
    end
    dmg = dmg + edge
    return {
      speed = v, damage = dmg, edge = edge / dmg, heavy = v < C.MIN_SPEED,
      range = math.max(1, math.min(C.MAX_RANGE, math.floor(v / 2 + 0.5))),
      pen = it.sharp and math.min(30, v / 10) or math.min(8, v / 40),
    }
  end

  -- Largest error in arcminutes, like BN's throwing_dispersion (500 at skill 0,
  -- 125 at 10).  Big things are a little harder to place.
  function C.dispersion(level, int, l)
    local skill = math.max(0, level + (int - 8) / 2)
    return 10000 / (20 + 6 * skill) * math.min(1.5, 1 + l / 80)
  end

  -- Damage multiplier for how well it hit: 0 = dead center, 1 = missed.
  function C.severity(q)
    if q > 0.8 then return math.max(0.01, 4 * (1 - q)) end
    if q > 0.5 then return 1.6 - q end
    if q > 0.2 then return 1.766 - q * 4 / 3 end
    return 1.5
  end

  local function caster(you)
    return math.max(m.spell_level(you, C.ID), 0), m.int(you),
      V.uget(you, "nether_attunement_power_scaling")
  end

  -- ------------------------------------------------------------ what's around
  local function strip(s) return (tostring(s):gsub("</?color[^>]*>", "")) end

  local SHARP_TYPES
  local function sharpness(it)
    SHARP_TYPES = SHARP_TYPES or { [DamageType.DT_CUT] = true, [DamageType.DT_STAB] = true }
    local best, kind = 0, nil
    pcall(function()
      for _, du in pairs(it:get_type():obj().thrown_damage.damage_units) do
        if SHARP_TYPES[du.type] and du.amount > best then best, kind = du.amount, du.type end
      end
    end)
    if kind then return best, kind end
    for _, dt in ipairs({ DamageType.DT_STAB, DamageType.DT_CUT }) do
      if try(function() return it:is_melee(dt) end, false) then return C.SHARP, dt end
    end
    return nil, nil
  end

  local function all_glass(it)
    return try(function()
      local n = 0
      for _, mat in pairs(it:made_of()) do
        if mat:str() ~= "glass" then return false end
        n = n + 1
      end
      return n > 0
    end, false)
  end

  -- One unit of the item, or nil for things that can't be launched.
  local function describe(it)
    if try(function() return it:is_irremovable() end, false) then return nil end
    -- stand-ins, not real things (the RPG mod's System Interface)
    if U.item_has_flag(it, "PSEUDO") then return nil end
    local g = it:weight():to_gram()
    local ml = U.item_volume(it)
    if g <= 0 and ml <= 0 then return nil end          -- NO_DROP stand-ins
    local n, stack = 1, try(function() return it:is_stackable() end, false)
    if stack then n = math.max(1, it.charges) end
    if g <= 0 then g = 0.5 end
    local sharp, kind = sharpness(it)
    return {
      item = it, name = strip(U.item_name(it)), n = n, stack = stack,
      kg = g / n / 1000, l = ml / n / 1000, sharp = sharp, kind = kind,
      glass = (all_glass(it) or U.item_has_flag(it, "SHATTERS"))
        and not try(function() return it:is_active() end, false),
      soft = not sharp and try(function() return it:is_soft() end, false),
    }
  end

  -- all_items lists a container and then everything in it.  Things inside can't
  -- be pulled out by Lua (remove_item breaks on them), so skip as many followers
  -- as the container's contents weigh.
  function C.carried(you)
    local out, inside = {}, 0
    for _, it in ipairs(you:all_items(false)) do
      local total = it:weight(true, false):to_gram()
      if inside > 0 then
        inside = inside - total
      else
        inside = total - it:weight(false, false):to_gram()
        if not you:is_worn(it) then out[#out + 1] = it end
      end
    end
    return out
  end

  local DIRS = {
    ["0,0"] = "underfoot", ["0,-1"] = "to the north", ["1,-1"] = "to the northeast",
    ["1,0"] = "to the east", ["1,1"] = "to the southeast", ["0,1"] = "to the south",
    ["-1,1"] = "to the southwest", ["-1,0"] = "to the west", ["-1,-1"] = "to the northwest",
  }

  -- Rows for the window.  Alike items in one place share a row.
  function C.gather(you)
    local rows, by_key = {}, {}
    local function add(it, place, pos)
      local d = try(function() return describe(it) end, nil)
      if not d then return end
      d.pos, d.place = pos, place
      if not pos then
        d.wielded = try(function() return you:is_wielding(it) end, false)
      else
        d.owned = not try(function() return it:is_owned_by(you, true) end, true)
      end
      -- to the gram: a half-empty bottle isn't a full one
      d.key = table.concat({ place, d.name, math.floor(d.kg * 1000 + 0.5),
        d.wielded and "w" or "" }, "|")
      local r = by_key[d.key]
      if r then
        r.n = r.n + d.n
      else
        by_key[d.key] = d
        rows[#rows + 1] = d
      end
    end
    for _, it in ipairs(C.carried(you)) do add(it, "carried", nil) end
    local map, p = gapi.get_map(), you:get_pos_ms()
    for dy = -1, 1 do
      for dx = -1, 1 do
        local q = TripointBubMs.new(p.x + dx, p.y + dy, p.z)
        if map:has_items_at(q) and not map:has_furn_flag_at("SEALED", q) then
          for _, it in ipairs(map:get_items_at(q):items()) do
            -- 2 = liquid (phase_id isn't a named enum in Lua)
            if try(function() return it:get_type():obj().phase end, 1) ~= 2 then
              add(it, dx .. "," .. dy, q)
            end
          end
        end
      end
    end
    return rows
  end

  function C.rate(you, rows)
    local level, int, scale = caster(you)
    local power = C.power(level, int, scale)
    for _, r in ipairs(rows) do
      r.s = C.stats(r, power)
      r.usable = not (r.s.heavy or r.wielded or r.owned)
    end
  end

  -- ------------------------------------------------------------- the window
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
    local sp = string.rep(" ", w - n)
    return right and (sp .. s) or (s .. sp)
  end

  local SORTS = {
    { id = "name", label = "Sort: alphabetical" },
    { id = "range", label = "Sort: range" },
    { id = "damage", label = "Sort: damage (before armor)" },
  }

  function C.sort(rows, how)
    table.sort(rows, function(a, b)
      if a.usable ~= b.usable then return a.usable end
      if how == "range" and a.s.range ~= b.s.range then return a.s.range > b.s.range end
      if how == "damage" and a.s.damage ~= b.s.damage then return a.s.damage > b.s.damage end
      local x, y = a.name:lower(), b.name:lower()
      if x ~= y then return x < y end
      return a.key < b.key
    end)
  end

  local function damage_text(r)
    if r.s.heavy then return tr("too heavy") end
    local d = r.s.damage
    local s = math.floor(d * 0.9 + 0.5) .. "-" .. math.floor(d * 1.1 + 0.5)
    if r.glass then return s .. " " .. tr("(glass)") end
    if r.soft then return s .. " " .. tr("(soft)") end
    if r.sharp then return s .. " " .. tr("(sharp)") end
    return s
  end

  local NAME_W = 30
  local function columns(name, kg, l, range, dmg)
    return pad(name, NAME_W) .. " " .. pad(kg, 9, true) .. " " .. pad(l, 8, true)
      .. " " .. pad(range, 6, true) .. "  " .. pad(dmg, 17)
  end

  function C.row_text(r)
    local name = r.n > 1 and (r.name .. " (" .. r.n .. ")") or r.name
    local kg = r.kg < 0.095 and string.format("%.3f kg", r.kg) or string.format("%.1f kg", r.kg)
    local l = r.l < 0.095 and string.format("%.3f L", r.l) or string.format("%.2f L", r.l)
    return columns(name, kg, l, r.s.heavy and "-" or tostring(r.s.range), damage_text(r))
  end

  local function row_desc(r)
    local s = r.pos and string.format(tr("On the ground %s."), tr(DIRS[r.place]))
      or tr("You're carrying it.")
    if r.wielded then
      return tr("In your hands.  Put it away or drop it first.")
    elseif r.owned then
      return s .. "  " .. tr("It belongs to someone else.")
    elseif r.s.heavy then
      return s .. "  " .. tr("Too heavy for you to launch yet.")
    end
    s = s .. "  " .. string.format(tr("Flies at %d meters per second."), math.floor(r.s.speed + 0.5))
    if r.glass then s = s .. "  " .. tr("It will shatter, contents and all.") end
    return s
  end

  -- Returns the chosen row, or nil.
  function C.choose_item(you)
    local rows = C.gather(you)
    C.rate(you, rows)
    if #rows == 0 then
      U.msg(you, tr("There's nothing in reach to launch."), MsgType.info, nil)
      return nil
    end
    local how = you:get_value(SORT_KEY)
    if how == nil or how == "" then how = "name" end
    while true do
      C.sort(rows, how)
      local ui = UiList.new()
      ui:title(tr("COINSHOT"))
      ui:desc_enabled(true)
      -- the entries' text starts two columns further in than this box's
      ui:text("  " .. columns(tr("name"), tr("weight"), tr("volume"), tr("range"), tr("damage")))
      for i, s in ipairs(SORTS) do
        ui:add_w_desc(i, tr(s.label) .. (s.id == how and " *" or ""),
          tr("Damage is for a solid hit, before armor.  A graze does less; dead center does half again as much."))
      end
      for i, r in ipairs(rows) do ui:add_w_desc(i + #SORTS, C.row_text(r), row_desc(r)) end
      for i, r in ipairs(rows) do
        if not r.usable then ui.entries[i + #SORTS].enable = false end
      end
      local pick = ui:query()
      if not pick or pick < 1 then return nil end
      if pick <= #SORTS then
        how = SORTS[pick].id
        you:set_value(SORT_KEY, how)
      else
        return rows[pick - #SORTS]
      end
    end
  end

  -- ------------------------------------------------------------------ aiming
  local function same(a, b) return a.x == b.x and a.y == b.y and a.z == b.z end

  -- Refusals are popups: the look-around panel covers the message log, so a
  -- logged reason stayed hidden until you gave up (playtest 2026-12-28).
  function C.choose_target(you, row)
    local range = row.s.range
    gapi.add_msg(MsgType.info, string.format(
      tr("Launch the %s at what?  (range %d; Esc cancels)"), row.name, range))
    while true do
      local pos = gapi.look_around()
      if not pos then return nil end
      if same(pos, you:get_pos_ms()) then
        U.popup(tr("Not at yourself.  Pick another spot, or Esc to cancel."))
      elseif U.dist(you:get_pos_ms(), pos) > range then
        U.popup(string.format(
          tr("Too far for the %s (range %d).  Pick another spot, or Esc to cancel."), row.name, range))
      elseif not you:sees(pos) then
        U.popup(tr("You can't see that spot.  Pick another, or Esc to cancel."))
      else
        return pos
      end
    end
  end

  -- ------------------------------------------------------------------ flight
  local function solid(map, p)
    if map:has_vehicle_part_with_feature_at(p, "OBSTACLE", true) then return true end
    if map:has_flag_at("SMALL_PASSAGE", p) or map:has_flag_at("THIN_OBSTACLE", p) then return false end
    return map:get_ter_at(p):obj():get_movecost() == 0
      or map:get_furn_at(p):obj():get_movecost() < 0
  end

  -- BN crashes when a tile off the map edge is bashed, so stay well inside.
  local function in_map(map, p)
    local size = map:get_map_size()
    return p.x >= 1 and p.y >= 1 and p.x < size - 1 and p.y < size - 1 and p.z >= -10 and p.z <= 10
  end

  -- The line from a through b, `steps` tiles long; it always crosses b itself.
  local function line(a, b, steps, down)
    local rnd = down and function(x) return math.ceil(x - 0.5) end
      or function(x) return math.floor(x + 0.5) end
    local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
    local n = math.max(math.abs(dx), math.abs(dy), math.abs(dz))
    local pts = {}
    for i = 1, math.max(steps, n) do
      local z = i <= n and rnd(dz * i / n) or dz
      pts[i] = TripointBubMs.new(a.x + rnd(dx * i / n), a.y + rnd(dy * i / n), a.z + z)
    end
    return pts, n
  end

  local function clear_until(map, pts, n)
    for i = 1, n - 1 do
      if not in_map(map, pts[i]) or solid(map, pts[i]) then return false end
    end
    return true
  end

  local function pick_part(you, c, q)
    local spread = math.max(0.05, 0.9 - 0.03 * (caster(you)))
    local h = math.abs(q + rndf(-spread, spread))
    if h <= 0.1 and not U.has_creature_flag(c, "NOHEAD") then return "head" end
    local limb = h > 0.8 and 80 or h > 0.5 and 50 or h > 0.2 and 20 or 0
    if gapi.rng(1, 100) > limb then return "torso" end
    return ({ "leg_l", "leg_r", "arm_l", "arm_r" })[gapi.rng(1, 4)]
  end

  -- Hit one creature.  Returns whether it connected, and the damage left if it
  -- went right through (nil if it stopped).
  local function strike(you, c, row, dmg, miss)
    local dodge = try(function() return c:dodge_roll() end, 0) / (5 * (row.s.speed + 1))
    local q = miss + (dodge >= 0.01 and math.min(1, dodge) or 0)
    if q >= 1 then return false end
    local name = c:disp_name(false, false)
    local seen = you:sees(c:get_pos_ms())
    local before = c:get_hp()
    -- the +-10% the window shows
    local amount = dmg * C.severity(q) * rndf(0.9, 1.1)
    local di = DamageInstance.new(DamageType.DT_BASH, amount * (1 - row.s.edge), row.s.pen, 1, 1)
    if row.s.edge > 0 then
      di:add_damage(row.kind or DamageType.DT_CUT, amount * row.s.edge, row.s.pen, 1, 1)
    end
    local dealt = c:deal_damage(you, BodyPartTypeId.new(pick_part(you, c, q)):int_id(), di):total_damage()
    if seen then
      local fmt = dealt <= 0 and tr("The %s hits %s but does no damage.")
        or q > 0.8 and tr("The %s grazes %s for %d damage.")
        or q <= 0.2 and tr("The %s hits %s dead center for %d damage!")
        or tr("The %s hits %s for %d damage!")
      U.msg(you, string.format(fmt, row.name, name, math.floor(dealt)), MsgType.good, nil)
    end
    -- what BN's hit hook would do: cancel powers that combat cancels
    local params = { char = you, target = c, success = true }
    pcall(function() mod.on_attacked_by_character(params) end)
    pcall(function() mod.rnid.on_attacked(params) end)
    pcall(function() c:as_npc():make_angry() end)
    if before > 0 and dealt > before then return true, dmg * (1 - before / dealt) end
    return true, nil
  end

  local function tile_state(map, p)
    return map:get_ter_at(p):str_id():str() .. "|" .. map:get_furn_at(p):str_id():str()
  end

  local function obstacle_name(map, p)
    if map:has_vehicle_part_with_feature_at(p, "OBSTACLE", true) then return tr("vehicle") end
    if map:get_furn_at(p):obj():get_movecost() < 0 then return map:get_furn_at(p):obj():name() end
    return map:get_ter_at(p):obj():name()
  end

  local function bash(you, p, dmg)
    -- 25 + 25 per level (telekinetic_coinshot_impact); XP costs explode past 30
    local sp = Spell.new(SpellTypeId.new("telekinetic_coinshot_impact"), 0)
    local lvl = math.min(30, math.floor(dmg / 25) - 1)
    if lvl > 0 then sp:set_level(lvl) end
    sp:cast(you, p)
  end

  -- Fly along the line.  Returns where it stopped and whether it struck something.
  function C.fly(you, row, target)
    local map, from = gapi.get_map(), you:get_pos_ms()
    local level, int = caster(you)
    local dist = U.dist(from, target)
    local aimed = gapi.get_creature_at(target)
    local off = math.sin(math.rad(rndf(0, C.dispersion(level, int, row.l)) / 60)) * dist
    local miss = math.min(1, off / math.max(0.05,
      aimed and try(function() return aimed:ranged_target_size() end, 0.5) or 1))
    local aim = target
    if off >= 1 then
      -- wide enough to go for another tile
      local a = math.atan(target.y - from.y, target.x - from.x)
        + (gapi.rng(0, 1) == 0 and -1 or 1) * math.asin(math.min(0.5, off / dist))
      aim = TripointBubMs.new(math.floor(from.x + dist * math.cos(a) + 0.5),
        math.floor(from.y + dist * math.sin(a) + 0.5), target.z)
      if same(aim, from) then aim = target end
    end
    -- An aimed-at creature may be missed or run through; at bare ground it lands.
    local reach = aimed and row.s.range or 0
    local pts, n = line(from, aim, reach, false)
    if not clear_until(map, pts, n) then
      local other = line(from, aim, reach, true)
      if clear_until(map, other, n) then pts = other end
    end
    local dmg, last, struck = row.s.damage, from, false
    for _, p in ipairs(pts) do
      if not in_map(map, p) then break end
      if p.z ~= last.z then
        local hi = p.z > last.z and p or last
        local lo = p.z > last.z and last or p
        if not (map:has_ter_flag_at("NO_FLOOR", hi)
            or map:has_ter_flag_at("NO_FLOOR", TripointBubMs.new(lo.x, lo.y, hi.z))) then break end
      end
      if solid(map, p) then
        struck = true
        if you:sees(p) then
          U.msg(you, string.format(tr("The %s slams into the %s."), row.name,
            try(function() return obstacle_name(map, p) end, tr("obstacle"))), MsgType.neutral, nil)
        end
        -- Doors break in stages (whole, damaged, gone).  Keep going while each
        -- blow gets somewhere, losing force every time.
        for _ = 1, 4 do
          if dmg < 2 then break end
          local before = tile_state(map, p)
          bash(you, p, dmg)
          if row.glass or not solid(map, p) or tile_state(map, p) == before then break end
          dmg = dmg * 0.6
        end
        if row.glass or solid(map, p) then break end
        dmg = dmg * 0.6
      end
      local c = gapi.get_creature_at(p)
      if c and U.dist(from, p) <= 1 and not same(p, target)
          and try(function() return you:attitude_to(c) == Attitude.Friendly end, false) then
        c = nil                                      -- BN: never the ally beside you
      end
      if c and not same(p, from) then
        local q = miss
        if not same(p, target) then
          q = math.max(0.4, rndf(0.1, 1.5 - miss) / math.max(0.05, c:ranged_target_size()))
        end
        local hit, left = false, nil
        if q < 1 then hit, left = strike(you, c, row, dmg, q) end
        if hit then
          struck = true
          last = p
          if row.glass or not left or left < 5 then break end
          dmg = left
        elseif same(p, target) and you:sees(p) then
          U.msg(you, string.format(tr("The %s misses %s."), row.name, c:disp_name(false, false)),
            MsgType.bad, nil)
        end
      end
      last = p
    end
    return last, struck
  end

  -- Take one of them off the pile.  Returns a detached item, or nil.
  local function take_one(you, row)
    local map, it = gapi.get_map(), row.item
    local d
    if row.pos then d = map:detach_item_at(row.pos, it) else d = you:remove_item(it) end
    if not d or U.item_volume(d) <= 0 and d:weight():to_gram() <= 0 then return nil end
    if row.stack and d.charges > 1 then
      local one = gapi.create_item(d:get_type(), 1)
      d:mod_charges(-1)
      if row.pos then map:add_item(row.pos, d) else you:add_item(d) end
      return one
    end
    return d
  end

  local pending = nil

  -- The target may have stepped away during the cast: follow the same kind of
  -- creature up to 2 tiles, if you can see it.
  local function follow(you, p)
    if not p.who then return p.target end
    local c = gapi.get_creature_at(p.target)
    if c then return p.target end
    local best, best_d
    for dx = -2, 2 do
      for dy = -2, 2 do
        local q = TripointBubMs.new(p.target.x + dx, p.target.y + dy, p.target.z)
        local o = gapi.get_creature_at(q)
        if o and not same(q, you:get_pos_ms()) and o:disp_name(false, false) == p.who and you:sees(q) then
          local dd = math.max(math.abs(dx), math.abs(dy))
          if not best_d or dd < best_d then best, best_d = q, dd end
        end
      end
    end
    return best or p.target
  end

  function C.launch(you, p)
    -- look it up again: item handles don't survive the cast
    local rows, row = C.gather(you), nil
    C.rate(you, rows)
    for _, r in ipairs(rows) do if r.key == p.key and r.usable then row = r; break end end
    if not row then
      U.msg(you, string.format(tr("The %s isn't there any more."), p.name), MsgType.bad, nil)
      return
    end
    local target = follow(you, p)
    local it = take_one(you, row)
    if not it then
      U.msg(you, string.format(tr("The %s won't come loose."), row.name), MsgType.bad, nil)
      return
    end
    local ok, at, struck = pcall(C.fly, you, row, target)
    if not ok then
      gdebug.log_error("MoM-BN coinshot flight: " .. tostring(at))
      at, struck = you:get_pos_ms(), false
    end
    if struck and row.glass then
      U.msg(you, string.format(tr("The %s shatters!"), row.name), MsgType.neutral, nil)
      return                                         -- unplaced = destroyed
    end
    local map = gapi.get_map()
    local left = map:add_item(at, it)
    if left then map:add_item(you:get_pos_ms(), left) end
  end

  -- ----------------------------------------------------------------- casting
  local function is_coinshot(params)
    return params and params.char and params.spell and try(function()
      return params.spell.id:str() == C.ID and U.is_avatar(params.char)
    end, false)
  end

  local try_cast = mod.on_spell_try_cast
  function mod.on_spell_try_cast(params)
    if try_cast and try_cast(params) == false then return false end
    if not is_coinshot(params) then return end
    pending = nil
    local you = params.char
    local ok, err = pcall(function()
      local row = C.choose_item(you)
      if not row then return end
      local target = C.choose_target(you, row)
      if not target then return end
      local c = gapi.get_creature_at(target)
      pending = { key = row.key, name = row.name, target = target,
                  who = c and c:disp_name(false, false) or nil }
    end)
    if not ok then gdebug.log_error("MoM-BN coinshot: " .. tostring(err)) end
    if not pending then return false end
  end

  -- Launch before mom_hooks' handler, which drops any temporary level boost.
  local on_cast = mod.on_spell_cast
  function mod.on_spell_cast(params)
    if is_coinshot(params) and pending then
      local p = pending
      pending = nil
      local ok, err = pcall(C.launch, params.char, p)
      if not ok then gdebug.log_error("MoM-BN coinshot launch: " .. tostring(err)) end
    end
    if on_cast then return on_cast(params) end
  end

  -- ------------------------------------------------- the three retired powers
  -- Hidden stand-ins (retired_powers.json) keep old saves loading without error
  -- popups.  Whoever knew any of them gets Coinshot at the best level they had.
  C.RETIRED = { "telekinetic_hammer", "telekinetic_explosion", "telekinetic_earthshaker" }
  function C.migrate(who)
    local km = who:get_magic()
    local best
    for _, id in ipairs(C.RETIRED) do
      local sid = SpellTypeId.new(id)
      if km:knows_spell(sid) then
        best = math.max(best or 0, km:get_spell(sid):get_level())
        km:forget_spell(sid)
      end
    end
    for _, id in ipairs(C.RETIRED) do
      if V.ustr(who, "latest_studied_power_name") == id then
        V.usets(who, "latest_studied_power_name", C.ID)
      end
    end
    if not best then return false end
    if m.spell_level(who, C.ID) < best then U.set_spell_level(who, C.ID, best) end
    return true
  end

  local on_load = mod.on_game_load
  function mod.on_game_load(...)
    pcall(function()
      local you = gapi.get_avatar()
      if you and C.migrate(you) then
        U.msg(you, tr("Mindhammer, Wrecking Ball and Earthshaker are gone from the mod.  In their place you know Coinshot, at the best level you had in any of them."),
          MsgType.info, nil)
      end
    end)
    if on_load then return on_load(...) end
  end
end
