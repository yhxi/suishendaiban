
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'CloudTasks.ps1'))))
$parse=$null;$tokens=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Dayboard.ps1'),[ref]$tokens,[ref]$parse)
if($parse){throw ($parse|Out-String)}
$needed=@('Read-Tasks','Find-Task','Write-Json','Save-Tasks','Get-RecentDeleted','Get-BulkRescheduleTasks','Set-BulkReschedule','Move-TaskToRecentlyDeleted','Restore-RecentlyDeletedTask','New-TaskBatchDialog','Get-NextMonday')
foreach($item in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $needed},$false)){. ([scriptblock]::Create($item.Extent.Text))}
function Assert([bool]$condition,[string]$message){if(-not $condition){throw $message}}
function New-Fixture($title,$complete=$null) {
    [pscustomobject]@{id=[guid]::NewGuid().ToString();title=$title;dueDate='2031-01-02';updatedAt='2031-01-01';completedAt=$complete}
}
$root=Join-Path ([IO.Path]::GetTempPath()) ('suishen-bulk-'+[guid]::NewGuid().ToString('N'))
$accountA=Join-Path $root 'account-a\tasks.json'
$accountB=Join-Path $root 'account-b\tasks.json'
$main=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Main.xaml')))
$settings=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Settings.xaml')))
Assert ($main.FindName('BulkRescheduleTasks') -and $main.FindName('DeleteEditingTask') -and $settings.FindName('SettingsRecentlyDeleted')) 'Actual entry controls missing'
[void]([Windows.Interop.WindowInteropHelper]::new($main).EnsureHandle())
$dialog=New-TaskBatchDialog '测试' '测试' @(@{id='1';label='sample'}) $true $main
Assert ($dialog.FindName('Choices').SelectionMode -eq 'Multiple' -and -not $dialog.IsVisible) 'Multiselect dialog unavailable'
$dialog.Close()
Open-TaskProfile $accountA
$taskA=New-Fixture 'A'
$taskB=New-Fixture 'B'
$done=New-Fixture 'done' '2031-01-01T00:00:00Z'
$script:tasks=@($taskA,$taskB,$done)
$target=[datetime]'2031-01-08'
Assert ((Set-BulkReschedule @($taskA.id,$taskA.id,$taskB.id,$done.id,'phone-readonly') $target) -eq 2) 'Selected task boundaries failed'
Assert ((Find-Task $done.id).dueDate -eq '2031-01-02') 'Completed task was modified'
Assert ((Set-BulkReschedule @($taskA.id) $target) -eq 0) 'Already matching task falsely edited'
Assert (Move-TaskToRecentlyDeleted $taskA.id) 'Local deletion did not succeed'
Open-TaskProfile $accountB
Assert (@(Get-RecentDeleted $script:recentlyDeleted).Count -eq 0) 'Other profile history leaked'
Open-TaskProfile $accountA
Assert (@(Get-RecentDeleted $script:recentlyDeleted).Count -eq 1 -and -not (Find-Task $taskA.id)) 'History/deletion did not survive opening profile'
Assert (Restore-RecentlyDeletedTask $taskA.id) 'Restore did not return original id'
Assert ((Find-Task $taskA.id).title -eq 'A' -and -not (Restore-RecentlyDeletedTask $taskA.id)) 'Restore changed identity or duplicated record'
$expired=@{task=$taskB;deletedAt=[DateTimeOffset]::UtcNow.AddDays(-8).ToString('o')}
Assert (@(Get-RecentDeleted @($expired)).Count -eq 0) 'Expired deletion could be restored'
Write-MainSyncState @{schemaVersion=1;owner='test-owner';tasks=$script:tasks;lists=@();pending=@();supportsLists=$true;revision=$null}
Assert (Move-TaskToRecentlyDeleted $taskA.id) 'Synced local delete failed'
Assert (Restore-RecentlyDeletedTask $taskA.id) 'Pending synced restore failed'
Assert (($script:syncState.pending.method -join ',') -eq 'DELETE,POST') 'Queue order broken'
Assert ($script:syncState.pending[1].path -eq ('/v1/tasks/'+$taskA.id+'/restore')) 'Original cloud restore route not used'
Assert ((Get-SyncOperationKeys $script:syncState.pending[1]).targets[0] -eq ('task:'+$taskA.id)) 'Restore may overtake a failed deletion'
'PASS: actual offscreen menu/dialog; private profile boundaries; stable IDs; expiration; local/cloud queue sequence; completed and unknown records excluded.'
