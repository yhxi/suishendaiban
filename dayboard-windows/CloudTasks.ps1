function Read-ProtectedCloudValue([string]$path) {
    if (-not [IO.File]::Exists($path)) { return '' }
    $protected = ConvertTo-SecureString ([IO.File]::ReadAllText($path))
    $memory = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($protected)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($memory) }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($memory)
        $protected.Dispose()
    }
}

function Cloud-SessionPath {
    Join-Path ([IO.Path]::GetDirectoryName($script:dataFile)) 'cloud-session.dpapi'
}

function Get-CloudSession {
    if (-not $script:account) { return }
    $session = Read-ProtectedCloudValue (Cloud-SessionPath)
    if ($session) { $session | ConvertFrom-Json }
}

function Get-McpAccessPath {
    Join-Path ([IO.Path]::GetDirectoryName((Cloud-SessionPath))) 'mcp-access.json'
}

function Get-McpGrantPath { Join-Path $dataDirectory 'mcp-grant.json' }

function Read-McpGrant {
    try { [IO.File]::ReadAllText((Get-McpGrantPath)) | ConvertFrom-Json } catch { }
}

function Get-McpSessionHash {
    $sessionBytes = [IO.File]::ReadAllBytes((Cloud-SessionPath))
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha256.ComputeHash($sessionBytes)).Replace('-', '') }
    finally { $sha256.Dispose() }
}

function Test-McpAccess {
    if (-not $script:account -or -not [IO.File]::Exists((Cloud-SessionPath))) { return $false }
    try {
        $permission = [IO.File]::ReadAllText((Get-McpAccessPath)) | ConvertFrom-Json
        return $permission.enabled -is [bool] -and $permission.enabled -and $permission.sessionHash -ceq (Get-McpSessionHash)
    } catch { return $false }
}

function Save-McpGrant($session) {
    Write-Json (Get-McpGrantPath) @{ profileId = [string]$script:account.id; accountId = [string]$session.accountId }
}

function Write-McpSessionAccess {
    # Keep the existing local plugin's session check while remembering consent separately.
    Write-Json (Get-McpAccessPath) @{ enabled = $true; sessionHash = (Get-McpSessionHash); grantVersion = 1 }
}

function Set-McpAccess([bool]$allowed) {
    if (-not $allowed) {
        [IO.File]::Delete((Get-McpAccessPath))
        [IO.File]::Delete((Get-McpGrantPath))
        return
    }
    $session = Get-CloudSession
    if (-not $session.accountId) { throw '请先登录随身待办云端账号。' }
    Save-McpGrant $session
    Write-McpSessionAccess
}

function Remember-LegacyMcpGrant($session) {
    if ($session.accountId -and -not [IO.File]::Exists((Get-McpGrantPath)) -and (Test-McpAccess)) {
        $permission = [IO.File]::ReadAllText((Get-McpAccessPath)) | ConvertFrom-Json
        if (-not $permission.grantVersion) { Save-McpGrant $session }
    }
}

function Reset-McpGrantForProfile([string]$profileId) {
    $grant = Read-McpGrant
    if ($grant -and $grant.profileId -ne $profileId) {
        [IO.File]::Delete((Get-McpGrantPath))
    }
}

function Write-CloudSession($session) {
    if ($script:account -and -not [IO.File]::Exists((Get-McpGrantPath)) -and [IO.File]::Exists((Get-McpAccessPath))) {
        try { Remember-LegacyMcpGrant (Get-CloudSession) } catch { }
    }
    $grant = Read-McpGrant
    $restoreAccess = $script:account -and $grant -and $grant.profileId -eq $script:account.id -and
        $grant.accountId -eq $session.accountId
    if ($grant -and -not $restoreAccess) { [IO.File]::Delete((Get-McpGrantPath)) }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:dataFile))
    $protected = ConvertTo-SecureString ($session | ConvertTo-Json -Compress) -AsPlainText -Force
    try { [IO.File]::WriteAllText((Cloud-SessionPath), (ConvertFrom-SecureString $protected)) }
    finally { $protected.Dispose() }
    if ($restoreAccess) { Write-McpSessionAccess }
    if ($script:account) { [IO.File]::WriteAllText((Join-Path $dataDirectory 'last-account.txt'), $script:account.id) }
}

function Get-SyncRejectionField([string]$message) {
    switch -Regex ($message) {
        '清单(?:已删除|不存在)' { return 'missing-list' }
        '同名清单' { return 'duplicate-list' }
        '标签' { return 'tags' }
        '标题' { return 'title' }
        '备注' { return 'notes' }
        '到期|设置日期' { return 'dueDate' }
        '优先级' { return 'priority' }
        '重复频率' { return 'repeat' }
        '清单名称' { return 'listId' }
    }
}

function Invoke-CloudTasks($key, [string]$method, [string]$path, [hashtable]$body) {
    $url = 'https://todo.20350720.xyz'
    if ($script:smokeMode -and $env:SUISHEN_SMOKE_TASKS_URL) { $url = $env:SUISHEN_SMOKE_TASKS_URL }
    $parameters = @{
        Uri = $url + $path; Method = $method; TimeoutSec = 5; MaximumRedirection = 0
        Headers = @{ 'X-Device-Kind' = 'windows' }
    }
    if ($key) { $parameters.Headers.Authorization = 'Bearer ' + $key }
    if ($body) {
        $parameters.ContentType = 'application/json; charset=utf-8'
        $parameters.Body = $body | ConvertTo-Json -Depth 5 -Compress
    }
    if ($PSVersionTable.PSEdition -eq 'Desktop') { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
    try { Invoke-RestMethod @parameters }
    catch {
        $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        $responseBody = $_.ErrorDetails.Message
        $message = switch ($status) {
            401 { '用户名或密码不正确，或登录已失效。' }
            409 { '云端账号或工作区存在冲突。' }
            429 { '请求过于频繁，请稍后再试。' }
            default { '服务器未确认操作。请稍后重试。' }
        }
        $error = [InvalidOperationException]::new($message)
        $error.Data['httpStatus'] = $status
        if ($status -in @(400,404,409,413,422)) {
            try {
                $details = $responseBody | ConvertFrom-Json
                $error.Data['field'] = Get-SyncRejectionField ([string]$details.message)
                if (-not $error.Data['field'] -and $details.field -in @('title','notes','dueDate','priority','repeat','repeatAnchor','repeatWorkdays','tags','archived','listId')) { $error.Data['field']=[string]$details.field }
                if ($status -eq 409 -and $details.conflicts) { $error.Data['conflicts'] = $details.conflicts }
            } catch {}
        }
        throw $error
    }
}

function New-CloudSession([string]$username, [string]$password, [bool]$allowRegistration) {
    $credentials = @{ username = $username; password = $password }
    try { $session = Invoke-CloudTasks '' 'POST' '/v1/auth/login' $credentials }
    catch {
        if (-not $allowRegistration -or $_.Exception.Data['httpStatus'] -ne 401) { throw }
        $session = Invoke-CloudTasks '' 'POST' '/v1/auth/register' $credentials
    }
    $accountId = [guid]::Empty
    if (-not [guid]::TryParse([string]$session.accountId, [ref]$accountId) -or
        $session.token -notmatch '\A[A-Za-z0-9_-]{43}\z' -or $session.username -cne $username) {
        throw '服务器没有返回有效的登录信息。'
    }
    $session
}

function Disconnect-CloudAccount {
    try {
        $session = Get-CloudSession
        if ($session) {
            try { Remember-LegacyMcpGrant $session } catch { }
            [void](Invoke-CloudTasks $session.token 'POST' '/v1/auth/logout')
        }
    } catch { }
    $file = Cloud-SessionPath
    $lastAccount = Join-Path $dataDirectory 'last-account.txt'
    if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
    if ([IO.File]::Exists($lastAccount)) { [IO.File]::Delete($lastAccount) }
    [IO.File]::Delete((Get-McpAccessPath))
}

function Write-MainSyncState($state) {
    if (-not $state.ContainsKey('supportsTags')) { $state.supportsTags=[bool]$script:supportsTags }
    if (-not $state.ContainsKey('supportsRepeatWorkdays')) { $state.supportsRepeatWorkdays=[bool]$script:supportsRepeatWorkdays }
    if (-not $state.ContainsKey('supportsArchive')) { $state.supportsArchive=[bool]$script:supportsArchive }
    if (-not $state.ContainsKey('supportsIncremental')) { $state.supportsIncremental=[bool]$script:supportsIncremental }
    if (-not $state.ContainsKey('recentlyDeleted')) { $state.recentlyDeleted=@(Get-RecentDeleted $script:recentlyDeleted) }
    if (-not $state.ContainsKey('backupReceipt')) { $state.backupReceipt = $script:backupReceipt }
    if (-not $state.ContainsKey('backupHistory')) { $state.backupHistory = $script:backupHistory }
    Write-Json $script:syncPath $state
    $script:syncState = $state
}

function Open-TaskProfile([string]$path) {
    $syncPath = Join-Path ([IO.Path]::GetDirectoryName($path)) 'task-sync.json'
    $state = $null
    if ([IO.File]::Exists($syncPath)) {
        $state = Get-Content -LiteralPath $syncPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($state.schemaVersion -ne 1 -or $null -eq $state.tasks -or $null -eq $state.pending) {
            throw '无法读取此清单的同步数据。'
        }
    }
    $tasks = if ($state) { $state.tasks } else { Read-Tasks $path }
    $script:syncGeneration = 1 + [int]$script:syncGeneration
    $script:afterSyncMode = $null
    $script:dataFile = $path
    $script:syncPath = $syncPath
    $script:syncState = $state
    $script:tasks = @($tasks | Where-Object { $null -ne $_ })
    $script:lists = @()
    $script:recentlyDeleted = @()
    $script:supportsLists = [bool]$state.supportsLists
    $script:supportsTags = [bool]$state.supportsTags
    $script:supportsRepeatWorkdays=[bool]$state.supportsRepeatWorkdays
    $script:supportsArchive=[bool]$state.supportsArchive
    $script:supportsIncremental=[bool]$state.supportsIncremental
    # Never use a persisted optimistic cache as an authoritative delta base after a restart.
    $script:rowPages=@{}; $script:viewOffsets=@{}
    $script:authoritativeSnapshot=$null
    if ($state -and $null -ne $state.revision -and -not @($state.pending).Count -and $script:supportsIncremental) {
        $script:authoritativeSnapshot=[pscustomobject]@{tasks=@($state.tasks);lists=@($state.lists);
            revision=$state.revision;incrementalSupported=$true; archiveSupported=$script:supportsArchive;
            tagsSupported=$script:supportsTags;repeatWorkdaysSupported=$script:supportsRepeatWorkdays}
    }
    $script:backupReceipt = $state.backupReceipt
    $script:backupHistory = @($state.backupHistory | Where-Object { $_ })
    $script:backupCloudSnapshot = $null
    $script:backupCloudSeen = $null
    if ($state) {
        $script:lists = @($state.lists | Where-Object { $_ })
        $script:recentlyDeleted = @(Get-RecentDeleted $state.recentlyDeleted)
    }
    elseif ([IO.File]::Exists($path)) {
        $local = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $script:lists = @($local.lists | Where-Object { $_ })
        $script:recentlyDeleted = @(Get-RecentDeleted $local.recentlyDeleted)
        $script:backupReceipt = $local.backupReceipt
        $script:backupHistory = @($local.backupHistory | Where-Object { $_ })
    }
    if (-not $script:backupHistory.Count -and $script:backupReceipt) { $script:backupHistory = @($script:backupReceipt) }
    $script:syncSession = $null
    $script:syncNeedsRefresh = [bool]$state
    $script:syncOverlayRevision = $null
    $script:lastCloudSyncAt = $null
}

function Set-MainSyncStatus([string]$status, [string]$action = '') {
    $reconnect = $main.FindName('SyncReconnect')
    $retrySync = $main.FindName('SyncRetry')
    if ($reconnect) { $reconnect.Visibility = if ($action -eq 'signin') { 'Visible' } else { 'Collapsed' } }
    if ($retrySync) { $retrySync.Visibility = if ($action -eq 'retry') { 'Visible' } else { 'Collapsed' } }
    $failed = @($script:syncState.pending | Where-Object { $_.failedStatus }).Count
    $retry = $main.FindName('RetryFailedTasks')
    if ($retry) {
        $retry.Visibility = if ($failed) { 'Visible' } else { 'Collapsed' }
        $retry.IsEnabled = $null -eq $script:syncWorker
    }
    if ($failed) { $status += " · $failed 项发送被拒，仍保存在本机" }
    $statusControl = $main.FindName('MainSyncStatus')
    if ($statusControl.Text -cne $status) { $statusControl.Text = $status }
    $last = $main.FindName('MainLastSyncText')
    if ($last) {
        $last.Visibility = if ($script:lastCloudSyncAt) { 'Visible' } else { 'Collapsed' }
        $label = if ($script:lastCloudSyncAt) { '最近同步 ' + $script:lastCloudSyncAt.ToString('MM-dd HH:mm') } else { '' }
        if ($last.Text -cne $label) { $last.Text = $label }
    }
    if ($script:mini) { $miniStatus = $script:mini.FindName('MiniSyncStatus'); if ($miniStatus.Text -cne $status) { $miniStatus.Text = $status } }
}

function New-SyncOperation([string]$method, [string]$path, [hashtable]$body) {
    [pscustomobject]@{ method = $method; path = $path; body = $body }
}

function Request-MainSync([string]$mode = 'Auto') {
    if (-not $script:quickSyncTimer) { return }
    if (-not $script:quickSyncTimer.IsEnabled -or $mode -ne 'Auto') { $script:quickSyncMode = $mode }
    $script:quickSyncTimer.Start()
}

function Get-SyncOperationKeys($op) {
    $targets=@()
    $depends=@()
    switch -Regex ($op.path) {
        '^/v1/tasks$' { if ($op.body.id) { $targets+= 'task:'+[string]$op.body.id } }
        '^/v1/tasks/merge$' {
            foreach ($t in $op.body.tasks) {
                if ($t.id) { $targets+='task:'+[string]$t.id }
                if ($t.listId) { $depends+='list:'+[string]$t.listId }
            }
            break
        }
        '^/v1/tasks/([^/]+)(?:/restore)?$' { $targets+='task:'+$Matches[1] }
        '^/v1/lists$' { if ($op.body.id) { $targets+='list:'+[string]$op.body.id } }
        '^/v1/lists/([^/]+)$' { $targets+='list:'+$Matches[1] }
    }
    if ($op.body.listId) { $depends+='list:'+[string]$op.body.listId }
    if (-not $targets.Count) { $targets+='*' }
    @{ targets=$targets; all=@($targets + $depends) }
}

function Test-SyncOperationBlocked($keys, $blocked) {
    if ($blocked.ContainsKey('*')) { return $true }
    if ($keys.all -contains '*') { return $blocked.Count -gt 0 }
    foreach ($key in $keys.all) { if ($blocked.ContainsKey($key)) { return $true } }
    return $false
}

function Get-RunnableSyncOperations([object[]]$pending, [int]$limit = 4) {
    $blocked=@{}
    $count=0
    foreach ($op in $pending) {
        $keys=Get-SyncOperationKeys $op
        if ($op.failedStatus -or (Test-SyncOperationBlocked $keys $blocked)) {
            foreach ($key in $keys.targets) { $blocked[$key]=$true }
            continue
        }
        $op
        $count++
        if ($count -ge $limit) { break }
    }
}

function Merge-SyncQueueResult([object[]]$pending, [object[]]$batch, $result) {
    $changes=@{}
    foreach ($outcome in $result.outcomes) {
        $index=[int]$outcome.index
        if ($index -lt 0 -or $index -ge $batch.Count) { throw 'Invalid sync result' }
        $original=$batch[$index]
        $position=-1
        for ($i=0; $i -lt $pending.Count; $i++) {
            if ([object]::ReferenceEquals($original,$pending[$i])) { $position=$i; break }
        }
        if ($position -lt 0 -or $changes.ContainsKey($position)) { throw 'Sync queue changed' }
        $changes[$position]=$outcome
    }
    for ($i=0; $i -lt $pending.Count; $i++) {
        $op=$pending[$i]
        if (-not $changes.ContainsKey($i)) { $op; continue }
        if ($changes[$i].status -eq 200) { continue }
        $copy=$op.PSObject.Copy()
        $copy | Add-Member -NotePropertyName failedStatus -NotePropertyValue ([int]$changes[$i].status) -Force
        $copy | Add-Member -NotePropertyName failedField -NotePropertyValue ([string]$changes[$i].field) -Force
        if ($changes[$i].conflicts) {
            $copy | Add-Member -NotePropertyName conflicts -NotePropertyValue $changes[$i].conflicts -Force
        }
        $copy
    }
}

function Merge-PendingSyncSnapshot($snapshot, [object[]]$pending, [object[]]$localTasks, [object[]]$localLists) {
    $taskIds=@{}
    $listIds=@{}
    foreach ($op in $pending) {
        $keys=Get-SyncOperationKeys $op
        foreach ($key in $keys.targets) {
            if ($key -eq '*') { return }
            if ($key.StartsWith('task:')) { $taskIds[$key.Substring(5)]=$true }
            if ($key.StartsWith('list:')) { $listIds[$key.Substring(5)]=$true }
        }
    }
    foreach ($task in @($localTasks + $snapshot.tasks)) {
        if ($task.listId -and $listIds.ContainsKey([string]$task.listId)) { $taskIds[[string]$task.id]=$true }
    }
    $tasks=@(foreach ($task in $snapshot.tasks) { if (-not $taskIds.ContainsKey([string]$task.id)) { $task } })
    $tasks+=@(foreach ($task in $localTasks) { if ($taskIds.ContainsKey([string]$task.id)) { $task } })
    $supports=$null -ne $snapshot.PSObject.Properties['lists']
    $lists=@($localLists)
    if ($supports) {
        $lists=@(foreach ($list in $snapshot.lists) { if (-not $listIds.ContainsKey([string]$list.id)) { $list } })
        $lists+=@(foreach ($list in $localLists) { if ($listIds.ContainsKey([string]$list.id)) { $list } })
    }
    @{ tasks=$tasks; lists=$lists; supportsLists=$supports; supportsTags=[bool]$snapshot.tagsSupported }
}

function Repair-SyncOperation($failed, $fields, $replacement, [switch]$KeepLaterEdits) {
    if (-not $script:syncState -or -not $failed.failedStatus -or -not @($script:syncState.pending |
        Where-Object { [object]::ReferenceEquals($_, $failed) }).Count) { throw '此同步项已经变化，请重新打开。' }
    $corrected = $false
    $pending = @(
        foreach ($op in $script:syncState.pending) {
            if ([object]::ReferenceEquals($op, $failed)) {
                $body = @{}
                if ($op.body -is [Collections.IDictionary]) {
                    foreach ($name in $op.body.Keys) { $body[$name] = $op.body[$name] }
                } else {
                    foreach ($property in $op.body.PSObject.Properties) { $body[$property.Name] = $property.Value }
                }
                if ($fields) { foreach ($name in $fields.Keys) { $body[$name] = $fields[$name] } }
                New-SyncOperation $op.method $op.path $body
                $corrected = $true
            } elseif ($corrected -and $replacement -and -not $KeepLaterEdits -and $op.method -eq 'PATCH' -and $op.path -eq ('/v1/tasks/' + $replacement.id)) {
                $body = @{}
                if ($op.body -is [Collections.IDictionary]) {
                    foreach ($name in $op.body.Keys) { if (-not $fields.ContainsKey($name)) { $body[$name] = $op.body[$name] } }
                } else {
                    foreach ($property in $op.body.PSObject.Properties) {
                        if (-not $fields.ContainsKey($property.Name)) { $body[$property.Name] = $property.Value }
                    }
                }
                if ($body.base) {
                    $basis = @{}
                    foreach ($key in @('dueDate','notes')) {
                        if (-not $fields.ContainsKey($key) -and (Test-OperationField $body.base $key)) { $basis[$key] = $body.base.$key }
                    }
                    if ($basis.Count) { $body.base = $basis } else { $body.Remove('base') }
                }
                if ($body.Count) { New-SyncOperation $op.method $op.path $body }
            } else { $op }
        }
    )
    $tasks = @(
        foreach ($task in $script:tasks) {
            if ($replacement -and $task.id -eq $replacement.id) { $replacement } else { $task }
        }
    )
    Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$tasks; lists=$script:lists;
        supportsLists=$script:supportsLists; pending=$pending; revision=$null }
    $script:tasks = $tasks
    Set-MainSyncStatus "已保存到本机 · $($pending.Count) 项待上传"
    Request-MainSync
}

function Test-OperationField($body, [string]$key) {
    if ($body -is [Collections.IDictionary]) { return $body.Contains($key) }
    return $null -ne $body.PSObject.Properties[$key]
}

function Reset-SyncOperationFailures {
    if (-not @($script:syncState.pending | Where-Object { $_.failedStatus }).Count) { return }
    $pending=@(foreach ($op in $script:syncState.pending) {
        if (-not $op.failedStatus -or $op.conflicts) { $op; continue }
        [pscustomobject]@{method=$op.method;path=$op.path;body=$op.body}
    })
    Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$script:tasks; lists=$script:lists; supportsLists=$script:supportsLists; pending=$pending; revision=$null }
}

# A delta is safe only against the exact clean server revision, never an optimistic UI cache.
function Convert-TaskSnapshot($response,$base) {
    if ($null -eq $response -or $null -eq $response.revision -or $null -eq $response.PSObject.Properties['tasks']) { return }
    if (-not $response.delta) { return $response }
    if (-not $base -or $null -eq $response.baseRevision -or $response.baseRevision -ne $base.revision -or
        $response.revision -lt $base.revision -or $null -eq $response.PSObject.Properties['removedTaskIds'] -or
        $null -eq $response.PSObject.Properties['lists']) { return }
    $byId=@{}
    foreach($task in $base.tasks) { if(-not $task.id){return};$byId[[string]$task.id]=$task }
    foreach($id in $response.removedTaskIds) { $byId.Remove([string]$id) }
    foreach($task in $response.tasks) { if(-not $task.id){return};$byId[[string]$task.id]=$task }
    # Match the service ordering, including deterministic ordering on tied timestamps.
    $tasks=@($byId.Values | Sort-Object @{Expression={ [bool]$_.completedAt }}, @{Expression='createdAt';Descending=$true}, id)
    $full=$response.PSObject.Copy()
    $full.tasks=$tasks
    $full.PSObject.Properties.Remove('delta')
    $full.PSObject.Properties.Remove('baseRevision')
    $full.PSObject.Properties.Remove('removedTaskIds')
    $full
}

# Only this function runs on the worker. It never reads UI or writes a profile.
function Invoke-SyncBatch($session, [object[]]$batch, [string]$mode, [string]$legacyProof, $appliedRevision, $authoritative=$null) {
    $result = [pscustomobject]@{ sent=0; outcomes=@(); snapshot=$null; seen=$null; errorStatus=$null; legacyHandled=$false; legacyAdopted=$false; archiveRejected=0 }
    try {
        $blocked=@{}
        for ($i=0; $i -lt $batch.Count; $i++) {
            $op=$batch[$i]
            $keys=Get-SyncOperationKeys $op
            if (Test-SyncOperationBlocked $keys $blocked) {
                foreach ($key in $keys.targets) { $blocked[$key]=$true }
                continue
            }
            $body = @{}
            if ($op.body -is [Collections.IDictionary]) { $body=$op.body }
            elseif ($op.body) { foreach ($field in $op.body.PSObject.Properties) { $body[$field.Name]=$field.Value } }
            try {
                $path=$op.path
                 if ($authoritative -and $authoritative.incrementalSupported) { $path+='?since='+[string]$authoritative.revision }
                 $reply=Invoke-CloudTasks $session.token $op.method $path $body
                 # A mutation can succeed even with an invalid/missing delta response.
                 # Count the acknowledgement; recover its full authoritative state in the next GET.
                 if ($authoritative -or ($reply -and $reply.incrementalSupported)) {
                     $authoritative=Convert-TaskSnapshot $reply $authoritative
                 }
                $result.sent++
                $result.outcomes+=@{index=$i;status=200}
            } catch {
                $status=[int]$_.Exception.Data['httpStatus']
                if ($status -notin @(400,404,409,413,422)) { throw }
                if ($status -eq 409 -and $_.Exception.Data['field'] -eq 'archived' -and $body.archived -eq $true) {
                    # Task was reopened on the other device. Keep the server's open task rather than
                    # hiding it in the optimistic archive or retrying an impossible command.
                    $result.archiveRejected++
                    $result.outcomes+=@{index=$i;status=200}
                    continue
                }
                $result.outcomes+=@{index=$i;status=$status;field=[string]$_.Exception.Data['field'];conflicts=$_.Exception.Data['conflicts']}
                foreach ($key in $keys.targets) { $blocked[$key]=$true }
            }
        }
        if ($legacyProof) {
            try {
                [void](Invoke-CloudTasks $session.token 'POST' '/v1/auth/adopt-legacy' @{ proof=$legacyProof })
                $result.legacyHandled=$true
                $result.legacyAdopted=$true
                $authoritative=$null
            } catch {
                $result.legacyHandled=($_.Exception.Data['httpStatus'] -in @(403,409))
            }
        }
        if ($mode -ne 'Upload' -or $result.archiveRejected) {
            # An acknowledgement refers only to a snapshot already persisted by this profile.
            if ($null -ne $appliedRevision) {
                $result.seen=Invoke-CloudTasks $session.token 'POST' '/v1/sync/ack' @{ revision=$appliedRevision }
            }
            $path='/v1/tasks'
            if ($authoritative -and $authoritative.incrementalSupported) { $path+='?since='+[string]$authoritative.revision }
            $reply=Invoke-CloudTasks $session.token 'GET' $path
            $snap=Convert-TaskSnapshot $reply $authoritative
            if (-not $snap -and $path -ne '/v1/tasks') { $snap=Convert-TaskSnapshot (Invoke-CloudTasks $session.token 'GET' '/v1/tasks') $null }
            if ($null -eq $snap.tasks -or $null -eq $snap.revision) { throw '无效待办快照。' }
            $result.snapshot=$snap

        }
    } catch {
        $result.errorStatus=[int]$_.Exception.Data['httpStatus']
    }
    return $result
}

function New-SyncWorker([string]$source, $session, [object[]]$batch, [string]$mode, [string]$proof,
        [string]$profile, [int]$generation, $appliedRevision, $authoritative=$null) {
    $engine = [PowerShell]::Create()
    try {
        [void]$engine.AddScript({
            param($source,$session,$batch,$mode,$proof,$appliedRevision,$useSmokeServer,$authoritative)
            $ErrorActionPreference='Stop'
            $script:smokeMode = $useSmokeServer
            . ([scriptblock]::Create($source))
            Invoke-SyncBatch $session $batch $mode $proof $appliedRevision $authoritative
        }.ToString()).AddArgument($source).AddArgument($session).AddArgument($batch).AddArgument($mode).AddArgument($proof).AddArgument($appliedRevision).AddArgument([bool]$script:smokeMode).AddArgument($authoritative)
        [pscustomobject]@{ engine=$engine; call=$engine.BeginInvoke(); profile=$profile; generation=$generation; session=$session; batch=$batch; mode=$mode }
    } catch { $engine.Dispose(); throw }
}

function Sync-MainTasks([ValidateSet('Auto','Upload','Download','Retry')][string]$mode='Auto') {
    if (-not $script:syncState) { return }
    if ($script:syncWorker) {
        if ($mode -ne 'Auto' -and ($mode -eq 'Retry' -or $script:afterSyncMode -ne 'Retry')) { $script:afterSyncMode=$mode }
        return
    }
    if (-not $script:syncSession) { $script:syncSession=Get-CloudSession }
    if (-not $script:syncSession -or $script:syncState.owner -ne $script:syncSession.accountId) {
        Set-MainSyncStatus '登录账号后自动同步'
        return
    }
    if ($mode -eq 'Retry') {
        try { Reset-SyncOperationFailures } catch { Set-MainSyncStatus '无法保存重试状态，待办仍保存在本机'; return }
        $mode='Auto'
    }
    $batch=@(Get-RunnableSyncOperations $script:syncState.pending)
    $proof=$null
    if ($script:attemptedLegacy -ne $script:syncSession.accountId) {
        try { $proof=Read-ProtectedCloudValue (Join-Path $dataDirectory 'sync-key.dpapi') } catch {}
    }
    $workerMode=if ($batch.Count -eq 4 -and @(Get-RunnableSyncOperations $script:syncState.pending 5).Count -gt 4) { 'Upload' } else { $mode }
    try {
        if (-not $script:cloudWorkerSource) { $script:cloudWorkerSource=Read-AppResource 'CloudTasks.ps1' }
        $script:syncWorker=New-SyncWorker $script:cloudWorkerSource $script:syncSession $batch $workerMode $proof $script:syncPath $script:syncGeneration $(if (-not $batch.Count) { $script:syncState.revision }) $script:authoritativeSnapshot
        $script:syncWorker.mode=$mode
        $script:syncResultTimer.Start()
        if ($mode -ne 'Auto' -or $batch.Count) { Set-MainSyncStatus '正在后台同步…' }
        # The packaged smoke harness expects completed assertions immediately; never wait in the live UI.
        if ($SmokeDirectory) {
            [void]$script:syncWorker.call.AsyncWaitHandle.WaitOne(12000)
            Complete-MainSync
        }
    } catch { Set-MainSyncStatus '暂时无法启动同步，本机内容仍已保存' }
}

function Complete-MainSync {
    $worker=$script:syncWorker
    if (-not $worker -or -not $worker.call.IsCompleted) { return }
    $script:syncResultTimer.Stop()
    $script:syncWorker=$null
    $requested=$script:afterSyncMode
    $script:afterSyncMode=$null
    $result=$null
    try {
        $out=$worker.engine.EndInvoke($worker.call)
        if ($out.Count -eq 1 -and -not $worker.engine.HadErrors) { $result=$out[0] }
    } catch {} finally { $worker.engine.Dispose() }
    if (-not $script:syncState -or $worker.generation -ne $script:syncGeneration -or
        $worker.profile -ne $script:syncPath -or $worker.session.token -cne $script:syncSession.token) {
        if ($script:syncState) { Request-MainSync }
        return
    }
    if (-not $result) { Set-MainSyncStatus '暂时无法连接 · 显示本机缓存'; return }
    try {
        # Match acknowledged operations by identity, leaving newer and blocked changes intact.
        $sent=[int]$result.sent
        $remaining=@(Merge-SyncQueueResult $script:syncState.pending $worker.batch $result)
        if (@($result.outcomes).Count) {
            Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$script:tasks; lists=$script:lists; supportsLists=$script:supportsLists; pending=$remaining; revision=$null }
        }
        if ($result.legacyHandled) {
            $script:attemptedLegacy=$worker.session.accountId
            if ($result.legacyAdopted) { [IO.File]::Delete((Join-Path $dataDirectory 'sync-key.dpapi')) }
        }
        if ($result.snapshot) {
            $script:authoritativeSnapshot=$result.snapshot
            $script:supportsRepeatWorkdays=[bool]$result.snapshot.repeatWorkdaysSupported
            $script:supportsArchive=[bool]$result.snapshot.archiveSupported
            $script:supportsIncremental=[bool]$result.snapshot.incrementalSupported
        }
        if ($remaining.Count -and $result.snapshot -and $script:syncOverlayRevision -ne $result.snapshot.revision) {
            $overlay=Merge-PendingSyncSnapshot $result.snapshot $remaining $script:tasks $script:lists
            if ($overlay) {
                Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$overlay.tasks; lists=$overlay.lists; supportsLists=$overlay.supportsLists; supportsTags=$overlay.supportsTags; pending=$remaining; revision=$null }
                $script:tasks=$overlay.tasks
                $script:lists=$overlay.lists
                $script:supportsLists=$overlay.supportsLists
                $script:supportsTags=$overlay.supportsTags
                $script:syncOverlayRevision=$result.snapshot.revision
                Refresh-Views
            }
        }
        if (-not $remaining.Count -and $result.snapshot) {
            $snap=$result.snapshot
            if ($script:syncNeedsRefresh -or $null -eq $script:syncState.revision -or $script:syncState.revision -ne $snap.revision -or
                ($null -ne $snap.PSObject.Properties['lists'] -and -not $script:supportsLists) -or
                ([bool]$snap.tagsSupported -ne [bool]$script:supportsTags) -or
                ([bool]$script:syncState.supportsRepeatWorkdays -ne $script:supportsRepeatWorkdays) -or
                ([bool]$script:syncState.supportsArchive -ne $script:supportsArchive) -or
                ([bool]$script:syncState.supportsIncremental -ne $script:supportsIncremental)) {
                $tasks=@($snap.tasks)
                $supports=$null -ne $snap.PSObject.Properties['lists']
                $lists=if ($supports) { @($snap.lists | Where-Object { $_ }) } else { @($script:lists) }
                Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$tasks; lists=@($lists); supportsLists=$supports; supportsTags=[bool]$snap.tagsSupported; pending=@(); revision=$snap.revision }
                $script:tasks=$tasks
                $script:lists=@($lists)
                $script:supportsLists=$supports
                $script:supportsTags=[bool]$snap.tagsSupported
                $script:syncNeedsRefresh=$false
                Refresh-Views
            }
        }
        if ($result.archiveRejected) {
            Set-Status '部分归档未生效：另一端已重新打开相关待办，保留未完成事项。'
        }
        if ($result.snapshot) {
            $script:backupCloudSnapshot = $result.snapshot
            $script:backupCloudSeen = if ($result.seen -and $result.seen.revision -eq $result.snapshot.revision) {
                $result.seen
            } else { $result.snapshot }
        }
        if ($null -ne $result.errorStatus) {
            if ($result.errorStatus -eq 401) { Set-MainSyncStatus '登录已过期 · 待办保存在本机' 'signin' }
            elseif ($remaining.Count) { Set-MainSyncStatus "已保存到本机 · $($remaining.Count) 项待上传" 'retry' }
            elseif ($result.snapshot) { Set-MainSyncStatus '已收到云端待办 · 双端确认待更新' }
            else { Set-MainSyncStatus '连接未确认 · 显示本机缓存' 'retry' }
            return
        }
        if ($remaining.Count) {
            if ($requested -eq 'Retry') { Request-MainSync 'Retry' }
            elseif (@(Get-RunnableSyncOperations $remaining 1).Count) { Request-MainSync $(if($requested){$requested}else{$worker.mode}) }
            Set-MainSyncStatus "已保存到本机 · $($remaining.Count) 项待上传"
            return
        }
        if ($result.snapshot -or $sent -gt 0) { $script:lastCloudSyncAt = [DateTime]::Now }
        if ($requested) { Request-MainSync $requested }
        if ($worker.mode -eq 'Upload') { Set-MainSyncStatus $(if ($sent) { '待办已上传到云端' } else { '当前没有待上传的修改' }); return }
        $seen=$result.seen
        if (-not $seen -or $seen.revision -ne $result.snapshot.revision -or $seen.windows.revision -ne $result.snapshot.revision) {
            Set-MainSyncStatus $(if ($worker.mode -eq 'Download') { '已从云端拉取最新待办' } else { '已保存到云端，等待鸿蒙' })
            if (-not $SmokeDirectory) { Request-MainSync }
            return
        }
        if ($worker.mode -eq 'Download') { Set-MainSyncStatus '已从云端拉取最新待办' }
        elseif ($seen.windows -and $seen.harmony -and $seen.windows.revision -eq $seen.revision -and $seen.harmony.revision -eq $seen.revision) { Set-MainSyncStatus '两端数据已同步' }
        else { Set-MainSyncStatus '已保存到云端，等待鸿蒙' }
    } catch { Set-MainSyncStatus '待办已保留，暂时无法更新同步状态' }
}
function Start-MainSync($session) {
    if ($script:syncState.owner -and $script:syncState.owner -ne $session.accountId) {
        throw '这份本机清单已经连接其他云端账号。'
    }
    if (-not $script:syncState.owner) {
        $pending = @()
        if ($script:lists.Count -or @($script:tasks | Where-Object { $_.listId -or $_.repeat -in @('daily','weekly','monthly') }).Count) {
            foreach ($list in $script:lists) { $pending += New-SyncOperation 'POST' '/v1/lists' @{ id = $list.id; name = $list.name } }
        }
        for ($start = 0; $start -lt $script:tasks.Count; $start += 40) {
            $end = [Math]::Min($start + 39, $script:tasks.Count - 1)
            $batch = @(
                foreach ($task in $script:tasks[$start..$end]) {
                    @{
                        id = $task.id; title = $task.title; dueDate = $task.dueDate
                        createdAt = $task.createdAt; updatedAt = $task.updatedAt; completedAt = $task.completedAt
                        notes = [string]$task.notes; priority = [int]$task.priority
                        listId = $task.listId; repeat = $(if ($task.repeat) { $task.repeat } else { 'none' }); tags=@(Get-TaskTags $task.tags)
                        repeatWorkdays=[bool]$task.repeatWorkdays; repeatAnchor=$task.repeatAnchor; archivedAt=$task.archivedAt
                    }
                }
            )
            $pending += New-SyncOperation 'POST' '/v1/tasks/merge' @{ tasks = $batch }
        }
        Write-MainSyncState @{ schemaVersion = 1; owner = $session.accountId; tasks = $script:tasks; lists = $script:lists; supportsLists = $script:supportsLists; pending = $pending; revision = $null }
    }
    $script:syncSession = $session
    Write-CloudSession $session
    $script:syncNeedsRefresh = $true
    Sync-MainTasks
}

function Invoke-ManualSync([ValidateSet('Upload', 'Download', 'Retry')] [string]$mode) {
    if (-not $script:account) { Open-Account; return }
    if ($script:syncState -and (Get-CloudSession)) {
        if ($main.FindName('MainSyncStatus').Text -notmatch '过期') { Sync-MainTasks $mode; return }
    }
    Open-Account -Reauthenticate
}
