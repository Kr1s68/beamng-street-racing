-- Tiny test framework: describe / it / expect, with a summary and an exit code.

local function print(s) io.stdout:write(tostring(s or ""), "\n") io.stdout:flush() end

local T = {results = {passed = 0, failed = 0, skipped = 0}, failures = {}}
local currentSuite = ""

local function fmt(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

function T.describe(name, fn)
  local prev = currentSuite
  currentSuite = (prev ~= "" and (prev .. " > ") or "") .. name
  fn()
  currentSuite = prev
end

function T.it(name, fn)
  local full = currentSuite .. " > " .. name
  local ok, err = xpcall(fn, function(e)
    if type(e) == "table" and e.skip then return e end
    return debug.traceback(tostring(e), 2)
  end)
  if ok then
    T.results.passed = T.results.passed + 1
    print("  PASS  " .. full)
  elseif type(err) == "table" and err.skip then
    T.results.skipped = T.results.skipped + 1
    print("  SKIP  " .. full .. "  (" .. err.reason .. ")")
  else
    T.results.failed = T.results.failed + 1
    table.insert(T.failures, {name = full, err = err})
    print("  FAIL  " .. full)
  end
end

function T.skip(reason) error({skip = true, reason = reason}, 0) end

local expect = {}
function expect.eq(actual, expected, msg)
  if actual ~= expected then
    error((msg and (msg .. ": ") or "") .. "expected " .. fmt(expected) .. ", got " .. fmt(actual), 2)
  end
end
function expect.truthy(v, msg) if not v then error((msg or "expected a truthy value") .. ", got " .. fmt(v), 2) end end
function expect.falsy(v, msg) if v then error((msg or "expected a falsy value") .. ", got " .. fmt(v), 2) end end
function expect.near(a, b, tol, msg)
  if type(a) ~= "number" or math.abs(a - b) > (tol or 1e-6) then
    error((msg and (msg .. ": ") or "") .. "expected ~" .. fmt(b) .. ", got " .. fmt(a), 2)
  end
end
function expect.between(v, lo, hi, msg)
  if type(v) ~= "number" or v < lo or v > hi then
    error((msg and (msg .. ": ") or "") .. "expected " .. fmt(v) .. " to be in [" .. lo .. ", " .. hi .. "]", 2)
  end
end
function expect.type(v, t, msg)
  if type(v) ~= t then error((msg and (msg .. ": ") or "") .. "expected a " .. t .. ", got " .. type(v), 2) end
end
function expect.contains(list, pattern, msg)
  for _, s in ipairs(list) do
    if type(s) == "string" and s:find(pattern, 1, true) then return s end
  end
  error((msg and (msg .. ": ") or "") .. "no entry contains " .. fmt(pattern), 2)
end
function expect.notContains(list, pattern, msg)
  for _, s in ipairs(list) do
    if type(s) == "string" and s:find(pattern, 1, true) then
      error((msg and (msg .. ": ") or "") .. "unexpected entry " .. fmt(s), 2)
    end
  end
end
function expect.noError(fn, msg)
  local ok, err = pcall(fn)
  if not ok then error((msg and (msg .. ": ") or "") .. tostring(err), 2) end
end
function expect.errors(fn, pattern, msg)
  local ok, err = pcall(fn)
  if ok then error((msg or "expected an error") .. ", but the call succeeded", 2) end
  if pattern and not tostring(err):find(pattern, 1, true) then
    error((msg and (msg .. ": ") or "") .. "error " .. fmt(tostring(err)) .. " does not mention " .. fmt(pattern), 2)
  end
end
T.expect = expect

function T.summary()
  local r = T.results
  print("")
  for _, f in ipairs(T.failures) do
    print("FAILED: " .. f.name)
    print("  " .. tostring(f.err):gsub("\n", "\n  "))
    print("")
  end
  print(string.format("%d passed, %d failed, %d skipped", r.passed, r.failed, r.skipped))
  return r.failed == 0
end

return T
