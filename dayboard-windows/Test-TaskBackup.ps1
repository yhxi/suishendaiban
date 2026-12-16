$ErrorActionPreference='Stop'
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'TaskBackup.ps1'))))
$taskId='11111111-1111-4111-8111-111111111111'
$listId='22222222-2222-4222-8222-222222222222'
$timestamp='2026-12-16T09:10:11.0000000+00:00'
$script:lists=@([pscustomobject]@{id=$listId;name='Work'})
$script:tasks=@([pscustomobject]@{id=$taskId;title='Finish';notes='Details';dueDate='2026-12-30';priority=1;
    completedAt=$timestamp;createdAt=$timestamp;updatedAt=$timestamp;listId=$listId;repeat='weekly'})
$backup=(Get-TaskBackup | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
$own=Get-TaskBackupPlan $backup
if ($own.duplicates -ne 1 -or $own.tasks.Count) { throw 'Same task was not identified as duplicate' }
$script:tasks[0].title='Changed'
$conflict=Get-TaskBackupPlan $backup
if ($conflict.conflicts[0] -ne 'Finish' -or $conflict.tasks.Count) { throw 'Conflict would be overwritten' }
$script:tasks=@();$script:lists=@()
$plan=Get-TaskBackupPlan $backup
if ($plan.tasks.Count -ne 1 -or $plan.lists.Count -ne 1 -or $plan.tasks[0].listId -ne $plan.lists[0].id -or
    $plan.tasks[0].completedAt -ne $timestamp -or $plan.tasks[0].repeat -ne 'weekly') { throw 'Restore lost metadata' }
if ($plan.tasks[0].id -ne 'e6af5ebf-314e-429f-86a6-fc267207d23f') { throw 'Windows restore IDs must match HarmonyOS' }
$script:tasks=$plan.tasks;$script:lists=$plan.lists
if ((Get-TaskBackupPlan $backup).duplicates -ne 1) { throw 'Repeated import created a second task' }
$backup.tasks[0].dueDate='2026-02-30'
try { $null=Get-TaskBackupPlan $backup; throw 'Accepted invalid date' } catch { if ($_.Exception.Message -eq 'Accepted invalid date') { throw } }
'PASS: backup format, stable cross-platform IDs, list mapping, idempotence, conflict preservation and validation.'
