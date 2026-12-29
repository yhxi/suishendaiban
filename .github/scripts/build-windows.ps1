$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$project = Join-Path $root 'dayboard-windows'
$version = [IO.File]::ReadAllText((Join-Path $project 'release-version.txt')).Trim()
if ($version -cnotmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') { throw 'Invalid source release version' }
# The app uses Windows PowerShell 5.1 and WPF. It needs an explicit UTF-8 BOM for
# scripts containing Chinese; only this disposable checked-out runner is normalized.
Get-ChildItem -LiteralPath $project -File | Where-Object Extension -In '.ps1','.iss' | ForEach-Object {
    $text = [IO.File]::ReadAllText($_.FullName)
    [IO.File]::WriteAllText($_.FullName, $text, [Text.UTF8Encoding]::new($true))
}
$legacy = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$tests = @(Get-ChildItem -LiteralPath $project -Filter 'Test-*.ps1' -File | Sort-Object Name)
if ($tests.Count -lt 15) { throw 'Missing Windows regression suites' }
foreach ($test in $tests) {
    Write-Host "Running $($test.Name)"
    & $legacy -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File $test.FullName
    if ($LASTEXITCODE -ne 0) { throw "Regression failed: $($test.Name)" }
}
& $legacy -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File (Join-Path $project 'Build.ps1') -UseSourceVersion
if ($LASTEXITCODE -ne 0) { throw 'Windows packaging failed' }
$portable = @(Get-ChildItem (Join-Path $project 'dist') -File -Filter "*-v$version.exe")
if ($portable.Count -ne 1) { throw 'Expected exactly one versioned Windows EXE' }
$info = [Diagnostics.FileVersionInfo]::GetVersionInfo($portable[0].FullName)
if ($info.FileVersion -ne "$version.0") { throw "EXE version mismatch: $($info.FileVersion)" }
& $legacy -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File (Join-Path $project 'Build-Installer.ps1') -AppExe $portable[0].FullName -Compiler $env:ISCC
if ($LASTEXITCODE -ne 0) { throw 'Installer packaging failed' }
$setup = Join-Path $project "dist\suishendaiban-windows-v$version-x64-setup.exe"
if (-not (Test-Path -LiteralPath $setup -PathType Leaf)) { throw 'Installer missing' }
$setupInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($setup)
$setupVersion = [Version]::new($setupInfo.FileMajorPart, $setupInfo.FileMinorPart, $setupInfo.FileBuildPart, $setupInfo.FilePrivatePart)
if ($setupVersion -ne [Version]"$version.0") { throw "Installer numeric version mismatch: $setupVersion" }
$out = Join-Path $root 'ci-output'
New-Item -ItemType Directory -Path $out -Force | Out-Null
Copy-Item -LiteralPath $portable[0].FullName -Destination (Join-Path $out "suishendaiban-windows-v$version-x64.exe")
Copy-Item -LiteralPath $setup -Destination $out
"version=$version" | Out-File -Encoding utf8 -Append $env:GITHUB_OUTPUT
Get-ChildItem $out | Get-FileHash -Algorithm SHA256 | Format-Table
Write-Host "PASS: $($tests.Count) regression suites and both Windows packages. Interactive UI smoke is not run on the hosted runner."
