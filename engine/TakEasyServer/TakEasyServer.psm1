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
$script:ResumeTaskName = 'TAK Easy Server setup'
$script:ServiceUser = 'ots'
$script:Services = @('postgresql', 'rabbitmq-server', 'nginx', 'mediamtx', 'opentakserver', 'cot_parser', 'eud_handler_ssl')
$script:CoreServices = @('postgresql', 'rabbitmq-server', 'nginx', 'opentakserver', 'eud_handler_ssl')

# TCP ports devices and browsers use:
#   80    redirects to HTTPS           443   web map and admin page (HTTPS)
#   8080  connection packages only     8443  Marti API (client certificates)
#   8446  certificate enrollment       8089  CoT over TLS (client certificates)
# Not 8088: OpenTAKServer's plain TCP listener has no authentication and is
# never started (security review F1).
$script:Ports = @(80, 443, 8080, 8089, 8443, 8446)

# Accounts trusted to write the files elevated code runs (F9, F10).
$script:TrustedSids = @(
    'S-1-5-18',      # SYSTEM
    'S-1-5-32-544',  # Administrators
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'  # TrustedInstaller
)

# ---------------------------------------------------------------------------
# Configuration and state

function Get-TesConfig {
    [CmdletBinding()]
    param()
    # Everything elevated code reads or runs lives in an admin-only folder
    # (security review F9). The WSL disk stays in the user's profile, because
    # WSL environments belong to one Windows user.
    $data = Join-Path $env:ProgramData 'TakEasyServer'
    $user = Join-Path $env:LOCALAPPDATA 'TakEasyServer'
    [pscustomobject]@{
        DistroName      = 'TakEasyServer'
        InstallDir      = $data
        DataDir         = $data
        UserDir         = $user
        DistroDir       = Join-Path $user 'distro'
        DownloadDir     = Join-Path $data 'downloads'
        LogDir          = Join-Path $data 'logs'
        StagingDir      = Join-Path $data 'linux'
        StatePath       = Join-Path $data 'state.json'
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
    if ($folder -eq (Get-TesConfig).DataDir) { Initialize-TesDataFolder }
    elseif (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Path -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Protected folders (security review F9, F10)

function Test-TesAdminOnlyWritable {
    <#
    .SYNOPSIS
        True when no account other than SYSTEM, Administrators and
        TrustedInstaller can change the item: write it, or (for a file)
        replace it in its folder, or delete, rename or re-permission it or any
        folder above it. Standard users may still create new items in
        ancestors such as C:\ and C:\ProgramData, which cannot affect it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    # WriteData 2, AppendData 4, DeleteChild 64, Delete 65536, WriteDAC 262144,
    # WriteOwner 524288, GENERIC_ALL, GENERIC_WRITE
    $full = [int64](2 -bor 4 -bor 64 -bor 65536 -bor 262144 -bor 524288 -bor 0x10000000 -bor 0x40000000)
    $ancestor = [int64](64 -bor 65536 -bor 262144 -bor 524288 -bor 0x10000000)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $chain = New-Object System.Collections.Generic.List[object]
    $chain.Add([pscustomobject]@{ Info = $item; Mask = $full })
    $folder = $(if ($item -is [IO.FileInfo]) { $item.Directory } else { $item.Parent })
    if ($item -is [IO.FileInfo] -and $folder) {
        $chain.Add([pscustomobject]@{ Info = $folder; Mask = $full })
        $folder = $folder.Parent
    }
    while ($folder) {
        $chain.Add([pscustomobject]@{ Info = $folder; Mask = $ancestor })
        $folder = $folder.Parent
    }
    foreach ($link in $chain) {
        $isRoot = -not ($link.Info -is [IO.FileInfo]) -and -not $link.Info.Parent
        $acl = Get-Acl -LiteralPath $link.Info.FullName
        if (-not $isRoot) {
            $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
            if ($script:TrustedSids -notcontains $owner) { return $false }
        }
        foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -ne 'Allow') { continue }
            if ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) { continue }
            if ($script:TrustedSids -contains $rule.IdentityReference.Value) { continue }
            if (([int64]$rule.FileSystemRights -band $link.Mask) -ne 0) { return $false }
        }
    }
    return $true
}

function Initialize-TesDataFolder {
    # Creates %ProgramData%\TakEasyServer owned by Administrators, writable
    # only by Administrators and SYSTEM, readable by users. Resetting the owner
    # also defeats a folder a standard user created there first.
    $config = Get-TesConfig
    $dir = $config.DataDir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (-not (Test-TesAdminOnlyWritable -Path $dir)) {
        Assert-TesAdministrator 'Preparing the TAK Easy Server folder'
        & icacls.exe $dir /setowner '*S-1-5-32-544' /T /C /Q | Out-Null
        & icacls.exe $dir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' /T /C /Q | Out-Null
        if (-not (Test-TesAdminOnlyWritable -Path $dir)) { throw "Could not protect $dir. Remove the folder and try again." }
    }
}

function Assert-TesProtectedPath {
    param([string]$Path, [string]$Purpose)
    if (-not (Test-TesAdminOnlyWritable -Path $Path)) {
        throw "$Purpose runs with administrator rights, so it needs '$Path' in a folder only administrators can change, such as Program Files. Install TAK Easy Server with its installer and try again."
    }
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
    # Mirrored mode needs Windows 11 22H2 or newer and a Hyper-V firewall that
    # can limit a rule to private networks (security review F2).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [int]$Build,
        [ValidateSet('Auto', 'Mirrored', 'PortProxy')] [string]$Requested = 'Auto',
        [bool]$HyperVProfiles = $true
    )
    $mirroredOk = ($Build -ge $script:MirroredMinBuild) -and $HyperVProfiles
    if ($Requested -eq 'Auto') {
        if ($mirroredOk) { return 'Mirrored' }
        return 'PortProxy'
    }
    if ($Requested -eq 'Mirrored' -and -not $mirroredOk) {
        throw "Mirrored networking needs Windows 11 22H2 (build $($script:MirroredMinBuild)) or newer with Hyper-V firewall profiles. Use PortProxy."
    }
    return $Requested
}

function Test-TesHyperVProfiles {
    $command = Get-Command New-NetFirewallHyperVRule -ErrorAction SilentlyContinue
    return [bool]($command -and $command.Parameters.ContainsKey('Profiles'))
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

function Test-TesMachineOutput {
    # The desktop app sets TES_MACHINE=1 and reads TES-* lines from stdout.
    return ($env:TES_MACHINE -eq '1')
}

function Write-TesStep {
    # One line per step of a long task.
    param([string]$Text)
    if (Test-TesMachineOutput) {
        [Console]::Out.WriteLine("TES-STEP $Text")
        [Console]::Out.Flush()
    }
    else { Write-Host "== $Text" -ForegroundColor Cyan }
}

function Write-TesLog {
    # Detail lines: shown under "Show details" in the app, verbose on the command line.
    param([string]$Text)
    if (Test-TesMachineOutput) {
        [Console]::Out.WriteLine("TES-LOG $Text")
        [Console]::Out.Flush()
    }
    else { Write-Verbose $Text }
}

function ConvertTo-TesWslPath {
    # C:\Users\Lei\Desktop -> /mnt/c/Users/Lei/Desktop
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    $match = [regex]::Match($Path, '^([A-Za-z]):[\\/]?(.*)$')
    if (-not $match.Success) { throw "Not a Windows drive path: $Path" }
    $rest = $match.Groups[2].Value.Replace('\', '/').TrimEnd('/')
    $result = '/mnt/' + $match.Groups[1].Value.ToLowerInvariant()
    if ($rest) { $result += '/' + $rest }
    return $result
}

function ConvertFrom-TesJsonLine {
    # Returns the object from the last 'TES-JSON {...}' line, or $null.
    [CmdletBinding()]
    param([AllowNull()] [AllowEmptyCollection()] [string[]]$Lines)
    $found = $null
    foreach ($line in @($Lines)) {
        if ($line -and $line.StartsWith('TES-JSON ')) { $found = $line.Substring(9) }
    }
    if (-not $found) { return $null }
    return ($found | ConvertFrom-Json)
}

function Test-TesUsername {
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Name)
    return [bool]($Name -cmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')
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
    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { return @() }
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
        [Parameter(Mandatory)] [string]$LogPath,
        [string]$InputText
    )
    $config = Get-TesConfig
    $logFolder = Split-Path -Parent $LogPath
    if ($logFolder -like "$($config.DataDir)*") { Initialize-TesDataFolder }
    if (-not (Test-Path -LiteralPath $logFolder)) { New-Item -ItemType Directory -Path $logFolder -Force | Out-Null }
    $wslArguments = @('-d', $config.DistroName, '-u', $User, '--cd', $config.StagingDir, '--', 'bash', "./$Script") + $Arguments
    $json = $null
    $previousEncoding = $OutputEncoding
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    # Text for the script's standard input (a passphrase): never on the command line.
    $stdin = $(if ($PSBoundParameters.ContainsKey('InputText')) { $InputText } else { '' })
    $stdin | & wsl.exe @wslArguments 2>&1 | ForEach-Object {
        $line = [string]$_
        Add-Content -LiteralPath $LogPath -Value $line
        if ($line -like 'TES-STEP-OK*') { }
        elseif ($line -like 'TES-STEP *') { Write-TesStep $line.Substring(9) }
        elseif ($line -like 'TES-JSON *') { $json = $line }
        else { Write-TesLog $line }
    }
    $code = $LASTEXITCODE
    $OutputEncoding = $previousEncoding
    $result = ConvertFrom-TesJsonLine -Lines @($json)
    if ($code -ne 0) {
        if ($result -and ($result.PSObject.Properties.Name -contains 'error')) { throw $result.error }
        throw "Step '$Script' failed (exit code $code). See the log: $LogPath"
    }
    return $result
}

function Copy-TesLinuxFiles {
    # Copies the linux scripts to a folder WSL can read, with Unix line endings.
    $config = Get-TesConfig
    Initialize-TesDataFolder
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
    Initialize-TesDataFolder
    New-Item -ItemType Directory -Path $config.DownloadDir -Force | Out-Null
    $target = Join-Path $config.DownloadDir $fileName

    # The pinned hash decides (security review F8); Ubuntu's own list is only
    # used when no hash is pinned.
    $expected = $null
    if ($script:Versions.ContainsKey('UbuntuRootfsSha256')) { $expected = $script:Versions.UbuntuRootfsSha256.ToLowerInvariant() }
    if (-not $expected) {
        $sums = (Invoke-WebRequest -Uri $sumsUrl -UseBasicParsing).Content
        if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
        $expected = Get-Sha256FromSums -SumsText $sums -FileName $fileName
    }
    if (-not $expected) { throw "No checksum is known for $fileName." }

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
        # The Hyper-V firewall rule applies to every network type unless told
        # otherwise; keep the server off Public networks (security review F2).
        New-NetFirewallHyperVRule -Name $script:FirewallRuleName -DisplayName 'TAK Easy Server' `
            -Direction Inbound -Action Allow -Protocol TCP -LocalPorts $script:Ports `
            -VMCreatorId $script:WslVmCreatorId -Profiles Private, Domain | Out-Null
        $rule = Get-NetFirewallHyperVRule -Name $script:FirewallRuleName
        if ([string]$rule.Profiles -match 'Any|Public') {
            Remove-NetFirewallHyperVRule -Name $script:FirewallRuleName
            throw 'Windows did not limit the firewall rule to private networks.'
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
    Copy-TesLinuxFiles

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
            # One call for all services: systemctl prints one state per line, in order.
            $states = @(Invoke-TesWsl -User 'root' -Command (@('systemctl', 'is-active') + $script:Services) -AllowFailure)
            for ($i = 0; $i -lt $script:Services.Count; $i++) {
                $services[$script:Services[$i]] = $(if ($i -lt $states.Count) { ([string]$states[$i]).Trim() } else { 'unknown' })
            }
            # cot_parser restarts once while RabbitMQ settles, so it does not decide Running.
            $running = -not ($script:CoreServices | Where-Object { $services[$_] -ne 'active' })
            $versions = (Invoke-TesWsl -Command @('cat', "/home/$($script:ServiceUser)/ots/tes-installed.txt") -AllowFailure) -join '; '
        }
    }

    $addresses = @(Get-TesLanAddresses)
    $saved = Get-TesStateValue -State $state -Name 'Address'
    [pscustomobject]@{
        Installed      = $installed
        Running        = [bool]$running
        PendingInstall = [bool](Get-TesStateValue -State $state -Name 'PendingInstall')
        NetworkMode    = Get-TesStateValue -State $state -Name 'NetworkMode'
        ServerName     = $(if (Get-TesStateValue -State $state -Name 'ServerName') { $state.ServerName } else { 'TAK Easy Server' })
        Address        = Select-TesPrimaryAddress -Saved $saved -Available $addresses
        SavedAddress   = $saved
        AddressChanged = Test-TesAddressChanged -Saved $saved -Available $addresses
        Addresses      = $addresses
        AdminPasswordSet = [bool](Get-TesStateValue -State $state -Name 'AdminPasswordSet')
        Autostart      = [bool](Get-TesStateValue -State $state -Name 'Autostart')
        Services       = [pscustomobject]$services
        Versions       = $versions
        Distro         = $config.DistroName
    }
}

function Get-TesStateValue {
    # Reads one value from the state object without tripping strict mode.
    param($State, [string]$Name)
    if ($null -eq $State) { return $null }
    if ($State.PSObject.Properties.Name -contains $Name) { return $State.$Name }
    return $null
}

function Select-TesPrimaryAddress {
    # The address devices should use: the saved one while it is still on this
    # PC, otherwise the first real network address.
    [CmdletBinding()]
    param(
        [AllowNull()] [AllowEmptyString()] [string]$Saved,
        [AllowNull()] [AllowEmptyCollection()] [string[]]$Available
    )
    $list = @($Available | Where-Object { $_ })
    if ($Saved -and ($list -contains $Saved)) { return $Saved }
    if ($list.Count -gt 0) { return $list[0] }
    return $null
}

function Test-TesAddressChanged {
    # True when devices were set up for an address this PC no longer has.
    [CmdletBinding()]
    param(
        [AllowNull()] [AllowEmptyString()] [string]$Saved,
        [AllowNull()] [AllowEmptyCollection()] [string[]]$Available
    )
    if (-not $Saved) { return $false }
    return -not (@($Available) -contains $Saved)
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
    Assert-TesProtectedPath -Path $command -Purpose 'Start with Windows'
    Assert-TesProtectedPath -Path (Join-Path $script:ModuleRoot 'TakEasyServer.psm1') -Purpose 'Start with Windows'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$command`" start"
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    # Highest: port forwarding is refreshed at start, which needs administrator rights.
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $script:AutostartTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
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
    $mode = Select-TesNetworkMode -Build (Get-TesWindowsBuild) -Requested $NetworkMode -HyperVProfiles (Test-TesHyperVProfiles)

    if (-not (Test-TesWslInstalled)) {
        Write-TesStep 'Installing WSL'
        & wsl.exe --install --no-distribution
        if ($LASTEXITCODE -ne 0) { throw 'WSL could not be installed.' }
        Save-TesState @{ PendingInstall = $true; NetworkMode = $mode }
        return [pscustomobject]@{ RestartRequired = $true; Message = 'Restart Windows, then run setup again to continue.' }
    }
    Write-TesStep 'Updating WSL'
    & wsl.exe --update *> $null

    Initialize-TesDataFolder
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
        Save-TesState @{ AdminPasswordSet = $false }
    }

    Copy-TesLinuxFiles
    Write-TesStep 'Preparing the server environment'
    Invoke-TesWslScript -Script 'setup-root.sh' -Arguments @($script:ServiceUser) -User 'root' -LogPath $log
    & wsl.exe --terminate $config.DistroName *> $null

    $keeper = Start-Process -FilePath 'wsl.exe' -WindowStyle Hidden -PassThru `
        -ArgumentList @('-d', $config.DistroName, '-u', 'root', '--', 'sleep', 'infinity')
    Save-TesState @{ KeeperPid = $keeper.Id; NetworkMode = $mode; PendingInstall = $true }

    Invoke-TesWslScript -Script 'provision.sh' -LogPath $log -Arguments @(
        $script:Versions.OpenTAKServer, $script:Versions.WebUI, $script:Versions.MediaMTX,
        $script:Versions.WebUISha256, $script:Versions.MediaMTXSha256)

    Write-TesStep 'Opening the network path'
    Enable-TesNetworkPath -Mode $mode

    $primary = Select-TesPrimaryAddress -Saved (Get-TesStateValue -State (Read-TesState) -Name 'Address') -Available @(Get-TesLanAddresses)
    Save-TesState @{
        PendingInstall = $false
        InstalledAt    = (Get-Date).ToString('o')
        Versions       = $script:Versions
        Address        = $primary
    }
    Unregister-TesResume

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
    Unregister-TesResume
    Stop-TesServer
    if (Test-TesInstalled) { & wsl.exe --unregister $config.DistroName *> $null }
    Disable-TesNetworkPath

    if (Test-Path -LiteralPath $config.DataDir) {
        Get-ChildItem -LiteralPath $config.DataDir | Where-Object {
            -not ($KeepDownloads -and $_.FullName -eq $config.DownloadDir)
        } | Remove-Item -Recurse -Force
        if (-not $KeepDownloads) { Remove-Item -LiteralPath $config.DataDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if (Test-Path -LiteralPath $config.UserDir) { Remove-Item -LiteralPath $config.UserDir -Recurse -Force -ErrorAction SilentlyContinue }

    $backup = Join-Path $env:USERPROFILE '.wslconfig.takeasyserver-backup'
    [pscustomobject]@{
        Removed           = $true
        WslConfigNote     = $(if (Test-Path -LiteralPath $backup) { "Your earlier WSL settings are saved at $backup." } else { $null })
    }
}

# ---------------------------------------------------------------------------
# Settings, users and devices

function Set-TesSettings {
    <#
    .SYNOPSIS
        Saves the server name and the address devices should use.
    #>
    [CmdletBinding()]
    param([string]$ServerName, [string]$Address)
    $values = @{}
    if ($PSBoundParameters.ContainsKey('ServerName')) {
        $name = $ServerName.Trim()
        if (-not $name) { throw 'The server name cannot be empty.' }
        if ($name.Length -gt 40) { throw 'Keep the server name to 40 characters or fewer.' }
        $values.ServerName = $name
    }
    if ($PSBoundParameters.ContainsKey('Address')) {
        if ($Address -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw "Not an IPv4 address: $Address" }
        $values.Address = $Address
    }
    if ($values.Count) { Save-TesState $values }
    return Get-TesStatus
}

function Get-TesAddressList {
    <#
    .SYNOPSIS
        The network connections devices could reach this PC on.
    #>
    [CmdletBinding()]
    param()
    $list = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    $keep = @(Select-TesLanAddress -Addresses $list)
    return @($list | Where-Object { $keep -contains $_.IPAddress } | ForEach-Object {
        $adapter = Get-NetAdapter -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue
        $connection = Get-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue
        [pscustomobject]@{
            Address     = $_.IPAddress
            Interface   = $_.InterfaceAlias
            Description = $(if ($adapter) { $adapter.InterfaceDescription } else { $null })
            Network     = $(if ($connection) { $connection.Name } else { $null })
            Category    = $(if ($connection) { [string]$connection.NetworkCategory } else { $null })
            Manual      = ([string]$_.PrefixOrigin -eq 'Manual')
        }
    })
}

function Invoke-TesAdmin {
    # Sends one request to tes_admin.py inside the server environment.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$Request)
    $config = Get-TesConfig
    if (-not (Test-TesInstalled)) { throw 'The server is not installed.' }
    if (-not (Test-Path -LiteralPath (Join-Path $config.StagingDir 'tes_admin.py'))) { Copy-TesLinuxFiles }
    $python = "/home/$($script:ServiceUser)/.opentakserver_venv/bin/python3"
    $json = $Request | ConvertTo-Json -Compress -Depth 5
    $previous = $OutputEncoding
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    try {
        $output = $json | & wsl.exe -d $config.DistroName -u $script:ServiceUser --cd $config.StagingDir -- $python tes_admin.py 2>&1
    }
    finally { $OutputEncoding = $previous }
    $lines = @($output | ForEach-Object { [string]$_ })
    $result = ConvertFrom-TesJsonLine -Lines $lines
    if (-not $result) { throw "The server did not answer. Is it running?`n$($lines -join "`n")" }
    if (-not $result.success) { throw $result.error }
    return $result
}

function Get-TesUser {
    [CmdletBinding()]
    param()
    return @((Invoke-TesAdmin @{ action = 'users' }).users)
}

function Add-TesUser {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingUsernameAndPasswordParams', '', Justification = 'The password goes to the server over standard input inside WSL; the app reads it from its own form.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Username,
        [Parameter(Mandatory)] [string]$Password,
        [switch]$Administrator
    )
    if (-not (Test-TesUsername $Username)) { throw 'Usernames use letters, numbers, dots, dashes or underscores, up to 64 characters.' }
    $needed = $(if ($Administrator) { 12 } else { 8 })
    if ($Password.Length -lt $needed) { throw "Passwords need at least $needed characters$(if ($Administrator) { ' for administrators' })." }
    Invoke-TesAdmin @{ action = 'add-user'; username = $Username; password = $Password; admin = [bool]$Administrator } | Out-Null
    return Get-TesUser
}

function Set-TesUserPassword {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingUsernameAndPasswordParams', '', Justification = 'The password goes to the server over standard input inside WSL; the app reads it from its own form.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Username,
        [Parameter(Mandatory)] [string]$Password
    )
    if ($Username -eq 'administrator' -and $Password.Length -lt 12) { throw 'The administrator password needs at least 12 characters.' }
    if ($Password.Length -lt 8) { throw 'Passwords need at least 8 characters.' }
    if ($Password -eq 'password') { throw 'Choose a password other than the default one.' }
    Invoke-TesAdmin @{ action = 'set-password'; username = $Username; password = $Password } | Out-Null
    if ($Username -eq 'administrator') { Save-TesState @{ AdminPasswordSet = $true } }
    return [pscustomobject]@{ Username = $Username; Changed = $true }
}

function Remove-TesUser {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Username)
    Invoke-TesAdmin @{ action = 'delete-user'; username = $Username } | Out-Null
    return Get-TesUser
}

function Get-TesDevice {
    [CmdletBinding()]
    param()
    return @((Invoke-TesAdmin @{ action = 'devices' }).devices)
}

function Format-TesItakQr {
    # The string iTAK reads from a QR code: name,address,port,protocol
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$ServerName,
        [Parameter(Mandatory)] [string]$Address,
        [int]$Port = 8089
    )
    $name = ($ServerName -replace '[,\r\n]', ' ').Trim()
    return "$name,$Address,$Port,SSL"
}

function New-TesDevicePackage {
    <#
    .SYNOPSIS
        Makes a connection package for one user and returns what each kind of
        device needs: a download link for ATAK (shown as a QR code), the iTAK
        QR text, and the saved file for WinTAK.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Username,
        [string]$SaveTo
    )
    $status = Get-TesStatus
    if (-not $status.Address) { throw 'This PC has no network address devices can reach. Connect it to Wi-Fi or Ethernet.' }
    $request = @{ action = 'package'; username = $Username; host = $status.Address; serverName = $status.ServerName }
    if ($SaveTo) {
        if (-not (Test-Path -LiteralPath $SaveTo)) { New-Item -ItemType Directory -Path $SaveTo -Force | Out-Null }
        $request.copyTo = ConvertTo-TesWslPath -Path (Resolve-Path -LiteralPath $SaveTo).ProviderPath
    }
    $result = Invoke-TesAdmin $request
    if (-not $status.SavedAddress) { Save-TesState @{ Address = $status.Address } }
    [pscustomobject]@{
        Username  = $Username
        Address   = $status.Address
        ServerName = $status.ServerName
        AtakUrl   = "http://$($status.Address):8080$($result.urlPath)"
        ItakQr    = Format-TesItakQr -ServerName $status.ServerName -Address $status.Address -Port $result.sslPort
        FileName  = $result.fileName
        CaFingerprint  = $result.caFingerprint
        ExpiresMinutes = $result.expiresMinutes
        SavedPath = $(if ($SaveTo) { Join-Path $SaveTo $result.fileName } else { $null })
    }
}

function Get-TesCaFingerprint {
    <#
    .SYNOPSIS
        SHA-256 fingerprint of the server's certificate authority, for people
        to compare with what a device or browser shows (F5, F14).
    #>
    [CmdletBinding()]
    param()
    return [pscustomobject]@{ Fingerprint = (Invoke-TesAdmin @{ action = 'ca-info' }).fingerprint }
}

function Clear-TesDevicePackages {
    <#
    .SYNOPSIS
        Removes every connection package link, so old QR codes stop working.
    #>
    [CmdletBinding()]
    param()
    return Invoke-TesAdmin @{ action = 'clear-packages' }
}

function Repair-TesAddress {
    <#
    .SYNOPSIS
        After the PC's address changed: saves the new address, refreshes the
        network path and removes old connection packages. Devices then need a
        new package.
    #>
    [CmdletBinding()]
    param([string]$Address)
    $status = Get-TesStatus
    $new = $(if ($Address) { $Address } else { $status.Address })
    if (-not $new) { throw 'This PC has no network address devices can reach.' }
    Save-TesState @{ Address = $new }
    if (Test-TesAdministrator) { Enable-TesNetworkPath }
    if ($status.Running) { Clear-TesDevicePackages | Out-Null }
    return Get-TesStatus
}

# ---------------------------------------------------------------------------
# Backup, diagnostics, updates

function Backup-TesServer {
    <#
    .SYNOPSIS
        Saves an encrypted backup. The passphrase protects the CA key,
        password hashes and history inside it (security review F7).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'Passed to gpg inside WSL on standard input.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] [string]$Passphrase)
    if ($Passphrase.Length -lt 10) { throw 'The backup passphrase needs at least 10 characters.' }
    $config = Get-TesConfig
    if (-not (Test-TesInstalled)) { throw 'The server is not installed.' }
    if (-not (Get-TesKeeperProcess)) { throw 'Start the server before making a backup.' }
    Copy-TesLinuxFiles
    $full = [IO.Path]::GetFullPath($Path)
    $log = Join-Path $config.LogDir ("backup-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))
    Invoke-TesWslScript -Script 'backup.sh' -Arguments @((ConvertTo-TesWslPath -Path $full)) -LogPath $log -InputText $Passphrase | Out-Null
    [pscustomobject]@{ Path = $full; Bytes = (Get-Item -LiteralPath $full).Length }
}

function Restore-TesServer {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'Passed to gpg inside WSL on standard input.')]
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] [string]$Passphrase)
    $config = Get-TesConfig
    if (-not (Test-TesInstalled)) { throw 'The server is not installed.' }
    if (-not (Get-TesKeeperProcess)) { throw 'Start the server before restoring a backup.' }
    $full = (Resolve-Path -LiteralPath $Path).ProviderPath
    if (-not $PSCmdlet.ShouldProcess($full, 'Replace the server data with this backup')) { return }
    Copy-TesLinuxFiles
    $log = Join-Path $config.LogDir ("restore-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))
    Invoke-TesWslScript -Script 'restore.sh' -Arguments @((ConvertTo-TesWslPath -Path $full)) -LogPath $log -InputText $Passphrase | Out-Null
    return Get-TesStatus
}

function New-TesDiagnosticReport {
    <#
    .SYNOPSIS
        Saves a zip with logs and status to send when asking for help.
        It holds no passwords. The server log, which names users, callsigns
        and device addresses, is added only with -IncludeServerLog (F12).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path, [switch]$IncludeServerLog)
    $config = Get-TesConfig
    $work = Join-Path ([IO.Path]::GetTempPath()) ("tes-diag-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    try {
        $info = [ordered]@{
            Created  = (Get-Date).ToString('o')
            Windows  = [Environment]::OSVersion.VersionString
            Build    = Get-TesWindowsBuild
            Versions = $script:Versions
        }
        $info | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $work 'system.json') -Encoding UTF8
        try { Test-TesPrerequisites | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $work 'checks.json') -Encoding UTF8 } catch { $_ | Out-String | Set-Content (Join-Path $work 'checks-error.txt') }
        try { Get-TesStatus | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $work 'status.json') -Encoding UTF8 } catch { $_ | Out-String | Set-Content (Join-Path $work 'status-error.txt') }
        try { & wsl.exe --version 2>&1 | Out-String | Set-Content -LiteralPath (Join-Path $work 'wsl-version.txt') } catch { }
        try { & netsh.exe interface portproxy show v4tov4 2>&1 | Out-String | Set-Content -LiteralPath (Join-Path $work 'portproxy.txt') } catch { }
        if (Test-Path -LiteralPath $config.StatePath) { Copy-Item -LiteralPath $config.StatePath -Destination $work }
        if (Test-Path -LiteralPath $config.LogDir) { Copy-Item -LiteralPath $config.LogDir -Destination (Join-Path $work 'logs') -Recurse }
        if ($IncludeServerLog -and (Test-TesInstalled) -and (Get-TesKeeperProcess)) {
            try { Get-TesLog -Lines 500 | Set-Content -LiteralPath (Join-Path $work 'server.log') } catch { }
        }
        $full = [IO.Path]::GetFullPath($Path)
        if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Force }
        Compress-Archive -Path (Join-Path $work '*') -DestinationPath $full
        return [pscustomobject]@{ Path = $full }
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

function Compare-TesVersion {
    # 1 when Latest is newer than Current, 0 when equal, -1 when older.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Current, [Parameter(Mandatory)] [string]$Latest)
    $a = [version](($Current -replace '^v', '') -replace '[-+].*$', '')
    $b = [version](($Latest -replace '^v', '') -replace '[-+].*$', '')
    return $b.CompareTo($a)
}

function Get-TesUpdate {
    <#
    .SYNOPSIS
        Checks GitHub for a newer release of TAK Easy Server. Never installs anything.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$CurrentVersion)
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/Dadaranger/TAK-Easy-Server/releases/latest' `
        -Headers @{ 'User-Agent' = 'TAK-Easy-Server' } -UseBasicParsing
    $newer = (Compare-TesVersion -Current $CurrentVersion -Latest $release.tag_name) -gt 0
    [pscustomobject]@{
        Current         = $CurrentVersion
        Latest          = $release.tag_name
        UpdateAvailable = $newer
        Url             = $release.html_url
        Notes           = $release.body
    }
}

# ---------------------------------------------------------------------------
# Resume setup after a restart

function Register-TesResume {
    <#
    .SYNOPSIS
        Reopens the app once, with administrator rights, at the next sign-in.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Command, [string]$Arguments = '--resume')
    Assert-TesProtectedPath -Path $Command -Purpose 'Continuing setup after a restart'
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $action = New-ScheduledTaskAction -Execute $Command -Argument $Arguments
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $script:ResumeTaskName -Action $action -Trigger $trigger -Principal $principal `
        -Description 'Continues TAK Easy Server setup after the restart.' -Force | Out-Null
}

function Unregister-TesResume {
    [CmdletBinding()]
    param()
    Unregister-ScheduledTask -TaskName $script:ResumeTaskName -Confirm:$false -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function @(
    'Get-TesConfig', 'Read-TesState', 'Save-TesState',
    'ConvertFrom-WslList', 'Select-TesNetworkMode', 'Update-WslConfigText',
    'Get-Sha256FromSums', 'Select-TesLanAddress', 'ConvertTo-TesUnixText',
    'ConvertTo-TesWslPath', 'ConvertFrom-TesJsonLine', 'Test-TesUsername',
    'Select-TesPrimaryAddress', 'Test-TesAddressChanged', 'Format-TesItakQr', 'Compare-TesVersion',
    'Test-TesPrerequisites', 'Test-TesInstalled', 'Test-TesAdministrator',
    'Get-TesLanAddresses', 'Get-TesAddressList', 'Enable-TesNetworkPath', 'Disable-TesNetworkPath',
    'Start-TesServer', 'Stop-TesServer', 'Get-TesStatus', 'Get-TesLog',
    'Enable-TesAutostart', 'Disable-TesAutostart',
    'Install-TesServer', 'Uninstall-TesServer',
    'Set-TesSettings', 'Get-TesUser', 'Add-TesUser', 'Set-TesUserPassword', 'Remove-TesUser', 'Get-TesDevice',
    'New-TesDevicePackage', 'Clear-TesDevicePackages', 'Repair-TesAddress',
    'Backup-TesServer', 'Restore-TesServer', 'New-TesDiagnosticReport', 'Get-TesUpdate', 'Get-TesCaFingerprint', 'Test-TesAdminOnlyWritable',
    'Register-TesResume', 'Unregister-TesResume'
)
