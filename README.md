# ghdl.ps1

GitHub release 下载器（PowerShell 7+）。不维护静态镜像名单，每次使用时现场并发测速，选最快的通道下载，并自动做 SHA256 校验。

## 特性

- **候选池现场测速**：直连 + 一批 GitHub 代理，每次并发探测（6 秒 range 请求），按实测速度排序
- **排名缓存**：测速结果缓存 24 小时（脚本所在目录下的 `.cache/ghdl-rank.json`），过期自动重测；缓存里的通道全部失败时也会重测
- **断点续传 + 自动换线**：`curl -C -` 续传；20 秒低于 50KB/s 或返回异常时自动换下一条通道，代理返回的错误页会回滚文件长度
- **SHA256 校验**：自动从 GitHub API 的 `assets[].digest` 或 release 里的 `sha256sums.txt` / `*.sha256` 取官方校验值；不匹配时把文件改名为 `.bad` 并报错退出
- **迅雷兜底（可选，仅 Windows）**：目标 ≥500MB 或没有任何通道达到 100KB/s 时，自动通过迅雷 COM 接口投递任务
- **简洁输出**：只打印几行 `[ghdl]` 摘要，支持 `-AsJson`

## 环境要求

- PowerShell 7+（`pwsh`）
- `curl.exe`（Windows 10/11 自带）
- 迅雷（可选；不需要时加 `-NoXunlei`，或把 `-XunleiDir` 指向迅雷下载目录）

## 用法

```powershell
pwsh -File ghdl.ps1 "<release下载URL>" <输出目录>
```

示例：

```powershell
pwsh -File ghdl.ps1 "https://github.com/BurntSushi/ripgrep/releases/download/14.1.1/ripgrep-14.1.1-x86_64-pc-windows-msvc.zip" ./downloads
```

输出示例：

```
[ghdl] 源: ripgrep-14.1.1-x86_64-pc-windows-msvc.zip | 大小: 2.0 MB | sha256: 有(ripgrep-14.1.1-x86_64-pc-windows-msvc.zip.sha256)
[ghdl] 测速: direct 334KB/s > gh-proxy.com 315KB/s > cdn.gh-proxy.com 311KB/s > hk.gh-proxy.com 29KB/s
[ghdl] 下载: direct 2.0 MB 用时 3.6s (560 KB/s)
[ghdl] 校验: OK (ripgrep-14.1.1-x86_64-pc-windows-msvc.zip.sha256) d0f53402...
[ghdl] 完成: ./downloads/ripgrep-14.1.1-x86_64-pc-windows-msvc.zip
```

### 参数

| 参数 | 说明 |
|---|---|
| `-Url`（位置 0，必填） | 要下载的 URL |
| `-OutDir`（位置 1） | 输出目录，默认 `.` |
| `-Sha256 <hex>` | 手动指定校验值（覆盖自动获取的值） |
| `-NoXunlei` | 禁用迅雷兜底 |
| `-NoCache` | 忽略排名缓存，强制重新测速 |
| `-Force` | 即使目标文件已存在且校验通过也重新下载 |
| `-AsJson` | 输出 JSON 摘要而不是日志行 |
| `-ProbeSeconds <n>` | 测速探测超时秒数，默认 6 |
| `-MinSpeedKB <n>` | 判定通道可用的最低速度（KB/s），默认 100 |
| `-XunleiTimeoutSec <n>` | 迅雷等待超时秒数，默认 1800 |
| `-XunleiDir <path>` | 迅雷落盘目录，默认 `D:\迅雷下载` |

### 退出码

- `0`：下载成功且校验通过（或文件已存在且校验通过）
- `1`：失败（无可用通道、迅雷失败、校验不匹配等）

## 候选池

镜像规则为 `前缀 + 原URL`。候选池写在脚本顶部的 `$MirrorPool` 里，**不分先后、不删条目**，每次测速决定顺序。新增镜像直接往数组里加一条即可：

```powershell
$MirrorPool = @(
    '',                               # 直连
    'https://cdn.gh-proxy.com/',
    'https://gh-proxy.org/',
    # ...
)
```

## 工作流程

1. 解析文件名；对 GitHub release URL 调用 API 取文件大小和官方 SHA256
2. 若目标文件已存在且大小/校验通过，直接结束
3. 读取 24 小时内的测速排名缓存；没有则并发测速并写入缓存
4. 按排名依次尝试下载，失败自动换线并续传；全部失败则重新测速或转迅雷
5. 对结果做 SHA256 校验

## 说明

- 迅雷分支依赖 Windows COM 组件 `ThunderAgent.Agent64` 和本机迅雷安装，非 Windows 或未安装迅雷时请加 `-NoXunlei`。
- 无官方校验值可获取时，脚本会记录实际 SHA256 并在输出中注明。
- 本脚本为 Windows PowerShell 7 环境编写，依赖 `curl.exe`。

## 免责声明 / Disclaimer

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

本脚本仅用于下载公开可访问的资源，不包含、不托管任何第三方内容，也不保证任何镜像站点的可用性、速度或安全性。镜像站点均为第三方服务，使用前请自行评估风险；因使用本脚本或第三方镜像造成的任何直接或间接损失，作者不承担责任。请遵守当地法律法规及 GitHub 的服务条款，仅下载你有权下载的内容。本项目与 GitHub, Inc. 及任何镜像提供方无关联。

This script is provided for downloading publicly accessible resources only. It does not host or distribute any third-party content, and makes no guarantee regarding the availability, speed, or safety of any mirror site. Mirror sites are third-party services; use them at your own risk. The authors are not liable for any direct or indirect damages arising from the use of this script or third-party mirrors. You are responsible for complying with applicable laws and GitHub's Terms of Service, and for downloading only content you are authorized to download. This project is not affiliated with GitHub, Inc. or any mirror provider.
