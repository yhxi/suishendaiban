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

function Write-CloudSession($session) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:dataFile))
    $protected = ConvertTo-SecureString ($session | ConvertTo-Json -Compress) -AsPlainText -Force
    try { [IO.File]::WriteAllText((Cloud-SessionPath), (ConvertFrom-SecureString $protected)) }
    finally { $protected.Dispose() }
    if ($script:account) { [IO.File]::WriteAllText((Join-Path $dataDirectory 'last-account.txt'), $script:account.id) }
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
        $message = switch ($status) {
            401 { '用户名或密码不正确，或登录已失效。' }
            409 { '云端账号或工作区存在冲突。' }
            429 { '请求过于频繁，请稍后再试。' }
            default { '服务器未确认操作。请稍后重试。' }
        }
        $error = [InvalidOperationException]::new($message)
        $error.Data['httpStatus'] = $status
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
        if ($session) { [void](Invoke-CloudTasks $session.token 'POST' '/v1/auth/logout') }
    } catch { }
    $file = Cloud-SessionPath
    $lastAccount = Join-Path $dataDirectory 'last-account.txt'
    if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
    if ([IO.File]::Exists($lastAccount)) { [IO.File]::Delete($lastAccount) }
}

function Write-MainSyncState($state) {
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
    $script:dataFile = $path
    $script:syncPath = $syncPath
    $script:syncState = $state
    $script:tasks = @($tasks | Where-Object { $null -ne $_ })
    $script:activeList = ''
    $script:lists = @()
    $script:supportsLists = [bool]$state.supportsLists
    if ($state) { $script:lists = @($state.lists | Where-Object { $_ }) }
    elseif ([IO.File]::Exists($path)) {
        $local = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $script:lists = @($local.lists | Where-Object { $_ })
    }
    $script:syncSession = $null
    $script:syncNeedsRefresh = [bool]$state
}

function Set-MainSyncStatus([string]$status) {
    $main.FindName('MainSyncStatus').Text = $status
    if ($script:mini) { $script:mini.FindName('MiniSyncStatus').Text = $status }
}

function New-SyncOperation([string]$method, [string]$path, [hashtable]$body) {
    [pscustomobject]@{ method = $method; path = $path; body = $body }
}

function Adopt-LegacyCloud($session) {
    if ($script:attemptedLegacy -eq $session.accountId) { return }
    $legacyPath = Join-Path $dataDirectory 'sync-key.dpapi'
    try {
        $proof = Read-ProtectedCloudValue $legacyPath
        if ($proof) {
            [void](Invoke-CloudTasks $session.token 'POST' '/v1/auth/adopt-legacy' @{ proof = $proof })
            [IO.File]::Delete($legacyPath)
        }
    } catch {
        if ($_.Exception.Data['httpStatus'] -notin @(403, 409)) { return }
    }
    $script:attemptedLegacy = $session.accountId
}

function Request-MainSync([string]$mode = 'Auto') {
    if (-not $script:quickSyncTimer) { return }
    if (-not $script:quickSyncTimer.IsEnabled -or $mode -ne 'Auto') { $script:quickSyncMode = $mode }
    $script:quickSyncTimer.Start()
}

function Sync-MainTasks([ValidateSet('Auto', 'Upload', 'Download')] [string]$mode = 'Auto') {
    if (-not $script:syncState -or $script:syncBusy) { return }
    $script:syncBusy = $true
    $received = $false
    $sent = 0
    try {
        if (-not $script:syncSession) { $script:syncSession = Get-CloudSession }
        if (-not $script:syncSession -or $script:syncState.owner -ne $script:syncSession.accountId) {
            Set-MainSyncStatus '登录账号后自动同步'
            return
        }
        $token = $script:syncSession.token
        for ($batch = 0; $batch -lt 4 -and $script:syncState.pending.Count; $batch++) {
            $op = $script:syncState.pending[0]
            $body = @{}
            if ($op.body -is [Collections.IDictionary]) { $body = $op.body }
            else { foreach ($property in $op.body.PSObject.Properties) { $body[$property.Name] = $property.Value } }
            [void](Invoke-CloudTasks $token $op.method $op.path $body)
            $remaining = @($script:syncState.pending | Select-Object -Skip 1)
            Write-MainSyncState @{ schemaVersion = 1; owner = $script:syncState.owner; tasks = $script:tasks; lists = $script:lists; supportsLists = $script:supportsLists; pending = $remaining; revision = $null }
            $sent++
        }
        if ($script:syncState.pending.Count) {
            Set-MainSyncStatus "正在上传 · 剩余 $($script:syncState.pending.Count) 项"
            Request-MainSync $mode
            return
        }
        Adopt-LegacyCloud $script:syncSession
        if ($mode -eq 'Upload') {
            Set-MainSyncStatus $(if ($sent) { '待办已上传到云端' } else { '当前没有待上传的修改' })
            return
        }
        $snapshot = Invoke-CloudTasks $token 'GET' '/v1/tasks'
        if ($null -eq $snapshot.tasks -or $null -eq $snapshot.revision) { throw '服务器没有返回待办数据。' }
        if ($script:syncNeedsRefresh -or $null -eq $script:syncState.revision -or $script:syncState.revision -ne $snapshot.revision -or ($null -ne $snapshot.PSObject.Properties['lists'] -and -not $script:supportsLists)) {
            $tasks = @($snapshot.tasks)
            if ($null -ne $snapshot.PSObject.Properties['lists']) {
                $script:supportsLists = $true
                $script:lists = @($snapshot.lists | Where-Object { $_ })
            }
            Write-MainSyncState @{ schemaVersion = 1; owner = $script:syncState.owner; tasks = $tasks; lists = $script:lists; supportsLists = $script:supportsLists; pending = @(); revision = $snapshot.revision }
            $script:tasks = $tasks
            $script:syncNeedsRefresh = $false
            Refresh-Views
        }
        $received = $true
        $seen = Invoke-CloudTasks $token 'POST' '/v1/sync/ack' @{ revision = $snapshot.revision }
        if ($seen.revision -ne $snapshot.revision) {
            Set-MainSyncStatus '云端有新变化 · 即将拉取'
            Request-MainSync
        }
        elseif ($mode -eq 'Download') { Set-MainSyncStatus '已从云端拉取最新待办' }
        elseif ($seen.windows -and $seen.harmony -and $seen.windows.revision -eq $seen.revision -and $seen.harmony.revision -eq $seen.revision) {
            Set-MainSyncStatus '两端数据已同步'
        } else { Set-MainSyncStatus '已保存到云端，等待鸿蒙' }
    } catch {
        $count = $script:syncState.pending.Count
        if ($_.Exception.Data['httpStatus'] -eq 401) { Set-MainSyncStatus '登录已过期，请重新登录' }
        elseif ($count) { Set-MainSyncStatus "$count 项待上传 · 已保存在本机" }
        elseif ($received) { Set-MainSyncStatus '已收到云端待办 · 双端确认待更新' }
        elseif ($sent) { Set-MainSyncStatus '已上传 · 暂时无法拉取云端待办' }
        else { Set-MainSyncStatus '连接未确认 · 显示本机缓存' }
    } finally { $script:syncBusy = $false }
}

function Start-MainSync($session) {
    if ($script:syncState.owner -and $script:syncState.owner -ne $session.accountId) {
        throw '这份本机清单已经连接其他云端账号。'
    }
    if (-not $script:syncState.owner) {
        $pending = @()
        if ($script:lists.Count -or @($script:tasks | Where-Object { $_.listId -or $_.repeat -in @('daily','weekly','monthly') }).Count) {
            $probe = Invoke-CloudTasks $session.token 'GET' '/v1/tasks'
            if ($null -eq $probe.PSObject.Properties['lists']) { throw '云端尚不支持同步自定义清单或重复待办，本机数据仍保留。' }
            $script:supportsLists = $true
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
                        listId = $task.listId; repeat = $(if ($task.repeat) { $task.repeat } else { 'none' })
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

function Invoke-ManualSync([ValidateSet('Upload', 'Download')] [string]$mode) {
    if (-not $script:account) { Open-Account; return }
    if ($script:syncState -and (Get-CloudSession)) {
        Sync-MainTasks $mode
        if ($main.FindName('MainSyncStatus').Text -notmatch '过期|登录账号') { return }
    }
    Open-Account -Reauthenticate
}
