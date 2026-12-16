function Get-BackupId([string]$kind, [string]$id) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $hash.ComputeHash([Text.Encoding]::UTF8.GetBytes("suishen-backup-v1:$kind`:$($id.ToLowerInvariant())"))
    } finally { $hash.Dispose() }
    $hex = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
    '{0}-{1}-4{2}-8{3}-{4}' -f $hex.Substring(0,8),$hex.Substring(8,4),$hex.Substring(13,3),$hex.Substring(17,3),$hex.Substring(20,12)
}

function Test-BackupId([string]$id) {
    $id -match '^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$'
}

function Test-BackupTimestamp($value) {
    $date = [DateTimeOffset]::MinValue
    $value -is [string] -and $value -cmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})$' -and
        [DateTimeOffset]::TryParse($value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date)
}

function Get-TaskBackup {
    $lists = @($script:lists | Where-Object { $_ } | ForEach-Object { @{ id=$_.id; name=$_.name } })
    $listIds = @($lists | ForEach-Object { $_.id })
    $tasks = @(
        foreach ($task in $script:tasks) {
            @{
                id=$task.id; title=$task.title; dueDate=$task.dueDate; completedAt=$task.completedAt
                createdAt=$task.createdAt; updatedAt=$task.updatedAt; notes=[string]$task.notes; priority=[int]$task.priority
                repeat=$(if ($task.repeat) { $task.repeat } else { 'none' })
                listId=$(if ($task.listId -in $listIds) { $task.listId } else { $null })
            }
        }
    )
    @{ format='suishendaiban-backup'; version=1; lists=$lists; tasks=$tasks }
}

function Get-TaskBackupPlan($backup) {
    if ($backup.format -cne 'suishendaiban-backup' -or $backup.version -ne 1 -or
        $backup.lists -isnot [array] -or $backup.tasks -isnot [array] -or $backup.lists.Count -gt 100 -or $backup.tasks.Count -gt 3000) {
        throw '备份格式或版本无效。'
    }
    $listMap = @{}
    $existingLists = @($script:lists | Where-Object { $_ })
    $newLists = @()
    foreach ($list in $backup.lists) {
        if (-not (Test-BackupId $list.id) -or $listMap.ContainsKey([string]$list.id) -or
            $list.name -isnot [string] -or -not $list.name.Trim() -or $list.name.Length -gt 40) { throw '备份中的清单无效。' }
        $name = $list.name.Trim()
        $mapped = ($existingLists + $newLists | Where-Object { $_.name -ceq $name } | Select-Object -First 1)
        if (-not $mapped) {
            $mapped = [pscustomobject]@{ id=(Get-BackupId 'list' $list.id); name=$name }
            if ($mapped.id -in @($existingLists | ForEach-Object { $_.id })) { throw '目标账号中的同一清单已改名，请先核对该清单。' }
            $newLists += $mapped
        }
        $listMap[[string]$list.id] = $mapped.id
    }
    $live = @{}
    foreach ($task in $script:tasks) { $live[[string]$task.id] = $task }
    $seen = @{}
    $newTasks = @()
    $duplicates = 0
    $conflicts = @()
    foreach ($task in $backup.tasks) {
        $date = [DateTime]::MinValue
        if (-not (Test-BackupId $task.id) -or $seen.ContainsKey([string]$task.id) -or
            $task.title -isnot [string] -or -not $task.title.Trim() -or $task.title.Length -gt 160 -or
            $task.notes -isnot [string] -or $task.notes.Length -gt 1000 -or
            $task.priority -isnot [ValueType] -or $task.priority -notin @(0,1,2) -or
            $task.repeat -cnotin @('none','daily','weekly','monthly') -or
            ($null -ne $task.dueDate -and ($task.dueDate -isnot [string] -or -not [DateTime]::TryParseExact(
                $task.dueDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date
            ))) -or ($task.repeat -ne 'none' -and -not $task.dueDate) -or
            ($null -ne $task.listId -and -not $listMap.ContainsKey([string]$task.listId)) -or
            -not (Test-BackupTimestamp $task.createdAt) -or -not (Test-BackupTimestamp $task.updatedAt) -or
            ($null -ne $task.completedAt -and -not (Test-BackupTimestamp $task.completedAt))) { throw '备份中的待办无效。' }
        $seen[[string]$task.id] = $true
        $restoredId = Get-BackupId 'task' $task.id
        $current = $live[[string]$task.id]
        if (-not $current) { $current = $live[$restoredId] }
        $listId = if ($task.listId) { $listMap[[string]$task.listId] }
        if ($current) {
            $currentList = ($existingLists | Where-Object id -eq $current.listId | Select-Object -First 1).name
            $backupList = ($backup.lists | Where-Object id -eq $task.listId | Select-Object -First 1).name
            if ($current.title -ceq $task.title -and [string]$current.notes -ceq $task.notes -and
                [string]$current.dueDate -eq [string]$task.dueDate -and [bool]$current.completedAt -eq [bool]$task.completedAt -and
                [int]$current.priority -eq $task.priority -and $(if ($current.repeat) { $current.repeat } else { 'none' }) -eq $task.repeat -and
                [string]$currentList -ceq [string]$backupList) { $duplicates++ } else { $conflicts += $task.title }
            continue
        }
        $newTasks += [pscustomobject]@{
            id=$restoredId; title=$task.title.Trim(); notes=$task.notes; dueDate=$task.dueDate; priority=[int]$task.priority
            completedAt=$task.completedAt; createdAt=$task.createdAt; updatedAt=$task.updatedAt; repeat=$task.repeat; listId=$listId
        }
    }
    if ($existingLists.Count + $newLists.Count -gt 100 -or $script:tasks.Count + $newTasks.Count -gt 3000) {
        throw '恢复后将超过 100 个清单或 3000 条待办。'
    }
    [pscustomobject]@{ lists=$newLists; tasks=$newTasks; duplicates=$duplicates; conflicts=$conflicts }
}

function Export-TaskBackup($owner) {
    $picker = [Microsoft.Win32.SaveFileDialog]::new()
    $picker.Filter = '随身待办备份 (*.json)|*.json'
    $picker.FileName = '随身待办备份-' + [DateTime]::Today.ToString('yyyy-MM-dd') + '.json'
    if (-not $picker.ShowDialog($owner)) { return }
    try {
        Write-Json $picker.FileName (Get-TaskBackup)
        [void][Windows.MessageBox]::Show($owner, '已导出当前清单与待办。备份包含待办标题和备注，请妥善保存。', '随身待办')
    } catch { [void][Windows.MessageBox]::Show($owner, '无法写入备份文件。', '随身待办') }
}

function Import-TaskBackup($owner) {
    $picker = [Microsoft.Win32.OpenFileDialog]::new()
    $picker.Filter = '随身待办备份 (*.json)|*.json'
    if (-not $picker.ShowDialog($owner)) { return }
    try {
        if ((Get-Item -LiteralPath $picker.FileName).Length -gt 12MB) { throw '备份文件过大。' }
        $backup = Get-Content -LiteralPath $picker.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
        $plan = Get-TaskBackupPlan $backup
        $details = "新增 $($plan.lists.Count) 个清单、$($plan.tasks.Count) 条待办。`n跳过重复 $($plan.duplicates) 条、保留当前冲突 $($plan.conflicts.Count) 条。"
        if ($plan.conflicts.Count) { $details += "`n冲突示例：" + (($plan.conflicts | Select-Object -First 5) -join '、') }
        if (-not $plan.lists.Count -and -not $plan.tasks.Count) {
            [void][Windows.MessageBox]::Show($owner,$details,'备份预览')
            return
        }
        if ([Windows.MessageBox]::Show($owner,$details,'确认恢复备份','YesNo','Question') -ne 'Yes') { return }
        $fresh = Get-TaskBackupPlan $backup
        if (($plan | ConvertTo-Json -Depth 6 -Compress) -cne ($fresh | ConvertTo-Json -Depth 6 -Compress)) { throw '待办已发生变化，请重新预览。' }
        $ops = @(
            foreach ($list in $plan.lists) { New-SyncOperation 'POST' '/v1/lists' @{ id=$list.id; name=$list.name } }
            for ($i=0; $i -lt $plan.tasks.Count; $i+=40) {
                $stop = [Math]::Min($i+39, $plan.tasks.Count-1)
                New-SyncOperation 'POST' '/v1/tasks/merge' @{ tasks=@($plan.tasks[$i..$stop]) }
            }
        )
        Save-Tasks (@($plan.tasks)+$script:tasks) $ops (@($script:lists | Where-Object { $_ })+@($plan.lists))
        Refresh-Views
        [void][Windows.MessageBox]::Show($owner,'恢复内容已保存到本机。','随身待办')
    } catch { [void][Windows.MessageBox]::Show($owner,('恢复未完成。' + $_.Exception.Message),'随身待办') }
}
