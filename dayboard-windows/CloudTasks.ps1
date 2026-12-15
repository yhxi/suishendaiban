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
    $script:syncGeneration = 1 + [int]$script:syncGeneration
    $script:afterSyncMode = $null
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

function Request-MainSync([string]$mode = 'Auto') {
    if (-not $script:quickSyncTimer) { return }
    if (-not $script:quickSyncTimer.IsEnabled -or $mode -ne 'Auto') { $script:quickSyncMode = $mode }
    $script:quickSyncTimer.Start()
}

# Only this function runs on the worker. It never reads UI or writes a profile.
function Invoke-SyncBatch($session, [object[]]$batch, [string]$mode, [string]$legacyProof, $appliedRevision) {
    $result = [pscustomobject]@{ sent=0; snapshot=$null; seen=$null; errorStatus=$null; legacyHandled=$false; legacyAdopted=$false }
    try {
        foreach ($op in $batch) {
            $body = @{}
            if ($op.body -is [Collections.IDictionary]) { $body=$op.body }
            elseif ($op.body) { foreach ($field in $op.body.PSObject.Properties) { $body[$field.Name]=$field.Value } }
            [void](Invoke-CloudTasks $session.token $op.method $op.path $body)
            $result.sent++
        }
        if ($legacyProof) {
            try {
                [void](Invoke-CloudTasks $session.token 'POST' '/v1/auth/adopt-legacy' @{ proof=$legacyProof })
                $result.legacyHandled=$true
                $result.legacyAdopted=$true
            } catch {
                $result.legacyHandled=($_.Exception.Data['httpStatus'] -in @(403,409))
            }
        }
        if ($mode -ne 'Upload') {
            # An acknowledgement refers only to a snapshot already persisted by this profile.
            if ($null -ne $appliedRevision) {
                $result.seen=Invoke-CloudTasks $session.token 'POST' '/v1/sync/ack' @{ revision=$appliedRevision }
            }
            $snap = Invoke-CloudTasks $session.token 'GET' '/v1/tasks'
            if ($null -eq $snap.tasks -or $null -eq $snap.revision) { throw '无效待办快照。' }
            $result.snapshot=$snap

        }
    } catch {
        $result.errorStatus=[int]$_.Exception.Data['httpStatus']
    }
    return $result
}

function New-SyncWorker([string]$source, $session, [object[]]$batch, [string]$mode, [string]$proof,
        [string]$profile, [int]$generation, $appliedRevision) {
    $engine = [PowerShell]::Create()
    try {
        [void]$engine.AddScript({
            param($source,$session,$batch,$mode,$proof,$appliedRevision)
            $ErrorActionPreference='Stop'
            . ([scriptblock]::Create($source))
            Invoke-SyncBatch $session $batch $mode $proof $appliedRevision
        }.ToString()).AddArgument($source).AddArgument($session).AddArgument($batch).AddArgument($mode).AddArgument($proof).AddArgument($appliedRevision)
        [pscustomobject]@{ engine=$engine; call=$engine.BeginInvoke(); profile=$profile; generation=$generation; session=$session; batch=$batch; mode=$mode }
    } catch { $engine.Dispose(); throw }
}

function Sync-MainTasks([ValidateSet('Auto','Upload','Download')][string]$mode='Auto') {
    if (-not $script:syncState) { return }
    if ($script:syncWorker) {
        if ($mode -ne 'Auto') { $script:afterSyncMode=$mode }
        return
    }
    if (-not $script:syncSession) { $script:syncSession=Get-CloudSession }
    if (-not $script:syncSession -or $script:syncState.owner -ne $script:syncSession.accountId) {
        Set-MainSyncStatus '登录账号后自动同步'
        return
    }
    $batch=@($script:syncState.pending | Select-Object -First 4)
    $proof=$null
    if ($script:attemptedLegacy -ne $script:syncSession.accountId) {
        try { $proof=Read-ProtectedCloudValue (Join-Path $dataDirectory 'sync-key.dpapi') } catch {}
    }
    $workerMode=if ($script:syncState.pending.Count -gt $batch.Count) { 'Upload' } else { $mode }
    try {
        if (-not $script:cloudWorkerSource) { $script:cloudWorkerSource=Read-AppResource 'CloudTasks.ps1' }
        $script:syncWorker=New-SyncWorker $script:cloudWorkerSource $script:syncSession $batch $workerMode $proof $script:syncPath $script:syncGeneration $(if (-not $batch.Count) { $script:syncState.revision })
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
        # Only remove the exact FIFO prefix the worker sent. New local edits are appended and win over its snapshot.
        $pending=@($script:syncState.pending)
        $sent=[int]$result.sent
        if ($sent -gt $pending.Count -or $sent -gt $worker.batch.Count) { return }
        for ($i=0; $i -lt $sent; $i++) {
            if (-not [object]::ReferenceEquals($pending[$i],$worker.batch[$i])) { return }
        }
        $remaining=@($pending | Select-Object -Skip $sent)
        if ($sent) {
            Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$script:tasks; lists=$script:lists; supportsLists=$script:supportsLists; pending=$remaining; revision=$null }
        }
        if ($result.legacyHandled) {
            $script:attemptedLegacy=$worker.session.accountId
            if ($result.legacyAdopted) { [IO.File]::Delete((Join-Path $dataDirectory 'sync-key.dpapi')) }
        }
        if (-not $remaining.Count -and $result.snapshot) {
            $snap=$result.snapshot
            if ($script:syncNeedsRefresh -or $null -eq $script:syncState.revision -or $script:syncState.revision -ne $snap.revision -or
                ($null -ne $snap.PSObject.Properties['lists'] -and -not $script:supportsLists)) {
                $tasks=@($snap.tasks)
                $supports=$null -ne $snap.PSObject.Properties['lists']
                $lists=if ($supports) { @($snap.lists | Where-Object { $_ }) } else { @($script:lists) }
                Write-MainSyncState @{ schemaVersion=1; owner=$script:syncState.owner; tasks=$tasks; lists=@($lists); supportsLists=$supports; pending=@(); revision=$snap.revision }
                $script:tasks=$tasks
                $script:lists=@($lists)
                $script:supportsLists=$supports
                $script:syncNeedsRefresh=$false
                Refresh-Views
            }
        }
        if ($null -ne $result.errorStatus) {
            if ($result.errorStatus -eq 401) { Set-MainSyncStatus '登录已过期，请重新登录' }
            elseif ($remaining.Count) { Set-MainSyncStatus "$($remaining.Count) 项待上传 · 已保存在本机" }
            elseif ($result.snapshot) { Set-MainSyncStatus '已收到云端待办 · 双端确认待更新' }
            else { Set-MainSyncStatus '连接未确认 · 显示本机缓存' }
            return
        }
        if ($remaining.Count) { Set-MainSyncStatus "已保存到本机 · $($remaining.Count) 项等待同步"; Request-MainSync $(if($requested){$requested}else{$worker.mode}); return }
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
        if ($main.FindName('MainSyncStatus').Text -notmatch '过期') { Sync-MainTasks $mode; return }
    }
    Open-Account -Reauthenticate
}
