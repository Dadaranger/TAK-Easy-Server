# Security review: TAK Easy Server 0.3.0, with fixes in 0.4.0 and 0.4.1

Review date: 8 December 2026 · Commit `cd963c5` · Method: source review of the whole repository plus a STRIDE threat model of the running system, with findings mapped to CWE and MITRE ATT&CK. Facts about OpenTAKServer 1.8.4 were checked in its source; facts about Windows in Microsoft's documentation.

**Bottom line:** the review found three high-severity issues: anyone on the network could join the team's map (F1), Windows 11 exposed the server on public Wi-Fi (F2), and the default administrator password was live on the network (F3). **Version 0.4.0 fixes all fifteen findings in code**, and the full test run for 0.4.1 found and fixed two more (F16, F17). Two fixes still need a person: code signing needs a purchased certificate (F8), and the upstream CSRF question needs a report to the OpenTAKServer project (F15, local mitigation in place).

## Status in 0.4.1

| # | Finding | Severity | Status | Proof |
| --- | --- | --- | --- | --- |
| F1 | Unauthenticated TAK port 8088 | High | Fixed: listener never installed; port closed | CI: port 8088 refused, no service file |
| F2 | Ports open on Public networks (Windows 11) | High | Fixed: Hyper-V rule limited to Private and Domain; falls back to port forwarding if Windows cannot limit it | Needs a check on a real PC |
| F3 | Default administrator password | High | Fixed: random password before first start; app asks for a 12-character one | CI: `password` never signs in |
| F4 | Web login over plain HTTP | Medium | Fixed: 8080 serves only `/tes/`; the rest redirects to HTTPS | CI: `/` and `/api` on 8080 return 301 |
| F5 | Packages over HTTP, never expire | Medium | Fixed: links expire after 15 minutes; certificate fingerprint shown to compare. Residual: the download itself is still plain HTTP | CI: timer removes old packages |
| F6 | No brute-force limits | Medium | Fixed: 10 sign-ins a minute per address, 20 enrollments a minute; administrator passwords need 12 characters | CI: rapid sign-ins get 429 |
| F7 | Unencrypted backups, public CA password | Medium | Fixed: backups encrypted with a passphrase; each install has its own CA password; settings and CA folder owner-only | CI: backup is not readable without the passphrase |
| F8 | Supply chain partly pinned | Medium | Fixed in code: every Python package hash-pinned; MediaMTX, web UI and Ubuntu image checked against pinned SHA-256; Actions pinned to commits; Dependabot. **Open: code signing needs a certificate** | CI: a wrong hash stops the install |
| F9 | Root-run scripts staged in a user folder | Low | Fixed: staging, downloads, logs and state moved to an admin-only `%ProgramData%` folder. Residual: the WSL environment itself belongs to the Windows user who installed it (see below) | Pester: folder check |
| F10 | Elevated tasks trust the engine's location | Low | Fixed: autostart and resume refuse targets a standard user can change | Pester: user-writable file refused |
| F11 | Bridge accepts any command | Low | Fixed: commands and parameters allowlisted; dash-leading values refused; resume can start only this app | Rust unit tests in CI |
| F12 | Personal data in diagnostics | Low | Fixed: server log included only when the person ticks the box | |
| F13 | Restore trusts the backup | Low | Fixed: wrong passphrase or changed file refused before anything changes; only an allowlist of settings restored | CI: wrong passphrase, tampered file and non-backup all refused |
| F14 | Self-signed certificate warnings | Info | Mitigated: fingerprint shown in the app and the connect dialog | |
| F15 | Upstream CSRF settings | Info | Mitigated: session cookies set to SameSite=Strict and Secure. **Open: report upstream** ([draft](upstream-report-csrf.md)) | CI: cookie setting present |
| F16 | MediaMTX, RabbitMQ, epmd and nginx stream fronts listened on all interfaces (found by the full test run) | Medium | Fixed: all bound to localhost; unused stream fronts removed | CI: listening-socket scan allows only the expected ports |
| F17 | Web map missing security headers; nginx version shown (OWASP ZAP) | Medium | Fixed: CSP `frame-ancestors 'none'`, X-Frame-Options, HSTS, nosniff, Referrer-Policy, Permissions-Policy, COOP/CORP; `server_tokens off` | CI: ZAP baseline fails on any High or Medium finding |

See [test-report.md](test-report.md) for the full test run.

### Residual risks to accept or plan for

- **The WSL environment belongs to the Windows user who installed it.** Any program running as that user can open a root shell in it (`wsl -d TakEasyServer -u root`); that is how WSL works, not a defect here. On a shared PC, install TAK Easy Server from a Windows account used only for it.
- **The ATAK package still downloads over plain HTTP.** Short-lived links and the fingerprint check narrow the window; a full fix needs a channel the phone can authenticate before it trusts the server.
- **Unsigned installer** until a code-signing certificate is bought (the release workflow signs automatically once the secrets are added).
- **Account lockout** is rate limiting per network address, not per account. An attacker with many addresses on the same network could still guess slowly.

The original findings follow, unchanged, as written for 0.3.0.

## Scope and system

| Component | What it does | Runs as |
| --- | --- | --- |
| Desktop app (`app/`) | Wizard and control panel; Tauri webview plus Rust bridge | Windows administrator (always elevated) |
| Engine (`engine/`) | PowerShell: install, network path, users, backups | Windows administrator |
| Server environment | Ubuntu 24.04 in WSL: OpenTAKServer, PostgreSQL, RabbitMQ, nginx, MediaMTX | `root` and `ots` inside WSL |
| Network exposure | TCP 80, 443, 8080, 8088, 8089, 8443, 8446 | Windows Firewall, Hyper-V firewall, or port proxy |
| Build and release | GitHub Actions builds and publishes the installer | GitHub-hosted runners |

**Assets, most valuable first:** team positions, chat and markers; the certificate authority's private key (whoever holds it can impersonate the server and issue device certificates); the administrator and user passwords; backups (which contain all of the above); and the Windows PC itself, because the app runs elevated.

**Trust boundaries:** the local network and the server ports; the webview and the elevated engine; the user-writable `%LOCALAPPDATA%` folder and code that runs as root in WSL; and the internet sources fetched during install (Ubuntu, PyPI, GitHub).

## Findings

| # | Finding | Severity | Fix before human test? |
| --- | --- | --- | --- |
| F1 | Unauthenticated TAK port 8088 shares the team's data | High | Yes |
| F2 | On Windows 11, server ports are open on Public networks | High | Yes |
| F3 | Server is on the network with the default administrator password | High | Yes |
| F4 | Web login and API reachable over plain HTTP on 8080 | Medium | Recommended |
| F5 | Connection packages travel over HTTP and never expire | Medium | Recommended |
| F6 | No brute-force protection on web login or certificate enrollment | Medium | Later |
| F7 | Backups are unencrypted and hold the CA key behind a public password | Medium | Later |
| F8 | Software supply chain is only partly pinned | Medium | Later |
| F9 | Code that runs as root in WSL is staged in a user-writable folder | Low | Later |
| F10 | Elevated scheduled tasks trust the engine's location | Low | Later |
| F11 | The webview-to-engine bridge accepts any command and arguments | Low | Later |
| F12 | Diagnostic reports contain personal data | Low | Later |
| F13 | Restore trusts the backup's contents completely | Low | Later |
| F14 | Self-signed web certificate trains users to click through warnings | Info | Later |
| F15 | Upstream CSRF settings need a second look | Info | Report upstream |

### F1. Unauthenticated TAK port 8088 shares the team's data (High)

- **What:** the install starts OpenTAKServer's plain TCP CoT listener (`eud_handler.service`, port 8088) and opens 8088 in the firewall. That listener has no authentication. A device that connects to it joins the `__ANON__` group (`eud_handler/EudHandler.py`, line 649). Users created by TAK Easy Server belong to no group, so their devices also land in `__ANON__` when they connect on the secure port 8089 (line 558).
- **Impact:** anyone on the same Wi-Fi can point ATAK at port 8088 with no password, see every team member's position and chat, and inject false markers or messages that the whole team sees.
- **Evidence:** `OTS_ENABLE_TCP_STREAMING_PORT` defaults to `True` and the TCP server starts regardless of it; the firewall list in `TakEasyServer.psm1` includes 8088. The connection packages only use 8089, so 8088 serves no purpose here.
- **Fix:** do not enable or start `eud_handler.service` (keep `eud_handler_ssl`); remove 8088 from `$script:Ports`; add a CI check that 8088 is closed. Also consider putting all users in one named group so they do not depend on `__ANON__`.
- **References:** CWE-306 Missing Authentication for Critical Function; ATT&CK T1565 Data Manipulation.

### F2. On Windows 11, server ports are open on Public networks (High)

- **What:** in mirrored networking mode (the default on Windows 11 22H2 and later), inbound traffic to WSL is governed by the Hyper-V firewall. `Enable-TesNetworkPath` creates that rule with `New-NetFirewallHyperVRule` and no `-Profiles` value. According to [Microsoft's documentation](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallhypervrule), the default is **Any**. The Windows Firewall rule limited to Private and Domain does not cover this traffic.
- **Impact:** a laptop running the server exposes its web login, enrollment and TAK ports on café, hotel or airport Wi-Fi. The user guide tells people these ports are open only on private networks, so the documentation is also wrong for this mode.
- **Fix:** add `-Profiles Private, Domain` to the Hyper-V rule, and check on a real PC that the server cannot be reached from another device when the network is set to Public.
- **References:** CWE-284 Improper Access Control; ATT&CK T1133 External Remote Services.

### F3. Server is on the network with the default administrator password (High)

- **What:** OpenTAKServer creates `administrator` / `password` on first start. The install opens the firewall and starts the server before the wizard's password step. If the person closes the app at that point, the server stays up with the default password until they come back.
- **Impact:** anyone on the network can sign in as administrator, create accounts, read all data and issue certificates. The default password is public.
- **Fix:** have `provision.sh` set a random administrator password straight after the database is created, and keep the network path closed until the person has chosen their own password. `Enable-TesNetworkPath` should refuse to run while `AdminPasswordSet` is false.
- **References:** CWE-1392 Use of Default Credentials; ATT&CK T1078.001 Valid Accounts: Default Accounts.

### F4. Web login and API reachable over plain HTTP on 8080 (Medium)

- **What:** the upstream nginx site serves the whole web interface and proxies `/api` and `/Marti` on port 8080 without TLS. TAK Easy Server opens 8080 to the network because the ATAK connection-package links use it.
- **Impact:** a sign-in made at `http://<address>:8080` sends the password in clear text. Anyone able to watch the network (shared Wi-Fi, an ARP spoof) can capture it.
- **Fix:** on 8080, serve only `/tes/` and redirect everything else to HTTPS, or move package downloads to their own small server block and stop exposing the full site on 8080.
- **References:** CWE-319 Cleartext Transmission of Sensitive Information; ATT&CK T1040 Network Sniffing.

### F5. Connection packages travel over HTTP and never expire (Medium)

- **What:** an ATAK package is fetched over plain HTTP. It holds the server's CA truststore, which tells the phone which server to trust, and the username. Download links are unguessable (144-bit tokens), but they stay valid until an address repair or reinstall.
- **Impact:** an attacker in a man-in-the-middle position on the network can swap the truststore. The phone then trusts the attacker's server and sends the user's password during enrollment. An old QR code photographed off a screen keeps working.
- **Fix:** delete each package after the first download or after 15 minutes, whichever comes first. Show the CA fingerprint in the app and the guide so a careful user can check it. Longer term, deliver the truststore over a channel the phone can authenticate.
- **References:** CWE-345 Insufficient Verification of Data Authenticity; ATT&CK T1557 Adversary-in-the-Middle.

### F6. No brute-force protection on web login or certificate enrollment (Medium)

- **What:** neither nginx nor OpenTAKServer limits sign-in attempts on `/api/login` (ports 443 and 8080) or on certificate enrollment (port 8446, password check). The minimum password length is 8.
- **Impact:** an attacker on the network can guess passwords without limit. A guessed enrollment password yields a valid device certificate.
- **Fix:** add nginx `limit_req` zones for `/api/login` and the 8446 server block. Require 12 or more characters for administrator accounts. Raise account lockout with OpenTAKServer.
- **References:** CWE-307 Improper Restriction of Excessive Authentication Attempts; ATT&CK T1110 Brute Force.

### F7. Backups are unencrypted and hold the CA key behind a public password (Medium)

- **What:** a backup is a plain `.tar.gz` holding the database (password hashes, all positions and chat) and `~/ots/ca`, including the CA private key. That key is protected only by `OTS_CA_PASSWORD`, which every install leaves at the public default `atakatak`.
- **Impact:** anyone who gets a backup file can impersonate the server and issue certificates that devices trust, and can read the team's full history.
- **Fix:** encrypt backups with a passphrase the person chooses, and say so in the app. Generate a random `OTS_CA_PASSWORD` per install before `create-ca`; connection packages already carry the password, so devices keep working.
- **References:** CWE-312 Cleartext Storage of Sensitive Information; CWE-1392.

### F8. Software supply chain is only partly pinned (Medium)

- **What:**
  - The Ubuntu image is checked against Ubuntu's SHA-256 list.
  - `pip install opentakserver==1.8.4` pins the main package but not its dependencies, and does not check hashes.
  - MediaMTX and the web interface are downloaded from GitHub with no checksum.
  - GitHub Actions are pinned to version tags rather than commit SHAs.
  - The installer is unsigned, which teaches users to click through SmartScreen.
- **Impact:** a compromised dependency or release asset would run as root in the server environment, or in the build that produces the installer.
- **Fix:**
  - Use a lock file with `pip install --require-hashes`.
  - Add SHA-256 values for MediaMTX and the web interface to `versions.psd1` and check them in `provision.sh`.
  - Pin actions to commit SHAs.
  - Sign releases.
- **References:** OWASP Top 10:2025 A03 Software Supply Chain Failures; CWE-494; ATT&CK T1195 Supply Chain Compromise.

### F9. Code that runs as root in WSL is staged in a user-writable folder (Low)

- **What:** the engine copies `setup-root.sh`, `provision.sh` and `tes_admin.py` to `%LOCALAPPDATA%\TakEasyServer\linux` and runs them from there, `setup-root.sh` as WSL root. The Ubuntu image is hash-checked in the user-writable downloads folder, then imported from it.
- **Impact:** a non-elevated process running as the same Windows user could alter a script or swap the image between the check and the import, gaining root in the server environment: all TAK data and the CA key. This does not give Windows administrator rights.
- **Fix:** stage into a folder only administrators can write (for example under `%ProgramData%` with a restricted ACL), or run the scripts directly from the read-only install folder. Hash-check the image in that same protected folder.
- **References:** CWE-732 Incorrect Permission Assignment; CWE-367 TOCTOU.

### F10. Elevated scheduled tasks trust the engine's location (Low)

- **What:** "Start with Windows" and "resume after restart" register tasks that run at sign-in with highest privileges. They point at the engine or app in its current location.
- **Impact:** safe when installed under Program Files. If someone runs the engine from a user-writable folder (a cloned repository, for example) and turns on autostart, any process of that user can edit `tes.ps1` and gain administrator rights at the next sign-in.
- **Fix:** refuse to register these tasks unless the target sits in a folder only administrators can write.
- **References:** CWE-269 Improper Privilege Management; ATT&CK T1053.005 Scheduled Task.

### F11. The webview-to-engine bridge accepts any command and arguments (Low)

- **What:** the Rust `engine` command forwards any argument list to `tes.ps1` in an elevated process. Values that start with `-` (a server name such as `-Yes`) are read by PowerShell as switches.
- **Mitigations already present:** the page loads only local files; the content security policy allows scripts only from the app; and every server-supplied value shown in the interface (callsigns, usernames, log lines) is escaped. A script injected through a device's callsign therefore cannot run.
- **Fix (defence in depth):** allowlist commands and argument shapes in Rust. Pass free-text values on standard input instead of the command line, or reject values starting with `-`.
- **References:** CWE-88 Argument Injection.

### F12. Diagnostic reports contain personal data (Low)

- **What:** the report includes the last 500 lines of the server log, which hold usernames, callsigns and device IP addresses. The app says it holds no passwords, which is true, but it does not mention personal data.
- **Fix:** say so on the button, and offer to leave out the server log.
- **References:** CWE-359 Exposure of Private Personal Information.

### F13. Restore trusts the backup's contents completely (Low)

- **What:** restore replaces `config.yml` (keeping only the local database password) and the CA folder with whatever the backup holds.
- **Impact:** a tampered backup can change server settings or plant an attacker's CA.
- **Fix:** together with F7, authenticate backups (encryption with a passphrase gives this), and restore only an allowlist of settings.
- **References:** CWE-345.

### F14. Self-signed web certificate trains users to click through warnings (Info)

The guide tells people to accept the browser warning on the web map. That habit carries over to warnings that do matter. Show the CA fingerprint in the app, or add the server's CA to the PC's own trust store so the web map on that PC opens cleanly.

### F15. Upstream CSRF settings need a second look (Info)

OpenTAKServer sets `WTF_CSRF_ENABLED = False` and `WTF_CSRF_CHECK_DEFAULT = False` while using session cookies. Whether that leaves browser sessions open to cross-site request forgery depends on Flask-Security's own handling. This review did not confirm it either way; it is worth raising with the OpenTAKServer project.

## Controls that work well

- Passwords travel from the app to the engine and on to the server on standard input, never on a command line.
- The database password is random for each install.
- Device connections on 8089 and the Marti API on 8443 require client certificates (`ssl.CERT_REQUIRED`).
- The interface escapes every server-supplied value, and its content security policy blocks injected scripts.
- In port-forwarding mode, the Windows Firewall rule is limited to Private and Domain networks.
- The Ubuntu image is verified against Ubuntu's published SHA-256 list.
- Connection-package links use 144-bit random tokens; address repair clears them.
- The app sends no telemetry and never updates itself.
- Restore now fails loudly instead of reporting success (fixed during CI testing).

## Recommended order

1. **Before the first human test:** F1, F2 and F3. Each is a few lines, and CI can check F1 and F3.
2. **Before handing it to a real team:** F4 to F7.
3. **Before the 1.0 release:** F8 to F13, plus code signing.

The fixes for F2 and F9 need a check on a real Windows PC; CI cannot reproduce Hyper-V firewall behaviour or folder permissions on a fresh user profile.
