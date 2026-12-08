# Building and developing

## Layout

| Folder | What it holds |
| --- | --- |
| `engine/TakEasyServer` | PowerShell module: checks, install, start, stop, status, users, devices, backups |
| `engine/tes.ps1` | Command line over the module; the app runs it with `TES_MACHINE=1` |
| `engine/linux` | Scripts that run inside the WSL environment, and pinned upstream config files |
| `app/src-tauri` | The desktop app's native side (Rust, Tauri 2) and installer settings |
| `app/ui` | The app's interface (plain HTML, CSS and JavaScript, no build step) |
| `tests` | Pester tests for the engine |
| `phase0` | The original feasibility script, kept for reference |

## How the app talks to the engine

The app runs `powershell.exe -File engine\tes.ps1 <command> ...` with `TES_MACHINE=1` and reads its output lines:

| Line | Meaning |
| --- | --- |
| `TES-STEP <text>` | A progress step, shown in the install list |
| `TES-LOG <text>` | A detail line, shown under "Show details" |
| `TES-RESULT <json>` | The command's result |
| `TES-ERROR {"message": "..."}` | The command failed |

Passwords go to the engine on standard input. Inside WSL, `engine/linux/tes_admin.py` receives one JSON request on standard input and answers with a `TES-JSON` line.

## Preview the interface

Open `app/ui/index.html` in a browser. Without the native side, `app/ui/mock.js` fakes the engine. Pick a starting point with `?scenario=fresh`, `panel`, `changed`, `restart` or `error`, and add `&clean` to hide the preview label.

## Build the installer

On Windows, with Node.js 22 and Rust installed:

```powershell
cd app
npm ci
npx tauri build --bundles nsis
```

The installer is written to `app/src-tauri/target/release/bundle/nsis/`. GitHub Actions builds it on every push (the **Desktop app installer** job) and keeps it as a downloadable artifact.

## Use the engine without the app

From an administrator PowerShell window in the repository:

```powershell
Set-ExecutionPolicy Bypass -Scope Process -Force
.\engine\tes.ps1 help
.\engine\tes.ps1 install
.\engine\tes.ps1 status
```

## Tests

- `tests/TakEasyServer.Tests.ps1`: Pester 5, run on Windows PowerShell 5.1 and PowerShell 7.
- The **Server install on Ubuntu 24.04** CI job runs the real server install twice, then tests users, connection packages, the administrator password change, backup and restore.

## Releasing

1. Set the same version in `app/package.json`, `app/src-tauri/Cargo.toml` and `app/src-tauri/tauri.conf.json`.
2. Push a tag `vX.Y.Z`. The **Release** workflow builds the installer and publishes a GitHub release.
3. To sign the installer, add the `WINDOWS_CERTIFICATE` (base64 .pfx) and `WINDOWS_CERTIFICATE_PASSWORD` repository secrets.

## Updating OpenTAKServer

Change the versions in `engine/TakEasyServer/versions.psd1`. If the upstream installer's config files changed, copy them into `engine/linux/upstream` and update `UPSTREAM.md`. CI runs the full install with the new versions.
