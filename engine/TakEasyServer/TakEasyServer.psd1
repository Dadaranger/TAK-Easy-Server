@{
    RootModule        = 'TakEasyServer.psm1'
    ModuleVersion     = '0.4.0'
    GUID              = '6f3a2c1e-8b4d-4e7a-9c5f-2d1b0a9e8f71'
    Author            = 'TAK Easy Server contributors'
    Description       = 'Installs and runs OpenTAKServer in a private WSL environment on Windows.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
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
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            LicenseUri = 'https://github.com/Dadaranger/TAK-Easy-Server/blob/main/LICENSE'
            ProjectUri = 'https://github.com/Dadaranger/TAK-Easy-Server'
        }
    }
}
