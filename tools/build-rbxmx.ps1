<#
.SYNOPSIS
  Packs src/ into four Roblox model files (.rbxmx) that you can add to any place with
  right-click -> "Insert from File..." in Studio's Explorer. No Rojo needed.

    build/RoadRage_ReplicatedStorage.rbxmx    -> right-click ReplicatedStorage
    build/RoadRage_ServerScriptService.rbxmx  -> right-click ServerScriptService
    build/RoadRage_StarterPlayerScripts.rbxmx -> right-click StarterPlayer > StarterPlayerScripts
    build/RoadRage_ReplicatedFirst.rbxmx      -> right-click ReplicatedFirst (the loading screen)

  Each file holds one folder: ReplicatedStorage.RoadRage, ServerScriptService.RoadRageServer,
  StarterPlayerScripts.RoadRage and ReplicatedFirst.RoadRage. Delete the old folders before inserting a new build so you don't
  end up with two copies.

  Run from anywhere:
    powershell -ExecutionPolicy Bypass -File tools\build-rbxmx.ps1
#>
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $projectRoot 'build'
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$script:referent = 0

function New-Referent {
    $script:referent++
    return 'RBX' + $script:referent.ToString('X8')
}

function ConvertTo-XmlText([string]$text) {
    return [System.Security.SecurityElement]::Escape($text)
}

# Rojo naming: Name.server.luau -> Script, Name.client.luau -> LocalScript, Name.luau -> ModuleScript
function Add-Script([System.Text.StringBuilder]$sb, [System.IO.FileInfo]$file) {
    $fileName = $file.Name
    if ($fileName -like '*.server.luau') {
        $class = 'Script'
        $name = $fileName.Substring(0, $fileName.Length - '.server.luau'.Length)
    } elseif ($fileName -like '*.client.luau') {
        $class = 'LocalScript'
        $name = $fileName.Substring(0, $fileName.Length - '.client.luau'.Length)
    } else {
        $class = 'ModuleScript'
        $name = $fileName.Substring(0, $fileName.Length - '.luau'.Length)
    }
    $source = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
    # A CDATA section can't contain "]]>", so split it if a script ever does.
    $safeSource = $source.Replace(']]>', ']]]]><![CDATA[>')
    [void]$sb.AppendLine("<Item class=`"$class`" referent=`"$(New-Referent)`">")
    [void]$sb.AppendLine('<Properties>')
    [void]$sb.AppendLine("<string name=`"Name`">$(ConvertTo-XmlText $name)</string>")
    [void]$sb.Append('<ProtectedString name="Source"><![CDATA[').Append($safeSource).AppendLine(']]></ProtectedString>')
    [void]$sb.AppendLine('</Properties>')
    [void]$sb.AppendLine('</Item>')
}

function Add-Folder([System.Text.StringBuilder]$sb, [string]$path, [string]$name) {
    [void]$sb.AppendLine("<Item class=`"Folder`" referent=`"$(New-Referent)`">")
    [void]$sb.AppendLine("<Properties><string name=`"Name`">$(ConvertTo-XmlText $name)</string></Properties>")
    foreach ($entry in (Get-ChildItem -LiteralPath $path | Sort-Object Name)) {
        if ($entry.PSIsContainer) {
            Add-Folder $sb $entry.FullName $entry.Name
        } elseif ($entry.Name -like '*.luau') {
            Add-Script $sb $entry
        }
    }
    [void]$sb.AppendLine('</Item>')
}

# Root folder names must match default.project.json.
$targets = @(
    @{ Source = 'src\shared'; Root = 'RoadRage'; Output = 'RoadRage_ReplicatedStorage.rbxmx' },
    @{ Source = 'src\server'; Root = 'RoadRageServer'; Output = 'RoadRage_ServerScriptService.rbxmx' },
    @{ Source = 'src\client'; Root = 'RoadRage'; Output = 'RoadRage_StarterPlayerScripts.rbxmx' },
    @{ Source = 'src\first'; Root = 'RoadRage'; Output = 'RoadRage_ReplicatedFirst.rbxmx' }
)

New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

foreach ($target in $targets) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">')
    Add-Folder $sb (Join-Path $projectRoot $target.Source) $target.Root
    [void]$sb.AppendLine('</roblox>')

    $outPath = Join-Path $buildDir $target.Output
    [System.IO.File]::WriteAllText($outPath, $sb.ToString(), $utf8NoBom)

    # Sanity check: the file must be well-formed XML.
    $xml = New-Object System.Xml.XmlDocument
    $xml.Load($outPath)
    $scripts = $xml.SelectNodes("//Item[@class='Script' or @class='LocalScript' or @class='ModuleScript']").Count
    Write-Output ("Built {0}: {1} scripts, {2:N0} KB" -f $target.Output, $scripts, ((Get-Item -LiteralPath $outPath).Length / 1KB))
}
