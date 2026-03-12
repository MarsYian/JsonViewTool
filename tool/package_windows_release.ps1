$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildOutput = Join-Path $projectRoot "build\windows\x64\runner\Release"
$releaseDir = Join-Path $projectRoot "release"
$zipPath = Join-Path $releaseDir "JsonViewTool-windows.zip"

if (-not (Test-Path $buildOutput)) {
    throw "Release build not found. Run 'flutter build windows --release' first."
}

if (-not (Test-Path $releaseDir)) {
    New-Item -ItemType Directory -Path $releaseDir | Out-Null
}

if (Test-Path $zipPath) {
    Remove-Item $zipPath -Force
}

Compress-Archive -Path (Join-Path $buildOutput '*') -DestinationPath $zipPath

Write-Output "Created release package:"
Write-Output $zipPath
