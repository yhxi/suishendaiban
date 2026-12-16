
$ErrorActionPreference='Stop'
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'CloudTasks.ps1'))))
function Assert([bool]$condition,[string]$message){if(-not $condition){throw $message}}
$script:calls=[Collections.Generic.List[string]]::new()
$script:reject=@{}
function Invoke-CloudTasks($token,$method,$path,$body){
 $id=if($body.id){[string]$body.id}else{$path.Split('/')[-1]}
 $script:calls.Add($id)
 if($script:reject.ContainsKey($id)){
    $e=[InvalidOperationException]::new('synthetic HTTP rejection')
    $e.Data['httpStatus']=$script:reject[$id]
    if($id -eq 'a'){$e.Data['field']=Get-SyncRejectionField '待办标题须为 1–160 个字符。'}
    throw $e
 }
 if($method -eq 'GET'){return [pscustomobject]@{tasks=@();lists=@();revision=1}}
}
function New-TestOp($method,$path,$body){New-SyncOperation $method $path $body}
$a=New-TestOp POST /v1/tasks @{id='a'}
$ae=New-TestOp PATCH /v1/tasks/a @{title='edited'}
$b=New-TestOp POST /v1/tasks @{id='b'}
$c=New-TestOp POST /v1/lists @{id='list-a'}
$d=New-TestOp POST /v1/tasks @{id='d';listId='list-a'}
$de=New-TestOp PATCH /v1/tasks/d @{title='later change'}
$f=New-TestOp POST /v1/tasks @{id='f'}
$session=@{token='synthetic-only'}
$script:reject=@{a=422; 'list-a'=409}
$batch=@($a,$ae,$b,$c,$d,$de,$f)
$r=Invoke-SyncBatch $session $batch Auto '' $null
Assert (($r.outcomes | Where-Object status -eq 422).field -eq 'title') 'Validation field was lost'
Assert (($script:calls -join ',') -eq 'a,b,list-a,f,tasks') 'Rejection must not run dependent operations or block unrelated ops'
Assert ($r.sent -eq 2 -and $null -eq $r.errorStatus) 'Expected permanent errors isolated'
$pending=@(Merge-SyncQueueResult $batch $batch $r)
Assert ($pending.Count -eq 5 -and $pending[0].failedField -eq 'title' -and $pending[0].failedStatus -eq 422 -and $pending[2].failedStatus -eq 409) 'Durable failures and ordering missing'
Assert (@(Get-RunnableSyncOperations $pending).Count -eq 0) 'Blocked queue was automatically retried'
$local=@([pscustomobject]@{id='a';title='local a'},[pscustomobject]@{id='d';title='local d';listId='list-a'})
$cloud=[pscustomobject]@{tasks=@([pscustomobject]@{id='a';title='cloud a'},[pscustomobject]@{id='x';title='cloud x'});lists=@([pscustomobject]@{id='list-a';name='cloud'},[pscustomobject]@{id='list-b';name='other'})}
$merged=Merge-PendingSyncSnapshot $cloud $pending $local @([pscustomobject]@{id='list-a';name='local'})
Assert (($merged.tasks.id -join ',') -eq 'x,a,d' -and ($merged.tasks | Where-Object id -eq 'a').title -eq 'local a') 'Unrelated cloud updates or protected rows missing'
Assert (($merged.lists | Where-Object id -eq 'list-a').name -eq 'local') 'Local list dependency was overwritten'
$delete=New-TestOp DELETE /v1/tasks/a @{}
$deleted=Merge-PendingSyncSnapshot $cloud @($delete) @() @()
Assert (($deleted.tasks.id -join ',') -eq 'x') 'Local delete must not resurrect from snapshot'
$script:syncState=@{pending=$pending;owner='fixture'}
function Write-MainSyncState($state){$script:syncState=$state}
Reset-SyncOperationFailures
Assert (@(Get-RunnableSyncOperations $script:syncState.pending 10).Count -eq 5) 'Explicit retry failed to reopen queue'
foreach($code in @(401,403,429,500,0)){
 $script:reject=@{a=$code};$script:calls.Clear()
 $r=Invoke-SyncBatch $session @($a,$b) Auto '' $null
 Assert (($script:calls -join ',') -eq 'a' -and $r.errorStatus -eq $code -and @($r.outcomes).Count -eq 0) 'Transient/auth error must stop safely without marking permanent'
}
Add-Type -AssemblyName PresentationFramework
[xml]$xaml=Get-Content (Join-Path $PSScriptRoot 'Main.xaml') -Raw -Encoding UTF8
$main=[Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($xaml))
$retry=$main.FindName('RetryFailedTasks')
Assert ($null -ne $retry -and $retry.Visibility -eq 'Collapsed' -and -not $main.IsVisible) 'Retry entry not loaded or visible prematurely'
$script:syncState=@{pending=$pending}
Set-MainSyncStatus 'fixture'
Assert ($retry.Visibility -eq 'Visible' -and $main.FindName('MainSyncStatus').Text -match '2 项') 'Failed count/retry button not shown'
$script:tasks=$local
$replacement=[pscustomobject]@{id='a';title='repaired'}
Repair-SyncOperation $pending[0] @{title='repaired';listId=$null} $replacement
Assert ($script:syncState.pending.Count -eq 4) 'Later redundant edit was not folded'
Assert ($script:syncState.pending[0].body.title -eq 'repaired' -and -not $script:syncState.pending[0].failedStatus) 'Repair did not amend selected row'
Assert ($script:syncState.pending[1].failedStatus -eq 409) 'Repair changed another failure'
Assert ($script:tasks[0].title -eq 'repaired') 'Repair did not update the local task'
'PASS: FIFO isolation, dependency barriers, durable outcomes, overlay/deletes, explicit retry, auth/transient preservation, offscreen retry entry.'
