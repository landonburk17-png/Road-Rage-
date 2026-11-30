<#
.SYNOPSIS
  Builds the files to upload as knowledge in a Claude Project (Claude app > Projects):
  the project rules, the design docs, all add-on code, and (optionally) the host game's own
  scripts pulled out of the place file. Output: claude-ai-project\knowledge\*.md

    powershell -ExecutionPolicy Bypass -File tools\build-knowledge-pack.ps1 -Place "C:\path\to\Road_Rage_V2.rbxlx"

  Re-run it and re-upload after big changes so the Project stays current.
#>
param([string]$Place = '')
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$outDir = Join-Path $projectRoot 'claude-ai-project\knowledge'
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
Get-ChildItem -LiteralPath $outDir -Filter *.md | Remove-Item -Force

function Read-Text([string]$path) { return [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) }
function Write-Text([string]$name, [string]$text) { [IO.File]::WriteAllText((Join-Path $outDir $name), $text, $utf8NoBom) }

# 1. Project rules and design docs, copied as they are.
Write-Text '01-CLAUDE.md' (Read-Text (Join-Path $projectRoot 'CLAUDE.md'))
$n = 2
foreach ($doc in @('GAME_DESIGN', 'MONETIZATION', 'VIRAL_PLAYBOOK', 'VOICE_CHAT')) {
    Write-Text ('{0:D2}-{1}.md' -f $n, $doc) (Read-Text (Join-Path $projectRoot "docs\$doc.md"))
    $n++
}

# 2. Add-on code: one file per side, every script in a fenced block under its repo path.
function New-CodeBundle([string]$title, [string]$folder, [string]$studioRoot) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# $title")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("Every script in ``$folder`` (it becomes ``$studioRoot`` in Studio). The repo copy is the source of truth.")
    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $projectRoot $folder) -Recurse -File -Filter *.luau | Sort-Object FullName)) {
        $relative = $file.FullName.Substring($projectRoot.Length + 1).Replace('\', '/')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine("## $relative")
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('````lua')
        [void]$sb.AppendLine((Read-Text $file.FullName).TrimEnd())
        [void]$sb.AppendLine('````')
    }
    return $sb.ToString()
}
Write-Text ('{0:D2}-code-shared.md' -f $n) (New-CodeBundle 'Add-on code: shared modules' 'src\shared' 'ReplicatedStorage.RoadRage'); $n++
Write-Text ('{0:D2}-code-server.md' -f $n) (New-CodeBundle 'Add-on code: server' 'src\server' 'ServerScriptService.RoadRageServer'); $n++
Write-Text ('{0:D2}-code-client.md' -f $n) (New-CodeBundle 'Add-on code: client' 'src\client' 'StarterPlayer.StarterPlayerScripts.RoadRage'); $n++

# 3. The host game's own scripts, read from the place file (everything outside the add-on folders).
if ($Place -ne '') {
    if (-not (Test-Path -LiteralPath $Place)) { throw "Place file not found: $Place" }
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.CheckCharacters = $false
    $xml = New-Object System.Xml.XmlDocument
    $reader = [System.Xml.XmlReader]::Create($Place, $settings)
    try { $xml.Load($reader) } finally { $reader.Close() }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Host game scripts ($(Split-Path -Leaf $Place))")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("The team's own game code, exported from the place file. It runs alongside the add-on; see 01-CLAUDE.md, section 'The host game'. Changes to these scripts must be pasted into Studio by hand.")
    $addonFolders = @('RoadRage', 'RoadRageServer')
    $count = 0
    foreach ($item in $xml.SelectNodes("//Item[@class='Script' or @class='LocalScript' or @class='ModuleScript']")) {
        $names = @()
        $skip = $false
        $node = $item
        while ($node -and $node.LocalName -eq 'Item') {
            $name = $node.SelectSingleNode("Properties/string[@name='Name']").InnerText
            if ($node.GetAttribute('class') -eq 'Folder' -and $addonFolders -contains $name) { $skip = $true }
            $names = ,$name + $names
            $node = $node.ParentNode
        }
        if ($skip) { continue }
        $sourceNode = $item.SelectSingleNode("Properties/ProtectedString[@name='Source']")
        $source = if ($sourceNode) { $sourceNode.InnerText } else { '' }
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine("## $($names -join '.') ($($item.GetAttribute('class')))")
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('````lua')
        [void]$sb.AppendLine($source.TrimEnd())
        [void]$sb.AppendLine('````')
        $count++
    }
    Write-Text ('{0:D2}-host-game-scripts.md' -f $n) $sb.ToString()
    Write-Output "Exported $count host game scripts from $(Split-Path -Leaf $Place)"
}

Get-ChildItem -LiteralPath $outDir -Filter *.md | Sort-Object Name | ForEach-Object {
    Write-Output ("{0,-28} {1,7:N1} KB" -f $_.Name, ($_.Length / 1KB))
}
