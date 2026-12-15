# TAK Easy Server user guide

TAK Easy Server runs a TAK server on a Windows PC so a small team can share positions, markers, chat and data packages in ATAK, iTAK and WinTAK. You set it up with a wizard and manage it from one window. No command line is needed.

> **Early release.** The app has been built and tested automatically, but not yet by many people on real PCs. If something goes wrong, save a diagnostic report (see [Getting help](#getting-help)) and open an issue.

## What you need

- A Windows 10 (version 2004 or newer) or Windows 11 PC with a 64-bit Intel or AMD processor
- Virtualization turned on in the PC's firmware (most PCs from the last few years have it on)
- 8 GB of memory is best (4 GB is the minimum), and 8 GB of free disk space
- An internet connection during setup
- A Wi-Fi network or network switch that the team's devices and the PC share

The devices need their TAK app installed first: **ATAK-CIV** (Android, Play Store), **iTAK** (iPhone and iPad, App Store) or **WinTAK-CIV** (Windows, from tak.gov).

## Install

1. Download `TAK Easy Server_x.y.z_x64-setup.exe` from the [Releases page](https://github.com/Dadaranger/TAK-Easy-Server/releases).
2. Run it. Windows asks for administrator approval.
   If Windows SmartScreen says it protected your PC, choose **More info**, then **Run anyway**. This appears because the installer is not yet signed.
3. Open **TAK Easy Server** from the Start menu. The setup wizard starts.

## The setup wizard

![Check this PC](images/wizard-check.png)

**1. Check this PC.** The wizard checks Windows, the processor, virtualization, memory and disk space. Anything marked ✕ must be fixed first; each item says how.

**2. Name and network.** Give the server a name; phones show it in their server list. Then pick the network the team will use.

![Name and network](images/wizard-network.png)

- Choose the Wi-Fi or Ethernet connection the devices share.
- A network marked **Public** blocks devices. In Windows **Settings → Network & internet**, open that network and set it to **Private**.
- Give this PC a fixed address in your router if you can. Devices are set up with the PC's address, so a changing address means setting them up again.

**3. Install.** Setup downloads about 500 MB and installs everything. This usually takes 10 to 20 minutes. If WSL (Windows Subsystem for Linux) was off, Windows needs one restart; after you sign in again, the app reopens and carries on by itself.

**4. Administrator.** Choose the administrator's password, at least 12 characters. You use it to sign in to the web map as **administrator**. Until you do, the account has a random password nobody knows.

**5. First device.** Connect a phone straight away, or skip and do it later.

## Connecting devices

Each person gets their own username and password. Every device that person uses signs in with it.

From the **Overview**, choose **Connect a device**, pick the app, then pick the person or create someone new.

### Android (ATAK)

![Connect an Android phone](images/connect-atak.png)

1. Make sure the phone is on the same network as the PC.
2. Point the phone's camera at the QR code and tap the link. The phone downloads a small file.
3. Open the file with ATAK.
4. When ATAK asks, sign in with the person's username and password.

The code works for 15 minutes; make a new one if it runs out. No camera? Type the address shown under the code into the phone's browser, or choose **Save the file instead** and copy the file to the phone. In ATAK, use **Import** and pick the file.

### iPhone and iPad (iTAK)

![Connect an iPhone](images/connect-itak.png)

1. In iTAK, go to **Settings → Network → Servers** and tap **+**.
2. Choose **Scan QR** and point the camera at the code.
3. Sign in with the person's username and password.

### Windows (WinTAK)

Choose where to save the connection file, copy it to the laptop (for example with a USB stick), and open it with WinTAK's **Import** tool. Sign in when asked.

### What is in the connection file

The file holds the server's name and address, the server's certificate so the device can trust it, and the username. It holds **no password**. The download link stops working after 15 minutes, and straight away if you choose **Use the new address** after an address change.

Under **Check the server's certificate** the app shows the server's fingerprint, a long code of letter and number pairs. If a device or browser shows a fingerprint while connecting, it should match. The Overview shows the same code.

## Everyday use

![Control panel](images/panel-overview.png)

- **Start / Stop** in the top right controls the server. Devices can only connect while it runs.
- **Start with Windows** starts the server when you sign in, without opening the app.
- **Open the web map** shows everyone on a map in your browser. Sign in as administrator. The browser warns that the connection is not private because the server made its own certificate; choose to continue.
- The PC must stay awake. In Windows **Settings → System → Power**, set sleep to **Never** while the team relies on the server.

### People and devices

![People and devices](images/panel-people.png)

Add people, change passwords and remove people here. Removing someone stops their devices signing in again; their past positions and messages stay on the server. The lower table lists every device that has connected and when it was last seen.

### When the PC's address changes

![Address changed](images/panel-address-changed.png)

If the PC gets a different address (for example on another Wi-Fi network), the app shows a warning. Choose **Use the new address**, then connect each device again from **People and devices**.

## Maintenance

![Maintenance](images/panel-maintenance.png)

- **Save a backup** writes one encrypted file with people, devices, map data and certificates. You choose a passphrase of at least 10 characters. **Without the passphrase the backup cannot be restored**, so store it somewhere other than the backup. Keep a copy of the backup off this PC.
- **Restore from a backup** asks for the passphrase and replaces everything on the server with the backup's contents. A wrong passphrase or a damaged file is refused before anything changes.
- **Check for updates** looks for a newer release. Nothing installs by itself: download the new setup file and run it. Your server and its data are kept.
- **Repair the network** recreates the firewall rules and network path if devices on the same network cannot connect.
- **Remove the server** deletes the server and all its data. WSL itself stays installed.

Uninstalling the app from Windows **Settings → Apps** asks whether to remove the server too. Choose **No** to keep it for a later reinstall.

## Getting help

Choose **Maintenance → Save a diagnostic report**. The zip holds setup logs, settings and check results, and no passwords. You can choose to add the server log, which helps with connection problems but names people, callsigns and device addresses. Open an issue on [GitHub](https://github.com/Dadaranger/TAK-Easy-Server/issues), describe what happened, and attach the report.

### Common problems

| Problem | What to try |
| --- | --- |
| A device cannot connect | Check it is on the same network as the PC, the server shows **Running**, and the network is **Private** in Windows. Then try **Repair the network**. |
| It worked, then stopped after a restart | The PC's address probably changed. Look for the warning on the Overview. |
| Guest or hotel Wi-Fi | Many guest networks stop devices talking to each other. Use your own router or a phone hotspot. |
| Setup stopped with an error | Choose **Try again**. If it fails again, save a diagnostic report. |
| The web map shows a certificate warning | Expected: the server uses its own certificate. Compare the fingerprint in the warning with the one on the app's Overview, then continue. |
| A map background stays blank | The web map only loads tiles from its built-in map sources (OpenStreetMap, Google, ESRI). A tile server you add yourself must be added to `img-src` in `/etc/nginx/snippets/tes-headers.conf` inside the server. |

## What gets installed where

| What | Where |
| --- | --- |
| The app | `C:\Program Files\TAK Easy Server` |
| The server (a private Ubuntu environment in WSL named `TakEasyServer`) | `%LOCALAPPDATA%\TakEasyServer\distro` |
| Settings, logs and setup files | `%ProgramData%\TakEasyServer` (only administrators can change it) |
| Firewall rules | Named **TAK Easy Server**, for TCP ports 80, 443, 8080, 8089, 8443 and 8446, private and domain networks only |
| Start with Windows | A scheduled task named **TAK Easy Server** |

On Windows 11 22H2 and newer, setup turns on WSL's mirrored networking in `%USERPROFILE%\.wslconfig`, which also applies to any other WSL environments on the PC. The previous file is saved next to it as `.wslconfig.takeasyserver-backup`.

## Security notes

- The server is meant for a local network. It is not reachable from Public networks, and version 1 does not set up access from the internet.
- Every device signs in with its own username and password and gets its own certificate. There is no way in without an account.
- Sign-in and enrollment are rate limited, and the web map is only served over HTTPS, with browser protections against clickjacking and injected scripts.
- Only the six ports listed above face the network; the database, message queue and video service listen on the PC itself only.
- Anyone on the same network can still open the server's sign-in page, so use networks you control.
- The server environment belongs to the Windows account that installed it. On a shared PC, install from a Windows account used only for TAK Easy Server.
- The full security review is in [security-review.md](security-review.md), and the latest test results in [test-report.md](test-report.md).
