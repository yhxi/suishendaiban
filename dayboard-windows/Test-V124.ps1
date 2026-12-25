$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'CloudTasks.ps1'))))
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'TaskBackup.ps1'))))
function Assert-True($value,[string]$message){if(-not $value){throw $message}}
$base=[pscustomobject]@{revision=3;tasks=@([pscustomobject]@{id='a';title='A'},[pscustomobject]@{id='b';title='B'});lists=@();incrementalSupported=$true}
$delta=[pscustomobject]@{revision=5;delta=$true;baseRevision=3;tasks=@([pscustomobject]@{id='c';title='C'});removedTaskIds=@('a');lists=@();incrementalSupported=$true;archiveSupported=$true}
$full=Convert-TaskSnapshot $delta $base
Assert-True ($full.revision -eq 5 -and $full.tasks.Count -eq 2 -and $full.tasks.id -contains 'b' -and $full.tasks.id -contains 'c' -and -not $full.delta) 'Delta materialization lost unchanged/upsert records'
Assert-True ($null -eq (Convert-TaskSnapshot $delta ([pscustomobject]@{revision=4}))) 'Wrong revision accepted'
Assert-True ($base.tasks.Count -eq 2 -and $base.tasks.id -contains 'a') 'Delta mutated authoritative base'
$script:requested=@()
function Invoke-CloudTasks($token,$method,$path,$body){
    $script:requested+=@($path)
    if($path -eq '/v1/tasks?since=3'){return $delta}
    if($path -eq '/v1/tasks?since=5'){return [pscustomobject]@{revision=5;delta=$true;baseRevision=5;tasks=@();removedTaskIds=@();lists=@();incrementalSupported=$true}}
}
$r=Invoke-SyncBatch @{token='synthetic'} @() Auto '' $null $base
Assert-True ($r.snapshot.tasks.Count -eq 2 -and $script:requested[0] -eq '/v1/tasks?since=3') 'Worker failed incremental polling'
$script:requested=@()
function Invoke-CloudTasks($token,$method,$path,$body){
    $script:requested+=@($path)
    if($path -eq '/v1/tasks/a?since=3'){return $delta}
    if($path -eq '/v1/tasks?since=5'){ return [pscustomobject]@{revision=5;delta=$true;baseRevision=4;tasks=@();removedTaskIds=@();lists=@();incrementalSupported=$true} }
    if($path -eq '/v1/tasks'){return [pscustomobject]@{revision=5;tasks=$full.tasks;lists=@();incrementalSupported=$true}}
}
$r=Invoke-SyncBatch @{token='synthetic'} @((New-SyncOperation PATCH /v1/tasks/a @{title='updated'})) Auto '' $null $base
Assert-True ($r.sent -eq 1 -and $r.snapshot.tasks.Count -eq 2 -and ($script:requested -join ',') -eq '/v1/tasks/a?since=3,/v1/tasks?since=5,/v1/tasks') 'Mutation did not compact or recover from invalid delta'
$source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Dayboard.ps1'))
$tokens=$null;$errors=$null
$tree=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$tokens,[ref]$errors)
Assert-True ($errors.Count -eq 0) 'App parser errors'
foreach($name in @('New-Task','Add-Task','Update-Task','Find-Task','Read-TaskDueDate','Set-TaskArchive','Get-ArchiveMonth','Refresh-ArchiveDialog','Open-TaskArchive','Get-TaskDisplayOrder','Get-TaskRowPage','New-RowPager','Add-TaskRows','New-Brush','Can-UseLists')){
    $fn=$tree.Find({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
    $definition=$fn.Extent.Text
    if ($name -eq 'Open-TaskArchive') {$definition=$definition.Replace('[void]$window.ShowDialog()','$window')}
    . ([scriptblock]::Create($definition))
}
function Save-Tasks($items,$ops){$script:tasks=@($items);$script:lastOps=@($ops)}
$script:tasks=@();$script:lists=@();$script:supportsRepeatWorkdays=$true;$script:syncState=$null
function Refresh-Views {}
function Set-Status($message){}
$order=@(Get-TaskDisplayOrder @(
    [pscustomobject]@{id='done';priority=2;completedAt='2027-01-01T01:00:00Z'},
    [pscustomobject]@{id='late';priority=0;dueDate='2027-02-01'},
    [pscustomobject]@{id='soon';priority=0;dueDate='2027-01-04'},
    [pscustomobject]@{id='important';priority=1;dueDate=$null},
    [pscustomobject]@{id='urgent';priority=2;dueDate='2027-02-01'},
    [pscustomobject]@{id='archived';priority=0;completedAt='2027-01-01T01:00:00Z';archivedAt='2027-02-01T01:00:00Z'}
) ([datetime]'2027-01-01'))
Assert-True (($order.id -join ',') -eq 'urgent,important,soon,late,done') 'Task ordering or archive exclusion failed'
Add-Task 'monthly' '2027-01-31' -repeat monthly
$task=$script:tasks[0]
Update-Task $task $task.title '2027-01-31T08:00:00Z'
Assert-True ($script:tasks[0].dueDate -eq '2027-02-28' -and $script:tasks[0].repeatAnchor -eq 31) 'January month clamp lost anchor'
$next=$script:tasks[0]
Update-Task $next $next.title '2027-02-28T08:00:00Z'
Assert-True ($script:tasks[0].dueDate -eq '2027-03-31') 'Monthly recurrence failed to regain day 31'
Add-Task 'work' '2027-01-08' -repeat daily -repeatWorkdays $true
$task=$script:tasks[0]
Update-Task $task $task.title '2027-01-08T08:00:00Z'
Assert-True ($script:tasks[0].dueDate -eq '2027-01-11' -and $script:tasks[0].repeatWorkdays) 'Friday workday recurrence failed'
$archiveId=$task.id
Assert-True ((Set-TaskArchive @($archiveId,$script:tasks[0].id) $true) -eq 1) 'Archive must target only completed'
Assert-True ((Find-Task $archiveId).archivedAt -and $script:tasks.Count -eq 5) 'Archive lost history'
$backup=Get-TaskBackup | ConvertTo-Json -Depth 6 | ConvertFrom-Json
$plan=Get-TaskBackupPlan $backup
Assert-True ($plan.duplicates -eq 5) 'Backup failed to recognize recurring/archive records'
$script:tasks=@()
$plan=Get-TaskBackupPlan $backup
Assert-True (@($plan.tasks|Where-Object archivedAt).Count -eq 1 -and @($plan.tasks|Where-Object repeatWorkdays).Count -eq 2 -and @($plan.tasks|Where-Object repeatAnchor -eq 31).Count -eq 3) 'Backup lost new recurrence/archive fields'
$script:tasks=@($backup.tasks)
Assert-True ((Set-TaskArchive @($archiveId) $false) -eq 1 -and -not (Find-Task $archiveId).archivedAt) 'Restore failed'

# Exercise the actual archive dialog controls without showing or activating a native window.
$archiveDialog=Open-TaskArchive $null
Assert-True ($archiveDialog.FindName('ArchiveMonth').Items.Count -eq 2 -and -not $archiveDialog.IsVisible) 'Archive month grouping not rendered'
$archiveDialog.FindName('ArchiveMonth').SelectedItem='2027-02'
Assert-True ($archiveDialog.FindName('ArchiveRows').Items.Count -eq 1) 'February history selection'
$archiveDialog.FindName('ArchiveAll').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
$archiveDialog.FindName('ArchiveMode').SelectedIndex=1
Assert-True ($archiveDialog.FindName('ArchiveRows').Items.Count -eq 1) 'Archive dialog month action failed'
$archiveDialog.FindName('ArchiveRows').SelectedIndex=0
$archiveDialog.FindName('ArchiveSelected').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert-True (-not @($script:tasks | Where-Object archivedAt).Count) 'Archive dialog restore action failed'
$archiveDialog.Close()
function Set-Editor($task){}
function Test-UI{}
$main=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Main.xaml')))
$theme=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Theme.xaml')))
[void]$main.Resources.MergedDictionaries.Add($theme)
$script:calendarDate=[datetime]::Today
$script:filter='AllFilter'
$searchBox=$main.FindName('TaskSearch')
$rows=$main.FindName('TaskRows')
$script:tasks=@(1..1200|ForEach-Object{[pscustomobject]@{id="row-$_";title="Task $_";priority=0;dueDate=$null;completedAt=$null;tags=@()}})
$watch=[Diagnostics.Stopwatch]::StartNew()
Add-TaskRows $rows $script:tasks $false
$first=$watch.ElapsedMilliseconds
Assert-True ($rows.Children.Count -eq 25 -and $rows.Children[0].Tag.id -eq 'row-1') '1200-task list did not bound controls'
$old=$rows.Children[0];$oldPager=$rows.Children[24]
Add-TaskRows $rows $script:tasks $false
Assert-True ([object]::ReferenceEquals($old,$rows.Children[0]) -and [object]::ReferenceEquals($oldPager,$rows.Children[24])) 'Unchanged rows/pager did not retain focus/control identity'
$script:rowPages[$rows.Tag.key]=49
Add-TaskRows $rows $script:tasks $false
Assert-True ($rows.Children.Count -eq 25 -and $rows.Children[0].Tag.id -eq 'row-1177' -and $rows.Children[23].Tag.id -eq 'row-1200') 'Last page not fully reachable'
$mini=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Mini.xaml')))
$miniRows=$mini.FindName('MiniRows')
Add-TaskRows $miniRows $script:tasks $true
Assert-True ($miniRows.Children.Count -eq 19 -and $miniRows.Children[0].Tag.id -eq 'row-1') 'Desktop card window not bounded'
$mini.Close();$main.Close()
"PASS: delta worker, legacy/full fallback, recurrence, archive, backup and 1200-row bounded UI; first render ${first}ms."
