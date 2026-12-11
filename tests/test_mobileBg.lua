-- mobile.bg: the dealership is added to the map once, and the game's own shop filter lets through
-- only modded German shitboxes and brand new German luxury cars.
return function(T, Mock)
  local it, expect, describe = T.it, T.expect, T.describe

  local function newGame()
    local game = Mock.new()
    game:loadExtension("mobileBg")
    game:hook("onCareerActive", true, false)
    game:tick()
    return game
  end

  local function mobileBgDealers(game, level)
    local r = {}
    for _, d in ipairs(game.facilities[level or game.level].dealerships) do
      if d.id == "mobileBg" then r[#r + 1] = d end
    end
    return r
  end

  -- same as the game's createAggregatedFilters: main filter merged with each sub-filter
  local function aggregatedFilters(seller)
    local r = {}
    for _, sub in ipairs(seller.subFilters) do
      local f = _G.deepcopy(seller.filter)
      _G.tableMergeRecursive(f, sub)
      r[#r + 1] = f
    end
    return r
  end

  local function classify(game)
    local gen = _G.util_configListGenerator
    if not gen.doesVehiclePassFilter then T.skip("needs the game's configListGenerator.lua") end
    local dealer = mobileBgDealers(game)[1]
    local filters = aggregatedFilters(dealer)
    local groups = {}
    for _, v in ipairs(gen.getEligibleVehicles()) do
      local id = v.model_key .. "/" .. v.key
      if gen.doesVehiclePassFilter(v, filters[1]) then groups[id] = "shitbox"
      elseif gen.doesVehiclePassFilter(v, filters[2]) then groups[id] = "luxury"
      else groups[id] = "none" end
    end
    return groups
  end

  describe("mobile.bg", function()
    it("adds one online-only dealership to the current map", function()
      local game = newGame()
      game:ticks(20)
      local list = mobileBgDealers(game)
      expect.eq(#list, 1, "exactly one mobile.bg")
      expect.eq(list[1].name, "mobile.bg")
      expect.eq(list[1].remotePurchaseOnly, true, "online only, delivered to the garage")
      expect.eq(#game.facilities[game.level].dealerships, 2, "the game's own dealership is kept")
    end)

    it("is added again after switching maps", function()
      local game = newGame()
      game:hook("onClientEndMission")
      game.level = "italy"
      game:tick()
      expect.eq(#mobileBgDealers(game, "italy"), 1)
    end)

    it("does nothing outside career mode", function()
      local game = Mock.new({careerActive = false})
      game:loadExtension("mobileBg")
      game:ticks(3)
      expect.eq(game.facilities[game.level], nil)
    end)

    it("preview image exists in the mod", function()
      local game = newGame()
      local preview = mobileBgDealers(game)[1].preview
      expect.truthy(Mock.fileExists(Mock.modFile(preview:sub(2))), "file " .. preview)
    end)

    it("only models built from 2010 on count as modern", function()
      local game = newGame()
      local c = game.configs
      expect.eq(c.ARm4_base.mobileBgModernModel, true, "M4")
      expect.eq(c.porsche992_carrera.mobileBgModernModel, true, "992")
      expect.eq(c.mate30_restomod.mobileBgModernModel, false, "E30 restomod")
      expect.eq(c.Golf4_R32.mobileBgModernModel, false, "Golf 4")
    end)

    it("the game's shop filter sorts cars into shitbox / luxury / nothing", function()
      local game = newGame()
      local g = classify(game)
      local want = {
        ["Golf4/R32"] = "shitbox", ["Golf4/Wag16"] = "shitbox", ["BMW_E36/316i"] = "shitbox",
        ["BMW_E36/328i"] = "shitbox", ["mate30/stock"] = "shitbox",
        ["ARm4/base"] = "luxury", ["Mersedes2016/c63"] = "luxury", ["porsche992/carrera"] = "luxury",
        ["mate30/restomod"] = "none",    -- old platform with a modern config
        ["midrange/base"] = "none",      -- nothing in between
        ["officialde/base"] = "none",    -- official BeamNG car
        ["kuba_octavia/tdi"] = "none",   -- not German
        ["huracan/evo"] = "none",        -- not German
      }
      for id, group in pairs(want) do expect.eq(g[id], group, id) end
    end)

    it("shitboxes sell for scrap money, luxury cars for at least half of new", function()
      local game = newGame()
      if not (game.realModules and game.realModules.career_modules_valueCalculator) then
        T.skip("needs the game's valueCalculator.lua")
      end
      local calc = _G.career_modules_valueCalculator
      local dealer = mobileBgDealers(game)[1]
      local shit, lux = dealer.subFilters[1].whiteList, dealer.subFilters[2].whiteList
      local g = classify(game)
      for _, c in pairs(game.configs) do
        local group = g[c.model_key .. "/" .. c.key]
        if group == "shitbox" then
          -- best case for the buyer's wallet: newest year, lowest mileage
          local price = calc.getAdjustedVehicleBaseValue(c.Value, {mileage = shit.Mileage.min, age = 2023 - c.Years.max})
          expect.truthy(price <= c.Value * 0.25, c.Name .. " costs " .. math.floor(price) .. " of " .. c.Value)
        elseif group == "luxury" then
          local price = calc.getAdjustedVehicleBaseValue(c.Value, {mileage = lux.Mileage.max, age = math.max(0, 2023 - c.Years.max)})
          -- the game prices from 2023, so a model whose newest year is 2018 already counts as 5 years old
          expect.truthy(price >= c.Value * 0.5, c.Name .. " costs " .. math.floor(price) .. " of " .. c.Value)
        end
      end
    end)
  end)
end
