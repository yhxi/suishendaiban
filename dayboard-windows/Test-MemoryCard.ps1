[Console]::OutputEncoding=[Text.Encoding]::UTF8
$ErrorActionPreference='Stop'
$p=$PSScriptRoot
Add-Type -AssemblyName PresentationFramework
if(-not ('LocalPhysicalMemory' -as [type])) { Add-Type -Path "$p\LocalPhysicalMemory.cs" }
function Check($x,[string]$label){ if(-not $x){throw $label} }
$pt=$null;$pe=$null;$ast=[Management.Automation.Language.Parser]::ParseFile("$p\Dayboard.ps1",[ref]$pt,[ref]$pe)
Check ($pe.Count -eq 0) 'Source parse failed'
foreach($n in 'Update-MemoryCard','Initialize-MemoryCard','Get-DefaultLayout'){
  $def=$ast.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $n},$true)
  Check ($null -ne $def) "Missing $n"
  . ([scriptblock]::Create($def.Extent.Text))
}
$s=[LocalPhysicalMemory]::Read()
Check ($null -ne $s -and $s.Total -gt 0 -and $s.Used+$s.Available -eq $s.Total -and $s.Percent -ge 0 -and $s.Percent -le 100) 'Invalid physical RAM sample'
$card=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\Mini.xaml"))
$panel=$card.FindName('MemoryContent')
$panel.Visibility='Visible'
Initialize-MemoryCard $card
Update-MemoryCard $card
Check ($card.FindName('MemoryPercent').Text -match '^([0-9]|[1-9][0-9]|100)%$') 'Percent not displayed'
Check ($card.FindName('MemoryAmounts').Text -match '已用.*GB.*可用.*GB') 'Usage/available label missing'
Check ($card.FindName('MemoryGauge').Value -ge 0 -and $card.FindName('MemoryGauge').Value -le 100) 'Gauge out of range'
$timer=$panel.Tag
Check (!$timer.IsEnabled -and $timer.Interval.TotalSeconds -eq 3) 'Hidden card should not poll'
$card.Close()
Check (!$timer.IsEnabled -and $null -eq $timer.Tag -and $null -eq $panel.Tag -and !$card.IsVisible) 'Timer did not stop and release card'
$layout=Get-DefaultLayout
Check ($layout.memory.width -gt 0) 'Memory size not persisted in model'
$x=[xml][IO.File]::ReadAllText("$p\Main.xaml")
Check ($x.SelectNodes("//*[local-name()='MenuItem' and @Tag='memory']").Count -eq 1) 'Memory menu missing'
'PASS: real aggregate readings, offscreen display and timer teardown.'
