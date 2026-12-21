$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Updates.ps1')

function New-Row([string]$Tag, [string]$Version) {
    $name = "suishendaiban-windows-v$Version-x64.exe"
    [pscustomobject]@{
        tag_name = $Tag; draft = $false; prerelease = $false
        assets = @([pscustomobject]@{
            name = $name; state = 'uploaded'; size = 19000; digest = 'sha256:' + ('a' * 64)
            browser_download_url = "https://github.com/yhxi/suishendaiban/releases/download/$Tag/$name"
        })
    }
}
$legacy = New-Row 'windows-v1.0.25' '1.0.25'
$legacyTwin = New-Row 'windows-v1.1.0' '1.1.0'
$shared = New-Row 'v1.1.0' '1.1.0'
$bad = @()
$row = New-Row 'v2.0.0' '2.0.0'; $row.assets[0].digest = $null; $bad += $row
$row = New-Row 'v2.0.1' '2.0.1'; $row.assets[0].browser_download_url = 'https://example.com/bad.exe'; $bad += $row
$row = New-Row 'v2.0.2' '2.0.2'; $row.assets[0].size = 26214401; $bad += $row
$row = New-Row 'v2.0.3' '2.0.3'; $row.assets[0].name = 'suishendaiban-harmony-v2.0.3-unsigned.hap'; $bad += $row
$row = New-Row 'v2.0.4' '2.0.4'; $row.assets[0].state = 'new'; $bad += $row
$row = New-Row 'v2.0.5' '2.0.5'; $row.draft = $true; $bad += $row
$row = New-Row 'v2.0.6' '2.0.6'; $row.prerelease = $true; $bad += $row
$row = New-Row 'v2.0.7-rc1' '2.0.7'; $bad += $row
$row = New-Row 'harmony-v2.0.8' '2.0.8'; $bad += $row
$row = New-Row 'v2.0.9' '2.0.9'; $row.assets += $row.assets[0]; $bad += $row

if ((Find-WindowsRelease @($legacy) '1.0.24').version -ne [version]'1.0.25') { throw 'Legacy release not selected' }
if ((Find-WindowsRelease (@($legacyTwin, $shared) + $bad) '1.0.26').url -cne $shared.assets[0].browser_download_url) { throw 'Shared release not selected' }
if (Find-WindowsRelease $bad '1.0.26') { throw 'Invalid release selected' }
if (Find-WindowsRelease @($shared, $legacy) '1.1.0') { throw 'Expected current version' }
$higher = New-Row 'v1.10.0' '1.10.0'
if ((Find-WindowsRelease @($higher, $shared) '1.0.26').version -ne [version]'1.10.0') { throw 'Version sort failed' }
$installer = New-Row 'windows-v1.1.9' '1.1.9'
$setupAsset = (New-Row 'windows-v1.1.9' '1.1.9').assets[0]
$setupAsset.name = 'suishendaiban-windows-v1.1.9-x64-setup.exe'
$setupAsset.browser_download_url = "https://github.com/yhxi/suishendaiban/releases/download/$($installer.tag_name)/$($setupAsset.name)"
$installer.assets += $setupAsset
if ((Find-WindowsRelease @($installer) '1.1.5').name -cne $setupAsset.name) { throw 'Expected the Windows installer' }
'PASS: installer preferred, stable shared and legacy releases, invalid and Harmony-only assets ignored, numeric ordering, no downgrade'
