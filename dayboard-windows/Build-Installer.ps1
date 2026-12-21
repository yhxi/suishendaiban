param(
    [Parameter(Mandatory)][string]$AppExe,
    [string]$Compiler = 'ISCC.exe'
)

$ErrorActionPreference = 'Stop'
$payload = (Get-Item -LiteralPath $AppExe).FullName
$info = [Diagnostics.FileVersionInfo]::GetVersionInfo($payload)
if ($info.ProductName -cne '随身待办' -or $info.CompanyName -cne 'SuishenTodo') {
    throw '请选择用 Build.ps1 生成的随身待办 Windows EXE。'
}
$version = [version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart)
$compilerPath = (Get-Command $Compiler -CommandType Application -ErrorAction Stop).Source
& $compilerPath "/DAppVersion=$version" "/DAppExe=$payload" (Join-Path $PSScriptRoot 'Installer.iss')
if ($LASTEXITCODE) { throw "Inno Setup 编译失败，退出码 $LASTEXITCODE。" }
Get-Item -LiteralPath (Join-Path $PSScriptRoot "dist\suishendaiban-windows-v$version-x64-setup.exe")
