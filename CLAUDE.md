# Midhop

命令、包名和路径用小写 `midhop`，给人看的地方写 Midhop。仓库文件夹仍叫 `shunt`。

开源（GPL-3.0）跨平台 HTTP/HTTPS 抓包调试与接口重放工具，替代 Reqable / Charles / Proxyman。**通用工具，不是 AI 专用工具。**

- 需求与架构：`docs/architecture.md`（决策以它为准，改决策先改它）
- 当前阶段：Sprint 0 的 A 组，进度与验收命令在 `docs/sprint0.md`

## 命令

```bash
go -C engine test ./...
go -C engine test -race ./internal/...
MIDHOP_BIG=1 go -C engine test -run LargeDownload -v ./internal/engine   # 2 GB
go -C engine vet ./...
GOOS=windows GOARCH=amd64 go -C engine vet ./...
GOOS=darwin GOARCH=arm64 go -C engine vet ./...
go -C engine build -o ../bin/midhop ./cmd/midhop

flutter analyze
flutter test            # 联调测试需要先构建 bin/midhop，否则跳过
flutter build macos --debug
open build/macos/Build/Products/Debug/Midhop.app
FLUTTER_XCODE_ARCHS=arm64 flutter build macos --release   # 不指定单一架构会失败
```

提交前：gofmt 干净，三个平台 vet 通过，测试带 `-race` 通过，`dart format` 与 `flutter analyze` 干净。

## 结构

| 路径 | 职责 |
|---|---|
| `engine/cmd/midhop` | CLI：run / serve / guardian / ls / show / ca / status / recover / login / version |
| `engine/internal/engine` | 代理核：CONNECT、HTTP/1.1（h1.go）、HTTP/2（h2.go）、WebSocket 分帧、内容改写与断点（revise.go）、防环（loop.go） |
| `engine/internal/dial` | 唯一的对外出口：直连、HTTP / SOCKS5 上游 |
| `engine/internal/capture` | 有界队列、分段 blob、索引、查询与正文查找（query.go、search.go）、标记、会话的保留与清除 |
| `engine/internal/content` | 解压 Body，只用于查看和查找 |
| `engine/internal/ca` | 根证书与叶子证书，Windows 用 DPAPI 保护私钥 |
| `engine/internal/sysproxy` | 系统代理接管、日志、回滚；各平台 backend |
| `engine/internal/runenv` | `midhop run` 的环境变量与证书合并 |
| `engine/internal/rules` | 改包规则：Map Local、Map Remote、拦截、限速、禁用缓存、Header Rewrite、内容改写、脚本、断点 |
| `engine/internal/script` | 用 goja 运行用户的 JavaScript，限制时间、内存和并发 |
| `engine/internal/update` | 向 GitHub 查询有没有新版本，只提示，不下载 |
| `engine/internal/proc` | 按连接端口反查来源程序，不用 cgo |
| `engine/internal/control` | 给 UI 的本地接口（Unix socket 上的 HTTP），见架构 §3.9 |
| `lib/engine` | UI 侧：接口客户端、拉起引擎、会话状态、格式化 |
| `lib/ui` | 界面：顶栏、图标栏、来源、列表、详情、配色 |
| `.github/workflows` | `check.yml` 检查，`release.yml` 从标签构建并生成来源证明，`pages.yml` 发布官网 |
| `site` | 官网，纯静态，推送到 main 后由 `pages.yml` 发布到 GitHub Pages。英、简、繁三页结构相同，改一页就同时改另外两页；不引用第三方资源，只向 GitHub 查询 star 数 |
| `lib/l10n` | 三语文案（ARB），`app_localizations*.dart` 由工具生成，不提交 |

仓库根目录是 UI 层（Flutter Desktop 工程），通过本地 IPC 连接引擎。Go 代码只放在 `engine/`，以上命令都在根目录运行。UI 依次从 `MIDHOP_ENGINE`、应用包的 `Resources/`、上级目录的 `bin/` 查找引擎；设 `MIDHOP_HOME` 可用独立数据目录试运行。

## 不可违反

1. **抓包不拖慢流量。** 转发路径不得等待磁盘；队列满就丢抓包内容并标记。
2. **不留脏代理。** 改系统代理前先把日志落盘；只回滚仍是我们设的值；原值指向已失效的本地端口时关闭代理。
3. **所有出站连接走 `dial.Dialer`。** 不用 `http.ProxyFromEnvironment`，不直接 `net.Dial` 目标。
4. **直连用系统 DNS。** 禁止 `netgo`、`PreferGo`、自带 DNS；不特判 `198.18.0.0/15`。有上游时域名原样交出。
5. **不手写协议。** HTTP/1.1 边界交给 `net/http`，只窥视 Header 原始字节；HTTP/2 不碰帧流控和 HPACK。
6. **大响应不整体进内存。**
7. 默认只监听回环地址；不在日志里打印 Authorization、Cookie 或请求体。
8. $0 分发：不依赖 Apple 开发者签名、公证、特权 Helper 或钥匙串。
9. 不引入 Electron / Tauri / WebView。

## 约定

- 引擎只有三个直接的第三方依赖。`andybalholm/brotli`（MIT）和 `klauspost/compress` 的 zstd（BSD / MIT / Apache-2.0）只用于查看内容，不在转发路径上：浏览器流量大多用这两种压缩，标准库都不支持。`dop251/goja`（MIT，间接带入 regexp2、sourcemap、pprof、x/text，均为 MIT / BSD / Apache-2.0）只在命中脚本规则的请求上运行。UI 只用 Flutter SDK 自带的 `flutter_localizations` 和 `intl`，图标字体 `cupertino_icons`（MIT），以及只用来读 OpenAPI 文档的 `yaml`（MIT，Dart 团队维护）：这类文档多数是 YAML，自己写解析器容易出错。新增依赖前说明理由，并确认与 GPL-3.0 兼容。不参考或复制 AGPL 项目（如 Rockxy）的代码。
- 代码注释、日志、CLI 文案用英文；UI 三语 en / zh-Hans / zh-Hant，以 en 为基准。
- 一次性操作给逐条命令，不写脚本。
- `README.md`（英文）和 `README.zh-CN.md` 内容一致，改一份就同时改另一份；截图在 `docs/images/`，只用虚构的数据。
- 修 bug 先写能复现的测试。`engine/internal/engine/engine_test.go` 里的 `clash` 是上游替身，会先应答 CONNECT 再连接，与 mihomo 一致。
- 不要自行运行 `serve --system-proxy`、`ca install`、`login install`：它们会改动用户的系统设置，交给用户执行。也不要在真实系统上点 UI 的“抓取所有应用”。Linux 上可用 `MIDHOP_FAKE_SYSPROXY=<json 文件>` 测试接管与回滚。

## 不做

账号、云同步、团队协作、压测编排、独立手机 App。MCP 与大模型专用视图暂不做。

## 下一步

v0.1 的功能已写完，v0.2 的规则、断点、条件过滤、对比也已完成，但都建立在 A 组能通过的前提上。

1. 用户在 macOS 上完成 `docs/sprint0.md` 的 A1–A5，修复暴露的问题
2. Windows 上重复 A2–A4
3. A 组全过后进入 B 组（未签名分发），再到 C 组（Flutter）。界面首版已提前搭好，不代表 C 组通过

A2、A3、A5 有一项做不稳，就停止项目。
