[cmdletbinding()]
param(
    [Parameter(Position=0)]
    [bool]$initializeScript = $true,

    [Parameter(Position=1)]
    [string]$pcSettingsDirPath,

    [Parameter(Position=2)]
    [string]$pathToSettingsVhdxFile,

    [Parameter(Position=3)]
    [securestring]$settingsVhdxFilePassword,

    [Parameter(Position=4)]
    [string]$settingsVhdxDriveLetter = "X"
)

#region Global Variables
# Windows PowerShell 5.1 doesn't define $IsMacOS, so it's $false there.
$global:setupOnMac = [bool]$IsMacOS
if (-not $global:setupOnMac -and $env:OS -ne 'Windows_NT') {
    throw 'This script supports Windows and macOS only.'
}
$global:pcSettingsDirPath = $pcSettingsDirPath
$global:pathToSettingsVhdxFile = $pathToSettingsVhdxFile
[securestring]$global:settingsVhdxFilePassword = $settingsVhdxFilePassword
$global:settingsVhdxDriveLetter = $settingsVhdxDriveLetter
$global:tempdir = if ($global:setupOnMac) { Join-Path ([System.IO.Path]::GetTempPath()) 'machine-setup' } else { "C:\temp\machine-setup" }
$global:tempSettingsVhdxFile = (Join-Path $global:tempdir 'settings.vhdx')
$global:gitexepath = "C:\Program Files\Git\bin\git.exe"
$global:p4mergepath = "C:\Program Files\Perforce\p4merge.exe"
$global:ps7Exepath = "C:\Program Files\PowerShell\7\pwsh.exe"
$global:mountedVhdx = $false
$global:codehome = 'c:\data\mycode'
$global:setupTempRoot = $env:temp

if ($global:setupOnMac) {
    $global:setupTempRoot = [System.IO.Path]::GetTempPath()
    $global:gitexepath = 'git'
    $global:p4mergepath = '/Applications/p4merge.app/Contents/Resources/launchp4merge'
    $global:codehome = Join-Path $HOME 'data/mycode'
}

if ([string]::IsNullOrWhiteSpace($global:codehome)) {
    '$global:codehome is empty, it is required' | Write-Error
    return
}

$global:sayedhaToolsFolderPath = Join-Path $global:codehome 'sayed-tools'
#endregion

#region Script Directory
function InternalGet-ScriptDirectory {
    Split-Path (((Get-Variable MyInvocation -Scope 1).Value).MyCommand.Path)
}

$scriptDir = ((InternalGet-ScriptDirectory) + [System.IO.Path]::DirectorySeparatorChar)
#endregion

#region Utility Functions
function Get-Fullpath {
    [cmdletbinding()]
    param(
        [Parameter(Mandatory=$true, ValueFromPipeline=$true)]
        $path,
        $workingDir = ($pwd)
    )
    process {
        $oldDirectory = [Environment]::CurrentDirectory
        Push-Location
        try {
            Set-Location -LiteralPath $workingDir -ErrorAction Stop
            [Environment]::CurrentDirectory = $pwd.ProviderPath
            [System.IO.Path]::GetFullPath($path)
        }
        finally {
            Pop-Location
            [Environment]::CurrentDirectory = $oldDirectory
        }
    }
}

function Add-Path {
    [CmdletBinding()]
    param(
        [Parameter(Position=0, ValueFromPipeline=$true)][string[]]$pathToAdd,
        [EnvironmentVariableTarget]$envTarget = [EnvironmentVariableTarget]::Process,
        [bool]$alsoAddToProcess = $true,
        [switch]$persist = $false
    )
    process {
        if ($persist -and $env:OS -ne 'Windows_NT') { throw 'Persistent machine PATH changes require Windows.' }
        $targets = @($envTarget)
        if ($alsoAddToProcess) { $targets += [EnvironmentVariableTarget]::Process }
        if ($persist) { $targets += [EnvironmentVariableTarget]::Machine }
        foreach ($item in $pathToAdd) {
            if ([string]::IsNullOrWhiteSpace($item)) { continue }
            $directory = Get-Fullpath $item
            if (-not (Test-Path -LiteralPath $directory -PathType Container)) { Write-Warning "PATH directory not found: $directory"; continue }
            $separator = [IO.Path]::PathSeparator
            $comparison = if ($env:OS -eq 'Windows_NT') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
            foreach ($target in ($targets | Select-Object -Unique)) {
                $current = [Environment]::GetEnvironmentVariable('PATH', $target)
                $entries = @($current -split [regex]::Escape([string]$separator) | Where-Object { $_ })
                $found = $false
                foreach ($entry in $entries) {
                    if ([string]::Equals($entry.TrimEnd('\', '/'), $directory.TrimEnd('\', '/'), $comparison)) { $found = $true; break }
                }
                if (-not $found) {
                    [Environment]::SetEnvironmentVariable('PATH', ((@($entries) + $directory) -join $separator), $target)
                }
            }
        }
    }
}

function Get7ZipPath {
    [cmdletbinding()]
    param()
    process {
        (Join-Path $env:ProgramFiles '7-Zip\7z.exe')
    }
}

function EnsureFolderExists {
    [cmdletbinding()]
    param(
        [Parameter(Position=0, ValueFromPipeline=$true)]
        [string[]]$path
    )
    process {
        foreach ($p in $path) {
            if (-not [string]::IsNullOrWhiteSpace($p) -and (-not (Test-Path $p))) {
                New-Item -Path $p -ItemType Directory
            }
        }
    }
}

function IsCommandAvailable {
    [cmdletbinding()]
    param(
        [Parameter(Position=0)]
        $command
    )
    process {
        $foundcmd = (Get-Command $command -ErrorAction SilentlyContinue)
        [bool]($null -ne $foundcmd)
    }
}

function CreateDummyFile {
    [cmdletbinding()]
    param(
        [string[]]$filepath
    )
    process {
        foreach ($path in $filepath) {
            if ((-not ([string]::IsNullOrWhiteSpace($path))) -and (-not (Test-Path -Path $path))) {
                EnsureFolderExists -path ([System.IO.Path]::GetDirectoryName($path))
                Set-Content -Value 'empty file' -Path $path
            }
        }
    }
}

function IsRunningAsAdmin {
    [cmdletbinding()]
    param()
    process {
        if ($global:setupOnMac) { return ((& id -u) -eq '0') }
        [bool](([System.Security.Principal.WindowsIdentity]::GetCurrent()).groups -match "S-1-5-32-544")
    }
}
#endregion

#region Configuration
$global:machinesetupconfig = @{
    MachineSetupConfigFolder = (Join-Path $global:setupTempRoot 'SayedHaMachineSetup')
    MachineSetupAppsFolder   = (Join-Path $global:setupTempRoot 'SayedHaMachineSetup/apps')
    BaseRepos                = @(
        @{ SSH = 'git@github.com:sayedihashimi/sayed-tools.git';       HTTPS = 'https://github.com/sayedihashimi/sayed-tools.git' }
        @{ SSH = 'git@github.com:sayedihashimi/sayedha.commands.git';  HTTPS = 'https://github.com/sayedihashimi/sayedha.commands.git' }
        @{ SSH = 'git@github.com:sayedihashimi/pshelpers.git';         HTTPS = 'https://github.com/sayedihashimi/pshelpers.git' }
    )
    WallpaperUrl      = 'https://raw.githubusercontent.com/sayedihashimi/sayed-tools/master/powershell/checking-out-the-view.jpg'
    WallpaperFilepath = (Join-Path -Path $global:sayedhaToolsFolderPath 'powershell/checking-out-the-view.jpg')
}

# Winget apps to install: ID => display name (for logging)
$global:wingetApps = [ordered]@{
    'Google.Chrome'              = 'Google Chrome'
    'Git.Git'                    = 'Git'
    'Mozilla.Firefox'            = 'Mozilla Firefox'
    'Notepad++.Notepad++'        = 'Notepad++'
    'Maximus5.ConEmu'            = 'ConEmu'
    '7zip.7zip'                  = '7-Zip'
    'Perforce.P4Merge'           = 'P4Merge'
    'KDE.KDiff3'                 = 'KDiff3'
    'Balsamiq.Wireframes'        = 'Balsamiq Wireframes'
    'voidtools.Everything'       = 'Everything'
    'dotPDN.PaintDotNet'         = 'Paint.NET'
    'AutoHotkey.AutoHotkey'      = 'AutoHotkey'
    'Microsoft.PowerToys'        = 'PowerToys'
    'Microsoft.VisualStudioCode' = 'VS Code'
    'Winamp.Winamp'              = 'Winamp'
    'OBSProject.OBSStudio'       = 'OBS Studio'
    'JanDeDobbeleer.OhMyPosh'    = 'Oh My Posh'
    'ajeetdsouza.zoxide'        = 'zoxide'
    'OpenJS.NodeJS.LTS'          = 'Node.js LTS (includes npm)'
    'SublimeHQ.SublimeText.4'   = 'Sublime Text'
    'Microsoft.VisualStudioCode.Insiders' = 'VS Code Insiders'
    'TechSmith.Snagit.2023'      = 'Snagit 2023'
    'wez.wezterm'                = 'WezTerm'
}

# Homebrew apps to install on macOS. Windows-only apps from the list above
# (Notepad++, ConEmu, 7-Zip, Everything, Paint.NET, AutoHotkey, PowerToys and
# Winamp) are left out, and iTerm2 is used instead of WezTerm.
$global:brewFormulae = [ordered]@{
    'git'        = 'Git'
    'oh-my-posh' = 'Oh My Posh'
    'zoxide'     = 'zoxide'
    'node'       = 'Node.js (includes npm)'
}
$global:brewCasks = [ordered]@{
    'google-chrome'               = 'Google Chrome'
    'firefox'                     = 'Mozilla Firefox'
    'iterm2'                      = 'iTerm2'
    'p4v'                         = 'P4V (includes P4Merge)'
    'kdiff3'                      = 'KDiff3'
    'balsamiq-wireframes'         = 'Balsamiq Wireframes'
    'visual-studio-code'          = 'VS Code'
    'visual-studio-code@insiders' = 'VS Code Insiders'
    'obs'                         = 'OBS Studio'
    'sublime-text'                = 'Sublime Text'
    'snagit'                      = 'Snagit'
    'font-meslo-lg-nerd-font'     = 'Meslo Nerd Font'
}

$global:machinesetupuserconfig = @{
    AddFontScriptUrl = Join-Path $global:sayedhaToolsFolderPath 'powershell/Add-Font.ps1'
    Fonts            = @(
        @{
            Filename            = Join-Path -Path $global:sayedhaToolsFolderPath 'powershell/fonts/source-sans-pro-2.020R-ro-1.075R-it.zip'
            RelpathToFontsFolder = 'source-sans-pro-2.020R-ro-1.075R-it/TTF'
        }
        @{
            Filename            = Join-Path -Path $global:sayedhaToolsFolderPath 'powershell/fonts/source-code-pro-2.030R-ro-1.050R-it.zip'
            RelpathToFontsFolder = 'source-code-pro-2.030R-ro-1.050R-it/TTF'
        }
    )
}
#endregion

#region Parameter Prompting
function Prompt-ForParameters {
    [cmdletbinding()]
    param()
    process {
        if ([string]::IsNullOrEmpty($global:pcSettingsDirPath)) {
            $global:pcSettingsDirPath = Read-Host -Prompt 'Path to pcsettings folder'
            $global:pcSettingsDirPath = $global:pcSettingsDirPath.Trim('"').Trim("'")
        }

        if ([string]::IsNullOrEmpty($global:pathToSettingsVhdxFile)) {
            $expectedPath = Get-FullPath (Join-Path -Path $global:pcSettingsDirPath 'sayedha-settings.vhdx')
            if (Test-Path $expectedPath) {
                $global:pathToSettingsVhdxFile = $expectedPath
            }
            else {
                'Settings VHDX not found at "{0}", prompting for the path' -f $expectedPath | Write-Output
                $global:pathToSettingsVhdxFile = Read-Host -Prompt 'Enter the path to the settings.vhdx file'
                $global:pathToSettingsVhdxFile = $global:pathToSettingsVhdxFile.Trim('"').Trim("'")
            }
        }

        if (-not $settingsVhdxFilePassword) {
            $global:settingsVhdxFilePassword = Read-Host -Prompt 'Enter the password for the settings.vhdx file' -AsSecureString
        }

        if (-not (Test-Path $global:pcSettingsDirPath)) {
            'pcsettings folder not found at "{0}"' -f $global:pcSettingsDirPath | Write-Error
        }
        if (-not (Test-Path $global:pathToSettingsVhdxFile)) {
            'VHDX file not found at "{0}"' -f $global:pathToSettingsVhdxFile | Write-Error
        }
    }
}
#endregion

#region Winget Installation
function Install-Winget {
    [cmdletbinding()]
    param()
    process {
        $progressPreference = 'silentlyContinue'
        Write-Host "Installing WinGet PowerShell module from PSGallery..."
        Install-PackageProvider -Name NuGet -Force | Out-Null
        Install-Module -Name Microsoft.WinGet.Client -Force -Repository PSGallery | Out-Null
        Write-Host "Using Repair-WinGetPackageManager cmdlet to bootstrap WinGet..."
        Repair-WinGetPackageManager
        Write-Host "Done."
    }
}

function Install-WingetApp {
    [cmdletbinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$id,

        [string]$name
    )
    process {
        $displayName = if ($name) { $name } else { $id }
        Write-Host "Installing $displayName..." -ForegroundColor Cyan

        $result = winget install -e --id $id --source winget --accept-source-agreements --accept-package-agreements 2>&1
        $exitCode = $LASTEXITCODE

        if ($exitCode -eq 0) {
            Write-Host "  ✓ $displayName installed successfully" -ForegroundColor Green
        }
        elseif ($result -match 'already installed') {
            Write-Host "  ✓ $displayName is already installed" -ForegroundColor DarkGreen
        }
        else {
            Write-Host "  ✗ $displayName install failed (exit code: $exitCode)" -ForegroundColor Yellow
            $result | Write-Verbose
        }
    }
}

function Install-WingetApps {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Installing Winget Apps ===" -ForegroundColor Magenta

        foreach ($entry in $global:wingetApps.GetEnumerator()) {
            Install-WingetApp -id $entry.Key -name $entry.Value
        }

        # Add git and p4merge to the PATH
        if (Test-Path $global:gitexepath) {
            Add-Path -pathToAdd ([System.IO.Path]::GetDirectoryName($global:gitexepath)) -envTarget User
        }
        if (Test-Path $global:p4mergepath) {
            Add-Path -pathToAdd ([System.IO.Path]::GetDirectoryName($global:p4mergepath)) -envTarget User
        }

        Write-Host "=== Winget Apps Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Homebrew Installation (macOS)
function Initialize-Homebrew {
    # Puts Homebrew on this process's PATH. machine-setup-macos.sh installs it.
    [cmdletbinding()]
    param(
        [string[]]$brewDirectories = @('/opt/homebrew/bin', '/usr/local/bin')
    )
    process {
        if (IsCommandAvailable 'brew') { return }
        foreach ($directory in $brewDirectories) {
            if (Test-Path -LiteralPath (Join-Path $directory 'brew') -PathType Leaf) {
                $env:PATH = $directory + [System.IO.Path]::PathSeparator + $env:PATH
                return
            }
        }
        throw 'Homebrew was not found. Run machine-setup-macos.sh, which installs it and then runs this script.'
    }
}

function Install-BrewPackage {
    [cmdletbinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$id,

        [string]$name = $id,

        [switch]$cask
    )
    process {
        $kind = if ($cask) { '--cask' } else { '--formula' }
        brew list $kind $id 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  ✓ $name is already installed" -ForegroundColor DarkGreen
            return
        }

        Write-Host "Installing $name..." -ForegroundColor Cyan
        # Output isn't captured, so a password prompt from an installer is visible.
        brew install $kind $id | Out-Host
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  ✓ $name installed successfully" -ForegroundColor Green
        }
        else {
            Write-Host "  ✗ $name install failed (exit code: $LASTEXITCODE)" -ForegroundColor Yellow
        }
    }
}

function Install-BrewApps {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Installing Homebrew Apps ===" -ForegroundColor Magenta
        foreach ($entry in $global:brewFormulae.GetEnumerator()) {
            Install-BrewPackage -id $entry.Key -name $entry.Value
        }
        foreach ($entry in $global:brewCasks.GetEnumerator()) {
            Install-BrewPackage -id $entry.Key -name $entry.Value -cask
        }
        Write-Host "=== Homebrew Apps Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region npm Global Packages
function Install-NpmGlobalPackages {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Installing npm Global Packages ===" -ForegroundColor Magenta

        # Refresh PATH so npm is available after Node.js install.
        # On macOS, Homebrew's bin folder is already on the PATH.
        if (-not $global:setupOnMac) { $env:Path = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [System.Environment]::GetEnvironmentVariable('Path', 'User') }

        if (IsCommandAvailable 'npm') {
            Write-Host "Installing GitHub Copilot CLI..." -ForegroundColor Cyan
            npm install -g @githubnext/github-copilot-cli
            if ($LASTEXITCODE -eq 0) {
                Write-Host "  ✓ GitHub Copilot CLI installed successfully" -ForegroundColor Green
            }
            else {
                Write-Host "  ✗ GitHub Copilot CLI install failed" -ForegroundColor Yellow
            }
        }
        else {
            Write-Host "  npm not found in PATH, skipping npm global packages" -ForegroundColor Yellow
        }

        Write-Host "=== npm Global Packages Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Prompt / Shell Setup
function Install-Prompt {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Configuring Shell Prompt ===" -ForegroundColor Magenta

        # PSReadLine
        if (-not (Get-Module -ListAvailable -Name PSReadLine)) {
            Write-Host "Installing PSReadLine..." -ForegroundColor Cyan
            PowerShellGet\Install-Module -Name PSReadLine -Scope CurrentUser -Force -SkipPublisherCheck
        }
        else {
            Write-Host "  ✓ PSReadLine already installed" -ForegroundColor DarkGreen
        }

        # Oh My Posh should already be installed via winget, just update
        if ($global:setupOnMac) {
            Write-Host "  ✓ Meslo font is installed with Homebrew" -ForegroundColor DarkGreen
        }
        elseif (IsCommandAvailable 'oh-my-posh') {
            Write-Host "Installing Meslo font via Oh My Posh..." -ForegroundColor Cyan
            oh-my-posh font install meslo
        }
        else {
            Write-Host "  oh-my-posh not found in PATH, skipping font install" -ForegroundColor Yellow
        }

        Write-Host "=== Shell Prompt Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region File Download & Extraction
function GetLocalFileFor {
    [cmdletbinding()]
    param(
        [Parameter(Position=0)]
        [ValidateNotNullOrEmpty()]
        [string]$downloadUrl,

        [Parameter(Position=1, Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]$filename,

        [Parameter(Position=2)]
        [string]$downloadRootDir = $global:machinesetupconfig.MachineSetupConfigFolder
    )
    process {
        $expectedPath = (Join-Path $downloadRootDir $filename)

        if (-not (Test-Path $expectedPath)) {
            EnsureFolderExists -path ([System.IO.Path]::GetDirectoryName($expectedPath)) | Out-Null
            'Downloading file "{0}"' -f $downloadUrl | Write-Output
            Invoke-WebRequest -Uri $downloadUrl -OutFile $expectedPath | Out-Null
        }

        if (-not (Test-Path $expectedPath)) {
            throw ('Unable to download file from [{0}] to [{1}]' -f $downloadUrl, $expectedPath)
        }

        $expectedPath
    }
}

function ExtractLocalZip {
    [cmdletbinding()]
    param(
        [Parameter(Position=0)]
        [ValidateNotNullOrEmpty()]
        [string]$filepath
    )
    process {
        $filename = [System.IO.Path]::GetFilename($filepath)
        $expectedFolderpath = (Join-Path -Path ($global:machinesetupconfig.MachineSetupConfigFolder) ('apps/{0}/' -f $filename))

        if (-not (Test-Path $expectedFolderpath)) {
            EnsureFolderExists -path $expectedFolderpath | Write-Verbose
            $sevenZip = if (-not $global:setupOnMac) { Get7ZipPath }
            if ($sevenZip -and (Test-Path $sevenZip)) {
                & $sevenZip x -y "-o$expectedFolderpath" "$filepath" | Write-Verbose
            }
            else {
                # Fallback to built-in Expand-Archive
                Write-Verbose "7-Zip not found, using Expand-Archive"
                Expand-Archive -Path $filepath -DestinationPath $expectedFolderpath -Force
            }
        }

        $expectedFolderpath
    }
}
#endregion

#region VHD Mount/Unmount
function Mount-SettingsVirtualHardDrive {
    [cmdletbinding()]
    param()
    process {
        $driveLetter = "{0}:" -f $global:settingsVhdxDriveLetter
        if (Test-Path $driveLetter) {
            'Settings drive already mounted' | Write-Output
            return
        }

        if (Test-Path ($global:pathToSettingsVhdxFile)) {
            if ([string]::IsNullOrWhiteSpace($global:settingsVhdxFilePassword)) {
                '** Settings VHDX file password not provided' | Write-Warning
                return
            }
            if ([string]::IsNullOrWhiteSpace($global:settingsVhdxDriveLetter)) {
                $settingsVhdxDriveLetter = 'X'
            }

            'Copying settings VHDX to temp folder to mount it' | Write-Output
            EnsureFolderExists -path $global:tempdir
            Copy-Item -LiteralPath $global:pathToSettingsVhdxFile -Destination $global:tempSettingsVhdxFile -Force

            'Mounting virtual hard drive at "{0}"' -f $global:tempSettingsVhdxFile | Write-Output
            @"
select vdisk file="{0}"
attach vdisk
select volume 1
assign letter={1}
"@ -f $global:tempSettingsVhdxFile, $settingsVhdxDriveLetter | diskpart

            Start-Sleep -Seconds 5
            $volume = Get-BitLockerVolume -MountPoint $driveLetter
            'Unlocking settings drive with BitLocker' | Write-Output
            Unlock-BitLocker -MountPoint $volume.MountPoint -Password $global:settingsVhdxFilePassword
            $global:mountedVhdx = $true
        }
        else {
            '** Settings VHDX file not found at {0}' -f $global:pathToSettingsVhdxFile | Write-Warning
        }
    }
}

function Unmount-SettingsVirtualHardDrive {
    [cmdletbinding()]
    param()
    process {
        if ($global:mountedVhdx -ne $true) {
            return
        }

        if (Test-Path ($global:tempSettingsVhdxFile)) {
            @"
select vdisk file="{0}"
detach vdisk
"@ -f $global:tempSettingsVhdxFile | diskpart
        }
        else {
            'Unable to dismount VHDX. File not found at "{0}"' -f $global:tempSettingsVhdxFile | Write-Output
        }
    }
}
#endregion

#region Git Configuration
function ConfigureGit {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Configuring Git ===" -ForegroundColor Magenta

        $sshfolderpath = "$HOME\.ssh"
        if (-not (Test-Path $sshfolderpath -PathType Container)) {
            Mount-SettingsVirtualHardDrive
            'Copying .ssh folder to "{0}"' -f $sshfolderpath | Write-Output
            Copy-Item -Path "X:\.ssh" -Destination $sshfolderpath -Recurse -Force
        }
        else {
            '.ssh folder exists at "{0}", not copying' -f $sshfolderpath | Write-Output
        }

        if (-not (Test-Path -Path "$HOME\.gitconfig")) {
            'Copying .gitconfig to "{0}"' -f "$HOME\.gitconfig" | Write-Output
            Copy-Item -LiteralPath "X:\.gitconfig" -Destination "$HOME\.gitconfig" -Force
        }
        else {
            '.gitconfig exists at "{0}", not copying' -f "$HOME\.gitconfig" | Write-Output
        }

        Start-Sleep -Seconds 2
        Unmount-SettingsVirtualHardDrive

        Write-Host "=== Git Configuration Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Git Configuration (macOS)
function ConfigureGitForMac {
    # The settings VHDX is BitLocker-encrypted, which macOS can't open, so SSH
    # keys aren't copied. .gitconfig comes from the repo, without the .exe tools.
    [cmdletbinding()]
    param(
        [string]$sourceFile = (Join-Path $global:sayedhaToolsFolderPath 'dotfiles/.gitconfig'),
        [string]$localPath = (Join-Path $HOME '.gitconfig'),
        [string]$sshFolder = (Join-Path $HOME '.ssh')
    )
    process {
        Write-Host "`n=== Configuring Git ===" -ForegroundColor Magenta

        if (Test-Path -LiteralPath $localPath) {
            '.gitconfig exists at "{0}", not copying' -f $localPath | Write-Output
        }
        elseif (-not (Test-Path -LiteralPath $sourceFile)) {
            '.gitconfig source not found at "{0}"' -f $sourceFile | Write-Warning
        }
        else {
            Copy-Item -LiteralPath $sourceFile -Destination $localPath
            # Git has built-in p4merge support, so only its path is needed.
            & $global:gitexepath config --file $localPath --unset mergetool.p4merge.cmd
            & $global:gitexepath config --file $localPath --unset difftool.p4merge.cmd
            & $global:gitexepath config --file $localPath mergetool.p4merge.path $global:p4mergepath
            & $global:gitexepath config --file $localPath difftool.p4merge.path $global:p4mergepath
            & $global:gitexepath config --file $localPath core.autocrlf input
            Write-Host "  ✓ .gitconfig installed" -ForegroundColor Green
        }

        if (-not (Test-Path -Path (Join-Path $sshFolder 'id_*'))) {
            Write-Host "** Manual step needed: no SSH key found in $sshFolder." -ForegroundColor Yellow
            Write-Host "    Copy your keys there, or create one with: ssh-keygen -t ed25519"
        }

        Write-Host "=== Git Configuration Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Repo Cloning
function EnsureBaseReposCloned {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Cloning Base Repos ===" -ForegroundColor Magenta

        foreach ($repo in $global:machinesetupconfig.BaseRepos) {
            if ($null -eq $repo) { continue }

            $sshurl = $repo.SSH
            $httpsurl = $repo.HTTPS

            if ([string]::IsNullOrWhiteSpace($sshurl)) { continue }

            $reponame = $sshurl.Substring(
                $sshurl.LastIndexOf('/') + 1,
                ($sshurl.LastIndexOf('.git') - ($sshurl.LastIndexOf('/') + 1))
            )

            $dest = (Join-Path $global:codehome $reponame)
            if (-not (Test-Path $dest)) {
                Push-Location
                try {
                    Set-Location $global:codehome
                    # A new Mac can have a .ssh folder without a key, so look for the key there.
                    $sshfolder = if ($global:setupOnMac) { Join-Path $HOME '.ssh/id_*' } else { Join-Path $env:USERPROFILE '.ssh' }

                    if (Test-Path $sshfolder) {
                        'Cloning [{0}] with SSH' -f $reponame | Write-Output
                        & $global:gitexepath clone $sshurl
                    }
                    else {
                        'Cloning [{0}] with HTTPS' -f $reponame | Write-Output
                        & $global:gitexepath clone $httpsurl
                    }
                }
                finally {
                    Pop-Location
                }
            }
            else {
                '  ✓ {0} already cloned' -f $reponame | Write-Host -ForegroundColor DarkGreen
            }
        }

        Write-Host "=== Repo Cloning Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Console Configuration
function Install-WezTermConfig {
    # The repo owns the WezTerm config, so an outdated copy is replaced.
    # A copy that differs is backed up first so local edits aren't lost.
    [cmdletbinding()]
    param(
        [Parameter(Mandatory)][string]$sourceFile,
        [Parameter(Mandatory)][string]$localPath
    )
    if (-not (Test-Path -LiteralPath $sourceFile)) {
        'WezTerm config file not found at "{0}"' -f $sourceFile | Write-Warning
        return
    }
    if (-not (Test-Path -LiteralPath $localPath)) {
        Copy-Item -LiteralPath $sourceFile -Destination $localPath -Force
        Write-Host "  ✓ WezTerm config copied" -ForegroundColor Green
    }
    elseif ((Get-FileHash -LiteralPath $sourceFile).Hash -ne (Get-FileHash -LiteralPath $localPath).Hash) {
        $backupPath = '{0}.bak-{1}' -f $localPath, (Get-Date -Format 'yyyyMMdd-HHmmss')
        Copy-Item -LiteralPath $localPath -Destination $backupPath -Force
        Copy-Item -LiteralPath $sourceFile -Destination $localPath -Force
        Write-Host ("  ✓ WezTerm config updated (previous version saved to {0})" -f $backupPath) -ForegroundColor Green
    }
    else {
        Write-Host "  ✓ WezTerm config is up to date" -ForegroundColor DarkGreen
    }
}

function ConfigureConsole {
    [cmdletbinding()]
    param(
        [Parameter(Position=0)]
        [string]$conemuxmlSourceFile = (Get-Fullpath (Join-Path -path $global:sayedhaToolsFolderPath 'dotfiles/ConEmu.xml')),
        [Parameter(Position=1)]
        [string]$conemulocalpath = (Join-Path $env:APPDATA 'conemu.xml'),
        [Parameter(Position=2)]
        [string]$weztermSourceFile = (Get-Fullpath (Join-Path -path $global:sayedhaToolsFolderPath 'dotfiles/wezterm.lua')),
        [Parameter(Position=3)]
        [string]$weztermLocalPath = (Join-Path $env:USERPROFILE '.wezterm.lua')
    )
    process {
        Write-Host "`n=== Configuring Console ===" -ForegroundColor Magenta

        EnsureFolderExists -path ([System.IO.Path]::GetDirectoryName($conemulocalpath))
        if (Test-Path $conemuxmlSourceFile) {
            if (-not (Test-Path $conemulocalpath)) {
                Copy-Item -LiteralPath $conemuxmlSourceFile -Destination $conemulocalpath -Force
                Write-Host "  ✓ ConEmu config copied" -ForegroundColor Green
            }
            else {
                Write-Host "  ✓ ConEmu config already exists" -ForegroundColor DarkGreen
            }
        }
        else {
            'ConEmu config file not found at "{0}"' -f $conemuxmlSourceFile | Write-Warning
        }

        Install-WezTermConfig -sourceFile $weztermSourceFile -localPath $weztermLocalPath

        Install-TerminalIcons

        Write-Host "=== Console Configuration Complete ===`n" -ForegroundColor Magenta
    }
}

function Install-TerminalIcons {
    [cmdletbinding()]
    param()
    process {
        if (-not (Get-Module -ListAvailable -Name Terminal-Icons)) {
            Write-Host "Installing Terminal-Icons module..." -ForegroundColor Cyan
            Install-Module -Name Terminal-Icons -Scope CurrentUser -Force -SkipPublisherCheck
        }
        else {
            Write-Host "  ✓ Terminal-Icons already installed" -ForegroundColor DarkGreen
        }
        Import-Module -Name Terminal-Icons
    }
}

function Install-ITermProfile {
    # Installs the repo's iTerm2 profile as a dynamic profile. The repo owns it,
    # so an outdated copy is replaced. No backup is kept in the folder, because
    # iTerm2 loads every file in it.
    [cmdletbinding()]
    param(
        [Parameter(Mandatory)][string]$sourceFile,
        [Parameter(Mandatory)][string]$localPath,
        [Parameter(Mandatory)][string]$pwshPath
    )
    if (-not (Test-Path -LiteralPath $sourceFile)) {
        'iTerm2 profile not found at "{0}"' -f $sourceFile | Write-Warning
        return
    }
    $settings = Get-Content -LiteralPath $sourceFile -Raw | ConvertFrom-Json
    # Homebrew's folder depends on the processor, so the command is set here.
    $settings.Profiles[0].Command = '{0} -Login -NoLogo' -f $pwshPath
    $json = $settings | ConvertTo-Json -Depth 10
    if ((Test-Path -LiteralPath $localPath) -and (Get-Content -LiteralPath $localPath -Raw).Trim() -eq $json.Trim()) {
        Write-Host "  ✓ iTerm2 profile is up to date" -ForegroundColor DarkGreen
        return
    }
    EnsureFolderExists -path (Split-Path -Parent $localPath) | Out-Null
    Set-Content -LiteralPath $localPath -Value $json -Encoding utf8
    Write-Host "  ✓ iTerm2 profile installed" -ForegroundColor Green
    Write-Host "** Manual step needed: in iTerm2, open Settings > Profiles, select 'sayed-tools'," -ForegroundColor Yellow
    Write-Host "    then choose Other Actions > Set as Default."
}

function Get-StablePwshPath {
    # Homebrew's bin link survives upgrades; the running pwsh's own path has a version in it.
    foreach ($path in @('/opt/homebrew/bin/pwsh', '/usr/local/bin/pwsh')) {
        if (Test-Path -LiteralPath $path) { return $path }
    }
    (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
}

function ConfigureMacConsole {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Configuring Console ===" -ForegroundColor Magenta
        Install-ITermProfile `
            -sourceFile (Join-Path $global:sayedhaToolsFolderPath 'dotfiles/iterm2-profile.json') `
            -localPath (Join-Path $HOME 'Library/Application Support/iTerm2/DynamicProfiles/sayed-tools.json') `
            -pwshPath (Get-StablePwshPath)
        Install-TerminalIcons
        Write-Host "=== Console Configuration Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region PowerShell Profile
function ConfigurePowershell {
    [cmdletbinding()]
    param(
        [string]$psProfilePath = $profile,
        [string]$sourceProfilePath
    )
    process {
        Write-Host "`n=== Configuring PowerShell Profile ===" -ForegroundColor Magenta

        if ([string]::IsNullOrWhiteSpace($sourceProfilePath)) {
            $sourceProfilePath = Join-Path $global:sayedhaToolsFolderPath 'powershell/profile.ps1'
            if (-not (Test-Path -LiteralPath $sourceProfilePath -PathType Leaf) -and $global:pcSettingsDirPath) {
                $sourceProfilePath = Join-Path $global:pcSettingsDirPath 'powershell/sayed-profile-script-current.ps1'
            }
        }

        if (-not (Test-Path $psProfilePath)) {
            if (Test-Path $sourceProfilePath) {
                'Copying PowerShell profile to [{0}]' -f $psProfilePath | Write-Output
                $profileDirectory = Split-Path -Parent $psProfilePath
                if ($profileDirectory -and -not (Test-Path -LiteralPath $profileDirectory)) {
                    New-Item -ItemType Directory -Path $profileDirectory -Force | Out-Null
                }
                Copy-Item -Path $sourceProfilePath -Destination $psProfilePath -Force
                Write-Host "  ✓ Profile copied" -ForegroundColor Green
            }
            else {
                'Source profile not found at [{0}]' -f $sourceProfilePath | Write-Warning
            }
        }
        else {
            Write-Host "  ✓ PowerShell profile already exists" -ForegroundColor DarkGreen
        }

        Write-Host "=== PowerShell Profile Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Windows Settings
function Update-WindowsSettings {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Updating Windows Settings ===" -ForegroundColor Magenta

        Write-Host "  Enabling show hidden files"
        Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name Hidden -Value 1

        Write-Host "  Enabling show file extensions"
        Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name HideFileExt -Value 0

        Write-Host "  Turning off system sounds"
        Set-ItemProperty -Path "HKCU:\AppEvents\Schemes" -Name "Scheme" -Value ".None"

        Write-Host ""
        Write-Host "** Manual steps needed:" -ForegroundColor Yellow
        Write-Host "    - Show mouse pointer when CTRL is clicked"
        Write-Host "    - Mouse movement speed"
        Write-Host "    - Pin apps to taskbar (Firefox, Chrome, ConEmu, etc.)"

        Write-Host "=== Windows Settings Complete ===`n" -ForegroundColor Magenta
    }
}
#endregion

#region Font Installation
function AddFonts {
    [cmdletbinding()]
    param(
        [Parameter(Position=1)]
        [string]$addFonthasrunpath = (Join-Path $global:machinesetupconfig.MachineSetupConfigFolder 'addfonts.hasrun'),

        [Parameter(Position=2)]
        [string]$addFontScriptPath = ($global:machinesetupuserconfig.AddFontScriptUrl)
    )
    process {
        if (-not (Test-Path -path $addFonthasrunpath)) {
            if (Test-Path $addFontScriptPath) {
                Write-Host "Installing fonts..." -ForegroundColor Cyan
                foreach ($font in $global:machinesetupuserconfig.Fonts) {
                    $extractfolder = ExtractLocalZip -filepath $font.Filename
                    $pathtofiles = (Join-Path $extractfolder $font.RelpathToFontsFolder)
                    if (Test-Path $pathtofiles) {
                        Invoke-Expression "& `"$addFontScriptPath`" $pathtofiles"
                    }
                    else {
                        'Font files folder [{0}] not found in extracted zip [{1}]' -f $pathtofiles, $extractfolder | Write-Warning
                    }
                }
                CreateDummyFile -filepath $addFonthasrunpath
            }
            else {
                'Add-Font.ps1 not found at "{0}"' -f $addFontScriptPath | Write-Warning
            }
        }
        else {
            'Skipping font additions (already done)' -f $addFonthasrunpath | Write-Verbose
        }
    }
}
#endregion

#region Wallpaper
function Set-Wallpaper {
    [cmdletbinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$path,
        [string]$style = 'Fit'
    )
    process {
        # Use the Update-Wallpaper function if it's available from sayed-tools module
        if (IsCommandAvailable 'Update-Wallpaper') {
            Update-Wallpaper -path $path -Style $style
        }
        else {
            Write-Host "  Update-Wallpaper not available, setting wallpaper via registry" -ForegroundColor Yellow
            Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name Wallpaper -Value $path
            # Notify the system of the change
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class Wallpaper {
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
}
"@
            [Wallpaper]::SystemParametersInfo(0x0014, 0, $path, 0x01 -bor 0x02) | Out-Null
        }
    }
}
#endregion

#region Configure Windows (combined)
function ConfigureWindows {
    [cmdletbinding()]
    param()
    process {
        RunTask @(
            { Update-WindowsSettings },
            { AddFonts },
            {
                if (Test-Path ($global:machinesetupconfig.WallpaperFilepath)) {
                    Write-Host "Setting wallpaper..." -ForegroundColor Cyan
                    Set-Wallpaper -path ($global:machinesetupconfig.WallpaperFilepath) -style 'Fit'
                }
                else {
                    'Wallpaper file not found at "{0}"' -f ($global:machinesetupconfig.WallpaperFilepath) | Write-Warning
                }
            }
        )
    }
}
#endregion

#region Configure macOS (combined)
function Update-MacSettings {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n=== Updating macOS Settings ===" -ForegroundColor Magenta

        Write-Host "  Enabling show hidden files"
        defaults write com.apple.finder AppleShowAllFiles -bool true

        Write-Host "  Enabling show file extensions"
        defaults write NSGlobalDomain AppleShowAllExtensions -bool true

        Write-Host "  Turning off user interface sounds"
        defaults write NSGlobalDomain com.apple.sound.uiaudio.enabled -int 0

        # Finder reads its settings when it starts, and macOS restarts it.
        killall Finder

        Write-Host ""
        Write-Host "** Manual steps needed:" -ForegroundColor Yellow
        Write-Host "    - Mouse and trackpad speed"
        Write-Host "    - Keep apps in the Dock (Firefox, Chrome, iTerm2, etc.)"

        Write-Host "=== macOS Settings Complete ===`n" -ForegroundColor Magenta
    }
}

function AddMacFonts {
    [cmdletbinding()]
    param(
        [string]$fontFolder = (Join-Path $HOME 'Library/Fonts')
    )
    process {
        Write-Host "Installing fonts..." -ForegroundColor Cyan
        EnsureFolderExists -path $fontFolder | Out-Null
        foreach ($font in $global:machinesetupuserconfig.Fonts) {
            $extractfolder = ExtractLocalZip -filepath $font.Filename
            $pathtofiles = Join-Path $extractfolder $font.RelpathToFontsFolder
            if (-not (Test-Path -LiteralPath $pathtofiles)) {
                'Font files folder [{0}] not found in extracted zip [{1}]' -f $pathtofiles, $extractfolder | Write-Warning
                continue
            }
            foreach ($file in (Get-ChildItem -LiteralPath $pathtofiles -Filter '*.ttf' -File)) {
                $destination = Join-Path $fontFolder $file.Name
                if (-not (Test-Path -LiteralPath $destination)) {
                    Copy-Item -LiteralPath $file.FullName -Destination $destination
                }
            }
        }
    }
}

function Set-MacWallpaper {
    [cmdletbinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$path
    )
    process {
        # macOS asks once for permission to control System Events.
        osascript -e 'on run argv' -e 'tell application "System Events" to set picture of every desktop to (item 1 of argv)' -e 'end run' $path
        if ($LASTEXITCODE -ne 0) { Write-Warning 'The wallpaper was not changed.' }
    }
}

function ConfigureMac {
    [cmdletbinding()]
    param()
    process {
        RunTask @(
            { Update-MacSettings },
            { AddMacFonts },
            {
                if (Test-Path ($global:machinesetupconfig.WallpaperFilepath)) {
                    Write-Host "Setting wallpaper..." -ForegroundColor Cyan
                    Set-MacWallpaper -path ($global:machinesetupconfig.WallpaperFilepath)
                }
                else {
                    'Wallpaper file not found at "{0}"' -f ($global:machinesetupconfig.WallpaperFilepath) | Write-Warning
                }
            }
        )
    }
}
#endregion

#region Module Loading
function LoadModules {
    [cmdletbinding()]
    param()
    process {
        $modulePath = Join-Path $global:sayedhaToolsFolderPath 'powershell/sayed-tools/sayed-tools.psd1'
        if (-not (Test-Path -LiteralPath $modulePath)) {
            $modulePath = Join-Path $global:sayedhaToolsFolderPath 'powershell/sayed-tools.psd1'
        }
        $modstoload = @($modulePath)
        foreach ($mod in $modstoload) {
            if (Test-Path $mod -PathType Leaf) {
                'Loading module from "{0}"' -f $mod | Write-Output
                Import-Module -Name ((Resolve-Path -Path $mod).Path) -Global -DisableNameChecking -Force -Verbose
            }
            else {
                'Module file not found at [{0}]' -f $mod | Write-Warning
            }
        }
    }
}
#endregion

#region Task Runner
function RunTask {
    [cmdletbinding()]
    param(
        [Parameter(Position=0, ValueFromPipeline=$true)]
        [ScriptBlock[]]$task
    )
    process {
        foreach ($t in $task) {
            if ($null -eq $t) { continue }

            try {
                . $t
            }
            catch {
                'Error in task execution of [{0}]' -f $t | Write-Warning
                Write-Host ("Exception: $($_.Exception.Message)") -ForegroundColor Red
                if ($_.InvocationInfo) {
                    Write-Host ("At: $($_.InvocationInfo.PositionMessage)") -ForegroundColor Yellow
                }
            }
        }
    }
}
#endregion

#region Script Restart
function RestartThisScript {
    [cmdletbinding()]
    param()
    process {
        Write-Host "`n************************************" -ForegroundColor Cyan
        Write-Host "Restarting the script under PowerShell 7" -ForegroundColor Cyan
        Write-Host "************************************`n" -ForegroundColor Cyan

        & $global:ps7Exepath -NoExit -ExecutionPolicy RemoteSigned -File $($MyInvocation.ScriptName) `
            -initializeScript:$false `
            -pcSettingsDirPath:$global:pcSettingsDirPath `
            -settingsVhdxFilePassword $global:settingsVhdxFilePassword `
            -settingsVhdxDriveLetter:$global:settingsVhdxDriveLetter
        break
    }
}
#endregion

#region Initialization
function Initialize-Script {
    [cmdletbinding()]
    param()
    process {
        if ($initializeScript) {
            if (-not (IsCommandAvailable -command winget.exe)) {
                Install-Winget
            }

            if (-not (Test-Path $global:ps7Exepath)) {
                Write-Host "Installing PowerShell 7..." -ForegroundColor Cyan
                winget install --id Microsoft.PowerShell --source winget --accept-source-agreements --accept-package-agreements
            }

            if ($PSVersionTable.PSVersion.Major -lt 7) {
                if (Test-Path $global:ps7Exepath) {
                    'PowerShell 7 found at [{0}]' -f $global:ps7Exepath | Write-Output
                    RestartThisScript
                }
                else {
                    'PowerShell 7 not found at [{0}]' -f $global:ps7Exepath | Write-Error
                }
            }
        }
        else {
            'Skipping initialization because $initializeScript is false' | Write-Output
        }
    }
}
#endregion

#region Main Orchestration
function ConfigureMachine {
    [cmdletbinding()]
    param(
        [Parameter(Position=0)]
        $codehome = $global:codehome
    )
    process {
        EnsureFolderExists $codehome
        EnsureFolderExists ($global:machinesetupconfig.MachineSetupAppsFolder)

        if ($global:setupOnMac) {
            Install-BrewApps
            Install-NpmGlobalPackages
            Install-Prompt

            # Repos are cloned first because .gitconfig comes from sayed-tools.
            RunTask @(
                { EnsureBaseReposCloned },
                { ConfigureGitForMac },
                { ConfigurePowershell },
                { ConfigureMacConsole },
                { LoadModules },
                { ConfigureMac }
            )
        }
        else {
            Install-WingetApps
            Install-NpmGlobalPackages
            Install-Prompt

            RunTask @(
                { ConfigureGit },
                { EnsureBaseReposCloned },
                { ConfigurePowershell },
                { ConfigureConsole },
                { LoadModules },
                { ConfigureWindows }
            )
        }

        Write-Host "`n========================================" -ForegroundColor Green
        Write-Host " Machine setup complete!" -ForegroundColor Green
        Write-Host "========================================`n" -ForegroundColor Green
    }
}
#endregion

#########################################
# Begin script
#########################################
if ($global:setupOnMac) {
    # Homebrew refuses to run as root; installers ask for a password when needed.
    if (IsRunningAsAdmin) { throw 'Run this script as your own user on macOS, not with sudo.' }
    Initialize-Homebrew
}
else {
    if (-not (IsRunningAsAdmin)) {
        Write-Error 'This script needs to be run as an administrator'
        throw
    }

    Prompt-ForParameters
    Initialize-Script
}

Push-Location
try {
    Set-Location $scriptDir
    ConfigureMachine
}
finally {
    Pop-Location
}
