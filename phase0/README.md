# Phase 0: feasibility test

One question decides the design of TAK Easy Server:

> Can a phone on the same Wi-Fi reach an OpenTAKServer that runs inside WSL on a Windows PC?

`Test-Feasibility.ps1` is a throwaway script that sets this up so the question can be answered on real hardware. It is not the product and has no interface.

**Status: written, not yet run on a Windows PC.** Expect to fix things on the first run.

## What you need

- A Windows 11 PC (Windows 10 version 2004 or newer also works, with port forwarding instead of mirrored networking)
- Virtualization turned on in the PC's firmware
- About 5 GB of free disk space and an internet connection
- An Android phone with ATAK-CIV on the same Wi-Fi as the PC

## What the script changes on the PC

- Installs WSL if it is missing (needs one restart)
- Creates a WSL environment named `TakEasyServer` under `%LOCALAPPDATA%\TakEasyServer`. Existing WSL distros are not touched
- Adds inbound firewall rules named `TakEasyServer-Phase0` for TCP ports 80, 443, 8080, 8088, 8089, 8443 and 8446
- In mirrored mode: adds `networkingMode=mirrored` to `%USERPROFILE%\.wslconfig` and restarts WSL. This affects every WSL distro on the PC. The previous file is saved as `.wslconfig.takeasyserver-backup`
- In port-forwarding mode: adds `netsh interface portproxy` entries for the same ports

`-Remove` undoes all of it except the `.wslconfig` line, which it tells you how to restore.

## Run it

1. Open PowerShell as administrator.
2. Allow the script to run in this window, then start it:

   ```powershell
   Set-ExecutionPolicy Bypass -Scope Process -Force
   .\Test-Feasibility.ps1
   ```

3. If it installs WSL, restart Windows and run it again.
4. When the upstream installer asks about ZeroTier and Mumble, answer `n`.
5. Leave the window open at the end. The server runs while it is open.

To try the other network mode, or to clean up:

```powershell
.\Test-Feasibility.ps1 -NetworkMode PortProxy
.\Test-Feasibility.ps1 -Remove
```

## The test

Do these in order and stop at the first one that fails.

| # | Check | Pass when |
| --- | --- | --- |
| 1 | The script's own check from the PC | Ports 443 and 8089 show `open` |
| 2 | On the PC, open `https://localhost` | The OpenTAKServer sign-in page loads |
| 3 | On the phone's browser, open `https://<PC address>` | The same sign-in page loads |
| 4 | Sign in as `administrator` / `password` and change the password | The web map opens |
| 5 | In ATAK, add the server using the PC address and enroll for a certificate | ATAK shows the server as connected |
| 6 | Look at the web map on the PC | The phone's marker appears |

Check 3 is the one this phase exists for. Checks 5 and 6 are the gate.

## Record the result

Open an issue titled `Phase 0 result` with:

- Windows edition and build (`winver`)
- Network mode used (Mirrored or PortProxy)
- The number of the last check that passed
- What happened on the first check that failed, with the script output
- Whether the server kept running after the PC slept and woke
- Whether it still worked after restarting Windows and running the script again

## Known questions this test should answer

- Does mirrored networking let other devices reach the server, or is port forwarding needed?
- Does the server stay up without an open window? WSL stops an idle environment, which is why the script holds it open.
- The upstream installer asks two questions. Phase 1 needs a way to run it unattended.
- With port forwarding the WSL address changes on every restart. Is rerunning the script enough?
