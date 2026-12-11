-- Test runner. Run from anywhere with LuaJIT (the game's Lua):
--   nvim -l tests/run.lua        (Neovim ships LuaJIT)
--   luajit tests/run.lua
-- or just run tests/run.ps1, which finds one of these for you.
-- Set BEAMNG_GAME_DIR if BeamNG isn't in the default Steam folder; tests that need the game's own
-- Lua files are skipped when it can't be found.

local src = debug.getinfo(1, "S").source:sub(2):gsub("\\", "/")
local testsDir = src:match("^(.*)/[^/]*$") or "."
local modRoot = testsDir:match("^(.*)/tests$") or (testsDir .. "/..")
package.path = testsDir .. "/lib/?.lua;" .. package.path

local T = require("testlib")
local Mock = require("beamng_mock")

local gameDir = os.getenv("BEAMNG_GAME_DIR") or "C:/Program Files (x86)/Steam/steamapps/common/BeamNG.drive"
Mock.configure({modRoot = modRoot, gameDir = gameDir})

print("Mod folder: " .. modRoot)
if Mock.hasGame() then
  print("Game Lua:   " .. gameDir .. " (using the game's own valueCalculator, shop filter and imgui API)")
else
  print("Game Lua:   not found (using stand-ins; set BEAMNG_GAME_DIR to use the real files)")
end

local files = {"test_load.lua", "test_streetRacing.lua", "test_mobileBg.lua"}
local only = arg and arg[1]
for _, f in ipairs(files) do
  if not only or f:find(only, 1, true) then
    print("")
    print("== " .. f)
    local chunk = assert(loadfile(testsDir .. "/" .. f))
    chunk()(T, Mock)
  end
end

local ok = T.summary()
os.exit(ok and 0 or 1)
