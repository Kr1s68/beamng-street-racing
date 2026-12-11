# Builds dist\streetRacing.zip with the mod folders at the zip root (the layout BeamNG expects).
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$dist = Join-Path $root 'dist'
$zip = Join-Path $dist 'streetRacing.zip'

New-Item -ItemType Directory -Force $dist | Out-Null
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
