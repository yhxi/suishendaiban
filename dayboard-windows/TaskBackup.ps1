# Labels are ordered; one task retains its single main list.
function Get-TaskTags($values) {
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($value in @($values | Where-Object { $null -ne $_ })) {
        if ($value -isnot [string]) { throw '标签必须为文字。' }
        $tag=$value.Trim()
        if (-not $tag -or $tag.Length -gt 20) { throw '每个标签须为 1–20 个字符。' }
        if ($seen.Add($tag)) { if($seen.Count -gt 8){throw '每条待办最多 8 个标签。'}; $tag }
    }
}
function Get-TaskTagKey($tags) { ConvertTo-Json -InputObject @(Get-TaskTags $tags) -Compress }
function Test-TaskTagMatch($task,[string]$query) {
    $q=$query.Trim()
    if ($q.StartsWith('#')) {
        $name=$q.Substring(1).Trim()
        return [bool]$name -and [bool](@($task.tags | Where-Object { [string]::Equals([string]$_,$name,[StringComparison]::OrdinalIgnoreCase) }).Count)
    }
    return ([string]$task.title).IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        ([string]$task.notes).IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        [bool](@($task.tags | Where-Object { ([string]$_).IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count)
}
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
                tags=@(Get-TaskTags $task.tags)
                repeat=$(if ($task.repeat) { $task.repeat } else { 'none' })
                repeatWorkdays=[bool]$task.repeatWorkdays; repeatAnchor=$task.repeatAnchor; archivedAt=$task.archivedAt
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
        $mapped = ($existingLists + $newLists | Where-Object { [string]::Equals(([string]$_.name).Trim(),$name,[StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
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
    $skipped = [Collections.Generic.List[object]]::new()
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
        if ($null -ne $task.tags -and $task.tags -isnot [array]) { throw '备份中的标签无效。' }
        if ($null -ne $task.repeatWorkdays -and ($task.repeatWorkdays -isnot [bool] -or ($task.repeatWorkdays -and $task.repeat -ne 'daily'))) { throw '备份中的工作日重复无效。' }
        if ($null -ne $task.repeatAnchor -and ($task.repeat -ne 'monthly' -or $task.repeatAnchor -isnot [ValueType] -or [int]$task.repeatAnchor -ne $task.repeatAnchor -or $task.repeatAnchor -lt 1 -or $task.repeatAnchor -gt 31)) { throw '备份中的月重复日期无效。' }
        if ($null -ne $task.archivedAt -and (-not $task.completedAt -or -not (Test-BackupTimestamp $task.archivedAt))) { throw '备份中的归档日期无效。' }
        $tags = @(Get-TaskTags $task.tags)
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
                [bool]$current.repeatWorkdays -eq [bool]$task.repeatWorkdays -and
                [int]$current.repeatAnchor -eq [int]$task.repeatAnchor -and [bool]$current.archivedAt -eq [bool]$task.archivedAt -and
                [string]::Equals([string]$currentList,[string]$backupList,[StringComparison]::OrdinalIgnoreCase) -and
                (Get-TaskTagKey $current.tags) -ceq (Get-TaskTagKey $tags)) {
                $duplicates++
                $skipped.Add([pscustomobject]@{ id=$current.id; kind='task'; title=$task.title; outcome='duplicate' })
            } else {
                $conflicts += $task.title
                $skipped.Add([pscustomobject]@{ id=$current.id; kind='task'; title=$task.title; outcome='conflict' })
            }
            continue
        }
        $newTasks += [pscustomobject]@{
            id=$restoredId; title=$task.title.Trim(); notes=$task.notes; dueDate=$task.dueDate; priority=[int]$task.priority
            completedAt=$task.completedAt; createdAt=$task.createdAt; updatedAt=$task.updatedAt; repeat=$task.repeat; listId=$listId; tags=$tags
            repeatWorkdays=[bool]$task.repeatWorkdays; repeatAnchor=$task.repeatAnchor; archivedAt=$task.archivedAt
        }
    }
    if ($existingLists.Count + $newLists.Count -gt 100 -or $script:tasks.Count + $newTasks.Count -gt 3000) {
        throw '恢复后将超过 100 个清单或 3000 条待办。'
    }
    [pscustomobject]@{ lists=$newLists; tasks=$newTasks; duplicates=$duplicates; conflicts=$conflicts; skipped=$skipped.ToArray() }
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
        if ([Windows.MessageBox]::Show($owner,$details,'确认恢复并记录结果','YesNo','Question') -ne 'Yes') { return }
        $fresh = Get-TaskBackupPlan $backup
        if (($plan | ConvertTo-Json -Depth 6 -Compress) -cne ($fresh | ConvertTo-Json -Depth 6 -Compress)) { throw '待办已发生变化，请重新预览。' }
        $ops = @(
            foreach ($list in $plan.lists) { New-SyncOperation 'POST' '/v1/lists' @{ id=$list.id; name=$list.name } }
            for ($i=0; $i -lt $plan.tasks.Count; $i+=40) {
                $stop = [Math]::Min($i+39, $plan.tasks.Count-1)
                New-SyncOperation 'POST' '/v1/tasks/merge' @{ tasks=@($plan.tasks[$i..$stop]) }
            }
        )
        $rows = @(
            foreach ($list in $plan.lists) { [pscustomobject]@{ id=$list.id; kind='list'; title=$list.name; outcome='added' } }
            foreach ($task in $plan.tasks) { [pscustomobject]@{ id=$task.id; kind='task'; title=$task.title; listId=$task.listId; outcome='added' } }
            $plan.skipped
        )
        $receipt = [pscustomobject]@{ createdAt=[DateTimeOffset]::UtcNow.ToString('o'); rows=$rows }
        Save-Tasks (@($plan.tasks)+$script:tasks) $ops (@($script:lists | Where-Object { $_ })+@($plan.lists)) -backupReceipt $receipt
        Refresh-Views
        Show-TaskBackupReceipt $owner
    } catch { [void][Windows.MessageBox]::Show($owner,('恢复未完成。' + $_.Exception.Message),'随身待办') }
}

function Get-TaskBackupReceiptRows($receipt = $script:backupReceipt) {
    if (-not $receipt) { return }
    $queued = @{}
    $rejected = @{}
    foreach ($operation in @($script:syncState.pending | Where-Object { $_ })) {
        if ($operation.path -notin @('/v1/tasks/merge','/v1/lists')) { continue }
        foreach ($key in (Get-SyncOperationKeys $operation).targets) {
            $queued[$key] = $true
            if ($operation.failedStatus) { $rejected[$key] = [int]$operation.failedStatus }
        }
    }
    $cloudTasks = @{}
    $cloudLists = @{}
    $snapshot = $script:backupCloudSnapshot
    $hasSnapshot = $null -ne $snapshot -or $null -ne $script:syncState.revision
    $knownTasks = if ($snapshot) { $snapshot.tasks } elseif ($hasSnapshot) { $script:syncState.tasks }
    $knownLists = if ($snapshot) { $snapshot.lists } elseif ($hasSnapshot) { $script:syncState.lists }
    foreach ($task in $knownTasks) { if ($task) { $cloudTasks[[string]$task.id] = $true } }
    foreach ($list in $knownLists) { if ($list) { $cloudLists[[string]$list.id] = $true } }
    $seen = $script:backupCloudSeen
    $peer = $snapshot -and $seen -and $seen.revision -eq $snapshot.revision -and
        $null -ne $seen.harmony -and $seen.harmony.revision -eq $snapshot.revision
    foreach ($row in $receipt.rows) {
        $key = $row.kind + ':' + $row.id
        $dependency = 'list:' + $row.listId
        $note = ''
        $status = switch ($row.outcome) {
            'duplicate' { '跳过重复' }
            'conflict' { '保留冲突' }
            default {
                if (-not $script:syncState) { '仅存本机' }
                elseif ($rejected.ContainsKey($key)) { $note = "云端拒绝此项（$($rejected[$key])）"; '同步失败' }
                elseif ($row.listId -and $rejected.ContainsKey($dependency)) {
                    $note = '所属清单恢复失败，请在处理同步失败中核对清单。'; '同步失败'
                } elseif ($queued.ContainsKey($key)) { '待上传' }
                elseif (($row.kind -eq 'task' -and $cloudTasks.ContainsKey([string]$row.id)) -or
                    ($row.kind -eq 'list' -and $cloudLists.ContainsKey([string]$row.id))) {
                    if ($peer) { '鸿蒙已确认' } else { '云端已接收' }
                } elseif ($hasSnapshot) { $note = '最近一次云端清单中未找到此项。'; '待核对' }
                else { '待云端核对' }
            }
        }
        [pscustomobject]@{ source=$row; status=$status; note=$note }
    }
}

function Update-TaskBackupReceiptView($window) {
    $view = $window.Tag
    if ($view.profile -ne $script:dataFile) { $window.Close(); return }
    $receipt = $view.history.SelectedItem.receipt
    $rows = @(Get-TaskBackupReceiptRows $receipt)
    $added = @($rows | Where-Object { $_.source.outcome -eq 'added' }).Count
    $duplicate = @($rows | Where-Object status -eq '跳过重复').Count
    $conflict = @($rows | Where-Object status -eq '保留冲突').Count
    $pending = @($rows | Where-Object status -eq '待上传').Count
    $failed = @($rows | Where-Object status -eq '同步失败').Count
    $window.FindName('Description').Text = "新增 $added 项 · 重复 $duplicate 项 · 冲突 $conflict 项 · 待上传 $pending 项 · 失败 $failed 项"
    $filter = [string]$view.filter.SelectedItem
    $items = if ($filter -eq '全部') { @($rows) } elseif ($filter -eq '新增') {
        @($rows | Where-Object { $_.source.outcome -eq 'added' })
    } else { @($rows | Where-Object status -eq $filter) }
    $signature = [string]$receipt.createdAt + ':' + (($items | ForEach-Object { $_.source.id + ':' + $_.source.outcome + ':' + $_.status + ':' + $_.note }) -join '|')
    if ($view.filterKey -eq $filter -and $view.signature -eq $signature) { return }
    $view.signature = $signature
    $view.filterKey = $filter
    $choices = $window.FindName('Choices')
    $choices.Items.Clear()
    foreach ($item in $items) {
        $entry = [Windows.Controls.ListBoxItem]::new()
        $entry.Tag = $item
        $kind = if ($item.source.kind -eq 'list') { '清单' } else { '待办' }
        $entry.Content = "$($item.status) · $kind · $($item.source.title)"
        [void]$choices.Items.Add($entry)
    }
    $view.detail.Text = if ($items.Count) { '选择一项查看明细。' } else { '此分类没有记录。' }
}

function Show-TaskBackupReceipt($owner) {
    if (-not $script:backupReceipt) {
        [void][Windows.MessageBox]::Show($owner,'当前清单还没有恢复记录。','恢复明细')
        return
    }
    $window = New-TaskBatchDialog '恢复明细' '' @() $false $owner
    $panel = $window.Content
    $history = [Windows.Controls.ComboBox]::new()
    $history.DisplayMemberPath = 'label'
    $history.Margin = [Windows.Thickness]::new(0,0,0,5)
    $history.ItemsSource = @(foreach ($receipt in $script:backupHistory) {
        $stamp = [DateTimeOffset]::Parse($receipt.createdAt).ToLocalTime().ToString('MM-dd HH:mm:ss')
        [pscustomobject]@{ label="$stamp · $(@($receipt.rows).Count) 项"; receipt=$receipt }
    })
    $history.SelectedIndex = 0
    [Windows.Automation.AutomationProperties]::SetName($history,'选择恢复批次')
    [Windows.Controls.DockPanel]::SetDock($history,'Top')
    $panel.Children.Insert(1,$history)
    $filter = [Windows.Controls.ComboBox]::new()
    $filter.ItemsSource = @('全部','新增','跳过重复','保留冲突','待上传','同步失败','云端已接收','鸿蒙已确认','待核对','待云端核对','仅存本机')
    $filter.SelectedIndex = 0
    [Windows.Automation.AutomationProperties]::SetName($filter,'筛选恢复明细')
    [Windows.Controls.DockPanel]::SetDock($filter,'Top')
    $panel.Children.Insert(2,$filter)
    $detail = [Windows.Controls.TextBlock]::new()
    $detail.TextWrapping = 'Wrap'
    $detail.Margin = [Windows.Thickness]::new(0,8,0,0)
    [Windows.Controls.DockPanel]::SetDock($detail,'Bottom')
    $panel.Children.Insert(4,$detail)
    $window.Tag = @{ profile=$script:dataFile; history=$history; filter=$filter; detail=$detail; filterKey=''; signature='' }
    $history.Add_SelectionChanged({ param($sender,$e) Update-TaskBackupReceiptView ([Windows.Window]::GetWindow($sender)) })
    $filter.Add_SelectionChanged({ param($sender,$e) Update-TaskBackupReceiptView ([Windows.Window]::GetWindow($sender)) })
    $window.FindName('Choices').Add_SelectionChanged({
        param($sender,$e)
        $current = $sender.SelectedItem.Tag
        if (-not $current) { return }
        $view = [Windows.Window]::GetWindow($sender).Tag
        $task = if ($current.source.kind -eq 'task') { Find-Task $current.source.id }
        $due = if ($task.dueDate) { " · 到期 $($task.dueDate)" } else { '' }
        $title = if ($task) { $task.title } else { $current.source.title }
        $view.detail.Text = "$title$due · $($current.status)" + $(if ($current.note) { "`n" + $current.note })
    })
    $close = Add-TaskBatchButton $window '关闭' 'close'
    $close.IsCancel = $true
    $close.Add_Click({ param($sender,$e) [Windows.Window]::GetWindow($sender).Close() })
    Update-TaskBackupReceiptView $window
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromSeconds(1)
    $timer.Tag = $window
    $timer.Add_Tick({ param($sender,$e) Update-TaskBackupReceiptView $sender.Tag })
    $timer.Start()
    try { [void]$window.ShowDialog() } finally { $timer.Stop() }
}
