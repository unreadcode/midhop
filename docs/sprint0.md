# Sprint 0 A 组：进度与验收

## 云端已验证（Linux，2026-12-22）

环境里没有真实的 Clash、macOS 或 Windows。上游用一个行为相近的替身（先应答 CONNECT，再连接），系统代理用文件替身。

| 项 | 结果 |
|---|---|
| A1 | curl、Node fetch、Python requests 经上游逐条收到 5 个 SSE 事件；Node 最大延迟 9 ms，Python 2.7 ms |
| A2 | `kill -9` 引擎后 8 ms 恢复（文件替身，不含 `networksetup` 耗时） |
| A3 | 引擎与 guardian 都被杀后，`midhop recover` 恢复成功；未测真实重启 |
| A4 | 上游退出后请求明确返回 502；退出时关闭代理，未恢复失效端口 |
| A5 | 成环能被发现并终止；代理被他人改回时不争抢。**未测真实 TUN / fake-ip** |
| A6 | 2 GB 下载，进程峰值 HTTP/1.1 18 MB、HTTP/2 23 MB，空闲 13 MB，哈希一致 |
| A7 | HTTP/2、gRPC（单次、双向流、错误状态）、WebSocket 全部通过 |

以上是云端当时的情况。macOS 的系统代理代码后来在真机上跑过 A2 和 A4，见下节；Windows 的只通过了编译和静态检查，**从未真正运行过**。

## 本机已验证（macOS arm64，2026-12-22 至 23）

除 A2、A4 外都在独立数据目录里进行，**没有改动真实的系统代理和证书信任**。

| 项 | 结果 |
|---|---|
| A1 | 通过，但没有经过上游代理端口（当时 sing-box 开 TUN、系统代理关闭）。系统 `curl`、Node `fetch`、Python `requests` 均返回 200；SSE 6 秒收到 192 条，最大间隔 0.2 s；新建连接的中位耗时 742 → 748 ms。另试了 git、npm、pip、gh、bun、Node `https` 与 WebSocket，都正常 |
| A2 | 通过（用户执行，2026-12-23）：4 个网络服务，`kill -9` 引擎后 2 秒内全部还原，无残留。当时接管要约 4 秒，随后把写入从 28 次减到 8 次，接管降到 2.3 秒；再改为先还原正在上网的服务后重测：网络 0.9 秒恢复，全部还原 2.9 秒 |
| A4 | 通过（用户执行，2026-12-23），上游用另一个 Midhop 实例代替 Clash：上游被 `kill -9` 后请求返回 502，没有改走直连；退出时识别出原端口已失效并关闭代理，其余 3 个服务还原，之后直连 200。全部还原用时 2.6 秒，随后改为先还原正在上网的服务，见 A2 |
| A5a | 部分通过：TUN 开启、上游为 `direct` 时能抓取、不成环。该 TUN 返回真实地址，**未测 fake-ip** |
| 识别来源程序 | 能认出 curl 等程序，每次约 0.25 ms |
| A6 | 2 GB 下载，堆内存增量 HTTP/1.1 12 MB、HTTP/2 37 MB |
| 崩溃续用 | `kill -9` 引擎后重启，记录仍在；正常退出后会话被删除 |
| 10 万条记录 | 引擎 119 MB，翻页 1–2.5 ms，过滤 8 ms，边抓边过滤 11 ms（均为中位数） |
| 正文查找 | 3 万条约 25 KB 的 gzip JSON 共 0.9 s，重复查找 0.2 ms |
| 发布版应用 + 引擎，每秒 500 条 | 应用 149 MB，采样 3 秒约占 15% 个核 |
| 界面每次更新 | 重建的组件从 2672 个减到 291 个（测试环境，调试模式 8.4 ms → 1.5 ms） |
| 断点与内容改写 | HTTP/1.1、HTTP/2 自动测试通过，界面与真实引擎联调通过 |
| 打包 | DMG 内的应用能启动自带的引擎（本机构建，没有隔离标记） |

帧时间（C2，2026-12-23，发布版，真实窗口）：引擎里已有 10 万条，每秒再新增 500 条，约 1 分钟，单位毫秒。各项的 p95 都低于 16，4K 屏未测。

| 操作 | 构建 p95 / 最大 | 光栅 p95 / 最大 |
|---|---|---|
| 跟随最新 | 4.8 / 10.5 | 1.1 / 2.8 |
| 匀速滚动 | 1.2 / 13.2 | 0.9 / 29.0 |
| 随机跳转 | 8.8 / 23.2 | 0.5 / 3.4 |
| 边输入边过滤 | 1.0 / 35.5 | 1.1 / 4.7 |
| 逐条选中 | 6.4 / 17.5 | 1.3 / 11.2 |
| 按耗时排序 | 2.2 / 54.2 | 1.5 / 5.1 |

期间应用最多占 211 MB，引擎 219 MB，新增的请求没有丢内容。

转发性能（同日，本机 HTTPS，2 KB 响应，直连 → 经引擎）：

| | HTTP/1.1 | HTTP/2 |
|---|---|---|
| 单连接 p50 | 30 → 58 µs | 41 → 91 µs |
| 50 并发，每秒请求数 | 17.6 万 → 6.2 万 | 8.4 万 → 4.1 万 |
| 1 GB 下载 | 3467 → 1818 MB/s | 2650 → 1023 MB/s |

满载压测会超过队列上限，此时按设计丢弃部分抓包内容并标记，流量照常。

加速测试（C4，同日，10 分钟，每秒约 200 条，一半用新连接，另挂 50 条长连接）：

- **引擎通过：** 122430 条全部成功，没有丢内容。内存从 68 MB 到 183 MB，每条的增量前半程约 1.1 KB、后半程约 0.8 KB。TCP 连接一直是 107 个左右，结束后只剩监听端口。
- **界面通过：** 窗口一直可见、列表始终有内容，操作没有报错。每 10 秒强制回收一次，Dart 堆 10 分钟里一直是 21–22 MB；应用的内存占用（footprint）每 2 分钟的均值在 195–202 MB 之间，没有上涨趋势。不强制回收时，驻留内存最高 211 MB。
- **帧时间：** 随机跳转时屏外多建了一倍的行（38 行，屏内 19 行），每行又有十来个语义节点。改为最多 24 行、每行一个节点后，连续跳转的构建 p95 从 14.4 降到 8.1 ms（profile 版）。这项测试每 0.3 秒才跳一次，处理器在间隙里降频，构建 p95 仍有 12–22 ms；处理器不空闲时为 7.4 ms。

## 本机验收：macOS

先记下当前代理设置，万一出错可手动还原：

```bash
scutil --proxy
```

构建（需要 Go 1.27）：

```bash
cd ~/opensource/shunt
go -C engine test ./...
go -C engine build -o ../bin/midhop ./cmd/midhop
```

### A1

Clash 打开系统代理，关闭 TUN。

```bash
bin/midhop run -- curl -sS https://example.com -o /dev/null -w '%{http_code} http/%{http_version}\n'
bin/midhop run -- node -e "fetch('https://example.com').then(r=>console.log(r.status))"
bin/midhop run -- python3 -c "import requests;print(requests.get('https://example.com').status_code)"
bin/midhop run -- curl -N https://stream.wikimedia.org/v2/stream/recentchange
bin/midhop ls
```

第一行日志应显示 `upstream http://127.0.0.1:<Clash 端口>`。第四条应持续滚动，按 Ctrl-C 结束。注意确认系统自带的 `/usr/bin/curl` 也认 `CURL_CA_BUNDLE`。

### A2

终端 1：

```bash
bin/midhop serve --system-proxy
```

终端 2：

```bash
bin/midhop status
pkill -9 -f 'midhop serve'
sleep 2
bin/midhop status
scutil --proxy
```

代理应回到 Clash 的端口。

### A3

```bash
bin/midhop login install
bin/midhop serve --system-proxy
```

另开终端，同时杀掉两个进程，然后重启电脑：

```bash
pkill -9 -f 'midhop (serve|guardian)'
bin/midhop status
sudo reboot
```

`status` 应提示引擎已不在。如果 guardian 抢先完成了回滚，重做一次，或直接长按电源键强制关机。登录后：

```bash
~/opensource/shunt/bin/midhop status
```

应显示 `no takeover pending`。测完可执行 `bin/midhop login uninstall`。

### A4

运行 `bin/midhop serve --system-proxy`，退出 Clash，再按 Ctrl-C。日志应出现 `is no longer running, turned off`，网络直连可用。

### A5a 纯 TUN

Clash 开 TUN（fake-ip），关系统代理。

```bash
dscacheutil -q host -a name example.com
bin/midhop run -- curl -sS https://example.com -o /dev/null -w '%{http_code}\n'
```

第一条应返回 `198.18.x.x`；第二条的日志应显示 `upstream direct`，并返回 200。

### A5b TUN + 系统代理

两者都开，重复上面第二条，日志应显示 Clash 端口。再用 `serve --system-proxy` 正常浏览几分钟，不应出现 `proxy loop`。

### A5c 系统代理守护

在 Clash 客户端打开“系统代理守护”，运行 `bin/midhop serve --system-proxy`。应看到一次 `another program changed the system proxy`，之后不再争抢。

### 出错时手动还原

```bash
bin/midhop recover
networksetup -setwebproxystate Wi-Fi off
networksetup -setsecurewebproxystate Wi-Fi off
```

## 本机验收：Windows

```powershell
go -C engine build -o ..\bin\midhop.exe .\cmd\midhop
bin\midhop.exe status
bin\midhop.exe serve --system-proxy
```

另开窗口：

```powershell
taskkill /F /IM midhop.exe
bin\midhop.exe status
bin\midhop.exe recover
```

上面会同时杀掉引擎和 guardian，用来测 A3。测 A2 时，请在任务管理器“详细信息”里只结束命令行含 `serve` 的那个进程。

## 已知缺口

- 接管期间新增的网络服务（例如插上网线）会自动接管，但只用替身测过，真机上待验证；自带其他代理的新服务不接管。
- Windows 只处理局域网连接设置，不处理拨号 / VPN 连接各自的代理。
- Windows 上界面还连不上引擎（C0 未做），识别来源程序的代码只通过了编译。
- 应用内还没有新版本提示。
- 客户端证书（mTLS）只支持在握手时索要的服务器。握手之后才索要的（如部分 IIS 站点按路径要求证书）不支持，请用 `--passthrough`。
