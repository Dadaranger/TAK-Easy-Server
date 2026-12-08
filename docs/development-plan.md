# Development plan

TAK Easy Server is a Windows desktop app that installs and runs OpenTAKServer for a small response team without anyone touching Linux or a command line.

## Goals for version 1.0

- One signed installer for Windows 10 and 11, no command line at any step
- A setup wizard that checks the PC, installs everything, and creates the first administrator
- A control panel to start, stop and check the server, and to see who is connected
- Device onboarding by QR code or connection file, for ATAK, iTAK and WinTAK
- Plain-language error messages with a fix, and a one-click diagnostic report
- Backup, restore, update and clean uninstall

## Out of scope for version 1.0

- Changing OpenTAKServer's own code. Fixes go upstream
- macOS and Linux desktop versions
- Cloud hosting or access from the internet. Version 1.0 serves the local network
- Federation with a larger TAK Server. This is the first item after 1.0

## Architecture

- **A private WSL environment.** The app imports its own Ubuntu environment under its own name, so it never touches a WSL setup the person already has, and uninstalling removes it whole.
- **An engine separate from the interface.** Everything the wizard does lives in an engine that also runs from a command line, so it can be tested and scripted.
- **A pinned server version.** Each release ships one tested OpenTAKServer version. Server updates arrive through app updates.
- **Nothing sent anywhere.** The app works on the local network and collects no data.

## Phases

Each phase ends at a gate that must pass before the next one starts.

| Phase | What gets built | Gate |
| --- | --- | --- |
| 0. Feasibility test | A throwaway script: import Ubuntu into WSL, install OpenTAKServer, expose it to the local network | A phone on the same Wi-Fi connects with ATAK and appears on the server's map |
| 1. Install engine | PC checks, turning on WSL, importing the environment, installing the pinned server, start, stop, status, logs, uninstall | One command takes a clean Windows PC to a running server, and a second removes it completely |
| 2. Desktop app | Setup wizard and control panel, resume after a restart, plain-language errors | A clean PC reaches a running server with no command line at any step |
| 3. Device onboarding | User creation, QR codes and connection files, firewall rules, address-change detection and repair | ATAK, iTAK and WinTAK each connect using only what the app shows |
| 4. Release 1.0 | Updates, backup and restore, signed installer, user guide, automated builds | Three non-technical testers each install and connect a phone with no help |

Phase 0 can change the design: if phones cannot reach a server inside WSL, the fallback is a native Windows install.

Claude writes the code. Lei runs each gate test on a real Windows PC and phones. Phases are tracked by their gates, not by dates.

### Progress

All four phases are built. Each one still needs its gate test on real hardware.

| Phase | Built | Tested automatically | Still needs |
| --- | --- | --- | --- |
| 0 | `phase0/Test-Feasibility.ps1` | Parses on Windows | A run on a real PC with a phone |
| 1 | `engine/` | Windows PowerShell 5.1 and 7 (Pester, analyzer); full server install twice on Ubuntu 24.04 | A clean Windows PC: WSL, firewall, network path |
| 2 | `app/` (Tauri 2) | Installer built on Windows in CI; every screen clicked through in a browser preview | A clean PC reaching a running server with no command line |
| 3 | Connect a device, people, address repair | Users, connection packages, password change on Ubuntu 24.04 | ATAK, iTAK and WinTAK each connecting with what the app shows |
| 4 | Backup and restore, update check, release workflow, user guide | Backup and restore on Ubuntu 24.04 | Three non-technical testers; a code-signing certificate |

Things the gate tests should look at closely:

- Whether ATAK accepts the connection package and enrolls for its certificate against the server's own certificate authority.
- Whether iTAK's QR flow trusts the server's self-made certificate.
- Mirrored networking versus port forwarding on Windows 10 and 11.
- Restart and resume when setup has to turn on WSL.

## Risks

| Risk | How it is handled |
| --- | --- |
| Phones cannot reach a server inside WSL | Phase 0 tests mirrored networking and port forwarding; the fallback is a native Windows install |
| WSL cannot be turned on (virtualization off, locked-down PC) | The first wizard step detects this before anything is installed |
| The PC's address changes and breaks certificates | Recommend a fixed address, detect changes, offer a guided repair |
| The server stops when the PC sleeps or the user signs out | Run as a background service, warn about sleep settings |
| OpenTAKServer changes break the installer | Pin a tested server version per release |
| Windows blocks an unsigned installer | Buy a code-signing certificate before the public release |
| Insecure defaults | The wizard forces a new administrator password; local network only by default |

## Open decisions

| Decision | Recommendation | Needed by |
| --- | --- | --- |
| Desktop app framework | Decided: Tauri 2 | Done |
| WSL or native Windows | WSL, unless Phase 0 fails | End of Phase 0 |
| Interface languages | English only in the first release; other languages after 1.0 | After 1.0 |
