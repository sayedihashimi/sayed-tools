# Copy this entry point to $PROFILE. Set SAYED_TOOLS_ROOT for a different checkout.
try {
    $toolsRoot = if ($env:SAYED_TOOLS_ROOT) { $env:SAYED_TOOLS_ROOT } elseif ($IsWindows) { 'C:\data\mycode\sayed-tools' } else { Join-Path $HOME 'data/mycode/sayed-tools' }
    if (-not $global:DropboxHome) {
        $global:DropboxHome = if ($IsWindows) { 'C:\data\Dropbox' } else {
            # The first folder that exists, or the first one listed.
            $dropboxFolders = @('data/Dropbox', 'Dropbox', 'Library/CloudStorage/Dropbox' | ForEach-Object { Join-Path $HOME $_ })
            @($dropboxFolders | Where-Object { Test-Path -LiteralPath $_ -PathType Container }) + $dropboxFolders | Select-Object -First 1
        }
    }
    if (-not $global:codehome) { $global:codehome = Split-Path $toolsRoot }
    $machineName = if ($env:COMPUTERNAME) { $env:COMPUTERNAME } else { [Environment]::MachineName }
    $machineEnvironment = Join-Path $global:DropboxHome "Personal/PcSettings/Powershell/$machineName/sayed-env.ps1"
    $defaultHomes = @{ DropboxHome = $global:DropboxHome; codehome = $global:codehome }
    if (Test-Path -LiteralPath $machineEnvironment -PathType Leaf) {
        try { . $machineEnvironment }
        catch { Write-Warning "Machine environment: $($_.Exception.Message)" -WarningAction Continue }
    }
    if (-not $IsWindows) {
        # A machine file written for Windows can set C:\ paths. Ignore those here.
        foreach ($name in $defaultHomes.Keys) {
            if ((Get-Variable $name -Scope Global -ValueOnly) -match '^[A-Za-z]:') { Set-Variable $name $defaultHomes[$name] -Scope Global }
        }
    }
    if (-not $env:SAYED_TOOLS_ROOT) { $toolsRoot = Join-Path $global:codehome 'sayed-tools' }
    Import-Module (Join-Path $toolsRoot 'powershell/Sayed.Profile/Sayed.Profile.psd1') -Global -DisableNameChecking -ErrorAction Stop
    $machineProfile = Join-Path $global:codehome 'machine-profile.ps1'
    if (Test-Path -LiteralPath $machineProfile -PathType Leaf) {
        try { . $machineProfile }
        catch { Write-Warning "Machine profile: $($_.Exception.Message)" -WarningAction Continue }
    }
    Initialize-SayedProfile
}
catch { Write-Warning "Profile bootstrap: $($_.Exception.Message)" -WarningAction Continue }
