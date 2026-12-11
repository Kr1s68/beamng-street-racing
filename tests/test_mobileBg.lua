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

  local GROUPS = {"shitbox", "midrange", "luxury", "race"}  -- same order as the subFilters

  -- for every eligible config: which listing groups it can appear in, e.g. "shitbox+midrange" or "none"
  local function classify(game)
    local gen = _G.util_configListGenerator
    if not gen.doesVehiclePassFilter then T.skip("needs the game's configListGenerator.lua") end
    local dealer = mobileBgDealers(game)[1]
    local filters = aggregatedFilters(dealer)
    expect.eq(#filters, #GROUPS, "number of listing groups")
    local groups = {}
    for _, v in ipairs(gen.getEligibleVehicles()) do
      local hit = {}
      for i, f in ipairs(filters) do
        if gen.doesVehiclePassFilter(v, f) then hit[#hit + 1] = GROUPS[i] end
      end
      groups[v.model_key .. "/" .. v.key] = #hit > 0 and table.concat(hit, "+") or "none"
    end
    return groups
  end

  local function whiteList(game, group)
    for i, g in ipairs(GROUPS) do
      if g == group then return mobileBgDealers(game)[1].subFilters[i].whiteList end
    end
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

    it("recognises race-spec builds by name", function()
      local race = _G.mobileBg.isRaceSpec
      local function cfg(key, conf) return {key = key, Configuration = conf} end
      expect.truthy(race(cfg("race", "1.8 Race (M)")), "E36 Race")
      expect.truthy(race(cfg("m3_ltw", "3.0 M3 Lightweight (M)")), "E36 M3 LTW")
      expect.truthy(race(cfg("streetdrift", "Street Drift (M)")), "E30 Street Drift")
      expect.truthy(race(cfg("m88_race", "M88 Time Attack (M)")), "E30 Time Attack")
      expect.truthy(race(cfg("DTM Champion", "M4 DTM Champion")), "M4 DTM")
      expect.truthy(race(cfg("992 GT3 (M)", "992 GT3 (M)")), "992 GT3")
      expect.truthy(race({key = "x", ["Config Type"] = "Race"}), "Config Type Race")
      expect.falsy(race(cfg("competiton", "Competition")), "M4 Competition is a road car")
      expect.falsy(race(cfg("318i_touring", "318i Touring (M)")), "E30 Touring is a wagon")
      expect.falsy(race(cfg("R32", "3.2L R32 (M)")), "Golf R32")
    end)

    it("the game's shop filter sorts cars into the four groups, and nothing else", function()
      local game = newGame()
      local g = classify(game)
      local want = {
        ["Golf4/Wag16"] = "shitbox", ["BMW_E36/316i"] = "shitbox", ["BMW_E36/328i"] = "shitbox",
        ["mate30/stock"] = "shitbox",                       -- too cheap a build for mid-range
        ["Golf4/R32"] = "shitbox+midrange", ["mate30/318i_fl"] = "shitbox+midrange",
        ["ARm4/base"] = "luxury", ["Mersedes2016/c63"] = "luxury", ["porsche992/carrera"] = "luxury",
        ["BMW_E36/race"] = "race", ["Mersedes2016/Race"] = "race", ["porsche992/gt3"] = "race",
        ["mate30/restomod"] = "none",    -- old platform with a modern config
        ["midrange/base"] = "none",      -- 2008-2012: neither old nor new
        ["officialde/base"] = "none",    -- official BeamNG car
        ["kuba_octavia/tdi"] = "none",   -- not German
        ["huracan/evo"] = "none",        -- not German
      }
      for id, group in pairs(want) do expect.eq(g[id], group, id) end
    end)

    it("prices: shitboxes scrap money, mid-range $3k-20k, luxury at least half of new", function()
      local game = newGame()
      if not (game.realModules and game.realModules.career_modules_valueCalculator) then
        T.skip("needs the game's valueCalculator.lua")
      end
      local calc = _G.career_modules_valueCalculator
      local function price(value, meters, year) return calc.getAdjustedVehicleBaseValue(value, {mileage = meters, age = math.max(0, 2023 - year)}) end
      local MARKUP = 1.1  -- the shop's price multiplier for a seller without its own personality

      local shit, mid, lux = whiteList(game, "shitbox"), whiteList(game, "midrange"), whiteList(game, "luxury")
      -- mid-range: every year an old car can have (1990-2006) and both mileage ends stay around $3k-20k
      for year = 1990, mid.Years.max do
        local cheapest = price(mid.Value.min, mid.Mileage.max, year) * MARKUP
        local dearest = price(mid.Value.max, mid.Mileage.min, year) * MARKUP
        expect.between(cheapest, 2500, 4000, "cheapest mid-range car from " .. year)
        expect.between(dearest, 17000, 22000, "dearest mid-range car from " .. year)
      end

      local g = classify(game)
      for _, c in pairs(game.configs) do
        local group = g[c.model_key .. "/" .. c.key] or "none"
        if group:find("shitbox", 1, true) then
          -- best case for the buyer's wallet: newest year, lowest mileage
          local p = price(c.Value, shit.Mileage.min, c.Years.max)
          expect.truthy(p <= c.Value * 0.25, c.Name .. " costs " .. math.floor(p) .. " of " .. c.Value)
        elseif group == "luxury" then
          -- the game prices from 2023, so a model whose newest year is 2018 already counts as 5 years old
          local p = price(c.Value, lux.Mileage.max, c.Years.max)
          expect.truthy(p >= c.Value * 0.5, c.Name .. " costs " .. math.floor(p) .. " of " .. c.Value)
        end
      end
    end)
  end)
end
