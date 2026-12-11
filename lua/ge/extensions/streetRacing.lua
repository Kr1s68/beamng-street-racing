-- Street Racing career mod
-- Randomized point-to-point street races against AI, with cash or part bets.
-- Stakes scale with the "Street Racing" career level (attribute key "streetRacing").
-- Open the board from any garage computer, or from the console: streetRacing.openBoard()

local M = {}
M.dependencies = {'util_configListGenerator'}

local im = ui_imgui
local jbeamIO = require('jbeam/io')

local BRANCH_ID = "streetRacing"   -- gameplay/domains/streetRacing -> attribute key "streetRacing"
local FINISH_RADIUS = 20
local COUNTDOWN = 3
local OFFER_COUNT = 5
local MAX_RACE_TIME = 600

-- Per-level rules. Index = career level.
local tiers = {
  { name = "Rookie",    cashMin = 100,   cashMax = 1000,   partMin = nil,   partMax = nil,   oppMin = 2000,  oppMax = 15000,  lenMin = 1000, lenMax = 2000, aggression = 0.9,  skill = 0.65 },
  { name = "Regular",   cashMin = 500,   cashMax = 5000,   partMin = 300,   partMax = 3000,  oppMin = 5000,  oppMax = 30000,  lenMin = 1500, lenMax = 3000, aggression = 1.0,  skill = 0.75 },
  { name = "Contender", cashMin = 2000,  cashMax = 15000,  partMin = 1000,  partMax = 10000, oppMin = 15000, oppMax = 60000,  lenMin = 2000, lenMax = 4000, aggression = 1.1,  skill = 0.85 },
  { name = "Pro",       cashMin = 10000, cashMax = 50000,  partMin = 3000,  partMax = 25000, oppMin = 30000, oppMax = 150000, lenMin = 3000, lenMax = 5000, aggression = 1.2,  skill = 0.95 },
  { name = "Legend",    cashMin = 25000, cashMax = 150000, partMin = 10000, partMax = 60000, oppMin = 60000, oppMax = math.huge, lenMin = 3000, lenMax = 6000, aggression = 1.3,  skill = 1.0 },
}

local opponentNames = {"Nightshift", "Vex", "Duke", "Kilo", "Rook", "Sable", "Torque", "Mara", "Ghost", "Pike", "Juno", "Blitz"}

-- state
local boardOpen = im.BoolPtr(false)
local offers = {}
local offersForInventoryId
local offersStale = true
local selectedOwnPart = {}   -- offerId -> partId
local bossesBeaten = {}      -- bossId -> true, saved with the career
local PINK_UNLOCK_BOSS = "sasho"  -- normal pink slip races unlock after beating this boss
local PINK_CHANCE = 0.3
local race                   -- active race table or nil
local statusMsg
local pendingWonCar          -- {invId, waited}: a won car whose parts the game is still adding
local WON_CAR_TIMEOUT = 15   -- seconds to wait for the game before saving anyway

---------------------------------------------------------------- helpers

local function fmtMoney(v)
  local s = tostring(math.floor(v + 0.5))
  local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  if out:sub(1, 1) == "," then out = out:sub(2) end
  return "$" .. out
end

local function careerReady()
  return career_career and career_career.isActive() and career_modules_inventory and career_modules_playerAttributes
end

local function getLevel()
  local lvl = career_branches and career_branches.getBranchLevel and career_branches.getBranchLevel(BRANCH_ID)
  if type(lvl) ~= "number" or lvl < 1 then lvl = 1 end
  return math.min(lvl, #tiers)
end

local function getTier() return tiers[getLevel()] end

local function getMoney()
  return career_modules_playerAttributes.getAttributeValue("money") or 0
end

-- Returns inventoryId and vehicle object if the player sits in a car they own (not a loaner/rental).
local function getOwnedPlayerVehicle()
  local invId = career_modules_inventory.getCurrentVehicle()
  if not invId then return nil, nil, "Get in your own car." end
  local info = career_modules_inventory.getVehicles()[invId]
  if not info or not info.owned then return nil, nil, "Loaner and rental cars can't race. Use your own car." end
  local vehId = career_modules_inventory.getVehicleIdFromInventoryId(invId)
  local veh = vehId and getObjectByID(vehId)
  if not veh then return nil, nil, "Your car isn't spawned." end
  return invId, veh
end

-- niceName can be a translation table instead of text, so always go through the game's translator
-- and fall back to plain text. Always returns a string.
local function carDisplayName(invId)
  local name = invId and career_modules_inventory.getVehicleNiceNameTranslated(invId)
  if type(name) ~= "string" or name == "" then
    local info = invId and career_modules_inventory.getVehicles()[invId]
    name = info and (type(info.niceName) == "string" and info.niceName or info.model)
  end
  if type(name) ~= "string" or name == "" then name = "your car" end
  return name
end

local function partNiceName(part)
  local d = part.description
  local raw = type(d) == "table" and (d.description or d.name) or part.name
  if type(raw) == "table" then raw = raw.txt or part.name end
  if core_vehicle_partmgmt and core_vehicle_partmgmt.getTranslation and type(raw) == "string" then
    return core_vehicle_partmgmt.getTranslation(raw, "ui.vehicleconfig.information.name.") or raw
  end
  return tostring(raw or part.name)
end

local function partValue(part)
  return career_modules_valueCalculator.getPartValue(part)
end

---------------------------------------------------------------- offer generation

-- playerBase: new price of the player's car config. Opponents are pulled toward the player's
-- class (80% - 160% of it) so a fast player car doesn't only meet slow cars.
local function pickOpponentVehicle(tier, eligible, playerBase)
  local lo, hi = tier.oppMin, tier.oppMax
  if playerBase and playerBase > 0 then
    lo = math.max(lo, playerBase * 0.8)
    hi = math.max(hi, playerBase * 1.6)
  end
  local pool = {}
  for _, v in ipairs(eligible) do
    local value = tonumber(v.Value)  -- some mods store Value as a string
    if value and value >= lo and value <= hi and v.aggregates.Type and v.aggregates.Type.Car then
      table.insert(pool, v)
    end
  end
  if #pool == 0 then pool = eligible end
  if #pool == 0 then return nil end
  local v = pool[math.random(#pool)]
  return { model = v.model_key, config = v.key, name = v.Name or v.model_key, value = tonumber(v.Value) or 0 }
end

-- Finds parts that fit the player's current car (alternatives to what is installed)
-- with a value inside the tier's part range.
local function collectPartCandidates(veh, tier)
  local result = {}
  local vehData = core_vehicle_manager.getVehicleData(veh:getID())
  if not vehData or not vehData.ioCtx or not vehData.config or not vehData.config.partsTree then return result end
  local availableParts = jbeamIO.getAvailableParts(vehData.ioCtx)
  local model = veh:getJBeamFilename()

  local function walk(node, slotName)
    if node.suitablePartNames and node.path and node.path ~= "/" then
      for _, name in ipairs(node.suitablePartNames) do
        if name ~= node.chosenPartName and name ~= "" then
          local jb = jbeamIO.getPart(vehData.ioCtx, name)
          local info = availableParts[name]
          local value = jb and jb.information and jb.information.value
          if value and info and not info.isAuxiliary and value >= tier.partMin and value <= tier.partMax then
            table.insert(result, {
              name = name,
              value = value,
              partCondition = {integrityValue = 1, odometer = 0, visualValue = 1},
              description = shallowcopy(info),
              tags = {},
              containingSlot = node.path,
              partPath = node.path .. name,
              slot = slotName,
              vehicleModel = model,
              year = 2023,
              location = 0,
            })
          end
        end
      end
    end
    if node.children then
      for childSlot, child in pairs(node.children) do walk(child, childSlot) end
    end
  end
  walk(vehData.config.partsTree, "main")
  return result
end

local function generateOffers()
  offers = {}
  selectedOwnPart = {}
  local tier = getTier()
  local eligible = util_configListGenerator.getEligibleVehicles() or {}
  local invId, veh = getOwnedPlayerVehicle()
  offersForInventoryId = invId
  local playerInfo = invId and career_modules_inventory.getVehicles()[invId]
  local playerBase = playerInfo and tonumber(playerInfo.configBaseValue)

  local partCandidates = {}
  if tier.partMin and veh then partCandidates = collectPartCandidates(veh, tier) end

  for i = 1, OFFER_COUNT do
    local opp = pickOpponentVehicle(tier, eligible, playerBase)
    if opp then
      local offer = {
        id = i,
        opponent = opponentNames[math.random(#opponentNames)],
        vehicle = opp,
        length = math.random(tier.lenMin, tier.lenMax),
        kind = "cash",
      }
      -- after Sasho: ~30% of offers are pink slips (their car vs. yours)
      if invId and bossesBeaten[PINK_UNLOCK_BOSS] and math.random() < PINK_CHANCE then
        offer.kind = "pink"
      -- roughly 40% of offers are part bets when the tier allows it
      elseif #partCandidates > 0 and math.random() < 0.4 then
        local part = partCandidates[math.random(#partCandidates)]
        offer.kind = "part"
        offer.theirPart = deepcopy(part)
        offer.theirPartValue = partValue(part)
      else
        offer.bet = im.IntPtr(tier.cashMin)
      end
      table.insert(offers, offer)
    end
  end
end

---------------------------------------------------------------- boss races

-- Boss races are fixed, one-time challenges shown at the top of the board.
local bosses = {
  {
    id = "vikiDrifta",
    opponent = "Viki Drifta - Nai Dobriq",
    vehicle = { model = "Golf4", config = "R32", name = "Volkswagen Golf R32 (MK4)", value = 19686 },
    unlockLevel = 2,
    entryFee = 5000,
    length = 4000,
    aggression = 1.5,       -- normal races use 0.9 - 1.3
    skill = 1.0,
    prizeName = "Stage 3 turbo",
    fallbackCash = 15000,   -- paid instead if your car has no turbo upgrade
  },
  {
    id = "sasho",
    opponent = "Sasho",
    -- 328i M-pack + Stage 3 variable-boost turbo at 22 psi, race ECU, stage 2 internals
    -- (config file: vehicles/BMW_E36/sasho_boss.pc in this mod)
    vehicle = { model = "BMW_E36", config = "sasho_boss", name = "BMW 328i M-pack (E36), Stage 3 turbo", value = 16000 },
    unlockLevel = 3,
    pinkSlip = true,        -- both drivers bet their cars
    entryFee = 0,
    length = 4500,
    aggression = 1.5,
    skill = 1.0,
    prizeName = "Sasho's turbo E36 328i",
  },
}

local SAVE_FILE = "streetRacing.json"

local saveLoaded = false
local function loadSaveData()
  saveLoaded = true
  bossesBeaten = {}
  local _, savePath = career_saveSystem.getCurrentProfile()
  local data = savePath and jsonReadFile(savePath .. "/career/" .. SAVE_FILE)
  if data and data.bossesBeaten then bossesBeaten = data.bossesBeaten end
end

local bossCarCache = {}
local function bossCarInstalled(boss)
  local key = boss.vehicle.model
  if bossCarCache[key] == nil then
    bossCarCache[key] = next(core_vehicles.getModel(key) or {}) ~= nil
  end
  return bossCarCache[key]
end

-- Finds the best turbo upgrade that fits the given car: prefers "stage3"/"stage 3",
-- then "race", then the most valuable part with "turbo" in its name.
local function findTurboPrize(veh)
  local vehData = core_vehicle_manager.getVehicleData(veh:getID())
  if not vehData or not vehData.ioCtx or not vehData.config or not vehData.config.partsTree then return nil end
  local availableParts = jbeamIO.getAvailableParts(vehData.ioCtx)
  local best, bestScore

  local function score(name, value)
    local n = name:lower()
    local s = value or 0
    if n:find("stage_?3") or n:find("stage 3") then s = s + 1e7
    elseif n:find("race") then s = s + 1e6 end
    return s
  end

  local function walk(node, slotName)
    if node.suitablePartNames and node.path and node.path ~= "/" then
      for _, name in ipairs(node.suitablePartNames) do
        if name:lower():find("turbo") and name ~= node.chosenPartName then
          local jb = jbeamIO.getPart(vehData.ioCtx, name)
          local info = availableParts[name]
          if jb and info then
            local value = jb.information and jb.information.value or 0
            local sc = score(name, value)
            if not bestScore or sc > bestScore then
              bestScore = sc
              best = {
                name = name, value = value,
                partCondition = {integrityValue = 1, odometer = 0, visualValue = 1},
                description = shallowcopy(info), tags = {},
                containingSlot = node.path, partPath = node.path .. name, slot = slotName,
                vehicleModel = veh:getJBeamFilename(), year = 2023, location = 0,
              }
            end
          end
        end
      end
    end
    if node.children then
      for childSlot, child in pairs(node.children) do walk(child, childSlot) end
    end
  end
  walk(vehData.config.partsTree, "main")
  return best
end

---------------------------------------------------------------- route

local function pathLength(mapNodes, path)
  local len = 0
  for i = 2, #path do
    local a, b = mapNodes[path[i - 1]], mapNodes[path[i]]
    if not a or not b then return nil end
    len = len + a.pos:distance(b.pos)
  end
  return len
end

local function buildRoute(startPos, minLen, maxLen)
  local mapData = map.getMap()
  if not mapData or not mapData.nodes then return nil end
  local startNode = map.findClosestRoad(startPos)
  if not startNode or not mapData.nodes[startNode] then return nil end

  local names = tableKeys(mapData.nodes)
  local startNodePos = mapData.nodes[startNode].pos
  for _ = 1, 150 do
    local cand = names[math.random(#names)]
    local d = mapData.nodes[cand].pos:distance(startNodePos)
    if d > minLen * 0.4 and d < maxLen then
      local path = map.getPath(startNode, cand)
      if path and #path > 3 then
        local len = pathLength(mapData.nodes, path)
        if len and len >= minLen and len <= maxLen then
          return path, len, mapData.nodes
        end
      end
    end
  end
  return nil
end

---------------------------------------------------------------- stakes

local function addPartBack(part)
  part.location = 0
  career_modules_partInventory.addPartToInventory(part)
end

local function refundStake(r)
  if r.stakeCash and r.stakeCash > 0 then
    career_modules_playerAttributes.addAttributes({money = r.stakeCash}, {tags = {"streetRacing"}, label = "Street race cancelled: bet returned"})
  end
  if r.stakePart then addPartBack(r.stakePart) end
end

local function xpFor(win, r)
  if not win then return 3 end
  local stakeVal = (r.stakeCash or 0) + (r.stakePartValue or 0) + (r.pinkValue or 0)
  return math.min(15 + 5 * getLevel() + math.floor(stakeVal / 500), 80)
end

---------------------------------------------------------------- race lifecycle

local function cleanupRace()
  if not race then return end
  if race.oppId then
    local opp = getObjectByID(race.oppId)
    if opp then opp:delete() end
  end
  if core_groundMarkers then core_groundMarkers.setPath(nil) end
  race = nil
end

local function endRace(result)
  if not race then return end
  local r = race
  if result == "win" then
    local change = {[BRANCH_ID] = xpFor(true, r)}
    local msg
    if r.kind == "pink" or (r.kind == "boss" and r.boss.pinkSlip) then
      -- the opponent's car becomes the player's: keep it, stop its AI, add it to the garage
      local vinfo = r.boss and r.boss.vehicle or r.vehicle
      local opp = getObjectByID(r.oppId)
      local newInvId = opp and career_modules_inventory.addVehicle(r.oppId, nil, {owned = true})
      if newInvId then
        opp:queueLuaCommand('ai.setMode("disabled")')
        local entry = career_modules_inventory.getVehicles()[newInvId]
        if entry then
          entry.configBaseValue = entry.configBaseValue or vinfo.value  -- custom configs have no dealership price
          if r.boss then entry.niceName = vinfo.name end
          -- The game fills these in once the car's parts are loaded, which can be after we save.
          -- Without them the insurance/value code crashes and the career never finishes loading.
          entry.originalParts = entry.originalParts or {}
          entry.changedSlots = entry.changedSlots or {}
        end
        r.oppId = nil  -- so cleanupRace doesn't delete it
        -- Race damage carries over. The game adds the car's parts to the part inventory a few
        -- frames later; saving before that leaves a car that can't be repaired or retrieved.
        pendingWonCar = {invId = newInvId, waited = 0}
        msg = string.format("You beat %s! The %s is yours. It's parked at the finish line.", r.opponent, vinfo.name)
      else
        change.money = vinfo.value
        msg = string.format("You beat %s! The car couldn't be transferred, so you got %s instead.", r.opponent, fmtMoney(vinfo.value))
      end
      if r.boss then
        change[BRANCH_ID] = change[BRANCH_ID] + 150
        bossesBeaten[r.boss.id] = true
      end
    elseif r.kind == "boss" then
      change.money = r.stakeCash  -- entry fee back
      local veh = getObjectByID(r.playerVehId)
      local prize = veh and findTurboPrize(veh)
      if prize then
        addPartBack(prize)
        msg = string.format("You beat %s! Prize: %s (%s) is in your part inventory.", r.opponent, r.boss.prizeName, partNiceName(prize))
      else
        change.money = change.money + r.boss.fallbackCash
        msg = string.format("You beat %s! Your car has no turbo upgrade, so you got %s instead.", r.opponent, fmtMoney(r.boss.fallbackCash))
      end
      change[BRANCH_ID] = change[BRANCH_ID] + 100
      bossesBeaten[r.boss.id] = true
    elseif r.kind == "cash" then
      change.money = r.stakeCash * 2
      msg = string.format("You beat %s! Won %s.", r.opponent, fmtMoney(r.stakeCash))
    else
      if r.stakeCash then change.money = r.stakeCash end
      if r.stakePart then addPartBack(r.stakePart) end
      addPartBack(deepcopy(r.theirPart))
      msg = string.format("You beat %s! Won: %s (check your part inventory).", r.opponent, partNiceName(r.theirPart))
    end
    career_modules_playerAttributes.addAttributes(change, {tags = {"streetRacing", "gameplay"}, label = "Street race won vs " .. r.opponent})
    statusMsg = msg
    ui_message(msg, 8, "streetRacing")
  elseif result == "lose" then
    career_modules_playerAttributes.addAttributes({[BRANCH_ID] = xpFor(false, r)}, {tags = {"streetRacing"}, label = "Street race lost vs " .. r.opponent})
    statusMsg = string.format("%s won. You lost your stake.", r.opponent)
    if r.pinkInventoryId and career_modules_inventory.getVehicles()[r.pinkInventoryId] then
      local carName = carDisplayName(r.pinkInventoryId)
      career_modules_inventory.removeVehicle(r.pinkInventoryId)  -- also puts the player on foot
      statusMsg = string.format("%s won the pink slip race. He took %s.", r.opponent, carName)
    end
    ui_message(statusMsg, 8, "streetRacing")
  else -- "cancel"
    refundStake(r)
    statusMsg = "Race cancelled. Stake returned."
    ui_message(statusMsg, 6, "streetRacing")
  end
  cleanupRace()
  offersStale = true  -- fresh offers next time
  -- lock in the result so it can't be reloaded away (a won car is saved once the game has added it)
  if career_saveSystem and career_saveSystem.saveCurrent and result ~= "cancel" and not pendingWonCar then
    career_saveSystem.saveCurrent()
  end
end

-- Finishes a won car like the game finishes a bought one: registers it with insurance (no policy;
-- you can insure it once it's repaired), then saves. Runs once the game has added the car's parts.
local function finishWonCar()
  local p = pendingWonCar
  pendingWonCar = nil
  if not career_modules_inventory.getVehicles()[p.invId] then return end
  if not p.partsAdded then
    log("W", "streetRacing", "Won car " .. tostring(p.invId) .. ": the game didn't add its parts in time, saving anyway")
  end
  extensions.hook("onVehicleAddedToInventory", {inventoryId = p.invId})
  if career_saveSystem and career_saveSystem.saveCurrent then career_saveSystem.saveCurrent() end
end

local function updatePendingWonCar(dt)
  if not pendingWonCar then return end
  pendingWonCar.waited = pendingWonCar.waited + dt
  if pendingWonCar.partsAdded or pendingWonCar.waited > WON_CAR_TIMEOUT then finishWonCar() end
end

-- game hook: the car's parts are now in the part inventory
local function onAddedVehiclePartsToInventory(invId)
  if pendingWonCar and pendingWonCar.invId == invId then pendingWonCar.partsAdded = true end
end

local function startRace(offer, stake)
  local invId, playerVeh, err = getOwnedPlayerVehicle()
  if not invId then statusMsg = err return false end
  local tier = getTier()

  local path, len, nodes = buildRoute(playerVeh:getPosition(), offer.length * 0.75, offer.length * 1.25)
  if not path then statusMsg = "Couldn't find a route here. Drive onto a main road and try again." return false end

  -- take the stake (escrow)
  if stake.cash and stake.cash > 0 then
    if not career_modules_payment.pay({money = {amount = stake.cash, canBeNegative = false}}, {tags = {"streetRacing"}, label = "Street race bet"}) then
      statusMsg = "Not enough money for that bet." return false
    end
  end
  if stake.partId then
    local inv = career_modules_partInventory.getInventory()
    local p = inv[stake.partId]
    if not p or p.location ~= 0 then
      if stake.cash then career_modules_playerAttributes.addAttributes({money = stake.cash}, {tags = {"streetRacing"}, label = "Street race bet refund"}) end
      statusMsg = "That part is no longer in storage." return false
    end
    stake.part = p
    stake.partValue = partValue(p)
    inv[stake.partId] = nil
  end

  -- start line
  local a = nodes[path[1]]
  -- face the first node at least 15 m away, so a tiny first road segment can't turn the grid sideways
  local b = nodes[path[#path]]
  for i = 2, #path do
    if nodes[path[i]].pos:distance(a.pos) >= 15 then b = nodes[path[i]] break end
  end
  local dir = (b.pos - a.pos):normalized()
  -- the AI must not target waypoints at/next to the start line: it would steer sideways to touch them.
  -- give it only the nodes that are at least 40 m down the road.
  local aiPath = {}
  local acc = 0
  for i = 2, #path do
    acc = acc + nodes[path[i - 1]].pos:distance(nodes[path[i]].pos)
    if acc >= 40 or i == #path then table.insert(aiPath, path[i]) end
  end
  local up = vec3(0, 0, 1)
  local right = dir:cross(up):normalized()
  local lane = math.max(math.min((a.radius or 4) * 0.5, 2.5), 1.8)
  local rot = quatFromDir(dir, up)
  local playerPos = a.pos + right * lane + up * 0.3
  local oppPos = a.pos - right * lane + up * 0.3

  spawn.safeTeleport(playerVeh, playerPos, rot, nil, nil, nil, nil, false)  -- false = don't repair the car
  local opp = core_vehicles.spawnNewVehicle(offer.vehicle.model, {config = offer.vehicle.config, pos = oppPos, rot = rot, autoEnterVehicle = false})
  if not opp then
    race = {stakeCash = stake.cash, stakePart = stake.part}
    endRace("cancel")
    statusMsg = "Opponent car failed to spawn. Stake returned."
    return false
  end

  local finishPos = nodes[path[#path]].pos
  race = {
    kind = offer.kind,
    opponent = offer.opponent,
    oppId = opp:getID(),
    playerVehId = playerVeh:getID(),
    path = path,
    aiPath = aiPath,
    length = len,
    finishPos = finishPos,
    aggression = offer.aggression or tier.aggression,
    skill = offer.skill or tier.skill,
    boss = offer.boss,
    vehicle = offer.vehicle,
    pinkValue = stake.pinkSlip and offer.vehicle.value or nil,
    stakeCash = stake.cash,
    stakePart = stake.part,
    pinkInventoryId = stake.pinkSlip and invId or nil,
    stakePartValue = stake.partValue,
    theirPart = offer.theirPart,
    phase = "countdown",
    timer = COUNTDOWN + 1.5,  -- small delay for spawn/teleport to settle
    lastCount = nil,
    raceTime = 0,
  }

  core_vehicleBridge.executeAction(playerVeh, 'setFreeze', true)
  core_vehicleBridge.executeAction(opp, 'setFreeze', true)
  core_groundMarkers.setPath(finishPos, {clearPathOnReachingTarget = false})
  boardOpen[0] = false
  statusMsg = nil
  return true
end

local function goRace()
  local playerVeh = getObjectByID(race.playerVehId)
  local opp = getObjectByID(race.oppId)
  if playerVeh then core_vehicleBridge.executeAction(playerVeh, 'setFreeze', false) end
  if opp then
    core_vehicleBridge.executeAction(opp, 'setFreeze', false)
    -- racing-line tuning, same formulas the game's own race AI uses (skill 0..1)
    local skill = race.skill or 0.8
    local aiParams = {
      edgeDist = clamp(1.5 - skill * 1.5, 0, 1.5),               -- how close to the road edge it dares to drive
      turnForceCoef = clamp(4 * math.pow(skill, 1.5), 0.01, 10), -- how hard it cuts corners on the racing line
      awarenessForceCoef = clamp(0.25 * math.pow(skill, 1.5), 0.01, 0.5),
    }
    local cfg = {wpTargetList = race.aiPath, aggression = race.aggression, avoidCars = "on", driveInLane = "off"}
    opp:queueLuaCommand('ai.driveUsingPath(' .. serialize(cfg) .. ')')
    opp:queueLuaCommand('ai.setParameters(' .. serialize(aiParams) .. ')')
    opp:queueLuaCommand('ai.setRacing(true)')  -- the game's dedicated racing AI mode
  end
  race.phase = "racing"
  ui_message("GO!", 2, "streetRacing")
end

local function updateRace(dt)
  if not race then return end
  local playerVeh = getObjectByID(race.playerVehId)
  local opp = getObjectByID(race.oppId)

  if not opp then endRace("cancel") return end
  if not playerVeh or be:getPlayerVehicleID(0) ~= race.playerVehId then
    if race.phase == "countdown" then endRace("cancel") else endRace("lose") end
    return
  end

  if race.phase == "countdown" then
    race.timer = race.timer - dt
    local n = math.ceil(race.timer)
    if n <= COUNTDOWN and n >= 1 and n ~= race.lastCount then
      race.lastCount = n
      ui_message(tostring(n), 1, "streetRacing")
    end
    if race.timer <= 0 then goRace() end
    return
  end

  race.raceTime = race.raceTime + dt
  local pd = playerVeh:getPosition():distance(race.finishPos)
  local od = opp:getPosition():distance(race.finishPos)
  if pd < FINISH_RADIUS and (od >= FINISH_RADIUS or pd <= od) then endRace("win") return end
  if od < FINISH_RADIUS then endRace("lose") return end
  if race.raceTime > MAX_RACE_TIME then endRace("cancel") return end

  debugDrawer:drawSphere(race.finishPos + vec3(0, 0, 1), 1.5, ColorF(1, 0.2, 0.2, 0.6))
  ui_message(string.format("vs %s  |  To finish: %dm", race.opponent, math.floor(pd)), 0.5, "streetRacingHud")
end

---------------------------------------------------------------- race meet spots (map)

local SPOT_COUNT = 6
local SPOT_RADIUS = 8
local SPOT_REFRESH = 900     -- seconds before the spots move somewhere else
local SPOT_DRAW_DIST = 900
local spotNames = {"Dockside Lot", "Old Gas Station", "Overpass", "Back Alley", "Industrial Yard", "Parking Deck",
  "Diner Lot", "Warehouse Row", "Quarry Road", "Crossroads", "Rail Yard", "Lookout"}

local spots = {}
local spotsGeneratedAt = nil
local insideSpotId
local currentSpot            -- spot the board was opened from (for the title)
local clock = 0
local overlayOpen = im.BoolPtr(true)

local function generateSpots()
  spots = {}
  spotsGeneratedAt = clock
  local mapData = map.getMap()
  if not mapData or not mapData.nodes then return end
  local veh = getPlayerVehicle(0)
  local center = veh and veh:getPosition() or core_camera.getPosition()
  local names = tableKeys(mapData.nodes)
  if #names == 0 then return end
  local usedNames = {}
  for _ = 1, 600 do
    if #spots >= SPOT_COUNT then break end
    local n = mapData.nodes[names[math.random(#names)]]
    if n and n.radius and n.radius >= 3 then
      local d = n.pos:distance(center)
      if d > 250 and d < 2500 then
        local ok = true
        for _, s in ipairs(spots) do
          if s.pos:distance(n.pos) < 400 then ok = false break end
        end
        if ok then
          local name
          for _ = 1, 10 do
            name = spotNames[math.random(#spotNames)]
            if not usedNames[name] then break end
          end
          usedNames[name] = true
          table.insert(spots, {id = #spots + 1, pos = vec3(n.pos), name = name})
        end
      end
    end
  end
end

local function nearestSpot(pos)
  local best, bestD
  for _, s in ipairs(spots) do
    local d = s.pos:distance(pos)
    if not bestD or d < bestD then best, bestD = s, d end
  end
  return best, bestD
end

local spotFloor = ColorF(1, 0.25, 0.1, 0.30)
local spotBeam  = ColorF(1, 0.25, 0.1, 0.55)
local spotText  = ColorF(1, 1, 1, 1)
local spotTextBg = ColorI(170, 30, 10, 220)

local function updateSpots()
  if not spotsGeneratedAt or #spots == 0 or (clock - spotsGeneratedAt > SPOT_REFRESH and not race and not boardOpen[0]) then
    generateSpots()
  end
  if race then insideSpotId = nil return end

  local camPos = core_camera.getPosition()
  local veh = getPlayerVehicle(0)
  local playerPos = veh and veh:getPosition()
  local nowInside
  for _, s in ipairs(spots) do
    if camPos:distance(s.pos) < SPOT_DRAW_DIST then
      debugDrawer:drawCylinder(s.pos, s.pos + vec3(0, 0, 0.2), SPOT_RADIUS, spotFloor)
      debugDrawer:drawCylinder(s.pos, s.pos + vec3(0, 0, 30), 0.35, spotBeam)
      debugDrawer:drawTextAdvanced(s.pos + vec3(0, 0, 4), String("STREET RACE  -  " .. s.name), spotText, true, false, spotTextBg)
    end
    if playerPos and playerPos:distance(s.pos) < SPOT_RADIUS then nowInside = s end
  end

  -- open the board once each time the player drives into a spot
  if nowInside and nowInside.id ~= insideSpotId then
    currentSpot = nowInside
    offersStale = true
    boardOpen[0] = true
    if core_groundMarkers then core_groundMarkers.setPath(nil) end
  end
  insideSpotId = nowInside and nowInside.id or nil
end

---------------------------------------------------------------- board UI (imgui)

local RED    = im.ImVec4(1, 0.35, 0.3, 1)
local GOLD   = im.ImVec4(1, 0.78, 0.2, 1)
local GREEN  = im.ImVec4(0.3, 0.9, 0.4, 1)
local YELLOW = im.ImVec4(1, 0.8, 0.25, 1)
local CYAN   = im.ImVec4(0.4, 0.85, 1, 1)
local GREY   = im.ImVec4(0.6, 0.6, 0.6, 1)

local function ownStoredParts(minValue)
  local list = {}
  for id, p in pairs(career_modules_partInventory.getInventory()) do
    if p.location == 0 and not career_modules_partInventory.isHiddenInUI(p) then
      local v = partValue(p)
      if v >= minValue then table.insert(list, {id = id, part = p, value = v}) end
    end
  end
  table.sort(list, function(a, b) return a.value < b.value end)
  return list
end

local function bigButton(label, color)
  im.PushStyleColor2(im.Col_Button, color)
  im.PushStyleColor2(im.Col_ButtonHovered, im.ImVec4(color.x * 1.2, color.y * 1.2, color.z * 1.2, 1))
  local pressed = im.Button(label, im.ImVec2(-1, 32))
  im.PopStyleColor(im.Int(2))
  return pressed
end

-- Big coloured banner: is the player ready to race?
local function drawCarBanner(invId, err)
  local ok = invId ~= nil and race == nil
  local bg = ok and im.ImVec4(0.10, 0.35, 0.15, 1) or im.ImVec4(0.45, 0.10, 0.08, 1)
  im.PushStyleColor2(im.Col_ChildBg, bg)
  im.BeginChild1("##carBanner", im.ImVec2(-1, 62), true)
  im.SetWindowFontScale(1.35)
  if race then
    im.Text("RACE IN PROGRESS")
    im.SetWindowFontScale(1)
    im.Text("Finish or abandon your current race first.")
  elseif ok then
    im.Text("READY TO RACE")
    im.SetWindowFontScale(1)
    im.Text("Your car: " .. carDisplayName(invId))
  else
    im.Text("NOT READY: GET IN YOUR OWN CAR")
    im.SetWindowFontScale(1)
    im.Text(err or "You must sit in a car you own.")
  end
  im.SetWindowFontScale(1)
  im.EndChild()
  im.PopStyleColor(im.Int(1))
end

local function drawHeader(lvl, tier, money)
  local _, cur, needed = career_branches.getBranchLevel(BRANCH_ID)
  im.SetWindowFontScale(1.2)
  im.Text(string.format("Level %d: %s", lvl, tier.name))
  im.SetWindowFontScale(1)
  im.SameLine()
  im.TextColored(GREEN, "   Money: " .. fmtMoney(money))

  if lvl < #tiers and type(needed) == "number" and needed > 0 then
    im.PushStyleColor2(im.Col_PlotHistogram, im.ImVec4(0.85, 0.25, 0.15, 1))
    im.ProgressBar(math.max(0, cur) / needed, im.ImVec2(-1, 18), string.format("Street rep %d / %d to %s", math.max(0, cur), needed, tiers[lvl + 1].name))
    im.PopStyleColor(im.Int(1))
  else
    im.TextColored(YELLOW, "Max level reached.")
  end

  im.Text("Cash bets: " .. fmtMoney(tier.cashMin) .. " to " .. fmtMoney(tier.cashMax))
  if tier.partMin then
    im.SameLine()
    im.Text("   Part bets: " .. fmtMoney(tier.partMin) .. " to " .. fmtMoney(tier.partMax))
  else
    im.SameLine()
    im.TextDisabled("   Part bets unlock at level 2")
  end
end

local function drawHelp()
  if im.CollapsingHeader1("How it works") then
    im.BulletText("Pick an offer below. The race starts right where you are: both cars are placed on the nearest road.")
    im.BulletText("Follow the ground markers to the red finish marker. First one there wins.")
    im.BulletText("Cash race: both bet the same amount. Win = you get double back.")
    im.BulletText("Part race: they bet a part that fits your car. Match its value with cash or one of your stored parts.")
    im.BulletText("Won parts go to your part inventory. Install them at a garage parts shop for free.")
    im.BulletText("Leaving your car during a race counts as a loss.")
    if bossesBeaten[PINK_UNLOCK_BOSS] then
      im.BulletText("Pink slip races: bet your car against theirs. Winner keeps both.")
    else
      im.BulletText("Beat Sasho to unlock pink slip races against regular racers.")
    end
    im.BulletText("Find race meets on the map: red light beams. Drive into one to open this board.")
  end
  if im.CollapsingHeader1("All levels") then
    if im.BeginTable("##tiers", 4, bit.bor(im.TableFlags_RowBg, im.TableFlags_Borders)) then
      im.TableSetupColumn("Level")
      im.TableSetupColumn("Rep needed")
      im.TableSetupColumn("Cash bets")
      im.TableSetupColumn("Part bets")
      im.TableHeadersRow()
      local branch = career_branches.getBranchByPath(BRANCH_ID)
      local cur = getLevel()
      for i, t in ipairs(tiers) do
        im.TableNextRow()
        local col = (i == cur) and GREEN or (i < cur and GREY or nil)
        local function cell(txt)
          im.TableNextColumn()
          if col then im.TextColored(col, txt) else im.Text(txt) end
        end
        cell(string.format("%d %s", i, t.name))
        local req = branch and branch.levels and branch.levels[i] and branch.levels[i].requiredValue or 0
        cell(tostring(req))
        cell(fmtMoney(t.cashMin) .. " - " .. fmtMoney(t.cashMax))
        cell(t.partMin and (fmtMoney(t.partMin) .. " - " .. fmtMoney(t.partMax)) or "-")
      end
      im.EndTable()
    end
  end
end

local offerPinkConfirm = {}  -- offerId -> inventoryId waiting for the "are you sure" click

local function drawPinkOffer(offer, canRace)
  local invId = getOwnedPlayerVehicle()
  local carName = carDisplayName(invId)
  local myValue = invId and career_modules_valueCalculator.getInventoryVehicleValue(invId)
  im.Text("They bet: ")
  im.SameLine()
  im.TextColored(GOLD, string.format("their %s (%s)", tostring(offer.vehicle.name), fmtMoney(offer.vehicle.value)))
  im.Text("You bet: ")
  im.SameLine()
  im.TextColored(RED, string.format("your %s%s", carName, myValue and (" (" .. fmtMoney(myValue) .. ")") or ""))
  im.TextDisabled("Winner keeps both cars. Lose, or leave your car mid-race, and yours is gone for good.")

  im.BeginDisabled(not canRace)
  if offerPinkConfirm[offer.id] ~= invId or not invId then
    offerPinkConfirm[offer.id] = nil
    if bigButton("RACE FOR PINK SLIPS##pink" .. offer.id, im.ImVec4(0.6, 0.1, 0.1, 1)) then
      offerPinkConfirm[offer.id] = invId
    end
  else
    im.TextColored(YELLOW, "Are you sure? You are betting your " .. carName .. ".")
    if bigButton("YES, BET MY " .. carName:upper() .. "##pinkyes" .. offer.id, im.ImVec4(0.75, 0.1, 0.1, 1)) then
      offerPinkConfirm[offer.id] = nil
      startRace(offer, {pinkSlip = true})
    end
    if im.Button("Cancel##pinkno" .. offer.id) then offerPinkConfirm[offer.id] = nil end
  end
  im.EndDisabled()
end

local function drawOffer(offer, tier, money, canRace)
  local isPart = offer.kind == "part"
  im.BeginChild1("##offer" .. offer.id, im.ImVec2(-1, 0), true, im.WindowFlags_AlwaysAutoResize)

  if offer.kind == "pink" then im.TextColored(RED, "[PINK SLIP]")
  elseif isPart then im.TextColored(CYAN, "[PART BET]")
  else im.TextColored(GREEN, "[CASH BET]") end
  im.SameLine()
  im.Text(string.format("%s  in a %s", offer.opponent, tostring(offer.vehicle.name)))
  im.TextDisabled(string.format("Opponent car value %s   |   Route %.1f km", fmtMoney(offer.vehicle.value), offer.length / 1000))

  if offer.kind == "pink" then
    drawPinkOffer(offer, canRace)
  elseif not isPart then
    local maxBet = math.min(tier.cashMax, math.floor(money))
    if maxBet < tier.cashMin then
      im.TextColored(RED, string.format("You need at least %s for this level's minimum bet.", fmtMoney(tier.cashMin)))
    else
      offer.bet[0] = math.max(tier.cashMin, math.min(offer.bet[0], maxBet))
      im.PushItemWidth(-1)
      im.SliderInt("##bet" .. offer.id, offer.bet, tier.cashMin, maxBet, "Your bet: $%d")
      im.PopItemWidth()
      im.TextDisabled(string.format("Win: +%s    Lose: -%s", fmtMoney(offer.bet[0]), fmtMoney(offer.bet[0])))
      im.BeginDisabled(not canRace)
      if bigButton("RACE FOR " .. fmtMoney(offer.bet[0]) .. "##go" .. offer.id, im.ImVec4(0.15, 0.5, 0.2, 1)) then
        startRace(offer, {cash = offer.bet[0]})
      end
      im.EndDisabled()
    end
  else
    local needed = offer.theirPartValue
    im.Text("They bet: ")
    im.SameLine()
    im.TextColored(CYAN, string.format("%s (worth %s)", partNiceName(offer.theirPart), fmtMoney(needed)))
    im.TextDisabled("This part fits your current car.")

    im.Spacing()
    im.Text("Option 1: match with cash")
    im.BeginDisabled(not canRace or money < needed)
    if bigButton("BET " .. fmtMoney(needed) .. " CASH##cash" .. offer.id, im.ImVec4(0.15, 0.5, 0.2, 1)) then
      startRace(offer, {cash = math.ceil(needed)})
    end
    im.EndDisabled()
    if money < needed then im.TextColored(RED, "Not enough cash.") end

    im.Spacing()
    im.Text("Option 2: bet one of your stored parts (worth at least " .. fmtMoney(needed) .. ")")
    local parts = ownStoredParts(needed)
    if #parts == 0 then
      im.TextDisabled("You have no stored part worth enough.")
    else
      for _, e in ipairs(parts) do
        local label = string.format("%s (%s)##own%d_%d", partNiceName(e.part), fmtMoney(e.value), offer.id, e.id)
        if im.RadioButton1(label, selectedOwnPart[offer.id] == e.id) then
          selectedOwnPart[offer.id] = e.id
        end
      end
      im.BeginDisabled(not canRace or not selectedOwnPart[offer.id])
      if bigButton("BET SELECTED PART##gopart" .. offer.id, im.ImVec4(0.1, 0.4, 0.55, 1)) then
        startRace(offer, {partId = selectedOwnPart[offer.id]})
      end
      im.EndDisabled()
    end
  end
  im.EndChild()
  im.Spacing()
end


local pinkConfirm = {}  -- bossId -> inventoryId waiting for the "are you sure" click

local function drawBossCard(boss, lvl, money, canRace)
  im.PushStyleColor2(im.Col_ChildBg, im.ImVec4(0.22, 0.16, 0.04, 1))
  im.BeginChild1("##boss" .. boss.id, im.ImVec2(-1, 0), true, im.WindowFlags_AlwaysAutoResize)
  im.SetWindowFontScale(1.25)
  im.TextColored(GOLD, "BOSS RACE: " .. boss.opponent)
  im.SetWindowFontScale(1)
  im.Text(string.format("Car: %s   |   Route %.1f km   |   Very fast, very hard to beat", boss.vehicle.name, boss.length / 1000))
  im.Text("Prize: ")
  im.SameLine()
  if boss.pinkSlip then
    im.TextColored(GOLD, boss.prizeName)
    im.TextColored(RED, "PINK SLIP RACE: you bet the car you're sitting in. Lose (or leave your car mid-race) and it's gone for good.")
  else
    im.TextColored(GOLD, boss.prizeName .. " for your car")
    im.TextDisabled(string.format("Entry fee %s (returned if you win). No turbo upgrade for your car = %s cash instead.", fmtMoney(boss.entryFee), fmtMoney(boss.fallbackCash)))
  end

  if bossesBeaten[boss.id] then
    im.TextColored(GREEN, "BEATEN - prize claimed.")
  elseif lvl < boss.unlockLevel then
    im.TextColored(GREY, string.format("LOCKED - reach level %d (%s) to challenge him.", boss.unlockLevel, tiers[boss.unlockLevel].name))
  elseif not bossCarInstalled(boss) then
    im.TextColored(RED, "The mod for his car (model '" .. boss.vehicle.model .. "') is not installed.")
  elseif boss.pinkSlip then
    local invId = getOwnedPlayerVehicle()
    local carName = carDisplayName(invId)
    im.BeginDisabled(not canRace)
    if pinkConfirm[boss.id] ~= invId or not invId then
      pinkConfirm[boss.id] = nil
      if bigButton("CHALLENGE " .. boss.opponent:upper() .. " FOR PINK SLIPS##goboss" .. boss.id, im.ImVec4(0.6, 0.1, 0.1, 1)) then
        pinkConfirm[boss.id] = invId
      end
    else
      im.TextColored(YELLOW, "Are you sure? You are betting your " .. carName .. ".")
      if bigButton("YES, BET MY " .. carName:upper() .. "##confirmboss" .. boss.id, im.ImVec4(0.75, 0.1, 0.1, 1)) then
        pinkConfirm[boss.id] = nil
        startRace({
          kind = "boss", boss = boss, opponent = boss.opponent, vehicle = boss.vehicle,
          length = boss.length, aggression = boss.aggression, skill = boss.skill,
        }, {pinkSlip = true})
      end
      if im.Button("Cancel##cancelboss" .. boss.id) then pinkConfirm[boss.id] = nil end
    end
    im.EndDisabled()
  else
    if money < boss.entryFee then im.TextColored(RED, "Not enough money for the entry fee.") end
    im.BeginDisabled(not canRace or money < boss.entryFee)
    if bigButton("CHALLENGE " .. boss.opponent:upper() .. " (" .. fmtMoney(boss.entryFee) .. ")##goboss" .. boss.id, im.ImVec4(0.6, 0.42, 0.05, 1)) then
      startRace({
        kind = "boss", boss = boss, opponent = boss.opponent, vehicle = boss.vehicle,
        length = boss.length, aggression = boss.aggression, skill = boss.skill,
      }, {cash = boss.entryFee})
    end
    im.EndDisabled()
  end
  im.EndChild()
  im.PopStyleColor(im.Int(1))
  im.Spacing()
end

local function drawBoard()
  if not boardOpen[0] then return end
  im.SetNextWindowSize(im.ImVec2(600, 720), im.Cond_FirstUseEver)
  local title = currentSpot and ("Street Racing - " .. currentSpot.name .. "###streetRacingBoard") or "Street Racing###streetRacingBoard"
  if im.Begin(title, boardOpen) then
    local lvl = getLevel()
    local tier = tiers[lvl]
    local money = getMoney()
    local invId, _, err = getOwnedPlayerVehicle()
    local canRace = invId ~= nil and race == nil

    drawCarBanner(invId, err)
    if statusMsg then
      im.TextColored(YELLOW, statusMsg)
    end
    drawHeader(lvl, tier, money)
    drawHelp()
    im.Separator()

    if invId ~= offersForInventoryId or offersStale then
      offersStale = false
      generateOffers()
    end
    im.Text(string.format("Offers (%d)", #offers))
    im.SameLine()
    if im.SmallButton("Refresh offers") then generateOffers() end
    if not invId then
      im.TextDisabled("Part and pink slip bets show up once you sit in your own car.")
    end

    for _, boss in ipairs(bosses) do drawBossCard(boss, lvl, money, canRace) end
    for _, offer in ipairs(offers) do drawOffer(offer, tier, money, canRace) end
  end
  im.End()
  if not boardOpen[0] then currentSpot = nil end
end

-- Small corner widget: nearest race meet + GPS
local function drawOverlay()
  if not overlayOpen[0] or race or boardOpen[0] or #spots == 0 then return end
  local veh = getPlayerVehicle(0)
  if not veh then return end
  local spot, dist = nearestSpot(veh:getPosition())
  if not spot then return end

  im.SetNextWindowPos(im.ImVec2(20, 160), im.Cond_FirstUseEver)
  im.SetNextWindowBgAlpha(0.75)
  local flags = bit.bor(im.WindowFlags_NoDecoration, im.WindowFlags_AlwaysAutoResize, im.WindowFlags_NoFocusOnAppearing)
  if im.Begin("##streetRacingOverlay", nil, flags) then
    im.TextColored(RED, "STREET RACE MEET")
    im.Text(string.format("%s  -  %d m", spot.name, math.floor(dist)))
    if im.SmallButton("Set GPS") then core_groundMarkers.setPath(spot.pos) end
    im.SameLine()
    if im.SmallButton("Open board") then
      currentSpot = nil
      offersStale = true
      boardOpen[0] = true
    end
    im.SameLine()
    if im.SmallButton("Hide") then overlayOpen[0] = false end
  end
  im.End()
end

---------------------------------------------------------------- public / hooks

local function openBoard()
  if not careerReady() then log("W", "streetRacing", "Career mode is not active.") return end
  currentSpot = nil
  offersStale = true
  boardOpen[0] = true
end

local function toggleOverlay()
  overlayOpen[0] = not overlayOpen[0]
end

local function onUpdate(dtReal, dtSim, dtRaw)
  if not careerReady() then return end
  clock = clock + dtReal
  if not saveLoaded then loadSaveData() end  -- also covers a Lua reload mid-career
  updatePendingWonCar(dtReal)
  if race then updateRace(dtSim) end
  updateSpots()
  drawBoard()
  drawOverlay()
end

local function onComputerAddFunctions(menuData, computerFunctions)
  local fn = {
    id = "streetRacing",
    label = "Street Racing",
    order = 50,
    callback = function()
      career_modules_computer.closeMenu()
      openBoard()
    end,
  }
  if not menuData.hasBoughtStarterVehicle then
    fn.disabled = true
    fn.reason = career_modules_computer.reasons and career_modules_computer.reasons.hasBoughtStarterVehicle
  end
  computerFunctions.general[fn.id] = fn
end

local function resetAll()
  pendingWonCar = nil
  if race then refundStake(race) end
  cleanupRace()
  boardOpen[0] = false
  offersStale = true
  spots = {}
  spotsGeneratedAt = nil
  insideSpotId = nil
  currentSpot = nil
  saveLoaded = false
end

-- Older versions of this mod could save a won car before the game had filled in its part data.
-- Fill the missing tables so the game's value/insurance code doesn't crash on it.
local function repairWonCars()
  if not career_modules_inventory then return end
  for _, entry in pairs(career_modules_inventory.getVehicles() or {}) do
    if entry.originalParts == nil then entry.originalParts = {} end
    if entry.changedSlots == nil then entry.changedSlots = {} end
  end
end

local function onCareerActive(active)
  if active then
    repairWonCars()
    loadSaveData()
  else
    resetAll()
  end
end

local function onSaveCurrentProfile(currentSavePath)
  career_saveSystem.jsonWriteFileSafe(currentSavePath .. "/career/" .. SAVE_FILE, {bossesBeaten = bossesBeaten}, true)
end

local function onClientEndMission()
  resetAll()
end

M.openBoard = openBoard
M.toggleOverlay = toggleOverlay
M.regenerateSpots = function() generateSpots() end
M.getLevel = getLevel
M.onUpdate = onUpdate
M.onComputerAddFunctions = onComputerAddFunctions
M.onCareerActive = onCareerActive
M.onAddedVehiclePartsToInventory = onAddedVehiclePartsToInventory
M.onSaveCurrentProfile = onSaveCurrentProfile
M.onClientEndMission = onClientEndMission

return M
