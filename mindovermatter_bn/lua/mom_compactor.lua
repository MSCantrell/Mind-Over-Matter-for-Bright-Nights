-- mom_compactor: Telekinetic Compactor (2026-12-29, user-picked fork power).
-- HAND-AUTHORED.  Tick off loose metal things you carry or that lie within
-- reach; they're crushed into one dense slug at your feet.  Coinshot rewards
-- density, so this is how you make your own cannonballs.
--
--   * Weight is kept: the slug weighs what went in (item var weight, in mg).
--   * Volume is that weight at 90% of the metals' real density.  The volume
--     var only counts quarter litres, so small slugs are their own item types.
--   * Limit: 5 kg x Coinshot's power figure at this power's level: 4 kg at
--     first, 75 mastered (Int 10), always launchable at an equal Coinshot level.
--   * Things with something inside, worn, wielded, running or favorited are
--     never offered.  Whatever is offered starts unticked: this destroys it.
return function(mod)
  local K = {}
  mod.compactor = K
  local U, V, m = mod.u, mod.vars, mod.math
  K.ID = "telekinetic_compactor"
  -- kg per litre
  K.METALS = { steel = 7.9, iron = 7.9, hardsteel = 7.9, budget_steel = 7.9, superalloy = 7.0,
    aluminum = 2.7, copper = 8.9, brass = 8.5, bronze = 8.8, lead = 11.3, tin = 7.3, zinc = 7.1,
    silver = 10.5, gold = 19.3, platinum = 21.4, carbide = 15.0 }
  K.SMALL = { { "mom_compacted_slug_25", 0.025 }, { "mom_compacted_slug_50", 0.05 },
    { "mom_compacted_slug_100", 0.1 }, { "mom_compacted_slug_150", 0.15 } }
  K.BIG = "mom_compacted_slug"                       -- 250 mL, then in steps of it

  local function tr(s) return locale.gettext(s) end
  local function try(fn, default)
    local ok, r = pcall(fn)
    if ok and r ~= nil then return r end
    return default
  end
  local function guard(what, fn, ...)
    local ok, r = pcall(fn, ...)
    if not ok then gdebug.log_error("MoM-BN compactor " .. what .. ": " .. tostring(r)); return nil end
    return r
  end
  local function strip(s) return (tostring(s):gsub("</?color[^>]*>", "")) end

  function K.capacity(you)
    return 5 * mod.coinshot.power(math.max(m.spell_level(you, K.ID), 0), m.int(you),
      V.uget(you, "nether_attunement_power_scaling"))
  end

  -- Density of the metal in it, or nil if it's less than half metal.
  function K.density(it)
    return try(function()
      local n, metal, sum = 0, 0, 0
      for _, mat in pairs(it:made_of()) do
        local id = mat:str()
        if id == "powder" then return nil end        -- live ammunition
        n = n + 1
        if K.METALS[id] then metal, sum = metal + 1, sum + K.METALS[id] end
      end
      if metal == 0 or metal * 2 < n then return nil end
      return sum / metal
    end, nil)
  end

  local function crushable(you, it)
    if it:is_irremovable() or U.item_has_flag(it, "PSEUDO") then return false end
    if try(function() return it:is_active() end, false) then return false end
    if try(function() return it.is_favorite end, false) then return false end
    if try(function() return you:is_wielding(it) end, false) then return false end
    -- something inside it: a loaded gun, a full can
    if it:weight(true, false):to_gram() - it:weight(false, false):to_gram() > 0.5 then return false end
    return it:weight():to_gram() > 0
  end

  function K.gather(you)
    local rows, by_key = {}, {}
    local function add(it, place, pos)
      if not try(function() return crushable(you, it) end, false) then return end
      local d = K.density(it)
      if not d then return end
      if pos and not try(function() return it:is_owned_by(you, true) end, true) then return end
      local g = it:weight():to_gram()
      local n = try(function() return it:is_stackable() end, false) and math.max(1, it.charges) or 1
      local name = strip(U.item_name(it))
      local key = table.concat({ place, name, math.floor(g / n * 10 + 0.5) }, "|")
      local r = by_key[key]
      if not r then
        r = { key = key, name = name, n = 0, kg = 0, l = 0, ground = pos ~= nil, items = {} }
        by_key[key], rows[#rows + 1] = r, r
      end
      r.n, r.kg, r.l = r.n + n, r.kg + g / 1000, r.l + g / 1000 / d / 0.9
      r.items[#r.items + 1] = { it = it, pos = pos }
    end
    for _, it in ipairs(mod.coinshot.carried(you)) do add(it, "carried", nil) end
    local map, p = gapi.get_map(), you:get_pos_ms()
    for dy = -1, 1 do
      for dx = -1, 1 do
        local q = TripointBubMs.new(p.x + dx, p.y + dy, p.z)
        if map:has_items_at(q) and not map:has_furn_flag_at("SEALED", q) then
          for _, it in ipairs(map:get_items_at(q):items()) do add(it, "ground", q) end
        end
      end
    end
    table.sort(rows, function(a, b)
      if a.ground ~= b.ground then return a.ground end
      if a.kg ~= b.kg then return a.kg > b.kg end
      return a.key < b.key
    end)
    return rows
  end

  -- Item type, count of quarter litres (nil for the small ones), real litres.
  function K.shape(l)
    for _, s in ipairs(K.SMALL) do
      if l <= s[2] then return s[1], nil, s[2] end
    end
    local q = math.max(1, math.ceil(l / 0.25 - 0.1))
    return K.BIG, q, q * 0.25
  end

  function K.preview(you, kg, l)
    local C = mod.coinshot
    local _, _, size = K.shape(l)
    local lvl = math.max(m.spell_level(you, C.ID), 0)
    return C.stats({ kg = kg, l = size },
      C.power(lvl, m.int(you), V.uget(you, "nether_attunement_power_scaling"))), size
  end

  local function row_text(r)
    local name = r.n > 1 and (r.name .. " (" .. r.n .. ")") or r.name
    return string.format("%s %9.2f kg  %s", r.picked and "[x]" or "[ ]", r.kg, name)
  end

  function K.choose(you, rows, cap)
    while true do
      local kg, l = 0, 0
      for _, r in ipairs(rows) do if r.picked then kg, l = kg + r.kg, l + r.l end end
      local ui = UiList.new()
      ui:title(tr("COMPACTOR"))
      ui:desc_enabled(true)
      ui:text(string.format(tr("Chosen: %.2f kg of the %.1f kg you can crush at once."), kg, cap))
      local after = tr("Choose the metal to crush.  It can't be undone.")
      if kg > 0 then
        local s, size = K.preview(you, kg, l)
        if s.heavy then
          after = string.format(tr("Makes a %.2f kg, %.2f L slug: too heavy for your Coinshot."), kg, size)
        else
          after = string.format(tr("Makes a %.2f kg, %.2f L slug.  Your Coinshot would do about %d damage with it, out to %d tiles."),
            kg, size, math.floor(s.damage + 0.5), s.range)
        end
      end
      ui:add_w_desc(1, tr("Crush what's chosen"), after)
      ui:add_w_desc(2, tr("Choose as much from the ground as fits"),
        tr("Heaviest first, until you reach your limit."))
      for i, r in ipairs(rows) do
        ui:add_w_desc(i + 2, row_text(r), r.ground and tr("Lying within reach.") or tr("You're carrying it."))
      end
      local pick = ui:query()
      if not pick or pick < 1 then return nil end
      if pick == 1 then
        if kg > 0 then return rows end
      elseif pick == 2 then
        for _, r in ipairs(rows) do
          if r.ground and not r.picked and kg + r.kg <= cap then r.picked, kg = true, kg + r.kg end
        end
      else
        local r = rows[pick - 2]
        if r.picked then
          r.picked = false
        elseif kg + r.kg > cap then
          U.popup(string.format(tr("That's more than you can crush at once (%.1f kg)."), cap))
        else
          r.picked = true
        end
      end
    end
  end

  local pending = nil

  function K.prepare(you)
    pending = nil
    local rows = K.gather(you)
    if #rows == 0 then
      U.popup(tr("There's no loose metal in reach.  Things you wear or wield, and things with something inside, don't count."))
      return
    end
    if not K.choose(you, rows, K.capacity(you)) then return end
    pending = {}
    for _, r in ipairs(rows) do if r.picked then pending[r.key] = #r.items end end
  end

  function K.crush(you, want)
    local kg, l = 0, 0
    local map = gapi.get_map()
    for _, r in ipairs(K.gather(you)) do             -- handles don't survive the cast
      for i = 1, math.min(want[r.key] or 0, #r.items) do
        local e = r.items[i]
        local d
        if e.pos then d = map:detach_item_at(e.pos, e.it) else d = you:remove_item(e.it) end
        -- unplaced = destroyed; a miss hands back a weightless stub
        if d and d:weight():to_gram() > 0 then
          kg, l = kg + r.kg / #r.items, l + r.l / #r.items
        end
      end
    end
    if kg <= 0 then
      U.msg(you, tr("The metal you chose isn't there any more."), MsgType.bad, nil)
      return nil
    end
    local id, quarters = K.shape(l)
    local t = ItypeId.new(id)
    local slug = gapi.create_item(t, U.new_item_charges(t, 1))   -- a bare 1 = a stray charge
    slug:set_var_str("weight", string.format("%d", math.floor(kg * 1e6 + 0.5)))
    if quarters then slug:set_var_str("volume", string.format("%d", quarters)) end
    map:add_item(you:get_pos_ms(), slug)
    U.msg(you, string.format(tr("Metal shrieks and folds in on itself.  A %.2f kg slug thuds down at your feet."), kg),
      MsgType.good, nil)
    return kg
  end

  local function is_ours(params)
    return params and params.char and params.spell and try(function()
      return params.spell.id:str() == K.ID and U.is_avatar(params.char)
    end, false)
  end

  local try_cast = mod.on_spell_try_cast
  function mod.on_spell_try_cast(params)
    if try_cast and try_cast(params) == false then return false end
    if not is_ours(params) then return end
    guard("choice", K.prepare, params.char)
    if not pending then return false end
  end

  local on_cast = mod.on_spell_cast
  function mod.on_spell_cast(params)
    if is_ours(params) and pending then
      local want = pending
      pending = nil
      guard("cast", K.crush, params.char, want)
    end
    if on_cast then return on_cast(params) end
  end
end
