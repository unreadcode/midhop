<div align="center">

<img src="docs/icon.svg" width="112" alt="">

# Midhop

开源的 HTTP/HTTPS 抓包调试与接口请求工具。<br>
不用登录，不收集数据，不用 Electron。

[![check](https://github.com/unreadcode/midhop/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/unreadcode/midhop/actions/workflows/check.yml)
[![许可证：GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-48a276)](LICENSE)
![不收集数据](https://img.shields.io/badge/telemetry-none-48a276)
<br>
[![Star 数](https://img.shields.io/github/stars/unreadcode/midhop?style=flat&color=39413d&logo=github)](https://github.com/unreadcode/midhop/stargazers)
[![下载量](https://img.shields.io/github/downloads/unreadcode/midhop/total?color=39413d)](https://github.com/unreadcode/midhop/releases)
[![未关闭的 issue](https://img.shields.io/github/issues/unreadcode/midhop?color=39413d)](https://github.com/unreadcode/midhop/issues)
<br>
![macOS 13 或更高版本](https://img.shields.io/badge/macOS-13%2B-39413d?logo=apple&logoColor=white)
![Windows 只有命令行](https://img.shields.io/badge/Windows-CLI-39413d)
[![Go 1.27](https://img.shields.io/badge/Go-1.27-00add8?logo=go&logoColor=white)](engine/go.mod)
[![Flutter 3.44](https://img.shields.io/badge/Flutter-3.44-02569b?logo=flutter&logoColor=white)](pubspec.yaml)

[English](README.md) · **简体中文**

</div>

<p>
<img src="docs/images/capture-zh-dark.png" alt="抓到的请求列表，旁边是其中一条的详情">
</p>

> [!NOTE]
> Midhop 还在早期阶段，没有发布安装包，需要自己从源码构建。应用目前在 macOS 上运行；Windows 只有命令行，且还没在真实系统上试过。在 macOS 上，崩溃后还原系统代理已经测过，重启电脑和 Clash 的 fake-ip 模式还没有测。

## 功能

**抓包**

- 支持 HTTP/1.1、HTTP/2、SSE、WebSocket 和 gRPC，并显示每条请求来自哪个程序
- 能与 Clash 等代理同时使用，崩溃后也会还原系统代理
- 手机扫二维码，按步骤设置代理和证书
- 不能设置代理的程序可以用反向代理；支持客户端证书（mTLS）

**查看**

- JSON 可折叠，也可显示为表格；Protobuf 和 gRPC 可用你的 `.proto` 文件显示字段名；也支持 GraphQL、JSON-RPC、表单、图片、HTML、CSS 和 JavaScript
- 按字段过滤，包括头信息和正文；请求可以标记、排序和对比
- 连接耗时、时间瀑布图和统计
- 打开和导出 HAR 文件

**改包**

- 用本地文件应答、转到别的地址、拦截、限速、禁用缓存
- 修改头信息和内容，运行自己的 JavaScript，或在断点处停下

**发请求**

- 支持 HTTP、GraphQL 和 WebSocket，分组保存为普通的 `.http` 文件
- 环境变量、Cookie、响应检查，以及从响应里取值给后面的请求用
- 按顺序运行整个分组
- 导入 Postman 集合、OpenAPI 文档和 curl 命令，导出 Postman 集合
- 把请求复制为 curl、JavaScript、Python、Go、PHP 或 Swift

<p>
<img src="docs/images/api-zh-dark.png" alt="一条 GraphQL 请求，包括变量和响应">
</p>

## 开始使用

应用和命令行都需要 [Go](https://go.dev/dl/)。先构建引擎：

```bash
go -C engine build -o ../bin/midhop ./cmd/midhop
```

### 应用

还需要 macOS、[Flutter](https://docs.flutter.dev/get-started/install) 和 Xcode。

```bash
flutter build macos --debug
```

```bash
open build/macos/Build/Products/Debug/Midhop.app
```

> [!IMPORTANT]
> 应用一打开就会抓取所有程序：它会设置系统代理，退出时还原。第一次启动时会请你信任它的证书，否则看不到 HTTPS 的内容。

如果只想先看看，可以让它使用单独的目录。这样在你点“开始抓取”之前，应用不会动系统代理。

```bash
open --env MIDHOP_HOME="$HOME/midhop-trial" build/macos/Build/Products/Debug/Midhop.app
```

### 命令行

`midhop run` 只抓取一个程序，不改系统设置，也不需要信任证书。

```bash
bin/midhop run -- curl https://example.com
```

| 命令 | 作用 |
|---|---|
| `bin/midhop ls` | 列出抓到的请求 |
| `bin/midhop show 1` | 显示其中一条 |
| `bin/midhop ls --failed --since 10m` | 只看最近十分钟内出错的 |
| `bin/midhop export -o run.har --host '*.example.com' --redact` | 导出 HAR 文件，并去掉常见的敏感头信息 |

<details>
<summary>在脚本和 CI 里使用</summary>

<br>

先运行 `midhop run -- npm test`，再运行 `midhop export -o run.har`。`ls` 和 `export` 的过滤条件相同，用 `midhop export -h` 查看。`ls --json` 每行输出一个对象。没有匹配的请求时 `export` 的退出码为 1，过滤条件写错时为 2。`--redact` 只处理常见的头信息，不处理正文和网址。

</details>

<details>
<summary>只用 <code>midhop run</code> 抓不到的程序</summary>

<br>

遇到这种情况，`midhop run` 结束时会提示。macOS 原生应用不读代理变量，只能通过系统代理抓取。用 Go 1.27 之前的版本构建的程序，需要先运行 `bin/midhop ca install`。

</details>

## 你的数据

抓到的请求里有 Cookie 和令牌。它们只留在你的电脑上，只有你能读取。

退出应用时会删除抓到的内容，除非你在设置里选择保留。命令行会保留最近的几次记录，最多 2 GB。

## 更多

- [需求与架构](docs/architecture.md) · [当前进度](docs/sprint0.md)
- 许可证：[GPL-3.0](LICENSE)
