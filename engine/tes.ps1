#Requires -Version 5.1
<#
.SYNOPSIS
    TAK Easy Server command line.

.DESCRIPTION
    tes.ps1 check              Check whether this PC can run the server
    tes.ps1 install            Install the server (run as administrator)
    tes.ps1 install -Reinstall Remove the server environment and install again
    tes.ps1 start              Start the server
    tes.ps1 stop               Stop the server
    tes.ps1 status             Show whether the server is running and its addresses
    tes.ps1 logs [-Lines 200]  Show the end of the server log
    tes.ps1 network            Repair the network path (run as administrator)
    tes.ps1 autostart on|off   Start the server when you sign in to Windows
    tes.ps1 uninstall          Remove the server and its data (run as administrator)

    Add -Json to check and status for machine-readable output.

.EXAMPLE
    .\tes.ps1 install -NetworkMode PortProxy
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('check', 'install', 'start', 'stop', 'status', 'logs', 'network', 'autostart', 'uninstall', 'help')]
    [string]$Command = 'help',

    [Parameter(Position = 1)]
    [string]$Value,

    [ValidateSet('Auto', 'Mirrored', 'PortProxy')]
    [string]$NetworkMode = 'Auto',

    [switch]$Reinstall,
    [int]$Lines = 100,
    [switch]$Json,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'TakEasyServer\TakEasyServer.psd1') -Force

function Show-Status($status) {
    if (-not $status.Installed) { Write-Host 'Not installed.'; return }
    $word = if ($status.Running) { 'Running' } else { 'Stopped' }
    $colour = if ($status.Running) { 'Green' } else { 'Yellow' }
    Write-Host "Server: $word" -ForegroundColor $colour
    Write-Host "Network mode: $($status.NetworkMode)"
    if ($status.Versions) { Write-Host "Installed: $($status.Versions)" }
    foreach ($property in $status.Services.PSObject.Properties) {
        Write-Host ('  {0,-17} {1}' -f $property.Name, $property.Value)
    }
    if ($status.Running) {
        foreach ($address in $status.Addresses) {
            Write-Host "Web page: https://$address" -ForegroundColor Cyan
            Write-Host "Devices connect to: $address, port 8089 (SSL)"
        }
    }
}

try {
    switch ($Command) {
        'check' {
            $checks = Test-TesPrerequisites
            if ($Json) { $checks | ConvertTo-Json -Depth 4; break }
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
                Write-Host $result.Message -ForegroundColor Yellow
                exit 3010
            }
            Show-Status $result
            Write-Host 'Sign in as administrator / password and change the password straight away.' -ForegroundColor Yellow
        }
        'start' { Show-Status (Start-TesServer) }
        'stop' { Stop-TesServer; Write-Host 'Server stopped.' }
        'status' {
            $status = Get-TesStatus
            if ($Json) { $status | ConvertTo-Json -Depth 4 } else { Show-Status $status }
        }
        'logs' { Get-TesLog -Lines $Lines }
        'network' { Enable-TesNetworkPath; Write-Host 'Network path repaired.' }
        'autostart' {
            switch ($Value) {
                'on' { Enable-TesAutostart; Write-Host 'The server will start when you sign in.' }
                'off' { Disable-TesAutostart; Write-Host 'Autostart is off.' }
                default { throw "Use 'autostart on' or 'autostart off'." }
            }
        }
        'uninstall' {
            $result = Uninstall-TesServer -Confirm:(-not $Yes)
            if ($result) {
                Write-Host 'TAK Easy Server was removed.'
                if ($result.WslConfigNote) { Write-Host $result.WslConfigNote }
            }
        }
        default { Get-Help $PSCommandPath -Detailed }
    }
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
