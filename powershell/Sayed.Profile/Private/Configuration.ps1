function Get-SayedDropboxHome {
    if ($script:Settings) { return $script:Settings.DropboxHome }
    if ($global:DropboxHome) { return $global:DropboxHome }
    if ($IsWindows) { return 'C:\data\Dropbox' }
    # The first folder that exists, or the first one listed.
    $folders = @('data/Dropbox', 'Dropbox', 'Library/CloudStorage/Dropbox' | ForEach-Object { Join-Path $HOME $_ })
    @($folders | Where-Object { Test-Path -LiteralPath $_ -PathType Container }) + $folders | Select-Object -First 1
}

function Get-SayedProfileConfiguration {
    param([hashtable]$Overrides = @{}, [string]$ConfigurationPath)
    $settings = Import-PowerShellDataFile (Join-Path $script:ModuleRoot 'profile.defaults.psd1')
    $settings.CodeHome = Split-Path (Split-Path (Split-Path $script:ModuleRoot))
    if ($global:codehome) { $settings.CodeHome = $global:codehome }
    $settings.DropboxHome = if ($global:DropboxHome) { $global:DropboxHome } else { Get-SayedDropboxHome }
    $settings.Interactive = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected -and $Host.UI.SupportsVirtualTerminal
    if (-not $ConfigurationPath) { $ConfigurationPath = Join-Path $script:ModuleRoot 'profile.local.psd1' }
    if (Test-Path -LiteralPath $ConfigurationPath -PathType Leaf) {
        $local = Import-PowerShellDataFile -LiteralPath $ConfigurationPath -ErrorAction Stop
        foreach ($key in $local.Keys) {
            if (-not $settings.ContainsKey($key)) { throw "Unknown profile setting '$key'." }
            $settings[$key] = $local[$key]
        }
    }
    foreach ($key in $Overrides.Keys) {
        if (-not $settings.ContainsKey($key)) { throw "Unknown profile setting '$key'." }
        $settings[$key] = $Overrides[$key]
    }
    if ($settings.PredictionViewStyle -notin @('InlineView', 'ListView')) { throw 'Invalid PredictionViewStyle.' }
    if ($settings.PredictionSource -notin @('None', 'History', 'Plugin', 'HistoryAndPlugin')) { throw 'Invalid PredictionSource.' }
    return $settings
}
