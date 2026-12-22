<#
GitHub 下载器：候选池现场测速（两阶段）→ 排名缓存 → curl 续传动态换线 → SHA256 校验 → 大文件走迅雷。
用法: pwsh -File ghdl.ps1 <url> [<outdir>] [-Sha256 <hex>] [-RequireSha256] [-NoXunlei] [-ForceXunlei] [-NoCache] [-CacheMinutes <n>] [-Force] [-AsJson]

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE
FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.

本脚本仅用于下载公开可访问的资源，不托管任何第三方内容，也不保证任何镜像站点的
可用性、速度或安全性；镜像站点均为第三方服务，使用前请自行评估风险。请遵守当地
法律法规及 GitHub 服务条款，仅下载你有权下载的内容。本项目与 GitHub, Inc. 及任何
镜像提供方无关联。
#>
#Requires -Version 7.0
param(
    [Parameter(Position = 0, Mandatory = $true)]
    [string]$Url,

    [Parameter(Position = 1)]
    [string]$OutDir,

    [string]$Sha256,

    [switch]$NoXunlei,
    [switch]$ForceXunlei,
    [switch]$NoCache,
    [switch]$Force,
    [switch]$AsJson,
    [switch]$RequireSha256,

    [int]$ProbeSeconds = 4,
    [int]$MinSpeedKB = 100,
    [int]$CacheMinutes = 30,
    [int]$XunleiTimeoutSec = 1800,
    [string]$XunleiDir
)

$ErrorActionPreference = 'Stop'

# 跨平台检测：Windows 用 curl.exe + NUL + --ssl-no-revoke；其他平台用 curl + /dev/null
$IsWin = [bool]$IsWindows
$NullDev = if ($IsWin) { 'NUL' } else { '/dev/null' }
$Curl = $null
if (Get-Command curl.exe -ErrorAction SilentlyContinue) { $Curl = 'curl.exe' }
elseif (Get-Command curl -ErrorAction SilentlyContinue) { $Curl = 'curl' }
else { throw '未找到 curl：Windows 10/11 自带 curl.exe；Linux/macOS 请先安装 curl' }
$CurlTlsArgs = [string[]]@()
if ($IsWin) { $CurlTlsArgs = [string[]]@('--ssl-no-revoke') }

# 候选池：不分好坏、不删条目，每次现场测速决定先后。新增镜像直接加在这里。
$MirrorPool = @(
    '',                               # 直连
    'https://cdn.gh-proxy.com/',
    'https://gh-proxy.org/',
    'https://hk.gh-proxy.com/',
    'https://gh-proxy.com/',
    'https://ghproxy.net/',
    'https://ghfast.top/',
    'https://gh.llkk.cc/',
    'https://ghproxy.cfd/',
    'https://gitproxy.click/',
    'https://gh.ddlc.top/',
    'https://github.moeyy.xyz/',
    'https://hub.gitmirror.com/',
    'https://ghp.ci/',
    'https://gh.xmly.dev/',
    'https://mirror.ghproxy.com/'
)
# 只有 github.com 链接才走镜像前缀；其他 URL 只用直连，不把地址发给第三方代理
$UseMirrors = $Url -match '^https?://(www\.)?github\.com/'
if (-not $UseMirrors) { $MirrorPool = @('') }

$CacheDir = Join-Path $PSScriptRoot '.cache'
$RankCacheFile = Join-Path $CacheDir 'ghdl-rank.json'
$XunleiThresholdBytes = [int64]500 * 1MB

function Write-Log([string]$msg) {
    if (-not $AsJson) { Write-Host "[ghdl] $msg" }
}

function Exit-Fail([string]$msg) {
    if ($AsJson) {
        [pscustomobject]@{ ok = $false; error = $msg } | ConvertTo-Json -Depth 4
    }
    else { Write-Host "[ghdl] 失败: $msg" }
    exit 1
}

function Format-Size([double]$bytes) {
    if ($bytes -ge 1GB) { return '{0:N2} GB' -f ($bytes / 1GB) }
    if ($bytes -ge 1MB) { return '{0:N1} MB' -f ($bytes / 1MB) }
    return '{0:N0} KB' -f ($bytes / 1KB)
}

function Get-MirrorName([string]$prefix) {
    if (-not $prefix) { return 'direct' }
    try { return ([uri]$prefix).Host } catch { return $prefix }
}

function Get-GitHubHeaders {
    $h = @{ 'User-Agent' = 'ghdl'; Accept = 'application/vnd.github+json' }
    $tok = if ($env:GH_TOKEN) { $env:GH_TOKEN } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $null }
    if (-not $tok -and (Get-Command gh -ErrorAction SilentlyContinue)) {
        try {
            $out = & gh auth token 2>$null
            if ($LASTEXITCODE -eq 0 -and $out) { $tok = ("$out").Trim() }
        }
        catch { }
    }
    if ($tok) { $h['Authorization'] = "Bearer $tok" }
    return $h
}

function Get-GitHubAssetInfo([string]$url) {
    $m = [regex]::Match($url, '^https?://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/([^/?#]+)')
    if (-not $m.Success) { return $null }
    $owner = $m.Groups[1].Value
    $repo = $m.Groups[2].Value
    $tag = $m.Groups[3].Value
    $asset = [uri]::UnescapeDataString($m.Groups[4].Value)
    try {
        $headers = Get-GitHubHeaders
        $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$owner/$repo/releases/tags/$tag" -Headers $headers -TimeoutSec 20
        $a = @($rel.assets) | Where-Object { $_.name -eq $asset } | Select-Object -First 1
        $size = if ($a) { [int64]$a.size } else { 0 }
        $digest = $null
        $src = $null
        if ($a -and $a.digest -match '^sha256:([0-9a-fA-F]{64})$') {
            $digest = $Matches[1].ToLower(); $src = 'api'
        }
        if (-not $digest) {
            $sums = @($rel.assets) | Where-Object {
                $_.name -match '^(?i)(sha256sums?|checksums?)(\.(txt|sha256))?$' -or
                $_.name -match '^(?i)sha256sums?(\.txt)?$' -or
                $_.name -eq "$asset.sha256" -or $_.name -eq "$asset.sha256.txt"
            } | Select-Object -First 1
            if ($sums) {
                try {
                    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ghdl-sums-" + [Guid]::NewGuid().ToString('N') + '.txt')
                    try {
                        # 校验文件也走镜像池：直连 GitHub 经常超时，代理通常 1-3 秒就回
                        $mirrors = @('https://cdn.gh-proxy.com/', 'https://gh-proxy.org/', 'https://gh-proxy.com/',
                            'https://hk.gh-proxy.com/', 'https://ghproxy.net/')
                        $sumUrls = @($sums.browser_download_url) + @($mirrors | ForEach-Object { $_ + $sums.browser_download_url })
                        $gotSums = $false
                        foreach ($attempt in 1..2) {
                            $done = @($sumUrls | ForEach-Object -Parallel {
                                $u = $_
                                $t = Join-Path ([IO.Path]::GetTempPath()) ("ghdl-s-" + [Guid]::NewGuid().ToString('N') + '.txt')
                                $o = & $using:Curl -sS -L @($using:CurlTlsArgs) --max-time 4 -A 'ghdl' -o $t -w '%{http_code}' -- $u 2>$null
                                if ($o -eq '200' -and (Test-Path $t) -and (Get-Item $t).Length -gt 0) { return $t }
                                Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue
                                return $null
                            } -ThrottleLimit 6)
                            $hit = @($done | Where-Object { $_ } | Select-Object -First 1)
                            if ($hit.Count -gt 0) {
                                Copy-Item -LiteralPath $hit[0] -Destination $tmp -Force
                                $done | Where-Object { $_ } | ForEach-Object { Remove-Item -LiteralPath $_ -Force -ErrorAction SilentlyContinue }
                                $gotSums = $true
                                break
                            }
                        }
                        $txt = if ($gotSums -and (Test-Path $tmp)) { [IO.File]::ReadAllText($tmp) } else { '' }
                    }
                    finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
                    # sha256sum 格式: "<hex>  <name>" 或 PowerShell Get-FileHash 格式: "SHA256 hash of <name>:\n<hex>"
                    foreach ($line in ($txt -split "`r?`n")) {
                        $mm = [regex]::Match($line.Trim(), '^([0-9a-fA-F]{64})\s+\*?(.+)$')
                        if ($mm.Success -and (Split-Path $mm.Groups[2].Value.Trim() -Leaf) -eq $asset) {
                            $digest = $mm.Groups[1].Value.ToLower(); $src = $sums.name; break
                        }
                    }
                    if (-not $digest) {
                        $mm = [regex]::Match($txt, '(?is)SHA256\s+hash\s+of\s+' + [regex]::Escape($asset) + ':\s*([0-9a-fA-F]{64})')
                        if ($mm.Success) { $digest = $mm.Groups[1].Value.ToLower(); $src = $sums.name }
                    }
                }
                catch { }
            }
        }
        return [pscustomobject]@{ size = $size; sha256 = $digest; shaSource = $src }
    }
    catch {
        return $null
    }
}

function Get-RemoteSize([string]$targetUrl, [string]$prefix) {
    $u = if ($prefix) { $prefix + $targetUrl } else { $targetUrl }
    $hdr = & $Curl -sS -L -I @CurlTlsArgs --max-time 15 -- $u 2>$null
    $cl = $hdr | Select-String -Pattern '^content-length:\s*(\d+)' | Select-Object -Last 1
    if ($cl) { return [int64]$cl.Matches[0].Groups[1].Value }
    return 0
}

function Invoke-Probe([string]$targetUrl, [int]$probeSec, [int64]$expectedSize) {
    $expSize = $expectedSize
    $roughSec = [math]::Min($probeSec, 3)
    # 阶段 1：并发粗测（256KB 采样，最多 3 秒），筛出可达通道
    $raw = $MirrorPool | ForEach-Object -Parallel {
        $pref = $_
        $u = if ($pref) { $pref + $using:targetUrl } else { $using:targetUrl }
        $out = & $using:Curl -sS -L @($using:CurlTlsArgs) --max-time $using:roughSec -r 0-262143 -o $using:NullDev -w '%{http_code} %{speed_download} %{size_download}' -- $u 2>$null
        $p = ("$out").Trim() -split '\s+'
        $name = 'direct'
        if ($pref) { try { $name = ([uri]$pref).Host } catch { $name = $pref } }
        [pscustomobject]@{
            prefix = $pref
            name   = $name
            code   = if ($p.Count -ge 1) { $p[0] } else { '000' }
            speed  = if ($p.Count -ge 2 -and $p[1] -match '^[\d.]+$') { [double]$p[1] } else { 0 }
            size   = if ($p.Count -ge 3 -and $p[2] -match '^[\d.]+$') { [double]$p[2] } else { 0 }
        }
    } -ThrottleLimit 16

    $working = @($raw | Where-Object {
            if ($expSize -gt 0) {
                ($_.code -eq '206' -and $_.size -gt 0) -or ($_.code -eq '200' -and $_.size -eq $expSize)
            }
            else {
                ($_.code -eq '206' -and $_.size -ge 8192) -or ($_.code -eq '200' -and $_.size -ge 131072)
            }
        } | Sort-Object speed -Descending)

    # 阶段 2：前 2 名顺序复测（256KB 采样、最多 2 秒）——并发会抢带宽导致失真，单测更接近真实下载速度
    $top = @($working | Select-Object -First 2)
    if ($top.Count -gt 0) {
        $reprobeSec = [math]::Min($probeSec, 2)
        $reprobed = @()
        foreach ($c in $top) {
            $u = if ($c.prefix) { $c.prefix + $targetUrl } else { $targetUrl }
            $got = $null
            foreach ($attempt in 1..2) {
                $o = & $Curl -sS -L @CurlTlsArgs --max-time $reprobeSec -r 0-262143 -o $NullDev -w '%{http_code} %{speed_download} %{size_download}' -- $u 2>$null
                $q = ("$o").Trim() -split '\s+'
                $cd = if ($q.Count -ge 1) { $q[0] } else { '000' }
                $spd = if ($q.Count -ge 2 -and $q[1] -match '^[\d.]+$') { [double]$q[1] } else { 0 }
                $siz = if ($q.Count -ge 3 -and $q[2] -match '^[\d.]+$') { [double]$q[2] } else { 0 }
                $valid = ($cd -eq '206' -and $siz -gt 0) -or
                         ($cd -eq '200' -and (($expSize -gt 0 -and $siz -eq $expSize) -or ($expSize -le 0 -and $siz -ge 131072)))
                if ($valid) { $got = [pscustomobject]@{ speed = $spd; size = $siz }; break }
                if ($attempt -eq 1) { Start-Sleep -Milliseconds 400 }
            }
            if ($got) { $c.speed = $got.speed; $c.size = $got.size; $reprobed += $c }
        }
        if ($reprobed.Count -gt 0) {
            $rest = @($working | Where-Object { $reprobed -notcontains $_ })
            $working = @(@($reprobed) + @($rest) | Sort-Object speed -Descending)
        }
        else {
            Write-Log '阶段 2 复测未取到结果，沿用粗测排名'
        }
    }
    return , $working
}

function Read-RankCache {
    if ($NoCache -or -not $UseMirrors -or $CacheMinutes -le 0 -or -not (Test-Path $RankCacheFile)) { return $null }
    try {
        $e = Get-Content $RankCacheFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $age = (Get-Date) - [datetime]$e.created
        if ($age.TotalMinutes -le $CacheMinutes -and @($e.ranking).Count -gt 0) {
            return [pscustomobject]@{ ageMinutes = [math]::Round($age.TotalMinutes, 1); ranking = @($e.ranking) }
        }
    }
    catch { }
    return $null
}

function Write-RankCache($ranking) {
    try {
        if (-not (Test-Path $CacheDir)) { New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null }
        [pscustomobject]@{ created = (Get-Date).ToString('o'); ranking = @($ranking) } |
            ConvertTo-Json -Depth 5 | Set-Content -Path $RankCacheFile -Encoding UTF8
    }
    catch { }
}

function Invoke-MirrorDownload([string]$url, [string]$outFile, [int64]$expectedSize, $ranking, [switch]$Relaxed) {
    foreach ($cand in $ranking) {
        $name = if ($cand.name) { $cand.name } else { Get-MirrorName $cand.prefix }
        $u = if ($cand.prefix) { $cand.prefix + $url } else { $url }
        # 动态限速：低于该通道实测速度的 25%（下限 MinSpeedKB，上限 1MB/s）持续 10 秒就换线；-Relaxed 时放宽
        $candSpeed = if ($cand.speed) { [double]$cand.speed } else { 0 }
        $speedLimit = if ($Relaxed) { 10240 } else { [int][math]::Max($MinSpeedKB * 1024, [math]::Min($candSpeed * 0.25, 1MB)) }
        $speedTime = if ($Relaxed) { 30 } else { 10 }
        $tryNoResume = $false
        while ($true) {
            $before = if (Test-Path $outFile) { (Get-Item $outFile).Length } else { 0 }
            $cargs = @('-sS', '-L') + $CurlTlsArgs + @('--connect-timeout', '15',
                '--speed-limit', "$speedLimit", '--speed-time', "$speedTime",
                '-o', $outFile, '-w', '%{http_code} %{size_download}')
            if ($before -gt 0 -and -not $tryNoResume) { $cargs += @('-C', '-') }
            $cargs += @('--', $u)
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $w = & $Curl @cargs 2>$null
            $exit = $LASTEXITCODE
            $p = ("$w").Trim() -split '\s+'
            $code = if ($p.Count -ge 1) { $p[0] } else { '000' }
            $got = if ($p.Count -ge 2 -and $p[1] -match '^\d+$') { [int64]$p[1] } else { 0 }
            $cur = if (Test-Path $outFile) { (Get-Item $outFile).Length } else { 0 }
            $complete = ($expectedSize -gt 0 -and $cur -eq $expectedSize) -or
                        ($expectedSize -le 0 -and $exit -eq 0 -and ($code -eq '200' -or $code -eq '206'))
            if ($complete) {
                $sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
                $speedKb = if ($sw.Elapsed.TotalSeconds -gt 0.05) { [math]::Round($got / $sw.Elapsed.TotalSeconds / 1KB) } else { 0 }
                return [pscustomobject]@{ ok = $true; mirror = $name; seconds = $sec; speedKb = $speedKb }
            }
            # 服务器不支持 Range 续传（curl exit 33）：删掉残文件，从头重试一次
            if ($exit -eq 33 -and $before -gt 0 -and -not $tryNoResume) {
                Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
                $tryNoResume = $true
                continue
            }
            # 代理返回错误页时会写进文件，回滚到本次尝试前的大小
            if ((Test-Path $outFile) -and $cur -gt $before -and $code -notin '206', '416') {
                try {
                    $fs = [IO.File]::Open($outFile, 'Open', 'Write')
                    $fs.SetLength($before); $fs.Close()
                }
                catch { }
            }
            $why = if ($code -eq '416') { '416 范围不符' }
                   elseif ($exit -eq 28) { "低于 $([math]::Round($speedLimit/1KB))KB/s 持续 ${speedTime}s" }
                   elseif ($exit -ne 0) { "curl=$exit http=$code" }
                   else { "http=$code 已得 $([math]::Round($cur/1KB))KB" }
            Write-Log "换线: $name 失败 ($why)"
            break
        }
    }
    return [pscustomobject]@{ ok = $false }
}

function Invoke-Xunlei([string]$url, [string]$fileName, [int64]$expectedSize, [string]$outFile, [int]$timeoutSec) {
    $dir = if ($XunleiDir) { $XunleiDir } else { Join-Path $HOME 'Downloads' }
    if (-not (Test-Path $dir)) { throw "迅雷目录不存在: $dir（可用 -XunleiDir 指定）" }
    $dest = Join-Path $dir $fileName
    $done = $false
    if (Test-Path $dest) {
        $len = (Get-Item $dest).Length
        if ($len -gt 0 -and (($expectedSize -gt 0 -and $len -eq $expectedSize) -or $expectedSize -le 0)) { $done = $true }
        elseif ($len -eq 0) { Remove-Item -LiteralPath $dest -Force }
    }
    if (-not $done) {
        $t = New-Object -ComObject ThunderAgent.Agent64
        [void]$t.AddTask($url, $fileName, $dir, '', '', 0, 0, 0)
        [void]$t.CommitTasks()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
            Start-Sleep -Seconds 2
            if (Test-Path $dest) {
                $len = (Get-Item $dest).Length
                if ($expectedSize -gt 0 -and $len -eq $expectedSize) { $done = $true; break }
                if ($expectedSize -le 0 -and $len -gt 0 -and -not (Test-Path "$dest.xltd")) { $done = $true; break }
            }
        }
        if (-not $done) { throw "迅雷超时（${timeoutSec}s）未完成" }
    }
    Move-Item -LiteralPath $dest -Destination $outFile -Force
}

# ---------- 主流程 ----------
# 非 Windows 没有迅雷 COM，自动禁用迅雷分支；Windows 上未装迅雷也自动禁用
$XunleiAvailable = $IsWin -and (-not $NoXunlei)
if ($XunleiAvailable -and -not $XunleiDir) {
    $XunleiDir = if (Test-Path 'D:\迅雷下载') { 'D:\迅雷下载' } else { Join-Path $HOME 'Downloads' }
}
if ($XunleiAvailable) {
    try {
        if (-not [type]::GetTypeFromProgID('ThunderAgent.Agent64')) { $XunleiAvailable = $false }
    }
    catch { $XunleiAvailable = $false }
    if (-not $XunleiAvailable) { Write-Log '未检测到迅雷 COM，已自动禁用迅雷分支' }
}
elseif (-not $IsWin) { Write-Log '非 Windows 平台：已自动禁用迅雷分支' }

$fileName = [uri]::UnescapeDataString(([uri]$Url).AbsolutePath.TrimEnd('/').Split('/')[-1])
if (-not $fileName) { Exit-Fail '无法从 URL 解析文件名' }
# 未指定输出目录时：Windows 用系统"下载"文件夹（如 C:\Users\<用户>\Downloads），其他平台用 ~/Downloads
if (-not $OutDir) {
    $OutDir = Join-Path $HOME 'Downloads'
    if ($IsWin) {
        try {
            $dl = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
            if ($dl) { $OutDir = $dl }
        }
        catch { }
    }
}
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$outFile = Join-Path (Resolve-Path $OutDir).Path $fileName

$info = Get-GitHubAssetInfo $Url
$expectedSize = if ($info) { [int64]$info.size } else { [int64]0 }
$expectedSha = if ($Sha256) { $Sha256.Trim().ToLower() -replace '^sha256:' } elseif ($info -and $info.sha256) { $info.sha256 } else { $null }
$shaSource = if ($Sha256) { '参数' } elseif ($info -and $info.shaSource) { $info.shaSource } else { $null }

Write-Log ("源: {0} | 大小: {1} | sha256: {2}" -f $fileName, $(if ($expectedSize -gt 0) { Format-Size $expectedSize } else { '未知' }), $(if ($expectedSha) { "有($shaSource)" } else { '无' }))

if ($RequireSha256 -and -not $expectedSha) {
    Exit-Fail '未获取到官方 SHA256，且指定了 -RequireSha256，中止下载'
}

function Test-ExistingFile {
    if ($Force -or -not (Test-Path $outFile)) { return $false }
    $len = (Get-Item $outFile).Length
    if ($expectedSize -gt 0 -and $len -ne $expectedSize) { return $false }
    if ($len -eq 0) { return $false }
    if ($expectedSha) {
        return ((Get-FileHash -Algorithm SHA256 -LiteralPath $outFile).Hash.ToLower() -eq $expectedSha)
    }
    return ($expectedSize -gt 0)
}

if (Test-ExistingFile) {
    $res = [pscustomobject]@{ ok = $true; file = $outFile; mirror = '已存在'; bytes = (Get-Item $outFile).Length; seconds = 0; speedKb = 0; sha256 = $expectedSha; verified = [bool]$expectedSha; via = 'existing' }
    if ($AsJson) { $res | ConvertTo-Json -Depth 4 } else { Write-Log "已存在且校验通过: $outFile" }
    exit 0
}
# -Force 时删掉旧文件，否则会被 -C - 当成续传起点（416 直接判完成）
if ($Force -and (Test-Path $outFile)) {
    Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
}
# 已有同大小但校验不符的文件：先改名，避免被 -C - 当成续传
if (-not $Force -and (Test-Path $outFile) -and $expectedSha -and $expectedSize -gt 0 -and (Get-Item $outFile).Length -eq $expectedSize) {
    $bad = "$outFile.bad"
    Move-Item -LiteralPath $outFile -Destination $bad -Force
    Write-Log "已有文件校验不符，已改名 $bad，重新下载"
}

$cached = Read-RankCache
$fresh = $false
$ranking = $null
if ($cached) {
    $ranking = $cached.ranking
    Write-Log ("排名(缓存 {0} 分钟前): {1}" -f $cached.ageMinutes, (($ranking | ForEach-Object { "$($_.name) $([math]::Round($_.speed/1KB))KB/s" }) -join ' > '))
}
else {
    $fresh = $true
    if ($UseMirrors) {
        $ranking = Invoke-Probe $Url $ProbeSeconds $expectedSize
        Write-RankCache $ranking
        $desc = if (@($ranking).Count -gt 0) { ($ranking | ForEach-Object { "$($_.name) $([math]::Round($_.speed/1KB))KB/s" }) -join ' > ' } else { '无可用' }
        Write-Log "测速: $desc"
    }
    else {
        $ranking = @([pscustomobject]@{ prefix = ''; name = 'direct'; speed = 0; size = 0 })
    }
}

if ($expectedSize -le 0 -and @($ranking).Count -gt 0) {
    $expectedSize = Get-RemoteSize $Url $ranking[0].prefix
    if ($expectedSize -gt 0) { Write-Log "大小(HEAD): $(Format-Size $expectedSize)" }
}

$viable = @($ranking | Where-Object { $_.speed -ge ($MinSpeedKB * 1024) })
$useXunlei = $false
$reason = ''
if ($XunleiAvailable) {
    if ($ForceXunlei) { $useXunlei = $true; $reason = '强制' }
    elseif ($expectedSize -ge $XunleiThresholdBytes) { $useXunlei = $true; $reason = "≥500MB" }
    elseif ($viable.Count -eq 0) { $useXunlei = $true; $reason = "无镜像达 ${MinSpeedKB}KB/s" }
}

$result = $null
if ($useXunlei) {
    Write-Log "走迅雷（$reason）: $fileName"
    try {
        Invoke-Xunlei $Url $fileName $expectedSize $outFile $XunleiTimeoutSec
        $result = [pscustomobject]@{ ok = $true; file = $outFile; mirror = '迅雷'; bytes = (Get-Item $outFile).Length; seconds = 0; speedKb = 0; sha256 = $expectedSha; verified = $false; via = 'xunlei' }
    }
    catch { Write-Log "迅雷失败: $_" }
}

if (-not $result) {
    $order = if ($viable.Count -gt 0) { $viable } else { @($ranking) }
    if (@($order).Count -eq 0) {
        Write-Log '所有通道测速失败，最后尝试直连'
        $order = @([pscustomobject]@{ prefix = ''; name = 'direct'; speed = 0 })
    }
    $dl = Invoke-MirrorDownload $Url $outFile $expectedSize $order
    if (-not $dl.ok -and $cached) {
        Write-Log '缓存排名全部失败，重新测速'
        $fresh = $true
        $ranking = Invoke-Probe $Url $ProbeSeconds $expectedSize
        Write-RankCache $ranking
        if (@($ranking).Count -gt 0) { $dl = Invoke-MirrorDownload $Url $outFile $expectedSize $ranking }
    }
    if (-not $dl.ok) {
        if ($XunleiAvailable) {
            Write-Log '镜像全部失败，转迅雷'
            try {
                Invoke-Xunlei $Url $fileName $expectedSize $outFile $XunleiTimeoutSec
                $dl = [pscustomobject]@{ ok = $true; mirror = '迅雷'; seconds = 0; speedKb = 0 }
            }
            catch { Write-Log "迅雷失败: $_" }
        }
    }
    if (-not $dl.ok) {
        Write-Log '所有通道都被限速中断，放宽限速重试'
        $relaxOrder = if ($viable.Count -gt 0) { $viable } else { @($ranking) }
        if (@($relaxOrder).Count -eq 0) { $relaxOrder = $order }
        $dl = Invoke-MirrorDownload $Url $outFile $expectedSize $relaxOrder -Relaxed
    }
    if (-not $dl.ok) { Exit-Fail '所有通道均未完成下载' }
    $result = [pscustomobject]@{ ok = $true; file = $outFile; mirror = $dl.mirror; bytes = (Get-Item $outFile).Length; seconds = $dl.seconds; speedKb = $dl.speedKb; sha256 = $expectedSha; verified = $false; via = 'mirror' }
    if ($result.via -eq 'mirror') {
        Write-Log ("下载: {0} {1} 用时 {2}s ({3} KB/s)" -f $result.mirror, (Format-Size $result.bytes), $result.seconds, $result.speedKb)
    }
}

# 校验
$actualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $outFile).Hash.ToLower()
if ($expectedSha) {
    if ($actualSha -ne $expectedSha) {
        $bad = "$outFile.bad"
        Move-Item -LiteralPath $outFile -Destination $bad -Force
        Exit-Fail "校验失败: 期望 $expectedSha 实得 $actualSha，已改名 $bad"
    }
    $result.verified = $true
    Write-Log ("校验: OK ({0}) {1} — 官方校验已通过，无需再核对" -f $shaSource, $actualSha)
}
else {
    $result.sha256 = $actualSha
    Write-Log "校验: 无官方校验值，仅记录实际 sha256 $actualSha（可用 -Sha256 手动指定校验值）"
}

if ($AsJson) { $result | ConvertTo-Json -Depth 4 }
else { Write-Log "完成: $outFile" }
exit 0
