<#
.SYNOPSIS
  Makes a ready-to-play COPY of a place file with the Road Rage add-on merged in, plus a
  double-click launcher. Your original place file is never modified.

    powershell -ExecutionPolicy Bypass -File tools\make-test-place.ps1 -Place "C:\path\to\Road_Rage_V2.rbxlx"

  Output (in build\):
    <PlaceName>_Traffic.rbxlx                 the copy, with the add-on installed
    Launch <PlaceName> Traffic Test.bat       opens that copy in Roblox Studio

  Then press Play (F5) in Studio. Rerun this after every change to src/.
  Only XML places (.rbxlx) work. In Studio: File > Save to File As... and pick .rbxlx.
#>
param(
    [Parameter(Mandatory = $true)][string]$Place
)
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $projectRoot 'build'

if (-not (Test-Path -LiteralPath $Place)) { throw "Place file not found: $Place" }
if ([IO.Path]::GetExtension($Place).ToLowerInvariant() -ne '.rbxlx') {
    throw 'Only XML place files (.rbxlx) are supported. In Studio: File > Save to File As... and choose .rbxlx.'
}

# 1. Fresh build of the add-on (build\RoadRage_*.rbxmx).
& (Join-Path $PSScriptRoot 'build-rbxmx.ps1') | Out-Null

# 2. Load the place. Keep its formatting and tolerate odd characters some places contain.
$readerSettings = New-Object System.Xml.XmlReaderSettings
$readerSettings.CheckCharacters = $false
function Read-Xml([string]$path) {
    $xml = New-Object System.Xml.XmlDocument
    $xml.PreserveWhitespace = $true
    $reader = [System.Xml.XmlReader]::Create($path, $readerSettings)
    try { $xml.Load($reader) } finally { $reader.Close() }
    return $xml
}
$doc = Read-Xml $Place
$root = $doc.DocumentElement

# 3. Merge each add-on folder into its service. Older copies of the add-on are replaced;
#    the host game's own scripts are never touched (only Folders with our names are removed).
$targets = @(
    @{ File = 'RoadRage_ReplicatedStorage.rbxmx'; Parent = "Item[@class='ReplicatedStorage']"; Replace = @('RoadRage') },
    @{ File = 'RoadRage_ServerScriptService.rbxmx'; Parent = "Item[@class='ServerScriptService']"; Replace = @('RoadRageServer', 'RoadRage') },
    @{ File = 'RoadRage_StarterPlayerScripts.rbxmx'; Parent = "Item[@class='StarterPlayer']/Item[@class='StarterPlayerScripts']"; Replace = @('RoadRage') },
    @{ File = 'RoadRage_ReplicatedFirst.rbxmx'; Parent = "Item[@class='ReplicatedFirst']"; Replace = @('RoadRage'); Optional = $true }
)
$counter = 0
foreach ($target in $targets) {
    $parent = $root.SelectSingleNode($target.Parent)
    if (-not $parent -and $target.Optional) {
        Write-Warning "No $($target.Parent) in the place file, so $($target.File) was skipped (the loading screen won't show)."
        continue
    }
    if (-not $parent) { throw "Couldn't find $($target.Parent) in the place file." }

    foreach ($name in $target.Replace) {
        foreach ($old in @($parent.SelectNodes("Item[@class='Folder'][Properties/string[@name='Name']='$name']"))) {
            [void]$parent.RemoveChild($old)
        }
    }

    $model = Read-Xml (Join-Path $buildDir $target.File)
    $folder = $model.DocumentElement.SelectSingleNode('Item')
    # Referents must be unique in the whole file; this prefix can't clash with Studio's own.
    foreach ($item in @($folder.SelectNodes('descendant-or-self::Item'))) {
        $counter++
        $item.SetAttribute('referent', 'RBXROADRAGE' + $counter.ToString('D6'))
    }
    [void]$parent.AppendChild($doc.ImportNode($folder, $true))
}

# Install the garage wiring into the two stock V2 scripts on the copy. Custom hosts can use
# the add-on-only build or port the integration from host/ without overwriting local edits.
$hostTargets = @(
    @{ Parent = "Item[@class='ServerScriptService']"; Class = 'Script'; Name = 'RoadRage'; Source = 'host/RoadRage.server.luau'; StockHash = 'b52d771e49bbf0d139c0097f5cef5089ddd81c0716ff9a2cec6ec87ab2903ef4' },
    @{ Parent = "Item[@class='StarterPlayer']/Item[@class='StarterPlayerScripts']"; Class = 'LocalScript'; Name = 'RoadRageClient'; Source = 'host/RoadRageClient.client.luau'; StockHash = @('8af2fc5d3295f735bda15b6668d527b3ae32a6ee739e69d2c367de2e3f7dd8e6', '8c1716bb808acd0ac99203a0aa53fffa858f14dc3665ad2253b0abdd731d5ab1') }
)
function Get-SourceHash([string]$text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($text.Replace("`r`n", "`n").Trim())
    $hash = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
}
foreach ($target in $hostTargets) {
    $node = $root.SelectSingleNode("$($target.Parent)/Item[@class='$($target.Class)'][Properties/string[@name='Name']='$($target.Name)']/Properties/*[@name='Source']")
    if (-not $node) { continue }
    $source = [IO.File]::ReadAllText((Join-Path $projectRoot $target.Source))
    $existingHash = Get-SourceHash $node.InnerText
    if ($existingHash -notin $target.StockHash -and $existingHash -ne (Get-SourceHash $source)) {
        throw "Custom $($target.Name) detected. Build from your original stock V2 copy, or merge $($target.Source) into your customized host and use the Rojo garage project."
    }
    $node.InnerText = $source
}

# 4. Save a UTF-8 copy with the Roblox root at byte zero for format-sniffing readers.
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
$baseName = [IO.Path]::GetFileNameWithoutExtension($Place) + '_Traffic'
$outPath = Join-Path $buildDir ($baseName + '.rbxlx')
$writerSettings = New-Object System.Xml.XmlWriterSettings
$writerSettings.Encoding = New-Object System.Text.UTF8Encoding $false
$writerSettings.OmitXmlDeclaration = $true
$writerSettings.CheckCharacters = $false
$writerSettings.NewLineHandling = [System.Xml.NewLineHandling]::None # keep Studio's \n line endings
$writer = [System.Xml.XmlWriter]::Create($outPath, $writerSettings)
try { $root.WriteTo($writer) } finally { $writer.Close() }

# 5. Double-click launcher. It used to open this copy as built, so it went out of date with every
#    merged pull request. Now it runs tools\open-latest.ps1: pull main, rebuild this copy, open it.
$launcherPath = Join-Path $buildDir ("Launch " + ($baseName -replace '_', ' ') + " Test.bat")
$fullPlace = (Resolve-Path -LiteralPath $Place).Path
$launcher = "@echo off`r`n" +
    "chcp 65001 >nul`r`n" +
    "rem Pulls the latest main, rebuilds the Road Rage test copy and opens it in Roblox Studio.`r`n" +
    "rem When it loads, press Play (F5).`r`n" +
    "powershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0..\tools\open-latest.ps1`" -Place `"$fullPlace`"`r`n" +
    "if errorlevel 1 pause`r`n"
[IO.File]::WriteAllText($launcherPath, $launcher, (New-Object System.Text.UTF8Encoding $false)) # no BOM: cmd would read it as text

# 6. Report.
$check = Read-Xml $outPath
$scripts = $check.SelectNodes("//Item[@class='Script' or @class='LocalScript' or @class='ModuleScript']").Count
Write-Output ("Built {0} ({1:N1} MB, {2} scripts)" -f (Split-Path -Leaf $outPath), ((Get-Item -LiteralPath $outPath).Length / 1MB), $scripts)
Write-Output ("Built {0}" -f (Split-Path -Leaf $launcherPath))
