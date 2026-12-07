# TAK Easy Server install engine.
#
# Installs and runs OpenTAKServer in a private WSL environment on Windows,
# and opens a path to it from the local network. The setup wizard and the
# control panel call these functions; tes.ps1 exposes them on the command line.
#
# Keep this file ASCII: Windows PowerShell 5.1 reads BOM-less files as ANSI.

Set-StrictMode -Version Latest

$script:ModuleRoot = $PSScriptRoot
$script:LinuxRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'linux'
$script:Versions = Import-PowerShellDataFile -Path (Join-Path $PSScriptRoot 'versions.psd1')

$script:WslVmCreatorId = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
$script:MirroredMinBuild = 22621
$script:WslMinBuild = 19041
$script:FirewallRuleName = 'TakEasyServer'
$script:AutostartTaskName = 'TAK Easy Server'
$script:ServiceUser = 'ots'
$script:Services = @('postgresql', 'rabbitmq-server', 'nginx', 'mediamtx', 'opentakserver', 'cot_parser', 'eud_handler', 'eud_handler_ssl')

# TCP ports devices and browsers use:
#   80, 443, 8080  web interface        8443  Marti API (client certificates)
#   8446  certificate enrollment        8088  CoT over TCP     8089  CoT over TLS
$script:Ports = @(80, 443, 8080, 8088, 8089, 8443, 8446)

# ---------------------------------------------------------------------------
# Configuration and state

function Get-TesConfig {
    [CmdletBinding()]
    param()
    $root = Join-Path $env:LOCALAPPDATA 'TakEasyServer'
    [pscustomobject]@{
        DistroName      = 'TakEasyServer'
        InstallDir      = $root
        DistroDir       = Join-Path $root 'distro'
        DownloadDir     = Join-Path $root 'downloads'
        LogDir          = Join-Path $root 'logs'
        StagingDir      = Join-Path $root 'linux'
        StatePath       = Join-Path $root 'state.json'
        ServiceUser     = $script:ServiceUser
        Ports           = $script:Ports
        Versions        = $script:Versions
    }
}

function Read-TesState {
    [CmdletBinding()]
    param([string]$Path = (Get-TesConfig).StatePath)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json)
}

function Save-TesState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [hashtable]$Values,
        [string]$Path = (Get-TesConfig).StatePath
    )
    $state = [ordered]@{}
    $existing = Read-TesState -Path $Path
    if ($existing) {
        foreach ($property in $existing.PSObject.Properties) { $state[$property.Name] = $property.Value }
    }
    foreach ($key in $Values.Keys) { $state[$key] = $Values[$key] }
    $folder = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Path -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Pure helpers (no side effects; covered by tests)

function ConvertFrom-WslList {
    # wsl.exe --list prints UTF-16; read as text it can carry NUL characters.
    [CmdletBinding()]
    param([AllowNull()] [AllowEmptyCollection()] [string[]]$Lines)
    if (-not $Lines) { return @() }
    return @($Lines | ForEach-Object { ($_ -replace "`0", '').Trim() } | Where-Object { $_ })
}

function Select-TesNetworkMode {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [int]$Build,
        [ValidateSet('Auto', 'Mirrored', 'PortProxy')] [string]$Requested = 'Auto'
    )
    if ($Requested -eq 'Auto') {
        if ($Build -ge $script:MirroredMinBuild) { return 'Mirrored' }
        return 'PortProxy'
    }
    if ($Requested -eq 'Mirrored' -and $Build -lt $script:MirroredMinBuild) {
        throw "Mirrored networking needs Windows 11 22H2 (build $($script:MirroredMinBuild)) or newer. Use PortProxy."
    }
    return $Requested
}

function Update-WslConfigText {
    # Returns .wslconfig text with networkingMode=mirrored under [wsl2].
    # Throws if the file already sets a different networking mode.
    [CmdletBinding()]
    param([AllowNull()] [AllowEmptyString()] [string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $setting = [regex]::Match($Text, '(?im)^[ \t]*networkingMode[ \t]*=[ \t]*([^\s#;]+)')
    if ($setting.Success) {
        if ($setting.Groups[1].Value -ieq 'mirrored') { return $Text }
        throw ".wslconfig already sets networkingMode=$($setting.Groups[1].Value)."
    }
    $section = [regex]::Match($Text, '(?im)^[ \t]*\[wsl2\][ \t]*(?=\r?$)')
    if ($section.Success) {
        $insertAt = $section.Index + $section.Length
        return $Text.Substring(0, $insertAt) + "`r`nnetworkingMode=mirrored" + $Text.Substring($insertAt)
    }
    $prefix = $Text
    if ($prefix -and -not $prefix.EndsWith("`n")) { $prefix += "`r`n" }
    if ($prefix) { $prefix += "`r`n" }
    return $prefix + "[wsl2]`r`nnetworkingMode=mirrored`r`n"
}

function Get-Sha256FromSums {
    # Reads the hash for one file from an Ubuntu SHA256SUMS listing.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$SumsText,
        [Parameter(Mandatory)] [string]$FileName
    )
    foreach ($line in ($SumsText -split "`r?`n")) {
        $match = [regex]::Match($line, '^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$')
        if ($match.Success -and $match.Groups[2].Value -eq $FileName) { return $match.Groups[1].Value.ToLowerInvariant() }
    }
    return $null
}

function Select-TesLanAddress {
    # Picks addresses other devices could use: IPv4, from DHCP or set by hand,
    # not link-local, not a virtual switch.
    [CmdletBinding()]
    param([AllowNull()] [AllowEmptyCollection()] [object[]]$Addresses)
    if (-not $Addresses) { return @() }
    return @($Addresses |
        Where-Object {
            $_.IPAddress -match '^\d+\.\d+\.\d+\.\d+$' -and
            $_.IPAddress -notlike '127.*' -and
            $_.IPAddress -notlike '169.254.*' -and
            ([string]$_.PrefixOrigin) -in @('Dhcp', 'Manual') -and
            $_.InterfaceAlias -notlike 'vEthernet*' -and
            $_.InterfaceAlias -notlike '*WSL*'
        } |
        ForEach-Object { $_.IPAddress } |
        Select-Object -Unique)
}

function ConvertTo-TesUnixText {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Text)
    return $Text.Replace("`r`n", "`n")
}

# ---------------------------------------------------------------------------
# Low-level helpers

function Write-TesStep {
    # One line per step. The wizard reads lines starting with 'TES-STEP'.
    param([string]$Text)
    Write-Information "TES-STEP $Text" -InformationAction Continue
}

function Test-TesAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-TesAdministrator {
    param([string]$Action)
    if (-not (Test-TesAdministrator)) {
        throw "$Action needs administrator rights. Run PowerShell as administrator."
    }
}

function Get-TesWindowsBuild {
    return [Environment]::OSVersion.Version.Build
}

function Test-TesWslInstalled {
    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { return $false }
    $previous = $env:WSL_UTF8
    $env:WSL_UTF8 = '1'
    try {
        & wsl.exe --status *> $null
        return ($LASTEXITCODE -eq 0)
    }
    finally { $env:WSL_UTF8 = $previous }
}

function Get-TesDistroNames {
    $previous = $env:WSL_UTF8
    $env:WSL_UTF8 = '1'
    try {
        $raw = & wsl.exe --list --quiet 2>$null
        if ($LASTEXITCODE -ne 0) { return @() }
        return ConvertFrom-WslList -Lines $raw
    }
    finally { $env:WSL_UTF8 = $previous }
}

function Test-TesInstalled {
    $config = Get-TesConfig
    return ((Get-TesDistroNames) -contains $config.DistroName)
}

function Invoke-TesWsl {
    # Runs a command in the server environment and returns its output lines.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string[]]$Command,
        [string]$User = $script:ServiceUser,
        [string]$WorkingDirectory,
        [switch]$AllowFailure
    )
    $config = Get-TesConfig
    $arguments = @('-d', $config.DistroName, '-u', $User)
    if ($WorkingDirectory) { $arguments += @('--cd', $WorkingDirectory) }
    $arguments += '--'
    $arguments += $Command
    $output = & wsl.exe @arguments 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "Command failed in the server environment (exit code $code): $($Command -join ' ')`n$($output -join "`n")"
    }
    return @($output | ForEach-Object { [string]$_ })
}

function Invoke-TesWslScript {
    # Runs a script from the staged linux folder, streaming its output to a log.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Script,
        [string[]]$Arguments = @(),
        [string]$User = $script:ServiceUser,
        [Parameter(Mandatory)] [string]$LogPath
    )
    $config = Get-TesConfig
    $wslArguments = @('-d', $config.DistroName, '-u', $User, '--cd', $config.StagingDir, '--', 'bash', "./$Script") + $Arguments
    & wsl.exe @wslArguments 2>&1 | ForEach-Object {
        $line = [string]$_
        Add-Content -LiteralPath $LogPath -Value $line
        if ($line -like 'TES-STEP *') { Write-TesStep $line.Substring(9) }
        else { Write-Verbose $line }
    }
    if ($LASTEXITCODE -ne 0) {
        throw "Step '$Script' failed (exit code $LASTEXITCODE). See the log: $LogPath"
    }
}

function Copy-TesLinuxFiles {
    # Copies the linux scripts to a folder WSL can read, with Unix line endings.
    $config = Get-TesConfig
    if (Test-Path -LiteralPath $config.StagingDir) { Remove-Item -LiteralPath $config.StagingDir -Recurse -Force }
    New-Item -ItemType Directory -Path $config.StagingDir -Force | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    Get-ChildItem -LiteralPath $script:LinuxRoot -Recurse -File | ForEach-Object {
        $relative = $_.FullName.Substring($script:LinuxRoot.Length).TrimStart('\', '/')
        $target = Join-Path $config.StagingDir $relative
        $folder = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        $text = [IO.File]::ReadAllText($_.FullName)
        [IO.File]::WriteAllText($target, (ConvertTo-TesUnixText -Text $text), $utf8)
    }
}

function Get-TesUbuntuImage {
    # Downloads the Ubuntu WSL image once and checks it against Ubuntu's published hash.
    $config = Get-TesConfig
    $url = $script:Versions.UbuntuRootfsUrl
    $fileName = Split-Path -Leaf $url
    $sumsUrl = $url.Substring(0, $url.LastIndexOf('/')) + '/SHA256SUMS'
    New-Item -ItemType Directory -Path $config.DownloadDir -Force | Out-Null
    $target = Join-Path $config.DownloadDir $fileName

    $sums = (Invoke-WebRequest -Uri $sumsUrl -UseBasicParsing).Content
    if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
    $expected = Get-Sha256FromSums -SumsText $sums -FileName $fileName
    if (-not $expected) { throw "Ubuntu's checksum list has no entry for $fileName." }

    if (Test-Path -LiteralPath $target) {
        if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() -eq $expected) { return $target }
        Remove-Item -LiteralPath $target -Force
    }
    Write-TesStep 'Downloading Ubuntu (about 350 MB)'
    & curl.exe --location --fail --silent --show-error --output $target $url
    if ($LASTEXITCODE -ne 0) { throw 'The Ubuntu download failed. Check the internet connection and try again.' }
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) {
        Remove-Item -LiteralPath $target -Force
        throw 'The Ubuntu download was damaged (checksum mismatch). Try again.'
    }
    return $target
}

# ---------------------------------------------------------------------------
# Checks

function New-TesCheck {
    param([string]$Name, [bool]$Passed, [string]$Detail, [string]$Fix = '', [bool]$Blocking = $true)
    [pscustomobject]@{ Name = $Name; Passed = $Passed; Detail = $Detail; Fix = $Fix; Blocking = $Blocking }
}

function Test-TesPrerequisites {
    <#
    .SYNOPSIS
        Checks whether this PC can run the server. Returns one object per check.
    #>
    [CmdletBinding()]
    param()
    $config = Get-TesConfig
    $checks = New-Object System.Collections.Generic.List[object]

    $build = Get-TesWindowsBuild
    $checks.Add((New-TesCheck 'Windows version' ($build -ge $script:WslMinBuild) "Build $build" 'Update Windows to Windows 10 version 2004 or newer, or Windows 11.'))

    $is64 = [Environment]::Is64BitOperatingSystem -and $env:PROCESSOR_ARCHITECTURE -eq 'AMD64'
    $checks.Add((New-TesCheck '64-bit Intel or AMD processor' $is64 $env:PROCESSOR_ARCHITECTURE 'TAK Easy Server needs a 64-bit Intel or AMD PC.'))

    $virtualization = $false
    try {
        $computer = Get-CimInstance -ClassName Win32_ComputerSystem
        $processor = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
        $virtualization = [bool]($computer.HypervisorPresent -or $processor.VirtualizationFirmwareEnabled)
    }
    catch { $virtualization = $false }
    $checks.Add((New-TesCheck 'Virtualization' $virtualization $(if ($virtualization) { 'Available' } else { 'Turned off' }) 'Turn on virtualization (Intel VT-x or AMD-V) in the PC''s firmware settings, then restart.'))

    $memoryGb = 0
    try { $memoryGb = [math]::Round((Get-CimInstance -ClassName Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1) } catch { }
    $checks.Add((New-TesCheck 'Memory' ($memoryGb -ge 4) "$memoryGb GB" 'The server needs at least 4 GB of memory; 8 GB is better.'))

    $drive = Split-Path -Qualifier $config.InstallDir
    $freeGb = 0
    try { $freeGb = [math]::Round((Get-PSDrive -Name $drive.TrimEnd(':')).Free / 1GB, 1) } catch { }
    $checks.Add((New-TesCheck 'Free disk space' ($freeGb -ge 8) "$freeGb GB free on $drive" 'Free up at least 8 GB on the system drive.'))

    $wsl = Test-TesWslInstalled
    $checks.Add((New-TesCheck 'WSL' $wsl $(if ($wsl) { 'Installed' } else { 'Not installed' }) 'Setup will install it. This needs one restart.' $false))

    $admin = Test-TesAdministrator
    $checks.Add((New-TesCheck 'Administrator rights' $admin $(if ($admin) { 'Yes' } else { 'No' }) 'Run as administrator.' $false))

    return $checks.ToArray()
}

# ---------------------------------------------------------------------------
# Network path

function Get-TesLanAddresses {
    [CmdletBinding()]
    param()
    return Select-TesLanAddress -Addresses @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue)
}

function Disable-TesNetworkPath {
    [CmdletBinding()]
    param()
    Assert-TesAdministrator 'Changing the network path'
    foreach ($port in $script:Ports) {
        & netsh.exe interface portproxy delete v4tov4 listenport=$port listenaddress=0.0.0.0 *> $null
    }
    Get-NetFirewallRule -Name "$($script:FirewallRuleName)*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    if (Get-Command Get-NetFirewallHyperVRule -ErrorAction SilentlyContinue) {
        Get-NetFirewallHyperVRule -Name "$($script:FirewallRuleName)*" -ErrorAction SilentlyContinue | Remove-NetFirewallHyperVRule
    }
}

function Enable-TesNetworkPath {
    <#
    .SYNOPSIS
        Opens the firewall and, in PortProxy mode, forwards the ports into WSL.
    #>
    [CmdletBinding()]
    param([ValidateSet('Mirrored', 'PortProxy')] [string]$Mode)
    Assert-TesAdministrator 'Changing the network path'
    if (-not $Mode) {
        $state = Read-TesState
        if (-not $state) { throw 'The server is not installed.' }
        $Mode = $state.NetworkMode
    }
    Disable-TesNetworkPath

    New-NetFirewallRule -Name $script:FirewallRuleName -DisplayName 'TAK Easy Server' `
        -Description 'Lets TAK devices on the local network reach TAK Easy Server.' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort $script:Ports `
        -Profile Private, Domain | Out-Null

    if ($Mode -eq 'Mirrored') {
        $path = Join-Path $env:USERPROFILE '.wslconfig'
        $text = ''
        if (Test-Path -LiteralPath $path) { $text = Get-Content -LiteralPath $path -Raw }
        $updated = Update-WslConfigText -Text $text
        if ($updated -ne $text) {
            $backup = "$path.takeasyserver-backup"
            if ((Test-Path -LiteralPath $path) -and -not (Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $path -Destination $backup }
            Set-Content -LiteralPath $path -Value $updated -NoNewline -Encoding ASCII
            Write-TesStep 'Restarting WSL to turn on mirrored networking'
            & wsl.exe --shutdown
        }
        if (Get-Command New-NetFirewallHyperVRule -ErrorAction SilentlyContinue) {
            New-NetFirewallHyperVRule -Name $script:FirewallRuleName -DisplayName 'TAK Easy Server' `
                -Direction Inbound -Action Allow -Protocol TCP -LocalPorts $script:Ports `
                -VMCreatorId $script:WslVmCreatorId | Out-Null
        }
    }
    else {
        $address = (Invoke-TesWsl -User 'root' -Command @('hostname', '-I') | Select-Object -First 1)
        $address = ([string]$address).Trim().Split(' ')[0]
        if ($address -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw "Could not read the server environment's address ('$address')." }
        foreach ($port in $script:Ports) {
            & netsh.exe interface portproxy add v4tov4 listenport=$port listenaddress=0.0.0.0 connectport=$port connectaddress=$address | Out-Null
        }
        Save-TesState @{ PortProxyAddress = $address }
    }
}

# ---------------------------------------------------------------------------
# Running the server

function Get-TesKeeperProcess {
    $state = Read-TesState
    if (-not $state -or -not ($state.PSObject.Properties.Name -contains 'KeeperPid') -or -not $state.KeeperPid) { return $null }
    $process = Get-Process -Id $state.KeeperPid -ErrorAction SilentlyContinue
    if ($process -and $process.ProcessName -eq 'wsl') { return $process }
    return $null
}

function Start-TesServer {
    <#
    .SYNOPSIS
        Starts the server and keeps its WSL environment running in the background.
    #>
    [CmdletBinding()]
    param([int]$TimeoutSeconds = 120)
    $config = Get-TesConfig
    if (-not (Test-TesInstalled)) { throw 'The server is not installed.' }

    # WSL stops an environment soon after its last process ends, so a hidden
    # process holds it open while the server should run.
    if (-not (Get-TesKeeperProcess)) {
        $keeper = Start-Process -FilePath 'wsl.exe' -WindowStyle Hidden -PassThru `
            -ArgumentList @('-d', $config.DistroName, '-u', 'root', '--', 'sleep', 'infinity')
        Save-TesState @{ KeeperPid = $keeper.Id }
    }

    Invoke-TesWsl -User 'root' -Command @('systemctl', 'is-system-running', '--wait') -AllowFailure | Out-Null
    Invoke-TesWsl -User 'root' -Command @('systemctl', 'start', 'opentakserver', 'nginx', 'mediamtx') | Out-Null

    $state = Read-TesState
    if ($state -and $state.NetworkMode -eq 'PortProxy' -and (Test-TesAdministrator)) {
        Enable-TesNetworkPath -Mode 'PortProxy'
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $status = Get-TesStatus
        if ($status.Running) { return $status }
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $deadline)
    return $status
}

function Stop-TesServer {
    [CmdletBinding()]
    param()
    $config = Get-TesConfig
    if (-not (Test-TesInstalled)) { return }
    $keeper = Get-TesKeeperProcess
    if ($keeper) { Stop-Process -Id $keeper.Id -Force -ErrorAction SilentlyContinue }
    Save-TesState @{ KeeperPid = $null }
    & wsl.exe --terminate $config.DistroName *> $null
}

function Get-TesStatus {
    <#
    .SYNOPSIS
        Reports whether the server is installed and running, and how to reach it.
    #>
    [CmdletBinding()]
    param()
    $config = Get-TesConfig
    $state = Read-TesState
    $installed = Test-TesInstalled
    $services = [ordered]@{}
    $versions = $null
    $running = $false

    if ($installed) {
        $running = $null -ne (Get-TesKeeperProcess)
        if ($running) {
            foreach ($service in $script:Services) {
                $services[$service] = ((Invoke-TesWsl -User 'root' -Command @('systemctl', 'is-active', $service) -AllowFailure) -join '').Trim()
            }
            $running = -not ($services.Values | Where-Object { $_ -ne 'active' })
            $versions = (Invoke-TesWsl -Command @('cat', "/home/$($script:ServiceUser)/ots/tes-installed.txt") -AllowFailure) -join '; '
        }
    }

    [pscustomobject]@{
        Installed   = $installed
        Running     = [bool]$running
        NetworkMode = $(if ($state) { $state.NetworkMode } else { $null })
        Addresses   = @(Get-TesLanAddresses)
        Services    = [pscustomobject]$services
        Versions    = $versions
        Distro      = $config.DistroName
    }
}

function Get-TesLog {
    [CmdletBinding()]
    param([int]$Lines = 100)
    if (-not (Test-TesInstalled)) { throw 'The server is not installed.' }
    return Invoke-TesWsl -Command @('tail', '-n', "$Lines", "/home/$($script:ServiceUser)/ots/logs/opentakserver.log") -AllowFailure
}

# ---------------------------------------------------------------------------
# Autostart

function Enable-TesAutostart {
    <#
    .SYNOPSIS
        Starts the server when this user signs in to Windows.
    #>
    [CmdletBinding()]
    param()
    $config = Get-TesConfig
    $command = Join-Path (Split-Path $script:ModuleRoot -Parent) 'tes.ps1'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$command`" start"
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $script:AutostartTaskName -Action $action -Trigger $trigger -Settings $settings `
        -Description "Starts TAK Easy Server ($($config.DistroName)) at sign-in." -Force | Out-Null
    Save-TesState @{ Autostart = $true }
}

function Disable-TesAutostart {
    [CmdletBinding()]
    param()
    Unregister-ScheduledTask -TaskName $script:AutostartTaskName -Confirm:$false -ErrorAction SilentlyContinue
    Save-TesState @{ Autostart = $false }
}

# ---------------------------------------------------------------------------
# Install and uninstall

function Install-TesServer {
    <#
    .SYNOPSIS
        Installs WSL if needed, creates the server environment, installs
        OpenTAKServer, opens the network path and starts the server.
    .OUTPUTS
        The server status, or an object with RestartRequired = $true when
        Windows must restart before setup can continue.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('Auto', 'Mirrored', 'PortProxy')] [string]$NetworkMode = 'Auto',
        [switch]$Reinstall
    )
    Assert-TesAdministrator 'Installing the server'
    $config = Get-TesConfig

    Write-TesStep 'Checking this PC'
    $failed = @(Test-TesPrerequisites | Where-Object { $_.Blocking -and -not $_.Passed })
    if ($failed) {
        throw ($failed | ForEach-Object { "$($_.Name): $($_.Detail). $($_.Fix)" }) -join "`n"
    }
    $mode = Select-TesNetworkMode -Build (Get-TesWindowsBuild) -Requested $NetworkMode

    if (-not (Test-TesWslInstalled)) {
        Write-TesStep 'Installing WSL'
        & wsl.exe --install --no-distribution
        if ($LASTEXITCODE -ne 0) { throw 'WSL could not be installed.' }
        Save-TesState @{ PendingInstall = $true; NetworkMode = $mode }
        return [pscustomobject]@{ RestartRequired = $true; Message = 'Restart Windows, then run setup again to continue.' }
    }
    Write-TesStep 'Updating WSL'
    & wsl.exe --update *> $null

    New-Item -ItemType Directory -Path $config.LogDir -Force | Out-Null
    $log = Join-Path $config.LogDir ("install-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))

    if ($Reinstall -and (Test-TesInstalled)) {
        Write-TesStep 'Removing the previous server environment'
        Stop-TesServer
        & wsl.exe --unregister $config.DistroName *> $null
    }

    if (-not (Test-TesInstalled)) {
        $image = Get-TesUbuntuImage
        Write-TesStep 'Creating the server environment'
        New-Item -ItemType Directory -Path $config.DistroDir -Force | Out-Null
        & wsl.exe --import $config.DistroName $config.DistroDir $image --version 2
        if ($LASTEXITCODE -ne 0) { throw 'WSL could not create the server environment.' }
    }

    Copy-TesLinuxFiles
    Write-TesStep 'Preparing the server environment'
    Invoke-TesWslScript -Script 'setup-root.sh' -Arguments @($script:ServiceUser) -User 'root' -LogPath $log
    & wsl.exe --terminate $config.DistroName *> $null

    $keeper = Start-Process -FilePath 'wsl.exe' -WindowStyle Hidden -PassThru `
        -ArgumentList @('-d', $config.DistroName, '-u', 'root', '--', 'sleep', 'infinity')
    Save-TesState @{ KeeperPid = $keeper.Id; NetworkMode = $mode; PendingInstall = $true }

    Invoke-TesWslScript -Script 'provision.sh' -LogPath $log -Arguments @(
        $script:Versions.OpenTAKServer, $script:Versions.WebUI, $script:Versions.MediaMTX)

    Write-TesStep 'Opening the network path'
    Enable-TesNetworkPath -Mode $mode

    Save-TesState @{
        PendingInstall = $false
        InstalledAt    = (Get-Date).ToString('o')
        Versions       = $script:Versions
    }

    Write-TesStep 'Starting the server'
    return Start-TesServer
}

function Uninstall-TesServer {
    <#
    .SYNOPSIS
        Removes the server environment, firewall rules, port forwarding,
        autostart task and downloaded files. Leaves WSL itself installed.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([switch]$KeepDownloads)
    Assert-TesAdministrator 'Uninstalling the server'
    $config = Get-TesConfig
    if (-not $PSCmdlet.ShouldProcess($config.DistroName, 'Remove the server and all its data')) { return }

    Disable-TesAutostart
    Stop-TesServer
    if (Test-TesInstalled) { & wsl.exe --unregister $config.DistroName *> $null }
    Disable-TesNetworkPath

    if (Test-Path -LiteralPath $config.InstallDir) {
        Get-ChildItem -LiteralPath $config.InstallDir | Where-Object {
            -not ($KeepDownloads -and $_.FullName -eq $config.DownloadDir)
        } | Remove-Item -Recurse -Force
    }

    $backup = Join-Path $env:USERPROFILE '.wslconfig.takeasyserver-backup'
    [pscustomobject]@{
        Removed           = $true
        WslConfigNote     = $(if (Test-Path -LiteralPath $backup) { "Your earlier WSL settings are saved at $backup." } else { $null })
    }
}

Export-ModuleMember -Function @(
    'Get-TesConfig', 'Read-TesState', 'Save-TesState',
    'ConvertFrom-WslList', 'Select-TesNetworkMode', 'Update-WslConfigText',
    'Get-Sha256FromSums', 'Select-TesLanAddress', 'ConvertTo-TesUnixText',
    'Test-TesPrerequisites', 'Test-TesInstalled', 'Test-TesAdministrator',
    'Get-TesLanAddresses', 'Enable-TesNetworkPath', 'Disable-TesNetworkPath',
    'Start-TesServer', 'Stop-TesServer', 'Get-TesStatus', 'Get-TesLog',
    'Enable-TesAutostart', 'Disable-TesAutostart',
    'Install-TesServer', 'Uninstall-TesServer'
)
