#Requires -Version 5.1
<#
.SYNOPSIS
    Phase 0 feasibility test for TAK Easy Server.

.DESCRIPTION
    Throwaway script. It answers one question: can a phone on the same Wi-Fi
    reach an OpenTAKServer that runs inside WSL on this PC?

    It creates a private WSL environment (it does not touch any WSL distro you
    already have), installs OpenTAKServer in it with the upstream Ubuntu
    installer, opens a network path from the local network to it, and then
    keeps the server running until you close the window.

    Run it from an elevated PowerShell window (Run as administrator).

.PARAMETER NetworkMode
    How devices on the local network reach the server inside WSL.
      Mirrored  - WSL mirrored networking (Windows 11 22H2 or newer).
                  Changes %USERPROFILE%\.wslconfig, which affects every WSL
                  distro on this PC. A backup is kept beside it.
      PortProxy - netsh port forwarding to the WSL address. Works on
                  Windows 10 too, but breaks when the WSL address changes.
      Auto      - Mirrored where Windows supports it, otherwise PortProxy.

.PARAMETER Remove
    Undo the test: remove the WSL environment, the firewall rules and the
    port forwarding this script created.

.EXAMPLE
    .\Test-Feasibility.ps1

.EXAMPLE
    .\Test-Feasibility.ps1 -NetworkMode PortProxy

.EXAMPLE
    .\Test-Feasibility.ps1 -Remove
#>
[CmdletBinding()]
param(
    [ValidateSet('Auto', 'Mirrored', 'PortProxy')]
    [string]$NetworkMode = 'Auto',

    [string]$DistroName = 'TakEasyServer',

    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'TakEasyServer'),

    [string]$RootfsUrl = 'https://cloud-images.ubuntu.com/wsl/releases/24.04/current/ubuntu-noble-wsl-amd64-wsl.rootfs.tar.gz',

    [switch]$Remove
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:WSL_UTF8 = '1'

# TCP ports the upstream installer opens that a first connection needs:
# web UI (80, 443, 8080, 8443), certificate enrollment (8446),
# CoT over TCP (8088) and CoT over TLS (8089).
$Ports = @(80, 443, 8080, 8088, 8089, 8443, 8446)
$RuleName = 'TakEasyServer-Phase0'
$WslVmCreatorId = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
$MirroredMinBuild = 22621

function Write-Step([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }
function Write-Note([string]$Text) { Write-Host "   $Text" }
function Write-Problem([string]$Text) { Write-Host "   $Text" -ForegroundColor Yellow }

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-DistroNames {
    $raw = & wsl.exe --list --quiet
    if ($LASTEXITCODE -ne 0 -or -not $raw) { return @() }
    return @($raw | ForEach-Object { ($_ -replace "`0", '').Trim() } | Where-Object { $_ })
}

function Test-DistroExists {
    return (Get-DistroNames) -contains $DistroName
}

function Write-UnixFile([string]$Path, [string]$Content) {
    $text = $Content.Replace("`r`n", "`n")
    [IO.File]::WriteAllText($Path, $text, (New-Object Text.UTF8Encoding($false)))
}

function Invoke-InDistro([string]$User, [string]$ScriptName) {
    # --cd takes the Windows path, so no path with spaces is ever passed to bash.
    & wsl.exe -d $DistroName -u $User --cd $InstallDir -- bash "./$ScriptName"
    if ($LASTEXITCODE -ne 0) {
        throw "Step '$ScriptName' failed inside the WSL environment (exit code $LASTEXITCODE)."
    }
}

function Remove-NetworkPath {
    foreach ($port in $Ports) {
        & netsh.exe interface portproxy delete v4tov4 listenport=$port listenaddress=0.0.0.0 | Out-Null
    }
    Get-NetFirewallRule -Name "$RuleName*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    if (Get-Command Get-NetFirewallHyperVRule -ErrorAction SilentlyContinue) {
        Get-NetFirewallHyperVRule -Name "$RuleName*" -ErrorAction SilentlyContinue | Remove-NetFirewallHyperVRule
    }
}

function Add-WindowsFirewallRule {
    New-NetFirewallRule -Name $RuleName -DisplayName 'TAK Easy Server (Phase 0 test)' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Ports `
        -Profile Private, Domain | Out-Null
}

function Enable-MirroredNetworking {
    $config = Join-Path $env:USERPROFILE '.wslconfig'
    $backup = "$config.takeasyserver-backup"
    $text = ''
    if (Test-Path $config) {
        $text = Get-Content -Path $config -Raw
        if (-not (Test-Path $backup)) { Copy-Item -Path $config -Destination $backup }
    }

    if ($text -match '(?im)^\s*networkingMode\s*=\s*(\S+)') {
        if ($Matches[1] -ne 'mirrored') {
            throw ".wslconfig already sets networkingMode=$($Matches[1]). Change it by hand, or rerun with -NetworkMode PortProxy."
        }
        Write-Note 'Mirrored networking is already on.'
    }
    else {
        if ($text -match '(?im)^\s*\[wsl2\]\s*$') {
            $text = [regex]::Replace($text, '(?im)^\s*\[wsl2\]\s*$', "[wsl2]`r`nnetworkingMode=mirrored", 1)
        }
        else {
            if ($text -and -not $text.EndsWith("`n")) { $text += "`r`n" }
            $text += "[wsl2]`r`nnetworkingMode=mirrored`r`n"
        }
        Set-Content -Path $config -Value $text -NoNewline -Encoding ASCII
        Write-Note "Turned on mirrored networking in $config"
        Write-Note 'Restarting WSL so it takes effect (this stops every running WSL distro).'
        & wsl.exe --shutdown
    }

    Add-WindowsFirewallRule
    if (Get-Command New-NetFirewallHyperVRule -ErrorAction SilentlyContinue) {
        New-NetFirewallHyperVRule -Name $RuleName -DisplayName 'TAK Easy Server (Phase 0 test)' `
            -Direction Inbound -Action Allow -Protocol TCP -LocalPorts $Ports `
            -VMCreatorId $WslVmCreatorId | Out-Null
    }
    else {
        Write-Problem 'This Windows has no Hyper-V firewall commands; inbound traffic to WSL may stay blocked.'
    }
}

function Enable-PortProxy {
    $address = ((& wsl.exe -d $DistroName -- hostname -I) -join ' ').Trim().Split(' ')[0]
    if (-not $address) { throw 'Could not read the WSL environment address.' }
    Write-Note "WSL address: $address (this changes when WSL restarts; rerun the script if it does)"
    foreach ($port in $Ports) {
        & netsh.exe interface portproxy add v4tov4 listenport=$port listenaddress=0.0.0.0 connectport=$port connectaddress=$address | Out-Null
    }
    Add-WindowsFirewallRule
}

# ---------------------------------------------------------------------------

if (-not (Test-Administrator)) {
    throw 'Run this script from an elevated PowerShell window (Run as administrator).'
}

if ($Remove) {
    Write-Step 'Removing the Phase 0 test'
    Remove-NetworkPath
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        if (Test-DistroExists) { & wsl.exe --unregister $DistroName }
    }
    if (Test-Path $InstallDir) { Remove-Item -Path $InstallDir -Recurse -Force }
    Write-Note 'Removed the WSL environment, firewall rules and port forwarding.'
    $backup = Join-Path $env:USERPROFILE '.wslconfig.takeasyserver-backup'
    if (Test-Path $backup) {
        Write-Note "Your earlier WSL settings are saved at $backup"
        Write-Note 'Copy that file over .wslconfig if you want them back.'
    }
    elseif (Test-Path (Join-Path $env:USERPROFILE '.wslconfig')) {
        Write-Note 'If this script turned on mirrored networking, the line networkingMode=mirrored is still in %USERPROFILE%\.wslconfig.'
    }
    return
}

Write-Step 'Checking this PC'
$build = [Environment]::OSVersion.Version.Build
Write-Note "Windows build: $build"
if ($build -lt 19041) { throw 'WSL 2 needs Windows 10 version 2004 (build 19041) or newer.' }

$processor = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if (-not ($computer.HypervisorPresent -or $processor.VirtualizationFirmwareEnabled)) {
    throw 'Virtualization is turned off in this PC''s firmware (BIOS/UEFI). Turn it on and run the script again.'
}
Write-Note 'Virtualization: available'

if ($NetworkMode -eq 'Auto') {
    $NetworkMode = if ($build -ge $MirroredMinBuild) { 'Mirrored' } else { 'PortProxy' }
}
if ($NetworkMode -eq 'Mirrored' -and $build -lt $MirroredMinBuild) {
    throw "Mirrored networking needs Windows 11 22H2 (build $MirroredMinBuild) or newer. Rerun with -NetworkMode PortProxy."
}
Write-Note "Network mode: $NetworkMode"

Write-Step 'Checking WSL'
$wslReady = $false
if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
    & wsl.exe --status | Out-Null
    $wslReady = ($LASTEXITCODE -eq 0)
}
if (-not $wslReady) {
    Write-Note 'WSL is not installed. Installing it now.'
    & wsl.exe --install --no-distribution
    Write-Problem 'Restart Windows, then run this script again.'
    return
}
& wsl.exe --update | Out-Null
Write-Note 'WSL: ready'

$freshInstall = -not (Test-DistroExists)
if ($freshInstall) {
    Write-Step "Creating the private WSL environment '$DistroName'"
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    $rootfs = Join-Path $InstallDir 'ubuntu-rootfs.tar.gz'
    if (-not (Test-Path $rootfs)) {
        Write-Note 'Downloading Ubuntu 24.04 (about 350 MB)...'
        & curl.exe --location --fail --output $rootfs $RootfsUrl
        if ($LASTEXITCODE -ne 0) { throw 'Download of the Ubuntu image failed. Check the internet connection.' }
    }
    & wsl.exe --import $DistroName (Join-Path $InstallDir 'distro') $rootfs --version 2
    if ($LASTEXITCODE -ne 0) { throw 'wsl --import failed.' }

    Write-UnixFile (Join-Path $InstallDir 'setup-root.sh') @'
#!/bin/bash
# Runs as root: create the service user, allow sudo, turn on systemd.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y curl wget ca-certificates sudo
id ots >/dev/null 2>&1 || useradd --create-home --shell /bin/bash --groups sudo ots
echo 'ots ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ots
chmod 440 /etc/sudoers.d/ots
printf '[boot]\nsystemd=true\n\n[user]\ndefault=ots\n' > /etc/wsl.conf
'@
    Invoke-InDistro 'root' 'setup-root.sh'

    # wsl.conf (systemd, default user) only applies after the distro restarts.
    & wsl.exe --terminate $DistroName

    Write-Step 'Installing OpenTAKServer (this takes several minutes)'
    Write-Problem 'The upstream installer asks about ZeroTier and Mumble. Answer n to both.'
    Write-UnixFile (Join-Path $InstallDir 'install-ots.sh') @'
#!/bin/bash
# Runs as the ots user: wait for systemd, then run the upstream installer.
set -uo pipefail
cd ~
sudo systemctl is-system-running --wait >/dev/null 2>&1 || true
curl -L https://i.opentakserver.io/ubuntu_installer | bash - | tee ~/ots_ubuntu_installer.log
'@
    Invoke-InDistro 'ots' 'install-ots.sh'
}
else {
    Write-Step "Using the existing WSL environment '$DistroName'"
    Write-Note 'To start over, run the script with -Remove first.'
}

Write-Step 'Opening a path from the local network'
Remove-NetworkPath
if ($NetworkMode -eq 'Mirrored') { Enable-MirroredNetworking } else { Enable-PortProxy }

Write-Step 'Starting the server'
& wsl.exe -d $DistroName -u ots -- sudo systemctl is-system-running --wait | Out-Null
$services = @('opentakserver', 'eud_handler', 'eud_handler_ssl', 'cot_parser', 'nginx', 'rabbitmq-server')
foreach ($service in $services) {
    $state = ((& wsl.exe -d $DistroName -u ots -- systemctl is-active $service) -join '').Trim()
    Write-Note ('{0,-18} {1}' -f $service, $state)
}

Write-Step 'Checking from this PC'
foreach ($port in @(443, 8089)) {
    $open = Test-NetConnection -ComputerName '127.0.0.1' -Port $port -InformationLevel Quiet -WarningAction SilentlyContinue
    Write-Note ('Port {0,-5} {1}' -f $port, $(if ($open) { 'open' } else { 'CLOSED' }))
}

$addresses = @(Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.PrefixOrigin -in 'Dhcp', 'Manual' -and $_.IPAddress -notlike '169.254.*' -and $_.InterfaceAlias -notlike 'vEthernet*' } |
    Select-Object -ExpandProperty IPAddress)

Write-Step 'Now test from a phone on the same Wi-Fi'
foreach ($address in $addresses) { Write-Note "Web page:  https://$address  (accept the certificate warning)" }
Write-Note 'Sign in as administrator / password, then change that password.'
Write-Note 'Then follow phase0/README.md to connect ATAK and record the result.'
Write-Host "`nThe server runs while this window stays open. Press Ctrl+C to stop it." -ForegroundColor Green
& wsl.exe -d $DistroName -u ots -- sleep infinity
