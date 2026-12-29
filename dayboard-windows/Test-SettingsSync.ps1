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
# The settings window must have room for the general tab and stay scrollable
# without painting a scrollbar, including when a high-DPI monitor constrains it.
Assert ($win.Width -eq 640 -and $win.Height -eq 500) 'roomier settings window'
[void]$win.Resources.MergedDictionaries.Add((Read-XamlFixture (Join-Path $p 'Theme.xaml')))
$tabs=$win.FindName('SettingsTabs')
foreach($tab in $tabs.Items){
    $scroll=$tab.Content
    Assert ($scroll -is [Windows.Controls.ScrollViewer]) 'settings tab keeps scroll viewer'
    Assert ($scroll.VerticalScrollBarVisibility -eq 'Hidden' -and $scroll.HorizontalScrollBarVisibility -eq 'Disabled') 'hide scrollbars but retain vertical scrolling'
}
$general=$tabs.Items[0].Content
$win.FindName('BossHotkey').Text='Ctrl+Alt+H'
$win.FindName('BossHotkeyStatus').Text='A shortcut may be unavailable if another application already uses it.'
$general.Measure([Windows.Size]::new(600,390))
$general.Arrange([Windows.Rect]::new(0,0,600,390))
$general.UpdateLayout()
Assert ($general.ScrollableHeight -lt 1) 'general settings fit at normal size'
$general.Measure([Windows.Size]::new(440,180))
$general.Arrange([Windows.Rect]::new(0,0,440,180))
$general.UpdateLayout()
Assert ($general.ScrollableHeight -gt 0) 'small-screen content remains scrollable'
$general.ScrollToEnd()
$general.UpdateLayout()
Assert ($general.VerticalOffset -gt 0) 'hidden scrollbar still allows vertical scrolling'
$win.FindName('SettingsSyncHeading').Tag.Stop()
$win.FindName('SettingsSyncHeading').Tag.Tag=$null
$win.FindName('SettingsSyncHeading').Tag=$null
Write-Output 'PASS: Windows settings live status, guest, pending, failure, busy, timestamp and existing manual sync/failure actions.'
