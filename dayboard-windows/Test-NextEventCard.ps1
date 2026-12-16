[Console]::OutputEncoding=[Text.Encoding]::UTF8
$ErrorActionPreference='Stop'
$p=$PSScriptRoot
Add-Type -AssemblyName PresentationFramework
function Check($x,[string]$msg){if(-not $x){throw $msg}}
$pt=$null;$pe=$null;$ast=[Management.Automation.Language.Parser]::ParseFile("$p\Dayboard.ps1",[ref]$pt,[ref]$pe)
Check ($pe.Count -eq 0) 'Unexpected parse failure'
foreach($n in 'Get-NextDesktopEvent','Update-NextEventCard') {
  $def=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $n},$true)
  Check ($null -ne $def) "Missing $n"
  . ([scriptblock]::Create($def.Extent.Text))
}
$n=[DateTime]::new(2026,12,16,13,25,0,[DateTimeKind]::Local)
$script:phoneCalendarEvents=@(
  [pscustomobject]@{title='Ongoing';start=$n.AddMinutes(-4);allDay=$false},
  [pscustomobject]@{title='Later';start=$n.AddHours(6);allDay=$false},
  [pscustomobject]@{title='All day';start=$n.AddMinutes(10);allDay=$true},
  [pscustomobject]@{title='Next';start=$n.AddMinutes(35);allDay=$false})
$result=Get-NextDesktopEvent $script:phoneCalendarEvents $n
Check ($result.title -ceq 'Next' -and $result.starts -match '14:00' -and $result.remaining -match '35 分钟') 'Next event ordering or remaining time'
$card=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\Mini.xaml"))
$script:account=[pscustomobject]@{id='synthetic'}
$script:phoneCalendarStatus='offline'
Update-NextEventCard $card $n
Check ($card.FindName('NextEventTitle').Text -ceq 'Next' -and $card.FindName('NextEventHint').Text -match '上次读取') 'Offline last-known rendering'
$script:account=$null
Update-NextEventCard $card $n
Check ($card.FindName('NextEventTitle').Text -notmatch 'Next' -and $card.FindName('NextEventHint').Text -match '登录') 'Signed-out events not redacted'
$x=[xml][IO.File]::ReadAllText("$p\Main.xaml")
foreach($kind in 'todo','calendar','search','note','memory','pomodoro','nextEvent'){
  Check ($x.SelectNodes("//*[local-name()='MenuItem' and @Tag='$kind']").Count -eq 1) "Card menu missing or duplicate: $kind"
}
Check (!$card.IsVisible) 'Fixture unexpectedly shown'
'PASS: upcoming timed events, no all-day/ongoing events, secure signout, stale hint and seven card entries.'
