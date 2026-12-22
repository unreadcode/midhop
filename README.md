# shunt

An open-source HTTP/HTTPS debugging proxy for macOS and Windows. No login, no telemetry, no Electron.

**Status: Sprint 0.** The engine and a first version of the macOS app exist. Neither is ready for daily use.

```bash
go -C engine build -o ../bin/shunt ./cmd/shunt
bin/shunt run -- curl https://example.com
bin/shunt ls
bin/shunt show 1
```

`shunt run` captures a single program. It does not change system settings and does not need its certificate in your trust store.

To run the app on macOS (needs Flutter and Xcode), build the engine as above, then:

```bash
flutter build macos --debug
open build/macos/Build/Products/Debug/shunt.app
```

Native Go and Swift programs on macOS ignore `SSL_CERT_FILE`, so they need `bin/shunt ca install` first.

Captured sessions contain cookies and tokens. They stay on your machine, readable only by you.

Design: [docs/architecture.md](docs/architecture.md) · Progress: [docs/sprint0.md](docs/sprint0.md)

License: GPL-3.0
