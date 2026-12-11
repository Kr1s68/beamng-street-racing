-- mobile.bg: online-only used car marketplace for career mode.
-- Sells only MODDED German cars, in two flavours and nothing in between:
--   * old shitboxes: built 2006 or earlier, cheap base price, 280,000 - 480,000 km
--   * brand new luxury: built 2018 or later, $60,000+ base price, 0 - 80 km
--
-- It is added at runtime as an online dealership ("remotePurchaseOnly") to the current map's
-- dealership list, so it appears in the game's own car shop on the computer, uses the game's own
-- listing, negotiation and purchase flow, and delivers bought cars to your garage.

local M = {}

local SELLER_ID = "mobileBg"

local dealership = {
  id = SELLER_ID,
  type = "dealership",
  name = "mobile.bg",
  description = "Online classifieds. German cars only: worn-out shitboxes with huge mileage, or brand new luxury. Nothing in between. Delivered to your garage.",
  remotePurchaseOnly = true,
  preview = "/gameplay/mobileBg/preview.jpg",
  doors = {}, screens = {}, parkingSpotNames = {}, zoneNames = {}, activityAcceptProps = {},
  testDrive = {},
  containsStarterVehicles = false,
  fees = 0,
  vehicleGenerationMultiplier = 3,  -- more listings than a normal dealership

  -- applies to every listing
  filter = {
    whiteList = {
      Country = {"Germany"},
      Type = {"Car"},
    },
    blackList = {
      Source = {"BeamNG - Official"},  -- modded cars only
    },
  },

  -- each listing is one of these two (probability = relative weight). Mileage is in meters.
  subFilters = {
    { -- old shitbox
      probability = 3,
      whiteList = {
        Years = {max = 2006},
        Value = {max = 40000},
        Mileage = {min = 280000000, max = 480000000},
      },
    },
    { -- brand new luxury
      probability = 1,
      whiteList = {
        Years = {min = 2018},
        Value = {min = 60000},
        mobileBgModernModel = {true},  -- see tagModernModels(): keeps old-platform restomods out
        Mileage = {min = 0, max = 80000},
      },
    },
  },
}

local MODERN_FROM_YEAR = 2010
local TAG_INTERVAL = 10  -- seconds

-- Some mods give old cars (e.g. E30 restomods) modern config years and high prices.
-- A config only counts as "brand new luxury" if its MODEL started production in 2010 or later
-- (model info.json "Years.min"). Models without production years never count.
-- The tag is written onto the game's cached config entries, which the shop copies when it builds listings.
local function tagModernModels()
  if not core_vehicles then return end
  local list = core_vehicles.getConfigList()
  if not list or not list.configs then return end
  local modernByModel = {}
  for _, config in pairs(list.configs) do
    local key = config.model_key
    if key and modernByModel[key] == nil then
      local model = core_vehicles.getModel(key)
      local years = model and model.model and model.model.Years
      modernByModel[key] = (type(years) == "table" and tonumber(years.min) and tonumber(years.min) >= MODERN_FROM_YEAR) or false
    end
    config.mobileBgModernModel = key and modernByModel[key] or false
  end
end

local addedToLevel
local tagTimer = 0

-- Adds the dealership to the current map's facility list (the cached table the shop reads).
local function ensureDealership()
  local level = getCurrentLevelIdentifier and getCurrentLevelIdentifier()
  if not level or level == "" or addedToLevel == level then return end
  if not freeroam_facilities then return end
  local facilities = freeroam_facilities.getFacilities(level)
  if not facilities or not facilities.dealerships then return end
  for _, d in ipairs(facilities.dealerships) do
    if d.id == SELLER_ID then addedToLevel = level return end
  end
  table.insert(facilities.dealerships, deepcopy(dealership))
  addedToLevel = level
  log("I", "mobileBg", "Added mobile.bg marketplace to " .. level)
end

local function onUpdate(dtReal)
  if not (career_career and career_career.isActive()) then return end
  ensureDealership()
  -- re-tag now and then, in case the game rebuilt its vehicle cache (e.g. mods changed)
  tagTimer = tagTimer - (dtReal or 0)
  if tagTimer <= 0 then
    tagTimer = TAG_INTERVAL
    tagModernModels()
  end
end

local function onCareerActive(active)
  if active then
    ensureDealership()
    tagModernModels()
  end
end

local function onClientEndMission()
  addedToLevel = nil
end

M.onUpdate = onUpdate
M.onCareerActive = onCareerActive
M.onClientEndMission = onClientEndMission

return M
