param([string]$OutputName, [switch]$ShowUiSmoke, [string]$ReleaseVersion, [switch]$UseSourceVersion)

if ($PSBoundParameters.ContainsKey('ReleaseVersion') -and
    ($OutputName -or $ReleaseVersion -cnotmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')) {
    throw 'Specify a stable MAJOR.MINOR.PATCH ReleaseVersion without OutputName.'
}

if ($UseSourceVersion -and ($OutputName -or $ReleaseVersion -or $ShowUiSmoke)) { throw 'UseSourceVersion is for exact noninteractive CI builds.' }

$ErrorActionPreference = 'Stop'

$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$automation = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation\v4.0_3.0.0.0__31bf3856ad364e35\System.Management.Automation.dll'
$compiler = Join-Path $framework 'csc.exe'
$wpf = Join-Path $framework 'WPF\PresentationFramework.dll'
$destination = Join-Path $PSScriptRoot 'dist'
[void][IO.Directory]::CreateDirectory($destination)
$versionFile = Join-Path $PSScriptRoot 'release-version.txt'
$release = -not $OutputName
$buildMutex = [Threading.Mutex]::new($false, 'Local\SuishenTodoReleaseBuild')
$locked = $false
$assemblyInfo = $null
$staging = $null
try {
    try { $locked = $buildMutex.WaitOne(30000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw '另一个随身待办打包正在运行。' }

    $sourceVersion = [Version]([IO.File]::ReadAllText($versionFile).Trim())
    $previous = $sourceVersion
    foreach ($published in Get-ChildItem -LiteralPath $destination -Filter '随身待办-v*.exe') {
        if ($published.BaseName -match '^随身待办-v(\d+\.\d+\.\d+)$') {
            $publishedVersion = [Version]$Matches[1]
            if ($publishedVersion -gt $previous) { $previous = $publishedVersion }
        }
    }
    $version = [Version]::new($previous.Major, $previous.Minor, $previous.Build + 1)
    if ($UseSourceVersion) {
        if ($previous -ne $sourceVersion) { throw 'Existing build newer than source version' }
        $version = $sourceVersion
    }
    if ($ReleaseVersion) {
        $version = [Version]$ReleaseVersion
        if ($version -le $previous) {
            throw "ReleaseVersion $version must be newer than $previous."
        }
        if ($version.Major -gt 65534 -or $version.Minor -gt 65534 -or $version.Build -gt 65534) {
            throw 'ReleaseVersion exceeds .NET assembly version limits.'
        }
    }
    if ($release) { $OutputName = "随身待办-v$version.exe" }
    $outputPath = Join-Path $destination $OutputName
    $compiledPath = $outputPath
    if ($release -or $ShowUiSmoke) {
        $staging = (New-Item -Path $destination -Name ('.verify-' + [guid]::NewGuid().ToString('N')) -ItemType Directory).FullName
        $compiledPath = Join-Path $staging $OutputName
    }
    if (-not $ShowUiSmoke) {
        foreach ($scriptName in @('Dayboard.ps1','CloudTasks.ps1','Updates.ps1','CalendarEvents.ps1','LunarCalendar.ps1','MonitorLayouts.ps1','TaskBackup.ps1','TaskTemplates.ps1')) {
            $tokens = $null; $parseErrors = $null
            [void][Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText((Join-Path $PSScriptRoot $scriptName)),[ref]$tokens,[ref]$parseErrors)
            if ($parseErrors.Count) { throw ('Invalid ' + $scriptName + ': ' + $parseErrors[0].Message) }
        }
        foreach ($xaml in @('Main.xaml','Settings.xaml','TaskTemplates.xaml','BulkReschedule.xaml')) {
            [void][xml]([IO.File]::ReadAllText((Join-Path $PSScriptRoot $xaml)))
        }
    }

    $assemblyInfo = Join-Path ([IO.Path]::GetTempPath()) ("suishen-version-$([guid]::NewGuid().ToString('N')).cs")
    [IO.File]::WriteAllText($assemblyInfo, @"
using System.Reflection;
[assembly: AssemblyTitle("随身待办")]
[assembly: AssemblyProduct("随身待办")]
[assembly: AssemblyCompany("SuishenTodo")]
[assembly: AssemblyVersion("$version.0")]
[assembly: AssemblyFileVersion("$version.0")]
[assembly: AssemblyInformationalVersion("$version")]
"@, [Text.UTF8Encoding]::new($true))

    $arguments = @(
        '/nologo'
        '/target:winexe'
        '/platform:x64'
        ('/win32icon:' + (Join-Path $PSScriptRoot 'Dayboard.ico'))
        ('/win32manifest:' + (Join-Path $PSScriptRoot 'WindowsCompatibility.manifest'))
        ('/resource:' + (Join-Path $PSScriptRoot 'Dayboard.ico') + ',Dayboard.ico')
        '/optimize+'
        '/utf8output'
        '/codepage:65001'
        ('/out:' + $compiledPath)
        ('/reference:' + $automation)
        ('/reference:' + $wpf)
        ('/reference:' + (Join-Path $framework 'WPF\PresentationCore.dll'))
        ('/reference:' + (Join-Path $framework 'WPF\WindowsBase.dll'))
        ('/reference:' + (Join-Path $framework 'System.Xaml.dll'))
    )
    foreach ($name in @('Dayboard.ps1', 'CloudTasks.ps1', 'Updates.ps1', 'CalendarEvents.ps1', 'LunarCalendar.ps1', 'MonitorLayouts.ps1', 'TaskBackup.ps1', 'TaskTemplates.ps1', 'Theme.xaml', 'Main.xaml', 'Mini.xaml', 'Account.xaml', 'BindEmail.xaml', 'Settings.xaml', 'TaskTemplates.xaml', 'BulkReschedule.xaml', 'Holidays.json')) {
        $arguments += '/resource:' + (Join-Path $PSScriptRoot $name) + ',' + $name
    }
    & $compiler @arguments (Join-Path $PSScriptRoot 'Launcher.cs') (Join-Path $PSScriptRoot 'InstanceHandoff.cs') (Join-Path $PSScriptRoot 'CardStacking.cs') (Join-Path $PSScriptRoot 'LocalPhysicalMemory.cs') (Join-Path $PSScriptRoot 'QuickEntryHotkey.cs') $assemblyInfo
    if ($LASTEXITCODE) { throw "Build failed with exit code $LASTEXITCODE." }
    if ($ShowUiSmoke) {
        $smokePath = Join-Path $staging 'smoke'
        $readyFile = Join-Path $staging 'email-ready.txt'
        $outbox = Join-Path $staging 'test-outbox'
        $mailServer = [Diagnostics.Process]::new()
        $mailStarted = $false
        $tasksServer = [Diagnostics.Process]::new()
        $tasksStarted = $false
        $process = [Diagnostics.Process]::new()
        try {
            $mailServer.StartInfo.FileName = (Get-Command python.exe -ErrorAction Stop).Source
            $mailServer.StartInfo.UseShellExecute = $false
            $mailServer.StartInfo.CreateNoWindow = $true
            $mailServer.StartInfo.Arguments = '"{0}" --test-outbox "{1}" --ready-file "{2}"' -f (Join-Path $PSScriptRoot 'email_verification.py'), $outbox, $readyFile
            $mailStarted = $mailServer.Start()
            for ($attempt = 0; $attempt -lt 50 -and -not [IO.File]::Exists($readyFile) -and -not $mailServer.HasExited; $attempt++) {
                Start-Sleep -Milliseconds 100
            }
            if (-not [IO.File]::Exists($readyFile)) { throw '本地邮箱验证测试服务启动失败。' }
            $tasksFixture = Join-Path $staging 'sync-fixture'
            $tasksReady = Join-Path $tasksFixture 'ready.json'
            $tasksSource = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\dayboard-sync\smoke_todo.py')).Path
            $tasksServer.StartInfo.FileName = $mailServer.StartInfo.FileName
            $tasksServer.StartInfo.UseShellExecute = $false
            $tasksServer.StartInfo.CreateNoWindow = $true
            $tasksServer.StartInfo.Arguments = '-B "{0}" "{1}" --serve' -f $tasksSource, $tasksFixture
            $tasksStarted = $tasksServer.Start()
            for ($attempt = 0; $attempt -lt 50 -and -not [IO.File]::Exists($tasksReady) -and -not $tasksServer.HasExited; $attempt++) {
                Start-Sleep -Milliseconds 100
            }
            if (-not [IO.File]::Exists($tasksReady)) { throw '本地同步测试服务启动失败。' }
            $tasksTest = [IO.File]::ReadAllText($tasksReady) | ConvertFrom-Json
            $process.StartInfo.FileName = $compiledPath
            $process.StartInfo.UseShellExecute = $false
            $process.StartInfo.Arguments = '--smoke "' + $smokePath + '"'
            $process.StartInfo.EnvironmentVariables['SUISHEN_SMOKE_EMAIL_URL'] = [IO.File]::ReadAllText($readyFile).Trim()
            $process.StartInfo.EnvironmentVariables['SUISHEN_SMOKE_EMAIL_OUTBOX'] = $outbox
            $process.StartInfo.EnvironmentVariables['SUISHEN_SMOKE_TASKS_URL'] = $tasksTest.base
            $process.StartInfo.EnvironmentVariables['SUISHEN_SMOKE_TASKS_KEY'] = $tasksTest.key
            [void]$process.Start()
            if (-not $process.WaitForExit(40000)) {
                $process.Kill()
                $process.WaitForExit()
                throw '正式包验证超时。'
            }
            $resultPath = Join-Path $smokePath 'result.txt'
            if ($process.ExitCode -ne 0 -or -not [IO.File]::Exists($resultPath) -or [IO.File]::ReadAllText($resultPath) -ne 'OK') {
                if ([IO.File]::Exists($resultPath)) { throw ([IO.File]::ReadAllText($resultPath)) }
                throw '正式包验证失败。'
            }
        } finally {
            $process.Dispose()
            if ($tasksStarted -and -not $tasksServer.HasExited) {
                $tasksServer.Kill()
                $tasksServer.WaitForExit()
            }
            $tasksServer.Dispose()
            if ($mailStarted -and -not $mailServer.HasExited) {
                $mailServer.Kill()
                $mailServer.WaitForExit()
            }
            $mailServer.Dispose()
        }
    }
    if ($release -or $ShowUiSmoke) {
        if (-not $ShowUiSmoke) { Write-Verbose 'Background build: interactive UI smoke was not run.' }
        [IO.File]::Move($compiledPath, $outputPath)
    }
    if ($release -and -not $UseSourceVersion) {
        [IO.File]::WriteAllText($versionFile, "$version" + [Environment]::NewLine)
    }
    Get-Item -LiteralPath $outputPath
} finally {
    if ($assemblyInfo) { [IO.File]::Delete($assemblyInfo) }
    if ($staging -and (Split-Path -LiteralPath $staging) -eq (Resolve-Path -LiteralPath $destination).Path) {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($locked) { $buildMutex.ReleaseMutex() }
    $buildMutex.Dispose()
}
