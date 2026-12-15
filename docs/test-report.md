# Test report: TAK Easy Server 0.4.x

This report covers the full functional and security test run before first use with a real team. All five CI jobs passed on commit `483ff86` (run 49461754094).
Every check below runs automatically in CI on each push to `main`, so a later change that breaks one of them shows up as a red build.

## Summary

| Area | Result | How it was tested |
|---|---|---|
| Server install (Ubuntu 24.04, same as inside WSL) | Pass | Full unattended install, run twice to prove it can be re-run safely |
| Two devices share positions | Pass | Test script acts as two ATAK devices: enroll, connect with certificates, exchange positions |
| Wrong or missing credentials refused | Pass | Wrong password, certificate in someone else's name, no certificate, certificate from another server |
| Removed person is cut off | Pass | Deleted user's device gets no data and cannot post |
| Web and API need sign-in | Pass | Protected API endpoints return 401, 403 or a redirect to sign-in |
| Only expected ports face the network | Pass | Listening-socket scan: everything else is bound to localhost |
| TLS | Pass | TLS 1.0 and 1.1 refused on 443, 8443 and 8446; sslyze report kept as a build artifact |
| Web scan (OWASP ZAP baseline) | Pass | No High or Medium findings except inline styles the UI needs (accepted); security headers and hidden server version checked |
| Brute-force limits | Pass | Rapid sign-ins get 429 |
| Backup and restore | Pass | Encrypted backup; wrong passphrase, tampered file and non-backup refused |
| Dependencies and code | Pass | pip-audit, cargo-audit, npm audit and Semgrep; Python packages hash-pinned; downloads checked against SHA-256 |
| Windows engine | Pass | Pester tests on PowerShell 5.1 and 7; PSScriptAnalyzer |
| Desktop installer | Pass | Built, silently installed, launched and uninstalled on a Windows runner; command allowlist unit tests |

## Problems found by this test run and fixed

| Problem | Risk | Fix |
|---|---|---|
| MediaMTX (video), RabbitMQ, its Erlang port mapper (epmd) and two nginx stream fronts listened on every network interface | Medium: services without TAK sign-in were reachable from the LAN | All bound to localhost; the unused stream fronts removed; CI fails if any extra port opens |
| Restore reported success while the database restore failed | Medium: a team could believe it had recovered when it had not | Restore now stops on the first error and reports it; CI restores and checks the data |
| Web map lacked a Content-Security-Policy, anti-clickjacking, HSTS, nosniff and related headers, and showed the nginx version | Medium (ZAP) | Full CSP (scripts only from the server, map tiles only from the built-in map sources), plus the other headers; `server_tokens off`. Inline styles stay allowed because the UI library needs them |
| Dependabot config had no cooldown (Semgrep) | Low: a freshly published malicious version could be proposed at once | 7-day cooldown |

## Not yet proven: needs a real Windows PC and phones

CI cannot run WSL or real TAK apps, so these need a person, about an hour in total:

1. **Install on a clean Windows 10/11 PC** with the installer from the latest green build. Expect one or two restarts the first time WSL is turned on.
2. **Network profile.** With the PC's Wi-Fi set to *Private*, phones on the same network must connect. Switch it to *Public*: phones must **not** connect.
3. **Restart the PC.** The server must come back by itself, and the app must show it running.
4. **Phones.** Add two people in the app. Connect one ATAK (Android) by QR package and one iTAK (iPhone) by QR. Each should see the other on the map. Send a chat message both ways.
5. **WinTAK** on a second PC by data package (optional).
6. **Remove a person** in the app: that phone should drop off within a minute and fail to reconnect.
7. **Web map** at `https://<server>`: sign in as administrator, check the map shows both devices and that the OpenStreetMap, Google and ESRI base layers draw (the new security policy allows only those tile servers). Accept the certificate warning only after comparing the fingerprint with the one in the app.
8. **Backup** to a USB stick, then **Restore** it, and check people and devices are still there.

If any step fails, use **Diagnostics** in the app and send the file.

## Fastest path to serving a team

1. Download the installer from the latest green CI build (or a release, once published).
2. Run it on a PC that stays on and plugged in, on the network the team will use. Set that network to *Private* in Windows.
3. In the app: set the administrator password (12+ characters), give the server a name, wait for the install to finish.
4. Add each person. Show them the QR code on screen; packages expire after 15 minutes.
5. Make a backup as soon as the team is set up, and keep the passphrase separately.

For phones outside the local network you still need a VPN (for example Tailscale or ZeroTier) or a port forward; the app does not open the server to the internet by itself, on purpose.

## Open items

- **Code signing**: installers are unsigned until a code-signing certificate is added, so Windows SmartScreen will warn.
- **Branch protection** on `main` is not set yet.
- **Upstream CSRF report** for OpenTAKServer is drafted in [upstream-report-csrf.md](upstream-report-csrf.md), not yet filed.
- **Dependabot PRs** waiting for review: three GitHub Actions major updates, `@tauri-apps/cli`, and `serde` (the last fixes a yanked-version warning).
