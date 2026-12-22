# ghdl.ps1

GitHub release 下载器（PowerShell 7+）。不维护静态镜像名单，每次使用时现场测速（缓存 30 分钟内可复用），选最快的通道下载，并自动做 SHA256 校验。

## 特性

- **候选池现场测速（两阶段）**：直连 + 一批 GitHub 代理，阶段 1 并发粗测（256KB 采样，最多 3 秒）筛出可达通道，阶段 2 对前 2 名顺序复测（256KB 采样，最多 2 秒；失败自动重试一次，仍失败才沿用粗测排名），按实测速度排序
- **排名缓存**：测速结果缓存 30 分钟（脚本所在目录下的 `.cache/ghdl-rank.json`，`-CacheMinutes` 可调），过期自动重测；缓存里的通道全部失败时也会重测
- **断点续传 + 动态换线**：`curl -C -` 续传；单条通道速度低于它实测速度的 25%（下限 `-MinSpeedKB`，上限 1MB/s）持续 10 秒或返回异常时自动换下一条通道；所有通道都被限速中断后，自动放宽限速重试一遍；服务器不支持 Range 时自动从头重试；代理返回的错误页会回滚文件长度
- **SHA256 校验**：自动从 GitHub API 的 `assets[].digest` 或 release 里的 `sha256sums.txt` / `checksums.txt` / `*.sha256` 取官方校验值；不匹配时把文件改名为 `.bad` 并报错退出；`-RequireSha256` 可在拿不到官方校验值时直接中止
- **迅雷兜底（可选，仅 Windows）**：目标 ≥500MB 或没有任何通道达到 100KB/s 时，自动通过迅雷 COM 接口投递任务；未装迅雷或非 Windows 自动跳过
- **简洁输出**：只打印几行 `[ghdl]` 摘要，支持 `-AsJson`

## 环境要求

- PowerShell 7+（`pwsh`）：Windows / Linux / macOS 均可
- `curl`：Windows 10/11 自带 `curl.exe`；Linux/macOS 一般已自带 `curl`
- 迅雷（可选，仅 Windows；不需要时加 `-NoXunlei`，未安装会自动跳过）

## 快速开始

### 1. 检查环境

```powershell
pwsh --version     # 需要 7.x；没有的话：winget install Microsoft.PowerShell
curl --version     # Windows 用 curl.exe --version
```

### 2. 获取脚本（二选一）

```powershell
# 方式 A：只下载单文件
Invoke-WebRequest -Uri "https://raw.githubusercontent.com/Saberdhr/gh-mirror-downloader/main/ghdl.ps1" -OutFile ghdl.ps1

# 方式 B：克隆整个仓库
git clone https://github.com/Saberdhr/gh-mirror-downloader.git
cd gh-mirror-downloader
```

Linux/macOS 上单文件获取可用：`curl -L -o ghdl.ps1 https://raw.githubusercontent.com/Saberdhr/gh-mirror-downloader/main/ghdl.ps1`

### 3. 下载第一个文件

```powershell
pwsh -File .\ghdl.ps1 "https://github.com/BurntSushi/ripgrep/releases/download/14.1.1/ripgrep-14.1.1-x86_64-pc-windows-msvc.zip"
```

预期输出：

```
[ghdl] 源: ripgrep-14.1.1-x86_64-pc-windows-msvc.zip | 大小: 2.0 MB | sha256: 有(ripgrep-14.1.1-x86_64-pc-windows-msvc.zip.sha256)
[ghdl] 测速: direct 334KB/s > gh-proxy.com 315KB/s > cdn.gh-proxy.com 311KB/s > hk.gh-proxy.com 29KB/s
[ghdl] 下载: direct 2.0 MB 用时 3.6s (560 KB/s)
[ghdl] 校验: OK (ripgrep-14.1.1-x86_64-pc-windows-msvc.zip.sha256) d0f53402...
[ghdl] 完成: C:\Users\<用户名>\Downloads\ripgrep-14.1.1-x86_64-pc-windows-msvc.zip
```

文件会出现在系统的“下载”文件夹里（Linux/macOS 为 `~/Downloads`），校验通过才算成功。

## 用法

基本格式：

```powershell
pwsh -File ghdl.ps1 "<下载URL>" [<输出目录>] [参数]
```

- 第 1 个参数是必填的下载 URL（如 `https://github.com/<owner>/<repo>/releases/download/<tag>/<文件名>`）
- 第 2 个参数是输出目录，可省略，默认下载到系统的“下载”文件夹（Windows 上通常是 `C:\Users\<用户名>\Downloads`，Linux/macOS 为 `~/Downloads`）；目录不存在会自动创建
- 文件名自动从 URL 最后一段解析，无需手动指定

### 输出怎么看

| 行 | 含义 |
|---|---|
| `源: ...` | 文件名、大小、是否拿到官方 SHA256（括号里是来源：`api` / 校验文件名 / 参数） |
| `测速: a > b > c` 或 `排名(缓存 N 分钟前)` | 本次通道测速排名；带“缓存”表示用了 30 分钟内的旧排名（`-CacheMinutes` 可调） |
| `阶段 2 复测未取到结果，沿用粗测排名` | 前 2 名复测两次都失败（网络波动），改用阶段 1 的粗测排名 |
| `换线: ... 失败 (...)` | 某条通道中途失败/掉速（如 `低于 100KB/s 持续 10s`），已自动换下一条并续传 |
| `下载: <通道> ...` | 最终用哪条通道下完、耗时和平均速度 |
| `校验: OK (...)` | SHA256 与官方值一致（已校验完成，无需再核对）；`无官方校验值` 则只记录实际值 |
| `完成: <路径>` | 最终文件路径 |

### 常见场景

| 场景 | 命令 |
|---|---|
| 下载到指定目录（不传则默认下到系统“下载”文件夹） | `pwsh -File ghdl.ps1 "<URL>" D:\downloads` |
| 已存在且校验通过时直接跳过（默认行为）；想强制重下 | `pwsh -File ghdl.ps1 "<URL>" -Force` |
| 不用迅雷（或非 Windows / 没装迅雷） | `pwsh -File ghdl.ps1 "<URL>" -NoXunlei` |
| 强制走迅雷（比如想验证迅雷分支） | `pwsh -File ghdl.ps1 "<URL>" -ForceXunlei` |
| 迅雷落盘目录不是默认位置（`D:\迅雷下载` 不存在时用 `~/Downloads`） | `pwsh -File ghdl.ps1 "<URL>" -XunleiDir "E:\迅雷下载"` |
| 手动指定 SHA256 校验值 | `pwsh -File ghdl.ps1 "<URL>" -Sha256 <64位hex>` |
| 要求必须有官方 SHA256，否则拒绝下载 | `pwsh -File ghdl.ps1 "<URL>" -RequireSha256` |
| 怀疑缓存排名过时，强制重新测速 | `pwsh -File ghdl.ps1 "<URL>" -NoCache` |
| 调整排名缓存有效期（默认 30 分钟；0 = 不缓存） | `pwsh -File ghdl.ps1 "<URL>" -CacheMinutes 10` |
| 在脚本/自动化里调用，要机器可读输出 | `pwsh -File ghdl.ps1 "<URL>" -AsJson`，按退出码判断成败 |
| 觉得 100KB/s 可用门槛不合适 | 加 `-MinSpeedKB 50`（调低）或 `-MinSpeedKB 200`（调高） |

### 给 AI / 自动化调用

本脚本面向命令行调用设计，AI agent 直接执行即可：

```powershell
pwsh -NoProfile -File ghdl.ps1 "<URL>" [<输出目录>] -AsJson
```

- `-AsJson` 时 stdout 只有一段 JSON：成功为 `{ok:true, file, mirror, bytes, seconds, speedKb, sha256, verified, via}`，失败为 `{ok:false, error}`，日志不输出，便于解析
- 用退出码判断成败：`0` 成功，`1` 失败；失败原因在 `-AsJson` 的 `error` 字段里（非 `-AsJson` 模式看最后一行 `失败: ...`）或 `.bad` 文件
- 建议加 `-NoProfile` 减少启动开销；测速为两阶段（并发粗测最多 3 秒 + 前 2 名顺序复测最多 2 秒/个），之后 30 分钟内走缓存
- 需要鉴权或提高 GitHub API 限额时，设置环境变量 `GH_TOKEN`；未设置时脚本会自动尝试本机 `gh auth token`
- 对安全要求高时可加 `-RequireSha256`：拿不到官方校验值直接中止，不做“只记录实际哈希”的降级
- 非 Windows 平台自动禁用迅雷分支；Windows 未安装迅雷时也会自动禁用

### 退出码

- `0`：下载成功且校验通过（或文件已存在且校验通过）
- `1`：失败（无可用通道、迅雷失败、校验不匹配等）

### 常见问题

- **提示 `pwsh` 不是命令**：没装 PowerShell 7，执行 `winget install Microsoft.PowerShell`，或用 `pwsh --version` 确认版本 ≥ 7。
- **脚本被安全策略拦截**：`pwsh -ExecutionPolicy Bypass -File .\ghdl.ps1 "<URL>"`
- **校验失败，文件被改名 `.bad`**：镜像返回了错误页或内容不符，换个时间重试，或加 `-NoCache` 重新测速；确认无误后可手动核对 `-Sha256`。
- **下载速度慢但没换线**：确认没有用 `-MinSpeedKB` 调低门槛；动态阈值 = max(MinSpeedKB, 该通道实测速度 × 25%)，最高 1MB/s；也可以直接加 `-NoCache` 重新测速。
- **迅雷分支超时/失败**：确认迅雷已安装并能启动；或加 `-NoXunlei` 只用镜像下载。
- **GitHub API 限流（匿名 60 次/小时）**：脚本会自动退回“只记录实际 SHA256”模式，不影响下载；设置 `GH_TOKEN` 环境变量可提高限额。
- **Linux/macOS**：`curl` 与 `pwsh` 需自行安装；脚本会自动禁用迅雷分支，curl 的空设备参数 `NUL` 会自动换成 `/dev/null`。

### 参数

| 参数 | 说明 |
|---|---|
| `-Url`（位置 0，必填） | 要下载的 URL |
| `-OutDir`（位置 1） | 输出目录，默认系统“下载”文件夹（如 `C:\Users\<用户名>\Downloads` / `~/Downloads`） |
| `-Sha256 <hex>` | 手动指定校验值（覆盖自动获取的值） |
| `-RequireSha256` | 拿不到官方 SHA256 时直接中止，不降级为“只记录实际哈希” |
| `-NoXunlei` | 禁用迅雷兜底 |
| `-ForceXunlei` | 强制走迅雷（跳过镜像） |
| `-NoCache` | 忽略排名缓存，强制重新测速 |
| `-CacheMinutes <n>` | 排名缓存有效期（分钟），默认 30；0 = 不缓存 |
| `-Force` | 即使目标文件已存在且校验通过也重新下载 |
| `-AsJson` | 输出 JSON 摘要而不是日志行 |
| `-ProbeSeconds <n>` | 阶段 1 并发测速超时秒数，默认 4（实际取 min(值, 3)；阶段 2 复测最多 2 秒） |
| `-MinSpeedKB <n>` | 判定通道可用 / 动态限速的最低速度（KB/s），默认 100 |
| `-XunleiTimeoutSec <n>` | 迅雷等待超时秒数，默认 1800 |
| `-XunleiDir <path>` | 迅雷落盘目录；默认自动（有 `D:\迅雷下载` 用它，否则 `~/Downloads`） |

## 候选池

镜像规则为 `前缀 + 原URL`。候选池写在脚本顶部的 `$MirrorPool` 里，**不分先后、不删条目**，每次测速决定顺序。新增镜像直接往数组里加一条即可。只有 `github.com` 链接会走镜像；其他 URL 只用直连，不会把地址发给第三方代理。

```powershell
$MirrorPool = @(
    '',                               # 直连
    'https://cdn.gh-proxy.com/',
    'https://gh-proxy.org/',
    # ...
)
```

## 工作流程

1. 解析文件名；对 GitHub release URL 调用 API 取文件大小和官方 SHA256（`-RequireSha256` 且取不到则中止）
2. 若目标文件已存在且大小/校验通过，直接结束（`-Force` 会删掉旧文件重新下载）
3. 读取 30 分钟内的测速排名缓存；没有则两阶段测速（并发粗测 256KB + 前 2 名顺序复测 256KB）并写入缓存
4. 按排名依次尝试下载，低于动态阈值自动换线并续传；全部失败则重新测速或转迅雷；仍失败则放宽限速重试
5. 对结果做 SHA256 校验

## 说明

- 迅雷分支依赖 Windows COM 组件 `ThunderAgent.Agent64` 和本机迅雷安装；非 Windows 或未安装迅雷时会自动禁用，也可以显式加 `-NoXunlei`。
- 无官方校验值可获取时，脚本会记录实际 SHA256 并在输出中注明。
- 脚本要求 PowerShell 7+，使用 `curl`（Windows 为 `curl.exe`，Linux/macOS 为 `curl`）。

## 免责声明 / Disclaimer

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

本脚本仅用于下载公开可访问的资源，不包含、不托管任何第三方内容，也不保证任何镜像站点的可用性、速度或安全性。镜像站点均为第三方服务，使用前请自行评估风险；因使用本脚本或第三方镜像造成的任何直接或间接损失，作者不承担责任。请遵守当地法律法规及 GitHub 的服务条款，仅下载你有权下载的内容。本项目与 GitHub, Inc. 及任何镜像提供方无关联。

This script is provided for downloading publicly accessible resources only. It does not host or distribute any third-party content, and makes no guarantee regarding the availability, speed, or safety of any mirror site. Mirror sites are third-party services; use them at your own risk. The authors are not liable for any direct or indirect damages arising from the use of this script or third-party mirrors. You are responsible for complying with applicable laws and GitHub's Terms of Service, and for downloading only content you are authorized to download. This project is not affiliated with GitHub, Inc. or any mirror provider.
