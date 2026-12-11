# Builds streetRacing.zip with the mod folders at the zip root (the layout BeamNG expects).
# The zip goes OUTSIDE the mod folder by default: BeamNG mounts any zip it finds under mods/,
# so a build left inside mods/unpacked/streetRacing would load as a second, stale copy of the mod.
param([string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'streetRacing-build'))
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$zip = Join-Path $OutDir 'streetRacing.zip'

New-Item -ItemType Directory -Force $OutDir | Out-Null
if (Test-Path $zip) { Remove-Item $zip }

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::Open($zip, 'Create')
try {
  foreach ($dir in 'lua', 'scripts', 'gameplay', 'vehicles') {
    Get-ChildItem -Path (Join-Path $root $dir) -Recurse -File | ForEach-Object {
      # forward slashes so BeamNG's virtual file system finds the files
      $entry = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
      [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $_.FullName, $entry, 'Optimal') | Out-Null
    }
  }
} finally {
  $archive.Dispose()
}
Write-Output "Built $zip"
