-- Street racing: the board UI, every race type from start to finish, bosses, saving and loading.
return function(T, Mock)
  local it, expect, describe = T.it, T.expect, T.describe
  local vec3 = Mock.vec3
  local EXT = {"streetRacing", "mobileBg"}

  -- a career game with the mod loaded and the player sitting in their own car
  local function newGame(o)
    o = o or {}
    math.randomseed(o.seed or 1)
    local game = Mock.new({money = o.money, rep = o.rep})
    for _, n in ipairs(EXT) do game:loadExtension(n) end
    game:hook("onCareerActive", true, false)
    if not o.noCar then game:givePlayerCar(o.car) end
    return game, game.extensions.streetRacing
  end

  local function openBoard(game)
    game.extensions.streetRacing.openBoard()
    game:tick()
  end

  local function newestObject(game)
    local best
    for id, obj in pairs(game.objects) do if not best or id > best.id then best = obj end end
    return best
  end

  local function finishPos(game)
    for i = #game.groundMarkerPaths, 1, -1 do
      if game.groundMarkerPaths[i] then return game.groundMarkerPaths[i] end
    end
  end

  -- click a button on the board, then wait out the countdown; returns the opponent
  local function startRace(game, ...)
    for _, label in ipairs({...}) do
      game:click(label)
      game:tick()
    end
    local opp = newestObject(game)
    game:ticks(6, 1)  -- 3 s countdown + 1.5 s settle time
    return opp
  end

  local function playerWins(game)
    game:moveTo(game:playerObject(), finishPos(game))
    game:tick()
  end

  local function opponentWins(game, opp)
    game:moveTo(opp, finishPos(game))
    game:tick()
  end

  local function nodeIndex(name) return tonumber(name:sub(2)) end

  local function refreshUntil(game, text, tries)
    for _ = 1, tries or 40 do
      for _, s in ipairs(game:texts()) do
        if s:find(text, 1, true) then return true end
      end
      game:click("Refresh offers")
      game:tick()
    end
    return false
  end

  describe("board", function()
    it("opens and shows level 1 limits and a READY banner", function()
      local game = newGame()
      openBoard(game)
      expect.contains(game.ui.windows, "Street Racing")
      expect.contains(game:texts(), "READY TO RACE")
      expect.contains(game:texts(), "Level 1: Rookie")
      expect.contains(game:texts(), "Cash bets: $100 to $1,000")
      expect.contains(game:texts(), "Part bets unlock at level 2")
      expect.contains(game:texts(), "Offers (5)")
    end)

    it("shows NOT READY and disables racing in a loaner car", function()
      local game = newGame({car = {owned = false}})
      openBoard(game)
      expect.contains(game:texts(), "NOT READY: GET IN YOUR OWN CAR")
      expect.contains(game:texts(), "Loaner and rental cars can't race")
      game:click("RACE FOR $")
      expect.errors(function() game:tick() end, "clicked a disabled button")
    end)

    it("shows NOT READY on foot", function()
      local game = newGame({noCar = true})
      openBoard(game)
      expect.contains(game:texts(), "NOT READY: GET IN YOUR OWN CAR")
    end)

    it("blocks bets when money is below the level minimum", function()
      local game = newGame({money = 50})
      openBoard(game)
      expect.contains(game:texts(), "You need at least $100")
    end)

    it("bet slider stays inside the level's limits and your money", function()
      local game = newGame({money = 700})
      openBoard(game)
      expect.truthy(#game.ui.sliders > 0, "has bet sliders")
      for _, s in ipairs(game.ui.sliders) do
        expect.eq(s.min, 100, "min bet")
        expect.eq(s.max, 700, "max bet = your money")
      end
    end)

    it("draws a car name that is a translation table (the old line-887 crash)", function()
      local game = newGame({rep = 300, car = {niceName = {txt = "vehicle.e36"}}})
      game.brokenTranslator = true  -- translator returns nothing, forcing the fallback
      openBoard(game)
      game:click("CHALLENGE SASHO")
      game:ticks(2)  -- the confirm prompt shows on the frame after the click
      expect.contains(game:buttonLabels(), "YES, BET MY PICKUP")
    end)

    it("opponents are matched to the player's car value", function()
      local game = newGame({car = {value = 20000}})
      openBoard(game)
      for _, s in ipairs(game:texts()) do
        local v = s:match("Opponent car value %$([%d,]+)")
        if v then expect.between(tonumber((v:gsub(",", ""))), 16000, 32000, "opponent value") end
      end
    end)

    it("game computer gets a Street Racing button that opens the board", function()
      local game, sr = newGame()
      local fns = {general = {}}
      sr.onComputerAddFunctions({hasBoughtStarterVehicle = true}, fns)
      local fn = fns.general.streetRacing
      expect.truthy(fn, "button added")
      expect.falsy(fn.disabled, "enabled")
      fn.callback()
      game:tick()
      expect.contains(game.ui.windows, "Street Racing")

      local fns2 = {general = {}}
      sr.onComputerAddFunctions({hasBoughtStarterVehicle = false}, fns2)
      expect.truthy(fns2.general.streetRacing.disabled, "disabled before buying a car")
    end)
  end)

  describe("cash race", function()
    it("takes the bet, places both cars, and pays double on a win", function()
      local game = newGame()
      openBoard(game)
      local opp = startRace(game, "RACE FOR $100")
      expect.eq(game.payments[1].amount, 100, "bet paid")
      expect.eq(game.teleports[1].resetVehicle, false, "teleport must not repair the car")
      expect.truthy(opp and opp.id ~= game.playerVehId, "opponent spawned")
      expect.contains(game.messages, "GO!")

      playerWins(game)
      expect.eq(game.attributes.money, 10000 - 100 + 200, "money after win")
      expect.eq(game.attributes.streetRacing, 20, "street rep for the win")
      expect.falsy(game.objects[opp.id], "opponent removed after the race")
      expect.eq(game.saveCount, 1, "game saved after the race")
    end)

    it("AI gets a racing path that starts at least 40 m down the road", function()
      local game = newGame()
      openBoard(game)
      local opp = startRace(game, "RACE FOR $100")
      local drive
      for _, c in ipairs(opp.commands) do if c:find("driveUsingPath", 1, true) then drive = c end end
      expect.truthy(drive, "ai.driveUsingPath sent")
      expect.contains(opp.commands, "ai.setRacing(true)")
      local first = drive:match('%[1%]="(n%d+)"')
      local startNode = _G.map.findClosestRoad(game.teleports[1].pos)
      expect.truthy(math.abs(nodeIndex(first) - nodeIndex(startNode)) * 25 >= 40, "first waypoint distance")
    end)

    it("loses the bet when the opponent finishes first", function()
      local game = newGame()
      openBoard(game)
      local opp = startRace(game, "RACE FOR $100")
      opponentWins(game, opp)
      expect.eq(game.attributes.money, 9900)
      expect.eq(game.attributes.streetRacing, 3, "small rep for trying")
    end)

    it("leaving the car mid-race is a loss, during the countdown a refund", function()
      local game = newGame()
      openBoard(game)
      startRace(game, "RACE FOR $100")
      game:exitVehicle()
      game:tick()
      expect.eq(game.attributes.money, 9900, "lost")

      game = newGame()
      openBoard(game)
      game:click("RACE FOR $100")
      game:tick()
      game:exitVehicle()
      game:tick()
      expect.eq(game.attributes.money, 10000, "refunded")
    end)

    it("times out after 10 minutes and refunds", function()
      local game = newGame()
      openBoard(game)
      startRace(game, "RACE FOR $100")
      game:tick(601)
      expect.eq(game.attributes.money, 10000)
      expect.contains(game.messages, "Race cancelled")
    end)
  end)

  describe("part race", function()
    it("level 2 offers a part that fits your car; matching with cash wins it", function()
      local game = newGame({rep = 100, seed = 3})
      openBoard(game)
      expect.truthy(refreshUntil(game, "[PART BET]"), "a part bet appears")
      expect.contains(game:texts(), "wheel_b")
      startRace(game, " CASH")
      local paid = game.payments[1].amount
      playerWins(game)
      expect.eq(game.attributes.money, 10000, "cash stake returned (" .. paid .. ")")
      local won
      for _, p in pairs(game.parts.list) do if p.name == "wheel_b" and p.location == 0 then won = p end end
      expect.truthy(won, "wheel_b in the part inventory")
    end)

    it("betting a stored part and losing takes the part", function()
      local game = newGame({rep = 100, seed = 3})
      local partId = game:addStoredPart({name = "big_spoiler", value = 3000})
      openBoard(game)
      expect.truthy(refreshUntil(game, "[PART BET]"), "a part bet appears")
      game:click("big_spoiler")
      game:tick()
      local opp = startRace(game, "BET SELECTED PART")
      expect.falsy(game.parts.list[partId], "part held as the stake")
      opponentWins(game, opp)
      for _, p in pairs(game.parts.list) do expect.falsy(p.name == "big_spoiler", "part is gone") end
    end)
  end)

  describe("boss: Viki Drifta", function()
    it("is locked at level 1", function()
      local game = newGame()
      openBoard(game)
      expect.contains(game:texts(), "LOCKED - reach level 2")
    end)

    it("says when the Golf mod is missing", function()
      local game = newGame({rep = 100})
      game.models.Golf4 = nil
      openBoard(game)
      expect.contains(game:texts(), "model 'Golf4'")
    end)

    it("prize is the stage 3 turbo for your car, fee returned, saved as beaten", function()
      local game = newGame({rep = 100})
      openBoard(game)
      local opp = startRace(game, "CHALLENGE VIKI")
      expect.eq(opp.model, "Golf4")
      expect.eq(opp.config, "R32")
      playerWins(game)
      expect.eq(game.attributes.money, 10000, "entry fee returned")
      local turbo
      for _, p in pairs(game.parts.list) do if p.name == "turbo_stage3" then turbo = p end end
      expect.truthy(turbo, "stage 3 turbo (not the pricier race turbo) in inventory")
      local saved = game.fs[game.savePath .. "/career/streetRacing.json"]
      expect.truthy(saved and saved.bossesBeaten.vikiDrifta, "saved as beaten")
    end)
  end)

  describe("boss: Sasho (pink slips)", function()
    it("asks for confirmation before betting your car", function()
      local game = newGame({rep = 300})
      openBoard(game)
      game:click("CHALLENGE SASHO")
      game:ticks(2)
      expect.contains(game:texts(), "Are you sure? You are betting your Gavril D-Series")
      game:click("Cancel")
      game:ticks(2)
      expect.contains(game:buttonLabels(), "CHALLENGE SASHO FOR PINK SLIPS")
    end)

    it("winning gives you his E36", function()
      local game = newGame({rep = 300})
      openBoard(game)
      local opp = startRace(game, "CHALLENGE SASHO", "YES, BET MY")
      expect.eq(opp.config, "sasho_boss")
      playerWins(game)

      local won
      for id, v in pairs(game.inventory.vehicles) do if v.model == "BMW_E36" then won = v end end
      expect.truthy(won, "E36 in your garage")
      expect.eq(won.owned, true)
      expect.eq(won.niceName, "BMW 328i M-pack (E36), Stage 3 turbo")
      expect.eq(won.configBaseValue, 16000)
      expect.truthy(game.objects[opp.id], "his car stays in the world (it's yours now)")
      expect.contains(opp.commands, 'ai.setMode("disabled")')
    end)

    it("losing takes your car", function()
      local game = newGame({rep = 300})
      openBoard(game)
      local opp = startRace(game, "CHALLENGE SASHO", "YES, BET MY")
      opponentWins(game, opp)
      local count = 0
      for _ in pairs(game.inventory.vehicles) do count = count + 1 end
      expect.eq(count, 0, "your car is gone")
      expect.contains(game.messages, "took Gavril D-Series")
    end)
  end)

  describe("pink slip races after Sasho", function()
    local function gameAfterSasho()
      local game = newGame({rep = 300, seed = 5})
      game.fs[game.savePath .. "/career/streetRacing.json"] = {bossesBeaten = {sasho = true}}
      game:hook("onCareerActive", true, false)
      return game
    end

    it("are not offered before Sasho is beaten", function()
      local game = newGame({rep = 300, seed = 5})
      openBoard(game)
      expect.falsy(refreshUntil(game, "[PINK SLIP]", 30), "no pink slip offers")
    end)

    it("win an NPC's car", function()
      local game = gameAfterSasho()
      openBoard(game)
      expect.truthy(refreshUntil(game, "[PINK SLIP]"), "pink slip offer appears")
      local opp = startRace(game, "RACE FOR PINK SLIPS", "YES, BET MY")
      playerWins(game)
      local won = game.inventory.vehicles[game.inventory.nextId - 1]
      expect.eq(won.model, opp.model, "their car is yours")
      expect.type(won.originalParts, "table", "has part data before the parts finish loading")
      game:finishPartLoading()
      game:tick()
      local ok, err = game:reloadCareer(EXT, "gameFirst")
      expect.truthy(ok, "career loads: " .. tostring(err))
    end)
  end)

  describe("vehicle exchange (won cars)", function()
    -- win Sasho's car; his car takes race damage on the given parts first
    local function winSasho(damagedParts)
      local game = newGame({rep = 300})
      openBoard(game)
      local opp = startRace(game, "CHALLENGE SASHO", "YES, BET MY")
      if damagedParts then game:damage(opp, damagedParts) end
      playerWins(game)
      return game, game.inventory.nextId - 1, opp
    end

    local FRONT_CRASH = {"/body/body", "/body/hood/hood", "/body/fender_L/fender_L", "/body/door_FL/door_FL"}

    it("waits for the game to add the car's parts before saving", function()
      local game, invId = winSasho()
      expect.eq(game.saveCount, 0, "not saved yet: parts still loading")
      game:finishPartLoading()
      game:tick()
      expect.eq(game.saveCount, 1, "saved once the parts are in")
      local saved = game.fs[game.savePath .. "/career/partInventory.json"]
      local count = 0
      for _, p in pairs(saved) do if p.location == invId then count = count + 1 end end
      expect.eq(count, 6, "all of the won car's parts are in the saved part inventory")
    end)

    it("registers the won car with insurance like a bought car (no policy yet)", function()
      local game, invId = winSasho()
      game:finishPartLoading()
      game:tick()
      expect.truthy(game.invVehs[invId], "insurance knows the car")
      expect.eq(game.invVehs[invId].insuranceId, -1, "uninsured until you buy a policy")
      expect.truthy(game.fs[game.savePath .. "/career/insurance.json"][invId], "saved")
    end)

    it("race damage carries over to the car you win", function()
      local game, invId = winSasho(FRONT_CRASH)
      game:finishPartLoading()
      game:tick()
      expect.eq(game.inventory.vehicles[invId].partConditions["/body/hood/hood"].integrityValue, 0, "hood broken")
      expect.truthy(game:needsRepair(invId), "needs repair")
      expect.eq(game.fs[game.savePath .. "/career/vehicles/" .. invId .. ".json"].partConditions["/body/hood/hood"].integrityValue, 0, "damage saved")
    end)

    it("a damaged won car can be repaired, then no longer needs repair", function()
      local game, invId = winSasho(FRONT_CRASH)
      game:finishPartLoading()
      game:tick()
      expect.noError(function() game:repair(invId) end, "repair")
      expect.falsy(game:needsRepair(invId), "repaired")
    end)

    it("a damaged won car can be repaired after saving and loading the career", function()
      local game, invId = winSasho(FRONT_CRASH)
      game:finishPartLoading()
      game:tick()
      local ok, err = game:reloadCareer(EXT, "gameFirst")
      expect.truthy(ok, "career loads: " .. tostring(err))
      expect.truthy(game:needsRepair(invId), "still damaged after loading")
      expect.noError(function() game:repair(invId) end, "repair after loading")
      expect.falsy(game:needsRepair(invId))
    end)

    it("the old behaviour (saving before the parts are in) is what made the car unrepairable", function()
      local game, invId = winSasho(FRONT_CRASH)
      game:finishPartLoading()
      -- simulate the old save timing: a save that has the car but not its parts
      game:save()
      local fsParts = game.fs[game.savePath .. "/career/partInventory.json"]
      for id, p in pairs(fsParts) do if p.location == invId then fsParts[id] = nil end end
      expect.truthy(game:reloadCareer(EXT, "gameFirst"))
      expect.errors(function() game:repair(invId) end, "not in the part inventory", "the in-game crash")
    end)

    it("still saves if the game never reports the parts (after 15 s)", function()
      local game, invId = winSasho()
      game:ticks(10, 1)
      expect.eq(game.saveCount, 0)
      game:ticks(6, 1)
      expect.eq(game.saveCount, 1, "saved after the timeout")
      expect.truthy(game.invVehs[invId], "and registered with insurance")
    end)

    it("an undamaged won car doesn't need repair", function()
      local game, invId = winSasho()
      game:finishPartLoading()
      game:tick()
      expect.falsy(game:needsRepair(invId))
    end)

    it("losing a pink slip removes your car and its parts", function()
      local game = newGame({rep = 300})
      local myInv = game.inventory.current
      game.parts.list[99] = {name = "mine", location = myInv, partPath = "/body/mine", containingSlot = "/body/"}
      openBoard(game)
      local opp = startRace(game, "CHALLENGE SASHO", "YES, BET MY")
      opponentWins(game, opp)
      expect.falsy(game.inventory.vehicles[myInv], "car gone")
      expect.falsy(game.parts.list[99], "its parts gone")
      expect.eq(game.saveCount, 1, "saved")
    end)
  end)

  describe("saves", function()
    it("an old broken save (car without part data) is what froze the loading screen", function()
      local game = newGame()
      game.fs[game.savePath .. "/career/vehicles/7.json"] = {id = 7, model = "BMW_E36", owned = true, configBaseValue = 16000, config = {}, partConditions = {}}
      local ok, err = game:reloadCareer({}, "gameFirst")
      expect.falsy(ok, "the game's own code crashes on it")
      expect.truthy(tostring(err):find("pairs", 1, true), "same error as in beamng.log: " .. tostring(err))
    end)

    it("the mod repairs such a save when it loads first", function()
      local game = newGame()
      game.fs[game.savePath .. "/career/vehicles/7.json"] = {id = 7, model = "BMW_E36", owned = true, configBaseValue = 16000, config = {}, partConditions = {}}
      local ok, err = game:reloadCareer(EXT)
      expect.truthy(ok, tostring(err))
    end)

    it("beaten bosses survive save and reload", function()
      local game = newGame({rep = 100})
      openBoard(game)
      startRace(game, "CHALLENGE VIKI")
      playerWins(game)
      expect.truthy(game:reloadCareer(EXT))
      game:givePlayerCar()
      openBoard(game)
      expect.contains(game:texts(), "BEATEN - prize claimed.")
    end)
  end)

  describe("race meets on the map", function()
    it("shows the nearest meet and opens the board when you drive into one", function()
      local game = newGame()
      game:tick()
      expect.contains(game:texts(), "STREET RACE MEET")
      local opened
      for i = 30, 120 do
        game:moveTo(game:playerObject(), vec3(i * 25, 0, 0))
        game:tick()
        if game.ui.windows[1] and game.ui.windows[1]:find("Street Racing - ", 1, true) then opened = game.ui.windows[1] break end
      end
      expect.truthy(opened, "board opened at a meet")
    end)
  end)
end
