# Midhop

An open-source HTTP/HTTPS debugging proxy for macOS and Windows. No login, no telemetry, no Electron.

**Status: Sprint 0.** The engine and the macOS app cover what is planned for v0.1 and part of v0.2, but taking over the system proxy has not been tested on real systems yet. On Windows only the command line works. There is no release so far.

What it does:

- Captures HTTP/1.1, HTTP/2, server-sent events and WebSockets, and names the program behind each request
- Works next to Clash and other proxies, and gives the system proxy back even after a crash
- Keeps requests in `.http` files, as VS Code and JetBrains editors do
- Leads a phone through proxy and certificate, with a QR code
- Shows JSON (fold and search), Protobuf and gRPC (field names from your `.proto` files), forms, images, events and messages; opens and exports HAR files
- Edits and sends requests again; reads and writes curl commands; writes JavaScript, Python, Go, PHP and Swift
- Filters with a form: pick a field, a comparison (contains, equals, wildcard, regular expression…) and a value, also for headers and content
- Marks, sorts and compares requests
- Shows a client certificate to servers that ask for one (mTLS)
- Changes traffic by rule: answers from a local file, sends elsewhere, blocks, slows down, edits headers and content, runs your JavaScript on it, or stops at a breakpoint

```bash
go -C engine build -o ../bin/midhop ./cmd/midhop
bin/midhop run -- curl https://example.com
bin/midhop ls
bin/midhop show 1
bin/midhop ls --failed --since 10m
bin/midhop export -o run.har --host '*.example.com' --redact
```

`midhop run` captures a single program. It does not change system settings and does not need its certificate in your trust store.

In scripts and CI, follow `midhop run -- npm test` with `midhop export -o run.har`. `ls` and `export` take the same filters; `midhop export -h` lists them. `ls --json` prints one object per line. `export` exits with 1 if nothing matches, and with 2 for a mistake in a filter. `--redact` covers the usual headers, not bodies and addresses.

To run the app on macOS (needs Flutter and Xcode), build the engine as above, then:

```bash
flutter build macos --debug
open build/macos/Build/Products/Debug/Midhop.app
```

The app captures all apps as soon as it is open: it sets the system proxy, and gives it back when you quit. There is no switch for it: pause recording, or quit. On the first start it asks to trust its certificate, without which HTTPS cannot be read. With `MIDHOP_HOME` set to another directory, the app leaves the system proxy alone until you click “Start capturing”.

Some programs need more than `midhop run`, which says so when it ends: native Mac apps ignore proxy variables and are captured only through the system proxy, and programs built with Go before 1.27 need `bin/midhop ca install` first.

Captured sessions contain cookies and tokens. They stay on your machine, readable only by you. The app deletes its session when you quit, unless you choose in the settings to keep it; export a HAR file to keep it, which the app can open again. The last sessions of the command line are kept, up to 2 GB.

Design: [docs/architecture.md](docs/architecture.md) · Progress: [docs/sprint0.md](docs/sprint0.md)

License: GPL-3.0
