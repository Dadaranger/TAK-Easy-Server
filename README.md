# TAK Easy Server

A Windows app that installs and runs a TAK server for a small response team, with no Linux and no command line.

Run one installer, click through a setup wizard, and connect the team's phones by scanning a QR code.

![Control panel](docs/images/panel-overview.png)

> **Status: early release, not yet tested on real Windows PCs.** All four phases are built. Automated tests pass on Windows and on the same Ubuntu version the app runs inside WSL. The Windows-only steps (WSL, firewall, network path) and real phones still need hands-on testing. See [the plan](docs/development-plan.md).

## What it does

- **Setup wizard:** checks the PC, installs everything, sets the administrator password, and connects the first device. If Windows needs a restart for WSL, setup continues by itself afterwards.
- **Connect devices:** ATAK by scanning a QR code, iTAK by scanning a QR code, WinTAK by a connection file. Each person gets their own username.
- **Control panel:** start and stop, see who has connected, manage people, open the web map.
- **Looks after itself:** warns when the PC's address changes and repairs it, backs up and restores, saves a diagnostic report, checks for updates, starts with Windows.
- **Removes cleanly:** everything lives in one place and comes out with one button.

## Who it is for

Small response teams that want their own TAK server for ATAK, iTAK and WinTAK, and do not have someone who can set up a Linux server.

## Get it

Download the setup file from [Releases](https://github.com/Dadaranger/TAK-Easy-Server/releases) and follow the [user guide](docs/user-guide.md).

Until the first release is published, the latest installer is attached to each successful run of the **CI** workflow on the [Actions page](https://github.com/Dadaranger/TAK-Easy-Server/actions) (artifact **TAK-Easy-Server-installer**).

## How it works

TAK Easy Server does not reimplement a TAK server. It bundles [OpenTAKServer](https://github.com/brian7704/OpenTAKServer), runs it in a private WSL environment on the same PC, and hides the database, certificate, firewall and service steps behind the app.

```
Windows PC
├── TAK Easy Server app        setup wizard and control panel (Tauri)
├── Engine                     PowerShell: install, start, users, backups
├── Windows network path       firewall rules, path into WSL
└── Private WSL environment    Ubuntu 24.04 with OpenTAKServer, PostgreSQL,
                               RabbitMQ, nginx and MediaMTX

Team devices (ATAK, iTAK, WinTAK) connect over the local network.
```

Developers: see [building and developing](docs/building.md).

Every change is tested automatically: a full server install, two simulated ATAK devices, refused access for wrong or removed users, a port scan, TLS checks and an OWASP ZAP web scan. See the [test report](docs/test-report.md) and [security review](docs/security-review.md).

## Roadmap

| Phase | What it covers | State |
| --- | --- | --- |
| 0. Feasibility test | Run OpenTAKServer in WSL and reach it from a phone | Script written; needs a real PC and phone |
| 1. Install engine | Checks, WSL, install, start, stop, logs, uninstall | Built; server install tested in CI on Ubuntu 24.04 |
| 2. Desktop app | Setup wizard and control panel | Built; installer built in CI |
| 3. Device onboarding | People, QR codes, connection files, address changes | Built; enrollment and device-to-device traffic tested in CI |
| 4. Release 1.0 | Installer, backups, updates, guide, signing | Built; signing needs a certificate |

After 1.0: federation with a larger TAK Server, access from outside the local network, more languages.

## Credits

TAK Easy Server is built on [OpenTAKServer](https://github.com/brian7704/OpenTAKServer) by Brian Wallen and contributors. QR codes are drawn with [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) by Kazuhiko Arase (MIT). This project is not affiliated with the TAK Product Center.

## License

[GPL-3.0](LICENSE), the same license family as OpenTAKServer (GPL-3.0-or-later).
