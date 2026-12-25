[CmdletBinding()]
param([switch]$CompareBaseline)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$p=$PSScriptRoot
. "$p\CalendarEvents.ps1"
. "$p\LunarCalendar.ps1"
function Assert-That($ok,[string]$label) { if(-not $ok){throw $label} }
function Read-AppResource($file) { [IO.File]::ReadAllText((Join-Path $p $file)) }
function Get-Function([string]$source,[string]$name) {
    $tk=$null; $pe=$null
    $tree=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$tk,[ref]$pe)
    Assert-That ($pe.Count -eq 0) 'PowerShell parser failure'
    $node=$tree.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $name},$true)
    Assert-That ($null -ne $node) "Missing function: $name"
    $node.Extent.Text
}
$source=Read-AppResource Dayboard.ps1
. "$p\TaskBackup.ps1"
foreach($name in 'Read-TaskDueDate','Read-HolidayCalendar','New-Brush','Show-Calendar') {
    . ([scriptblock]::Create((Get-Function $source $name)))
}
$baseline=$null
if($CompareBaseline){
    $root=Split-Path $p -Parent
    $raw=git -C $root show fc9e39a:dayboard-windows/Dayboard.ps1 | Out-String
    if($LASTEXITCODE){throw 'Could not read baseline'}
    $baseline=[scriptblock]::Create((Get-Function $raw Show-Calendar).Replace('function Show-Calendar(','function Show-BaselineCalendar('))
    . $baseline
}
$script:calendarMonth=[datetime]'2027-02-01'
$script:calendarDate=[datetime]'2027-02-15'
$script:phoneCalendarEvents=@()
$script:tasks=@(1..500 | ForEach-Object {
    $date = if($_ -eq 500){[datetime]'2027-07-15'} else {([datetime]'2027-02-01').AddDays($_ % 28)}
    [pscustomobject]@{id="fixture-$_"; title="task-$_"; completedAt=$null; dueDate=$date.ToString('yyyy-MM-dd')}
})
$script:tasks=@(
    [pscustomobject]@{id='missing';title='missing';completedAt=$null;dueDate=$null},
    [pscustomobject]@{id='empty';title='empty';completedAt=$null;dueDate=''},
    [pscustomobject]@{id='invalid';title='invalid';completedAt=$null;dueDate='bad'}
) + $script:tasks
$originalDue=${function:Read-TaskDueDate}
$script:dateParseCalls=0
function Read-TaskDueDate($task) { $script:dateParseCalls++; & $originalDue $task }
$wnd=[Windows.Markup.XamlReader]::Parse((Read-AppResource Main.xaml))
$grid=$wnd.FindName('CalendarDays')
$watch=[Diagnostics.Stopwatch]::StartNew()
try {
    Show-Calendar $wnd $true
    $first=$watch.Elapsed.TotalMilliseconds
    Assert-That ($script:dateParseCalls -eq 31) 'Each distinct due date should be parsed once per render'
    Assert-That ($grid.Children.Count -eq 42) 'Expected 42 calendar cells'
    $oldCell=$grid.Children[0]
    $script:tasks[-1].title='outside-month edit'
    $watch.Restart()
    Show-Calendar $wnd $true
    $unchanged=$watch.Elapsed.TotalMilliseconds
    Assert-That ([object]::ReferenceEquals($oldCell,$grid.Children[0])) 'Outside-month edit rebuilt the grid'
    $affected = $grid.Children | Where-Object Tag -eq ([datetime]'2027-02-15') | Select-Object -First 1
    $script:tasks[-1].dueDate='2027-02-15'
    Show-Calendar $wnd $true
    $newAffected = $grid.Children | Where-Object Tag -eq ([datetime]'2027-02-15') | Select-Object -First 1
    Assert-That ([object]::ReferenceEquals($oldCell,$grid.Children[0]) -and -not [object]::ReferenceEquals($affected,$newAffected)) 'Only the changed date should repaint'
    $affected=$newAffected
    $script:phoneCalendarEvents=@([pscustomobject]@{title='fixture-event';start=[datetime]'2027-02-15T09:00';end=[datetime]'2027-02-15T10:00';allDay=$false})
    Show-Calendar $wnd $true
    $newAffected = $grid.Children | Where-Object Tag -eq ([datetime]'2027-02-15') | Select-Object -First 1
    Assert-That ([object]::ReferenceEquals($oldCell,$grid.Children[0]) -and -not [object]::ReferenceEquals($affected,$newAffected)) 'Only the date with a new phone event should repaint'
    $script:calendarDate=[datetime]'2027-02-16'
    Show-Calendar $wnd $true
    $selected = $grid.Children | Where-Object Tag -eq ([datetime]'2027-02-16') | Select-Object -First 1
    Assert-That ([object]::ReferenceEquals($oldCell,$grid.Children[0]) -and $selected.BorderThickness.Left -eq 2) 'Selected date must update without replacing unrelated cells'
    '503 tasks / WPF offscreen: new first draw {0:N1} ms, unchanged redraw {1:N1} ms.' -f $first,$unchanged
    if($baseline){
        $baselineSamples=@(1..5 | ForEach-Object { $watch.Restart(); Show-BaselineCalendar $wnd $true; $watch.Elapsed.TotalMilliseconds })
        $cachedSamples=@(1..5 | ForEach-Object { $watch.Restart(); Show-Calendar $wnd $true; $watch.Elapsed.TotalMilliseconds })
        $baseMedian=@($baselineSamples | Sort-Object)[2]
        $newMedian=@($cachedSamples | Sort-Object)[2]
        '503 tasks / WPF offscreen unchanged median: prior {0:N1} ms; current {1:N1} ms.' -f $baseMedian,$newMedian
    }
} finally { $wnd.Close() }
'PASS: unaffected calendar cells retained; count, selected day and phone events refresh.'

. ([scriptblock]::Create((Get-Function $source 'Get-TaskDisplayOrder')))
. ([scriptblock]::Create((Get-Function $source 'Refresh-Views')))
function Set-ListControls {}
function Add-TaskRows($panel,$items,[bool]$compact) {
    if ($compact) { $script:miniRenders++ }
    else { $script:mainRenders++; $script:searchMatches = @($items).Count }
}
function Show-Calendar($card,[bool]$mainView=$false) { if(-not $mainView) { $script:desktopCalendarRenders++ } }
$main=[Windows.Markup.XamlReader]::Parse((Read-AppResource Main.xaml))
$script:mini=[Windows.Markup.XamlReader]::Parse((Read-AppResource Mini.xaml))
$script:cards=@{calendar=$script:mini}
$searchBox=$main.FindName('TaskSearch')
$searchBox.Text='task-12'
$taskFilters=@('AllFilter','TodayFilter','OverdueFilter','OpenFilter','DoneFilter','CalendarFilter','BrowseFilter')
$script:filter='AllFilter'
$script:mainRenders=0; $script:miniRenders=0; $script:desktopCalendarRenders=0
try {
    Refresh-Views -MainOnly
    Assert-That ($script:mainRenders -eq 1 -and $script:searchMatches -eq 11 -and $script:miniRenders -eq 0 -and $script:desktopCalendarRenders -eq 0) 'Search repaint escaped its main-window scope'
    Refresh-Views
    Assert-That ($script:mainRenders -eq 2 -and $script:miniRenders -eq 1 -and $script:desktopCalendarRenders -eq 1) 'Data refresh must update desktop cards'
    $script:filter='TodayFilter'
    $main.FindName('SearchScope').SelectedIndex=0
    Refresh-Views -MainOnly
    Assert-That ($script:searchMatches -eq 0) 'Current-list search must respect today filter'
    $main.FindName('SearchScope').SelectedIndex=1
    Refresh-Views -MainOnly
    Assert-That ($script:searchMatches -eq 11) 'All-task search must include tasks outside current filter'
    $script:filter='CalendarFilter'
    Refresh-Views -MainOnly
    Assert-That ($main.FindName('MainCalendarPanel').Visibility -eq 'Collapsed' -and $main.FindName('PhoneCalendarPanel').Visibility -eq 'Collapsed') 'All-task search must not display unrelated selected-day panels'
    $searchBox.Clear()
    Refresh-Views -MainOnly
    Assert-That ($main.FindName('MainCalendarPanel').Visibility -eq 'Visible') 'Clearing global search must restore calendar'
} finally { $script:mini.Close(); $main.Close() }
'PASS: main-only search has no desktop redraws; data refresh still updates both cards.'
