#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $manifestPath = Join-Path $repoRoot 'engine/TakEasyServer/TakEasyServer.psd1'
    Import-Module $manifestPath -Force
}

Describe 'Module' {
    It 'exports exactly the functions the manifest lists' {
        $manifest = Import-PowerShellDataFile -Path $manifestPath
        $exported = (Get-Module TakEasyServer).ExportedFunctions.Keys | Sort-Object
        $exported | Should -Be ($manifest.FunctionsToExport | Sort-Object)
    }

    It 'pins every version it installs' {
        $versions = (Get-TesConfig).Versions
        foreach ($key in 'OpenTAKServer', 'WebUI', 'MediaMTX', 'UbuntuRootfsUrl') {
            $versions[$key] | Should -Not -BeNullOrEmpty
        }
        $versions.OpenTAKServer | Should -Match '^\d+\.\d+\.\d+$'
        $versions.WebUI | Should -Match '^v\d+\.\d+\.\d+$'
        $versions.UbuntuRootfsUrl | Should -Match '^https://cloud-images\.ubuntu\.com/'
    }
}

Describe 'Source files' {
    It '<_> is ASCII so Windows PowerShell 5.1 reads it correctly' -ForEach @(
        'engine/TakEasyServer/TakEasyServer.psm1',
        'engine/TakEasyServer/TakEasyServer.psd1',
        'engine/TakEasyServer/versions.psd1',
        'engine/tes.ps1'
    ) {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $repoRoot $_))
        ($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'ConvertFrom-WslList' {
    It 'removes NUL characters and blank lines' {
        $lines = @("U`0b`0u`0n`0t`0u`0", '', "  TakEasyServer  ", "`0")
        ConvertFrom-WslList -Lines $lines | Should -Be @('Ubuntu', 'TakEasyServer')
    }

    It 'returns an empty list for no input' {
        @(ConvertFrom-WslList -Lines $null).Count | Should -Be 0
    }
}

Describe 'Select-TesNetworkMode' {
    It 'chooses Mirrored on Windows 11 22H2 and newer' {
        Select-TesNetworkMode -Build 22631 | Should -Be 'Mirrored'
    }

    It 'chooses PortProxy on Windows 10' {
        Select-TesNetworkMode -Build 19045 | Should -Be 'PortProxy'
    }

    It 'honours an explicit PortProxy request on Windows 11' {
        Select-TesNetworkMode -Build 26100 -Requested PortProxy | Should -Be 'PortProxy'
    }

    It 'refuses Mirrored on Windows 10' {
        { Select-TesNetworkMode -Build 19045 -Requested Mirrored } | Should -Throw '*22H2*'
    }
}

Describe 'Update-WslConfigText' {
    It 'creates a [wsl2] section in an empty file' {
        Update-WslConfigText -Text '' | Should -Be "[wsl2]`r`nnetworkingMode=mirrored`r`n"
    }

    It 'adds the setting under an existing [wsl2] section and keeps other settings' {
        $text = "[wsl2]`r`nmemory=8GB`r`n"
        $result = Update-WslConfigText -Text $text
        $result | Should -Be "[wsl2]`r`nnetworkingMode=mirrored`r`nmemory=8GB`r`n"
    }

    It 'handles files with Unix line endings' {
        $result = Update-WslConfigText -Text "[wsl2]`nmemory=8GB`n"
        $result | Should -Match '(?m)^networkingMode=mirrored'
        $result | Should -Match 'memory=8GB'
        $result | Should -Not -Match "`r`r"
    }

    It 'appends a [wsl2] section after other sections' {
        $result = Update-WslConfigText -Text "[experimental]`r`nautoMemoryReclaim=gradual"
        $result | Should -Be "[experimental]`r`nautoMemoryReclaim=gradual`r`n`r`n[wsl2]`r`nnetworkingMode=mirrored`r`n"
    }

    It 'leaves a file that is already mirrored unchanged' {
        $text = "[wsl2]`r`nnetworkingMode = Mirrored`r`n"
        Update-WslConfigText -Text $text | Should -BeExactly $text
    }

    It 'refuses to replace a different networking mode' {
        { Update-WslConfigText -Text "[wsl2]`r`nnetworkingMode=nat`r`n" } | Should -Throw '*networkingMode=nat*'
    }
}

Describe 'Get-Sha256FromSums' {
    BeforeAll {
        $hashA = 'a' * 64
        $hashB = 'B' * 64
        $sums = "$hashA *ubuntu-noble-wsl-amd64-wsl.rootfs.tar.gz`n$hashB  ubuntu-noble-wsl-arm64-wsl.rootfs.tar.gz`n"
    }

    It 'finds the hash for a file marked as binary' {
        Get-Sha256FromSums -SumsText $sums -FileName 'ubuntu-noble-wsl-amd64-wsl.rootfs.tar.gz' | Should -Be $hashA
    }

    It 'finds the hash for a file in text mode and lower-cases it' {
        Get-Sha256FromSums -SumsText $sums -FileName 'ubuntu-noble-wsl-arm64-wsl.rootfs.tar.gz' | Should -Be $hashB.ToLowerInvariant()
    }

    It 'returns nothing for a missing file' {
        Get-Sha256FromSums -SumsText $sums -FileName 'other.tar.gz' | Should -BeNullOrEmpty
    }
}

Describe 'Select-TesLanAddress' {
    It 'keeps real network addresses and drops virtual and link-local ones' {
        $addresses = @(
            [pscustomobject]@{ IPAddress = '192.168.1.20'; PrefixOrigin = 'Dhcp'; InterfaceAlias = 'Wi-Fi' },
            [pscustomobject]@{ IPAddress = '10.0.0.5'; PrefixOrigin = 'Manual'; InterfaceAlias = 'Ethernet' },
            [pscustomobject]@{ IPAddress = '172.20.16.1'; PrefixOrigin = 'Manual'; InterfaceAlias = 'vEthernet (WSL)' },
            [pscustomobject]@{ IPAddress = '169.254.3.4'; PrefixOrigin = 'WellKnown'; InterfaceAlias = 'Ethernet 2' },
            [pscustomobject]@{ IPAddress = '127.0.0.1'; PrefixOrigin = 'WellKnown'; InterfaceAlias = 'Loopback' }
        )
        Select-TesLanAddress -Addresses $addresses | Should -Be @('192.168.1.20', '10.0.0.5')
    }
}

Describe 'ConvertTo-TesUnixText' {
    It 'turns Windows line endings into Unix ones' {
        ConvertTo-TesUnixText -Text "a`r`nb`r`n" | Should -BeExactly "a`nb`n"
    }
}

Describe 'State file' {
    It 'merges new values into the saved state' {
        $path = Join-Path $TestDrive 'state.json'
        Save-TesState -Path $path -Values @{ NetworkMode = 'Mirrored'; KeeperPid = 42 }
        Save-TesState -Path $path -Values @{ KeeperPid = 7 }
        $state = Read-TesState -Path $path
        $state.NetworkMode | Should -Be 'Mirrored'
        $state.KeeperPid | Should -Be 7
    }

    It 'returns nothing when there is no state yet' {
        Read-TesState -Path (Join-Path $TestDrive 'missing.json') | Should -BeNullOrEmpty
    }
}
