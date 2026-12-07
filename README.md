# TAK Easy Server

A Windows app that installs and runs a TAK server for a small response team, with no Linux and no command line.

Download one installer, click through a setup wizard, and end with a running server and a QR code that connects the team's phones.

> **Status: early development.** Phase 1, the install engine, works from PowerShell and is waiting for its first test on a real Windows PC. There is no graphical app yet. See [the plan](docs/development-plan.md).

## Who it is for

Small response teams that want their own TAK server for ATAK, iTAK and WinTAK, and do not have someone who can set up a Linux server.

## How it works

TAK Easy Server does not reimplement a TAK server. It bundles [OpenTAKServer](https://github.com/brian7704/OpenTAKServer), runs it in a private WSL environment on the same PC, and hides the database, certificate, firewall and service steps behind a wizard.

```
Windows PC
├── TAK Easy Server app        setup wizard and control panel
├── Windows network path       firewall rules, path into WSL
└── Private WSL environment    OpenTAKServer and its supporting services

Team devices (ATAK, iTAK, WinTAK) connect over the local network.
```

## Roadmap

| Phase | What gets built | Done when |
| --- | --- | --- |
| 0. Feasibility test | A throwaway script that runs OpenTAKServer in WSL and exposes it to the local network | A phone on the same Wi-Fi connects with ATAK and appears on the server's map |
| 1. Install engine | PC checks, WSL setup, server install, start, stop, logs, uninstall, from a command line | One command takes a clean Windows PC to a running server |
| 2. Desktop app | Setup wizard and control panel on top of the engine | A clean PC reaches a running server with no command line |
| 3. Device onboarding | QR codes, connection files, firewall and address handling | ATAK, iTAK and WinTAK each connect using only what the app shows |
| 4. Release 1.0 | Updates, backup, uninstall, signed installer, user guide | Three non-technical testers install and connect a phone with no help |

After 1.0: federation with a larger TAK Server, remote access, more languages.

## Try the install engine (Phase 1)

The engine is the part the wizard will sit on. It works from PowerShell today and has not yet been run end to end on Windows, so expect rough edges.

Open PowerShell **as administrator** in the repository folder:

```powershell
Set-ExecutionPolicy Bypass -Scope Process -Force
.\engine\tes.ps1 check       # can this PC run it?
.\engine\tes.ps1 install     # install (may ask for one restart, then run again)
.\engine\tes.ps1 status      # addresses for the web page and devices
```

Other commands: `start`, `stop`, `logs`, `network` (repair the network path), `autostart on|off`, `uninstall`.

After install, open the web page it shows, sign in as `administrator` / `password`, and change the password straight away.

| Folder | What it holds |
| --- | --- |
| `engine/TakEasyServer` | PowerShell module: checks, install, start, stop, status, network, uninstall |
| `engine/tes.ps1` | Command line over the module |
| `engine/linux` | Scripts that run inside the WSL environment, and pinned upstream config files |
| `tests` | Pester tests, run on Windows by GitHub Actions |
| `phase0` | The original feasibility script |

## Credits

TAK Easy Server is built on [OpenTAKServer](https://github.com/brian7704/OpenTAKServer) by Brian Wallen and contributors. This project is not affiliated with the TAK Product Center.

## License

[GPL-3.0](LICENSE), the same license family as OpenTAKServer (GPL-3.0-or-later).
