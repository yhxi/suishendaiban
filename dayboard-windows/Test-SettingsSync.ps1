$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$p=$PSScriptRoot
$source=[IO.File]::ReadAllText("$p\\Dayboard.ps1")
$tokens=$null;$errors=$null
$tree=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$tokens,[ref]$errors)
if($errors.Count){throw $errors[0].Message}
foreach($name in @('Update-SettingsSyncControls','Initialize-SettingsSyncControls')){
    $node=$tree.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($node.Extent.Text))
}
function New-Brush([string]$hex){ [Windows.Media.BrushConverter]::new().ConvertFromString($hex) }
function Assert($ok,[string]$message){if(-not $ok){throw $message}}
function Get-CloudSession { [pscustomobject]@{token='fixture'} }
function Invoke-ManualSync($mode){ $script:requested=$mode }
function Open-SyncFailures($owner){$script:detailOwner=$owner}
function Read-XamlFixture($path){ $xml=[xml][IO.File]::ReadAllText($path); [Windows.Markup.XamlReader]::Load([System.Xml.XmlNodeReader]::new($xml)) }
$main=Read-XamlFixture "$p\\Main.xaml"
$win=Read-XamlFixture "$p\\Settings.xaml"
$main.FindName('MainSyncStatus').Text='两端数据已同步'
$script:account=$null;$script:syncState=$null;$script:syncWorker=$null;$script:lastCloudSyncAt=$null
Update-SettingsSyncControls $win
Assert ($win.FindName('SettingsSyncHeading').Text -match '未登录') 'guest status'
Assert ($win.FindName('SettingsSyncNow').Content -eq '登录后同步') 'guest action'
Assert ($win.FindName('SettingsSyncPending').Text -eq '0' -and -not $win.FindName('SettingsSyncDetails').IsEnabled) 'guest quantities'
$script:account=@{username='fixture'}
$script:syncState=@{pending=@(@{method='POST'},@{method='PATCH';failedStatus=409})}
$script:lastCloudSyncAt=[datetime]'2026-12-22T17:00:00'
Update-SettingsSyncControls $win
Assert ($win.FindName('SettingsSyncPending').Text -eq '1' -and $win.FindName('SettingsSyncFailed').Text -eq '1') 'counts'
Assert ($win.FindName('SettingsSyncLast').Text -match '2026-12-22 17:00:00') 'confirmed timestamp'
Assert ($win.FindName('SettingsSyncDetails').IsEnabled) 'failure details available'
$script:syncWorker=@{fixture=$true};Update-SettingsSyncControls $win
Assert ($win.FindName('SettingsSyncHeading').Text -match '后台同步' -and -not $win.FindName('SettingsSyncNow').IsEnabled) 'busy state'
$script:syncWorker=$null
Initialize-SettingsSyncControls $win
$win.FindName('SettingsSyncNow').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert ($script:requested -eq 'Download') 'uses existing sync mode'
$win.FindName('SettingsSyncDetails').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert ([object]::ReferenceEquals($script:detailOwner,$win)) 'failure dialog owned by settings'
$script:syncState=@{pending=@()};$main.FindName('MainSyncStatus').Text='两端数据已同步';Update-SettingsSyncControls $win
Assert ($win.FindName('SettingsSyncPending').Text -eq '0' -and $win.FindName('SettingsSyncFailed').Text -eq '0') 'live display update'
Assert ($win.FindName('SettingsTabs').Items.Count -eq 6) 'new settings tab'
$win.FindName('SettingsSyncHeading').Tag.Stop()
$win.FindName('SettingsSyncHeading').Tag.Tag=$null
$win.FindName('SettingsSyncHeading').Tag=$null
Write-Output 'PASS: Windows settings live status, guest, pending, failure, busy, timestamp and existing manual sync/failure actions.'
