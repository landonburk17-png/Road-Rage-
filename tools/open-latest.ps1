<#
.SYNOPSIS
  Opens the CURRENT build of Rush Hour Rage in Roblox Studio. It pulls the latest main from GitHub,
  rebuilds the test copy of your place with that code (tools\make-test-place.ps1), and opens the
  copy. Double-click "Open Latest Build.bat" in the repo folder to run it.

    powershell -ExecutionPolicy Bypass -File tools\open-latest.ps1 [-Place "C:\path\to\Road_Rage_V2.rbxlx"] [-NoPull]

  Why: a launcher that only opens build\<Place>_Traffic.rbxlx opens the code as it was the last
  time that copy was built, however many pull requests were merged since.

  -Place   your ORIGINAL place file (.rbxlx), not the _Traffic copy. Remembered in
           build\place-path.txt after the first run, so later runs need nothing.
  -NoPull  build from the files in this folder as they are (testing a local branch).

  Your original place file is never modified. The test copy is rebuilt from it every time, so
  anything saved INTO the test copy is replaced: the previous copy is kept in build\previous\.
  Make map edits in the original place. With Rojo connected, Studio already has the latest code
  once this folder is pulled; this script is for the test copy.
#>
param(
    [string]$Place,
    [switch]$NoPull
)
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $projectRoot 'build'
$rememberFile = Join-Path $buildDir 'place-path.txt'
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

function Stop-WithMessage([string]$text) {
    Write-Host ''
    Write-Host $text -ForegroundColor Red
    exit 1
}

# 1. The place to build from: the argument, else the remembered path, else the usual spots.
if (-not $Place -and (Test-Path -LiteralPath $rememberFile)) {
    $Place = (Get-Content -LiteralPath $rememberFile -Raw).Trim()
}
if (-not $Place) {
    $home_ = $env:USERPROFILE
    $guesses = @(
        (Join-Path $home_ 'Downloads\Road_Rage_V2.rbxlx'),
        (Join-Path $home_ 'Documents\Road_Rage_V2.rbxlx'),
        (Join-Path $home_ 'Desktop\Road_Rage_V2.rbxlx'),
        (Join-Path $home_ 'RobloxProject\Road_Rage_V2.rbxlx')
    )
    $Place = $guesses | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if (-not $Place -or -not (Test-Path -LiteralPath $Place)) {
    Stop-WithMessage ("Couldn't find your place file. Run this once with its path:`n" +
        "  powershell -ExecutionPolicy Bypass -File tools\open-latest.ps1 -Place `"C:\path\to\Road_Rage_V2.rbxlx`"")
}
$Place = (Resolve-Path -LiteralPath $Place).Path
if ([IO.Path]::GetFileNameWithoutExtension($Place) -like '*_Traffic') {
    Stop-WithMessage ("$Place is a test copy this tool made. Point -Place at your ORIGINAL place file " +
        "(the one without _Traffic in its name), so every build starts clean.")
}

# 2. The latest main, when it's safe to pull: on main, with no uncommitted changes.
$git = Get-Command git -ErrorAction SilentlyContinue
if (-not $git) {
    Write-Warning 'git is not installed (or not on PATH), so nothing was pulled. Building the files as they are.'
} else {
    Push-Location $projectRoot
    try {
        if (-not $NoPull) {
            $branch = (git rev-parse --abbrev-ref HEAD | Out-String).Trim()
            $dirty = (git status --porcelain --untracked-files=no | Out-String).Trim()
            if ($branch -ne 'main') {
                Write-Warning "This folder is on branch '$branch', not main, so nothing was pulled. Building that branch as it is."
            } elseif ($dirty) {
                Write-Warning 'This folder has uncommitted changes, so nothing was pulled. Building the files as they are.'
            } else {
                Write-Host 'Getting the latest main from GitHub...'
                git pull --ff-only origin main
                if ($LASTEXITCODE -ne 0) {
                    Write-Warning "Couldn't pull main (offline, or this folder has commits main doesn't). Building the files as they are."
                }
            }
        }
        $head = (git log -1 --format='%h %ad %s' --date=short | Out-String).Trim()
        Write-Host "Building: $head"
    } finally {
        Pop-Location
    }
}

# 3. Studio keeps a file it has open in memory: opening the new copy beside an old window would
#    leave two builds open, and the old window is the outdated one.
$baseName = [IO.Path]::GetFileNameWithoutExtension($Place) + '_Traffic'
$outPath = Join-Path $buildDir ($baseName + '.rbxlx')
$open = @(Get-Process -Name 'RobloxStudioBeta' -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowTitle -like "*$baseName*" })
if ($open.Count -gt 0) {
    Write-Host ''
    Write-Host "Roblox Studio has $baseName open. Close that window (don't save it), then press Enter." -ForegroundColor Yellow
    [void](Read-Host)
}

# 4. Keep the previous copy, in case something was saved into it by mistake.
if (Test-Path -LiteralPath $outPath) {
    $previousDir = Join-Path $buildDir 'previous'
    New-Item -ItemType Directory -Force -Path $previousDir | Out-Null
    Copy-Item -LiteralPath $outPath -Destination (Join-Path $previousDir ($baseName + '.rbxlx')) -Force
}

# 5. Rebuild the copy from the original place and the code in this folder.
try {
    & (Join-Path $PSScriptRoot 'make-test-place.ps1') -Place $Place
} catch {
    Stop-WithMessage ("Building the test copy failed: " + $_.Exception.Message)
}
Set-Content -LiteralPath $rememberFile -Value $Place -Encoding UTF8

# 6. Open it. Through the .rbxlx file association when Windows has one; many PCs don't ("Application
#    not found"), so then Studio itself is found in its install folders and given the file.
Write-Host "Opening $baseName.rbxlx in Roblox Studio. When it loads, press Play (F5)."
$opened = $false
try {
    Start-Process -FilePath $outPath -ErrorAction Stop
    $opened = $true
} catch {
    $roots = @()
    foreach ($base in @($env:LOCALAPPDATA, ${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
        if ($base) {
            $dir = Join-Path $base 'Roblox\Versions'
            if (Test-Path -LiteralPath $dir) { $roots += $dir }
        }
    }
    $studio = $roots | ForEach-Object {
        Get-ChildItem -LiteralPath $_ -Recurse -Filter 'RobloxStudioBeta.exe' -ErrorAction SilentlyContinue
    } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($studio) {
        # Studio opens a local file with -task EditFile -localPlaceFile; an older Studio that doesn't
        # know those still starts, on its start page.
        try {
            Start-Process -FilePath $studio.FullName -ArgumentList @('-task', 'EditFile', '-localPlaceFile', "`"$outPath`"") -ErrorAction Stop
            $opened = $true
        } catch {
            $opened = $false
        }
    }
}
if (-not $opened) {
    Write-Host ''
    Write-Host "Couldn't start Roblox Studio from here. Open Studio yourself, then File > Open from File and pick:" -ForegroundColor Yellow
    Write-Host "  $outPath"
    exit 1
}
