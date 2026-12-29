param([string]$SmokeDirectory)

$ErrorActionPreference = 'Stop'
$script:smokeMode = [bool]$SmokeDirectory
Add-Type -AssemblyName PresentationFramework
# Shared date picker quick action, including dynamically created pickers.
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.DatePicker], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
    param($sender, $eventArgs)
    if ($eventArgs.OriginalSource -is [Windows.Controls.Button] -and $eventArgs.OriginalSource.Name -eq 'PickToday') {
        $today = [DateTime]::Today
        if (($sender.DisplayDateStart -and $today -lt $sender.DisplayDateStart) -or
            ($sender.DisplayDateEnd -and $today -gt $sender.DisplayDateEnd) -or
            $sender.BlackoutDates.Contains($today)) { return }
        $sender.DisplayDate = $today
        $sender.SelectedDate = $today
        $sender.IsDropDownOpen = $false
        $eventArgs.Handled = $true
    }
})
if (-not ('QuickEntryHotkey' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'QuickEntryHotkey.cs')
}
if (-not ('CardStacking' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'CardStacking.cs')
}

$dataDirectory = Join-Path $env:LOCALAPPDATA 'SuishenTodo'
if ($SmokeDirectory) {
    $dataDirectory = $SmokeDirectory
}
$dataFile = Join-Path $dataDirectory 'tasks.json'
$accountsFile = Join-Path $dataDirectory 'accounts.json'
$layoutFile = Join-Path $dataDirectory 'layout.json'
$startupDirectory = [Environment]::GetFolderPath('Startup')
if ($SmokeDirectory) { $startupDirectory = Join-Path $SmokeDirectory 'Startup' }
$startupLink = Join-Path $startupDirectory '随身待办.lnk'
$mutexName = 'Local\SuishenTodo-' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($SmokeDirectory) {
    $mutexName += '-Smoke'
}
$mutex = $null
if (-not $DayboardOwnsMutex) { $mutex = [Threading.Mutex]::new($false, $mutexName) }

function Read-AppResource($fileName) {
    if (Test-Path Variable:DayboardResources) {
        if (-not $DayboardResources.ContainsKey($fileName)) { throw "缺少应用资源：$fileName" }
        $DayboardResources[$fileName]
    } else {
        [IO.File]::ReadAllText((Join-Path $PSScriptRoot $fileName))
    }
}

. ([scriptblock]::Create((Read-AppResource 'CloudTasks.ps1')))
$script:updateCode = Read-AppResource 'Updates.ps1'
. ([scriptblock]::Create($script:updateCode))
. ([scriptblock]::Create((Read-AppResource 'CalendarEvents.ps1')))
. ([scriptblock]::Create((Read-AppResource 'LunarCalendar.ps1')))
. ([scriptblock]::Create((Read-AppResource 'MonitorLayouts.ps1')))
. ([scriptblock]::Create((Read-AppResource 'TaskBackup.ps1')))
. ([scriptblock]::Create((Read-AppResource 'TaskTemplates.ps1')))

function Read-Markup($fileName) {
    $source = [IO.StringReader]::new((Read-AppResource $fileName))
    $reader = [Xml.XmlReader]::Create($source)
    try {
        [Windows.Markup.XamlReader]::Load($reader)
    } finally {
        $reader.Dispose()
        $source.Dispose()
    }
}

function Open-Window($fileName) {
    $window = Read-Markup $fileName
    [void]$window.Resources.MergedDictionaries.Add((Read-Markup 'Theme.xaml'))
    if ($fileName -eq 'Mini.xaml') {
        $miniScroll=$window.FindName('MiniTaskScroll')
        if($miniScroll){$miniScroll.Add_PreviewMouseWheel({param($sender,$e)Move-TaskRowsOnWheel $sender $e})}
    }
    if ($fileName -eq 'Main.xaml') {
        $iconBytes = $DayboardIcon
        if (-not $iconBytes) { $iconBytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'Dayboard.ico')) }
        $iconStream = [IO.MemoryStream]::new([byte[]]$iconBytes)
        try {
            $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create(
                $iconStream, [Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            )
        } finally { $iconStream.Dispose() }
    }
    $window
}

function Export-WindowPreview($window, [string]$file) {
    $window.UpdateLayout()
    $visual = $window.Content
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int][Math]::Ceiling($visual.ActualWidth), [int][Math]::Ceiling($visual.ActualHeight),
        96, 96, [Windows.Media.PixelFormats]::Pbgra32
    )
    $bitmap.Render($visual)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Create($file)
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}

function Read-Tasks([string]$path = $script:dataFile) {
    if ([IO.File]::Exists($path)) {
        $document = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($document.schemaVersion -ne 1 -or $null -eq $document.tasks) {
            throw '无法读取待办数据格式。'
        }
        $document.tasks
    }
}

function Write-Json([string]$path, $document) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $temporaryFile = Join-Path ([IO.Path]::GetDirectoryName($path)) ('~' + [guid]::NewGuid().ToString('N').Substring(0, 12) + '.tmp')
    $backupFile = $temporaryFile + '.bak'
    try {
        [IO.File]::WriteAllText($temporaryFile, ($document | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) {
            [IO.File]::Replace($temporaryFile, $path, $backupFile)
        } else {
            [IO.File]::Move($temporaryFile, $path)
        }
    } finally {
        foreach ($temporaryPath in @($temporaryFile, $backupFile)) {
            try { [IO.File]::Delete($temporaryPath) } catch { Write-Verbose $_.Exception.Message }
        }
    }
}

function Get-RecentDeleted([object[]]$records, [DateTimeOffset]$now = [DateTimeOffset]::UtcNow) {
    foreach ($item in $records) {
        $stamp=[DateTimeOffset]::MinValue
        if ($item.task.id -and [DateTimeOffset]::TryParse([string]$item.deletedAt,[ref]$stamp) -and
            $stamp -gt $now.AddDays(-7) -and $stamp -le $now) { $item }
    }
}

function Save-Tasks([object[]]$items, $operation, [object[]]$lists = $script:lists,
        [object[]]$recentlyDeleted = $script:recentlyDeleted, $backupReceipt = $script:backupReceipt) {
    $recent=@(Get-RecentDeleted $recentlyDeleted)
    $history = @($script:backupHistory | Where-Object { $_ })
    if ($PSBoundParameters.ContainsKey('backupReceipt') -and $backupReceipt) {
        $history = @((@($backupReceipt) + $history) | Select-Object -First 5)
    }
    if ($script:syncState) {
        if (-not $operation -and -not $PSBoundParameters.ContainsKey('backupReceipt')) { throw '缺少待同步操作。' }
        $pending = @($script:syncState.pending)
        if ($operation) { $pending += $operation }
        $revision = if (-not $operation) { $script:syncState.revision }
        Write-MainSyncState @{ schemaVersion = 1; owner = $script:syncState.owner; tasks = $items; lists = $lists; recentlyDeleted = $recent; backupReceipt = $backupReceipt; backupHistory = $history; supportsLists = $script:supportsLists; pending = $pending; revision = $revision }
        if ($operation) { Set-MainSyncStatus "已保存到本机 · $($pending.Count) 项待上传" }
    } else {
        Write-Json $script:dataFile @{ schemaVersion = 1; tasks = $items; lists = $lists; recentlyDeleted = $recent; backupReceipt = $backupReceipt; backupHistory = $history }
    }
    $script:tasks = $items; $script:lists = $lists; $script:recentlyDeleted = $recent; $script:backupReceipt = $backupReceipt; $script:backupHistory = $history
    if ($script:syncState) { Request-MainSync }
}

function Get-PasswordHash([string]$password, [byte[]]$salt) {
    $derivation = [Security.Cryptography.Rfc2898DeriveBytes]::new(
        $password, $salt, 600000, [Security.Cryptography.HashAlgorithmName]::SHA256
    )
    try { ,($derivation.GetBytes(32)) } finally { $derivation.Dispose() }
}

function Invoke-EmailVerification([string]$action, [hashtable]$body) {
    $baseUrl = $null
    if ($script:smokeMode) {
        $baseUrl = $env:SUISHEN_SMOKE_EMAIL_URL
    } else {
        $configPath = Join-Path $dataDirectory 'email-verification.json'
        if ([IO.File]::Exists($configPath)) {
            $baseUrl = (Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json).baseUrl
        }
    }
    if (-not $baseUrl) { throw '邮箱验证服务尚未配置。已有账号可返回登录。' }
    $baseUri = $null
    if (-not [uri]::TryCreate($baseUrl, [UriKind]::Absolute, [ref]$baseUri) -or
        ($baseUri.Scheme -ne 'https' -and -not ($script:smokeMode -and $baseUri.IsLoopback -and $baseUri.Scheme -eq 'http')) -or
        $baseUri.UserInfo -or $baseUri.Query -or $baseUri.Fragment) {
        throw '邮箱验证服务地址无效，需要 HTTPS 地址。'
    }
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    }
    try {
        $endpoint = $baseUri.AbsoluteUri.TrimEnd('/') + '/v1/email/' + $action
        Invoke-RestMethod -Uri $endpoint -Method Post -ContentType 'application/json; charset=utf-8' -TimeoutSec 10 -MaximumRedirection 0 -Body ($body | ConvertTo-Json -Compress)
    } catch {
        $response = $_.Exception.Response
        if ($response) {
            switch ([int]$response.StatusCode) {
                400 {
                    if ($action -eq 'verify') { throw '验证码不正确或已失效，请确认后重试。' }
                    throw '请输入有效的邮箱地址。'
                }
                429 { throw '发送过于频繁，请稍后再试。' }
                503 { throw '验证邮件暂时无法发送，请稍后再试。' }
            }
        }
        throw '无法连接邮箱验证服务，请稍后再试。'
    }
}

function Read-LocalAccounts {
    if ([IO.File]::Exists($accountsFile)) {
        $document = Get-Content -LiteralPath $accountsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($document.schemaVersion -ne 1 -or $null -eq $document.accounts) { throw '无法读取本地账号格式。' }
        $document.accounts
    }
}

function Confirm-AccountEmail([object[]]$accounts, [string]$email, [string]$challenge, [string]$code) {
    if (-not $email -or -not $challenge -or $code -notmatch '\A[0-9]{6}\z') {
        throw '请先发送验证码并填写邮件中的 6 位数字。'
    }
    if ($accounts | Where-Object { $_.email -ieq $email }) { throw '该邮箱已绑定到此电脑上的其他账号。' }
    $verification = Invoke-EmailVerification 'verify' @{ email = $email; challengeId = $challenge; code = $code }
    if ($verification.verified -ne $true -or $verification.email -ine $email) { throw '邮箱验证未完成。' }
    [string]$verification.email
}

function New-LocalAccount([string]$username, [string]$password, $email, [object[]]$accounts) {
    $salt = [byte[]]::new(16)
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($salt) } finally { $random.Dispose() }
    $account = [pscustomobject]@{
        id = [guid]::NewGuid().ToString(); username = $username; email = $email
        salt = [Convert]::ToBase64String($salt)
        passwordHash = [Convert]::ToBase64String((Get-PasswordHash $password $salt))
    }
    Write-Json $accountsFile @{ schemaVersion = 1; accounts = @($accounts + $account) }
    $account
}

function Get-Account([string]$username, [string]$password, [bool]$register, [string]$email, [string]$challenge, [string]$code) {
    $username = $username.Trim()
    $accounts = @(Read-LocalAccounts)
    if ($register) {
        $username = $username.ToLowerInvariant()
        if ($username -notmatch '\A[a-z0-9_.-]{3,32}\z' -or $password.Length -lt 10 -or $password.Length -gt 128) {
            throw '用户名需为 3–32 位英文字母、数字或 . _ -，密码需为 10–128 位。'
        }
        if ($accounts | Where-Object { $_.username -eq $username }) { throw '这个用户名已经注册。' }
        $verifiedEmail = $null
        $email = $email.Trim()
        if ($email) { $verifiedEmail = Confirm-AccountEmail $accounts $email $challenge $code }
        $account = New-LocalAccount $username $password $verifiedEmail $accounts
    } else {
        $matchingAccounts = @(
            if ($username.Contains('@')) { $accounts | Where-Object { $_.email -ieq $username } }
            else { $accounts | Where-Object { $_.username -ieq $username } }
        )
        if ($matchingAccounts.Count -ne 1 -or $password.Length -lt 10 -or $password.Length -gt 128) {
            throw '账号或密码不正确。'
        }
        $account = $matchingAccounts[0]
        $expected = [Convert]::FromBase64String($account.passwordHash)
        $actual = Get-PasswordHash $password ([Convert]::FromBase64String($account.salt))
        $difference = $expected.Length -bxor $actual.Length
        for ($index = 0; $index -lt [Math]::Min($expected.Length, $actual.Length); $index++) {
            $difference = $difference -bor ($expected[$index] -bxor $actual[$index])
        }
        if ($difference -ne 0) { throw '账号或密码不正确。' }
    }
    $account
}

function Set-Account($account) {
    Clear-TaskUndo
    $newDataFile = Join-Path $dataDirectory 'tasks.json'
    if ($account) {
        $accountId = [guid]::Parse($account.id).ToString()
        $newDataFile = Join-Path (Join-Path $dataDirectory $accountId) 'tasks.json'
    }
    Open-TaskProfile $newDataFile
    if ($account) { Reset-McpGrantForProfile $accountId }
    $script:account = $account
    Reset-PhoneCalendar
    $script:filter = 'AllFilter'
    $script:viewOffsets=@{}
    $script:paintedView=$null
    $script:paintedScroll=$null
    $searchBox.Clear()
    $button = $main.FindName('Account')
    $button.Content = '登录'
    $button.ToolTip = $null
    if ($account) {
        $button.Content = '账号'
        $button.ToolTip = $account.username
    }
    Set-Editor $null
    if ($account) { Set-Status "已登录 $($account.username)" }
    else { Set-Status '已退出 · 本机访客清单' }
    Refresh-Views
    if ($script:syncState) { Sync-MainTasks }
    else { Set-MainSyncStatus '登录账号后自动同步' }
}

function Submit-Account($sender) {
    $window = [Windows.Window]::GetWindow($sender)
    $passwordBox = $window.FindName('Password')
    try {
        $identity = $window.FindName('Username').Text.Trim().ToLowerInvariant()
        $password = $passwordBox.Password
        $email = $window.FindName('Email').Text.Trim()
        $challenge = $window.FindName('SendCode').Tag
        $code = $window.FindName('EmailCode').Text.Trim()
        $registered = $sender.Name -eq 'Register'
        $session = $null
        try { $account = Get-Account $identity $password $registered $email $challenge $code }
        catch {
            $accounts = @(Read-LocalAccounts)
            if ($registered -or $script:smokeMode -or $identity.Contains('@') -or
                ($accounts | Where-Object { $_.username -eq $identity })) { throw }
            $session = New-CloudSession $identity $password $false
            $account = New-LocalAccount $session.username $password $null $accounts
        }
        $passwordBox.Clear()
        Set-Account $account
        if (-not $script:smokeMode) {
            try {
                if (-not $session) { $session = New-CloudSession $account.username $password $true }
                Start-MainSync $session
                Set-Status "已登录 $($account.username)"
            } catch {
                Set-Status ('已登录本机。' + $_.Exception.Message)
                Set-MainSyncStatus '云端账号未连接'
            }
        }
        $window.Close()
    } catch {
        $window.FindName('Feedback').Text = $_.Exception.Message
    }
}

function Switch-AccountMode($window) {
    $registering = $window.FindName('RegistrationFields').Visibility -ne 'Visible'
    $window.FindName('RegistrationFields').Visibility = if ($registering) { 'Visible' } else { 'Collapsed' }
    $window.FindName('Register').Visibility = $window.FindName('RegistrationFields').Visibility
    $window.FindName('Register').IsDefault = $registering
    $window.FindName('SignIn').IsDefault = -not $registering
    $window.FindName('SignIn').Visibility = if ($registering) { 'Collapsed' } else { 'Visible' }
    $identifierLabel = if ($registering) { '用户名' } else { '用户名或邮箱' }
    $window.FindName('IdentifierLabel').Text = $identifierLabel
    $identifier = $window.FindName('Username')
    $identifier.MaxLength = if ($registering) { 32 } else { 254 }
    [Windows.Automation.AutomationProperties]::SetName($identifier, $identifierLabel)
    $window.FindName('SwitchAccountMode').Content = if ($registering) { '返回登录' } else { '注册账号' }
    $window.FindName('Feedback').Text = if ($registering) { '用户名 3–32 位，密码至少 10 位。邮箱也可稍后绑定。' }
    else { '使用用户名或已验证的邮箱登录。' }
    if (-not $registering) {
        $window.FindName('Email').Clear()
        $window.FindName('SendCode').Tag = $null
        $window.FindName('EmailCode').Clear()
        $window.FindName('Password').Clear()
    }
}

function Send-RegistrationCode($sender) {
    $window = [Windows.Window]::GetWindow($sender)
    $email = $window.FindName('Email').Text.Trim()
    $feedback = $window.FindName('Feedback')
    if (-not $email) { $feedback.Text = '请输入邮箱地址。'; return }
    try {
        $result = Invoke-EmailVerification 'request' @{ email = $email }
        if ($result.challengeId -notmatch '\A[A-Za-z0-9_-]{32}\z') { throw '无法获取验证请求。' }
        $sender.Tag = $result.challengeId
        $feedback.Text = '验证码已发送，10 分钟内有效。'
        [void]$window.FindName('EmailCode').Focus()
    } catch {
        $feedback.Text = $_.Exception.Message
    }
}

function Open-Account([switch]$Reauthenticate) {
    if ($script:account -and -not $Reauthenticate) {
        $button = $main.FindName('Account')
        $button.ContextMenu.PlacementTarget = $button
        $button.ContextMenu.IsOpen = $true
        return
    }
    $window = Open-Window 'Account.xaml'
    $window.Owner = $main
    if ($Reauthenticate) {
        $window.FindName('Username').Text = $script:account.username
        $window.FindName('Username').IsReadOnly = $true
        $window.FindName('SwitchAccountMode').Visibility = 'Collapsed'
        $window.FindName('Feedback').Text = '请重新输入密码，连接同一个云端账号。'
    }
    foreach ($name in @('SignIn', 'Register')) {
        $window.FindName($name).Add_Click({ param($sender, $eventArgs) Submit-Account $sender })
    }
    $window.FindName('SwitchAccountMode').Add_Click({
        param($sender, $eventArgs)
        Switch-AccountMode ([Windows.Window]::GetWindow($sender))
    })
    $window.FindName('SendCode').Add_Click({ param($sender, $eventArgs) Send-RegistrationCode $sender })
    $window.FindName('Email').Add_TextChanged({
        param($sender, $eventArgs)
        $accountWindow = [Windows.Window]::GetWindow($sender)
        $needsCode = [bool]$sender.Text.Trim()
        $accountWindow.FindName('EmailVerificationFields').Visibility = if ($needsCode) { 'Visible' } else { 'Collapsed' }
        $accountWindow.FindName('Register').Content = if ($needsCode) { '验证并注册' } else { '注册并登录' }
        $accountWindow.FindName('SendCode').Tag = $null
        $accountWindow.FindName('EmailCode').Clear()
        if (-not $needsCode) {
            $accountWindow.FindName('Feedback').Text = '邮箱可留空，注册后可在账号菜单中绑定。'
        }
    })
    [void]$window.ShowDialog()
}

function Submit-EmailBinding($window) {
    try {
        $passwordBox = $window.FindName('Password')
        $active = Get-Account $script:account.username $passwordBox.Password $false
        if ($active.email) { throw '该账号已经绑定邮箱。' }
        $accounts = @(Read-LocalAccounts)
        $email = $window.FindName('Email').Text.Trim()
        $challenge = $window.FindName('SendCode').Tag
        $code = $window.FindName('EmailCode').Text.Trim()
        $verifiedEmail = Confirm-AccountEmail $accounts $email $challenge $code
        $record = $accounts | Where-Object { $_.id -eq $active.id } | Select-Object -First 1
        $record | Add-Member -NotePropertyName email -NotePropertyValue $verifiedEmail -Force
        Write-Json $accountsFile @{ schemaVersion = 1; accounts = $accounts }
        $script:account = $record
        $passwordBox.Clear()
        Set-Status '邮箱已绑定，可使用邮箱和密码登录。'
        $window.Close()
    } catch {
        $window.FindName('Feedback').Text = $_.Exception.Message
    }
}

function Open-EmailBinding {
    if (-not $script:account -or $script:account.email) { return }
    $window = Open-Window 'BindEmail.xaml'
    $window.Owner = $main
    $window.FindName('SendCode').Add_Click({ param($sender, $eventArgs) Send-RegistrationCode $sender })
    $window.FindName('BindEmail').Add_Click({
        param($sender, $eventArgs)
        Submit-EmailBinding ([Windows.Window]::GetWindow($sender))
    })
    [void]$window.ShowDialog()
}

function Get-DefaultLayout {
    [pscustomobject]@{
        overview = $true; pinned = $false; onDesktop = $false; opacity = 0.85; theme = 0; trayOnClose = $false
        left = $null; top = $null; width = 330; height = 248
        openCards = @(); paletteHotkey = "Ctrl+K"
        monitorProfiles = [pscustomobject]@{}
        calendar = [pscustomobject]@{ left = $null; top = $null; width = 350; height = 330 }
        search = [pscustomobject]@{ left = $null; top = $null; width = 310; height = 140 }
        note = [pscustomobject]@{ left = $null; top = $null; width = 310; height = 220 }
        memory = [pscustomobject]@{ left = $null; top = $null; width = 310; height = 158 }
        pomodoro = [pscustomobject]@{ left = $null; top = $null; width = 280; height = 195 }
        nextEvent = [pscustomobject]@{ left = $null; top = $null; width = 310; height = 150 }
    }
}

function Set-CardLayer($card) {
    $bottom = [bool]$script:layout.onDesktop
    $top = -not $bottom -and [bool]$script:layout.pinned
    $handle = [Windows.Interop.WindowInteropHelper]::new($card).Handle
    if (-not $bottom -and $handle -ne [IntPtr]::Zero) { [void][CardStacking]::TryUnhost($handle) }
    if ($card.Topmost -ne $top) { $card.Topmost = $top }
    foreach ($item in $card.FindName('CardSurface').ContextMenu.Items) {
        if ($item -isnot [Windows.Controls.MenuItem]) { continue }
        switch ($item.Tag) {
            'pin' { $item.IsChecked = $top }
            'bottom' { $item.IsChecked = $bottom }
            'normal' { $item.IsChecked = -not $bottom -and -not $top }
        }
    }
    if ($bottom -and $handle -ne [IntPtr]::Zero) {
        if (-not [CardStacking]::TryHost($handle)) { [void][CardStacking]::Lower($handle) }
    }
}

function Save-CardLayer([string]$mode) {
    $draft = $script:layout.psobject.Copy()
    $draft.pinned = $mode -eq 'pin'
    $draft.onDesktop = $mode -eq 'bottom'
    try {
        Write-Json $layoutFile $draft
        $script:layout = $draft
    } catch { Set-Status '无法保存卡片显示位置。' }
    foreach ($card in $script:cards.Values) { Set-CardLayer $card }
}

function Set-Appearance {
    $palette = @('#17604E', '#254F7B', '#823D32')
    $overviewPalette = @('#E9F3ED', '#E9F0F8', '#F8ECE7')
    $color = New-Brush $palette[[int]$script:layout.theme]
    $main.FindName('BrandMark').Background = $color
    $main.FindName('Overview').Background = New-Brush $overviewPalette[[int]$script:layout.theme]
    $main.FindName('Overview').Visibility = 'Visible'
    $main.FindName('OverviewColumn').Width = [Windows.GridLength]::new(1, 'Star')
    if (-not $script:layout.overview) {
        $main.FindName('Overview').Visibility = 'Collapsed'
        $main.FindName('OverviewColumn').Width = [Windows.GridLength]::new(0)
    }
    $main.FindName('Remaining').Foreground = $color
    $main.FindName('Completion').Foreground = $color
    $submit.Background = $color
    $cardPalette = @('#F0F8F3', '#EEF5FC', '#FCF1EB')
    $cardTint = [Windows.Media.ColorConverter]::ConvertFromString($cardPalette[[int]$script:layout.theme])
    $surfaceColor = [Windows.Media.Color]::FromArgb([byte](255 * $script:layout.opacity), $cardTint.R, $cardTint.G, $cardTint.B)
    foreach ($card in $script:cards.Values) {
        Set-CardLayer $card
        $card.FindName('CardSurface').Background = [Windows.Media.SolidColorBrush]::new($surfaceColor)
        $card.FindName('CardTitle').Foreground = $color
        $card.FindName('QuickAdd').Foreground = $color
        $card.FindName('SearchButton').Background = $color
        $card.FindName('MemoryGauge').Foreground = $color
    }
    Refresh-Views
}

function Show-LayoutEditor($window, $layout) {
    $window.FindName('ShowOverview').IsChecked = $layout.overview
    $window.FindName('CardLayer').SelectedIndex = if ($layout.onDesktop) { 1 } elseif ($layout.pinned) { 2 } else { 0 }
    $window.FindName('AutoStart').IsChecked = [IO.File]::Exists($startupLink)
    $window.FindName('CloseBehavior').SelectedIndex = [int][bool]$layout.trayOnClose
    $window.FindName('Theme').SelectedIndex = $layout.theme
    $window.FindName('OpacityLevel').Value = $layout.opacity
}

function Set-AutoStart([bool]$enabled) {
    if (-not $enabled) {
        if ([IO.File]::Exists($startupLink)) { [IO.File]::Delete($startupLink) }
        return
    }
    $target = if (Test-Path Variable:DayboardExecutable) { $DayboardExecutable }
    else { Join-Path $PSScriptRoot 'Start.cmd' }
    [void][IO.Directory]::CreateDirectory($startupDirectory)
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($startupLink)
    $shortcut.TargetPath = $target
    $shortcut.WorkingDirectory = [IO.Path]::GetDirectoryName($target)
    $shortcut.Description = '随身待办'
    $shortcut.Save()
}

function Update-AutoStartTarget {
    if ($script:smokeMode -or -not $DayboardOwnsMutex -or -not [IO.File]::Exists($startupLink)) { return }
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($startupLink)
        if ([InstanceHandoff]::IsOlderRelease($shortcut.TargetPath)) { Set-AutoStart $true }
    } catch {
        Set-Status '未能更新开机启动快捷方式。可在布局设置中重新应用。'
    }
}

function Update-McpAccessControls($dialog) {
    $toggle = $dialog.FindName('McpEnabled')
    $toggle.IsEnabled = [bool]$script:account -and [IO.File]::Exists((Cloud-SessionPath))
    $toggle.IsChecked = Test-McpAccess
    $dialog.FindName('McpAccountStatus').Text = if (-not $toggle.IsEnabled) {
        '请先在「账号」页登录随身待办。'
    } elseif ($toggle.IsChecked) {
        '已开启 · 同一账号重新登录后保留授权'
    } else {
        '已关闭 · ChatGPT 无法访问待办'
    }
}

function Update-SettingsSyncControls($window) {
    $pending = @($script:syncState.pending | Where-Object { $_ })
    $failed = @($pending | Where-Object { $_.failedStatus }).Count
    $statusControl = $main.FindName('MainSyncStatus')
    $expired = $statusControl.Text -match '过期|重新登录'
    $heading = if (-not $script:account) { '未登录 · 待办保存在本机' }
        elseif ($script:syncWorker) { '正在后台同步…' }
        elseif ($statusControl.Text) { $statusControl.Text }
        else { '尚未确认同步状态' }
    $last = if ($script:lastCloudSyncAt) { '最近成功同步 · ' + $script:lastCloudSyncAt.ToString('yyyy-MM-dd HH:mm:ss') }
        else { '最近成功同步 · 暂无本次启动记录' }
    $labels = @{ SettingsSyncHeading=$heading; SettingsSyncLast=$last;
        SettingsSyncPending=[string][Math]::Max(0,$pending.Count-$failed); SettingsSyncFailed=[string]$failed }
    foreach($key in $labels.Keys) {
        $control=$window.FindName($key)
        if ($control.Text -cne $labels[$key]) { $control.Text=$labels[$key] }
    }
    $now=$window.FindName('SettingsSyncNow')
    $now.Content = if (-not $script:account -or $expired) { '登录后同步' }
        elseif ($script:syncWorker) { '同步中…' } else { '立即同步' }
    $now.IsEnabled = -not [bool]$script:syncWorker
    $window.FindName('SettingsSyncDetails').IsEnabled = $failed -gt 0 -and -not [bool]$script:syncWorker
    $window.FindName('SettingsSyncFailed').Foreground = New-Brush $(if($failed){'#9A3C2A'}else{'#172C27'})
}

function Initialize-SettingsSyncControls($window) {
    Update-SettingsSyncControls $window
    $window.FindName('SettingsSyncNow').Add_Click({
        param($sender,$e)
        $dialog=[Windows.Window]::GetWindow($sender)
        if ($script:syncWorker) { return }
        if (-not $script:account -or $main.FindName('MainSyncStatus').Text -match '过期|重新登录' -or -not (Get-CloudSession)) {
            $dialog.Close()
            Invoke-ManualSync 'Download'
            return
        }
        Invoke-ManualSync 'Download'
        Update-SettingsSyncControls $dialog
    })
    $window.FindName('SettingsSyncDetails').Add_Click({
        param($sender,$e)
        if ($script:syncWorker) { return }
        Open-SyncFailures ([Windows.Window]::GetWindow($sender))
    })
    $timer=[Windows.Threading.DispatcherTimer]::new()
    $timer.Interval=[TimeSpan]::FromMilliseconds(600)
    $timer.Tag=$window
    $timer.Add_Tick({param($sender,$e) if($sender.Tag){Update-SettingsSyncControls $sender.Tag}})
    $window.Add_Closed({param($sender,$e)
        if($sender.FindName('SettingsSyncHeading').Tag){
            $sender.FindName('SettingsSyncHeading').Tag.Stop()
            $sender.FindName('SettingsSyncHeading').Tag.Tag=$null
            $sender.FindName('SettingsSyncHeading').Tag=$null
        }
    })
    $window.FindName('SettingsSyncHeading').Tag=$timer
    $timer.Start()
}

function Open-Preferences {
    $window = Open-Window 'Settings.xaml'
    $window.Owner = $main
    $source = [Windows.PresentationSource]::FromVisual($main)
    if ($source -and $source.CompositionTarget) {
        Add-Type -AssemblyName System.Windows.Forms
        $workArea = [Windows.Forms.Screen]::FromHandle($source.Handle).WorkingArea
        $bounds = $source.CompositionTarget.TransformFromDevice.Transform([Windows.Vector]::new($workArea.Width, $workArea.Height))
        $window.MaxHeight = $bounds.Y
        $window.MaxWidth = $bounds.X
    }
    if (Test-Path Variable:DayboardVersion) {
        $window.FindName('VersionLabel').Text = 'v' + $DayboardVersion
    }
    Show-LayoutEditor $window $script:layout
    $window.FindName('GlobalQuickHotkey').SelectedIndex = [int]$script:layout.quickHotkey
    $window.FindName('PaletteHotkey').Text = [string]$script:layout.paletteHotkey
    $window.FindName('ExportTasksBackup').Add_Click({ param($sender,$e) Export-TaskBackup ([Windows.Window]::GetWindow($sender)) })
    $window.FindName('ImportTasksBackup').Add_Click({ param($sender,$e) Import-TaskBackup ([Windows.Window]::GetWindow($sender)) })
    $window.FindName('ViewTasksBackupReceipt').Add_Click({ param($sender,$e) Show-TaskBackupReceipt ([Windows.Window]::GetWindow($sender)) })
    Update-McpAccessControls $window
    $window.FindName('McpEnabled').Add_Click({
        param($sender,$eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        try {
            Set-McpAccess ([bool]$sender.IsChecked)
            Update-McpAccessControls $dialog
        } catch {
            Update-McpAccessControls $dialog
            $dialog.FindName('McpAccountStatus').Text = '权限未更改。请确认登录后重试。'
        }
    })
    Initialize-UpdateControls $window $DayboardVersion
    Initialize-SettingsSyncControls $window
    $status = $window.FindName('SettingsAccountStatus')
    $signInButton = $window.FindName('SettingsSignIn')
    $bindEmailButton = $window.FindName('SettingsBindEmail')
    $signOutButton = $window.FindName('SettingsSignOut')
    $window.FindName('SettingsRecentlyDeleted').Add_Click({
        param($sender,$eventArgs)
        Open-RecentlyDeleted ([Windows.Window]::GetWindow($sender))
    })
    if ($script:account) {
        $status.Text = '已登录：' + $script:account.username
        $signInButton.Visibility = 'Collapsed'
        $signOutButton.Visibility = 'Visible'
        if (-not $script:account.email) { $bindEmailButton.Visibility = 'Visible' }
    } else {
        $status.Text = '未登录，待办保存在本机。'
    }
    $signInButton.Add_Click({
        param($sender,$eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        if (-not $dialog.FindName('CheckUpdate').IsEnabled) { return }
        $dialog.Close()
        Open-Account
    })
    $bindEmailButton.Add_Click({
        param($sender,$eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        if (-not $dialog.FindName('CheckUpdate').IsEnabled) { return }
        $dialog.Close()
        Open-EmailBinding
    })
    $signOutButton.Add_Click({
        param($sender,$eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        if (-not $dialog.FindName('CheckUpdate').IsEnabled) { return }
        if ([Windows.MessageBox]::Show($dialog,'退出账号后将切换到本机访客清单。继续吗？','退出账号',
            [Windows.MessageBoxButton]::YesNo) -ne 'Yes') { return }
        try { Disconnect-CloudAccount; Set-Account $null; $dialog.Close() }
        catch { Set-Status $_.Exception.Message }
    })
    $window.FindName('Reset').Add_Click({
        param($sender, $eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        Show-LayoutEditor $dialog (Get-DefaultLayout)
        $dialog.FindName('GlobalQuickHotkey').SelectedIndex = 1
        $dialog.FindName('PaletteHotkey').Text = 'Ctrl+K'
        $dialog.FindName('AutoStart').IsChecked = $false
    })
    $window.FindName('Save').Add_Click({
        param($sender, $eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        $draft = $script:layout.psobject.Copy()
        $draft.overview = [bool]$dialog.FindName('ShowOverview').IsChecked
        $draft.pinned = $dialog.FindName('CardLayer').SelectedIndex -eq 2
        $draft.onDesktop = $dialog.FindName('CardLayer').SelectedIndex -eq 1
        $draft.trayOnClose = $dialog.FindName('CloseBehavior').SelectedIndex -eq 1
        $draft.theme = $dialog.FindName('Theme').SelectedIndex
        $draft.opacity = $dialog.FindName('OpacityLevel').Value
        $draft.quickHotkey = $dialog.FindName('GlobalQuickHotkey').SelectedIndex
        try { $draft.paletteHotkey = ConvertTo-PaletteShortcut $dialog.FindName('PaletteHotkey').Text }
        catch { [void][Windows.MessageBox]::Show($dialog,$_.Exception.Message,'快捷键无效'); return }
        $previousHotkey = [int]$script:registeredQuickHotkey
        if (-not (Set-GlobalQuickHotkey $draft.quickHotkey)) {
            [void][Windows.MessageBox]::Show($dialog, '这个快捷键已被占用，请选择另一个。', '随身待办')
            return
        }
        try {
            Write-Json $layoutFile $draft
            $script:layout = $draft
            Set-Appearance
            Set-AutoStart ([bool]$dialog.FindName('AutoStart').IsChecked)
            $dialog.Close()
        } catch {
            [void](Set-GlobalQuickHotkey $previousHotkey)
            [void][Windows.MessageBox]::Show($dialog, '无法保存布局设置。', '随身待办')
        }
    })
    [void]$window.ShowDialog()
}

function Initialize-UpdateControls($window, [string]$version) {
    $check = $window.FindName('CheckUpdate')
    $open = $window.FindName('OpenUpdate')
    $label = $window.FindName('UpdateStatus')
    if (-not $version) { $check.IsEnabled = $false; return }
    $folder = Join-Path $dataDirectory 'updates'
    $code = $script:updateCode
    $state = @{engine=$null; call=$null; timer=$null; result=$null}
    $state.timer = [Windows.Threading.DispatcherTimer]::new()
    $state.timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $state.timer.Add_Tick({
        if (-not $state.call -or -not $state.call.IsCompleted) { return }
        $state.timer.Stop()
        try {
            $output = $state.engine.EndInvoke($state.call)
            if ($state.engine.Streams.Error.Count -or $output.Count -ne 1) { throw '未能完成检查。' }
            $state.result = $output[0]
            if ($state.result.state -eq 'ready') {
                $label.Text = '已下载并校验 v' + $state.result.release.version + '。打开前请保存当前编辑。'
                $open.Visibility = 'Visible'
            } else {
                $label.Text = '已是 Windows 最新正式版。'
            }
        } catch {
            $label.Text = '检查或下载失败，现用版本未更改。请稍后重试。'
        } finally {
            $state.engine.Dispose()
            $state.engine = $null
            $state.call = $null
            $check.IsEnabled = $true
        }
    }.GetNewClosure())
    $check.Add_Click({
        $check.IsEnabled = $false
        $open.Visibility = 'Collapsed'
        $label.Text = '正在检查 GitHub，有新版会自动下载。'
        try {
            $state.engine = [PowerShell]::Create()
            [void]$state.engine.AddScript({
                param($source,$installed,$destination)
                . ([scriptblock]::Create($source))
                Get-WindowsUpdate $installed $destination
            }.ToString()).AddArgument($code).AddArgument($version).AddArgument($folder)
            $state.call = $state.engine.BeginInvoke()
            $state.timer.Start()
        } catch {
            if ($state.engine) { $state.engine.Dispose(); $state.engine=$null }
            $check.IsEnabled = $true
            $label.Text = '未能启动检查，请稍后重试。'
        }
    }.GetNewClosure())
    $verifyFile = ${function:Confirm-WindowsReleaseFile}
    $open.Add_Click({
        try {
            if (-not (& $verifyFile $state.result.path $state.result.release)) {
                $open.Visibility = 'Collapsed'
                throw 'Downloaded file no longer matches'
            }
            $path = [string]$state.result.path
            $window.Close()
            Start-Process -FilePath $path
        } catch {
            [void][Windows.MessageBox]::Show('打不开新版。请重新检查更新后再试。','随身待办')
        }
    }.GetNewClosure())
    $window.Add_Closing({
        param($sender,$eventArgs)
        if ($state.engine -and -not $state.call.IsCompleted) {
            $eventArgs.Cancel = $true
            $label.Text = '正在检查或下载，请稍候。'
        }
    }.GetNewClosure())
    $window.Add_Closed({
        $state.timer.Stop()
        if ($state.engine) { $state.engine.Dispose(); $state.engine=$null }
    }.GetNewClosure())
}

function Restore-MainWindow {
    if ($script:closingMain) { return }
    $script:trayHidePending = $false
    if (-not $main.IsVisible) { $main.Show() }
    if ($main.WindowState -eq 'Minimized') { $main.WindowState = 'Normal' }
    if ($script:trayIcon) { $script:trayIcon.Visible = $false }
    [void]$main.Activate()
}

function Exit-Dayboard {
    $script:exitRequested = $true
    $main.Close()
}

function Hide-MainWindowInTray {
    $script:trayHidePending = $false
    if ($script:closingMain -or $script:exitRequested) { return }
    if (-not $script:trayIcon) {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $iconBytes = $DayboardIcon
        if (-not $iconBytes) { $iconBytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'Dayboard.ico')) }
        $iconStream = [IO.MemoryStream]::new([byte[]]$iconBytes)
        $source = [Drawing.Icon]::new($iconStream, 16, 16)
        try { $script:trayImage = $source.Clone() }
        finally { $source.Dispose(); $iconStream.Dispose() }
        $script:trayMenu = [Windows.Forms.ContextMenuStrip]::new()
        $script:trayOpenItem = $script:trayMenu.Items.Add('打开随身待办')
        $script:trayOpenItem.Add_Click({ Restore-MainWindow })
        $script:trayExitItem = $script:trayMenu.Items.Add('退出随身待办')
        $script:trayExitItem.Add_Click({ Exit-Dayboard })
        $script:trayIcon = [Windows.Forms.NotifyIcon]::new()
        $script:trayIcon.Icon = $script:trayImage
        $script:trayIcon.Text = '随身待办'
        $script:trayIcon.ContextMenuStrip = $script:trayMenu
        $script:trayIcon.Add_DoubleClick({ Restore-MainWindow })
    }
    $script:trayIcon.Visible = $true
    $main.Hide()
}

function New-Task([string]$title, $dueDate, [string]$notes = '', [int]$priority = 0) {
    $now = [DateTimeOffset]::UtcNow.ToString('o')
    [pscustomobject]@{
        id = [guid]::NewGuid().ToString()
        title = $title
        createdAt = $now
        updatedAt = $now
        completedAt = $null
        dueDate = $dueDate
        notes = $notes
        priority = $priority
        tags = @()
    }
}

function Can-UseLists { return (-not $script:syncState -or $script:supportsLists) }
function Can-UseTags { return (-not $script:syncState -or $script:supportsTags) }
function Assert-UniqueListName([string]$name,[string]$excludeId='') {
    $clean=$name.Trim()
    if (-not $clean -or $clean.Length -gt 40) { throw '清单名称须为 1–40 个字符。' }
    if (@($script:lists | Where-Object { $_.id -ne $excludeId -and [string]::Equals(([string]$_.name).Trim(),$clean,[StringComparison]::OrdinalIgnoreCase) }).Count) { throw '已有同名清单，请换一个名称。' }
    $clean
}
# Save first locally; request cloud upload only after the atomic profile write.
function Save-CustomList([string]$id,[string]$name) {
    if (-not (Can-UseLists)) { throw '云端尚未支持清单，请同步后再试。' }
    $name=Assert-UniqueListName $name $id
    if (-not $id) {
        if ($script:lists.Count -ge 100) { throw '最多 100 个自定义清单。' }
        $id=[guid]::NewGuid().ToString()
        $rows=@($script:lists)+@([pscustomobject]@{id=$id;name=$name})
        Save-Tasks $script:tasks (New-SyncOperation 'POST' '/v1/lists' @{id=$id;name=$name}) $rows
    } else {
        $current=$script:lists | Where-Object id -eq $id | Select-Object -First 1
        if (-not $current) { throw '清单已不存在。' }
        if ($name -ceq $current.name) { return $id }
        $rows=@(foreach ($list in $script:lists) { if ($list.id -eq $id) { [pscustomobject]@{id=$id;name=$name} } else { $list } })
        $failed=@($script:syncState.pending | Where-Object {
            $_.failedStatus -eq 409 -and (($_.method -eq 'POST' -and $_.path -eq '/v1/lists' -and $_.body.id -eq $id) -or
                ($_.method -eq 'PATCH' -and $_.path -eq ('/v1/lists/'+$id)))
        })
        if ($failed.Count -and $script:syncState) {
            # Resolve a rejected creation/update without changing its stable ID.
            $first=$failed[0]
            $pending=@(foreach($op in $script:syncState.pending) {
                if ([object]::ReferenceEquals($op,$first)) {
                    $body=@{name=$name}; if ($op.method -eq 'POST') { $body.id=$id }
                    New-SyncOperation $op.method $op.path $body
                } elseif ($op.method -eq 'PATCH' -and $op.path -eq ('/v1/lists/'+$id)) { continue } else { $op }
            })
            Write-MainSyncState @{schemaVersion=1;owner=$script:syncState.owner;tasks=$script:tasks;lists=$rows;supportsLists=$script:supportsLists;pending=$pending;revision=$null}
            $script:lists=$rows
            Set-MainSyncStatus "已保存到本机 · $($pending.Count) 项待上传"
            Request-MainSync
        } else { Save-Tasks $script:tasks (New-SyncOperation 'PATCH' ('/v1/lists/'+$id) @{name=$name}) $rows }
    }
    $id
}
function Remove-CustomList([string]$id) {
    if (-not ($script:lists | Where-Object id -eq $id)) { throw '清单已不存在。' }
    if (@($script:syncState.pending | Where-Object { $_.failedStatus -and (($_.path -eq '/v1/lists' -and $_.body.id -eq $id) -or $_.path -eq ('/v1/lists/'+$id)) }).Count) { throw '此清单有未处理的同步冲突，请先重命名。' }
    $rows=@($script:lists | Where-Object id -ne $id)
    $tasks=@(foreach($task in $script:tasks) {
        if ($task.listId -eq $id) {
            $copy=$task.PSObject.Copy()
            $copy | Add-Member -NotePropertyName listId -NotePropertyValue $null -Force
            $copy.updatedAt=[DateTimeOffset]::UtcNow.ToString('o')
            $copy
        } else { $task }
    })
    Save-Tasks $tasks (New-SyncOperation 'DELETE' ('/v1/lists/'+$id) @{}) $rows
}
function Open-CustomListManager($owner) {
    if (-not (Can-UseLists)) { Set-Status '云端尚未支持自定义清单，请同步后再试。';return }
    $markup=@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="管理自定义清单" Width="480" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" FontFamily="Microsoft YaHei UI" Background="#F5F7F6" Foreground="#172C27" ShowInTaskbar="False">
 <Grid Background="#F5F7F6"><StackPanel Margin="24">
  <TextBlock Text="自定义清单" Style="{DynamicResource DialogTitle}" Margin="0,0,0,5"/>
  <TextBlock Text="按工作、生活或项目整理待办。删除清单不会删除任何待办。" FontSize="12" Foreground="#536B60" TextWrapping="Wrap" Margin="0,0,0,17"/>
  <TextBlock Text="新建清单" Style="{DynamicResource DialogLabel}" Margin="0,0,0,6"/>
  <Grid Margin="0,0,0,18"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
   <TextBox x:Name="NameInput" Style="{DynamicResource ListManagerInput}" MaxLength="40" Height="38" AutomationProperties.Name="新清单名称" ToolTip="输入清单名称，最多40个字符"/>
   <Button Grid.Column="1" x:Name="Create" Content="新建清单" Style="{DynamicResource PrimaryButton}" Margin="8,0,0,0" IsDefault="True"/>
  </Grid>
  <DockPanel Margin="0,0,0,8">
   <TextBlock x:Name="Count" DockPanel.Dock="Right" Foreground="#536B60" FontSize="12" VerticalAlignment="Center"/>
   <TextBlock Text="我的清单" Style="{DynamicResource DialogLabel}"/>
  </DockPanel>
  <Border Background="#FFFFFF" BorderBrush="#DCE7DF" BorderThickness="1" CornerRadius="10" Padding="7">
   <Grid Height="190">
    <ListBox x:Name="Lists" Style="{DynamicResource DialogList}" ItemContainerStyle="{DynamicResource DialogListChoice}" AutomationProperties.Name="我的清单">
     <ListBox.ItemTemplate><DataTemplate>
      <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="28"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
       <TextBlock Text="&#xE8FD;" FontFamily="Segoe MDL2 Assets" Foreground="#3F8068" FontSize="14" VerticalAlignment="Center"/>
       <TextBlock Grid.Column="1" Text="{Binding name}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" ToolTip="{Binding name}"/>
       <TextBlock Grid.Column="2" Text="{Binding summary}" Foreground="#536B60" FontSize="11" Margin="8,0,0,0" VerticalAlignment="Center"/>
      </Grid>
     </DataTemplate></ListBox.ItemTemplate>
    </ListBox>
    <TextBlock x:Name="Empty" Text="还没有自定义清单。先在上方创建一个吧。" Foreground="#536B60" TextAlignment="Center" TextWrapping="Wrap" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
   </Grid>
  </Border>
  <StackPanel x:Name="SelectedActions" Margin="0,14,0,0" Visibility="Collapsed">
   <TextBlock Text="重命名所选清单" Style="{DynamicResource DialogLabel}" Margin="0,0,0,6"/>
   <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <TextBox x:Name="RenameInput" Style="{DynamicResource ListManagerInput}" MaxLength="40" Height="34" AutomationProperties.Name="所选清单新名称"/>
    <Button Grid.Column="1" x:Name="Rename" Content="保存名称" Margin="8,0,0,0"/>
   </Grid>
   <Button x:Name="Remove" Content="删除所选清单…" Foreground="#A4293E" Background="Transparent" HorizontalAlignment="Left" Margin="0,5,0,0"/>
  </StackPanel>
  <TextBlock x:Name="Hint" Foreground="#A4293E" TextWrapping="Wrap" Margin="0,8,0,0" AutomationProperties.LiveSetting="Polite"/>
  <Border BorderBrush="#DCE7DF" BorderThickness="0,1,0,0" Padding="0,12,0,0" Margin="0,10,0,0">
   <Button x:Name="Close" Content="完成" HorizontalAlignment="Right" MinWidth="80" IsCancel="True"/>
  </Border>
 </StackPanel></Grid>
</Window>
"@
    $dialog=[Windows.Markup.XamlReader]::Parse($markup)
    [void]$dialog.Resources.MergedDictionaries.Add((Read-Markup 'Theme.xaml'))
    $dialog.Owner=$owner
    $listBox=$dialog.FindName('Lists')
    $refresh={
        param($view,[string]$id)
        $box=$view.FindName('Lists')
        $counts=@{}
        foreach($task in $script:tasks){if($task.archivedAt){continue};$key=[string]$task.listId;if($key){$counts[$key]=1+[int]$counts[$key]}}
        $box.ItemsSource=@(foreach($list in ($script:lists | Sort-Object name)){
            [pscustomobject]@{id=$list.id;name=$list.name;summary=("{0} 项" -f [int]$counts[[string]$list.id])}
        })
        $view.FindName('Count').Text=("{0} 个清单" -f $box.Items.Count)
        $view.FindName('Empty').Visibility=if($box.Items.Count){'Collapsed'}else{'Visible'}
        if($id){$box.SelectedItem=$box.Items | Where-Object id -eq $id | Select-Object -First 1}
    }
    $dialog.Tag=$refresh
    $listBox.Add_SelectionChanged({
        param($sender,$e)
        $view=[Windows.Window]::GetWindow($sender)
        $selected=$sender.SelectedItem
        $view.FindName('SelectedActions').Visibility=if($selected){'Visible'}else{'Collapsed'}
        $view.FindName('RenameInput').Text=if($selected){$selected.name}else{''}
    })
    & $refresh $dialog ''
    $handler={
        param($sender,$e)
        $view=[Windows.Window]::GetWindow($sender)
        $box=$view.FindName('Lists');$input=$view.FindName('NameInput');$hint=$view.FindName('Hint')
        try {
            $id=''
            if($sender.Name -ne 'Create'){
                if(-not $box.SelectedItem){throw '请先选择一个清单。'}
                $id=$box.SelectedItem.id
            }
            if($sender.Name -eq 'Remove'){
                $name=$box.SelectedItem.name
                if([Windows.MessageBox]::Show($view,"删除「$name」？其中的待办将全部保留，归为未分类。",'确认删除','YesNo','Question','No') -ne 'Yes'){return}
                Remove-CustomList $id; $id=''
            } elseif($sender.Name -eq 'Create') {
                $id=Save-CustomList '' $input.Text
                $input.Clear()
            } else { $id=Save-CustomList $id $view.FindName('RenameInput').Text }
            & $view.Tag $view $id
            $hint.Foreground=New-Brush '#17604E'
            $hint.Text='清单已保存到本机。'; Refresh-Views
        } catch { $hint.Foreground=New-Brush '#A4293E'; $hint.Text=$_.Exception.Message }
    }
    foreach($key in @('Create','Rename','Remove')){$dialog.FindName($key).Add_Click($handler)}
    $dialog.FindName('Close').Add_Click({param($sender,$e) [Windows.Window]::GetWindow($sender).Close()})
    $dialog.Add_ContentRendered({param($sender,$e) [void]$sender.FindName('NameInput').Focus()})
    [void]$dialog.ShowDialog()
}
function Set-ListControls {
    $choices = @([pscustomobject]@{ id = ''; name = '未分类' }) + @($script:lists | Sort-Object name)
    $editorList = $main.FindName('TaskList')
    $key = ConvertTo-Json -InputObject $choices -Compress
    if ($key -cne $script:listControlKey) {
        $selected = [string]$editorList.SelectedValue
        $editorList.ItemsSource = $choices
        $editorList.SelectedValue = $selected
        if ($editorList.SelectedIndex -lt 0) { $editorList.SelectedIndex = 0 }
        $script:listControlKey = $key
    }
    $can = Can-UseLists
    $editorList.IsEnabled = $can
    $main.FindName('TaskRepeat').IsEnabled = $can
    $repeatControl=$main.FindName('TaskRepeat')
    $repeatControl.Items[4].IsEnabled= -not $script:syncState -or $script:supportsRepeatWorkdays -or $repeatControl.SelectedIndex -eq 4
    $main.FindName('ManageLists').IsEnabled=$can
    $tagInput=$main.FindName('TaskTags')
    $tagInput.IsEnabled=Can-UseTags
}

function Get-NextMonday([datetime]$today) {
    $offset = (8 - [int]$today.DayOfWeek) % 7
    if ($offset -eq 0) { $offset = 7 }
    $today.Date.AddDays($offset)
}

function Find-Task([string]$id) {
    $script:tasks | Where-Object { $_.id -eq $id } | Select-Object -First 1
}

function Add-Task([string]$title, $dueDate, [string]$notes = '', [int]$priority = 0, $listId = $null, [string]$repeat = 'none', [string[]]$tags = @(), [bool]$repeatWorkdays = $false) {
    $tags=@(Get-TaskTags $tags)
    $item = New-Task $title $dueDate $notes $priority
    $item | Add-Member -NotePropertyName listId -NotePropertyValue $listId
    $item | Add-Member -NotePropertyName repeat -NotePropertyValue $repeat
    if ($repeatWorkdays -and $repeat -ne 'daily') { throw '工作日重复仅适用于每日重复。' }
    $item | Add-Member -NotePropertyName repeatWorkdays -NotePropertyValue $repeatWorkdays
    $item | Add-Member -NotePropertyName repeatAnchor -NotePropertyValue $(if ($repeat -eq 'monthly' -and $dueDate) { ([datetime]$dueDate).Day })
    $item | Add-Member -NotePropertyName tags -NotePropertyValue $tags -Force
    $body = @{ id = $item.id; title = $item.title; dueDate = $item.dueDate; notes = $item.notes; priority = $item.priority }
    if ($listId) { $body.listId = $listId }
    if ($tags.Count) { $body.tags=$tags }
    if ($repeat -and $repeat -ne 'none') { $body.repeat = $repeat }
    if ($repeatWorkdays) { $body.repeatWorkdays=$true }
    if ($item.repeatAnchor -and $script:supportsRepeatWorkdays) { $body.repeatAnchor=$item.repeatAnchor }
    $op = New-SyncOperation 'POST' '/v1/tasks' $body
    Save-Tasks (@($item) + $script:tasks) $op
}

function Read-TaskDueDate($task) {
    $date = [DateTime]::MinValue
    if ($task.dueDate -and [DateTime]::TryParseExact(
        [string]$task.dueDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None, [ref]$date
    )) { $date }
}

function Update-Task($task, [string]$title, $completedAt, $dueDate = $task.dueDate, [string]$notes = $task.notes, [int]$priority = $task.priority, $listId = $task.listId, [string]$repeat = [string]$task.repeat, [string[]]$tags = @($task.tags), [bool]$repeatWorkdays = [bool]$task.repeatWorkdays) {
    $tags=@(Get-TaskTags $tags)
    if (-not $repeat) { $repeat = 'none' }
    if ($repeat -ne 'none' -and -not $dueDate) { throw '重复待办需要到期日期。' }
    if ($repeat -ne 'daily') { $repeatWorkdays=$false }
    $anchor = if ($repeat -eq 'monthly' -and $dueDate) {
        if ($task.repeat -eq 'monthly' -and $task.dueDate -eq $dueDate -and $task.repeatAnchor -ge 1 -and $task.repeatAnchor -le 31) { [int]$task.repeatAnchor }
        else { ([datetime]$dueDate).Day }
    }
    $changes = @{}
    if ($repeatWorkdays -ne [bool]$task.repeatWorkdays -and $repeat -eq 'daily') { $changes.repeatWorkdays=$repeatWorkdays }
    if ($anchor -and $script:supportsRepeatWorkdays -and ($task.repeat -ne $repeat -or $task.dueDate -ne $dueDate)) { $changes.repeatAnchor=$anchor }
    if ([string]$task.listId -ne [string]$listId) { $changes.listId = $listId }
    if ($repeat -ne $(if ($task.repeat) { $task.repeat } else { 'none' })) { $changes.repeat = $repeat }
    if ($task.title -cne $title) { $changes.title = $title }
    if ($task.dueDate -ne $dueDate) { $changes.dueDate = $dueDate }
    if ([string]$task.notes -cne $notes) { $changes.notes = $notes }
    if ([int]$task.priority -ne $priority) { $changes.priority = $priority }
    if ([bool]$task.completedAt -ne [bool]$completedAt) { $changes.completed = [bool]$completedAt }
    if ((Get-TaskTagKey $task.tags) -cne (Get-TaskTagKey $tags)) { $changes.tags=$tags }
    if ($changes.Count -eq 0) { return }
    $basis = @{}
    if ($changes.ContainsKey('dueDate')) { $basis.dueDate = $task.dueDate }
    if ($changes.ContainsKey('notes')) { $basis.notes = [string]$task.notes }
    if ($basis.Count) { $changes.base = $basis }
    $replacement = [pscustomobject]@{
        id = $task.id
        title = $title
        createdAt = $task.createdAt
        updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
        completedAt = $completedAt
        dueDate = $dueDate
        notes = $notes
        priority = $priority
    }
    $replacement | Add-Member -NotePropertyName listId -NotePropertyValue $listId
    $replacement | Add-Member -NotePropertyName repeat -NotePropertyValue $repeat
    $replacement | Add-Member -NotePropertyName tags -NotePropertyValue $tags -Force
    $replacement | Add-Member -NotePropertyName repeatWorkdays -NotePropertyValue $repeatWorkdays
    $replacement | Add-Member -NotePropertyName repeatAnchor -NotePropertyValue $anchor
    $replacement | Add-Member -NotePropertyName archivedAt -NotePropertyValue $(if ($completedAt) { $task.archivedAt })
    $changed = @(
        foreach ($item in $script:tasks) {
            if ($item.id -eq $task.id) { $replacement } else { $item }
        }
    )
    if (-not $script:syncState -and $completedAt -and -not $task.completedAt -and $repeat -ne 'none') {
        $existing = $changed | Where-Object { $_.repeatSource -eq $task.id } | Select-Object -First 1
        if (-not $existing) {
            $base = [datetime]::ParseExact($dueDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            $next = switch ($repeat) {
                'daily' {
                    $nextDay=$base.AddDays(1)
                    if ($repeatWorkdays) { while ($nextDay.DayOfWeek -in @('Saturday','Sunday')) { $nextDay=$nextDay.AddDays(1) } }
                    $nextDay
                }
                'weekly' { $base.AddDays(7) }
                'monthly' {
                    $month=$base.AddDays(1-$base.Day).AddMonths(1)
                    $month.AddDays([Math]::Min([int]$anchor,[datetime]::DaysInMonth($month.Year,$month.Month))-1)
                }
            }
            $follow = New-Task $title ($next.ToString('yyyy-MM-dd')) $notes $priority
            $follow | Add-Member -NotePropertyName listId -NotePropertyValue $listId
            $follow | Add-Member -NotePropertyName tags -NotePropertyValue $tags -Force
            $follow | Add-Member -NotePropertyName repeat -NotePropertyValue $repeat
            $follow | Add-Member -NotePropertyName repeatWorkdays -NotePropertyValue $repeatWorkdays
            $follow | Add-Member -NotePropertyName repeatAnchor -NotePropertyValue $anchor
            $follow | Add-Member -NotePropertyName repeatSource -NotePropertyValue $task.id
            $changed = @($follow) + $changed
        }
    }
    if ($task.repeatSource) { $replacement | Add-Member -NotePropertyName repeatSource -NotePropertyValue $task.repeatSource }
    Save-Tasks $changed (New-SyncOperation 'PATCH' ('/v1/tasks/' + $task.id) $changes)
}

function Get-BulkRescheduleTasks([string[]]$ids, [string]$target) {
    foreach ($task in $script:tasks) {
        if ($task.id -in $ids -and -not $task.completedAt -and $task.dueDate -ne $target) { $task }
    }
}

function Set-BulkReschedule([string[]]$ids, [datetime]$date) {
    $target=$date.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    $orders=@(Get-BulkRescheduleTasks $ids $target)
    if (-not $orders.Count) { return 0 }
    $changed=@{}
    $stamp=[DateTimeOffset]::UtcNow.ToString('o')
    $ops=@(foreach ($task in $orders) {
        $item=$task.PSObject.Copy()
        $item | Add-Member -NotePropertyName dueDate -NotePropertyValue $target -Force
        if ($item.repeat -eq 'monthly') { $item | Add-Member -NotePropertyName repeatAnchor -NotePropertyValue $date.Day -Force }
        $item | Add-Member -NotePropertyName updatedAt -NotePropertyValue $stamp -Force
        $changed[[string]$task.id]=$item
        New-SyncOperation 'PATCH' ('/v1/tasks/'+$task.id) @{dueDate=$target; base=@{dueDate=$task.dueDate}}
    })
    $items=@(foreach ($task in $script:tasks) { if ($changed.ContainsKey([string]$task.id)) { $changed[[string]$task.id] } else { $task } })
    Save-Tasks $items $ops
    $orders.Count
}

function Set-TaskArchive([string[]]$ids,[bool]$archived) {
    if ($script:syncState -and -not $script:supportsArchive) { throw '当前服务暂不支持归档，请先完成同步。' }
    $changes=@{}
    $stamp=[DateTimeOffset]::UtcNow.ToString('o')
    $ops=@(foreach($task in $script:tasks) {
        if ($task.id -notin $ids -or -not $task.completedAt -or [bool]$task.archivedAt -eq $archived) {continue}
        $copy=$task.PSObject.Copy()
        $copy | Add-Member -NotePropertyName archivedAt -NotePropertyValue $(if($archived){$stamp}) -Force
        $copy | Add-Member -NotePropertyName updatedAt -NotePropertyValue $stamp -Force
        $changes[[string]$task.id]=$copy
        New-SyncOperation 'PATCH' ('/v1/tasks/'+$task.id) @{archived=$archived}
    })
    if (-not $changes.Count) {return 0}
    $items=@(foreach($task in $script:tasks) { if($changes.ContainsKey([string]$task.id)){$changes[[string]$task.id]}else{$task} })
    Save-Tasks $items $ops
    $changes.Count
}

function Get-ArchiveMonth($task) {
    try { ([DateTimeOffset]::Parse([string]$task.completedAt)).ToLocalTime().ToString('yyyy-MM') } catch { '' }
}

function Refresh-ArchiveDialog($window,[switch]$KeepMonths) {
    $mode=$window.FindName('ArchiveMode');$month=$window.FindName('ArchiveMonth');$list=$window.FindName('ArchiveRows')
    $archived=$mode.SelectedIndex -eq 1
    $tasks=@($script:tasks | Where-Object { $_.completedAt -and [bool]$_.archivedAt -eq $archived })
    $selected=[string]$month.SelectedItem
    if (-not $KeepMonths) {
        $window.Tag.refreshing=$true
        $month.ItemsSource=@($tasks | ForEach-Object {Get-ArchiveMonth $_} | Where-Object {$_} | Sort-Object -Descending -Unique)
        $month.SelectedIndex=if ($selected -and $selected -in $month.ItemsSource) {[Array]::IndexOf([object[]]$month.ItemsSource,$selected)}elseif($month.Items.Count){0}else{-1}
        $window.Tag.refreshing=$false
    }
    $list.ItemsSource=@($tasks | Where-Object { (Get-ArchiveMonth $_) -eq [string]$month.SelectedItem } | Sort-Object completedAt -Descending)
    $window.FindName('ArchiveSummary').Text="本月 $($list.Items.Count) 项 · 归档不会删除待办"
    $window.FindName('ArchiveSelected').Content=if ($archived) {'恢复选中'}else{'归档选中'}
    $window.FindName('ArchiveAll').Content=if ($archived) {'恢复本月'}else{'归档本月'}
    $window.FindName('ArchiveSelected').IsEnabled=$list.SelectedItems.Count -gt 0
    $window.FindName('ArchiveAll').IsEnabled=$list.Items.Count -gt 0
}

function Open-TaskArchive($owner) {
    if($script:syncState -and -not $script:supportsArchive){Set-Status '归档需要新版同步服务，请先完成同步。';return}
    $markup=@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="待办归档" Width="620" Height="480" MinWidth="500" MinHeight="360" WindowStartupLocation="CenterOwner" Background="#F6F9F6" FontFamily="Microsoft YaHei UI">
<Grid Margin="20"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
<StackPanel Orientation="Horizontal"><ComboBox x:Name="ArchiveMode" Width="135" SelectedIndex="0" Margin="0,0,12,0"><ComboBoxItem Content="未归档"/><ComboBoxItem Content="已归档"/></ComboBox><ComboBox x:Name="ArchiveMonth" Width="130"/></StackPanel>
<TextBlock Grid.Row="1" x:Name="ArchiveSummary" Margin="0,12,0,12" Foreground="#536B60"/>
<ListBox Grid.Row="2" x:Name="ArchiveRows" SelectionMode="Extended" VirtualizingStackPanel.IsVirtualizing="True" VirtualizingStackPanel.VirtualizationMode="Recycling" ScrollViewer.CanContentScroll="True">
<ListBox.ItemTemplate><DataTemplate><StackPanel Margin="4,6"><TextBlock Text="{Binding title}" FontSize="15" TextWrapping="Wrap"/><TextBlock Text="{Binding dueDate}" Foreground="#586F65" FontSize="12"/></StackPanel></DataTemplate></ListBox.ItemTemplate></ListBox>
<StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0"><Button x:Name="ArchiveSelected" Content="归档选中" Padding="14,7" Margin="0,0,8,0"/><Button x:Name="ArchiveAll" Content="归档本月" Padding="14,7" Margin="0,0,8,0"/><Button x:Name="ArchiveClose" Content="关闭" Padding="14,7"/></StackPanel>
</Grid></Window>
"@
    $window=[Windows.Markup.XamlReader]::Parse($markup);$window.Owner=$owner;$window.Tag=@{refreshing=$false}
    $window.FindName('ArchiveMode').Tag=$window
    $window.FindName('ArchiveMode').Add_SelectionChanged({param($sender,$e) if(-not $sender.Tag.Tag.refreshing){Refresh-ArchiveDialog $sender.Tag}})
    $window.FindName('ArchiveMonth').Tag=$window
    $window.FindName('ArchiveMonth').Add_SelectionChanged({param($sender,$e) if(-not $sender.Tag.Tag.refreshing){Refresh-ArchiveDialog $sender.Tag -KeepMonths}})
    $window.FindName('ArchiveRows').Tag=$window
    $window.FindName('ArchiveRows').Add_SelectionChanged({param($sender,$e) $sender.Tag.FindName('ArchiveSelected').IsEnabled=$sender.SelectedItems.Count -gt 0})
    foreach($name in @('ArchiveSelected','ArchiveAll')){
        $button=$window.FindName($name);$button.Tag=$window
        $button.Add_Click({param($sender,$e)
            $window=$sender.Tag;$list=$window.FindName('ArchiveRows')
            $ids=@(if($sender.Name -eq 'ArchiveAll'){$list.Items | ForEach-Object id}else{$list.SelectedItems | ForEach-Object id})
            if(-not $ids.Count){return}
            $archived=$window.FindName('ArchiveMode').SelectedIndex -eq 0
            try {
                $count=Set-TaskArchive $ids $archived
                if($count){Refresh-Views;Set-Status "已处理 $count 项归档记录"}
                Refresh-ArchiveDialog $window
            } catch {[void][Windows.MessageBox]::Show($window,$_.Exception.Message,'归档未完成')}
        })
    }
    $window.FindName('ArchiveClose').Tag=$window
    $window.FindName('ArchiveClose').Add_Click({param($sender,$e)$sender.Tag.Close()})
    Refresh-ArchiveDialog $window
    [void]$window.ShowDialog()
}

function Move-TaskToRecentlyDeleted([string]$id) {
    $task=Find-Task $id
    if (-not $task) { return $false }
    $recent=@($script:recentlyDeleted | Where-Object { $_.task.id -ne $id })
    $recent+=@{ task=$task; deletedAt=[DateTimeOffset]::UtcNow.ToString('o') }
    Save-Tasks @($script:tasks | Where-Object id -ne $id) (New-SyncOperation 'DELETE' ('/v1/tasks/'+$id) @{}) -recentlyDeleted $recent
    return $true
}

function Restore-RecentlyDeletedTask([string]$id) {
    $entry=Get-RecentDeleted $script:recentlyDeleted | Where-Object { $_.task.id -eq $id } | Select-Object -First 1
    if (-not $entry -or (Find-Task $id)) { return $false }
    $recent=@($script:recentlyDeleted | Where-Object { $_.task.id -ne $id })
    Save-Tasks @(@($entry.task) + $script:tasks) (New-SyncOperation 'POST' ('/v1/tasks/'+$id+'/restore') @{}) -recentlyDeleted $recent
    return $true
}

function New-TaskBatchDialog([string]$title, [string]$description, [object[]]$rows, [bool]$multiple, $owner) {
    [xml]$markup=@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
  xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="$title" Width="470" Height="440"
  MinWidth="360" MinHeight="270" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
  FontFamily="Microsoft YaHei UI" Background="#F5F9F5">
  <DockPanel Margin="16">
    <TextBlock x:Name="Description" DockPanel.Dock="Top" TextWrapping="Wrap" Margin="0,0,0,10"/>
    <StackPanel x:Name="Actions" DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0"/>
    <ListBox x:Name="Choices" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
  </DockPanel>
</Window>
"@
    $window=[Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($markup))
    $window.Owner=$owner
    $window.FindName('Description').Text=$description
    $list=$window.FindName('Choices')
    if ($multiple) { $list.SelectionMode='Multiple' }
    foreach ($row in $rows) {
        $item=[Windows.Controls.ListBoxItem]::new()
        $item.Tag=$row.id
        $item.Content=$row.label
        $item.ToolTip=$row.label
        [void]$list.Items.Add($item)
    }
    $window
}

function Add-TaskBatchButton($window,[string]$label,[string]$choice) {
    $button=[Windows.Controls.Button]::new()
    $button.Content=$label; $button.Tag=$choice
    $button.Margin=[Windows.Thickness]::new(0,0,8,0)
    $button.Padding=[Windows.Thickness]::new(10,4,10,4)
    [void]$window.FindName('Actions').Children.Add($button)
    $button
}

function Open-BulkReschedule {
    $rows=@(foreach ($task in $script:tasks) {
        if (-not $task.completedAt) {
            $due = if ($task.dueDate) { [string]$task.dueDate } else { '未设日期' }
            [Tuple[string,string,string]]::new([string]$task.id, [string]$task.title, $due)
        }
    })
    $dialog = Open-Window 'BulkReschedule.xaml'
    $dialog.Owner = $main
    $choices = $dialog.FindName('Choices')
    $choices.ItemsSource = $rows
    if (-not $rows.Count) { $dialog.FindName('Description').Text = '暂无待完成的事项可改期。' }
    $dialog.FindName('Tomorrow').ToolTip = [datetime]::Today.AddDays(1).ToString('yyyy-MM-dd')
    $dialog.FindName('NextMonday').ToolTip = (Get-NextMonday ([datetime]::Today)).ToString('yyyy-MM-dd')
    $choices.Add_SelectionChanged({
        param($sender, $eventArgs)
        $window = [Windows.Window]::GetWindow($sender)
        $count = $sender.SelectedItems.Count
        $window.FindName('SelectedSummary').Text = "已选 $count 项"
        $window.FindName('Tomorrow').IsEnabled = $count -gt 0
        $window.FindName('NextMonday').IsEnabled = $count -gt 0
        $window.FindName('Description').Text = '勾选要改期的待办，再选择新的到期日。'
    })
    foreach ($buttonName in @('Tomorrow','NextMonday')) {
        $button = $dialog.FindName($buttonName)
        $button.Add_Click({
            param($sender,$eventArgs)
            $window=[Windows.Window]::GetWindow($sender)
            $ids=@($window.FindName('Choices').SelectedItems | ForEach-Object Item1)
            $date=if ($sender.Tag -eq 'tomorrow') { [datetime]::Today.AddDays(1) } else { Get-NextMonday ([datetime]::Today) }
            $count=@(Get-BulkRescheduleTasks $ids ($date.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture))).Count
            if (-not $count) { $window.FindName('Description').Text='请选择需要更改日期的待办。'; return }
            if ([Windows.MessageBox]::Show($window,"将 $count 项待办改到 $($date.ToString('yyyy-MM-dd'))？",'批量改期','YesNo','Question') -ne 'Yes') { return }
            try {
                $changed=Set-BulkReschedule $ids $date
                if ($script:editingId -in $ids) { Set-Editor $null }
                Refresh-Views
                Set-Status "已改期 $changed 项待办。"
                $window.Close()
            } catch { $window.FindName('Description').Text='无法保存改期，请重试。' }
        })
    }
    [void]$dialog.ShowDialog()
}

function Open-RecentlyDeleted($owner) {
    $rows=@(Get-RecentDeleted $script:recentlyDeleted | Sort-Object deletedAt -Descending | ForEach-Object {
        if (-not (Find-Task $_.task.id)) { @{id=$_.task.id;label=([string]$_.task.title+' · '+[DateTimeOffset]::Parse($_.deletedAt).LocalDateTime.ToString('M月d日 HH:mm'))} }
    })
    $text='只列出当前账号在这台电脑删除的待办，保留 7 天。不显示手机删除历史。'
    if (-not $rows.Count) { $text+=' 暂无可恢复的待办。' }
    $dialog=New-TaskBatchDialog '最近删除' $text $rows $false $owner
    $restore=Add-TaskBatchButton $dialog '恢复选中待办' 'restore'
    $restore.IsEnabled=[bool]$rows.Count
    $restore.Add_Click({
        param($sender,$eventArgs)
        $window=[Windows.Window]::GetWindow($sender)
        $list=$window.FindName('Choices')
        $chosen=$list.SelectedItem
        if (-not $chosen) { return }
        try {
            if (Restore-RecentlyDeletedTask $chosen.Tag) {
                $list.Items.Remove($chosen)
                if (-not $list.Items.Count) { $sender.IsEnabled=$false }
                Refresh-Views
                Set-Status '已在本机恢复待办。'
            } else { $window.FindName('Description').Text='该待办已恢复或超过 7 天。' }
        } catch { $window.FindName('Description').Text='无法保存恢复操作，请重试。' }
    })
    [void]$dialog.ShowDialog()
}

function Get-FailedTaskOperation($op) {
    if ($op.method -eq 'POST' -and $op.path -eq '/v1/tasks') { return [string]$op.body.id }
    if ($op.method -eq 'PATCH' -and $op.path -match '^/v1/tasks/([^/]+)$') {
        $names = if ($op.body -is [Collections.IDictionary]) { @($op.body.Keys) } else { @($op.body.PSObject.Properties.Name) }
        if ($names.Count -ne 1 -or $names[0] -ne 'completed') { return $Matches[1] }
    }
}

function Test-FailedTaskListMissing($op) {
    if (-not (Get-FailedTaskOperation $op) -or -not $op.body.listId) { return $false }
    $listId = [string]$op.body.listId
    return $op.failedField -eq 'missing-list' -or ($script:supportsLists -and $listId -notin @($script:lists | ForEach-Object { $_.id }))
}

function Get-FailedTaskFieldName([string]$field) {
    switch ($field) {
        'title' { '标题' }
        'notes' { '备注' }
        'dueDate' { '到期日期' }
        'priority' { '优先级' }
        'repeat' { '重复频率' }
        'repeatWorkdays' { '工作日重复' }
        'repeatAnchor' { '每月重复日期' }
        'archived' { '归档状态' }
        'tags' { '标签' }
        { $_ -in @('missing-list','listId') } { '所属清单' }
    }
}

function Focus-FailedTaskField([string]$field) {
    $control = switch ($field) {
        'title' { $inputBox }
        'notes' { $notesInput }
        'dueDate' { $dateInput }
        'priority' { $priorityInput }
        { $_ -in @('repeat','repeatWorkdays','repeatAnchor') } { $main.FindName('TaskRepeat') }
        'tags' { $main.FindName('TaskTags') }
        { $_ -in @('missing-list','listId') } { $main.FindName('TaskList') }
    }
    if ($control) {
        if ($field -ne 'title') { $main.FindName('TaskDetails').Visibility = 'Visible' }
        [void]$control.Focus()
        if ($control -is [Windows.Controls.TextBox]) { $control.SelectAll() }
    }
}

function Retry-FailedTaskWithoutList($op) {
    if (-not (Test-FailedTaskListMissing $op)) { throw '该同步项的清单状态已变化。' }
    $task = Find-Task (Get-FailedTaskOperation $op)
    if (-not $task) { throw '本机已找不到这条待办。' }
    $replacement = $task.PSObject.Copy()
    $replacement | Add-Member -NotePropertyName listId -NotePropertyValue $null -Force
    $replacement.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    Repair-SyncOperation $op @{listId=$null} $replacement
    Refresh-Views
}

function Resolve-TaskConflict($operation, [bool]$keepLocal) {
    $id = Get-FailedTaskOperation $operation
    $task = Find-Task $id
    $basis = @{}
    $fields = @{ base=$basis }
    $replacement = if ($task -and -not $keepLocal) { $task.PSObject.Copy() }
    $found = $false
    $later = @{}
    foreach ($queued in $script:syncState.pending) {
        if ([object]::ReferenceEquals($queued,$operation)) { $found = $true; continue }
        if (-not $found -or $queued.path -ne $operation.path) { continue }
        foreach ($key in @('dueDate','notes')) {
            if (Test-OperationField $queued.body $key) { $later[$key] = $true }
        }
    }
    $hasConflicts = $false
    foreach ($key in @('dueDate','notes')) {
        if (Test-OperationField $operation.body.base $key) { $basis[$key] = $operation.body.base.$key }
        if (-not (Test-OperationField $operation.conflicts $key)) { continue }
        $hasConflicts = $true
        $remote = $operation.conflicts.$key
        $basis[$key] = $remote
        if (-not $keepLocal) {
            $fields[$key] = $remote
            if ($replacement -and -not $later.ContainsKey($key)) { $replacement.$key = $remote }
        }
    }
    if (-not $hasConflicts) { throw '此冲突已发生变化，请重新打开。' }
    if (-not $keepLocal -and (Test-OperationField $operation.conflicts 'dueDate') -and -not $basis.dueDate -and $operation.body.repeat -in @('daily','weekly','monthly')) {
        $fields.repeat = 'none'; $fields.repeatWorkdays=$false; $fields.repeatAnchor=$null
        if ($replacement -and -not $replacement.dueDate) {
            $replacement.repeat = 'none'
            $replacement | Add-Member -NotePropertyName repeatWorkdays -NotePropertyValue $false -Force
            $replacement | Add-Member -NotePropertyName repeatAnchor -NotePropertyValue $null -Force
        }
    }
    if (-not $keepLocal -and (Test-OperationField $operation.conflicts 'dueDate') -and $basis.dueDate -and $replacement -and $replacement.repeat -eq 'monthly') {
        $fields.repeatAnchor=$null
        $replacement | Add-Member -NotePropertyName repeatAnchor -NotePropertyValue ([datetime]$basis.dueDate).Day -Force
    }
    Repair-SyncOperation $operation $fields $replacement -KeepLaterEdits
    Refresh-Views
}

function Open-TaskSyncConflict($op, $owner) {
    $rows = @(foreach ($key in @('dueDate','notes')) {
        if (-not (Test-OperationField $op.conflicts $key)) { continue }
        $fieldName = Get-FailedTaskFieldName $key
        $local = if ($op.body.$key) { $op.body.$key } else { '（空）' }
        $remote = if ($op.conflicts.$key) { $op.conflicts.$key } else { '（空）' }
        @{ id=$key; label="$fieldName · 本机：$local" }
        @{ id=$key; label="$fieldName · 云端：$remote" }
    })
    $dialog = New-TaskBatchDialog '同步冲突' '选择保留本机或云端的冲突字段，其他修改仍会上传。' $rows $false $owner
    foreach ($item in $dialog.FindName('Choices').Items) {
        $label = [Windows.Controls.TextBlock]::new()
        $label.Text = $item.Content
        $label.TextWrapping = 'Wrap'
        $item.Content = $label
    }
    $dialog.Tag = $op
    foreach ($label in @('保留本机','保留云端')) {
        $button = Add-TaskBatchButton $dialog $label $label
        $button.Add_Click({
            param($sender,$e)
            $window = [Windows.Window]::GetWindow($sender)
            try { Resolve-TaskConflict $window.Tag ($sender.Tag -eq '保留本机'); $window.DialogResult = $true }
            catch { $window.FindName('Description').Text = $_.Exception.Message }
        })
    }
    [bool]$dialog.ShowDialog()
}

function Open-SyncFailures($owner = $main) {
    $rows = @(
        foreach ($op in $script:syncState.pending) {
            if (-not $op.failedStatus) { continue }
            $keys = Get-SyncOperationKeys $op
            $editableId = Get-FailedTaskOperation $op
            $taskId = $keys.targets | Where-Object { $_.StartsWith('task:') } | Select-Object -First 1
            $task = if ($taskId) { Find-Task $taskId.Substring(5) }
            $title = if ($task) { $task.title } elseif ($op.body.title) { $op.body.title }
                elseif ($op.body.name) { $op.body.name } else { '本机同步操作' }
            $action = if ($op.path -eq '/v1/tasks/merge') { '恢复或迁移待办' }
                elseif ($op.path.EndsWith('/restore')) { '恢复待办' }
                elseif ($op.method -eq 'DELETE') { '删除' }
                elseif ($op.method -eq 'POST') { '新增' }
                elseif ($editableId) { '修改' } else { '修改完成状态' }
            $field = Get-FailedTaskFieldName $op.failedField
            $reason = if ($op.conflicts) { '两端修改冲突' } elseif (Test-FailedTaskListMissing $op) { '目标清单已不存在' }
                elseif ($op.failedField -eq 'duplicate-list') { '已有同名清单，请在管理自定义清单中重命名' }
                elseif ($editableId -and $field) { "请检查$field" } else { "错误 $($op.failedStatus)" }
            @{ id=$op; label=("$action · $title · $reason") }
        }
    )
    $dialog = New-TaskBatchDialog '同步失败' '选择某项后，可修改这次同步操作或单独重试。' $rows $false $owner
    $edit = Add-TaskBatchButton $dialog '修改待办' 'edit'
    $retry = Add-TaskBatchButton $dialog '重试此项' 'retry'
    $all = Add-TaskBatchButton $dialog '全部重试' 'all'
    $noList = Add-TaskBatchButton $dialog '改为未分类并重试' 'no-list'
    $noList.Visibility = 'Collapsed'
    $edit.IsEnabled = $false
    $retry.IsEnabled = $false
    $dialog.Tag = @{ edit=$edit; retry=$retry; noList=$noList; operation=$null }
    $dialog.FindName('Choices').Add_SelectionChanged({
        param($sender,$eventArgs)
        $window = [Windows.Window]::GetWindow($sender)
        $selected = $sender.SelectedItem
        $window.Tag.retry.IsEnabled = [bool]$selected -and -not $selected.Tag.conflicts
        $window.Tag.edit.Content = if ($selected.Tag.conflicts) { '解决冲突' } else { '修改待办' }
        $window.Tag.edit.IsEnabled = [bool]($selected -and (Find-Task (Get-FailedTaskOperation $selected.Tag)))
        $window.Tag.noList.Visibility = if ($window.Tag.edit.IsEnabled -and -not $selected.Tag.conflicts -and (Test-FailedTaskListMissing $selected.Tag)) { 'Visible' } else { 'Collapsed' }
        $window.Tag.retry.Visibility = if ($window.Tag.noList.Visibility -eq 'Visible') { 'Collapsed' } else { 'Visible' }
    })
    $noList.Add_Click({
        param($sender,$eventArgs)
        $window = [Windows.Window]::GetWindow($sender)
        try { Retry-FailedTaskWithoutList $window.FindName('Choices').SelectedItem.Tag; $window.Close() }
        catch { $window.FindName('Description').Text = $_.Exception.Message }
    })
    $edit.Add_Click({
        param($sender,$eventArgs)
        $window = [Windows.Window]::GetWindow($sender)
        $window.Tag.operation = $window.FindName('Choices').SelectedItem.Tag
        if ($window.Tag.operation.conflicts) {
            if (Open-TaskSyncConflict $window.Tag.operation $window) { $window.Close() }
            return
        }
        $window.DialogResult = $true
    })
    $retry.Add_Click({
        param($sender,$eventArgs)
        $window = [Windows.Window]::GetWindow($sender)
        try { Repair-SyncOperation $window.FindName('Choices').SelectedItem.Tag; $window.Close() }
        catch { $window.FindName('Description').Text = $_.Exception.Message }
    })
    $all.Add_Click({
        param($sender,$eventArgs)
        [Windows.Window]::GetWindow($sender).Close()
        Invoke-ManualSync 'Retry'
    })
    if ($dialog.ShowDialog()) {
        $op = $dialog.Tag.operation
        $task = Find-Task (Get-FailedTaskOperation $op)
        if ($task) {
            if ($owner -ne $main -and $owner.IsVisible) { $owner.Close() }
            Set-Editor $task
            $script:editingFailedOperation = $op
            $field = if (Test-FailedTaskListMissing $op) { 'missing-list' } else { [string]$op.failedField }
            $name = Get-FailedTaskFieldName $field
            if ($field -eq 'missing-list') { $main.FindName('TaskList').SelectedValue = '' }
            Focus-FailedTaskField $field
            Set-Status $(if ($name) { "请检查「$name」，保存后重试此项同步。" } else { '修改后保存即可重试此项同步。' })
        }
    }
}

function Set-Status([string]$message) {
    # Operation feedback only; the sidebar owns the cloud sync state.
    if ($message -match '^已登录\s+\S') { $message = '' }
    if ($message -eq '已保存，等待同步') { $message = '已保存' }
    $control = $main.FindName('Status')
    if ($control.Text -cne $message) { $control.Text = $message }
}

function Clear-TaskUndo {
    $script:taskUndo = $null
    if ($script:taskUndoTimer) { $script:taskUndoTimer.Stop() }
    Update-TaskUndoButtons
}

function Update-TaskUndoButtons {
    foreach ($window in @($main, $script:mini)) {
        if (-not $window) { continue }
        $button = $window.FindName('UndoTaskChange')
        if ($button) { $button.Visibility = if ($script:taskUndo) { 'Visible' } else { 'Collapsed' } }
    }
}

function Set-TaskUndo($task, [string]$kind, $expected) {
    $script:taskUndo = @{ id = $task.id; kind = $kind; before = $task; expected = $expected }
    $script:taskUndoTimer.Stop()
    $script:taskUndoTimer.Start()
    Update-TaskUndoButtons
}

function Invoke-TaskUndo {
    $undo = $script:taskUndo
    if (-not $undo) { return }
    $current = Find-Task $undo.id
    try {
        $message = '已撤销上次操作'
        switch ($undo.kind) {
            'delete' {
                if (-not (Restore-RecentlyDeletedTask $undo.id)) { $message = '这项删除已无法撤销' }
            }
            'date' {
                if ($current -and $current.dueDate -eq $undo.expected) {
                    $repeat = if ($undo.before.dueDate) { [string]$current.repeat } else { 'none' }
                    Update-Task $current $current.title $current.completedAt $undo.before.dueDate -repeat $repeat
                } else { $message = '待办日期已变更，无法撤销' }
            }
            'completion' {
                if ($current -and [bool]$current.completedAt -eq $undo.expected) {
                    Update-Task $current $current.title $undo.before.completedAt
                } else { $message = '待办状态已变更，无法撤销' }
            }
        }
        Clear-TaskUndo
        Refresh-Views
        Set-Status $message
    } catch { Set-Status '无法保存撤销操作，请重试。' }
}

function Set-GlobalQuickHotkey([int]$choice) {
    if ($choice -notin 0..3) { return $false }
    if ($script:smokeMode -or -not $script:quickHotkeyHandle) { return $true }
    $previous = [int]$script:registeredQuickHotkey
    if ($choice -eq $previous) { return $true }
    [QuickEntryHotkey]::Unregister($script:quickHotkeyHandle)
    if ([QuickEntryHotkey]::Register($script:quickHotkeyHandle, $choice)) {
        $script:registeredQuickHotkey = $choice
        return $true
    }
    $script:registeredQuickHotkey = if ([QuickEntryHotkey]::Register($script:quickHotkeyHandle, $previous)) { $previous } else { 0 }
    return $false
}

function Add-QuickTaskBatch([string[]]$titles, $due, $listId) {
    $entries = @(foreach ($title in $titles) { @{ title = $title; notes = ''; priority = 0 } })
    Add-TaskBatch $entries $due $listId
}

function Add-TaskBatch([object[]]$entries, $due, $listId) {
    if (-not $entries.Count -or $entries.Count -gt 100 -or $script:tasks.Count + $entries.Count -gt 3000) {
        throw '每批最多 100 条，全部待办最多 3000 条。'
    }
    $items = @(
        foreach ($entry in $entries) {
            $title = [string]$entry.title
            if (-not $title.Trim() -or $title.Length -gt 160) { throw '每条标题须为 1–160 个字符。' }
            $task = New-Task $title.Trim() $due ([string]$entry.notes) ([int]$entry.priority)
            $task | Add-Member -NotePropertyName listId -NotePropertyValue $listId
            $task | Add-Member -NotePropertyName repeat -NotePropertyValue 'none'
            $task | Add-Member -NotePropertyName tags -NotePropertyValue @(Get-TaskTags $entry.tags) -Force
            $task
        }
    )
    $ops = @(
        foreach ($task in $items) {
            $body = @{ id=$task.id; title=$task.title; dueDate=$task.dueDate; notes=$task.notes; priority=$task.priority }
            if ($listId) { $body.listId = $listId }
            if ($task.tags) { $body.tags=@($task.tags) }
            New-SyncOperation 'POST' '/v1/tasks' $body
        }
    )
    Save-Tasks ($items + $script:tasks) $ops
}

function Update-QuickEntryCount($view) {
    $count = @($view.rows | Where-Object { $_.include.IsChecked }).Count
    $view.save.IsEnabled = $count -gt 0
    $view.save.Content = "保存 $count 条"
}

function Open-QuickTaskEntry($owner) {
    $previousFocus = [Windows.Input.Keyboard]::FocusedElement
    $dialog = [Windows.Window]::new()
    if ($script:quickEntryOpen) { return }
    if ($owner) { $dialog.Owner = $owner }
    $dialog.Title = '快速新增待办'
    $dialog.WindowStartupLocation = if ($owner) { 'CenterOwner' } else { 'CenterScreen' }
    $dialog.ShowInTaskbar = $false
    $dialog.ResizeMode = 'NoResize'
    $dialog.Width = 395
    $dialog.SizeToContent = 'Height'
    $panel = [Windows.Controls.StackPanel]::new()
    $panel.Margin = [Windows.Thickness]::new(16)
    $label = [Windows.Controls.TextBlock]::new()
    $label.Text = '输入标题，或粘贴多行待办'
    $field = [Windows.Controls.TextBox]::new()
    $field.MinHeight = 32
    $field.TextWrapping = 'Wrap'
    $field.MaxHeight = 150
    $field.VerticalScrollBarVisibility = 'Auto'
    $field.Margin = [Windows.Thickness]::new(0,4,0,8)
    $save = [Windows.Controls.Button]::new()
    $save.Content = '添加'
    $save.IsDefault = $true
    $cancelQuick = [Windows.Controls.Button]::new()
    $cancelQuick.Content = '取消'
    $cancelQuick.IsCancel = $true
    $buttons = [Windows.Controls.StackPanel]::new()
    $buttons.Orientation = 'Horizontal'
    $feedback = [Windows.Controls.TextBlock]::new()
    $feedback.TextWrapping = 'Wrap'
    [void]$buttons.Children.Add($save)
    [void]$buttons.Children.Add($cancelQuick)
    [void]$panel.Children.Add($label)
    [void]$panel.Children.Add($field)
    [void]$panel.Children.Add($feedback)
    [void]$panel.Children.Add($buttons)
    $dialog.Content = $panel
    $listPicker = [Windows.Controls.ComboBox]::new()
    [void]$listPicker.Items.Add([pscustomobject]@{ id=$null; name='未分类' })
    foreach ($list in @($script:lists)) { [void]$listPicker.Items.Add($list) }
    $listPicker.DisplayMemberPath = 'name'
    $listPicker.SelectedValuePath = 'id'
    $listPicker.SelectedIndex = 0
    $listPicker.Margin = [Windows.Thickness]::new(0,3,0,8)
    $listPicker.Visibility = 'Collapsed'
    [Windows.Automation.AutomationProperties]::SetName($listPicker, '统一清单')
    $panel.Children.Insert(3, $listPicker)
    $batchDates = [Windows.Controls.StackPanel]::new()
    $batchDates.Orientation = 'Horizontal'
    $batchDates.Visibility = 'Collapsed'
    $batchDates.Margin = [Windows.Thickness]::new(0,0,0,7)
    $dateChoice = [Windows.Controls.ComboBox]::new()
    $dateChoice.ItemsSource = @('无到期日','今天','明天','自选日期')
    $dateChoice.SelectedIndex = 0
    [Windows.Automation.AutomationProperties]::SetName($dateChoice,'统一到期日')
    $batchDate = [Windows.Controls.DatePicker]::new()
    $batchDate.Visibility = 'Collapsed'
    $batchDate.Margin = [Windows.Thickness]::new(7,0,0,0)
    [Windows.Automation.AutomationProperties]::SetName($batchDate,'自选到期日期')
    [void]$batchDates.Children.Add($dateChoice)
    [void]$batchDates.Children.Add($batchDate)
    $panel.Children.Insert(4, $batchDates)
    $dateChoice.Add_SelectionChanged({
        param($sender,$e)
        $picker = [Windows.Window]::GetWindow($sender).Tag.batchDate
        $picker.Visibility = if ($sender.SelectedIndex -eq 3) { 'Visible' } else { 'Collapsed' }
    })
    $preview = [Windows.Controls.ListBox]::new()
    $preview.MaxHeight = 236
    $preview.Focusable = $false
    [Windows.Input.KeyboardNavigation]::SetTabNavigation($preview, [Windows.Input.KeyboardNavigationMode]::Continue)
    $preview.SetValue([Windows.Controls.ScrollViewer]::HorizontalScrollBarVisibilityProperty, [Windows.Controls.ScrollBarVisibility]::Disabled)
    $preview.ItemContainerStyle = [Windows.Style]::new([Windows.Controls.ListBoxItem])
    $preview.ItemContainerStyle.Setters.Add([Windows.Setter]::new([Windows.UIElement]::FocusableProperty, $false))
    $preview.ItemContainerStyle.Setters.Add([Windows.Setter]::new([Windows.Controls.Control]::HorizontalContentAlignmentProperty,
        [Windows.HorizontalAlignment]::Stretch))
    $preview.Visibility = 'Collapsed'
    $panel.Children.Insert(5, $preview)
    $reset = [Windows.Controls.Button]::new()
    $reset.Content = '重新粘贴'
    $reset.Visibility = 'Collapsed'
    [void]$buttons.Children.Add($reset)
    $dialog.Tag = @{ field = $field; feedback = $feedback; save = $save; list = $listPicker; preview = $preview; reset = $reset; rows = @(); batchDates = $batchDates; dateChoice = $dateChoice; batchDate = $batchDate }
    $reset.Add_Click({
        param($sender,$eventArgs)
        $view = [Windows.Window]::GetWindow($sender).Tag
        $view.field.Clear()
        [void]$view.field.Focus()
    })
    $dialog.Add_PreviewKeyDown({
        param($sender,$eventArgs)
        if ($eventArgs.Key -eq 'Escape') { $eventArgs.Handled = $true; $sender.Close() }
        if ($eventArgs.Key -eq 'Return' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control' -and
            $sender.Tag.rows.Count -and $sender.Tag.save.IsEnabled) {
            $eventArgs.Handled = $true
            $sender.Tag.save.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        }
    })
    [Windows.DataObject]::AddPastingHandler($field, [Windows.DataObjectPastingEventHandler]{
        param($sender, $eventArgs)
        if (-not $eventArgs.DataObject.GetDataPresent([Windows.DataFormats]::UnicodeText)) { return }
        $pasted = [string]$eventArgs.DataObject.GetData([Windows.DataFormats]::UnicodeText)
        if ($pasted -notmatch '[\r\n]') { return }
        $eventArgs.CancelCommand()
        $sender.Text = $pasted
    })
    $field.Add_TextChanged({
        param($sender, $eventArgs)
        $view = [Windows.Window]::GetWindow($sender).Tag
        $titles = @($sender.Text -split '\r?\n|\r' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $multiple = $titles.Count -gt 1
        $view.preview.Items.Clear()
        $view.rows = @()
        $view.batchDates.Visibility = $view.list.Visibility = $view.preview.Visibility = $view.reset.Visibility = if ($multiple) { 'Visible' } else { 'Collapsed' }
        $view.field.Visibility = if ($multiple) { 'Collapsed' } else { 'Visible' }
        $view.save.IsDefault = -not $multiple
        $view.save.IsEnabled = $true
        $view.save.Content = '添加'
        $view.feedback.Text = ''
        if (-not $multiple) { return }
        if ($titles.Count -gt 100) {
            $view.feedback.Text = '每批最多 100 条，请分批粘贴。'
            $view.save.IsEnabled = $false
            [void]$view.reset.Focus()
            return
        }
        $view.rows = @(
            for ($i=0; $i -lt $titles.Count; $i++) {
                $row = [Windows.Controls.DockPanel]::new()
                $include = [Windows.Controls.CheckBox]::new()
                $include.IsChecked = $true
                $include.VerticalAlignment = 'Center'
                $include.Margin = [Windows.Thickness]::new(0,0,6,0)
                [Windows.Automation.AutomationProperties]::SetName($include, "保留第 $($i+1) 条")
                [Windows.Controls.DockPanel]::SetDock($include,'Left')
                [void]$row.Children.Add($include)
                $titleBox = [Windows.Controls.TextBox]::new()
                $titleBox.Text = $titles[$i]
                $titleBox.TextWrapping = 'Wrap'
                $titleBox.MinHeight = 25
                [Windows.Automation.AutomationProperties]::SetName($titleBox, "第 $($i+1) 条标题")
                [void]$row.Children.Add($titleBox)
                [void]$view.preview.Items.Add($row)
                $include.Add_Checked({ param($sender,$e) Update-QuickEntryCount ([Windows.Window]::GetWindow($sender).Tag) })
                $include.Add_Unchecked({ param($sender,$e) Update-QuickEntryCount ([Windows.Window]::GetWindow($sender).Tag) })
                @{ include=$include; title=$titleBox }
            }
        )
        $view.feedback.Text = '可直接改标题，取消勾选可跳过。Ctrl+Enter 保存选中项。'
        Update-QuickEntryCount $view
        [void]$view.rows[0].title.Focus()
    })
    $dialog.Add_Loaded({ param($sender, $eventArgs) [void]$sender.Tag.field.Focus() })
    $save.Add_Click({
        param($sender, $eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        $owner = $dialog.Owner
        $field = $dialog.Tag.field
        $feedback = $dialog.Tag.feedback
        $multiple = $dialog.Tag.rows.Count -gt 0
        $titles = if ($multiple) {
            @($dialog.Tag.rows | Where-Object { $_.include.IsChecked } | ForEach-Object { $_.title.Text.Trim() })
        } elseif ($field.Text.Trim()) { @($field.Text.Trim()) }
        if (-not @($titles | Where-Object { $_ }).Count) {
            $feedback.Text = '请至少保留一条待办，并填写标题。'
            return
        }
        try {
            $due = if ($owner -eq $main -and $script:filter -eq 'CalendarFilter') { $script:calendarDate.ToString('yyyy-MM-dd') }
                elseif ($owner -eq $main -and $script:filter -eq 'TodayFilter') { [datetime]::Today.ToString('yyyy-MM-dd') }
            if ($multiple) {
                $due = switch ($dialog.Tag.dateChoice.SelectedIndex) {
                    1 { [DateTime]::Today.ToString('yyyy-MM-dd') }
                    2 { [DateTime]::Today.AddDays(1).ToString('yyyy-MM-dd') }
                    3 {
                        if (-not $dialog.Tag.batchDate.SelectedDate) { throw '请选择有效的统一到期日期。' }
                        $dialog.Tag.batchDate.SelectedDate.ToString('yyyy-MM-dd')
                    }
                }
            } elseif (-not $owner) { $due = $null }
            Add-QuickTaskBatch $titles $due $dialog.Tag.list.SelectedValue
            $dialog.DialogResult = $true
        } catch { $feedback.Text = '未保存。' + $_.Exception.Message; if (-not $multiple) { [void]$field.Focus() } }
    })
    $script:quickEntryOpen = $true
    $previousWindow = $script:quickPreviousWindow
    try {
        if ($dialog.ShowDialog()) {
            Set-Status '已保存到本机'
            Refresh-Views
        }
    } finally {
        $script:quickEntryOpen = $false
        $script:quickPreviousWindow = [IntPtr]::Zero
        if ($owner -and $previousFocus) { [void][Windows.Input.Keyboard]::Focus($previousFocus) }
        elseif ($previousWindow -and $previousWindow -ne [IntPtr]::Zero) { [void][QuickEntryHotkey]::SetForegroundWindow($previousWindow) }
    }
}

function Add-QuickTaskShortcut($window) {
    $window.Add_PreviewKeyDown({
        param($sender, $eventArgs)
        if ($eventArgs.Key -eq 'N' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') {
            $eventArgs.Handled = $true
            if (-not $eventArgs.IsRepeat) { Open-QuickTaskEntry $sender }
        }
    })
}


# Main-window scoped; never RegisterHotKey, therefore does not steal shortcuts from browsers or other apps.
function ConvertTo-PaletteShortcut([string]$value) {
    $value = $value.Trim()
    if (-not $value -or $value -eq '关闭') { return '' }
    $value = $value.ToUpperInvariant() -replace '\s+',''
    if ($value -notmatch '^CTRL(?:(\+SHIFT|\+ALT))?\+([A-Z]|F([1-9]|1[0-2]))$') {
        throw '请输入 Ctrl+K、Ctrl+Shift+字母、Ctrl+Alt+字母或 Ctrl+F1～F12 等组合；留空可关闭。'
    }
    $mod = [string]$Matches[1]; $keyName = $Matches[2]
    if ($keyName -eq 'N' -or ($mod -eq '' -and $keyName -notmatch '^F\d+$' -and $keyName -notin @('K','J','L','M','U'))) {
        throw '此组合可能与快速新增、编辑或常用操作冲突，请选择 Ctrl+Shift+其他字母或 Ctrl+Alt+其他字母。'
    }
    $prefix = if ($mod -eq '+SHIFT') { 'Ctrl+Shift+' } elseif ($mod -eq '+ALT') { 'Ctrl+Alt+' } else { 'Ctrl+' }
    return $prefix + $keyName
}

function Add-CommandPaletteShortcut($window) {
    $window.Add_PreviewKeyDown({
        param($sender,$e)
        if ($e.Handled -or $e.IsRepeat -or -not $script:layout.paletteHotkey) { return }
        $gesture = [Windows.Input.KeyGestureConverter]::new().ConvertFromInvariantString([string]$script:layout.paletteHotkey)
        if ($gesture.Matches($sender,$e)) {
            $e.Handled = $true
            Open-CommandPalette $sender
        }
    })
}

function Get-PaletteRows([string]$query, [string]$listId = '') {
    $rows = @()
    if (-not $listId) {
        foreach($item in @(
            @('全部待办','AllFilter'),@('今天到期','TodayFilter'),@('待完成','OpenFilter'),
            @('已逾期','OverdueFilter'),@('已完成','DoneFilter'),@('日历','CalendarFilter'),@('浏览','BrowseFilter'),
            @('快速新增待办','quick'),@('管理自定义清单','ManageLists'),@('设置','Preferences')
        )) {
            $rows += [pscustomobject]@{Label=$item[0]; Hint='命令'; Kind='command'; Id=$item[1]}
        }
        foreach ($list in @($script:lists | Sort-Object name)) {
            $rows += [pscustomobject]@{Label=('清单 · '+$list.name); Hint='查看该清单的待办'; Kind='list'; Id=[string]$list.id}
        }
    }
    $needle = $query.Trim()
    foreach ($row in $rows) {
        if (-not $needle -or ($row.Label+' '+$row.Hint).IndexOf($needle,[StringComparison]::OrdinalIgnoreCase) -ge 0) { $row }
    }
    $listNames = @{}
    foreach($list in @($script:lists)){if($list.id){$listNames[[string]$list.id]=[string]$list.name}}
    $matches = @(
        foreach ($task in @($script:tasks)) {
            if ($task.archivedAt -or ($listId -and $task.listId -ne $listId)) { continue }
            $listName = [string]$listNames[[string]$task.listId]
            $haystack = "$($task.title) $($task.notes) $listName $(@($task.tags) -join ' ')"
            if ($needle -and $haystack.IndexOf($needle,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $hint = if ($task.completedAt) { '已完成' } else { '待办' }
            if ($listName) { $hint += ' · '+$listName }
            if ($task.dueDate) { $hint += ' · '+$task.dueDate }
            [pscustomobject]@{Label=[string]$task.title; Hint=$hint; Kind='task'; Id=[string]$task.id; Done=[bool]$task.completedAt}
        }
    )
    $matches | Sort-Object Done,Label | Select-Object -First 80
}

function New-CommandPaletteWindow($owner,[string]$title,[string]$hint) {
    $palette = [Windows.Markup.XamlReader]::Parse(@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Width="530" Height="470" MinWidth="440" MinHeight="340" WindowStartupLocation="CenterOwner" ShowInTaskbar="False" FontFamily="Microsoft YaHei UI" Background="#F4F7F5">
 <Grid Margin="20">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
  <TextBlock x:Name="Heading" FontSize="20" Foreground="#243A32" Margin="0,0,0,8"/>
  <TextBox x:Name="Query" Grid.Row="1" FontSize="16" Padding="10,7" Margin="0,0,0,12" AutomationProperties.Name="搜索命令或待办"/>
  <ListBox x:Name="Results" Grid.Row="2" Background="White" BorderBrush="#DCE5DF" HorizontalContentAlignment="Stretch" ScrollViewer.HorizontalScrollBarVisibility="Disabled" AutomationProperties.Name="命令结果">
   <ListBox.ItemTemplate><DataTemplate><StackPanel Margin="9,5"><TextBlock Text="{Binding Label}" TextTrimming="CharacterEllipsis" FontSize="14"/><TextBlock Text="{Binding Hint}" FontSize="11" Opacity="0.72" TextTrimming="CharacterEllipsis"/></StackPanel></DataTemplate></ListBox.ItemTemplate>
  </ListBox>
  <DockPanel Grid.Row="3" Margin="0,12,0,0"><Button x:Name="Choose" Content="执行" Width="70" Height="32" DockPanel.Dock="Right" IsDefault="True"/><TextBlock x:Name="Footer" VerticalAlignment="Center" Foreground="#526B60" TextWrapping="Wrap"/></DockPanel>
 </Grid>
</Window>
'@)
    $palette.Resources.MergedDictionaries.Add((Read-Markup "Theme.xaml"))
    $palette.FindName("Choose").SetResourceReference([Windows.Controls.Control]::StyleProperty,"PrimaryButton")
    if ($owner) { $palette.Owner = $owner }
    $palette.Title = $title
    $palette.FindName('Heading').Text=$title
    $palette.FindName('Footer').Text=$hint
    return $palette
}

function Update-PaletteResults($palette) {
    $state=$palette.Tag
    $q=$palette.FindName('Query').Text
    $results=$palette.FindName('Results')
    $rows=if($state.actions) {
        @($state.actions | Where-Object { -not $q -or $_.Label.IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
    } else { @(Get-PaletteRows $q $state.listId) }
    $results.ItemsSource = @($rows)
    if ($results.Items.Count) { $results.SelectedIndex=0 }
    $palette.FindName('Choose').IsEnabled = $results.Items.Count -gt 0
}

function Select-PaletteRow($owner,[string]$title,[string]$listId='', [object[]]$actions=@()) {
    $palette = New-CommandPaletteWindow $owner $title '↑ ↓ 选择 · Enter 执行 · Esc 返回'
    $palette.Tag=@{listId=$listId; actions=$actions; choice=$null}
    $palette.FindName('Query').Add_TextChanged({param($sender,$e)Update-PaletteResults ([Windows.Window]::GetWindow($sender))})
    $palette.FindName('Choose').Add_Click({
        param($sender,$e)
        $w=[Windows.Window]::GetWindow($sender)
        $w.Tag.choice=$w.FindName('Results').SelectedItem
        if($w.Tag.choice){ $w.Close() }
    })
    $palette.FindName('Results').Add_MouseDoubleClick({
        param($sender,$e)
        if ($sender.SelectedItem) {
            $w=[Windows.Window]::GetWindow($sender); $w.Tag.choice=$sender.SelectedItem; $w.Close()
        }
    })
    $palette.Add_PreviewKeyDown({
        param($sender,$e)
        $list=$sender.FindName('Results')
        if($e.Key -eq 'Escape'){$e.Handled=$true; $sender.Close(); return}
        if ($e.Key -in @('Up','Down') -and $list.Items.Count) {
            $e.Handled=$true
            $step=if($e.Key -eq 'Up'){-1}else{1}
            $list.SelectedIndex=[Math]::Min($list.Items.Count-1,[Math]::Max(0,$list.SelectedIndex+$step))
            $list.ScrollIntoView($list.SelectedItem)
        } elseif($e.Key -eq 'Return' -and $list.SelectedItem) {
            $e.Handled=$true; $sender.Tag.choice=$list.SelectedItem; $sender.Close()
        }
    })
    $palette.Add_ContentRendered({param($sender,$e)[void]$sender.FindName('Query').Focus()})
    Update-PaletteResults $palette
    [void]$palette.ShowDialog()
    return $palette.Tag.choice
}

function Invoke-PaletteTaskAction([string]$id,[string]$action) {
    $task=Find-Task $id
    if (-not $task -or $task.archivedAt) { Set-Status '该待办已不存在或已归档。'; return }
    if ($action -eq 'edit') { Set-Editor $task; return }
    if ($task.completedAt) { Set-Status '该待办已完成。'; return }
    if ($script:editingId -eq $id) { Set-Status '请先保存或取消正在编辑的待办。'; return }
    if ($action -eq 'complete') {
        $now=[DateTimeOffset]::UtcNow.ToString('o')
        Update-Task $task $task.title $now
        Set-TaskUndo $task 'completion' $true
    } else {
        $due = switch($action) {
            'today' { [datetime]::Today.ToString('yyyy-MM-dd') }
            'tomorrow' { [datetime]::Today.AddDays(1).ToString('yyyy-MM-dd') }
            'monday' { (Get-NextMonday ([datetime]::Today)).ToString('yyyy-MM-dd') }
            default { throw '未知操作。' }
        }
        if ($task.dueDate -eq $due) { return }
        Update-Task $task $task.title $task.completedAt $due
        Set-TaskUndo $task 'date' $due
    }
    Refresh-Views
    Set-Status $(if ($script:syncState) {'已保存，等待同步'}else{'已保存到本机'})
}

function Open-CommandPalette($owner) {
    $row=Select-PaletteRow $owner '快捷命令面板'
    if(-not $row){return}
    if($row.Kind -eq 'list'){
        $row=Select-PaletteRow $owner $row.Label $row.Id
        if(-not $row){return}
    }
    if($row.Kind -eq 'command'){
        if($row.Id -eq 'quick'){Open-QuickTaskEntry $owner;return}
        $button=$owner.FindName($row.Id)
        if($button -and $button.IsEnabled){$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))}
        return
    }
    if($row.Kind -eq 'task'){
        $actions=@([pscustomobject]@{Label='打开编辑';Hint='查看并编辑待办详情';Id='edit'})
        if(-not $row.Done){
            $actions+=@(
                [pscustomobject]@{Label='标为完成';Hint='保存到本机，可撤销';Id='complete'},
                [pscustomobject]@{Label='改期到今天';Hint='保存到本机，可撤销';Id='today'},
                [pscustomobject]@{Label='改期到明天';Hint='保存到本机，可撤销';Id='tomorrow'},
                [pscustomobject]@{Label='改期到下周一';Hint='保存到本机，可撤销';Id='monday'}
            )
        }
        $choice=Select-PaletteRow $owner $row.Label '' $actions
        if($choice){try { Invoke-PaletteTaskAction $row.Id $choice.Id } catch { Set-Status $_.Exception.Message }}
    }
}


function Set-Editor($task) {
    $script:editingFailedOperation = $null
    $script:editingId = $null
    $inputBox.Text = ''
    $notesInput.Text = [string]$task.notes
    $main.FindName('TaskTags').Text = @($task.tags) -join '、'
    $priorityInput.SelectedIndex = [int]$task.priority
    $main.FindName('TaskDetails').Visibility = if ($task.notes -or @($task.tags | Where-Object { $_ }).Count -or $task.priority -or $task.listId -or $task.repeat -in @('daily','weekly','monthly')) { 'Visible' } else { 'Collapsed' }
    $dateInput.SelectedDate = if (-not $task -and $script:filter -eq 'CalendarFilter') {
        $script:calendarDate
    } else { Read-TaskDueDate $task }
    if (-not $task -and $script:filter -eq 'TodayFilter') { $dateInput.SelectedDate = [datetime]::Today }
    $main.FindName('TaskList').SelectedValue = [string]$task.listId
    $repeatBox=$main.FindName('TaskRepeat')
    $repeatBox.Items[3].Content=if($task.repeat -eq 'monthly' -and $task.repeatAnchor){"每月（$($task.repeatAnchor)日）"}else{'每月'}
    $repeatBox.Items[4].IsEnabled= -not $script:syncState -or $script:supportsRepeatWorkdays -or [bool]$task.repeatWorkdays
    $repeatBox.SelectedIndex = if ($task.repeat -eq 'daily' -and $task.repeatWorkdays) { 4 } else { [Math]::Max(0, [array]::IndexOf(@('none','daily','weekly','monthly'), [string]$task.repeat)) }
    $dateInput.DisplayDate = if ($dateInput.SelectedDate) { $dateInput.SelectedDate } else { [DateTime]::Today }
    $submit.Content = '添加'
    $main.FindName('TaskTemplates').Visibility = if ($task) { 'Collapsed' } else { 'Visible' }
    $cancel.Visibility = 'Collapsed'
    $main.FindName('DeleteEditingTask').Visibility='Collapsed'
    if ($task) {
        $script:editingId = $task.id
        $inputBox.Text = $task.title
        $submit.Content = '保存'
        $cancel.Visibility = 'Visible'
        $main.FindName('DeleteEditingTask').Visibility='Visible'
    }
    [void]$inputBox.Focus()
    $inputBox.SelectAll()
}

function Submit-Task {
    $title = $inputBox.Text.Trim()
    if (-not $title) {
        Set-Status '请输入待办标题。'
        [void]$inputBox.Focus()
        return
    }
    try {
        $dueDate = if ($dateInput.SelectedDate) {
            $dateInput.SelectedDate.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        }
        $notes = $notesInput.Text.Trim()
        $priority = [Math]::Max(0, $priorityInput.SelectedIndex)
        $listId = $main.FindName('TaskList').SelectedValue
        if (-not $listId) { $listId = $null }
        $repeatIndex=[Math]::Max(0,$main.FindName('TaskRepeat').SelectedIndex)
        $repeatWorkdays=$repeatIndex -eq 4
        $repeat = @('none','daily','weekly','monthly','daily')[$repeatIndex]
        $tagInput=$main.FindName('TaskTags')
        $existing=if ($script:editingId) { Find-Task $script:editingId }
        $tags=@(if (-not (Can-UseTags) -or $tagInput.Text -ceq (@($existing.tags) -join '、')) { $existing.tags } else {
            Get-TaskTags @($tagInput.Text -split '[,，、;；]' | Where-Object { $_.Trim() })
        })
        $tags=@(Get-TaskTags $tags)
        if ($repeat -ne 'none' -and -not $dueDate) { throw '重复待办需要到期日期。' }
        if ($script:editingId) {
            $task = Find-Task $script:editingId
            if ($script:editingFailedOperation) {
                if ($title.Length -gt 160 -or $notes.Length -gt 1000) { throw '标题最多 160 字，备注最多 1000 字。' }
                $fields = @{ title=$title; dueDate=$dueDate; notes=$notes; priority=$priority; listId=$listId; repeat=$repeat }
                if ($script:supportsRepeatWorkdays -and $repeat -eq 'daily') { $fields.repeatWorkdays=$repeatWorkdays }
                if ($script:supportsRepeatWorkdays -and $repeat -eq 'monthly') {
                    $fields.repeatAnchor=if ($task.repeat -eq 'monthly' -and $task.dueDate -eq $dueDate -and $task.repeatAnchor) { [int]$task.repeatAnchor } else { ([datetime]$dueDate).Day }
                }

                if ((Can-UseTags) -and (Get-TaskTagKey $task.tags) -cne (Get-TaskTagKey $tags)) { $fields.tags=$tags }
                $replacement = $task.PSObject.Copy()
                foreach ($name in $fields.Keys) { $replacement | Add-Member -NotePropertyName $name -NotePropertyValue $fields[$name] -Force }
                $replacement.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
                Repair-SyncOperation $script:editingFailedOperation $fields $replacement
            } else {
                Update-Task $task $title $task.completedAt $dueDate $notes $priority $listId $repeat -tags $tags -repeatWorkdays $repeatWorkdays
                if ($task.dueDate -ne $dueDate) { Set-TaskUndo $task 'date' $dueDate }
            }
        } else {
            Add-Task $title $dueDate $notes $priority $listId $repeat -tags $tags -repeatWorkdays $repeatWorkdays
            if ($script:filter -eq 'DoneFilter' -or
                ($script:filter -eq 'TodayFilter' -and $dateInput.SelectedDate -ne [DateTime]::Today) -or
                ($script:filter -eq 'OverdueFilter' -and (-not $dueDate -or $dateInput.SelectedDate -ge [DateTime]::Today))) {
                $script:filter = 'OpenFilter'
            }
        }
        Set-Editor $null
        Set-Status $(if ($script:syncState) { '已保存，等待同步' } else { '已保存到本机' })
        Refresh-Views
    } catch {
        Set-Status ('保存失败。' + $_.Exception.Message)
        if ($SmokeDirectory) { throw }
    }
}

function New-Brush([string]$color) {
    if(-not $script:brushCache){$script:brushCache=@{}}
    if(-not $script:brushCache.ContainsKey($color)){
        $brush=[Windows.Media.BrushConverter]::new().ConvertFromString($color)
        if($brush.CanFreeze){$brush.Freeze()}
        $script:brushCache[$color]=$brush
    }
    $script:brushCache[$color]
}

function Open-ButtonMenu($button) {
    $button.ContextMenu.PlacementTarget = $button
    $button.ContextMenu.IsOpen = $true
}

function Confirm-TaskDeletion([string]$id) {
    $task = Find-Task $id
    if (-not $task) { return }
    if ([Windows.MessageBox]::Show($main,'删除这项待办？7 天内可在设置中恢复。','删除待办','YesNo','Question') -ne 'Yes') { return }
    try {
        if (Move-TaskToRecentlyDeleted $id) {
            Set-TaskUndo $task 'delete' $null
            if ($script:editingId -eq $id) { Set-Editor $null }
            Refresh-Views
            Set-Status '已在本机删除，可在「设置 → 最近删除」恢复。'
        }
    } catch { Set-Status '无法保存删除操作，请重试。' }
}

# A bounded row window exposes all results through explicit paging. Keep a separate page for each view.
# No dispatcher callback is scheduled while rebuilding, and only row controls in the current window exist.
function Get-TaskRowPage([object[]]$items, [int]$page, [int]$pageSize) {
    $count=@($items).Count
    $pages=[Math]::Max(1,[int][Math]::Ceiling($count/[double]$pageSize))
    $page=[Math]::Max(0,[Math]::Min($page,$pages-1))
    $start=$page*$pageSize
    $rows=@(if ($count) { $items[$start..([Math]::Min($count-1,$start+$pageSize-1))] })
    [pscustomobject]@{page=$page;pages=$pages;count=$count;rows=$rows}
}

function New-RowPager($state,[scriptblock]$onNavigate) {
    $pager=[Windows.Controls.StackPanel]::new()
    $pager.Orientation='Horizontal'
    $pager.HorizontalAlignment='Center'
    $pager.Margin=[Windows.Thickness]::new(0,8,0,8)
    $pager.Tag="$($state.key)|$($state.page)|$($state.pages)|$($state.count)"
    $previous=[Windows.Controls.Button]::new();$previous.Content='‹ 上一页'
    $previous.Padding=[Windows.Thickness]::new(8,3,8,3)
    $previous.IsEnabled=$state.page -gt 0
    $previous.Tag=@{state=$state;target=$state.page-1}
    $previous.Add_Click($onNavigate)
    $next=[Windows.Controls.Button]::new();$next.Content='下一页 ›'
    $next.Padding=[Windows.Thickness]::new(8,3,8,3)
    $next.IsEnabled=$state.page -lt $state.pages-1
    $next.Tag=@{state=$state;target=$state.page+1}
    $next.Add_Click($onNavigate)
    $label=[Windows.Controls.TextBlock]::new()
    $label.Text="/$($state.pages) · 共 $($state.count) 项"
    $label.VerticalAlignment='Center';$label.Margin=[Windows.Thickness]::new(8,0,8,0)
    $pageChoice=[Windows.Controls.ComboBox]::new()
    $pageChoice.ItemsSource=@(1..$state.pages);$pageChoice.SelectedIndex=$state.page
    $pageChoice.Margin=[Windows.Thickness]::new(8,0,0,0);$pageChoice.Width=55
    $pageChoice.Tag=@{state=$state;target=$state.page}
    $pageChoice.Add_SelectionChanged({
        param($sender,$e)
        if ($sender.SelectedIndex -lt 0 -or $sender.SelectedIndex -eq $sender.Tag.state.page) {return}
        $sender.Tag.target=$sender.SelectedIndex
        if ($sender.Tag.state.key -eq 'browse-groups') {
            $script:rowPages['browse-groups']=$sender.SelectedIndex
            $main.FindName('BrowseRows').Tag=$null;Refresh-Views -MainOnly
            $main.FindName('BrowseScroll').ScrollToTop()
        } else {
            $script:rowPages[$sender.Tag.state.key]=$sender.SelectedIndex
            if ($sender.Tag.state.key -like 'browse/*') {$main.FindName('BrowseRows').Tag=$null}
            Refresh-Views -MainOnly:(-not $sender.Tag.state.compact)
            if ($sender.Tag.state.key -like 'main/*') {$main.FindName('MainTaskScroll').ScrollToTop()}
            elseif($sender.Tag.state.key -eq 'mini' -and $script:mini){$script:mini.FindName('MiniTaskScroll').ScrollToTop()}
        }
    })
    [void]$pager.Children.Add($previous);[void]$pager.Children.Add($pageChoice);[void]$pager.Children.Add($label);[void]$pager.Children.Add($next)
    $pager
}

function Add-TaskRows($panel, [object[]]$items, [bool]$compact) {
    # All callers, including browse groups, are bounded; no user data is discarded.
    if (-not $script:rowPages) { $script:rowPages=@{} }
    $key=if ($panel.Name -eq 'TaskRows') {
        $scope=if ($searchBox.Text.Trim() -and $main.FindName('SearchScope').SelectedIndex -eq 1) {'global'}else{$script:filter}
        $viewDate=if($scope -eq 'CalendarFilter' -and $script:calendarDate){$script:calendarDate.ToString('yyyy-MM-dd')}else{''}
        "main/$scope/$viewDate/$($searchBox.Text.Trim())"
    } elseif ($panel.Name -eq 'MiniRows') { 'mini' } elseif ($panel.Tag -is [string]) { $panel.Tag } else { 'browse/other' }
    if ($script:rowPages.Count -gt 250 -and -not $script:rowPages.ContainsKey($key)) { $script:rowPages.Clear() }
    $page=Get-TaskRowPage $items ([int]$script:rowPages[$key]) $(if($compact){18}elseif($panel.Name -eq 'TaskRows'){24}else{18})
    $script:rowPages[$key]=$page.page
    if ($panel.Name -in @('TaskRows','MiniRows')) { $panel.Tag=@{key=$key;page=$page.page;pages=$page.pages;compact=$compact} }
    $items=$page.rows
    $cached = @{}
    foreach ($child in $panel.Children) {
        if ($child.Tag -and $child.Tag.id) { $cached[[string]$child.Tag.id] = $child }
    }
    $wanted = [Collections.Generic.List[Windows.UIElement]]::new()
    if ($items.Count -eq 0) {
        $empty = [Windows.Controls.TextBlock]::new()
        $empty.Text = '还没有待办，添加一条开始吧。'
        if ($compact -or $script:filter -eq 'OpenFilter') { $empty.Text = '没有待完成的事项。' }
        if (-not $compact -and $script:filter -eq 'DoneFilter') { $empty.Text = '已完成的待办会出现在这里。' }
        if (-not $compact -and $script:filter -eq 'TodayFilter') { $empty.Text = '今天没有待完成的到期事项。' }
        if (-not $compact -and $script:filter -eq 'OverdueFilter') { $empty.Text = '没有已逾期的待办。' }
        if (-not $compact -and $script:filter -eq 'CalendarFilter') { $empty.Text = '所选日期没有到期待办。' }
        if (-not $compact -and $searchBox.Text.Trim()) { $empty.Text = if ($main.FindName('SearchScope').SelectedIndex -eq 1) { '没有匹配的待办。' } else { '当前清单中没有匹配的待办。' } }
        $empty.Foreground = New-Brush '#586F65'
        $empty.Margin = [Windows.Thickness]::new(8, 18, 8, 8)
        if ($panel.Children.Count -eq 1 -and $panel.Children[0] -is [Windows.Controls.TextBlock] -and $panel.Children[0].Text -ceq $empty.Text) { $empty = $panel.Children[0] }
        $wanted.Add($empty)
    }

    $day=[datetime]::Today.ToString('yyyy-MM-dd')
    $listNames=@{}
    foreach($list in $script:lists){$listNames[[string]$list.id]=[string]$list.name}
    $editTask = {
        param($sender, $eventArgs)
        $item = Find-Task $sender.Tag
        if ($item) { Set-Editor $item }
    }
    foreach ($task in $items) {

        $tagKey=Get-TaskTagKey $task.tags
        $listName=if($task.listId){$listNames[[string]$task.listId]}
        $reuse=$cached[[string]$task.id]
        $archiveAvailable=-not $script:syncState -or $script:supportsArchive
        if ($reuse -and $reuse.Tag.day -ceq $day -and $reuse.Tag.title -ceq $task.title -and
            $reuse.Tag.dueDate -ceq $task.dueDate -and $reuse.Tag.completed -eq [bool]$task.completedAt -and
            $reuse.Tag.archiveAvailable -eq $archiveAvailable -and $reuse.Tag.notes -ceq $task.notes -and $reuse.Tag.priority -eq $task.priority -and $reuse.Tag.tags -ceq $tagKey -and $reuse.Tag.listId -ceq $task.listId -and $reuse.Tag.listName -ceq $listName) {
            $wanted.Add($reuse)
            continue
        }
        $row = [Windows.Controls.Border]::new()
        $row.Tag = @{ id=[string]$task.id; day=$day; title=$task.title; dueDate=$task.dueDate; completed=[bool]$task.completedAt; notes=$task.notes; priority=$task.priority; tags=$tagKey; listId=$task.listId; listName=$listName; archiveAvailable=$archiveAvailable }
        $row.Background = New-Brush '#FAFCFA'
        $row.BorderBrush = New-Brush '#E2EBE5'
        $row.BorderThickness = [Windows.Thickness]::new(1)
        $row.CornerRadius = [Windows.CornerRadius]::new(8)
        $row.Padding = [Windows.Thickness]::new(10, 4, 7, 4)
        $row.Margin = [Windows.Thickness]::new(0, 0, 0, 5)
        if ($compact) {
            $row.Background = New-Brush 'Transparent'
            $row.BorderBrush = New-Brush '#3C789284'
            $row.BorderThickness = [Windows.Thickness]::new(0, 0, 0, 1)
            $row.CornerRadius = [Windows.CornerRadius]::new(0)
            $row.Padding = [Windows.Thickness]::new(1, 5, 1, 5)
            $row.Margin = [Windows.Thickness]::new(0)
        }
        $layout = [Windows.Controls.DockPanel]::new()
        $date = Read-TaskDueDate $task
        $dateText = '设日期'
        $dateColor = '#536B60'
        if ($date) {
            $dateText = '到期 ' + $date.ToString('yyyy-MM-dd')
            if (-not $task.completedAt -and $date -lt [DateTime]::Today) {
                $dateText = '已逾期 · ' + $date.ToString('yyyy-MM-dd')
                $dateColor = '#A4293E'
            } elseif (-not $task.completedAt -and $date -eq [DateTime]::Today) {
                $dateText = '今天到期'
                $dateColor = '#17604E'
            }
        }

        if (-not $compact) {
            $actions = [Windows.Controls.Button]::new()
            $actions.Name = 'TaskRowMenu'
            $actions.Content = '⋯'
            $actions.FontSize = 16
            $actions.ToolTip = '更多待办操作'
            [Windows.Automation.AutomationProperties]::SetName($actions, "更多操作：$($task.title)")
            $actions.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'TaskRowAction')
            $actions.ContextMenu = [Windows.Controls.ContextMenu]::new()
            $actions.ContextMenu.Placement = 'Bottom'
            $actions.ContextMenu.Style = $main.FindResource('TaskContextMenu')
            $actions.Add_Click({ param($sender, $e) Open-ButtonMenu $sender })
            $edit = [Windows.Controls.MenuItem]::new()
            $edit.Style=$main.FindResource('TaskMenuItem')
            $edit.Icon=[Windows.Controls.TextBlock]::new(); $edit.Icon.FontFamily=[Windows.Media.FontFamily]::new('Segoe MDL2 Assets'); $edit.Icon.FontSize=13; $edit.Icon.Text=[char]0xE70F
            $edit.Header = '编辑待办'
            $edit.Tag = $task.id
            $edit.Add_Click($editTask)
            [void]$actions.ContextMenu.Items.Add($edit)
            if ($task.completedAt -and -not $task.archivedAt -and (-not $script:syncState -or $script:supportsArchive)) {
                $archive=[Windows.Controls.MenuItem]::new(); $archive.Style=$main.FindResource('TaskMenuItem')
                $archive.Header='归档';$archive.Tag=$task.id
                $archive.Add_Click({param($sender,$e)
                    try {
                        if (Set-TaskArchive @([string]$sender.Tag) $true) {
                            if ($script:editingId -eq $sender.Tag) { Set-Editor $null }
                            Refresh-Views; Set-Status '已归档，可在归档中恢复。'
                        }
                    } catch {Set-Status $_.Exception.Message}
                })
                [void]$actions.ContextMenu.Items.Add($archive)
            }
            $move=[Windows.Controls.MenuItem]::new()
            $move.Style=$main.FindResource('TaskMenuItem')
            $move.Icon=[Windows.Controls.TextBlock]::new(); $move.Icon.FontFamily=[Windows.Media.FontFamily]::new('Segoe MDL2 Assets'); $move.Icon.FontSize=13; $move.Icon.Text=[char]0xE8FD
            $move.Header='移到清单'
            $move.Tag=$task.id
            $move.IsEnabled=Can-UseLists
            # Populate from live lists when opened so renamed/new categories do not require repainting every task.
            [void]$move.Items.Add([Windows.Controls.MenuItem]::new())
            $move.Add_SubmenuOpened({
                param($sender,$e)
                if($e.OriginalSource -ne $sender){return}
                $sender.Items.Clear()
                $item=Find-Task $sender.Tag
                if(-not $item){return}
                foreach($choice in @([pscustomobject]@{id=$null;name='未分类'})+@($script:lists | Sort-Object name)){
                    $mi=[Windows.Controls.MenuItem]::new()
                    $mi.Style=$main.FindResource('TaskMenuItem');$mi.Header=$choice.name; $mi.Tag=@{taskId=$item.id;listId=$choice.id}
                    $mi.IsCheckable=$true;$mi.IsChecked=([string]$item.listId -eq [string]$choice.id)
                    $mi.Add_Click({
                        param($source,$eventArgs)
                        $row=Find-Task $source.Tag.taskId
                        $listId=$source.Tag.listId
                        if(-not $row){return}
                        if($listId -and -not ($script:lists | Where-Object id -eq $listId)){Set-Status '清单已不存在，请重新选择。';return}
                        try { Update-Task $row $row.title $row.completedAt -listId $listId;Refresh-Views;Set-Status '归属清单已保存在本机。' }
                        catch { Set-Status ('移动清单失败。'+$_.Exception.Message) }
                    })
                    [void]$sender.Items.Add($mi)
                }
            })
            $delete = [Windows.Controls.MenuItem]::new()
            $delete.Style=$main.FindResource('TaskMenuItem')
            $delete.Icon=[Windows.Controls.TextBlock]::new(); $delete.Icon.FontFamily=[Windows.Media.FontFamily]::new('Segoe MDL2 Assets'); $delete.Icon.FontSize=13; $delete.Icon.Text=[char]0xE74D
            $delete.Foreground=New-Brush '#A4293E'
            $delete.Header = '删除待办…'
            $delete.Tag = $task.id
            $delete.Add_Click({ param($sender, $e) Confirm-TaskDeletion $sender.Tag })
            [void]$actions.ContextMenu.Items.Add($delete)
            [void]$actions.ContextMenu.Items.Add($move)
            [Windows.Controls.DockPanel]::SetDock($actions, 'Right')
            [void]$layout.Children.Add($actions)
            if (-not $task.completedAt) {
                $reschedule = [Windows.Controls.Button]::new()
                $reschedule.Name = 'TaskRowDate'
                $reschedule.Content = $dateText
                $reschedule.Foreground = New-Brush $dateColor
                $reschedule.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'TaskRowAction')
                [Windows.Automation.AutomationProperties]::SetName($reschedule, "改期：$($task.title) · $dateText")
                $reschedule.ContextMenu = [Windows.Controls.ContextMenu]::new()
                $reschedule.ContextMenu.Placement = 'Bottom'
                $reschedule.ContextMenu.Style = $main.FindResource('TaskContextMenu')
                $reschedule.Add_Click({ param($sender,$e) Open-ButtonMenu $sender })
                foreach ($labelText in @('今天','明天','下周一')) {
                    $mi = [Windows.Controls.MenuItem]::new()
                    $mi.Style=$main.FindResource('TaskMenuItem')
                    $mi.Header = $labelText
                    $mi.Tag = $task.id
                    $mi.Add_Click({
                        param($sender,$e)
                        $item = Find-Task $sender.Tag
                        if (-not $item) { return }
                        $target = switch ($sender.Header) {
                            '今天' { [datetime]::Today }
                            '明天' { [datetime]::Today.AddDays(1) }
                            default { Get-NextMonday ([datetime]::Today) }
                        }
                        try {
                            $due = $target.ToString('yyyy-MM-dd')
                            if ($item.dueDate -eq $due) { return }
                            Update-Task $item $item.title $item.completedAt $due
                            Set-TaskUndo $item 'date' $due
                            Refresh-Views
                            Set-Status ('到期日已改为 ' + $target.ToString('yyyy-MM-dd'))
                        } catch { Set-Status ('改期失败。' + $_.Exception.Message) }
                    })
                    [void]$reschedule.ContextMenu.Items.Add($mi)
                }
                $otherDate = [Windows.Controls.MenuItem]::new()
                $otherDate.Style=$main.FindResource('TaskMenuItem')
                $otherDate.Header = '选择其他日期…'
                $otherDate.Tag = $task.id
                $otherDate.Add_Click({
                    param($sender, $eventArgs)
                    $item = Find-Task $sender.Tag
                    if ($item) {
                        Set-Editor $item
                        $main.FindName('DueDate').IsDropDownOpen = $true
                    }
                })
                [void]$reschedule.ContextMenu.Items.Add($otherDate)
                $reschedule.ToolTip = '选择到期日期'
                [Windows.Controls.DockPanel]::SetDock($reschedule, 'Right')
                [void]$layout.Children.Add($reschedule)
            }
        }

        $checkbox = [Windows.Controls.CheckBox]::new()
        $checkbox.Tag = $task.id
        $checkbox.IsChecked = [bool]$task.completedAt
        $checkbox.VerticalContentAlignment = 'Center'
        $checkbox.Padding = [Windows.Thickness]::new(9, 4, 10, 4)
        $label = [Windows.Controls.TextBlock]::new()
        $label.Text = $task.title
        if($listName){
            [void]$label.Inlines.Add([Windows.Documents.Run]::new('  '))
            $category=[Windows.Documents.Run]::new((' '+$listName+' '))
            $category.FontSize=11
            $category.Foreground=New-Brush '#21614E'
            $category.Background=New-Brush '#E1F0E6'
            [void]$label.Inlines.Add($category)
        }
        $label.FontSize = 15
        $label.TextWrapping = 'Wrap'
        if ($task.completedAt) {
            $label.Foreground = New-Brush '#58675D'
            $label.TextDecorations = [Windows.TextDecorations]::Strikethrough
        }
        $rowText = [Windows.Controls.StackPanel]::new()
        $rowText.VerticalAlignment = 'Center'
        [void]$rowText.Children.Add($label)
        if ($date -and ($compact -or $task.completedAt)) {
            $dateLabel = [Windows.Controls.TextBlock]::new()
            $dateLabel.Text = $dateText
            $dateLabel.FontSize = 11
            $dateLabel.Foreground = New-Brush $dateColor
            $dateLabel.Margin = [Windows.Thickness]::new(0, 2, 0, 0)
            [void]$rowText.Children.Add($dateLabel)
        }
        if (-not $compact -and ([int]$task.priority -gt 0 -or $task.notes)) {
            $details = [Windows.Controls.TextBlock]::new()
            $metadata = @()
            if ($task.priority) { $metadata += $(if ([int]$task.priority -eq 2) { '紧急' } else { '重要' }) }
            if ($task.notes) { $metadata += (([string]$task.notes) -replace '\s+', ' ') }
            $details.Text = $metadata -join ' · '
            $details.FontSize = 12
            $details.TextTrimming = 'CharacterEllipsis'
            $details.Foreground = New-Brush '#586F65'
            [void]$rowText.Children.Add($details)
        }
        if ($task.tags) {
            $tagLabel=[Windows.Controls.TextBlock]::new()
            $tagLabel.Text=@($task.tags | ForEach-Object { '#'+$_ }) -join '  '
            $tagLabel.Foreground=New-Brush '#21614E'; $tagLabel.FontSize=11; $tagLabel.TextTrimming='CharacterEllipsis'
            $tagLabel.Margin=[Windows.Thickness]::new(0,3,0,0)
            [void]$rowText.Children.Add($tagLabel)
        }
        if ($compact) {
            $checkbox.Content = $rowText
        } else {
            $checkbox.VerticalAlignment = 'Center'
            $checkbox.Margin = [Windows.Thickness]::new(0,0,7,0)
            $operation = if ($task.completedAt) { '重新打开' } else { '完成' }
            [Windows.Automation.AutomationProperties]::SetName($checkbox, "$operation $($task.title)")
            [Windows.Controls.DockPanel]::SetDock($checkbox, 'Left')
        }
        $checkbox.Add_Click({
            param($sender, $eventArgs)
            $task = Find-Task $sender.Tag
            $completedAt = $null
            if ($sender.IsChecked) { $completedAt = [DateTimeOffset]::UtcNow.ToString('o') }
            try {
                Update-Task $task $task.title $completedAt
                Set-TaskUndo $task 'completion' ([bool]$completedAt)
                Set-Status $(if ($script:syncState) { '已保存，等待同步' } else { '已保存到本机' })
            } catch {
                Set-Status ('保存失败。' + $_.Exception.Message)
                if ($script:mini -and $script:mini.IsActive) {
                    [void][Windows.MessageBox]::Show($script:mini, '无法保存待办，请重试。', '随身待办')
                }
                if ($SmokeDirectory) { throw }
            }
            Refresh-Views
        })
        [void]$layout.Children.Add($checkbox)
        if (-not $compact) {
            $titleButton = [Windows.Controls.Button]::new()
            $titleButton.Name = 'TaskRowTitle'
            $titleButton.Content = $rowText
            $titleButton.Tag = $task.id
            $titleButton.ToolTip = '编辑这条待办'
            $titleButton.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'TaskRowTitle')
            [Windows.Automation.AutomationProperties]::SetName($titleButton, "编辑：$($task.title)")
            $titleButton.Add_Click($editTask)
            [void]$layout.Children.Add($titleButton)
        }
        $row.Child = $layout
        $wanted.Add($row)
    }
    if ($page.pages -gt 1) {
        $pagerState=@{page=$page.page;pages=$page.pages;count=$page.count;key=$key;compact=$compact}
        $pagerKey="$key|$($page.page)|$($page.pages)|$($page.count)"
        $pager=$panel.Children | Where-Object { $_ -is [Windows.Controls.StackPanel] -and $_.Tag -ceq $pagerKey } | Select-Object -First 1
        if (-not $pager) { $pager=New-RowPager $pagerState {
            param($sender,$e)
            $script:rowPages[$sender.Tag.state.key]=$sender.Tag.target
            if ($sender.Tag.state.key -like 'browse/*') { $main.FindName('BrowseRows').Tag=$null }
            Refresh-Views -MainOnly:(-not $sender.Tag.state.compact)
            if ($sender.Tag.state.key -like 'main/*') { $main.FindName('MainTaskScroll').ScrollToTop() }
            elseif($sender.Tag.state.key -eq 'mini' -and $script:mini){$script:mini.FindName('MiniTaskScroll').ScrollToTop()}
        } }
        $wanted.Add($pager)
    }
    # Keep unchanged row controls (and their focus) in place, rather than rebuilding the list on each sync.
    $keep = [Collections.Generic.HashSet[Windows.UIElement]]::new()
    foreach ($row in $wanted) { [void]$keep.Add($row) }
    for ($i=$panel.Children.Count-1; $i -ge 0; $i--) {
        if (-not $keep.Contains($panel.Children[$i])) { $panel.Children.RemoveAt($i) }
    }
    for ($i=0; $i -lt $wanted.Count; $i++) {
        $row=$wanted[$i]
        if ($i -lt $panel.Children.Count -and [object]::ReferenceEquals($panel.Children[$i],$row)) { continue }
        $existing=$panel.Children.IndexOf($row)
        if ($existing -ge 0) { $panel.Children.RemoveAt($existing) }
        $panel.Children.Insert($i,$row)
    }
}

# Keep natural wheel navigation between bounded windows; the page dropdown gives direct random access.
function Move-TaskRowsOnWheel($scroll,$eventArgs) {
    $panel=if($scroll.Name -eq 'MainTaskScroll'){$main.FindName('TaskRows')}elseif($scroll.Name -eq 'MiniTaskScroll'){$script:mini.FindName('MiniRows')}
    if(-not $panel -or $panel.Tag -isnot [Collections.IDictionary] -or $panel.Tag.pages -le 1){return}
    $state=$panel.Tag
    $direction=if($eventArgs.Delta -lt 0 -and $scroll.VerticalOffset -ge $scroll.ScrollableHeight-1 -and $state.page -lt $state.pages-1){1}
        elseif($eventArgs.Delta -gt 0 -and $scroll.VerticalOffset -le 1 -and $state.page -gt 0){-1}else{0}
    if(-not $direction){return}
    $eventArgs.Handled=$true
    $script:rowPages[$state.key]=$state.page+$direction
    Refresh-Views -MainOnly:(-not $state.compact)
    $scroll.UpdateLayout()
    if($direction -gt 0){$scroll.ScrollToTop()}else{$scroll.ScrollToBottom()}
}

function Get-TaskDisplayOrder([object[]]$items,[datetime]$today=[datetime]::Today) {
    $deadline=$today.AddDays(3).ToString('yyyy-MM-dd')
    $items | Where-Object { $_ -and -not $_.archivedAt } |
        Sort-Object @{Expression={if($_.completedAt){3}elseif([int]$_.priority -gt 0){0}elseif($_.dueDate -and $_.dueDate -le $deadline){1}else{2}}},
            @{Expression={-[int]$_.priority}}, @{Expression={if($_.dueDate){[string]$_.dueDate}else{'9999'}}},
            @{Expression='createdAt';Descending=$true}, id
}
function Refresh-Views([switch]$MainOnly) {
    if ($script:searchRefreshTimer) { $script:searchRefreshTimer.Stop() }
    Set-ListControls
    $ordered=@(Get-TaskDisplayOrder $script:tasks)
    $pending=@($ordered | Where-Object {-not $_.completedAt})
    $done=@($ordered | Where-Object {$_.completedAt})
    $activeCount=$pending.Count+$done.Count
    $main.FindName('Remaining').Text = [string]$pending.Count
    $main.FindName('CompletedSummary').Text = "已完成 $($done.Count) 项 · 共 $activeCount 项"
    $bar = $main.FindName('Completion')
    $maximum = [Math]::Max(1, $activeCount)
    if ($bar.Maximum -ne $maximum) { $bar.Maximum = $maximum }
    if ($bar.Value -ne $done.Count) { $bar.Value = $done.Count }

    $query = $searchBox.Text.Trim()
    $globalSearch = [bool]$query -and $main.FindName('SearchScope').SelectedIndex -eq 1
    $viewKey = if ($globalSearch) { 'SearchAll' } else { switch ($script:filter) {
        'CalendarFilter' { 'CalendarFilter/' + $script:calendarDate.ToString('yyyy-MM-dd') }
        'BrowseFilter' { 'BrowseFilter/' + [string]$script:browseCards }
        default { $script:filter }
    } }
    $currentScroll = if ($script:filter -eq 'BrowseFilter' -and -not $globalSearch) { $main.FindName('BrowseScroll') } else { $main.FindName('MainTaskScroll') }
    if (-not $script:viewOffsets) { $script:viewOffsets=@{} }
    if ($script:paintedView -and $script:paintedScroll) {
        $script:viewOffsets[$script:paintedView] = $script:paintedScroll.VerticalOffset
    }
    $calendarOpen = $script:filter -eq 'CalendarFilter' -and -not $globalSearch
    $browseOpen = $script:filter -eq 'BrowseFilter' -and -not $globalSearch
    $main.FindName('MainCalendarPanel').Visibility = if ($calendarOpen) { 'Visible' } else { 'Collapsed' }
    $main.FindName('CalendarSelectionSummary').Visibility = if ($calendarOpen) { 'Visible' } else { 'Collapsed' }
    $main.FindName('CalendarTaskSection').Visibility = if ($calendarOpen) { 'Visible' } else { 'Collapsed' }
    if ($calendarOpen) { Update-PhoneCalendarView } else { $main.FindName('PhoneCalendarPanel').Visibility = 'Collapsed' }
    $main.FindName('OverviewRegion').Visibility = if ($calendarOpen -or $browseOpen) { 'Collapsed' } else { 'Visible' }
    $main.FindName('BrowseToolbar').Visibility = if ($browseOpen) { 'Visible' } else { 'Collapsed' }
    $main.FindName('BrowseScroll').Visibility = if ($browseOpen) { 'Visible' } else { 'Collapsed' }
    $main.FindName('MainTaskScroll').Visibility = if ($browseOpen) { 'Collapsed' } else { 'Visible' }
    $visibleTasks = switch ($script:filter) {
        'OpenFilter' { $pending }
        'DoneFilter' { $done }
        'TodayFilter' { $pending | Where-Object { (Read-TaskDueDate $_) -eq [DateTime]::Today } }
        'CalendarFilter' { @($pending + $done) | Where-Object { (Read-TaskDueDate $_) -eq $script:calendarDate } }
        'OverdueFilter' {
            $pending | Where-Object {
                $date = Read-TaskDueDate $_
                $date -and $date -lt [DateTime]::Today
            }
        }
        default { $pending; $done }
    }
    if ($query) {
        $searchScope = if ($globalSearch) { @($pending + $done) } else { @($visibleTasks) }
        $visibleTasks = $searchScope | Where-Object {
            Test-TaskTagMatch $_ $query
        }
    }
    foreach ($name in $taskFilters) {
        $filterButton = $main.FindName($name)
        $filterButton.Background = New-Brush 'Transparent'
        $filterButton.Foreground = New-Brush '#4B6157'
        $filterButton.FontWeight = 'Normal'
        if ($name -eq $script:filter) {
            $filterButton.Background = $main.FindName('Overview').Background
            $filterButton.Foreground = $main.FindName('BrandMark').Background
            $filterButton.FontWeight = 'SemiBold'
            $main.FindName('ViewTitle').Text = [string]$filterButton.Content
        }
    }
    if ($query) { $main.FindName('ViewTitle').Text = if ($globalSearch) { '全部待办搜索结果' } else { '当前清单搜索结果' } }
    $visible = @($visibleTasks | Where-Object { $null -ne $_ })
    if ($browseOpen) {
        $browseKey = "$( $script:browseCards )|$($script:browseKey)|$($script:phoneCalendarRevision)|$query|$($script:listControlKey)|" + (@($visible | ForEach-Object { "$($_.id)/$($_.updatedAt)" }) -join '|')
        if ($main.FindName('BrowseRows').Tag -cne $browseKey) {
            Show-BrowseTasks $visible
            $main.FindName('BrowseRows').Tag = "$( $script:browseCards )|$($script:browseKey)|$($script:phoneCalendarRevision)|$query|$($script:listControlKey)|" + (@($visible | ForEach-Object { "$($_.id)/$($_.updatedAt)" }) -join '|')
        }
    }
    else { Add-TaskRows ($main.FindName('TaskRows')) $visible $false }
    if ($calendarOpen) {
        $main.FindName('CalendarSelectionSummary').Text = "$($script:calendarDate.ToString('M月d日'))到期 · $($visible.Count) 项"
        Show-Calendar $main $true
    }
    if ($script:viewOffsets.ContainsKey($viewKey)) {
        $currentScroll.ScrollToVerticalOffset([double]$script:viewOffsets[$viewKey])
    } elseif ($script:paintedView -ne $viewKey) { $currentScroll.ScrollToTop() }
    $script:paintedView=$viewKey
    $script:paintedScroll=$currentScroll

    # Searching or switching a main-window view does not change desktop card data.
    if ($MainOnly) { return }
    if ($script:mini) {
        $script:mini.FindName('MiniSummary').Text = "$($pending.Count) 项待完成"
        $script:mini.FindName('MiniSyncStatus').Text = if ($script:syncState) { $main.FindName('MainSyncStatus').Text }
        else { '' }
        Add-TaskRows ($script:mini.FindName('MiniRows')) $pending $true
    }
    if ($script:cards.ContainsKey('calendar')) { Show-Calendar $script:cards['calendar'] }
}

function Get-BrowseDateLabel([string]$key) {
    if ($key -eq '~') { return '未设到期日' }
    $date = [DateTime]::ParseExact($key, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $date.ToString('yyyy年M月d日 · ddd', [Globalization.CultureInfo]::GetCultureInfo('zh-CN'))
}

function Add-BrowseGroup($panel, [string]$key, [object[]]$items, [bool]$card, [string[]]$events = @()) {
    $body = [Windows.Controls.StackPanel]::new()
    $section = [Windows.Controls.Border]::new()
    $section.Child = $body
    $section.Margin = [Windows.Thickness]::new(0, 0, 4, 14)
    if ($card) {
        $section.Padding = [Windows.Thickness]::new(16)
        $section.Background = New-Brush '#F0F6F1'
        $section.BorderBrush = New-Brush '#DCE8DF'
        $section.BorderThickness = [Windows.Thickness]::new(1)
        $section.CornerRadius = [Windows.CornerRadius]::new(15)
    }
    $title = [Windows.Controls.TextBlock]::new()
    $title.Text = Get-BrowseDateLabel $key
    $title.FontWeight = 'SemiBold'
    $title.FontSize = if ($card) { 22 } else { 16 }
    $title.Margin = [Windows.Thickness]::new(4, 2, 4, 4)
    [void]$body.Children.Add($title)
    $completed = @($items | Where-Object completedAt).Count
    $summary = [Windows.Controls.TextBlock]::new()
    $summary.Text = "$($items.Count - $completed) 项待完成 · $completed 项已完成"
    $summary.Foreground = New-Brush '#536B60'
    $summary.Margin = [Windows.Thickness]::new(4, 0, 4, 8)
    [void]$body.Children.Add($summary)
    if ($card -and $items.Count) {
        $progress = [Windows.Controls.ProgressBar]::new()
        $progress.Minimum = 0
        $progress.Maximum = $items.Count
        $progress.Value = $completed
        $progress.Height = 6
        $progress.Margin = [Windows.Thickness]::new(4, 0, 4, 10)
        $progress.Foreground = New-Brush '#17604E'
        [void]$body.Children.Add($progress)
    }
    if ($items.Count -or -not $events.Count) {
        $rows = [Windows.Controls.StackPanel]::new()
        $rows.Tag="browse/$key"
        Add-TaskRows $rows $items $false
        [void]$body.Children.Add($rows)
    }
    if ($events.Count) {
        $eventHeading = [Windows.Controls.TextBlock]::new()
        $eventHeading.Text = "手机系统日程 · $($events.Count)"
        $eventHeading.FontWeight = 'SemiBold'
        $eventHeading.Margin = [Windows.Thickness]::new(4, 8, 4, 6)
        [void]$body.Children.Add($eventHeading)
        foreach ($event in $events) {
            $entry = [Windows.Controls.TextBlock]::new()
            $entry.Text = $event
            $entry.TextWrapping = 'Wrap'
            $entry.Margin = [Windows.Thickness]::new(6, 3, 4, 4)
            $entry.Foreground = New-Brush '#365D50'
            [void]$body.Children.Add($entry)
        }
    }
    [void]$panel.Children.Add($section)
}

function Show-BrowseTasks([object[]]$items) {
    $todayKey = [DateTime]::Today.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $groups = @{ $todayKey = [Collections.Generic.List[object]]::new() }
    foreach ($task in $items) {
        $key = if ($task.dueDate) { [string]$task.dueDate } else { '~' }
        if (-not $groups.ContainsKey($key)) { $groups[$key] = [Collections.Generic.List[object]]::new() }
        $groups[$key].Add($task)
    }
    $events = Get-PhoneCalendarBrowseDays $script:phoneCalendarEvents ([DateTime]::Today) $searchBox.Text.Trim()
    foreach ($key in $events.Keys) {
        if (-not $groups.ContainsKey($key)) { $groups[$key] = [Collections.Generic.List[object]]::new() }
    }
    $script:browseKeys = @($groups.Keys | Where-Object { $_ -ne '~' } | Sort-Object)
    if ($groups.ContainsKey('~')) { $script:browseKeys += '~' }
    if ($script:browseKey -notin $script:browseKeys) { $script:browseKey = $todayKey }
    $position = [Array]::IndexOf($script:browseKeys, $script:browseKey)
    $cards = $script:browseCards
    $main.FindName('BrowsePrevious').IsEnabled = $cards -and $position -gt 0
    $main.FindName('BrowseNext').IsEnabled = $cards -and $position -lt ($script:browseKeys.Count - 1)
    $main.FindName('BrowseToday').IsEnabled = $cards -and $script:browseKey -ne $todayKey
    $main.FindName('BrowseCards').FontWeight = if ($cards) { 'SemiBold' } else { 'Normal' }
    $main.FindName('BrowseList').FontWeight = if ($cards) { 'Normal' } else { 'SemiBold' }
    $panel = $main.FindName('BrowseRows')
    if (-not $script:rowPages) { $script:rowPages=@{} }
    $panel.Children.Clear()
    if ($cards) {
        $key = $script:browseKey
        Add-BrowseGroup $panel $key ($groups[$key].ToArray()) $true $events[$key]
    }
    else {
        $dateGroups=@($script:browseKeys | Where-Object { $groups[$_].Count -gt 0 -or $events.ContainsKey($_) })
        $groupPage=Get-TaskRowPage $dateGroups ([int]$script:rowPages['browse-groups']) 5
        $script:rowPages['browse-groups']=$groupPage.page
        foreach ($key in $groupPage.rows) {
            Add-BrowseGroup $panel $key ($groups[$key].ToArray()) $false $events[$key]
        }
        if ($groupPage.pages -gt 1) {
            $groupState=@{page=$groupPage.page;pages=$groupPage.pages;count=$groupPage.count;key='browse-groups'}
            [void]$panel.Children.Add((New-RowPager $groupState {
                param($sender,$e)
                $script:rowPages['browse-groups']=$sender.Tag.target
                $main.FindName('BrowseRows').Tag=$null
                Refresh-Views -MainOnly
                $main.FindName('BrowseScroll').ScrollToTop()
            }))
        }
        if (-not $panel.Children.Count) { Add-TaskRows $panel @() $false }
    }
}

function Read-HolidayCalendar {
    $years = @{}
    $days = @{}
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $schedule = Read-AppResource 'Holidays.json' | ConvertFrom-Json
    foreach ($notice in $schedule) {
        $years[[int]$notice.year] = $notice.source
        foreach ($holiday in $notice.holidays) {
            $start = [DateTime]::ParseExact($holiday.start, 'yyyy-MM-dd', $culture)
            $end = [DateTime]::ParseExact($holiday.end, 'yyyy-MM-dd', $culture)
            for ($date = $start; $date -le $end; $date = $date.AddDays(1)) {
                $days.Add($date, @{ name = $holiday.name; marker = '休'; detail = '放假' })
            }
            foreach ($workday in $holiday.workdays) {
                $date = [DateTime]::ParseExact($workday, 'yyyy-MM-dd', $culture)
                $days.Add($date, @{ name = $holiday.name; marker = '班'; detail = '调休上班' })
            }
        }
    }
    @{ years = $years; days = $days }
}

function Select-CalendarDate([DateTime]$date) {
    $previous = $script:calendarDate
    $script:calendarDate = $date.Date
    $script:calendarMonth = $date.Date.AddDays(1 - $date.Day)
    if (-not $script:editingId -and (-not $dateInput.SelectedDate -or $dateInput.SelectedDate -eq $previous)) {
        $dateInput.SelectedDate = $script:calendarDate
    }
    Refresh-Views -MainOnly
}

function Invoke-CalendarCell($cell) {
    $window = [Windows.Window]::GetWindow($cell)
    if ($window -eq $main) { Select-CalendarDate $cell.Tag }
    elseif ($window) {
        $selected = [datetime]$cell.Tag
        $window.FindName('CalendarDays').Tag = $selected
        $window.DataContext = $selected.Date.AddDays(1 - $selected.Day)
        Show-Calendar $window
        $active = $window.FindName('CalendarDays').Children | Where-Object Tag -eq $selected | Select-Object -First 1
        if ($active -and $window.IsVisible) { [void]$active.Focus() }
    }
}

function Show-Calendar($card, [bool]$mainView = $false) {
    if (-not $script:holidayCalendar) { $script:holidayCalendar = Read-HolidayCalendar }
    $month = if ($mainView) { $script:calendarMonth } else { $card.DataContext }
    $grid = $card.FindName('CalendarDays')
    $selected = if ($mainView) { $script:calendarDate } elseif (
        $grid.Tag -is [datetime] -and $grid.Tag.Year -eq $month.Year -and $grid.Tag.Month -eq $month.Month) {
        $grid.Tag
    } elseif ($month.Year -eq [datetime]::Today.Year -and $month.Month -eq [datetime]::Today.Month) {
        [datetime]::Today
    } else { $month }
    if (-not $mainView) { $grid.Tag = $selected }
    $first = $month.AddDays(-(([int]$month.DayOfWeek + 6) % 7))
    $last = $first.AddDays(41)
    $dueCounts = @{}
    $dateCache = @{}
    $selectedTasks = [Collections.Generic.List[string]]::new()
    foreach ($task in $script:tasks) {
        if ($task.archivedAt) { continue }
        $dateKey = [string]$task.dueDate
        if (-not $dateCache.ContainsKey($dateKey)) { $dateCache[$dateKey] = Read-TaskDueDate $task }
        $due = $dateCache[$dateKey]
        if ($due -and $due -ge $first -and $due -le $last) { $dueCounts[$due] = 1 + [int]$dueCounts[$due] }
        if (-not $mainView -and $due -eq $selected) {
            $status = if ($task.completedAt) { '已完成' } else { '待完成' }
            $selectedTasks.Add("$status  $($task.title)")
        }
    }
    $today = [datetime]::Today
    $dateCulture = [Globalization.CultureInfo]::InvariantCulture
    $eventDays = Get-PhoneCalendarBrowseDays $script:phoneCalendarEvents $today '' $first $last
    $selectedPhone = if (-not $mainView) {
        @($eventDays[$selected.ToString('yyyy-MM-dd',$dateCulture)] | Where-Object { $_ })
    } else { @() }
    $counts = for ($i=0; $i -lt 42; $i++) {
        $day = $first.AddDays($i)
        "$([int]$dueCounts[$day])/$($eventDays[$day.ToString('yyyy-MM-dd',$dateCulture)].Count)"
    }
    $labelControl = $card.FindName('MonthLabel')
    $renderKey = ConvertTo-Json -Compress -Depth 4 -InputObject @(
        $month.ToString('yyyy-MM'), $selected.ToString('yyyy-MM-dd'), $today.ToString('yyyy-MM-dd'),
        ($counts -join ','), $selectedTasks.ToArray(), @($selectedPhone)
    )
    if ($grid.Children.Count -eq 42 -and $labelControl.Tag -ceq $renderKey) { return }
    $labelControl.Text = $month.ToString('yyyy 年 M 月')
    $details = $card.FindName('CalendarDetails')
    $details.Text = '休  放假    班  调休上班'
    $details.ToolTip = $script:holidayCalendar.years[$month.Year]
    if (-not $details.ToolTip) { $details.Text = "$($month.Year) 年放假调休安排未收录" }
    if ($mainView) {
        $selectedHoliday = $script:holidayCalendar.days[$script:calendarDate]
        if ($selectedHoliday) { $details.Text += "`n$($selectedHoliday.name) · $($selectedHoliday.detail)" }
    }
    if ($grid.Children.Count -ne 42) { $grid.Children.Clear() }

    if (-not $mainView) {
        $summary = $card.FindName('MiniCalendarSelection')
        $lunarDate = Get-LunarCalendarLabel $selected
        $summary.Text = $selected.ToString('M月d日')
        if ($lunarDate) { $summary.Text += " · 农历$($lunarDate.full)" }
        if ($lunarDate.term) { $summary.Text += " · $($lunarDate.term)" }
        $selectedHoliday = $script:holidayCalendar.days[$selected]
        if ($selectedHoliday) { $summary.Text += " · $($selectedHoliday.name)$($selectedHoliday.detail)" }
        $taskRows = $selectedTasks.ToArray()
        $taskList = $card.FindName('MiniCalendarTaskRows')
        $taskList.Text = $taskRows -join [Environment]::NewLine
        $taskList.Visibility = if ($taskRows.Count) { 'Visible' } else { 'Collapsed' }
        $phoneRows = @($selectedPhone | Where-Object { $_ })
        $card.FindName('MiniCalendarPhonePanel').Visibility = if ($phoneRows.Count) { 'Visible' } else { 'Collapsed' }
        $card.FindName('MiniCalendarPhoneRows').Text = $phoneRows -join [Environment]::NewLine
        $summary.Visibility = if ($taskRows.Count -or $phoneRows.Count) { 'Visible' } else { 'Collapsed' }
    }
    for ($offset = 0; $offset -lt 42; $offset++) {
        $date = $first.AddDays($offset)
        $cellKey = "$($month.ToString('yyyy-MM'))|$($date.ToString('yyyy-MM-dd'))|$($date -eq $selected)|$($date -eq $today)|$([int]$dueCounts[$date])|$($eventDays[$date.ToString('yyyy-MM-dd',$dateCulture)].Count)"
        $oldCell = if ($grid.Children.Count -eq 42) { $grid.Children[$offset] } else { $null }
        if ($oldCell -and $oldCell.Uid -ceq $cellKey) { continue }
        $label = [Windows.Controls.TextBlock]::new()
        $label.Text = [string]$date.Day
        if ($mainView) { $label.FontSize = 15 }
        $label.HorizontalAlignment = 'Center'
        $label.VerticalAlignment = 'Center'
        if ($date.Month -ne $month.Month) { $label.Foreground = New-Brush '#65776E' }
        $cell = [Windows.Controls.Border]::new()
        $cell.Child = $label
        $cell.Tag = $date
        $cell.Margin = [Windows.Thickness]::new(1)
        $cell.CornerRadius = [Windows.CornerRadius]::new(6)
        $cell.Background = New-Brush 'Transparent'
        $holiday = $script:holidayCalendar.days[$date]
        if ($holiday) {
            $content = [Windows.Controls.StackPanel]::new()
            $content.Orientation = 'Horizontal'
            $content.HorizontalAlignment = 'Center'
            $content.VerticalAlignment = 'Center'
            $badge = [Windows.Controls.TextBlock]::new()
            $badge.Text = $holiday.marker
            $badge.FontSize = 10
            $badge.FontWeight = 'SemiBold'
            $badge.VerticalAlignment = 'Center'
            $badge.Margin = [Windows.Thickness]::new(2, 0, 0, 0)
            $badge.Foreground = New-Brush '#A4293E'
            $cell.Background = New-Brush '#B9F9DBE0'
            if ($holiday.marker -eq '班') {
                $badge.Foreground = New-Brush '#754414'
                $cell.Background = New-Brush '#BDF5E3CC'
            }
            $cell.Child = $content
            [void]$content.Children.Add($label)
            [void]$content.Children.Add($badge)
            $cell.ToolTip = "$($date.ToString('M月d日')) · $($holiday.name)$($holiday.detail)"
        }
        if ($null -ne $date) {
            $count = [int]$dueCounts[$date]
            $dateKey = $date.ToString('yyyy-MM-dd', $dateCulture)
            $eventCount = $eventDays[$dateKey].Count
            $cell.ToolTip = if ($holiday) { "$($cell.ToolTip) · $count 项到期" }
            else { "$($date.ToString('M月d日')) · $count 项到期" }
            if ($eventCount) { $cell.ToolTip += " · $eventCount 条手机系统日程" }
            $lunar = Get-LunarCalendarLabel $date
            if ($lunar) {
                $cell.ToolTip += " · 农历$($lunar.full)"
                if ($lunar.term) { $cell.ToolTip += " · $($lunar.term)" }
            }
            if ($count -or $eventCount -or $lunar) {
                $dots = [Windows.Controls.StackPanel]::new()
                $dots.Orientation = 'Horizontal'
                $dots.HorizontalAlignment = 'Center'
                $colors = @()
                if ($count) { $colors += '#17604E' }
                if ($eventCount) { $colors += '#25658A' }
                foreach ($color in $colors) {
                    $dot = [Windows.Shapes.Ellipse]::new()
                    $dot.Width = 5
                    $dot.Height = 5
                    $dot.Margin = [Windows.Thickness]::new(2, 2, 2, 0)
                    $dot.Fill = New-Brush $color
                    [void]$dots.Children.Add($dot)
                }
                $dateStack = [Windows.Controls.StackPanel]::new()
                $dateStack.VerticalAlignment = 'Center'
                $dateContent = $cell.Child
                $cell.Child = $null
                [void]$dateStack.Children.Add($dateContent)
                if ($lunar) {
                    $lunarText = [Windows.Controls.TextBlock]::new()
                    $lunarText.Text = if ($lunar.term) { $lunar.term } else { $lunar.day }
                    $lunarText.FontSize = if ($mainView) { 10 } else { 9 }
                    $lunarText.HorizontalAlignment = 'Center'
                    $lunarText.TextTrimming = 'CharacterEllipsis'
                    $lunarText.Foreground = New-Brush $(if ($lunar.term) { '#17604E' } else { '#526F60' })
                    if ($date.Month -ne $month.Month) { $lunarText.Opacity = 0.55 }
                    [void]$dateStack.Children.Add($lunarText)
                }
                if ($count -or $eventCount) { [void]$dateStack.Children.Add($dots) }
                $cell.Child = $dateStack
            }
        }
        if ($cell.ToolTip) {
            [Windows.Automation.AutomationProperties]::SetName($cell, $cell.ToolTip)
            $cell.Cursor = 'Hand'
            $cell.Focusable = $true
            $cell.Add_MouseLeftButtonUp({
                param($sender, $eventArgs)
                Invoke-CalendarCell $sender
            })
            $cell.Add_KeyDown({
                param($sender, $eventArgs)
                if ($eventArgs.Key -in @('Return', 'Space')) {
                    $fromMain = [Windows.Window]::GetWindow($sender) -eq $main
                    Invoke-CalendarCell $sender
                    if ($fromMain) {
                        $activeCell = $main.FindName('CalendarDays').Children | Where-Object Tag -eq $script:calendarDate | Select-Object -First 1
                        if ($activeCell) { [void]$activeCell.Focus() }
                    }
                    $eventArgs.Handled = $true
                }
            })
        }
        if ($date -eq $selected) {
            $cell.BorderBrush = New-Brush '#17604E'
            $cell.BorderThickness = [Windows.Thickness]::new(2)
            if (-not $holiday) { $cell.Background = New-Brush '#D6E9E0' }
            $label.FontWeight = 'SemiBold'
        } elseif ($date -eq [DateTime]::Today) {
            $cell.BorderBrush = New-Brush '#315D50'
            $cell.BorderThickness = [Windows.Thickness]::new(1)
            if (-not $holiday -and -not $mainView) {
                $cell.Background = New-Brush '#315D50'
                $label.Foreground = New-Brush '#FFFFFF'
            }
            $label.FontWeight = 'SemiBold'
        }
        $cell.Uid = $cellKey
        if ($oldCell) {
            $restoreFocus = $oldCell.IsKeyboardFocusWithin
            $grid.Children.RemoveAt($offset)
            $grid.Children.Insert($offset,$cell)
            if ($restoreFocus -and $cell.IsVisible) { [void]$cell.Focus() }
        } else { [void]$grid.Children.Add($cell) }
    }
    $labelControl.Tag = $renderKey
}

function Send-CardTask($card) {
    $entry = $card.FindName('QuickInput')
    $title = $entry.Text.Trim()
    if ($title) {
        Add-Task $title $null
        $entry.Clear()
        if ($script:filter -in @('DoneFilter', 'TodayFilter', 'OverdueFilter')) { $script:filter = 'OpenFilter' }
        Set-Status $(if ($script:syncState) { '已保存，等待同步' } else { '已保存到本机' })
        Refresh-Views
    }
}

function Send-CardSearch($card) {
    $keyword = $card.FindName('SearchInput').Text.Trim()
    if ($keyword) {
        Start-Process ('https://www.google.com/search?q=' + [Uri]::EscapeDataString($keyword))
    }
}

function Read-DesktopNote([string]$path) {
    if (-not [IO.File]::Exists($path)) { return '' }
    $note = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    if ($note.version -ne 1 -or $note.text -isnot [string]) { throw 'Invalid local note' }
    return $note.text
}

function Save-DesktopNote($state) {
    if ($state.editor.IsReadOnly -or $state.saved -ceq $state.editor.Text) { return $true }
    try {
        Write-Json $state.path @{version=1; text=$state.editor.Text}
        $state.saved = $state.editor.Text
        $state.status.Text = ''
        return $true
    } catch {
        $state.status.Text = '保存失败，内容仍在卡片中。'
        return $false
    }
}

function Initialize-NoteCard($card, [string]$path) {
    $editor = $card.FindName('NoteText')
    $status = $card.FindName('NoteStatus')
    try { $editor.Text = Read-DesktopNote $path }
    catch {
        $editor.IsReadOnly = $true
        $status.Text = '无法读取本机随记，原文件未修改。'
    }
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(450)
    $state = [pscustomobject]@{ editor=$editor; status=$status; timer=$timer; path=$path; saved=$editor.Text }
    $editor.Tag = $state
    $timer.Tag = $state
    $timer.Add_Tick({
        param($sender, $eventArgs)
        $sender.Stop()
        [void](Save-DesktopNote $sender.Tag)
    })
    $editor.Add_TextChanged({
        param($sender, $eventArgs)
        $sender.Tag.timer.Stop()
        if (-not $sender.IsReadOnly) { $sender.Tag.timer.Start() }
    })
    $card.Add_Closing({
        param($sender, $eventArgs)
        $note = $sender.FindName('NoteText').Tag
        $note.timer.Stop()
        if (-not (Save-DesktopNote $note)) { $eventArgs.Cancel = $true }
    })
}

function Update-MemoryCard($card) {
    $sample = [LocalPhysicalMemory]::Read()
    $percent = $card.FindName('MemoryPercent')
    $gauge = $card.FindName('MemoryGauge')
    $amounts = $card.FindName('MemoryAmounts')
    if (-not $sample) {
        $percent.Text = '—'
        $gauge.Visibility = 'Collapsed'
        $amounts.Text = '暂时无法读取系统内存。'
        return
    }
    $gauge.Visibility = 'Visible'
    $gauge.Value = $sample.Percent
    $percent.Text = '{0:0}%' -f $sample.Percent
    $amounts.Text = '已用 {0:0.0} / {1:0.0} GB · 可用 {2:0.0} GB' -f ($sample.Used / 1GB), ($sample.Total / 1GB), ($sample.Available / 1GB)
}

function Initialize-MemoryCard($card) {
    if (-not ('LocalPhysicalMemory' -as [type])) {
        Add-Type -Path (Join-Path $PSScriptRoot 'LocalPhysicalMemory.cs')
    }
    $timer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Background)
    $timer.Interval = [TimeSpan]::FromSeconds(3)
    $timer.Tag = $card
    $timer.Add_Tick({
        param($sender, $eventArgs)
        if ($sender.Tag -and $sender.Tag.IsVisible) { Update-MemoryCard $sender.Tag }
        else { $sender.Stop() }
    })
    $content = $card.FindName('MemoryContent')
    $content.Tag = $timer
    $card.Add_IsVisibleChanged({
        param($sender, $eventArgs)
        $clock = $sender.FindName('MemoryContent').Tag
        if (-not $clock) { return }
        if ($sender.IsVisible) {
            Update-MemoryCard $sender
            $clock.Start()
        } else { $clock.Stop() }
    })
    $card.Add_Closed({
        param($sender, $eventArgs)
        $panel = $sender.FindName('MemoryContent')
        if ($panel.Tag) {
            $panel.Tag.Stop()
            $panel.Tag.Tag = $null
            $panel.Tag = $null
        }
    })
}

function Get-NextDesktopEvent([object[]]$events, [datetime]$now = [datetime]::Now) {
    $nowUtc = $now.ToUniversalTime()
    $nearest = $null
    $nearestStart = [datetime]::MaxValue
    foreach ($event in $events) {
        if (-not $event -or $event.allDay -or $event.start -isnot [datetime]) { continue }
        $starts = $event.start.ToUniversalTime()
        if ($starts -le $nowUtc -or $starts -ge $nearestStart) { continue }
        $nearest = $event
        $nearestStart = $starts
    }
    if ($nearest) {
        $seconds = [long][Math]::Ceiling(($nearestStart - $nowUtc).TotalSeconds)
        $remaining = if ($seconds -lt 60) { "$seconds 秒" } else {
            $mins = [long][Math]::Ceiling($seconds / 60.0)
            $days = [long][Math]::Floor($mins / 1440.0)
            $hours = [long][Math]::Floor(($mins % 1440) / 60.0)
            $parts = @()
            if ($days) { $parts += "$days 天" }
            if ($hours) { $parts += "$hours 小时" }
            if ($mins % 60) { $parts += "$($mins % 60) 分钟" }
            $parts -join ' '
        }
        [pscustomobject]@{
            title = [string]$nearest.title
            starts = $nearestStart.ToLocalTime().ToString('M月d日 HH:mm')
            remaining = "还有 $remaining"
        }
    }
}

function Update-NextEventCard($card, [datetime]$now = [datetime]::Now) {
    $next = if ($script:account) { Get-NextDesktopEvent $script:phoneCalendarEvents $now }
    $headline = if ($next) { $next.title } else { '暂无即将开始的日程' }
    $subtext = if ($next) { $next.starts + ' · ' + $next.remaining } else { '' }
    $hint = if (-not $script:account) { '登录同一账号后查看手机日程' }
        elseif ($script:phoneCalendarStatus) { '同步暂不可用，显示上次读取结果' }
        else { '手机日程 · 只读' }
    foreach ($item in @(@('NextEventTitle',$headline), @('NextEventTime',$subtext), @('NextEventHint',$hint))) {
        $element = $card.FindName($item[0])
        if ($element.Text -cne $item[1]) { $element.Text = $item[1] }
    }
}

function ConvertTo-PomodoroMinutes($value) {
    $minutes = 0
    if ([int]::TryParse(([string]$value).Trim(), [ref]$minutes) -and $minutes -ge 1 -and $minutes -le 180) { return $minutes }
    return 0
}

function New-PomodoroState([string]$path = '') {
    $focus = 25
    $rest = 5
    if ($path -and [IO.File]::Exists($path)) {
        try {
            $saved = [IO.File]::ReadAllText($path) | ConvertFrom-Json
            if ($saved.version -eq 1) {
                $f = ConvertTo-PomodoroMinutes $saved.focusMinutes
                $r = ConvertTo-PomodoroMinutes $saved.breakMinutes
                if ($f -and $r) { $focus = $f; $rest = $r }
            }
        } catch {}
    }
    @{ phase = 'focus'; remaining = (60.0 * $focus); deadline = $null; focusMinutes = $focus; breakMinutes = $rest; settingsPath = $path }
}

function Get-PomodoroPhaseSeconds([string]$phase, $state) {
    if ($phase -eq 'break') { return (60.0 * $state.breakMinutes) }
    return (60.0 * $state.focusMinutes)
}

function Test-PomodoroCanChange($state) {
    $null -eq $state.deadline -and $state.remaining -eq (Get-PomodoroPhaseSeconds $state.phase $state)
}

function Set-PomodoroMinutes($state, $focusInput, $breakInput) {
    if (-not (Test-PomodoroCanChange $state)) { throw '请先重置这一轮，再更改时长。' }
    $focus = ConvertTo-PomodoroMinutes $focusInput
    $rest = ConvertTo-PomodoroMinutes $breakInput
    if (-not $focus -or -not $rest) { throw '请输入 1–180 之间的整数分钟。' }
    if ($state.settingsPath) {
        try { Write-Json $state.settingsPath @{version=1; focusMinutes=$focus; breakMinutes=$rest} }
        catch { throw '无法保存时长，原设置未更改。' }
    }
    $state.focusMinutes = $focus
    $state.breakMinutes = $rest
    $state.remaining = Get-PomodoroPhaseSeconds $state.phase $state
}

function Step-Pomodoro($state, [string]$action, [DateTimeOffset]$now) {
    $completed = $false
    if ($null -ne $state.deadline) {
        $remaining = ($state.deadline - $now).TotalSeconds
        if ($remaining -le 0) {
            $state.phase = if ($state.phase -eq 'focus') { 'break' } else { 'focus' }
            $state.remaining = Get-PomodoroPhaseSeconds $state.phase $state
            $state.deadline = $null
            $completed = $true
        } else {
            $state.remaining = $remaining
        }
    }
    switch ($action) {
        'toggle' {
            if (-not $completed) {
                if ($null -eq $state.deadline) { $state.deadline = $now.AddSeconds($state.remaining) }
                else { $state.deadline = $null }
            }
        }
        'reset' {
            $state.deadline = $null
            $state.remaining = Get-PomodoroPhaseSeconds $state.phase $state
        }
    }
    return $completed
}

function Paint-PomodoroCard($card, $state, [bool]$completed) {
    $seconds = [int][Math]::Ceiling($state.remaining)
    $card.FindName('PomodoroTime').Text = '{0:00}:{1:00}' -f [int][Math]::Floor($seconds / 60), ($seconds % 60)
    $card.FindName('PomodoroPhase').Text = if ($state.phase -eq 'focus') { "专注 · $($state.focusMinutes) 分钟" } else { "休息 · $($state.breakMinutes) 分钟" }
    $card.FindName('PomodoroDurationForm').IsEnabled = Test-PomodoroCanChange $state
    $card.FindName('PomodoroToggle').Content = if ($null -ne $state.deadline) { '暂停' }
        elseif ($state.remaining -lt (Get-PomodoroPhaseSeconds $state.phase $state)) { '继续' }
        else { '开始' }
    if ($completed) {
        $card.FindName('PomodoroStatus').Text = if ($state.phase -eq 'break') { '专注结束，可以休息了' } else { '休息结束，可以继续专注了' }
    }
}

function Update-PomodoroCard([string]$action = 'tick', $card = $null) {
    $completed = Step-Pomodoro $script:pomodoroState $action ([DateTimeOffset]::UtcNow)
    if ($null -eq $card -and $script:cards.ContainsKey('pomodoro')) { $card = $script:cards['pomodoro'] }
    if ($card) {
        if ($action -ne 'tick') { $card.FindName('PomodoroStatus').Text = '' }
        Paint-PomodoroCard $card $script:pomodoroState $completed
    }
    if ($completed -and -not $script:smokeMode) {
        try { [Media.SystemSounds]::Asterisk.Play() } catch {}
    }
    if ($null -eq $script:pomodoroState.deadline) { $script:pomodoroTimer.Stop() }
    elseif (-not $script:pomodoroTimer.IsEnabled) { $script:pomodoroTimer.Start() }
}

function Initialize-PomodoroCard($card) {
    if ($null -eq $script:pomodoroState) {
        $path = if ($dataDirectory) { Join-Path $dataDirectory 'pomodoro-settings.json' } else { '' }
        $script:pomodoroState = New-PomodoroState $path
    }
    $card.FindName('PomodoroFocusMinutes').Text = [string]$script:pomodoroState.focusMinutes
    $card.FindName('PomodoroBreakMinutes').Text = [string]$script:pomodoroState.breakMinutes
    $card.FindName('PomodoroApplyDuration').Add_Click({ param($sender, $eventArgs)
        $window = [Windows.Window]::GetWindow($sender)
        try {
            Set-PomodoroMinutes $script:pomodoroState $window.FindName('PomodoroFocusMinutes').Text $window.FindName('PomodoroBreakMinutes').Text
            Paint-PomodoroCard $window $script:pomodoroState $false
            $window.FindName('PomodoroStatus').Text = '时长已保存'
        } catch { $window.FindName('PomodoroStatus').Text = $_.Exception.Message }
    })
    if ($null -eq $script:pomodoroTimer) {
        $script:pomodoroTimer = [Windows.Threading.DispatcherTimer]::new()
        $script:pomodoroTimer.Interval = [TimeSpan]::FromMilliseconds(250)
        $script:pomodoroTimer.Add_Tick({ Update-PomodoroCard })
    }
    $card.FindName('PomodoroToggle').Add_Click({ param($sender, $eventArgs)
        Update-PomodoroCard 'toggle' ([Windows.Window]::GetWindow($sender))
    })
    $card.FindName('PomodoroReset').Add_Click({ param($sender, $eventArgs)
        Update-PomodoroCard 'reset' ([Windows.Window]::GetWindow($sender))
    })
    Update-PomodoroCard 'tick' $card
}

function Open-Card([string]$kind, [bool]$activate = $true) {
    if (-not $script:cards.ContainsKey($kind)) {
        $card = Open-Window 'Mini.xaml'
        $card.Tag = $kind
        $geometry = $script:layout
        $slot = 0
        if ($kind -ne 'todo') {
            $geometry = $script:layout.$kind
            $card.FindName('TodoContent').Visibility = 'Collapsed'
            $card.FindName('MiniSummary').Visibility = 'Collapsed'
            if ($kind -eq 'calendar') {
                $slot = 1
                $card.Title = $card.FindName('CardTitle').Text = '日历'
                $card.MinHeight = 250
                $card.FindName('CalendarContent').Visibility = 'Visible'
                foreach ($day in @('一', '二', '三', '四', '五', '六', '日')) {
                    $heading = [Windows.Controls.TextBlock]::new()
                    $heading.Text = $day
                    $heading.TextAlignment = 'Center'
                    [void]$card.FindName('Weekdays').Children.Add($heading)
                }
                foreach ($name in @('PrevMonth', 'NextMonth', 'CurrentMonth')) {
                    $card.FindName($name).Add_Click({
                        param($sender, $eventArgs)
                        $window = [Windows.Window]::GetWindow($sender)
                        $window.DataContext = switch ($sender.Name) {
                            'PrevMonth' { $window.DataContext.AddMonths(-1) }
                            'NextMonth' { $window.DataContext.AddMonths(1) }
                            'CurrentMonth' {
                                $today = [DateTime]::Today
                                $window.FindName('CalendarDays').Tag = $today
                                $today.AddDays(1 - $today.Day)
                            }
                        }
                        Show-Calendar $window
                    })
                }
                $card.DataContext = [DateTime]::Today.AddDays(1 - [DateTime]::Today.Day)
                Show-Calendar $card
            } elseif ($kind -eq 'note') {
                $slot = 3
                $card.Title = $card.FindName('CardTitle').Text = '随记'
                $card.MinHeight = 145
                $card.FindName('NoteContent').Visibility = 'Visible'
                Initialize-NoteCard $card (Join-Path $dataDirectory 'desktop-note.json')
            } elseif ($kind -eq 'memory') {
                $slot = 4
                $card.Title = $card.FindName('CardTitle').Text = '内存'
                $card.MinHeight = 140
                $card.FindName('MemoryContent').Visibility = 'Visible'
                Initialize-MemoryCard $card
            } elseif ($kind -eq 'pomodoro') {
                $slot = 5
                $card.Title = $card.FindName('CardTitle').Text = '番茄钟'
                $card.MinHeight = 185
                $card.FindName('PomodoroContent').Visibility = 'Visible'
                Initialize-PomodoroCard $card
            } elseif ($kind -eq 'nextEvent') {
                $slot = 6
                $card.Title = $card.FindName('CardTitle').Text = '下一场日程'
                $card.MinHeight = 135
                $card.FindName('NextEventContent').Visibility = 'Visible'
                Update-NextEventCard $card
            } else {
                $slot = 2
                $card.Title = $card.FindName('CardTitle').Text = '网页搜索'
                $card.MinHeight = 125
                $card.FindName('SearchContent').Visibility = 'Visible'
                $card.FindName('SearchButton').Add_Click({
                    param($sender, $eventArgs)
                    Send-CardSearch ([Windows.Window]::GetWindow($sender))
                })
                $card.FindName('SearchInput').Add_KeyDown({
                    param($sender, $eventArgs)
                    if ($eventArgs.Key -eq 'Return') {
                        $eventArgs.Handled = $true
                        Send-CardSearch ([Windows.Window]::GetWindow($sender))
                    }
                })
            }
        } else {
            $script:mini = $card
            Add-QuickTaskShortcut $card
            $card.FindName('UndoTaskChange').Add_Click({ Invoke-TaskUndo })
            Update-TaskUndoButtons
            $card.FindName('QuickAdd').Add_Click({
                param($sender, $eventArgs)
                $window = [Windows.Window]::GetWindow($sender)
                try { Send-CardTask $window }
                catch {
                    if ($script:smokeMode) { throw }
                    [void][Windows.MessageBox]::Show($window, ('无法保存待办。' + $_.Exception.Message), '随身待办')
                }
            })
            $card.FindName('QuickInput').Add_KeyDown({
                param($sender, $eventArgs)
                if ($eventArgs.Key -eq 'Return') {
                    $eventArgs.Handled = $true
                    $button = [Windows.Window]::GetWindow($sender).FindName('QuickAdd')
                    $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                }
            })
        }

        $area = [Windows.SystemParameters]::WorkArea
        $card.Width = [Math]::Min($area.Width, [double]$geometry.width)
        $card.Height = [Math]::Min($area.Height, [double]$geometry.height)
        $card.Left = [Math]::Max($area.Left, $area.Right - $card.Width - 24)
        $card.Top = $area.Top + 24
        if ($slot -eq 1) { $card.Left = [Math]::Max($area.Left, $card.Left - 364) }
        if ($slot -eq 2) {
            $searchTop = $area.Top + 44 + [double]$script:layout.height
            $card.Top = [Math]::Max($area.Top, [Math]::Min($searchTop, $area.Bottom - $card.Height - 24))
        }
        if ($slot -eq 3) {
            $card.Left = [Math]::Max($area.Left, $card.Left - 364)
            $noteTop = $area.Top + 44 + [double]$script:layout.calendar.height
            $card.Top = [Math]::Max($area.Top, [Math]::Min($noteTop, $area.Bottom - $card.Height - 24))
        }
        if ($slot -eq 4) {
            $memoryLeft = $card.Left - 728
            if ($memoryLeft -ge $area.Left) { $card.Left = $memoryLeft }
            else {
                $memoryTop = $area.Top + 64 + [double]$script:layout.height + [double]$script:layout.search.height
                $card.Top = [Math]::Max($area.Top, [Math]::Min($memoryTop, $area.Bottom - $card.Height - 24))
            }
        }
        if ($slot -eq 6) {
            $card.Left = [Math]::Max($area.Left, $card.Left - 364)
            $eventTop = $area.Top + 64 + [double]$script:layout.calendar.height + [double]$script:layout.note.height
            $card.Top = [Math]::Max($area.Top, [Math]::Min($eventTop, $area.Bottom - $card.Height - 24))
        }
        if ($slot -eq 5) {
            $timerLeft = $card.Left - 728
            $timerTop = $area.Top + 44 + [double]$script:layout.memory.height
            if ($timerLeft -ge $area.Left) { $card.Left = $timerLeft }
            else { $timerTop += 40 + [double]$script:layout.height + [double]$script:layout.search.height }
            $card.Top = [Math]::Max($area.Top, [Math]::Min($timerTop, $area.Bottom - $card.Height - 24))
        }
        $system = [Windows.SystemParameters]
        if ($null -ne $geometry.left -and $geometry.left -ge $system::VirtualScreenLeft -and
            $geometry.left -lt ($system::VirtualScreenLeft + $system::VirtualScreenWidth - 100) -and
            $geometry.top -ge $system::VirtualScreenTop -and
            $geometry.top -lt ($system::VirtualScreenTop + $system::VirtualScreenHeight - 60)) {
            $card.Left = $geometry.left
            $card.Top = $geometry.top
        }
        if (-not $script:smokeMode) {
            $currentMonitors=Get-CardMonitorTopology
            if ($currentMonitors) {
                [void](Update-CardMonitorTopology $currentMonitors)
                Set-CardMonitorPosition $card $currentMonitors $true
                if (-not (Find-CardMonitorPosition $currentMonitors $kind)) {
                    Save-CardMonitorPosition $currentMonitors $kind $card.Left $card.Top
                }
            }
        }
        $surface = $card.FindName('CardSurface')
        $surface.ContextMenu.PlacementTarget = $surface
        foreach ($action in $surface.ContextMenu.Items) {
            if ($action -is [Windows.Controls.MenuItem]) {
                if ($action.Tag -eq 'resize') {
                    $action.IsChecked = $card.FindName('CardResize').Visibility -eq 'Visible'
                }
                $action.Add_Click({
                    param($sender, $eventArgs)
                    $window = [Windows.Window]::GetWindow($sender.Parent.PlacementTarget)
                    switch ($sender.Tag) {
                        'main' { Restore-MainWindow }
                        'resize' {
                            $window.FindName('CardResize').Visibility = if ($sender.IsChecked) { 'Visible' } else { 'Collapsed' }
                        }
                        'hide' { $window.Close() }
                        'pin' { Save-CardLayer $(if ($sender.IsChecked) { 'pin' } else { 'normal' }) }
                        'bottom' { Save-CardLayer $(if ($sender.IsChecked) { 'bottom' } else { 'normal' }) }
                        'normal' { Save-CardLayer 'normal' }
                    }
                })
            }
        }
        $card.Add_SourceInitialized({
            param($sender, $eventArgs)
            $source = [Windows.Interop.HwndSource]::FromHwnd([Windows.Interop.WindowInteropHelper]::new($sender).Handle)
            if ($source -is [Windows.Interop.HwndSource]) {
                if ($null -ne $script:desktopCardHandles) { $script:desktopCardHandles[$source.Handle] = $sender }
                $source.AddHook([Windows.Interop.HwndSourceHook]{
                    param($hwnd, $msg, $wParam, $lParam, [ref]$handled)
                    if ($msg -eq 0x0046 -and $script:layout.onDesktop) {
                        [CardStacking]::KeepBelowOrdinaryWindows($hwnd, $lParam)
                    }
                    if ($msg -eq 0x0082) { # WM_NCDESTROY
                        if ($null -ne $script:desktopCardHandles) {
                            $known=$script:desktopCardHandles[$hwnd]
                            if ($known -and -not $script:closingMain -and $script:layout.onDesktop -and [CardStacking]::WasHosted($hwnd)) {
                                $script:desktopRecover[[string]$known.Tag] = $known
                            }
                            $script:desktopCardHandles.Remove($hwnd)
                        }
                        [CardStacking]::Forget($hwnd)
                    }
                    return [IntPtr]::Zero
                })
            }
        })
        $card.FindName('DragHandle').Add_MouseLeftButtonDown({
            param($sender, $eventArgs)
            if ($eventArgs.LeftButton -ne 'Pressed') { return }
            $window=[Windows.Window]::GetWindow($sender)
            $window.DragMove()
            if (-not $script:smokeMode) {
                Save-OpenCardMonitorPosition $window
                try { Write-Json $layoutFile $script:layout } catch { Set-Status '无法保存卡片位置。' }
            }
        })
        $card.FindName('CardResize').Add_DragDelta({
            param($sender, $eventArgs)
            $window = [Windows.Window]::GetWindow($sender)
            $window.Width = [Math]::Max($window.MinWidth, $window.Width + $eventArgs.HorizontalChange)
            $window.Height = [Math]::Max($window.MinHeight, $window.Height + $eventArgs.VerticalChange)
        })
        $card.FindName('CardResize').Add_DragCompleted({
            param($sender, $eventArgs)
            $window = [Windows.Window]::GetWindow($sender)
            if ($eventArgs.Canceled -or -not $window) { return }
            $geometry = $script:layout
            if ($window.Tag -ne 'todo') { $geometry = $script:layout.($window.Tag) }
            $geometry.width = $window.Width
            $geometry.height = $window.Height
            if (-not $script:smokeMode) { Save-OpenCardMonitorPosition $window }
            try { Write-Json $layoutFile $script:layout }
            catch { Set-Status '无法保存卡片尺寸。' }
        })
        $card.Add_Closing({
            param($sender, $eventArgs)
            if ($eventArgs.Cancel) { return }
            if (-not $script:smokeMode) { Save-OpenCardMonitorPosition $sender }
            $handle = [Windows.Interop.WindowInteropHelper]::new($sender).Handle
            if ($handle -ne [IntPtr]::Zero) { [void][CardStacking]::TryUnhost($handle) }
            $geometry = $script:layout
            if ($sender.Tag -ne 'todo') { $geometry = $script:layout.($sender.Tag) }
            $geometry.left = $sender.Left
            $geometry.top = $sender.Top
            $geometry.width = $sender.ActualWidth
            $geometry.height = $sender.ActualHeight
            if (-not $script:closingMain) {
                $script:layout.openCards = @($script:layout.openCards | Where-Object { $_ -ne $sender.Tag })
            }
            try { Write-Json $layoutFile $script:layout }
            catch { Set-Status '无法保存卡片位置。' }
        })
        $card.Add_Closed({
            param($sender, $eventArgs)
            $script:cards.Remove([string]$sender.Tag)
            if ($sender.Tag -eq 'todo') { $script:mini = $null }
        })
        $script:cards[$kind] = $card
        if ($kind -notin $script:layout.openCards) {
            $script:layout.openCards = @($script:layout.openCards) + $kind
        }
    }
    Set-Appearance
    $window = $script:cards[$kind]
    $window.ShowActivated = $activate -and -not $script:layout.onDesktop
    $window.Show()
    if ($script:layout.onDesktop) { Set-CardLayer $window }
    elseif ($activate) { [void]$window.Activate() }
}

$acquired = $false
try {
    if ($mutex) {
        try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) {
            [void][Windows.MessageBox]::Show('随身待办已经在运行。', '随身待办')
            return
        }
    }

    $script:syncBusy = $false
    Open-TaskProfile $script:dataFile
    $script:filter = 'AllFilter'
    $script:editingId = $null
    $script:mini = $null
    $script:cards = @{}
    $script:closingMain = $false
    $script:exitRequested = $false
    $script:trayIcon = $null
    $script:trayHidePending = $false
    $script:account = $null
    $script:holidayCalendar = $null
    $script:calendarDate = [DateTime]::Today
    $script:calendarMonth = $script:calendarDate.AddDays(1 - $script:calendarDate.Day)
    $script:browseCards = $true
    $script:browseKey = ''
    $script:browseKeys = @()
    $script:layout = Get-DefaultLayout
    $script:layout | Add-Member -NotePropertyName quickHotkey -NotePropertyValue 1
    if ([IO.File]::Exists($layoutFile)) {
        $savedLayout = Get-Content -LiteralPath $layoutFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($property in $script:layout.PSObject.Properties) {
            if ($savedLayout.PSObject.Properties[$property.Name]) {
                $property.Value = $savedLayout.($property.Name)
            }
        }
        if (-not $savedLayout.PSObject.Properties['trayOnClose']) {
            $script:layout.trayOnClose = [bool]$savedLayout.minimizeOnClose
        }
    }
    try { $script:layout.paletteHotkey = ConvertTo-PaletteShortcut $script:layout.paletteHotkey } catch { $script:layout.paletteHotkey = 'Ctrl+K' }
    $main = Open-Window 'Main.xaml'
    $main.Add_SourceInitialized({
            $source = [Windows.PresentationSource]::FromVisual($main)
            $script:quickHotkeyHandle = $source.Handle
            if (-not $script:smokeMode -and -not (Set-GlobalQuickHotkey ([int]$script:layout.quickHotkey))) {
                Set-Status '全局速记快捷键已被占用。可在设置中更换。'
            }
            $source.AddHook([Windows.Interop.HwndSourceHook]{
                param($handle, $message, $wParam, $lParam, [ref]$handled)
                if ($message -eq [QuickEntryHotkey]::Message -and $wParam.ToInt32() -eq [QuickEntryHotkey]::Id) {
                    $handled.Value = $true
                    if (-not $script:quickEntryOpen -and -not $script:quickEntryScheduled -and -not $script:closingMain -and
                        -not @($main.OwnedWindows | Where-Object IsVisible).Count) {
                        $script:quickPreviousWindow = [QuickEntryHotkey]::GetForegroundWindow()
                        $script:quickEntryScheduled = $true
                        [void]$main.Dispatcher.InvokeAsync([Action]{
                            $script:quickEntryScheduled = $false
                            Open-QuickTaskEntry $null
                        })
                    }
                } elseif (('InstanceHandoff' -as [type]) -and $message -eq [InstanceHandoff]::RestoreMessage) {
                    Restore-MainWindow
                    $handled.Value = $true
                } elseif (('InstanceHandoff' -as [type]) -and $message -eq 0x0010 -and $wParam.ToInt64() -eq [InstanceHandoff]::UpgradeCloseMarker) {
                    $script:exitRequested = $true
                }
                [IntPtr]::Zero
            })
    })
    $inputBox = $main.FindName('TitleInput')
    $submit = $main.FindName('Submit')
    $cancel = $main.FindName('CancelEdit')
    $notesInput = $main.FindName('TaskNotes')
    $priorityInput = $main.FindName('TaskPriority')
    $searchBox = $main.FindName('TaskSearch')
    $script:searchRefreshTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Background)
    $script:searchRefreshTimer.Interval = [TimeSpan]::FromMilliseconds(140)
    $script:searchRefreshTimer.Add_Tick({ Refresh-Views -MainOnly })
    $main.FindName('SearchScope').Add_SelectionChanged({ if ($searchBox.Text.Trim()) { Refresh-Views -MainOnly } })
    $searchBox.Add_TextChanged({
        if ($script:smokeMode -or -not $searchBox.Text.Trim()) { Refresh-Views -MainOnly; return }
        $script:searchRefreshTimer.Stop()
        $script:searchRefreshTimer.Start()
    })
    $main.FindName('ShowTaskDetails').Add_Click({
        $panel = $main.FindName('TaskDetails')
        $panel.Visibility = if ($panel.Visibility -eq 'Collapsed') { 'Visible' } else { 'Collapsed' }
        if ($panel.Visibility -eq 'Visible') { [void]$notesInput.Focus() }
    })
    $dateInput = $main.FindName('DueDate')
    $clearDate = $main.FindName('ClearDueDate')
    $dateInput.Add_SelectedDateChanged({
        $clearDate.Visibility = if ($dateInput.SelectedDate) { 'Visible' } else { 'Collapsed' }
    })
    $clearDate.Add_Click({ $dateInput.SelectedDate = $null })
    $taskFilters = @('AllFilter', 'TodayFilter', 'OverdueFilter', 'OpenFilter', 'DoneFilter', 'CalendarFilter', 'BrowseFilter')
    $main.FindName('MainPrevMonth').Add_Click({ Select-CalendarDate ($script:calendarMonth.AddMonths(-1)) })
    $main.FindName('MainNextMonth').Add_Click({ Select-CalendarDate ($script:calendarMonth.AddMonths(1)) })
    $main.FindName('MainCurrentMonth').Add_Click({ Select-CalendarDate ([DateTime]::Today) })
    $main.FindName('BrowseCards').Add_Click({ $script:browseCards = $true; Refresh-Views -MainOnly })
    $main.FindName('BrowseList').Add_Click({ $script:browseCards = $false; Refresh-Views -MainOnly })
    $main.FindName('BrowseToday').Add_Click({ $script:browseKey = ''; Refresh-Views -MainOnly })
    $main.FindName('BrowsePrevious').Add_Click({
        $index = [Array]::IndexOf($script:browseKeys, $script:browseKey)
        if ($index -gt 0) { $script:browseKey = $script:browseKeys[$index - 1]; Refresh-Views -MainOnly }
    })
    $main.FindName('BrowseNext').Add_Click({
        $index = [Array]::IndexOf($script:browseKeys, $script:browseKey)
        if ($index -lt $script:browseKeys.Count - 1) { $script:browseKey = $script:browseKeys[$index + 1]; Refresh-Views -MainOnly }
    })
    $script:displayedDay = [DateTime]::Today
    $main.FindName('DateStamp').Text = $script:displayedDay.ToString('yyyy年M月d日 · dddd', [Globalization.CultureInfo]::GetCultureInfo('zh-CN'))
    $dayTimer = [Windows.Threading.DispatcherTimer]::new()
    $dayTimer.Interval = [TimeSpan]::FromMinutes(1)
    $dayTimer.Add_Tick({
        if ($script:displayedDay -ne [DateTime]::Today) {
            $script:displayedDay = [DateTime]::Today
            $main.FindName('DateStamp').Text = $script:displayedDay.ToString('yyyy年M月d日 · dddd', [Globalization.CultureInfo]::GetCultureInfo('zh-CN'))
            Refresh-Views
            if ($script:cards.ContainsKey('calendar')) { Show-Calendar $script:cards['calendar'] }
        }
    })
    $dayTimer.Start()
    $script:cardMonitorTopology=$null
    $cardMonitorTimer=[Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Background)
    $cardMonitorTimer.Interval=[TimeSpan]::FromSeconds(2)
    $cardMonitorTimer.Add_Tick({
        if ($script:closingMain -or -not $script:cards.Count) { return }
        if (Update-CardMonitorTopology (Get-CardMonitorTopology)) {
            try { Write-Json $layoutFile $script:layout } catch { Set-Status '无法保存多屏卡片位置。' }
        }
    })
    if (-not $script:smokeMode) { $cardMonitorTimer.Start() }
    $script:desktopRecover = @{}
    $script:desktopCardHandles = @{}
    $desktopCardTimer = [Windows.Threading.DispatcherTimer]::new()
    $desktopCardTimer.Interval = [TimeSpan]::FromSeconds(3)
    $desktopCardTimer.Add_Tick({
        if ($script:closingMain) { return }
        if (-not $script:layout.onDesktop) { $script:desktopRecover.Clear(); return }
        foreach ($kind in @($script:desktopRecover.Keys)) {
            $oldCard=$script:desktopRecover[$kind]
            $script:desktopRecover.Remove($kind)
            if ($script:cards[$kind] -eq $oldCard) { $script:cards.Remove($kind) }
            if ($kind -eq 'todo' -and $script:mini -eq $oldCard) { $script:mini = $null }
            if ($kind -in $script:layout.openCards -and -not $script:cards.ContainsKey($kind)) { Open-Card $kind $false }
        }
        foreach ($card in @($script:cards.Values)) {
            $handle = [Windows.Interop.WindowInteropHelper]::new($card).Handle
            if ($card.IsVisible -and $handle -ne [IntPtr]::Zero -and -not [CardStacking]::IsHosted($handle)) {
                Set-CardLayer $card
            }
        }
    })
    if (-not $script:smokeMode) { $desktopCardTimer.Start() }
    $syncTimer = [Windows.Threading.DispatcherTimer]::new()
    $syncTimer.Interval = [TimeSpan]::FromSeconds(10)
    $syncTimer.Add_Tick({ Sync-MainTasks })
    $syncTimer.Start()
    $script:syncResultTimer = [Windows.Threading.DispatcherTimer]::new()
    $script:syncResultTimer.Interval = [TimeSpan]::FromMilliseconds(100)
    $script:syncResultTimer.Add_Tick({ Complete-MainSync })
    $script:quickSyncTimer = [Windows.Threading.DispatcherTimer]::new()
    $script:quickSyncTimer.Interval = [TimeSpan]::FromMilliseconds(350)
    $script:quickSyncTimer.Add_Tick({
        $script:quickSyncTimer.Stop()
        Sync-MainTasks $script:quickSyncMode
    })
    $cardsButton = $main.FindName('DesktopCards')
    $cardsButton.ContextMenu.PlacementTarget = $cardsButton
    $cardsButton.Add_Click({
        param($sender, $eventArgs)
        $sender.ContextMenu.IsOpen = $true
    })
    $cardsButton.ContextMenu.Add_Opened({
        param($sender, $eventArgs)
        foreach ($action in $sender.Items) { $action.IsChecked = $script:cards.ContainsKey([string]$action.Tag) }
    })
    foreach ($action in $cardsButton.ContextMenu.Items) {
        $action.Add_Click({
            param($sender, $eventArgs)
            $kind = [string]$sender.Tag
            if ($script:cards.ContainsKey($kind)) { $script:cards[$kind].Close() }
            else { Open-Card $kind }
        })
    }
    $main.FindName('Preferences').Add_Click({ Open-Preferences })
    $main.FindName('SyncActions').Add_Click({ param($sender, $e) Open-ButtonMenu $sender })
    $main.FindName('UploadCloudTasks').Add_Click({ Invoke-ManualSync 'Upload' })
    $main.FindName('DownloadCloudTasks').Add_Click({ Invoke-ManualSync 'Download' })
    $main.FindName('RetryFailedTasks').Add_Click({ Open-SyncFailures })
    $main.FindName('SyncRetry').Add_Click({ Invoke-ManualSync 'Download' })
    $main.FindName('SyncReconnect').Add_Click({ Open-Account -Reauthenticate })
    Add-QuickTaskShortcut $main
    Add-CommandPaletteShortcut $main
    $main.FindName('CommandPalette').Add_Click({ Open-CommandPalette $main })
    $inputBox.ToolTip = '快速新增待办（Ctrl+N）'
    $script:taskUndoTimer = [Windows.Threading.DispatcherTimer]::new()
    $script:taskUndoTimer.Interval = [TimeSpan]::FromSeconds(8)
    $script:taskUndoTimer.Add_Tick({ Clear-TaskUndo })
    $main.FindName('UndoTaskChange').Add_Click({ Invoke-TaskUndo })
    $accountButton = $main.FindName('Account')
    $accountButton.Add_Click({ Open-Account })
    $accountButton.Add_ContextMenuOpening({
        param($sender, $eventArgs)
        if (-not $script:account) { $eventArgs.Handled = $true }
    })
    $accountButton.ContextMenu.Add_Opened({
        param($sender, $eventArgs)
        $sender.Items[0].IsEnabled = [bool]$script:account -and -not $script:account.email
        $sender.Items[0].Header = if ($script:account.email) { '邮箱已绑定' } else { '绑定邮箱' }
    })
    $accountButton.ContextMenu.Items[0].Add_Click({ Open-EmailBinding })
    $accountButton.ContextMenu.Items[1].Add_Click({
        try { Disconnect-CloudAccount; Set-Account $null } catch { Set-Status $_.Exception.Message }
    })
    $main.FindName('MinimizeWindow').Add_Click({ $main.WindowState = 'Minimized' })
    $main.FindName('MaximizeWindow').Add_Click({
        if ($main.WindowState -eq 'Maximized') { $main.WindowState = 'Normal' }
        else { $main.WindowState = 'Maximized' }
    })
    $closeButton = $main.FindName('CloseWindow')
    $closeButton.Add_Click({ $main.Close() })
    $exitItem = $closeButton.ContextMenu.Items[0]
    $exitItem.Add_Click({ Exit-Dayboard })
    $main.Add_StateChanged({
        if ($main.WindowState -eq 'Maximized') { $main.FindName('MaximizeWindow').Content = [char]0xE923 }
        else { $main.FindName('MaximizeWindow').Content = [char]0xE922 }
    })
    $submit.Add_Click({ Submit-Task })
    $cancel.Add_Click({ Set-Editor $null })
    $main.FindName('ManageLists').Add_Click({ Open-CustomListManager $main })
    $main.FindName('BulkRescheduleTasks').Add_Click({ Open-BulkReschedule })
    $main.FindName('TaskTemplates').Add_Click({ Open-TaskTemplates $main })
    $main.FindName('DeleteEditingTask').Add_Click({ Confirm-TaskDeletion $script:editingId })
    $inputBox.Add_KeyDown({
        param($sender, $eventArgs)
        if ($eventArgs.Key -eq 'Return') {
            $eventArgs.Handled = $true
            Submit-Task
        }
        if ($eventArgs.Key -eq 'Escape' -and $script:editingId) {
            $eventArgs.Handled = $true
            Set-Editor $null
        }
    })
    $main.FindName('MainTaskScroll').Add_PreviewMouseWheel({param($sender,$e)Move-TaskRowsOnWheel $sender $e})
    $main.FindName('TaskArchive').Add_Click({ Open-TaskArchive $main })
    foreach ($name in $taskFilters) {
        $main.FindName($name).Add_Click({
            param($sender, $eventArgs)
            if (-not $script:editingId) {
                if ($sender.Name -eq 'CalendarFilter' -and -not $dateInput.SelectedDate) {
                    $dateInput.SelectedDate = $script:calendarDate
                } elseif ($script:filter -eq 'CalendarFilter' -and $dateInput.SelectedDate -eq $script:calendarDate) {
                    $dateInput.SelectedDate = $null
                }
            }
            if (-not $script:editingId) {
                if ($sender.Name -eq 'TodayFilter') { $dateInput.SelectedDate = [datetime]::Today }
                elseif ($script:filter -eq 'TodayFilter' -and $dateInput.SelectedDate -eq [datetime]::Today) { $dateInput.SelectedDate = $null }
                $main.FindName('TaskList').SelectedIndex = 0
            }
            $script:filter = $sender.Name
            Refresh-Views -MainOnly
        })
    }
    $main.Add_Closing({
        param($sender, $eventArgs)
        if (-not ($script:layout.trayOnClose -and -not $script:exitRequested) -and $script:cards.ContainsKey('note')) {
            $note = $script:cards['note'].FindName('NoteText').Tag
            if (-not (Save-DesktopNote $note)) {
                $eventArgs.Cancel = $true
                $script:exitRequested = $false
                Set-Status '随记未保存，窗口没有关闭。'
                return
            }
        }
        if ($script:layout.trayOnClose -and -not $script:exitRequested) {
            $eventArgs.Cancel = $true
            if (-not $script:trayHidePending) {
                $script:trayHidePending = $true
                [void]$sender.Dispatcher.InvokeAsync([Action]{
                    if (-not $script:trayHidePending) { return }
                    try { Hide-MainWindowInTray }
                    catch { Set-Status '无法显示托盘图标，主窗口仍然打开。' }
                })
            }
        }
    })
    $main.Add_Closed({
        [void](Set-GlobalQuickHotkey 0)
        $script:closingMain = $true
        $dayTimer.Stop()
        $cardMonitorTimer.Stop()
        $script:searchRefreshTimer.Stop()
        $desktopCardTimer.Stop()
        $syncTimer.Stop()
        $script:quickSyncTimer.Stop()
        $script:syncResultTimer.Stop()
        # The worker never writes files; unconfirmed operations remain durable if the app closes.
        if ($script:syncWorker -and $script:syncWorker.call.IsCompleted) { $script:syncWorker.engine.Dispose() }
        if ($script:trayIcon) {
            $script:trayIcon.Dispose()
            $script:trayMenu.Dispose()
            $script:trayImage.Dispose()
        }
        foreach ($card in @($script:cards.Values)) { $card.Close() }
    })
    $main.Add_ContentRendered({
        if (-not $script:smokeMode) {
            $lastAccountPath = Join-Path $dataDirectory 'last-account.txt'
            if ([IO.File]::Exists($lastAccountPath) -and -not $script:account) {
                $lastAccountId = [IO.File]::ReadAllText($lastAccountPath)
                $cachedAccount = Read-LocalAccounts | Where-Object id -eq $lastAccountId | Select-Object -First 1
                if ($cachedAccount) { Set-Account $cachedAccount }
            }
            foreach ($kind in @($script:layout.openCards)) {
                if ($kind -in @('todo', 'calendar', 'search', 'note', 'memory', 'pomodoro', 'nextEvent')) { Open-Card $kind $false }
            }
            Sync-MainTasks
        }
    })
    Initialize-PhoneCalendar $main
    Set-Appearance
    if ($script:syncState) { Set-MainSyncStatus '正在连接同步服务' }
    Update-AutoStartTarget

    if ($SmokeDirectory) {
        $main.Show()
        if ($env:SUISHEN_PREVIEW_DIR) {
            [void][IO.Directory]::CreateDirectory($env:SUISHEN_PREVIEW_DIR)
        }
        $main.UpdateLayout()
        if ($main.FindName('Overview').ActualHeight -gt 36 -or
            $main.FindName('TaskTemplates').Parent -ne $submit.Parent) {
            throw '主窗口的一行概览或添加区模板入口布局错误。'
        }
        $syncActions = $main.FindName('SyncActions')
        $syncActions.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if (-not $syncActions.ContextMenu.IsOpen -or
            -not $syncActions.ContextMenu.Items.Contains($main.FindName('UploadCloudTasks')) -or
            -not $syncActions.ContextMenu.Items.Contains($main.FindName('DownloadCloudTasks'))) {
            throw '同步状态未打开同步操作菜单。'
        }
        $syncActions.ContextMenu.IsOpen = $false
        $script:templateSmokePassed = $false
        $templateSmokeTimer = [Windows.Threading.DispatcherTimer]::new()
        $templateSmokeTimer.Interval = [TimeSpan]::FromMilliseconds(100)
        $templateSmokeTimer.Add_Tick({
            $dialog = $main.OwnedWindows | Where-Object { $_.IsVisible -and $_.Title -eq '待办模板' } | Select-Object -First 1
            if (-not $dialog) { return }
            try {
                $list = $dialog.FindName('TemplateList')
                $preview = $dialog.FindName('TemplatePreview')
                $expectedTitles = @(
                    '确认出差行程、会面时间和地点'
                    '回顾本周目标和已完成事项'
                    '查看今天的日程和到期待办'
                    '明确会议目标和需要作出的决定'
                    '写下项目目标、范围和交付物'
                    '汇总本月账单和各自的缴费日期'
                    '写下这次要掌握的知识点'
                    '确认面试时间、形式和联系方式'
                    '确认搬家日期并预约车辆或搬家公司'
                    '检查冰箱、食品柜和日用品库存'
                )
                if ($list.Items.Count -ne $expectedTitles.Count) { return }
                for ($index = 0; $index -lt $expectedTitles.Count; $index++) {
                    $list.SelectedIndex = $index
                    if ($preview.Items.Count -ne 4) { return }
                    if ($preview.Items[0].Content.Text -cne $expectedTitles[$index]) { return }
                }
                $script:templateSmokePassed = $true
                if ($env:SUISHEN_PREVIEW_DIR) {
                    $list.SelectedIndex = 0
                    Export-WindowPreview $dialog (Join-Path $env:SUISHEN_PREVIEW_DIR 'templates.png')
                }
            } finally { $dialog.Close() }
        })
        $templateSmokeTimer.Start()
        try {
            $main.FindName('TaskTemplates').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        } finally { $templateSmokeTimer.Stop() }
        if (-not $script:templateSmokePassed) { throw '安装包内的内置模板预览未显示待办标题。' }
        $settingsSmoke = Open-Window 'Settings.xaml'
        if (-not $settingsSmoke.FindName('CheckUpdate') -or -not $settingsSmoke.FindName('OpenUpdate') -or -not $settingsSmoke.FindName('SettingsSignIn') -or -not $settingsSmoke.FindName('SettingsSignOut') -or $main.FindName('Account').Visibility -ne 'Collapsed') { throw '更新按钮未加载。' }
        $settingsSmoke.Close()
        $iconSizes = @($main.Icon.Decoder.Frames | ForEach-Object { $_.PixelWidth })
        if (16 -notin $iconSizes -or 24 -notin $iconSizes -or 256 -notin $iconSizes) {
            throw '任务栏图标缺少预期的分辨率。'
        }
        $inputBox.Text = '验收待办'
        $dateInput.SelectedDate = [DateTime]::Today
        $submit.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $task = $script:tasks[0]
        if ($task.title -ne '验收待办' -or (Read-TaskDueDate $task) -ne [DateTime]::Today) {
            throw '添加待办或保存到期日期失败。'
        }
        $script:bulkDialogSmokePassed = $false
        [void]$main.Dispatcher.InvokeAsync([Action]{
            $dialog = $main.OwnedWindows | Where-Object Title -eq '批量改期' | Select-Object -First 1
            if (-not $dialog) { return }
            try {
                $choices = $dialog.FindName('Choices')
                $tomorrow = $dialog.FindName('Tomorrow')
                if ($tomorrow.IsEnabled -or $choices.Items.Count -ne 1 -or
                    $choices.Items[0].Item2 -cne '验收待办') { return }
                $choices.SelectedIndex = 0
                $script:bulkDialogSmokePassed = $tomorrow.IsEnabled -and
                    $dialog.FindName('NextMonday').IsEnabled -and $dialog.FindName('SelectedSummary').Text -eq '已选 1 项'
                if ($env:SUISHEN_PREVIEW_DIR) {
                    Export-WindowPreview $dialog (Join-Path $env:SUISHEN_PREVIEW_DIR 'bulk-reschedule.png')
                }
            } finally { $dialog.Close() }
        })
        $main.FindName('BulkRescheduleTasks').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if (-not $script:bulkDialogSmokePassed) { throw '批量改期未显示待办，或勾选后没有更新操作状态。' }
        $main.FindName('TodayFilter').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $row = $main.FindName('TaskRows').Children[0]
        if ($row.Child.Children[$main.FindName('TaskRows').Children[0].Child.Children.Count - 1].Tag -ne $task.id) { throw '今天到期视图未找到对应待办。' }
        $titleButton = $row.Child.Children | Where-Object Name -eq 'TaskRowTitle'
        $titleButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($dateInput.SelectedDate -ne [DateTime]::Today -or $inputBox.Text -ne $task.title -or
            (Find-Task $task.id).completedAt -or $main.FindName('TaskTemplates').Visibility -ne 'Collapsed') {
            throw '点击任务标题未打开编辑，或意外更改了完成状态。'
        }
        $inputBox.Text = '验收已修改'
        $dateInput.SelectedDate = [DateTime]::Today.AddDays(-1)
        $submit.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($main.FindName('TaskRows').Children[0] -isnot [Windows.Controls.TextBlock]) { throw '过期任务还出现在今天到期视图。' }
        $main.FindName('OverdueFilter').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($main.FindName('TaskRows').Children[0].Child.Children[$main.FindName('TaskRows').Children[0].Child.Children.Count - 1].Tag -ne $task.id) { throw '已逾期视图未找到对应待办。' }
        $main.FindName('CalendarFilter').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        Select-CalendarDate ([DateTime]::Today.AddDays(-1))
        if ($main.FindName('CalendarDays').Children.Count -ne 42 -or $dateInput.SelectedDate -ne [DateTime]::Today.AddDays(-1) -or
            $main.FindName('TaskRows').Children[0].Child.Children[$main.FindName('TaskRows').Children[0].Child.Children.Count - 1].Tag -ne $task.id) {
            throw '主窗口日历未筛选选定日期或未预填新待办日期。'
        }
        Select-CalendarDate ([DateTime]::new(2027, 1, 31))
        if ($main.FindName('CalendarDetails').Text -notmatch '春节 · 调休上班') { throw '主窗口日历缺少调休安排。' }
        $main.FindName('OverdueFilter').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $cardsButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $cardsMenu = $cardsButton.ContextMenu
        if (-not $cardsMenu.IsOpen -or $cardsMenu.Items[0].IsChecked) { throw '桌面卡片菜单状态错误。' }
        $cardsMenu.Items[0].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        $cardsMenu.IsOpen = $false
        if (-not $script:mini) { throw '桌面卡片菜单未打开待办卡。' }
        $cardMenu = $script:mini.FindName('CardSurface').ContextMenu
        $resizeAction = $cardMenu.Items[1]
        if ($script:mini.FindName('CardResize').Visibility -ne 'Visible' -or -not $resizeAction.IsChecked) { throw '默认缺少卡片缩放手柄。' }
        $resizeAction.IsChecked = $false
        $resizeAction.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ($script:mini.FindName('CardResize').Visibility -ne 'Collapsed') { throw '卡片右键菜单未隐藏缩放。' }
        $resizeAction.IsChecked = $true
        $resizeAction.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ($script:mini.FindName('CardResize').Visibility -ne 'Visible') { throw '卡片右键菜单未恢复缩放。' }
        $checkbox = $script:mini.FindName('MiniRows').Children[0].Child.Children[0]
        $checkbox.IsChecked = $true
        $checkbox.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.CheckBox]::ClickEvent))
        $saved = @(Read-Tasks)
        if ($saved.Count -ne 1 -or $saved[0].id -ne $task.id -or $saved[0].title -ne '验收已修改' -or
            -not $saved[0].completedAt -or (Read-TaskDueDate $saved[0]) -ne [DateTime]::Today.AddDays(-1)) {
            throw '添加、编辑、完成或重读验证失败。'
        }
        if ($main.FindName('TaskRows').Children[0] -isnot [Windows.Controls.TextBlock]) { throw '已完成待办还出现在逾期视图。' }
        if ($main.FindName('Remaining').Text -ne '0' -or $script:mini.FindName('MiniSummary').Text -ne '0 项待完成') {
            throw '两处窗口的任务状态未同步更新。'
        }
        $doneFilter = $main.FindName('DoneFilter')
        $doneFilter.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $checkbox = $main.FindName('TaskRows').Children[0].Child.Children | Where-Object { $_ -is [Windows.Controls.CheckBox] } | Select-Object -First 1
        $checkbox.IsChecked = $false
        $checkbox.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.CheckBox]::ClickEvent))
        $reopened = @(Read-Tasks)
        if ($reopened[0].completedAt -or $main.FindName('Remaining').Text -ne '1' -or $main.FindName('TaskRows').Children[0] -isnot [Windows.Controls.TextBlock]) {
            throw '重新打开待办或筛选验证失败。'
        }
        $main.FindName('OverdueFilter').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $rowMenu = $main.FindName('TaskRows').Children[0].Child.Children | Where-Object Name -eq 'TaskRowMenu'
        $rowMenu.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if (-not $rowMenu.ContextMenu.IsOpen -or $rowMenu.ContextMenu.Items[1].Header -ne '删除待办…') {
            throw '待办更多操作菜单未打开。'
        }
        $rowMenu.ContextMenu.Items[0].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        $rowMenu.ContextMenu.IsOpen = $false
        $clearDate.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $submit.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ((Read-Tasks).dueDate) { throw '无法清除已经保存的到期日期。' }
        [void]$main.Dispatcher.InvokeAsync([Action]{
            $dialog = $main.OwnedWindows | Where-Object Title -eq '设置' | Select-Object -First 1
            $tabs = $dialog.FindName('SettingsTabs')
            $script:settingsLayoutSmoke = $tabs.Items.Count -eq 6 -and $dialog.ActualHeight -le 358
            $names = @('CardLayer','SettingsAccountStatus','ViewTasksBackupReceipt','McpAccountStatus','CheckUpdate','SettingsSyncHeading')
            for ($index=0; $index -lt $names.Count; $index++) {
                $tabs.SelectedIndex = $index
                $dialog.UpdateLayout()
                $script:settingsLayoutSmoke = $script:settingsLayoutSmoke -and
                    $dialog.FindName($names[$index]).IsVisible -and $dialog.FindName('Save').IsVisible
            }
            $tabs.SelectedIndex = 0
            $dialog.FindName('ShowOverview').IsChecked = $false
            $dialog.FindName('CardLayer').SelectedIndex = 0
            $dialog.FindName('AutoStart').IsChecked = $true
            $dialog.FindName('CloseBehavior').SelectedIndex = 1
            $dialog.FindName('Theme').SelectedIndex = 1
            $dialog.FindName('OpacityLevel').Value = 0.7
            $dialog.FindName('Save').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            if ($dialog.IsVisible) { $dialog.Close() }
        })
        $main.FindName('Preferences').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if (-not $script:settingsLayoutSmoke) { throw '设置页切换、窗口高度或底部按钮验证失败。' }
        $savedLayout = Get-Content -LiteralPath $layoutFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($savedLayout.overview -or $savedLayout.pinned -or $savedLayout.onDesktop -or $savedLayout.theme -ne 1 -or
            $main.FindName('OverviewColumn').Width.Value -ne 0 -or $script:mini.Topmost -or
            $script:mini.FindName('CardSurface').Background.Color.A -ne [byte](255 * 0.7)) {
            throw '布局保存或应用失败。'
        }
        if (-not [IO.File]::Exists($startupLink)) { throw '未生成当前用户的启动快捷方式。' }
        Set-AutoStart $false
        if ([IO.File]::Exists($startupLink)) { throw '关闭自启动后仍有启动快捷方式。' }
        $closeButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $main.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Background)
        if (-not $savedLayout.trayOnClose -or $main.IsVisible -or -not $script:trayIcon.Visible -or
            -not $script:mini.IsVisible -or $script:closingMain) {
            throw '关闭主窗口后未隐藏到托盘，或桌面卡片被关闭。'
        }
        $script:trayOpenItem.PerformClick()
        if (-not $main.IsVisible -or $script:trayIcon.Visible) { throw '托盘菜单未恢复主窗口。' }

        Open-Card 'calendar'
        Open-Card 'search'
        $monthCard = $script:cards['calendar']
        $searchCard = $script:cards['search']
        $previousMonth = $monthCard.DataContext
        $monthCard.FindName('NextMonth').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($monthCard.FindName('CalendarDays').Children.Count -ne 42 -or $monthCard.DataContext -ne $previousMonth.AddMonths(1)) {
            throw '月历展示或翻页失败。'
        }
        $monthCard.DataContext = [DateTime]::new(2027, 2, 1)
        Show-Calendar $monthCard
        $calendarCells = $monthCard.FindName('CalendarDays').Children
        $holidayCell = $calendarCells | Where-Object Tag -eq ([DateTime]::new(2027, 2, 5))
        $workCell = $calendarCells | Where-Object Tag -eq ([DateTime]::new(2027, 2, 14))
        if ($holidayCell.Child.Children[0].Children[1].Text -ne '休' -or $workCell.Child.Children[0].Children[1].Text -ne '班' -or
            $workCell.ToolTip -notlike '2月14日 · 春节调休上班*') {
            throw '月历没有正确展示春节的放假和补班安排。'
        }
        $monthCard.DataContext = [DateTime]::new(2026, 12, 1)
        Show-Calendar $monthCard
        $newYearCell = $monthCard.FindName('CalendarDays').Children | Where-Object Tag -eq ([DateTime]::new(2027, 1, 1))
        if ($newYearCell.Child.Children[0].Children[1].Text -ne '休' -or $script:holidayCalendar.days.Count -ne 106) {
            throw '月历跨年标记或节假日数据不完整。'
        }
        $monthCard.DataContext = [DateTime]::new(2028, 1, 1)
        Show-Calendar $monthCard
        if ($monthCard.FindName('CalendarDetails').Text -ne '2028 年放假调休安排未收录') {
            throw '未收录年份的提示不正确。'
        }
        if ($searchCard.FindName('SearchContent').Visibility -ne 'Visible' -or $searchCard.WindowStyle -ne 'None') {
            throw '搜索卡没有以无边框模式打开。'
        }
        $searchCard.Left = 100
        $searchCard.Top = 105
        $searchCard.FindName('CardSurface').ContextMenu.Items[3].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ($script:cards.ContainsKey('search')) { throw '卡片右键菜单未隐藏卡片。' }
        Open-Card 'search'
        if ($script:cards['search'].Left -ne 100 -or $script:cards['search'].Top -ne 105) { throw '卡片位置未恢复。' }

        [void]$main.Dispatcher.InvokeAsync([Action]{
            $dialog = $main.OwnedWindows | Where-Object Title -eq '随身待办账号' | Select-Object -First 1
            $dialog.FindName('SwitchAccountMode').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            $dialog.FindName('Username').Text = 'smoke-user'
            $dialog.FindName('Password').Password = 'test-password-123'
            $dialog.FindName('Email').Text = 'smoke@example.com'
            $register = $dialog.FindName('Register')
            $send = $dialog.FindName('SendCode')
            try {
                $register.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if ($script:account -or [IO.File]::Exists($accountsFile)) { throw '邮箱未验证就创建了账号。' }
                $send.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if (-not $send.Tag) { throw $dialog.FindName('Feedback').Text }
                $file = Join-Path $env:SUISHEN_SMOKE_EMAIL_OUTBOX ($send.Tag + '.json')
                $mail = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
                $dialog.FindName('EmailCode').Text = if ($mail.code -eq '000000') { '111111' } else { '000000' }
                $register.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if ($script:account -or [IO.File]::Exists($accountsFile)) { throw '错误验证码被接受。' }
                $dialog.FindName('EmailCode').Text = $mail.code
                $register.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            } catch {
                $script:accountSmokeError = $_.Exception.Message
            } finally {
                if ($dialog.IsVisible) { $dialog.Close() }
            }
        })
        $accountButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($script:accountSmokeError) { throw $script:accountSmokeError }
        if ($script:account.username -ne 'smoke-user' -or $script:account.email -ne 'smoke@example.com' -or $script:tasks.Count -ne 0) {
            throw '邮件验证后注册或账号数据隔离失败。'
        }
        $script:mini.FindName('QuickInput').Text = '账号待办'
        $script:mini.FindName('QuickAdd').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($script:tasks.Count -ne 1 -or $script:tasks[0].title -ne '账号待办') { throw '卡片新增待办失败。' }
        $accountButton.ContextMenu.Items[1].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ($script:account -or $script:tasks[0].title -ne '验收已修改') { throw '退出账号后未恢复访客清单。' }
        $rejected = $false
        try { [void](Get-Account 'SMOKE@EXAMPLE.COM' 'wrong-password' $false) }
        catch { $rejected = $_.Exception.Message -eq '账号或密码不正确。' }
        if (-not $rejected) { throw '错误密码未被拒绝。' }
        [void]$main.Dispatcher.InvokeAsync([Action]{
            $dialog = $main.OwnedWindows | Where-Object Title -eq '随身待办账号' | Select-Object -First 1
            $dialog.FindName('Username').Text = 'SMOKE@EXAMPLE.COM'
            $dialog.FindName('Password').Password = 'test-password-123'
            $dialog.FindName('SignIn').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            if ($dialog.IsVisible) { $dialog.Close() }
        })
        $accountButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($script:account.username -ne 'smoke-user' -or $script:tasks[0].title -ne '账号待办') {
            throw '用邮箱登录未恢复账号清单。'
        }
        $legacyRecord = Read-LocalAccounts
        $legacyRecord.PSObject.Properties.Remove('email')
        Write-Json $accountsFile @{ schemaVersion = 1; accounts = @($legacyRecord) }
        Set-Account (Get-Account 'smoke-user' 'test-password-123' $false)
        [void]$main.Dispatcher.InvokeAsync([Action]{
            $dialog = $main.OwnedWindows | Where-Object Title -eq '绑定邮箱' | Select-Object -First 1
            $dialog.FindName('Email').Text = 'legacy@example.com'
            $send = $dialog.FindName('SendCode')
            try {
                $send.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if (-not $send.Tag) { throw $dialog.FindName('Feedback').Text }
                $file = Join-Path $env:SUISHEN_SMOKE_EMAIL_OUTBOX ($send.Tag + '.json')
                $mail = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
                $dialog.FindName('EmailCode').Text = $mail.code
                $dialog.FindName('Password').Password = 'wrong-password'
                $bind = $dialog.FindName('BindEmail')
                $bind.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if ($script:account.email) { throw '错误密码下绑定了邮箱。' }
                $dialog.FindName('Password').Password = 'test-password-123'
                $bind.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            } catch {
                $script:accountSmokeError = $_.Exception.Message
            } finally {
                if ($dialog.IsVisible) { $dialog.Close() }
            }
        })
        $accountButton.ContextMenu.Items[0].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ($script:accountSmokeError) { throw $script:accountSmokeError }
        if ($script:account.email -ne 'legacy@example.com' -or (Get-Account 'legacy@example.com' 'test-password-123' $false).id -ne $legacyRecord.id) {
            throw '旧账号未能绑定邮箱或用邮箱登录。'
        }
        Set-Account $null
        $originalTestService = $env:SUISHEN_SMOKE_EMAIL_URL
        $env:SUISHEN_SMOKE_EMAIL_URL = $null
        try {
            [void]$main.Dispatcher.InvokeAsync([Action]{
                $dialog = $main.OwnedWindows | Where-Object Title -eq '随身待办账号' | Select-Object -First 1
                try {
                    $dialog.FindName('SwitchAccountMode').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    $dialog.FindName('Username').Text = 'offline-user'
                    $dialog.FindName('Password').Password = 'test-password-123'
                    $dialog.FindName('Email').Text = 'optional@example.com'
                    if ($dialog.FindName('EmailVerificationFields').Visibility -ne 'Visible') { throw '填写邮箱后未出现验证码。' }
                    $dialog.FindName('Email').Clear()
                    if ($dialog.FindName('EmailVerificationFields').Visibility -ne 'Collapsed') { throw '邮箱留空时仍显示验证码。' }
                    $dialog.FindName('Register').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    if ($dialog.IsVisible) { throw $dialog.FindName('Feedback').Text }
                } catch {
                    $script:accountSmokeError = $_.Exception.Message
                } finally {
                    if ($dialog.IsVisible) { $dialog.Close() }
                }
            })
            $accountButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            if ($script:accountSmokeError) { throw $script:accountSmokeError }
            if ($script:account.username -ne 'offline-user' -or $script:account.email -or
                (Get-Account 'offline-user' 'test-password-123' $false).id -ne $script:account.id) {
                throw '未配置邮件服务时无法完成无邮箱注册或登录。'
            }
        } finally { $env:SUISHEN_SMOKE_EMAIL_URL = $originalTestService }
        if ($env:SUISHEN_PREVIEW_DIR) {
            $script:layout.overview = $true
            $script:layout.theme = 0
            $script:layout.opacity = 0.85
            $script:filter = 'AllFilter'
            $script:tasks = @(
                (New-Task '确认项目下一步的安排' ([DateTime]::Today.ToString('yyyy-MM-dd')))
                (New-Task '整理下午会议的笔记' ([DateTime]::Today.AddDays(-1).ToString('yyyy-MM-dd')))
                (New-Task '把新版本装到测试电脑' ([DateTime]::Today.AddDays(2).ToString('yyyy-MM-dd')))
                (New-Task '备份本周的工作文件')
            )
            $script:tasks[3].completedAt = [DateTimeOffset]::UtcNow.ToString('o')
            $main.FindName('Account').Content = '登录'
            Set-Status ''
            Set-Appearance
            [void][IO.Directory]::CreateDirectory($env:SUISHEN_PREVIEW_DIR)
            Export-WindowPreview $main (Join-Path $env:SUISHEN_PREVIEW_DIR 'main.png')
            Export-WindowPreview $script:mini (Join-Path $env:SUISHEN_PREVIEW_DIR 'todo-card.png')
            $monthCard.DataContext = [DateTime]::new(2027, 2, 1)
            Show-Calendar $monthCard
            Export-WindowPreview $monthCard (Join-Path $env:SUISHEN_PREVIEW_DIR 'calendar-card.png')
        }
        $syncProfilePath = Join-Path $dataDirectory 'sync-profile\tasks.json'
        $legacy = New-Task '已存在的本机待办' '2027-01-09'
        $legacy.completedAt = '2026-12-15T09:20:01+00:00'
        Write-Json $syncProfilePath @{ schemaVersion = 1; tasks = @($legacy) }
        Set-Account $null
        $listId = [guid]::NewGuid().ToString()
        Save-Tasks $script:tasks (New-SyncOperation 'POST' '/v1/lists' @{ id = $listId; name = '测试清单' }) @([pscustomobject]@{ id=$listId; name='测试清单' })
        Refresh-Views
        $editorList = $main.FindName('TaskList')
        $editorList.SelectedValue = $listId
        if ($editorList.SelectedValue -ne $listId) { throw '待办编辑区无法选择已有清单。' }
        $inputBox.Text = '重复验收'
        $dateInput.SelectedDate = [datetime]::Today
        $notesInput.Text = '备注检索词'
        $main.FindName('TaskRepeat').SelectedIndex = 2
        $submit.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $repeatTask = $script:tasks[0]
        Update-Task $repeatTask $repeatTask.title (Get-Date).ToString('o')
        $follow = $script:tasks[0]
        if ($follow.dueDate -ne [datetime]::Today.AddDays(7).ToString('yyyy-MM-dd') -or $follow.listId -ne $listId) { throw '重复待办没有生成下次。' }
        $repeatTask = Find-Task $repeatTask.id
        Update-Task $repeatTask $repeatTask.title $null
        $repeatTask = Find-Task $repeatTask.id
        Update-Task $repeatTask $repeatTask.title (Get-Date).ToString('o')
        if (@($script:tasks | Where-Object repeatSource -eq $repeatTask.id).Count -ne 1) { throw '重复待办生成了多次。' }
        $main.FindName('SearchScope').SelectedIndex = 1
        $searchBox.Text = '备注检索词'
        if ($main.FindName('TaskRows').Children.Count -ne 2) { throw '未搜到已完成的待办备注。' }
        $searchBox.Clear()
        $main.FindName('SearchScope').SelectedIndex = 0
        $activeRow = $main.FindName('TaskRows').Children | Where-Object {
            $_ -is [Windows.Controls.Border] -and $_.Child.Children[-1].Tag -eq $follow.id
        } | Select-Object -First 1
        $move = $activeRow.Child.Children | Where-Object Name -eq 'TaskRowDate' | Select-Object -First 1
        $move.ContextMenu.Items[1].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ((Find-Task $follow.id).dueDate -ne [datetime]::Today.AddDays(1).ToString('yyyy-MM-dd')) { throw '一键改期失败。' }
        $main.FindName('UndoTaskChange').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ((Find-Task $follow.id).dueDate -ne $follow.dueDate -or $script:taskUndo) { throw '撤销改期失败。' }
        $beforeCompletion = Find-Task $follow.id
        Update-Task $beforeCompletion $beforeCompletion.title ([datetime]::UtcNow.ToString('o'))
        Set-TaskUndo $beforeCompletion 'completion' $true
        Invoke-TaskUndo
        if ((Find-Task $follow.id).completedAt) { throw '撤销勾选失败。' }
        if (-not (Move-TaskToRecentlyDeleted $follow.id)) { throw '撤销测试未能删除待办。' }
        Set-TaskUndo $follow 'delete' $null
        Invoke-TaskUndo
        if (-not (Find-Task $follow.id)) { throw '撤销删除失败。' }

        if ((Get-NextMonday ([datetime]'2026-12-14')).ToString('yyyy-MM-dd') -ne '2026-12-21') { throw '下周一计算错误。' }

        Open-TaskProfile $syncProfilePath
        $testSession = New-CloudSession 'test-user' 'test-password-123' $false
        $testKey = $testSession.token
        $script:account = [pscustomobject]@{ id = $testSession.accountId; username = $testSession.username }
        Start-MainSync $testSession
        if (Test-McpAccess) { throw 'MCP 默认授权应关闭。' }
        Set-McpAccess $true
        if (-not (Test-McpAccess)) { throw 'MCP 开关未保存授权。' }
        Write-CloudSession $testSession
        if (-not (Test-McpAccess)) { throw '替换同一账号的登录会话后 MCP 授权丢失。' }
        Set-McpAccess $false
        if ((Test-McpAccess) -or [IO.File]::Exists((Get-McpAccessPath)) -or [IO.File]::Exists((Get-McpGrantPath))) { throw 'MCP 开关未撤回授权。' }
        $snapshot = Invoke-CloudTasks $testKey 'GET' '/v1/tasks'
        $migrated = $snapshot.tasks | Where-Object id -eq $legacy.id
        if ($migrated.dueDate -ne $legacy.dueDate -or $migrated.completedAt -ne $legacy.completedAt -or
            $main.FindName('MainSyncStatus').Text -ne '已保存到云端，等待鸿蒙') {
            throw ("主清单合并未保留原任务或同步状态。actual due={0}, completed={1}, status={2}, pending={3}" -f $migrated.dueDate,$migrated.completedAt,$main.FindName('MainSyncStatus').Text,$script:syncState.pending.Count)
        }
        Start-MainSync $testSession
        if ((Invoke-CloudTasks $testKey 'GET' '/v1/tasks').tasks.Count -ne 1) { throw '重复启动同步创建了重复任务。' }
        $testUrl = $env:SUISHEN_SMOKE_TASKS_URL
        try {
            $env:SUISHEN_SMOKE_TASKS_URL = 'http://127.0.0.1:1'
            Add-Task '断网新增后补传' $null
            $offlineId = $script:tasks[0].id
            Sync-MainTasks
            Open-TaskProfile $syncProfilePath
            if ($script:syncState.pending.Count -ne 1 -or (Find-Task $offlineId).title -ne '断网新增后补传') {
                throw '断网时没有保留未同步操作。'
            }
        } finally { $env:SUISHEN_SMOKE_TASKS_URL = $testUrl }
        Start-MainSync $testSession
        $head = Invoke-CloudTasks $testKey 'GET' '/v1/tasks'
        if (-not ($head.tasks | Where-Object id -eq $offlineId) -or $script:syncState.pending.Count) { throw '恢复联网后未补传。' }
        Add-Task '立即上传测试' $null
        $uploadId = $script:tasks[0].id
        if (-not $script:quickSyncTimer.IsEnabled) { throw '保存后没有触发自动上传。' }
        $uploadButton = $main.FindName('UploadCloudTasks')
        $uploadButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if ((Invoke-CloudTasks $testKey 'GET' '/v1/tasks').tasks.id -notcontains $uploadId -or $script:syncState.pending.Count) {
            throw '手动上传没有清空待上传队列。'
        }
        $phoneHeaders = @{ Authorization = 'Bearer ' + $testKey; 'X-Device-Kind' = 'harmony' }
        $phone = Invoke-RestMethod -Uri ($testUrl + '/v1/tasks/' + $offlineId) -Headers $phoneHeaders -Method Patch -ContentType 'application/json' -Body '{"completed":true}'
        [void](Invoke-RestMethod -Uri ($testUrl + '/v1/sync/ack') -Headers $phoneHeaders -Method Post -ContentType 'application/json' -Body (@{ revision = $phone.revision } | ConvertTo-Json))
        $downloadButton = $main.FindName('DownloadCloudTasks')
        $downloadButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
        if (-not (Find-Task $offlineId).completedAt -or $main.FindName('MainSyncStatus').Text -ne '已从云端拉取最新待办') {
            throw '手动拉取没有更新鸿蒙任务。'
        }
        Sync-MainTasks
        if (-not (Find-Task $offlineId).completedAt -or $main.FindName('MainSyncStatus').Text -ne '两端数据已同步') {
            throw 'Windows 未自动拉取鸿蒙完成状态或未显示两端已同步。'
        }
        $script:quickEntrySmokeTicks = 0
        $quickEntrySmoke = [Windows.Threading.DispatcherTimer]::new()
        $quickEntrySmoke.Interval = [TimeSpan]::FromMilliseconds(120)
        $quickEntrySmoke.Add_Tick({
            param($sender, $eventArgs)
            $script:quickEntrySmokeTicks++
            $quickWindow = $main.OwnedWindows | Where-Object Title -eq '快速新增待办' | Select-Object -First 1
            if ($quickWindow -and $script:quickEntrySmokeTicks -eq 1) {
                $quickWindow.Tag.field.Text = '快捷新增验收'
                $quickWindow.Tag.save.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            }
            if ($script:quickEntrySmokeTicks -gt 10) {
                $sender.Stop()
                if ($quickWindow) { $quickWindow.Close() }
            }
        })
        $quickEntrySmoke.Start()
        try { Open-QuickTaskEntry $main } finally { $quickEntrySmoke.Stop() }
        if ($script:tasks[0].title -ne '快捷新增验收') { throw '快捷新增未保存。' }
        $script:quickEntrySmokeTicks = 0
        $batchQuickSmoke = [Windows.Threading.DispatcherTimer]::new()
        $batchQuickSmoke.Interval = [TimeSpan]::FromMilliseconds(120)
        $batchQuickSmoke.Add_Tick({
            param($sender, $eventArgs)
            $script:quickEntrySmokeTicks++
            $window = $main.OwnedWindows | Where-Object Title -eq '快速新增待办' | Select-Object -First 1
            if ($window -and $script:quickEntrySmokeTicks -eq 1) {
                $lines = @(1..10 | ForEach-Object { "多行待办 $_" })
                $data = [Windows.DataObject]::new([Windows.DataFormats]::UnicodeText, ($lines -join [Environment]::NewLine))
                $paste = [Windows.DataObjectPastingEventArgs]::new($data, $false, [Windows.DataFormats]::UnicodeText)
                $paste.RoutedEvent = [Windows.DataObject]::PastingEvent
                $window.Tag.field.RaiseEvent($paste)
                if ($window.Tag.preview.Items.Count -eq 10 -and -not $window.Tag.save.IsDefault) {
                    $window.Tag.rows[0].title.Text = '第一条已编辑待办'
                    $window.Tag.rows[1].include.IsChecked = $false
                    $window.Tag.rows[3].include.IsChecked = $false
                    $window.Tag.dateChoice.SelectedIndex = 2
                    $window.Tag.save.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                } else { $window.Close() }
            }
            if ($script:quickEntrySmokeTicks -gt 10) {
                $sender.Stop()
                if ($window) { $window.Close() }
            }
        })
        $batchQuickSmoke.Start()
        try { Open-QuickTaskEntry $main } finally { $batchQuickSmoke.Stop() }
        $expectedBatch = @('第一条已编辑待办','多行待办 3','多行待办 5','多行待办 6','多行待办 7','多行待办 8','多行待办 9','多行待办 10')
        if (($script:tasks[0..7].title -join '|') -ne ($expectedBatch -join '|') -or
            $script:tasks[8].title -ne '快捷新增验收' -or @($script:tasks[0..7] | Where-Object dueDate -ne ([DateTime]::Today.AddDays(1).ToString('yyyy-MM-dd'))).Count) { throw '多行编辑、排除或原子保存失败。' }
        $backup = Get-TaskBackup | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        $backupPlan = Get-TaskBackupPlan $backup
        if ($backupPlan.duplicates -ne $script:tasks.Count) { throw '正式包备份未完整保留当前待办。' }
        $offlineReceipt = [pscustomobject]@{
            createdAt=[DateTimeOffset]::UtcNow.AddSeconds(-1).ToString('o')
            rows=@([pscustomobject]@{ id=$offlineId; kind='task'; title='第一次恢复'; outcome='added' })
        }
        Save-Tasks $script:tasks $null -backupReceipt $offlineReceipt
        $receipt = [pscustomobject]@{ createdAt=[DateTimeOffset]::UtcNow.ToString('o'); rows=$backupPlan.skipped }
        Save-Tasks $script:tasks $null -backupReceipt $receipt
        $stored = Get-Content -LiteralPath $script:syncPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($stored.backupHistory.Count -ne 2 -or $stored.backupHistory[1].rows[0].title -ne '第一次恢复') {
            throw '重新读取恢复历史时遗失较早的批次。'
        }
        if (@(Get-TaskBackupReceiptRows | Where-Object status -eq '跳过重复').Count -ne $script:tasks.Count) {
            throw '恢复明细未记录跳过的重复项。'
        }
        $receiptTimer = [Windows.Threading.DispatcherTimer]::new()
        $receiptTimer.Interval = [TimeSpan]::FromMilliseconds(100)
        $receiptTimer.Add_Tick({
            param($sender,$e)
            $dialog = $main.OwnedWindows | Where-Object Title -eq '恢复明细' | Select-Object -First 1
            if ($dialog) {
                $sender.Stop()
                $dialog.Tag.filter.SelectedItem = '跳过重复'
                $items = $dialog.FindName('Choices')
                $items.SelectedIndex = 0
                $script:receiptSmokeOK = $items.Items.Count -gt 0 -and $dialog.Tag.detail.Text -match '跳过重复'
                $dialog.Close()
            }
        })
        $receiptTimer.Start()
        try { Show-TaskBackupReceipt $main } finally { $receiptTimer.Stop() }
        if (-not $script:receiptSmokeOK) { throw '恢复明细窗口的筛选或选中明细失败。' }
        for ($attempt=0; $script:syncState.pending.Count -and $attempt -lt 10; $attempt++) { Sync-MainTasks }
        if ($script:syncState.pending.Count) { throw '模拟冲突前未能清空录入队列。' }
        $conflictTask = Find-Task $offlineId
        [void](Invoke-CloudTasks $testKey 'PATCH' ('/v1/tasks/' + $offlineId) @{notes='鸿蒙备注'})
        Update-Task $conflictTask $conflictTask.title $conflictTask.completedAt -notes 'Windows 备注'
        Sync-MainTasks
        $failed = $script:syncState.pending | Where-Object { $_.failedStatus -eq 409 -and $_.conflicts.notes } | Select-Object -First 1
        if (-not $failed -or $failed.conflicts.notes -ne '鸿蒙备注') {
            $pendingStatus = ($script:syncState.pending | ForEach-Object { [string]$_.failedStatus + '/' + [bool]$_.conflicts }) -join ','
            throw "正式包未识别云端备注冲突。待上传状态：$pendingStatus"
        }
        Resolve-TaskConflict $failed $false
        Sync-MainTasks
        if ((Find-Task $offlineId).notes -ne '鸿蒙备注' -or $script:syncState.pending.Count) { throw '保留云端处理未上传成功。' }

        if (-not ('SuishenSmoke.Message' -as [type])) {
            Add-Type -Namespace SuishenSmoke -Name Message -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);'
        }
        Hide-MainWindowInTray
        $frame = [Windows.Threading.DispatcherFrame]::new()
        $globalQuickSmoke = [Windows.Threading.DispatcherTimer]::new()
        $globalQuickSmoke.Tag = $frame
        $globalQuickSmoke.Interval = [TimeSpan]::FromMilliseconds(120)
        $script:globalQuickSmokeTicks = 0
        $globalQuickSmoke.Add_Tick({
            param($sender, $eventArgs)
            $script:globalQuickSmokeTicks++
            $window = [Windows.PresentationSource]::CurrentSources |
                ForEach-Object { $_.RootVisual } | Where-Object { $_ -is [Windows.Window] -and $_.Title -eq '快速新增待办' } |
                Select-Object -First 1
            if ($window -and $script:globalQuickSmokeTicks -eq 1) {
                $window.Tag.field.Text = '托盘全局速记验收'
                $window.Tag.save.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            }
            if (-not $script:quickEntryOpen -or $script:globalQuickSmokeTicks -gt 10) {
                $sender.Stop()
                $sender.Tag.Continue = $false
                if ($window -and $window.IsVisible) { $window.Close() }
            }
        })
        if (-not [SuishenSmoke.Message]::PostMessage($script:quickHotkeyHandle, [QuickEntryHotkey]::Message,
            [IntPtr][QuickEntryHotkey]::Id, [IntPtr]::Zero)) { throw '原生快捷键消息未发送。' }
        $globalQuickSmoke.Start()
        try { [Windows.Threading.Dispatcher]::PushFrame($frame) } finally { $globalQuickSmoke.Stop() }
        if ($script:tasks[0].title -ne '托盘全局速记验收' -or $main.IsVisible) { throw '托盘全局速记保存失败，或意外打开了主窗口。' }
        $script:trayExitItem.PerformClick()
        if (-not $script:closingMain -or $script:cards.Count -ne 0) { throw '显式退出未关闭主窗口和桌面卡片。' }
        $finalLayout = Get-Content -LiteralPath $layoutFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($finalLayout.openCards.Count -ne 3) { throw '重启前未保留打开中的卡片。' }
        Write-Output 'Windows smoke test passed.'
    } else {
        $app = [Windows.Application]::Current
        if ($app) { [void]$main.ShowDialog() }
        else {
            $app = [Windows.Application]::new()
            $app.ShutdownMode = 'OnMainWindowClose'
            [void]$app.Run($main)
        }
    }
} catch {
    if ($SmokeDirectory) { throw }
    [void][Windows.MessageBox]::Show($_.Exception.Message, '随身待办')
    exit 1
} finally {
    if ($acquired) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
