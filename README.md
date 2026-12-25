<div align="center">

<img src="docs/icon.svg" width="112" alt="">

# Midhop

An open-source HTTP/HTTPS debugging proxy and API client.<br>
No login, no telemetry, no Electron.

[![check](https://github.com/unreadcode/midhop/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/unreadcode/midhop/actions/workflows/check.yml)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-48a276)](LICENSE)
![No telemetry](https://img.shields.io/badge/telemetry-none-48a276)
<br>
[![Stars](https://img.shields.io/github/stars/unreadcode/midhop?style=flat&color=39413d&logo=github)](https://github.com/unreadcode/midhop/stargazers)
[![Downloads](https://img.shields.io/github/downloads/unreadcode/midhop/total?color=39413d)](https://github.com/unreadcode/midhop/releases)
[![Open issues](https://img.shields.io/github/issues/unreadcode/midhop?color=39413d)](https://github.com/unreadcode/midhop/issues)
<br>
![macOS 13 or later](https://img.shields.io/badge/macOS-13%2B-39413d?logo=apple&logoColor=white)
![Windows: command line only](https://img.shields.io/badge/Windows-CLI-39413d)
[![Go 1.27](https://img.shields.io/badge/Go-1.27-00add8?logo=go&logoColor=white)](engine/go.mod)
[![Flutter 3.44](https://img.shields.io/badge/Flutter-3.44-02569b?logo=flutter&logoColor=white)](pubspec.yaml)

[Website](https://unreadcode.github.io/midhop/) · **English** · [简体中文](README.zh-CN.md)

</div>

<p>
<img src="docs/images/capture-en-dark.png" alt="Captured requests, with one of them open beside the list">
</p>

> [!NOTE]
> Midhop is at an early stage. What you can download is a preview. The app runs on macOS; on Windows there is only the command line, which has not been tried on a real system. On macOS, giving the system proxy back after a crash has been tested, a restart of the computer and Clash in fake-ip mode have not.

## Features

**Capture**

- HTTP/1.1, HTTP/2, server-sent events, WebSockets and gRPC, with the program behind each request
- Works next to Clash and other proxies, and gives the system proxy back even after a crash
- Leads a phone through proxy and certificate with a QR code
- A reverse proxy for programs that cannot be given a proxy, and client certificates (mTLS)

**Read**

- JSON that folds or shows as a table, Protobuf and gRPC with the names from your `.proto` files, GraphQL, JSON-RPC, forms, images, HTML, CSS and JavaScript
- Filters by field, also in headers and content; marks, sorts and compares requests
- Connection times, a waterfall and statistics
- Opens and exports HAR files

**Change**

- Answer from a local file, send elsewhere, block, slow down, turn off caching
- Edit headers and content, run your own JavaScript, or stop at a breakpoint

**Send**

- HTTP, GraphQL and WebSocket requests, kept in groups as plain `.http` files
- Environments, cookies, checks, and values taken from one response for the next request
- Runs a whole group in order
- Imports Postman collections, OpenAPI documents and curl commands; exports Postman collections
- Writes requests as curl, JavaScript, Python, Go, PHP and Swift

<p>
<img src="docs/images/api-en-dark.png" alt="A GraphQL request with its variables and the answer">
</p>

## Get started

Download from the [releases](https://github.com/unreadcode/midhop/releases):

| System | App | Command line |
|---|---|---|
| macOS 13+, Apple chip | `…-macos-arm64.dmg` | `…-macos-arm64-cli.tar.gz` |
| macOS 13+, Intel | `…-macos-x86_64.dmg` | `…-macos-x86_64-cli.tar.gz` |
| Windows, x64 | | `…-windows-x64-cli.zip` |

### The app

Open the DMG and drag Midhop to Applications. macOS blocks the first start, because the app is not signed with a paid Apple certificate. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

> [!IMPORTANT]
> The app captures all programs as soon as it is open: it sets the system proxy, and gives it back when you quit. On the first start it asks to trust its certificate, without which HTTPS cannot be read.

To look around without that, start it with a directory of its own. The app then leaves the system proxy alone until you click “Start capturing”.

```bash
open --env MIDHOP_HOME="$HOME/midhop-trial" -a Midhop
```

### The command line

Unpack the download and put `midhop` on your `PATH`. macOS blocks this one the first time as well.

`midhop run` captures a single program. It does not change system settings and does not need its certificate in your trust store.

```bash
midhop run -- curl https://example.com
```

| Command | What it does |
|---|---|
| `midhop ls` | List what was captured |
| `midhop show 1` | Print one request |
| `midhop ls --failed --since 10m` | Only what failed in the last ten minutes |
| `midhop export -o run.har --host '*.example.com' --redact` | Write a HAR file without the usual secrets |

<details>
<summary>In scripts and CI</summary>

<br>

Follow `midhop run -- npm test` with `midhop export -o run.har`. `ls` and `export` take the same filters; `midhop export -h` lists them. `ls --json` prints one object per line. `export` exits with 1 if nothing matches, and with 2 for a mistake in a filter. `--redact` covers the usual headers, not bodies and addresses.

</details>

<details>
<summary>Programs that need more than <code>midhop run</code></summary>

<br>

`midhop run` says so when it ends. Native Mac apps ignore proxy variables and are captured only through the system proxy. Programs built with Go before 1.27 need `midhop ca install` first.

</details>

<details>
<summary>Check where a download comes from</summary>

<br>

Every file is built by [GitHub Actions](.github/workflows/release.yml) from this repository, never on a personal computer. [GitHub CLI](https://cli.github.com) can prove it:

```bash
gh attestation verify <file> -R unreadcode/midhop
```

This does not make the warning of macOS or Windows go away.

</details>

<details>
<summary>Build from source</summary>

<br>

The engine and the command line need [Go](https://go.dev/dl/):

```bash
go -C engine build -o ../bin/midhop ./cmd/midhop
```

The app also needs macOS, [Flutter](https://docs.flutter.dev/get-started/install) and Xcode:

```bash
flutter build macos --debug
```

```bash
open build/macos/Build/Products/Debug/Midhop.app
```

</details>

## Your data

Captured requests contain cookies and tokens. They stay on your machine, readable only by you.

The app deletes what it captured when you quit, unless you choose in the settings to keep it. The last sessions of the command line are kept, up to 2 GB.

When it starts and once a day, the app asks GitHub whether there is a newer version. It sends nothing about you, not even which version you have, and you can turn it off in the settings. The command line never asks.

## More

- [Design](docs/architecture.md) and [progress](docs/sprint0.md), both in Chinese
- License: [GPL-3.0](LICENSE)
