# Runs the mod's tests with LuaJIT (the same Lua the game uses).
# Uses luajit if installed, otherwise Neovim (which ships LuaJIT): winget install Neovim.Neovim
# Optional: .\tests\run.ps1 streetRacing   (only test files whose name contains "streetRacing")
param([string]$Only)
$ErrorActionPreference = 'Stop'
$runner = Join-Path $PSScriptRoot 'run.lua'
$luajit = Get-Command luajit -ErrorAction SilentlyContinue
$nvim = Get-Command nvim -ErrorAction SilentlyContinue
if ($luajit) { & $luajit.Source $runner $Only }
elseif ($nvim) { & $nvim.Source -l $runner $Only }
else { throw 'Need luajit or Neovim (nvim) to run the tests. Install one: winget install Neovim.Neovim' }
exit $LASTEXITCODE
