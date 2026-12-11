-- Every Lua file compiles, extensions load cleanly in the mock game, and modScript loads them.
return function(T, Mock)
  local it, expect = T.it, T.expect

  local function listLua(dir)
    local files = {}
    local p = io.popen('dir /s /b "' .. dir:gsub("/", "\\") .. '\\*.lua" 2>nul')
    if p then
      for line in p:lines() do files[#files + 1] = line:gsub("\\", "/") end
      p:close()
    end
    if #files == 0 then  -- not Windows
      p = io.popen('find "' .. dir .. '" -name "*.lua" 2>/dev/null')
      if p then for line in p:lines() do files[#files + 1] = line end p:close() end
    end
    return files
  end

  T.describe("load", function()
    local files = {}
    for _, d in ipairs({"lua", "scripts"}) do
      for _, f in ipairs(listLua(Mock.modFile(d))) do files[#files + 1] = f end
    end

    it("finds the mod's Lua files", function()
      expect.truthy(#files >= 3, "expected at least 3 Lua files, found " .. #files)
    end)

    for _, f in ipairs(files) do
      it("compiles " .. f:match("[^/]+/[^/]+$"), function()
        local fn, err = loadfile(f)
        expect.truthy(fn, err)
      end)
    end

    for _, name in ipairs({"streetRacing", "mobileBg"}) do
      it(name .. " loads in the game with no undefined or global variables", function()
        local game = Mock.new()
        local M = game:loadExtension(name)
        expect.type(M.onUpdate, "function", "onUpdate hook")
        game:hook("onCareerActive", true, false)
        game:givePlayerCar()
        game:ticks(5)
      end)
    end

    it("modScript loads every extension it names, and each one exists", function()
      Mock.new()
      local loaded, modes = {}, {}
      local env = setmetatable({
        extensions = {load = function(n) loaded[#loaded + 1] = n end},
        setExtensionUnloadMode = function(n, mode) modes[n] = mode end,
      }, {__index = _G})
      local chunk = assert(loadfile(Mock.modFile("scripts/streetRacing/modScript.lua")))
      setfenv(chunk, env)
      chunk()
      expect.truthy(#loaded >= 2, "loads both extensions")
      for _, n in ipairs(loaded) do
        expect.truthy(Mock.fileExists(Mock.modFile("lua/ge/extensions/" .. n .. ".lua")), "file for extension " .. n)
        expect.eq(modes[n], "manual", "unload mode of " .. n)
      end
    end)

    it("career branch has one level per street racing tier", function()
      local vim = rawget(_G, "vim")
      if not (vim and vim.json) then T.skip("needs a JSON decoder (run with nvim -l)") end
      local f = assert(io.open(Mock.modFile("gameplay/domains/streetRacing/info.json"), "rb"))
      local info = vim.json.decode(f:read("*a"))
      f:close()
      local levels = info.levels or {}
      expect.eq(#levels, 5, "number of levels")
      local last = -1
      for i, l in ipairs(levels) do
        expect.truthy(l.requiredValue > last, "level " .. i .. " needs more rep than the one before")
        last = l.requiredValue
      end
    end)
  end)
end
