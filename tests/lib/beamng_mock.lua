-- A fake BeamNG career environment for running the mod's extensions outside the game.
--
-- Where the real game is installed, the mock loads the game's OWN Lua for the parts that matter:
--   * career/modules/valueCalculator.lua  (car/part prices; this is what crashed on the broken save)
--   * util/configListGenerator.lua        (the car shop's listing filter, used by mobile.bg)
--   * the imgui binding files              (so the mod can only call imgui functions that really exist)
-- Everything else (inventory, money, map, vehicles, saving) is simulated here.
--
-- Strict mode: reading a global that doesn't exist, or writing any global, is an error.
-- That catches typos and use-before-declare bugs (like using a local before its line).

local Mock = {}
Mock.__index = Mock

local cfg = {modRoot = ".", gameDir = nil}

function Mock.configure(opts)
  for k, v in pairs(opts) do cfg[k] = v end
end

local function fileExists(p)
  local f = p and io.open(p, "rb")
  if f then f:close() return true end
  return false
end

local function gameFile(rel)
  if not cfg.gameDir then return nil end
  local p = cfg.gameDir .. "/" .. rel
  return fileExists(p) and p or nil
end
Mock.gameFile = gameFile
Mock.fileExists = fileExists
function Mock.modFile(rel) return cfg.modRoot .. "/" .. rel end
function Mock.hasGame() return gameFile("lua/ge/extensions/career/modules/valueCalculator.lua") ~= nil end

---------------------------------------------------------------- generic helpers (same names as the game's)

local function deepcopy(o, seen)
  if type(o) ~= "table" then return o end
  seen = seen or {}
  if seen[o] then return seen[o] end
  local c = {}
  seen[o] = c
  for k, v in pairs(o) do c[deepcopy(k, seen)] = deepcopy(v, seen) end
  return setmetatable(c, getmetatable(o))
end

local function shallowcopy(o)
  local c = {}
  for k, v in pairs(o) do c[k] = v end
  return c
end

local function tableKeys(t)
  local r = {}
  for k in pairs(t) do r[#r + 1] = k end
  table.sort(r, function(a, b) return tostring(a) < tostring(b) end)  -- deterministic order
  return r
end

local function tableMergeRecursive(a, b)
  for k, v in pairs(b) do
    if type(v) == "table" and type(a[k]) == "table" then tableMergeRecursive(a[k], v)
    else a[k] = deepcopy(v) end
  end
  return a
end

local function serialize(v)
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t ~= "table" then return tostring(v) end
  local parts = {}
  for k, val in pairs(v) do
    local key = type(k) == "string" and k:match("^[%a_][%w_]*$") and k or ("[" .. serialize(k) .. "]")
    parts[#parts + 1] = key .. "=" .. serialize(val)
  end
  table.sort(parts)
  return "{" .. table.concat(parts, ",") .. "}"
end

-- what survives a trip through a JSON save file: no functions, no metatables
local function jsonRoundTrip(o)
  if type(o) == "function" then return nil end
  if type(o) ~= "table" then return o end
  local c = {}
  for k, v in pairs(o) do
    if type(v) ~= "function" then c[k] = jsonRoundTrip(v) end
  end
  return c
end

---------------------------------------------------------------- vec3

local V = {}
V.__index = V
local function vec3(x, y, z)
  if type(x) == "table" then return setmetatable({x = x.x, y = x.y, z = x.z}, V) end
  return setmetatable({x = x or 0, y = y or 0, z = z or 0}, V)
end
V.__add = function(a, b) return vec3(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return vec3(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, b)
  if type(a) == "number" then a, b = b, a end
  return vec3(a.x * b, a.y * b, a.z * b)
end
V.__unm = function(a) return vec3(-a.x, -a.y, -a.z) end
V.__tostring = function(a) return string.format("vec3(%.1f, %.1f, %.1f)", a.x, a.y, a.z) end
function V:length() return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z) end
function V:distance(o) return (self - o):length() end
function V:normalized()
  local l = self:length()
  if l == 0 then return vec3(0, 0, 0) end
  return self * (1 / l)
end
function V:cross(o)
  return vec3(self.y * o.z - self.z * o.y, self.z * o.x - self.x * o.z, self.x * o.y - self.y * o.x)
end
Mock.vec3 = vec3

---------------------------------------------------------------- imgui

local realImguiNames
local function loadRealImguiNames()
  if realImguiNames ~= nil then return realImguiNames end
  realImguiNames = false
  local files = {"lua/common/extensions/ui/imgui_luaintf.lua", "lua/common/extensions/ui/imgui_custom_luaintf.lua"}
  local names = {}
  local found = false
  for _, rel in ipairs(files) do
    local p = gameFile(rel)
    if p then
      found = true
      for line in io.lines(p) do
        local n = line:match("^%s*M%.([%w_]+)%s*=") or line:match("^%s*function%s+M%.([%w_]+)%s*%(")
        if n then names[n] = true end
      end
    end
  end
  if found then realImguiNames = names end
  return realImguiNames
end

local function stripId(label) return (label:gsub("##.*$", "")) end

local function makeImgui(game)
  local ui = game.ui
  local im = {}
  local function needText(s, what)
    if type(s) ~= "string" then
      error("imgui." .. what .. " got a " .. type(s) .. " instead of text", 3)
    end
  end
  local function record(s, what) needText(s, what) table.insert(ui.texts, stripId(s)) end
  local function push(k) ui.stack[k] = (ui.stack[k] or 0) + 1 end
  local function pop(k, n)
    ui.stack[k] = (ui.stack[k] or 0) - (n or 1)
    if ui.stack[k] < 0 then error("imgui: more " .. k .. " pops than pushes", 3) end
  end
  local function clicked(label)
    local visible = stripId(label)
    table.insert(ui.buttons, {label = visible, disabled = (ui.stack.disabled or 0) > 0})
    for i, want in ipairs(ui.pendingClicks) do
      if visible:find(want, 1, true) then
        if (ui.stack.disabled or 0) > 0 then
          ui.disabledClicks[#ui.disabledClicks + 1] = visible
          return false  -- disabled buttons can't be pressed
        end
        table.remove(ui.pendingClicks, i)
        return true
      end
    end
    return false
  end

  im.BoolPtr = function(v) return {[0] = v} end
  im.IntPtr = function(v) return {[0] = v} end
  im.FloatPtr = function(v) return {[0] = v} end
  im.ImVec2 = function(x, y) return {x = x, y = y} end
  im.ImVec4 = function(x, y, z, w) return {x = x, y = y, z = z, w = w} end
  im.Int = function(n) return n end

  im.Begin = function(title, open) needText(title, "Begin") push("window") table.insert(ui.windows, stripId(title)) return true end
  im.End = function() pop("window") end
  im.BeginChild1 = function(id) needText(id, "BeginChild1") push("child") return true end
  im.EndChild = function() pop("child") end
  im.BeginDisabled = function(d) push("disabledScope") if d then push("disabled") end table.insert(ui.disabledFlags, d and true or false) end
  im.EndDisabled = function()
    pop("disabledScope")
    if table.remove(ui.disabledFlags) then pop("disabled") end
  end
  im.PushStyleColor2 = function(idx, col) if type(col) ~= "table" then error("PushStyleColor2 needs an ImVec4", 2) end push("color") end
  im.PopStyleColor = function(n) pop("color", n or 1) end
  im.PushItemWidth = function() push("itemWidth") end
  im.PopItemWidth = function() pop("itemWidth") end
  im.BeginTable = function(id, cols) needText(id, "BeginTable") push("table") return true end
  im.EndTable = function() pop("table") end

  im.Text = function(s) record(s, "Text") end
  im.TextDisabled = function(s) record(s, "TextDisabled") end
  im.BulletText = function(s) record(s, "BulletText") end
  im.TextColored = function(col, s) record(s, "TextColored") end
  im.TableSetupColumn = function(s) record(s, "TableSetupColumn") end
  im.ProgressBar = function(frac, size, overlay)
    if type(frac) ~= "number" or frac ~= frac then error("ProgressBar fraction must be a number", 2) end
    if overlay then record(overlay, "ProgressBar") end
  end
  im.CollapsingHeader1 = function(s) record(s, "CollapsingHeader1") return true end
  im.Button = function(s) needText(s, "Button") return clicked(s) end
  im.SmallButton = function(s) needText(s, "SmallButton") return clicked(s) end
  im.RadioButton1 = function(s, active) needText(s, "RadioButton1") return clicked(s) end
  im.SliderInt = function(label, ptr, lo, hi, fmt)
    needText(label, "SliderInt")
    if type(ptr) ~= "table" or type(ptr[0]) ~= "number" then error("SliderInt needs an IntPtr", 2) end
    if lo > hi then error("SliderInt min > max", 2) end
    table.insert(ui.sliders, {label = stripId(label), min = lo, max = hi, value = ptr[0]})
    return false
  end

  local noop = function() return false end
  for _, n in ipairs({"SameLine", "Separator", "Spacing", "SetWindowFontScale", "TableHeadersRow", "TableNextRow",
                      "TableNextColumn", "SetNextWindowSize", "SetNextWindowPos", "SetNextWindowBgAlpha"}) do
    im[n] = noop
  end

  local real = loadRealImguiNames()
  if real then
    for k in pairs(im) do
      if not real[k] then error("mock defines imgui." .. k .. " but the game's imgui has no such function") end
    end
  end
  return setmetatable(im, {__index = function(_, k)
    if real and not real[k] then error("ui_imgui." .. tostring(k) .. " does not exist in the game's imgui API", 2) end
    if type(k) == "string" and k:find("_") then return 0 end  -- enum constants like Col_Button, WindowFlags_X
    return noop
  end})
end

---------------------------------------------------------------- default world data

-- Cached config list entries, shaped like core_vehicles.getConfigList().configs
local function defaultConfigs()
  local list = {}
  local function add(model, key, name, value, country, source, years, extra)
    local c = {
      model_key = model, key = key, Name = name, Value = value, Population = 1,
      Country = country, Source = source, Years = years,
      aggregates = {Type = {Car = true}, Country = {[country] = true}, Source = {[source] = true}, Years = years},
    }
    for k, v in pairs(extra or {}) do c[k] = v end
    list[model .. "_" .. key] = c
  end
  -- German mods: shitboxes
  add("Golf4", "R32", "Volkswagen Golf R32 (MK4)", 19686, "Germany", "Mod", {min = 1997, max = 2004})
  add("Golf4", "Wag16", "Volkswagen Golf 1.6", 2150, "Germany", "Mod", {min = 1997, max = 2004})
  add("BMW_E36", "316i", "BMW 316i (E36)", 1800, "Germany", "Mod", {min = 1990, max = 2000})
  add("BMW_E36", "328i", "BMW 328i M-pack (E36)", 9500, "Germany", "Mod", {min = 1990, max = 2000})
  add("mate30", "stock", "BMW E30 325i", 11500, "Germany", "Mod", {min = 1982, max = 1994})
  -- German mod: nicer old build (shitbox or mid-range)
  add("mate30", "318i_fl", "BMW E30 318i", 22000, "Germany", "Mod", {min = 1982, max = 1994}, {Configuration = "318i (Facelift) (M)"})
  -- German mods: race-spec builds (old and new)
  add("BMW_E36", "race", "BMW E36", 12000, "Germany", "Mod", {min = 1990, max = 2000}, {Configuration = "1.8 Race (M)", ["Config Type"] = "Factory"})
  add("Mersedes2016", "Race", "Mercedes C63", 103000, "Germany", "Mod", {min = 2015, max = 2022}, {Configuration = "Race V10 | c63s AMG (M)", ["Config Type"] = "Factory"})
  add("porsche992", "gt3", "Porsche 911 (992)", 180000, "Germany", "Mod", {min = 2018, max = 2022}, {Configuration = "992 GT3 (M)"})
  -- German mod, old car with a modern restomod config: must be in NEITHER group
  add("mate30", "restomod", "BMW E30 restomod", 230000, "Germany", "Mod", {min = 2024, max = 2024})
  -- German mods: brand new luxury
  add("ARm4", "base", "BMW M4", 66000, "Germany", "Mod", {min = 2015, max = 2018})
  add("Mersedes2016", "c63", "Mercedes C63 AMG", 103000, "Germany", "Mod", {min = 2015, max = 2022})
  add("porsche992", "carrera", "Porsche 911 (992)", 112000, "Germany", "Mod", {min = 2018, max = 2022})
  -- German mod in the middle: neither old nor new
  add("midrange", "base", "German mid-2000s saloon", 30000, "Germany", "Mod", {min = 2008, max = 2012})
  -- official BeamNG car: excluded
  add("officialde", "base", "Official German-ish car", 5000, "Germany", "BeamNG - Official", {min = 1990, max = 2000})
  -- non-German mods: excluded
  add("kuba_octavia", "tdi", "Skoda Octavia 1.9 TDI", 3000, "Czech Republic", "Mod", {min = 1996, max = 2004})
  add("huracan", "evo", "Lamborghini Huracan", 250000, "Italy", "Mod", {min = 2014, max = 2022})
  return list
end

-- model info (core_vehicles.getModel(key).model)
local function defaultModels()
  return {
    Golf4 = {Years = {min = 1997, max = 2004}},
    BMW_E36 = {Years = {min = 1990, max = 2000}},
    mate30 = {},                                    -- this mod has no model years at all
    ARm4 = {Years = {min = 2015, max = 2018}},
    Mersedes2016 = {Years = {min = 2015, max = 2022}},
    porsche992 = {Years = {min = 2018, max = 2022}},
    midrange = {Years = {min = 2008, max = 2012}},
    officialde = {Years = {min = 1990, max = 2000}},
    kuba_octavia = {Years = {min = 1996, max = 2004}},
    huracan = {Years = {min = 2014, max = 2022}},
    pickup = {Years = {min = 1990, max = 2010}},
  }
end

-- straight 5 km road along +x, a node every 25 m
local function defaultMap()
  local nodes = {}
  for i = 0, 200 do
    nodes[string.format("n%03d", i)] = {pos = vec3(i * 25, 0, 0), radius = 5}
  end
  return nodes
end

-- part tree of the player's car (for part bets and the turbo prize)
local function defaultPartsTree()
  return {
    path = "/", chosenPartName = "car_main",
    children = {
      intake = {path = "/intake/", suitablePartNames = {"turbo_stock", "turbo_stage3", "turbo_race"}, chosenPartName = "turbo_stock"},
      wheels = {path = "/wheels/", suitablePartNames = {"wheel_a", "wheel_b"}, chosenPartName = "wheel_a"},
      seat = {path = "/seat/", suitablePartNames = {"seat_a", "seat_aux"}, chosenPartName = "seat_a"},
    },
  }
end
local partData = {
  turbo_stock = {value = 800}, turbo_stage3 = {value = 4000}, turbo_race = {value = 6000},
  wheel_a = {value = 500}, wheel_b = {value = 1500},
  seat_a = {value = 300}, seat_aux = {value = 900, isAuxiliary = true},
}

---------------------------------------------------------------- the game

local installed = {}  -- globals installed by the current game, removed by the next Mock.new()

local function strictGlobals(on)
  if on then
    setmetatable(_G, {
      __index = function(_, k) error("read of undefined global '" .. tostring(k) .. "'", 2) end,
      __newindex = function(_, k) error("write to global '" .. tostring(k) .. "' (mods must use locals)", 2) end,
    })
  else
    setmetatable(_G, nil)
  end
end

function Mock.new(opts)
  opts = opts or {}
  strictGlobals(false)
  for name in pairs(installed) do _G[name] = nil end
  installed = {}
  package.loaded["jbeam/io"] = nil

  local game = setmetatable({}, Mock)
  game.ui = {}
  game:resetFrame()
  game.ui.pendingClicks = {}
  game.extensions = {}
  game.extOrder = {}
  game.objects = {}
  game.nextObjId = 1000
  game.playerVehId = nil
  game.level = opts.level or "west_coast_usa"
  game.careerActive = opts.careerActive ~= false
  game.fs = {}
  game.savePath = "/settings/cloud/saves/profile1/autosave1"
  game.saveCount = 0
  game.messages, game.logs, game.payments, game.attributeChanges = {}, {}, {}, {}
  game.groundMarkerPaths, game.teleports, game.bridgeActions = {}, {}, {}
  game.attributes = {money = opts.money or 10000, streetRacing = opts.rep or 0}
  game.branchLevels = {0, 100, 300, 700, 1500}
  game.configs = opts.configs or defaultConfigs()
  game.models = opts.models or defaultModels()
  game.mapNodes = defaultMap()
  game.facilities = {}
  game.inventory = {vehicles = {}, current = nil, invToVeh = {}, nextId = 1}
  game.parts = {list = {}, nextId = 1}
  game.pendingPartLoads = {}
  game.invVehs = {}       -- the insurance module's registry: inventoryId -> {insuranceId}
  game.gameModules = {}   -- the game's own career modules that listen to hooks (see installCareerModules)
  game.saveOrder = opts.saveOrder  -- nil = mods' onCareerActive before the game's own modules

  local G = {}
  local function def(name, v) G[name] = v end

  -- generic game helpers
  def("vec3", vec3)
  def("deepcopy", deepcopy)
  def("shallowcopy", shallowcopy)
  def("tableKeys", tableKeys)
  def("tableMergeRecursive", tableMergeRecursive)
  def("tableIsEmpty", function(t) return t == nil or next(t) == nil end)
  def("tableSize", function(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end)
  def("tableValuesAsLookupDict", function(t) local d = {} for _, v in ipairs(t) do d[v] = true end return d end)
  def("clamp", function(v, lo, hi) return math.max(lo, math.min(hi, v)) end)
  def("serialize", serialize)
  def("quatFromDir", function(dir, up) return {dir = dir, up = up} end)
  def("ColorF", function(r, g, b, a) return {r = r, g = g, b = b, a = a} end)
  def("ColorI", function(r, g, b, a) return {r = r, g = g, b = b, a = a} end)
  def("String", function(s)
    if type(s) ~= "string" then error("String() got a " .. type(s), 2) end
    return s
  end)
  def("bit", require("bit"))
  if not math.pow then math.pow = function(a, b) return a ^ b end end
  def("log", function(level, tag, msg)
    table.insert(game.logs, {level = level, tag = tag, msg = tostring(msg)})
  end)
  def("ui_message", function(msg, ttl, cat)
    if type(msg) ~= "string" then error("ui_message got a " .. type(msg), 2) end
    table.insert(game.messages, msg)
  end)
  def("jsonReadFile", function(path) return deepcopy(game.fs[path]) end)
  def("getCurrentLevelIdentifier", function() return game.level end)

  -- world objects
  def("getObjectByID", function(id) return game.objects[id] end)
  def("getPlayerVehicle", function() return game.playerVehId and game.objects[game.playerVehId] end)
  def("be", {getPlayerVehicleID = function(_, slot) return game.playerVehId or -1 end})
  def("debugDrawer", {
    drawCylinder = function() end, drawTextAdvanced = function() end, drawSphere = function() end,
  })
  def("spawn", {safeTeleport = function(veh, pos, rot, a, b, c, d, resetVehicle)
    table.insert(game.teleports, {id = veh:getID(), pos = vec3(pos), resetVehicle = resetVehicle})
    veh.pos = vec3(pos)
  end})
  def("map", {
    getMap = function() return {nodes = game.mapNodes} end,
    findClosestRoad = function(pos)
      local best, bestD
      for name, n in pairs(game.mapNodes) do
        local d = n.pos:distance(pos)
        if not bestD or d < bestD then best, bestD = name, d end
      end
      return best
    end,
    getPath = function(a, b)
      local ia, ib = tonumber(a:sub(2)), tonumber(b:sub(2))
      local path = {}
      local step = ia <= ib and 1 or -1
      for i = ia, ib, step do path[#path + 1] = string.format("n%03d", i) end
      return path
    end,
  })
  def("core_camera", {getPosition = function()
    local v = game.playerVehId and game.objects[game.playerVehId]
    return v and vec3(v.pos) or vec3(0, 0, 0)
  end})
  def("core_groundMarkers", {setPath = function(pos) table.insert(game.groundMarkerPaths, pos and vec3(pos) or false) end})
  def("core_vehicleBridge", {executeAction = function(veh, action, value)
    table.insert(game.bridgeActions, {id = veh:getID(), action = action, value = value})
  end})
  def("core_vehicles", {
    getModel = function(key)
      local m = game.models[key]
      if not m then return {} end
      return {model = m, configs = {}}
    end,
    getConfigList = function() return {configs = game.configs} end,
    getAttributesConvertToDict = function() return {"Region", "InsuranceClass"} end,
    spawnNewVehicle = function(model, o)
      if not game.models[model] then return nil end
      return game:spawnObject(model, o.pos, o.config)
    end,
  })
  def("core_locales", {translateWithPrefixFallback = function(s) return s end})
  def("core_vehicle_manager", {getVehicleData = function(id)
    local obj = game.objects[id]
    if not obj then return nil end
    return {ioCtx = {model = obj.model}, config = {partsTree = obj.partsTree or defaultPartsTree()}}
  end})
  def("core_vehicle_partmgmt", {getTranslation = function(raw) return raw end})
  package.loaded["jbeam/io"] = {
    getAvailableParts = function(ctx)
      local r = {}
      for name, d in pairs(partData) do r[name] = {description = name .. " part", isAuxiliary = d.isAuxiliary or false} end
      return r
    end,
    getPart = function(ctx, name)
      local d = partData[name]
      return d and {information = {value = d.value}}
    end,
  }

  -- career
  def("career_career", {isActive = function() return game.careerActive end})
  def("career_branches", {
    getBranchLevel = function(id)
      local value = game.attributes[id] or 0
      local lv = 1
      for i, req in ipairs(game.branchLevels) do if value >= req then lv = i end end
      local nextReq = game.branchLevels[lv + 1]
      return lv, value - game.branchLevels[lv], nextReq and (nextReq - game.branchLevels[lv]) or nil
    end,
    getBranchByPath = function(id)
      local levels = {}
      for i, req in ipairs(game.branchLevels) do levels[i] = {requiredValue = req} end
      return {levels = levels}
    end,
  })
  def("career_modules_playerAttributes", {
    getAttributeValue = function(k) return game.attributes[k] end,
    addAttributes = function(change, reason)
      for k, v in pairs(change) do game.attributes[k] = (game.attributes[k] or 0) + v end
      table.insert(game.attributeChanges, {change = deepcopy(change), label = reason and reason.label})
    end,
  })
  def("career_modules_payment", {pay = function(price, reason)
    local amount = price.money.amount
    if not price.money.canBeNegative and game.attributes.money < amount then return false end
    game.attributes.money = game.attributes.money - amount
    table.insert(game.payments, {amount = amount, label = reason and reason.label})
    return true
  end})
  local inv = game.inventory
  def("career_modules_inventory", {
    getCurrentVehicle = function() return inv.current end,
    getVehicles = function() return inv.vehicles end,
    getVehicleIdFromInventoryId = function(i) return inv.invToVeh[i] end,
    getVehicleNiceNameTranslated = function(i)
      local v = inv.vehicles[i]
      if not v then return nil end
      if game.brokenTranslator then return nil end
      if type(v.niceName) == "table" then return v.niceName.txt end
      return v.niceName
    end,
    -- like the real one: the entry has no originalParts/changedSlots yet; those are filled in
    -- later when the car's parts finish loading (see game:finishPartLoading)
    addVehicle = function(vehId, _, o)
      local obj = game.objects[vehId]
      if not obj then return nil end
      local id = inv.nextId
      inv.nextId = id + 1
      inv.vehicles[id] = {id = id, model = obj.model, owned = o and o.owned, config = {partConfigFilename = obj.config},
                          partConditions = {}}
      inv.invToVeh[id] = vehId
      table.insert(game.pendingPartLoads, id)
      return id
    end,
    removeVehicle = function(i)
      local vehId = inv.invToVeh[i]
      inv.vehicles[i] = nil
      inv.invToVeh[i] = nil
      if inv.current == i then
        inv.current = nil
        game.playerVehId = nil  -- player is now on foot
      end
      if vehId and game.objects[vehId] then game.objects[vehId]:delete() end
      game:hook("onVehicleRemoved", i)
    end,
  })
  def("career_modules_partInventory", {
    getInventory = function() return game.parts.list end,
    addPartToInventory = function(part)
      local id = game.parts.nextId
      game.parts.nextId = id + 1
      part.id = id
      game.parts.list[id] = part
    end,
    isHiddenInUI = function() return false end,
    getPart = function(invId, slot)
      for _, p in pairs(game.parts.list) do
        if p.location == invId and p.containingSlot == slot then return p end
      end
    end,
    getPartPathToPartIdMap = function()
      local map = {}
      for id, p in pairs(game.parts.list) do
        if p.location > 0 then
          map[p.location] = map[p.location] or {}
          map[p.location][p.partPath] = id
        end
      end
      return map
    end,
  })
  def("extensions", {hook = function(name, ...) game:hook(name, ...) end})
  def("career_modules_computer", {closeMenu = function() game.computerClosed = true end, reasons = {hasBoughtStarterVehicle = {type = "text", label = "Buy a car first"}}})
  def("career_saveSystem", {
    getCurrentProfile = function() return "profile1", game.savePath end,
    jsonWriteFileSafe = function(path, data) game.fs[path] = jsonRoundTrip(data) end,
    saveCurrent = function() game:save() end,
  })
  def("freeroam_facilities", {getFacilities = function(level)
    game.facilities[level] = game.facilities[level] or {dealerships = {{id = "gameDealer", name = "Game dealership"}}}
    return game.facilities[level]
  end})
  def("ui_imgui", makeImgui(game))

  for name, v in pairs(G) do rawset(_G, name, v) installed[name] = true end

  -- the game's own modules (real code where the game is installed)
  game:installGameModule("career_modules_valueCalculator", "lua/ge/extensions/career/modules/valueCalculator.lua", function()
    return { -- fallback: same crash behaviour as the real one on a car without part data
      getInventoryVehicleValue = function(id)
        local v = inv.vehicles[id]
        for _ in pairs(v.originalParts) do end
        return v.configBaseValue or 0
      end,
      getPartValue = function(p) return p.value end,
      getAdjustedVehicleBaseValue = function(value) return value end,
    }
  end)
  game:installGameModule("util_configListGenerator", "lua/ge/extensions/util/configListGenerator.lua", function()
    return {getEligibleVehicles = function()
      local r = {}
      for _, c in pairs(deepcopy(game.configs)) do r[#r + 1] = c end
      table.sort(r, function(a, b) return a.model_key .. a.key < b.model_key .. b.key end)
      return r
    end}
  end)

  game:installCareerModules()

  strictGlobals(true)
  return game
end

-- Simulated versions of the game's career modules that react to hooks, doing what the real ones do
-- with a newly added car (inventory.lua, partInventory.lua, vehicleShopping.lua, insurance.lua).
function Mock:installCareerModules()
  local game = self
  local inv = self.inventory
  self.gameModules = {
    { -- partInventory: the car's parts go into the part inventory, then onAddedVehiclePartsToInventory
      name = "partInventory",
      onVehicleRemoved = function(invId)
        for id, p in pairs(game.parts.list) do
          if p.location == invId then game.parts.list[id] = nil end
        end
      end,
    },
    { -- vehicleShopping: records the parts the car came with (runs for every added car)
      name = "vehicleShopping",
      onAddedVehiclePartsToInventory = function(invId, newParts)
        local v = inv.vehicles[invId]
        v.year = 1990
        v.originalParts = {}
        for _, p in ipairs(newParts) do v.originalParts[p.containingSlot] = {name = p.name, value = p.value} end
        v.changedSlots = {}
      end,
    },
    { -- insurance: registers a car (bought cars through the shop, others when a save loads)
      name = "insurance",
      onVehicleAddedToInventory = function(data)
        _G.career_modules_valueCalculator.getInventoryVehicleValue(data.inventoryId)  -- what the real one does first
        game.invVehs[data.inventoryId] = {insuranceId = data.purchaseData and data.purchaseData.insuranceId or -1}
      end,
    },
  }
end

-- Load one of the game's own Lua modules if the game is installed, otherwise a stand-in.
function Mock:installGameModule(name, rel, fallback)
  local p = gameFile(rel)
  local m
  if p then
    m = assert(loadfile(p))()
    self.realModules = self.realModules or {}
    self.realModules[name] = true
  else
    m = fallback()
  end
  rawset(_G, name, m)
  installed[name] = true
  return m
end

---------------------------------------------------------------- world helpers

function Mock:spawnObject(model, pos, config)
  local game = self
  local id = self.nextObjId
  self.nextObjId = id + 1
  local obj = {id = id, model = model, config = config, pos = vec3(pos or vec3(0, 0, 0)), commands = {}, damaged = {},
               partPaths = {"/body/body", "/body/hood/hood", "/body/door_FL/door_FL", "/body/fender_L/fender_L",
                            "/body/engine/engine", "/body/engine/intake/turbo"}}
  function obj:getID() return self.id end
  function obj:getPosition() return vec3(self.pos) end
  function obj:getJBeamFilename() return self.model end
  function obj:queueLuaCommand(cmd) table.insert(self.commands, cmd) end
  function obj:delete() self.deleted = true game.objects[self.id] = nil end
  self.objects[id] = obj
  return obj
end

-- Gives the player an owned car (bought normally, so it has full part data) and puts them in it.
function Mock:givePlayerCar(o)
  o = o or {}
  local obj = self:spawnObject(o.model or "pickup", o.pos or vec3(500, 0, 0), o.config or "base")
  local inv = self.inventory
  local id = inv.nextId
  inv.nextId = id + 1
  inv.vehicles[id] = {
    id = id, model = obj.model, owned = o.owned ~= false, niceName = o.niceName or "Gavril D-Series",
    configBaseValue = o.value or 20000, config = {partConfigFilename = obj.config}, partConditions = {},
    year = o.year or 2015, originalParts = {}, changedSlots = {},  -- a real car also has its parts in the part inventory
  }
  inv.invToVeh[id] = obj.id
  inv.current = id
  self.playerVehId = obj.id
  return id, obj
end

function Mock:playerObject() return self.playerVehId and self.objects[self.playerVehId] end
function Mock:moveTo(obj, pos) obj.pos = vec3(pos) end
function Mock:exitVehicle() self.playerVehId = nil self.inventory.current = nil end

-- Race damage: marks parts of a car as broken (integrity 0), the way the game records bent beams.
function Mock:damage(obj, paths)
  for _, p in ipairs(paths or obj.partPaths) do obj.damaged[p] = true end
end

-- The game finishing what it starts when a car is added to the inventory, a few frames later
-- (inventory.lua -> partInventory.lua -> vehicleShopping.lua): read the car's part conditions from
-- the live car, hook onVehicleAdded, put its parts in the part inventory, hook onAddedVehiclePartsToInventory.
function Mock:finishPartLoading()
  local pending = self.pendingPartLoads
  self.pendingPartLoads = {}
  for _, id in ipairs(pending) do
    local v = self.inventory.vehicles[id]
    local obj = v and self.objects[self.inventory.invToVeh[id]]
    if obj then
      v.partConditions = {}
      for _, path in ipairs(obj.partPaths) do
        v.partConditions[path] = {integrityValue = obj.damaged[path] and 0 or 1, visualValue = 1, odometer = 0}
      end
      self:hook("onVehicleAdded", id)
      local newParts = {}
      for _, path in ipairs(obj.partPaths) do
        local slot, name = path:match("^(.*/)([^/]+)$")
        local part = {name = name, value = 100, location = id, containingSlot = slot, partPath = path, year = 2023,
                      partCondition = v.partConditions[path], vehicleModel = obj.model, description = name}
        _G.career_modules_partInventory.addPartToInventory(part)
        newParts[#newParts + 1] = part
      end
      self:hook("onAddedVehiclePartsToInventory", id, newParts)
    end
  end
end

function Mock:needsRepair(invId)
  local v = self.inventory.vehicles[invId]
  local calc = _G.career_modules_valueCalculator
  if calc.partConditionsNeedRepair then return calc.partConditionsNeedRepair(v.partConditions) end
  local broken = 0
  for _, c in pairs(v.partConditions or {}) do if c.integrityValue == 0 then broken = broken + 1 end end
  return broken >= 3
end

-- A paid repair in the garage, doing what insurance.lua's startRepairInGarage / repairPartConditions
-- do: it needs the car's insurance entry and finds every broken part in the part inventory.
-- Errors exactly where the game crashed when the won car's parts weren't saved.
function Mock:repair(invId)
  local v = self.inventory.vehicles[invId]
  local _ = self.invVehs[invId].insuranceId  -- the repair screen reads this
  local map = _G.career_modules_partInventory.getPartPathToPartIdMap()
  for path, c in pairs(v.partConditions) do
    if c.integrityValue == 0 then
      local partId = map[invId] and map[invId][path]
      local part = self.parts.list[partId]
      if not part then error("attempt to index a nil value (part " .. path .. " is not in the part inventory)") end
      part.repairCount = (part.repairCount or 0) + 1
      c.integrityValue = 1
    end
  end
  local obj = self.objects[self.inventory.invToVeh[invId]]
  if obj then obj.damaged = {} end
end

function Mock:addStoredPart(o)
  local part = {name = o.name, value = o.value, year = o.year or 2023, location = 0,
                partCondition = {integrityValue = 1, odometer = o.odometer or 0, visualValue = 1},
                description = o.name, containingSlot = o.slot or "/wheels/", vehicleModel = o.model or "pickup"}
  _G.career_modules_partInventory.addPartToInventory(part)
  return part.id, part
end

---------------------------------------------------------------- extensions, hooks, frames

function Mock:loadExtension(name, path)
  path = path or (cfg.modRoot .. "/lua/ge/extensions/" .. name .. ".lua")
  local chunk, err = loadfile(path)
  if not chunk then error("compile error: " .. err, 2) end
  local M = chunk()
  if type(M) ~= "table" then error(name .. ".lua must return its module table", 2) end
  for _, dep in ipairs(M.dependencies or {}) do
    if rawget(_G, dep) == nil then error(name .. " depends on '" .. dep .. "', which isn't available", 2) end
  end
  rawset(_G, name, M)
  installed[name] = true
  self.extensions[name] = M
  table.insert(self.extOrder, name)
  return M
end

function Mock:hook(fnName, ...)
  for _, name in ipairs(self.extOrder) do
    local f = self.extensions[name][fnName]
    if f then f(...) end
  end
  for _, m in ipairs(self.gameModules) do
    if m[fnName] then m[fnName](...) end
  end
end

function Mock:resetFrame()
  local ui = self.ui
  ui.texts, ui.buttons, ui.windows, ui.sliders = {}, {}, {}, {}
  ui.stack, ui.disabledFlags, ui.disabledClicks = {}, {}, {}
end

-- Queue a click for the next frame: the first button whose label contains `text`.
function Mock:click(text) table.insert(self.ui.pendingClicks, text) end

-- One game frame: onUpdate for every extension, then UI consistency checks.
function Mock:tick(dt)
  dt = dt or 1 / 30
  self:resetFrame()
  self:hook("onUpdate", dt, dt, dt)
  for k, n in pairs(self.ui.stack) do
    if n ~= 0 then error("imgui " .. k .. " push/pop is unbalanced at the end of the frame (" .. n .. ")", 2) end
  end
  if #self.ui.disabledClicks > 0 then
    local d = self.ui.disabledClicks
    self.ui.pendingClicks = {}
    error("clicked a disabled button: " .. table.concat(d, ", "), 2)
  end
  if #self.ui.pendingClicks > 0 then
    local labels = {}
    for _, b in ipairs(self.ui.buttons) do labels[#labels + 1] = b.label end
    local missing = table.concat(self.ui.pendingClicks, ", ")
    self.ui.pendingClicks = {}
    error("no button matching '" .. missing .. "' this frame. Buttons: " .. table.concat(labels, " | "), 2)
  end
end

function Mock:ticks(n, dt) for _ = 1, n do self:tick(dt) end end

function Mock:texts() return self.ui.texts end
function Mock:buttonLabels()
  local r = {}
  for _, b in ipairs(self.ui.buttons) do r[#r + 1] = b.label end
  return r
end
function Mock:button(text)
  for _, b in ipairs(self.ui.buttons) do
    if b.label:find(text, 1, true) then return b end
  end
end
function Mock:lastMessage() return self.messages[#self.messages] end

---------------------------------------------------------------- saving and loading the career

function Mock:save()
  self.saveCount = self.saveCount + 1
  self:hook("onSaveCurrentProfile", self.savePath)
  for id, v in pairs(self.inventory.vehicles) do
    self.fs[self.savePath .. "/career/vehicles/" .. id .. ".json"] = jsonRoundTrip(v)
  end
  self.fs[self.savePath .. "/career/partInventory.json"] = jsonRoundTrip(self.parts.list)
  self.fs[self.savePath .. "/career/insurance.json"] = jsonRoundTrip(self.invVehs)
  self.fs[self.savePath .. "/career/money.json"] = {money = self.attributes.money, streetRacing = self.attributes.streetRacing}
end

-- Simulates quitting and loading the career from the save: rebuilds the inventory from the saved
-- vehicle files, reloads the given extensions fresh, and runs onCareerActive. Then does what the
-- game's insurance module does on load: values every car with the real valueCalculator.
-- Returns true, or false + the error that would have left the game stuck on the loading screen.
-- order = "gameFirst": the game's modules run before the mods' onCareerActive (worst case)
function Mock:reloadCareer(extNames, order)
  local fs, savePath = self.fs, self.savePath
  local inv = self.inventory
  inv.vehicles, inv.invToVeh, inv.current = {}, {}, nil
  local maxId = 0
  for path, data in pairs(fs) do
    local id = path:match("^" .. savePath:gsub("%p", "%%%0") .. "/career/vehicles/(%d+)%.json$")
    if id then
      id = tonumber(id)
      inv.vehicles[id] = deepcopy(data)
      maxId = math.max(maxId, id)
      local obj = self:spawnObject(data.model, vec3(0, 0, 0), data.config and data.config.partConfigFilename)
      inv.invToVeh[id] = obj.id
    end
  end
  inv.nextId = maxId + 1
  self.playerVehId = nil
  self.pendingPartLoads = {}
  self.parts.list = deepcopy(fs[savePath .. "/career/partInventory.json"]) or {}
  local maxPart = 0
  for pid in pairs(self.parts.list) do maxPart = math.max(maxPart, pid) end
  self.parts.nextId = maxPart + 1
  self.invVehs = deepcopy(fs[savePath .. "/career/insurance.json"]) or {}
  self.extensions, self.extOrder = {}, {}
  for _, n in ipairs(extNames or {}) do self:loadExtension(n) end

  -- insurance.lua on load: values every saved car and registers cars it has no entry for, uninsured
  local function insuranceOnCareerActive()
    for id in pairs(inv.vehicles) do
      _G.career_modules_valueCalculator.getInventoryVehicleValue(id)
      if not self.invVehs[id] then self:hook("onVehicleAddedToInventory", {inventoryId = id}) end
    end
  end
  return pcall(function()
    if order == "gameFirst" then insuranceOnCareerActive() end
    self:hook("onCareerActive", true, false)
    if order ~= "gameFirst" then insuranceOnCareerActive() end
  end)
end

return Mock
