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
    @{ File = 'RoadRage_StarterPlayerScripts.rbxmx'; Parent = "Item[@class='StarterPlayer']/Item[@class='StarterPlayerScripts']"; Replace = @('RoadRage') }
)
$counter = 0
foreach ($target in $targets) {
    $parent = $root.SelectSingleNode($target.Parent)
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

# 4. Save the copy (UTF-8, no BOM, same layout as Studio's files).
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
$baseName = [IO.Path]::GetFileNameWithoutExtension($Place) + '_Traffic'
$outPath = Join-Path $buildDir ($baseName + '.rbxlx')
$writerSettings = New-Object System.Xml.XmlWriterSettings
$writerSettings.Encoding = New-Object System.Text.UTF8Encoding $false
$writerSettings.OmitXmlDeclaration = $true
$writerSettings.CheckCharacters = $false
$writerSettings.NewLineHandling = [System.Xml.NewLineHandling]::None # keep Studio's \n line endings
$writer = [System.Xml.XmlWriter]::Create($outPath, $writerSettings)
try { $doc.Save($writer) } finally { $writer.Close() }

# 5. Double-click launcher: opens the copy in Roblox Studio (uses the .rbxlx file association).
$launcherPath = Join-Path $buildDir ("Launch " + ($baseName -replace '_', ' ') + " Test.bat")
$launcher = "@echo off`r`n" +
    "rem Opens the Road Rage test copy in Roblox Studio. When it loads, press Play (F5).`r`n" +
    "if not exist `"%~dp0$baseName.rbxlx`" (echo Put this file in the same folder as $baseName.rbxlx & pause & exit /b 1)`r`n" +
    "start `"`" `"%~dp0$baseName.rbxlx`"`r`n"
[IO.File]::WriteAllText($launcherPath, $launcher, [Text.Encoding]::ASCII)

# 6. Report.
$check = Read-Xml $outPath
$scripts = $check.SelectNodes("//Item[@class='Script' or @class='LocalScript' or @class='ModuleScript']").Count
Write-Output ("Built {0} ({1:N1} MB, {2} scripts)" -f (Split-Path -Leaf $outPath), ((Get-Item -LiteralPath $outPath).Length / 1MB), $scripts)
Write-Output ("Built {0}" -f (Split-Path -Leaf $launcherPath))
