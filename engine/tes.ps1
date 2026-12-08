#Requires -Version 5.1
<#
.SYNOPSIS
    TAK Easy Server command line.

.DESCRIPTION
    Server
      check                      Check whether this PC can run the server
      install [-NetworkMode M]   Install the server (administrator)
      start | stop | status      Run the server and see how to reach it
      logs [-Lines 200]          Show the end of the server log
      network                    Repair the network path (administrator)
      autostart on|off           Start the server when you sign in to Windows
      uninstall                  Remove the server and its data (administrator)

    Settings and devices
      addresses                  List this PC's network connections
      settings [-ServerName N] [-Address A]
      users                      List users
      add-user NAME [-Admin]     Add a user (asks for the password)
      set-password NAME          Change a user's password (asks for it)
      remove-user NAME           Remove a user
      devices                    List devices that have connected
      package NAME [-SaveTo DIR] Make a connection package for a user
      clear-packages             Remove all package download links
      repair-address             Use this PC's current address after it changed

    Maintenance
      backup FILE | restore FILE Encrypted backup (asks for a passphrase)
      diagnostics FILE [-IncludeServerLog]
                                 Save a zip of logs to send when asking for help
      ca-info                    Show the fingerprint of the server's certificate authority
      update-check -Version V    Look for a newer TAK Easy Server release
      resume on|off -AppPath P   Reopen the app after a restart (administrator)
      restart-pc                 Restart Windows in 10 seconds

    -Json prints one result line for programs. With TES_MACHINE=1 set, progress
    lines start with TES-STEP or TES-LOG, the result with TES-RESULT, and an
    error with TES-ERROR; passwords are then read from standard input.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('check', 'install', 'start', 'stop', 'status', 'logs', 'network', 'autostart', 'uninstall',
        'addresses', 'settings', 'users', 'add-user', 'set-password', 'remove-user', 'devices', 'package',
        'clear-packages', 'repair-address', 'backup', 'restore', 'diagnostics', 'update-check', 'resume', 'ca-info',
        'restart-pc', 'help')]
    [string]$Command = 'help',

    [Parameter(Position = 1)]
    [string]$Value,

    [ValidateSet('Auto', 'Mirrored', 'PortProxy')]
    [string]$NetworkMode = 'Auto',

    [string]$ServerName,
    [string]$Address,
    [string]$SaveTo,
    [string]$Version,
    [string]$AppPath,
    [switch]$Admin,
    [switch]$IncludeServerLog,
    [switch]$Reinstall,
    [int]$Lines = 100,
    [switch]$Json,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Import-Module (Join-Path $PSScriptRoot 'TakEasyServer\TakEasyServer.psd1') -Force

$machine = ($env:TES_MACHINE -eq '1')
if ($machine) { $Json = $true; $Yes = $true }

function Write-Result($value) {
    $text = ConvertTo-Json -InputObject $value -Depth 6 -Compress
    if ($machine) { [Console]::Out.WriteLine("TES-RESULT $text") } else { $text }
}

function Read-Password([string]$Prompt) {
    if ($machine) { return [Console]::In.ReadLine() }
    $secure = Read-Host -Prompt $Prompt -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

function Get-RequiredValue([string]$What) {
    if (-not $Value) { throw "Give $What after the command." }
    return $Value
}

function Show-Status($status) {
    if (-not $status.Installed) { Write-Host 'Not installed.'; return }
    $word = if ($status.Running) { 'Running' } else { 'Stopped' }
    $colour = if ($status.Running) { 'Green' } else { 'Yellow' }
    Write-Host "$($status.ServerName): $word" -ForegroundColor $colour
    Write-Host "Network mode: $($status.NetworkMode)"
    if ($status.Versions) { Write-Host "Installed: $($status.Versions)" }
    foreach ($property in $status.Services.PSObject.Properties) {
        Write-Host ('  {0,-17} {1}' -f $property.Name, $property.Value)
    }
    if ($status.AddressChanged) {
        Write-Host "This PC's address changed from $($status.SavedAddress). Run 'tes.ps1 repair-address', then reconnect devices." -ForegroundColor Yellow
    }
    if ($status.Running -and $status.Address) {
        Write-Host "Web page: https://$($status.Address)" -ForegroundColor Cyan
        Write-Host "Devices connect to: $($status.Address), port 8089 (SSL)"
    }
    if (-not $status.AdminPasswordSet) {
        Write-Host "The administrator still has the default password. Run 'tes.ps1 set-password administrator'." -ForegroundColor Yellow
    }
}

function Show-Table($items) {
    if ($Json) { Write-Result @($items) } else { @($items) | Format-Table -AutoSize | Out-String | Write-Host }
}

try {
    switch ($Command) {
        'check' {
            $checks = Test-TesPrerequisites
            if ($Json) { Write-Result @($checks); break }
            foreach ($check in $checks) {
                $mark = if ($check.Passed) { 'OK  ' } elseif ($check.Blocking) { 'FAIL' } else { 'NOTE' }
                $colour = if ($check.Passed) { 'Green' } elseif ($check.Blocking) { 'Red' } else { 'Yellow' }
                Write-Host ('[{0}] {1}: {2}' -f $mark, $check.Name, $check.Detail) -ForegroundColor $colour
                if (-not $check.Passed -and $check.Fix) { Write-Host "       $($check.Fix)" }
            }
            if ($checks | Where-Object { $_.Blocking -and -not $_.Passed }) { exit 1 }
        }
        'install' {
            $result = Install-TesServer -NetworkMode $NetworkMode -Reinstall:$Reinstall
            if ($result.PSObject.Properties.Name -contains 'RestartRequired' -and $result.RestartRequired) {
                if ($Json) { Write-Result $result } else { Write-Host $result.Message -ForegroundColor Yellow }
                exit 3010
            }
            if ($Json) { Write-Result $result } else { Show-Status $result }
        }
        'start' { $s = Start-TesServer; if ($Json) { Write-Result $s } else { Show-Status $s } }
        'stop' { Stop-TesServer; if ($Json) { Write-Result @{ Stopped = $true } } else { Write-Host 'Server stopped.' } }
        'status' { $s = Get-TesStatus; if ($Json) { Write-Result $s } else { Show-Status $s } }
        'logs' { $l = Get-TesLog -Lines $Lines; if ($Json) { Write-Result @{ Lines = @($l) } } else { $l } }
        'network' { Enable-TesNetworkPath; if ($Json) { Write-Result @{ Repaired = $true } } else { Write-Host 'Network path repaired.' } }
        'autostart' {
            switch ($Value) {
                'on' { Enable-TesAutostart }
                'off' { Disable-TesAutostart }
                default { throw "Use 'autostart on' or 'autostart off'." }
            }
            if ($Json) { Write-Result @{ Autostart = ($Value -eq 'on') } } else { Write-Host "Autostart is $Value." }
        }
        'uninstall' {
            $result = Uninstall-TesServer -Confirm:(-not $Yes)
            if ($Json) { Write-Result $result }
            elseif ($result) {
                Write-Host 'TAK Easy Server was removed.'
                if ($result.WslConfigNote) { Write-Host $result.WslConfigNote }
            }
        }
        'addresses' { Show-Table (Get-TesAddressList) }
        'settings' {
            $arguments = @{}
            if ($PSBoundParameters.ContainsKey('ServerName')) { $arguments.ServerName = $ServerName }
            if ($PSBoundParameters.ContainsKey('Address')) { $arguments.Address = $Address }
            $s = Set-TesSettings @arguments
            if ($Json) { Write-Result $s } else { Show-Status $s }
        }
        'users' { Show-Table (Get-TesUser) }
        'add-user' {
            $name = Get-RequiredValue 'a username'
            $password = Read-Password "Password for $name"
            Show-Table (Add-TesUser -Username $name -Password $password -Administrator:$Admin)
        }
        'set-password' {
            $name = Get-RequiredValue 'a username'
            $password = Read-Password "New password for $name"
            $r = Set-TesUserPassword -Username $name -Password $password
            if ($Json) { Write-Result $r } else { Write-Host "Password changed for $name." }
        }
        'remove-user' { Show-Table (Remove-TesUser -Username (Get-RequiredValue 'a username')) }
        'devices' { Show-Table (Get-TesDevice) }
        'package' {
            $arguments = @{ Username = (Get-RequiredValue 'a username') }
            if ($SaveTo) { $arguments.SaveTo = $SaveTo }
            $p = New-TesDevicePackage @arguments
            if ($Json) { Write-Result $p }
            else {
                Write-Host "ATAK: open on the phone within $($p.ExpiresMinutes) minutes: $($p.AtakUrl)"
                Write-Host "Server certificate fingerprint: $($p.CaFingerprint)"
                Write-Host "iTAK QR text: $($p.ItakQr)"
                if ($p.SavedPath) { Write-Host "Saved: $($p.SavedPath)" }
            }
        }
        'clear-packages' { $r = Clear-TesDevicePackages; if ($Json) { Write-Result $r } else { Write-Host "Removed $($r.removed) links." } }
        'repair-address' { $s = Repair-TesAddress -Address $Address; if ($Json) { Write-Result $s } else { Show-Status $s } }
        'backup' {
            $file = Get-RequiredValue 'a file name'
            $passphrase = Read-Password 'Backup passphrase (at least 10 characters)'
            $r = Backup-TesServer -Path $file -Passphrase $passphrase
            if ($Json) { Write-Result $r } else { Write-Host "Saved $($r.Path)" }
        }
        'restore' {
            $file = Get-RequiredValue 'a backup file'
            $passphrase = Read-Password 'Backup passphrase'
            $s = Restore-TesServer -Path $file -Passphrase $passphrase -Confirm:(-not $Yes)
            if ($Json) { Write-Result $s } else { Show-Status $s }
        }
        'diagnostics' { $r = New-TesDiagnosticReport -Path (Get-RequiredValue 'a file name') -IncludeServerLog:$IncludeServerLog; if ($Json) { Write-Result $r } else { Write-Host "Saved $($r.Path)" } }
        'ca-info' { $r = Get-TesCaFingerprint; if ($Json) { Write-Result $r } else { Write-Host "Certificate authority SHA-256: $($r.Fingerprint)" } }
        'update-check' {
            if (-not $Version) { throw 'Give the current version with -Version.' }
            $u = Get-TesUpdate -CurrentVersion $Version
            if ($Json) { Write-Result $u } elseif ($u.UpdateAvailable) { Write-Host "Version $($u.Latest) is available: $($u.Url)" } else { Write-Host 'You have the latest version.' }
        }
        'resume' {
            switch ($Value) {
                'on' { if (-not $AppPath) { throw 'Give the app with -AppPath.' }; Register-TesResume -Command $AppPath }
                'off' { Unregister-TesResume }
                default { throw "Use 'resume on' or 'resume off'." }
            }
            if ($Json) { Write-Result @{ Resume = ($Value -eq 'on') } }
        }
        'restart-pc' {
            & shutdown.exe /r /t 10 /c 'Restarting to finish TAK Easy Server setup.'
            if ($Json) { Write-Result @{ Restarting = $true } } else { Write-Host 'Restarting in 10 seconds.' }
        }
        default { Get-Help $PSCommandPath -Detailed }
    }
}
catch {
    $message = $_.Exception.Message
    if ($machine) { [Console]::Out.WriteLine('TES-ERROR ' + (ConvertTo-Json -InputObject @{ message = $message } -Compress)) }
    else { Write-Host $message -ForegroundColor Red }
    exit 1
}
