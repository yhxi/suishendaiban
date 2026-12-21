function Find-WindowsRelease($releases, [version]$current) {
    $best = $null
    foreach ($release in @($releases)) {
        if ($null -eq $release -or $release.draft -ne $false -or $release.prerelease -ne $false -or
            $release.tag_name -cnotmatch '^(?:windows-)?v((?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4})\.(?:0|[1-9][0-9]{0,4}))$') { continue }
        $number = [version]$Matches[1]
        if ($number -le $current -or ($best -and ($number -lt $best.version -or
            ($number -eq $best.version -and $release.tag_name -clike 'windows-*')))) { continue }
        $installer = "suishendaiban-windows-v$number-x64-setup.exe"
        $name = if ($release.assets | Where-Object name -ceq $installer) { $installer } else { "suishendaiban-windows-v$number-x64.exe" }
        $url = "https://github.com/yhxi/suishendaiban/releases/download/$($release.tag_name)/$name"
        $asset = @($release.assets | Where-Object { $_.name -ceq $name -and $_.browser_download_url -ceq $url })
        if ($asset.Count -ne 1 -or $asset[0].state -cne 'uploaded' -or
            $asset[0].digest -cnotmatch '^sha256:[0-9a-f]{64}$' -or
            ($asset[0].size -isnot [int] -and $asset[0].size -isnot [long]) -or
            $asset[0].size -le 0 -or $asset[0].size -gt 26214400) { continue }
        $best = [pscustomobject]@{version=$number; name=$name; url=$url; digest=$asset[0].digest; size=[long]$asset[0].size}
    }
    $best
}

function Confirm-WindowsReleaseFile([string]$path, $release) {
    if ($release.digest -cnotmatch '^sha256:[\da-f]{64}$' -or -not [IO.File]::Exists($path) -or
        ([IO.FileInfo]$path).Length -ne $release.size) { return $false }
    $stream = [IO.File]::OpenRead($path)
    try {
        $sha256 = [Security.Cryptography.SHA256]::Create()
        try { $actual = [BitConverter]::ToString($sha256.ComputeHash($stream)).Replace('-', '') }
        finally { $sha256.Dispose() }
    } finally { $stream.Dispose() }
    if ($actual -ine $release.digest.Substring(7)) { return $false }
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($path)
    $version = [version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart)
    ([string]$info.ProductName).TrimEnd() -ceq '随身待办' -and
        ([string]$info.CompanyName).TrimEnd() -ceq 'SuishenTodo' -and $version -eq $release.version
}

function Get-WindowsUpdate([string]$installed, [string]$folder) {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $best = $null
    # Releases are ordered by creation, not by platform or numeric version.
    for ($page=1; $page -le 3; $page++) {
        $request = @{
            Uri = "https://api.github.com/repos/yhxi/suishendaiban/releases?per_page=100&page=$page"
            UseBasicParsing = $true; TimeoutSec = 18; UserAgent = 'SuishenTodo-Windows-Updater'
            Headers = @{ Accept = 'application/vnd.github+json' }
        }
        $releases = @(Invoke-RestMethod @request | ForEach-Object { $_ })
        $candidate = Find-WindowsRelease $releases ([version]$installed)
        if ($candidate -and (-not $best -or $candidate.version -gt $best.version)) { $best = $candidate }
        if ($releases.Count -lt 100) { break }
    }
    if (-not $best) { return [pscustomobject]@{state='current'} }
    if ($best.size -le 0 -or $best.size -gt 26214400 -or $best.digest -cnotmatch '^sha256:[\da-f]{64}$') {
        throw '该版本缺少有效的 GitHub 校验信息，未下载。'
    }
    [void][IO.Directory]::CreateDirectory($folder)
    $path = Join-Path $folder $best.name
    if (-not (Confirm-WindowsReleaseFile $path $best)) {
        $temp = Join-Path $folder ('.download-' + [guid]::NewGuid().ToString('N'))
        try {
            $uri = [Uri]$best.url
            $downloaded = $false
            for ($hop=0; $hop -le 4; $hop++) {
                if ($uri.Scheme -ne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo -or
                    $uri.Host -cnotin @('github.com','release-assets.githubusercontent.com','objects.githubusercontent.com')) {
                    throw 'GitHub 下载地址无效。'
                }
                $req = [Net.HttpWebRequest][Net.WebRequest]::Create($uri)
                $req.AllowAutoRedirect = $false
                $req.Timeout = 20000
                $req.ReadWriteTimeout = 20000
                $req.UserAgent = 'SuishenTodo-Windows-Updater'
                $response = [Net.HttpWebResponse]$req.GetResponse()
                try {
                    $status = [int]$response.StatusCode
                    if ($status -in @(301,302,303,307,308)) {
                        $location = $response.Headers['Location']
                        if (-not $location) { throw 'GitHub 下载跳转缺少地址。' }
                        $uri = [Uri]::new($uri, $location)
                        continue
                    }
                    if ($status -ne 200 -or ($response.ContentLength -ge 0 -and $response.ContentLength -ne $best.size)) {
                        throw 'GitHub 下载文件大小异常。'
                    }
                    $inputStream = $response.GetResponseStream()
                    $outputStream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
                    try {
                        $buffer = New-Object byte[] 65536
                        $total = [long]0
                        while (($count=$inputStream.Read($buffer,0,$buffer.Length)) -gt 0) {
                            $total += $count
                            if ($total -gt $best.size) { throw 'GitHub 下载文件大小异常。' }
                            $outputStream.Write($buffer,0,$count)
                        }
                    } finally { $outputStream.Dispose(); $inputStream.Dispose() }
                    $downloaded = $true
                    break
                } finally { $response.Dispose() }
            }
            if (-not $downloaded -or -not (Confirm-WindowsReleaseFile $temp $best)) { throw '下载校验未通过，旧版不受影响。' }
            if ([IO.File]::Exists($path)) { [IO.File]::Replace($temp,$path,$null) }
            else { [IO.File]::Move($temp,$path) }
        } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    }
    [pscustomobject]@{state='ready';path=$path;release=$best}
}
