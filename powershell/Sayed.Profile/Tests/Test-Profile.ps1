# Run in a disposable pwsh -NoProfile process. No provisioning or network access.
$ErrorActionPreference = 'Stop'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$repo = Split-Path (Split-Path (Split-Path $PSScriptRoot))
$modulePath = Join-Path $PSScriptRoot '../Sayed.Profile.psd1'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('sayed-profile-test-' + [guid]::NewGuid())
$originalPath = $env:PATH
$originalModules = $env:PSModulePath
$originalLocation = Get-Location
# The module is switched to the Process target after import, so tests never
# write the real user environment; this defined value makes the step a no-op.
$originalWezConfig = $env:WEZTERM_CONFIG_FILE
$env:WEZTERM_CONFIG_FILE = 'profile-test-fixture.lua'
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Get-FunctionText($File, $Name) {
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($File, [ref]$tokens, [ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
    $fn = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name }, $true)
    Assert ($null -ne $fn) "Function not found: $Name"
    $fn.Extent.Text
}
try {
    New-Item -ItemType Directory $tempRoot | Out-Null
    $allFiles = @(Get-ChildItem (Join-Path $repo 'powershell/Sayed.Profile') -Recurse -File | Where-Object Extension -In '.ps1', '.psm1', '.psd1') + @(
        (Get-Item (Join-Path $repo 'machine-setup-new.ps1'))
        (Get-Item (Join-Path $repo 'powershell/profile.ps1'))
        (Get-Item (Join-Path $repo 'powershell/shared/Paths.ps1'))
        (Get-Item (Join-Path $repo 'powershell/sayed-tools/sayed-tools.psm1'))
    )
    foreach ($file in $allFiles) {
        $tokens = $null; $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        Assert (-not $errors) "Syntax errors: $($file.FullName): $errors"
    }
    Import-Module $modulePath -DisableNameChecking
    $module = Get-Module Sayed.Profile
    & $module { $script:WezTermConfigTarget = [EnvironmentVariableTarget]::Process }
    Assert ($env:PSModulePath -eq $originalModules) 'Import changed PSModulePath'
    Assert ($env:PATH -eq $originalPath) 'Import changed PATH'
    Assert (@(Get-SayedProfileStatus).Count -eq 0) 'Import initialized the profile'
    Assert (-not (Get-Command Get-SayedNativeScript -ErrorAction SilentlyContinue)) 'Private helper was exported'
    # Stub Claude so launcher checks never start a real session.
    Assert ((Get-Command Start-MyClaude).Name -ceq 'Start-MyClaude') 'Claude launcher export or casing is incorrect'
    $claudeRoot = Join-Path $tempRoot 'claude project [fixture]'
    $featureDir = Join-Path $claudeRoot 'features/my-feature/subdir'
    $workstreamDir = Join-Path $claudeRoot 'docs'
    New-Item -ItemType Directory -Path $featureDir, $workstreamDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $claudeRoot '.claude-project') ''
    $initDir = Join-Path $tempRoot 'init project [fixture]'
    New-Item -ItemType Directory -Path $initDir | Out-Null
    $marker = Init-MyClaudeProject -Path $initDir
    Assert ($marker.Name -eq '.claude-project') 'Claude initializer returned the wrong marker'
    Assert ((Get-Content -LiteralPath $marker.FullName -Raw).Contains('Do not delete')) 'Claude marker reminder is missing'
    $notesDir = 'C:\data\Dropbox\sayedha-notes\jetbrains\JetBrains'
    if (-not $IsWindows) {
        # The first Dropbox folder that exists wins, and the first one listed is the default.
        $realHome = $HOME
        $fakeHome = Join-Path $tempRoot 'mac home'
        New-Item -ItemType Directory -Path $fakeHome | Out-Null
        try {
            Set-Variable HOME $fakeHome -Scope Global -Force
            Assert ((& $module { Get-SayedDropboxHome }) -eq (Join-Path $fakeHome 'data/Dropbox')) 'Default Dropbox folder is incorrect'
            New-Item -ItemType Directory -Path (Join-Path $fakeHome 'Library/CloudStorage/Dropbox') -Force | Out-Null
            Assert ((& $module { Get-SayedDropboxHome }) -eq (Join-Path $fakeHome 'Library/CloudStorage/Dropbox')) 'CloudStorage Dropbox folder was not found'
        }
        finally { Set-Variable HOME $realHome -Scope Global -Force }
        $notesDir = Join-Path (& $module { Get-SayedDropboxHome }) 'sayedha-notes/jetbrains/JetBrains'
    }
    $localSettingsPath = Join-Path $initDir '.claude/settings.local.json'
    $localSettings = Get-Content -LiteralPath $localSettingsPath -Raw | ConvertFrom-Json -AsHashtable
    Assert (@($localSettings.permissions.additionalDirectories) -ceq $notesDir) 'Claude initializer did not create local settings'
    Set-Content -LiteralPath $localSettingsPath '{ "model": "keep", "permissions": { "allow": ["Read"], "additionalDirectories": ["C:\\other"] } }'
    $null = Init-MyClaudeProject -Path $initDir
    $null = Init-MyClaudeProject -Path $initDir
    $localSettings = Get-Content -LiteralPath $localSettingsPath -Raw | ConvertFrom-Json -AsHashtable
    Assert ($localSettings.model -eq 'keep' -and @($localSettings.permissions.allow) -ceq 'Read') 'Claude initializer lost existing local settings'
    Assert ((@($localSettings.permissions.additionalDirectories) -join '|') -ceq "C:\other|$notesDir") 'Claude initializer did not add the notes directory exactly once'
    Set-Content -LiteralPath $marker.FullName 'preserve existing marker'
    $feature = New-MyClaudeFeature 'my new feature' -Path $initDir
    Assert ($feature.FullName -eq (Join-Path $initDir 'features/my new feature')) 'Feature initializer returned the wrong folder'
    Assert (-not (Test-Path -LiteralPath (Join-Path $feature.FullName '.claude-project'))) 'Feature initializer ran imc on the feature'
    Assert (-not (Test-Path -LiteralPath (Join-Path $feature.FullName '.claude'))) 'Feature initializer created feature-level Claude settings'
    $null = New-MyClaudeFeature 'my new feature' -Path $initDir
    $fromFeatures = New-MyClaudeFeature 'from features' -Path (Join-Path $initDir 'features')
    Assert ($fromFeatures.FullName -eq (Join-Path $initDir 'features/from features')) 'Feature initializer nested under the features folder'
    $nestedDir = New-Item -ItemType Directory -Path (Join-Path $feature.FullName 'sub dir') -Force
    $fromFeature = New-MyClaudeFeature 'from feature' -Path $nestedDir.FullName
    Assert ($fromFeature.FullName -eq (Join-Path $initDir 'features/from feature')) 'Feature initializer nested under an existing feature'
    $noRootDir = New-Item -ItemType Directory -Path (Join-Path $tempRoot 'no root') -Force
    $failed = $false
    try { New-MyClaudeFeature 'orphan' -Path $noRootDir.FullName } catch { $failed = $true }
    Assert ($failed -and -not (Test-Path -LiteralPath (Join-Path $noRootDir.FullName 'features'))) 'Feature initializer ran without a project root'
    $failed = $false
    try { New-MyClaudeFeature '../escape' -Path $initDir } catch { $failed = $true }
    Assert ($failed -and -not (Test-Path -LiteralPath (Join-Path $initDir 'escape'))) 'Feature initializer accepted a path as the name'
    Push-Location -LiteralPath $initDir
    try {
        $null = Init-MyClaudeProject
        Assert ((Get-Content -LiteralPath $marker.FullName -Raw).Trim() -eq 'preserve existing marker') 'Claude initializer overwrote an existing marker'
        Remove-Item -LiteralPath $marker.FullName -Force
        $null = Init-MyClaudeProject
        Assert (Test-Path -LiteralPath $marker.FullName -PathType Leaf) 'Claude initializer did not use the current directory'
        Remove-Item -LiteralPath $marker.FullName -Force
        New-Item -ItemType Directory -Path $marker.FullName | Out-Null
        $failed = $false
        try { Init-MyClaudeProject } catch { $failed = $true }
        Assert $failed 'Claude initializer accepted a directory as the marker'
    }
    finally { Pop-Location }
    function global:claude {
        $global:ClaudeFixtureCall = @{ Arguments = @($args); Location = (Get-Location).ProviderPath }
        if ($global:ClaudeFixtureThrow) { throw 'simulated Claude failure' }
    }
    try {
        foreach ($case in @(
            @{ Directory = $featureDir; Context = 'features/my-feature/subdir'; Feature = $true }
            @{ Directory = $workstreamDir; Context = 'docs'; Feature = $false }
            @{ Directory = $claudeRoot; Context = '.'; Feature = $false }
        )) {
            Set-Location -LiteralPath $case.Directory
            $stackBefore = (Get-Location -Stack).Count
            Start-MyClaude
            Assert ($global:ClaudeFixtureCall.Location -eq $claudeRoot) 'Claude launched outside the project root'
            $arguments = $global:ClaudeFixtureCall.Arguments
            $expectedArgumentCount = if ($case.Feature) { 5 } else { 4 }
            Assert ($arguments.Count -eq $expectedArgumentCount -and $arguments[0] -eq '--append-system-prompt') 'Claude prompt argument was split or incorrect'
            Assert ($arguments[2] -ceq '--name' -and $arguments[3] -ceq (Split-Path -Leaf $case.Directory)) 'Claude session was not named after the current folder'
            if ($case.Feature) {
                Assert ($arguments[4] -ceq "/work-on-feature `"$($case.Context)`"") 'Claude feature skill was not passed as the initial message'
            }
            Assert ($arguments[1].Contains("'$($case.Context)'")) 'Claude relative context is incorrect'
            Assert ($arguments[1].Contains('work-on-feature') -eq $case.Feature) 'Claude selected the wrong prompt'
            Assert ((Get-Location).ProviderPath -eq $case.Directory) 'Claude launcher did not restore location'
            Assert ((Get-Location -Stack).Count -eq $stackBefore) 'Claude launcher leaked a location stack entry'
            Start-MyClaude -Resume
            $resumeArguments = $global:ClaudeFixtureCall.Arguments
            Assert ($resumeArguments.Count -eq 3 -and $resumeArguments[2] -ceq '--resume') 'Resume must forward --resume without an initial feature command'
            Assert ($resumeArguments[0] -ceq '--append-system-prompt' -and $resumeArguments[1] -ceq $arguments[1]) 'Resume changed the Claude context'
            Assert ($global:ClaudeFixtureCall.Location -eq $claudeRoot) 'Resume launched outside the project root'
            Assert ((Get-Location).ProviderPath -eq $case.Directory) 'Resume did not restore location'
            Assert ((Get-Location -Stack).Count -eq $stackBefore) 'Resume leaked a location stack entry'
            Start-MyClaude -Resume 'session-123'
            $sessionArguments = $global:ClaudeFixtureCall.Arguments
            Assert ($sessionArguments.Count -eq 4 -and $sessionArguments[2] -ceq '--resume' -and $sessionArguments[3] -ceq 'session-123') 'Resume must forward the session ID'
            Assert ($global:ClaudeFixtureCall.Location -eq $claudeRoot) 'Resume with session ID launched outside the project root'
        }
        $global:ClaudeFixtureThrow = $true
        $failed = $false
        try { Start-MyClaude } catch { $failed = $_.Exception.Message -eq 'simulated Claude failure' }
        Assert $failed 'Claude failure was swallowed'
        Assert ((Get-Location).ProviderPath -eq $claudeRoot) 'Claude failure did not restore location'
        $global:ClaudeFixtureThrow = $false
        Set-Content -LiteralPath (Join-Path $workstreamDir '.custom-marker') ''
        Set-Location -LiteralPath $workstreamDir
        Start-MyClaude -MarkerFile '.custom-marker'
        Assert ($global:ClaudeFixtureCall.Location -eq $workstreamDir) 'Custom Claude marker was ignored'
        Set-Content -LiteralPath (Join-Path $workstreamDir '.claude-project') ''
        Start-MyClaude
        Assert ($global:ClaudeFixtureCall.Location -eq $workstreamDir) 'Nearest Claude project root was ignored'
        $global:ClaudeFixtureCall = $null
        $failed = $false
        try { Start-MyClaude -MarkerFile '.missing-marker' } catch { $failed = $_.Exception.Message -like 'Could not find a Claude project root.*' }
        Assert ($failed -and $null -eq $global:ClaudeFixtureCall) 'Missing Claude marker did not prevent launch'
    }
    finally {
        Set-Location -LiteralPath $originalLocation.Path
        Remove-Item Function:\claude -ErrorAction SilentlyContinue
        Remove-Variable ClaudeFixtureCall, ClaudeFixtureThrow -Scope Global -ErrorAction SilentlyContinue
    }
    function global:git { throw 'Profile startup must not configure Git.' }
    function global:winget { throw 'Profile startup must not install software.' }
    Initialize-SayedProfile -Configuration @{ Interactive = $false; EnableCustomModules = $false }
    Assert ((Get-Alias smc).Definition -ceq 'Start-MyClaude') 'Claude launcher alias is incorrect'
    Assert ((Get-Alias imc).Definition -ceq 'Init-MyClaudeProject') 'Claude initializer alias is incorrect'
    Assert ((Get-Alias nmf).Definition -ceq 'New-MyClaudeFeature') 'Claude feature alias is incorrect'
    $aliasTable = Get-SayedProfileAlias | Out-String -Width 300
    Assert ($aliasTable -match '\bsmc\s+Start-MyClaude\s+Sayed\.Profile' -and $aliasTable -notmatch '\bgcb\b') 'Profile alias table is incorrect'
    Assert ((Get-Alias cdcp).Definition -ceq 'Enter-MyClaudeProjects') 'Claude projects alias is incorrect'
    # Commands for the other platform, or that hide native Unix commands, are left out.
    # Get-Command isn't used, because it can import another checkout's copy of the module.
    $leftOut = if ($IsWindows) { 'VSMac-OpenLogFolder' } else { 'head', 'tail', 'touch', 'uptime', 'winutil', 'ConfigureGit', 'VS-OpenLogFolder', 'Fix-VSCodeInstaller', 'Load-AlphaFS' }
    if ($IsMacOS) { $leftOut = @($leftOut) + 'Set-TabTitle', 'Get-TerminalPanes', 'Get-SayedWezTermKeys', 'wezkeys' }
    foreach ($name in $leftOut) {
        Assert (-not (Test-Path "Function:\$name") -and -not (Test-Path "Alias:\$name")) "$name should not be defined on this platform"
    }
    $kept = if ($IsWindows) { 'head', 'tail', 'touch', 'uptime', 'winutil', 'ConfigureGit', 'VS-OpenLogFolder', 'Fix-VSCodeInstaller', 'Load-AlphaFS', 'Set-VSGitDiffTool', 'ExtractRemoteZip', 'ExtractLocalZip', 'Reset-WebProvisionTool', 'Check-MinecraftBackups' } else { 'clip', 'IsAdmin' }
    foreach ($name in @($kept) + 'Set-TabColor', 'Split-Terminal', 'flushdns', 'sysinfo') {
        Assert (Test-Path "Function:\$name") "$name is missing on this platform"
    }
    Assert ((IsAdmin) -is [bool]) 'IsAdmin did not return a Boolean'
    # The iTerm2 file only defines functions, so its output is checked on every platform.
    $colors = & { . (Join-Path $PSScriptRoot '../Private/ITerm2.ps1'); Get-SayedITermColorSequence Orange; Get-SayedITermColorSequence Reset }
    Assert ($colors[0] -ceq "`e]6;1;bg;red;brightness;234`a`e]6;1;bg;green;brightness;88`a`e]6;1;bg;blue;brightness;12`a") 'iTerm2 tab color sequence is incorrect'
    Assert ($colors[1] -ceq "`e]6;1;bg;*;default`a") 'iTerm2 tab color reset sequence is incorrect'
    if ($IsMacOS) {
        $originalTerm = $env:TERM_PROGRAM
        try {
            $env:TERM_PROGRAM = 'fixture'
            foreach ($call in @({ Split-Terminal }, { Set-TabColor Red })) {
                $output = @(& $call 3>&1)
                Assert ($output.Count -eq 1 -and $output[0] -is [Management.Automation.WarningRecord]) "iTerm2 helper did not warn outside iTerm2: $call"
            }
            function global:osascript { $global:OsaFixtureCall = $args -join ' '; $global:LASTEXITCODE = 0 }
            $env:TERM_PROGRAM = 'iTerm.app'
            Split-Terminal -Direction Bottom
            Assert ($global:OsaFixtureCall -like '*tell application "iTerm2"*split horizontally with same profile') "Split-Terminal ran the wrong script: $global:OsaFixtureCall"
        }
        finally {
            $env:TERM_PROGRAM = $originalTerm
            Remove-Item Function:\osascript -ErrorAction SilentlyContinue
            Remove-Variable OsaFixtureCall -Scope Global -ErrorAction SilentlyContinue
        }
        Assert (-not (Get-SayedProfileStatus | Where-Object Component -EQ 'WezTermConfig')) 'WezTermConfig step ran on macOS'
    }
    # WezTerm isn't used on macOS. (Not indented, because of the here-string below.)
    if (-not $IsMacOS) {
    Assert ((Get-Alias wezkeys).Definition -ceq 'Get-SayedWezTermKeys') 'WezTerm keys alias is incorrect'
    $wezBindings = @(& $module { param($path) Get-SayedWezTermBinding -Text (Get-Content -LiteralPath $path -Raw) } (Join-Path $repo 'dotfiles/wezterm.lua'))
    $wezKey = $wezBindings | Where-Object Shortcut -EQ 'Alt+S'
    Assert ($wezKey.Type -eq 'Key' -and $wezKey.Action -eq 'SplitVertical' -and $wezKey.Description -like 'Alt+S splits*') 'WezTerm key binding parsed incorrectly'
    Assert (($wezBindings | Where-Object Shortcut -EQ 'Alt+D').Action -eq 'SplitHorizontal') 'WezTerm Alt+D split binding is missing'
    $wezShortcuts = @($wezBindings | Where-Object Type -EQ 'Key' | ForEach-Object Shortcut)
    Assert ($wezShortcuts.Count -eq @($wezShortcuts | Sort-Object -Unique).Count) "WezTerm dotfile has duplicate shortcuts: $($wezShortcuts -join ', ')"
    foreach ($shortcut in @('Ctrl+Shift+K', 'Ctrl+Shift+W', 'Ctrl+Shift+Z', 'Ctrl+Alt+1', 'Ctrl+Alt+4', 'Ctrl+Alt+LeftArrow', 'Alt+UpArrow')) {
        Assert ($wezShortcuts -contains $shortcut) "WezTerm dotfile is missing $shortcut"
    }
    $wezMouse = @($wezBindings | Where-Object Type -EQ 'Mouse')
    Assert ($wezMouse.Count -eq 1 -and $wezMouse[0].Shortcut -eq 'Right Click' -and $wezMouse[0].Action -eq 'PasteFrom Clipboard') 'WezTerm mouse binding parsed incorrectly'
    Assert (-not ($wezBindings | Where-Object { -not $_.Description })) 'WezTerm dotfile binding is missing a description'
    $wezSample = @"
config.leader = { key = 'a', mods = 'CTRL' }
config.keys = {
  -- Close { pane }
  { key = 'w', mods = 'CTRL|SHIFT', action = act.CloseCurrentPane { confirm = true } },
  -- Group comment
  { key = 'LeftArrow', mods = 'LEADER', action = act.ActivatePaneDirection 'Left' }, -- Move left
  { key = 'RightArrow', mods = 'CTRL|ALT', action = act.AdjustPaneSize { 'Right', 5 } }, -- Grow right
  { key = "}", mods = 'ALT', action = wezterm.action_callback(function(w) w:toast_notification('x', '}') end) },
}
config.mouse_bindings = {
  { event = { Up = { streak = 2, button = 'Left' } }, mods = 'NONE', action = act.OpenLinkAtMouseCursor },
}
"@
    $wezRows = @(& $module { param($text) Get-SayedWezTermBinding -Text $text } $wezSample | ForEach-Object { "$($_.Type)|$($_.Shortcut)|$($_.Action)|$($_.Description)" })
    $wezExpected = @('Leader|Ctrl+A|Leader|', 'Key|Ctrl+Shift+W|CloseCurrentPane|Close { pane }', 'Key|Leader+LeftArrow|ActivatePaneDirection Left|Move left', 'Key|Ctrl+Alt+RightArrow|AdjustPaneSize Right 5|Grow right','Key|Alt+}|Callback|', 'Mouse|Left Double-Click (release)|OpenLinkAtMouseCursor|')
    Assert (($wezRows -join "`n") -ceq ($wezExpected -join "`n")) "WezTerm sample parsed incorrectly: $($wezRows -join '; ')"
    $wezWarning = $null
    Get-SayedWezTermKeys -Path (Join-Path $tempRoot 'missing.lua') -WarningVariable wezWarning -WarningAction SilentlyContinue
    Assert ("$wezWarning" -like 'WezTerm config file not found*') 'Missing WezTerm config did not warn'
    Assert ($env:WEZTERM_CONFIG_FILE -eq 'profile-test-fixture.lua') 'Profile changed an existing WEZTERM_CONFIG_FILE'
    # WezTerm helpers warn outside WezTerm, and pass the right CLI arguments inside.
    # Set-TabColor is only tested outside WezTerm: inside, it would color the real tab.
    $originalPane = $env:WEZTERM_PANE
    try {
        $env:WEZTERM_PANE = $null
        foreach ($call in @({ Set-TabTitle 'x' }, { Split-Terminal }, { Set-TabColor Red })) {
            $output = @(& $call 3>&1)
            Assert ($output.Count -eq 1 -and $output[0] -is [Management.Automation.WarningRecord]) "WezTerm helper did not warn outside WezTerm: $call"
        }
        $global:WezFixtureCalls = [Collections.Generic.List[string]]::new()
        $global:WezFixtureExit = 0
        function global:wezterm {
            $global:WezFixtureCalls.Add($args -join ' ')
            $global:LASTEXITCODE = $global:WezFixtureExit
            if ($args -contains 'split-pane') { '7' }
            if ($args -contains 'list') { '[{"workspace":"rider","window_id":0,"tab_id":3,"pane_id":42,"title":"pwsh","tab_title":"","cwd":"file:///C:/Users/x/","size":{"rows":10,"cols":20},"is_active":true,"is_zoomed":false}]' }
        }
        $env:WEZTERM_PANE = '42'
        Set-TabTitle '-Rider'
        Assert ($WezFixtureCalls[0] -ceq 'cli --no-auto-start set-tab-title --pane-id 42 -- -Rider') "Set-TabTitle passed the wrong arguments: $($WezFixtureCalls[0])"
        $newPane = Split-Terminal -Direction Bottom
        Assert ($newPane -is [int] -and $newPane -eq 7) 'Split-Terminal did not return the new pane id'
        Assert ($WezFixtureCalls[1] -clike 'cli --no-auto-start split-pane --pane-id 42 --bottom --cwd *') "Split-Terminal passed the wrong arguments: $($WezFixtureCalls[1])"
        $panes = @(Get-TerminalPanes)
        Assert ($panes.Count -eq 1 -and $panes[0].IsCurrent -and $panes[0].PaneId -eq 42 -and $panes[0].Cwd -eq ([uri]'file:///C:/Users/x/').LocalPath -and $panes[0].Workspace -eq 'rider') 'Get-TerminalPanes parsed the pane list incorrectly'
        $global:WezFixtureExit = 1
        $wezError = $null
        Set-TabTitle 'x' -ErrorVariable wezError -ErrorAction SilentlyContinue
        Assert ("$wezError" -like 'wezterm cli set-tab-title failed*') 'A failed wezterm call was not reported'
    }
    finally {
        $env:WEZTERM_PANE = $originalPane
        Remove-Item Function:\wezterm -ErrorAction SilentlyContinue
        Remove-Variable WezFixtureCalls, WezFixtureExit -Scope Global -ErrorAction SilentlyContinue
    }
    Assert ((Get-SayedProfileStatus | Where-Object Component -EQ 'WezTermConfig').Status -eq 'Ready') 'WezTermConfig step did not run'
    if ($IsWindows) {
        $wezDotfile = Join-Path $repo 'dotfiles/wezterm.lua'
        $setWez = { param($path) Initialize-SayedWezTermConfig -Path $path 6>$null }
        try {
            $env:WEZTERM_CONFIG_FILE = $null
            $failed = $false
            try { & $module $setWez (Join-Path $tempRoot 'missing.lua') } catch { $failed = $true }
            Assert ($failed -and -not $env:WEZTERM_CONFIG_FILE) 'WEZTERM_CONFIG_FILE was set to a missing file'
            & $module $setWez $wezDotfile
            Assert ($env:WEZTERM_CONFIG_FILE -eq (Resolve-Path $wezDotfile).ProviderPath) 'WEZTERM_CONFIG_FILE was not set'
            Assert ((Get-SayedWezTermKeys | Out-String -Width 300) -match 'Alt\+Shift\+S') 'wezkeys did not default to WEZTERM_CONFIG_FILE'
            $env:WEZTERM_CONFIG_FILE = 'custom.lua'
            & $module $setWez $wezDotfile
            Assert ($env:WEZTERM_CONFIG_FILE -eq 'custom.lua') 'Existing WEZTERM_CONFIG_FILE was overwritten'
        }
        finally { $env:WEZTERM_CONFIG_FILE = 'profile-test-fixture.lua' }
    }
    }
    Assert (-not (Get-SayedProfileStatus | Where-Object Status -EQ Failed)) 'Core initialization failed'
    $firstCount = @(Get-SayedProfileStatus).Count
    $firstModules = $env:PSModulePath
    $stack = (Get-Location -Stack).Count
    Initialize-SayedProfile
    Assert (@(Get-SayedProfileStatus).Count -eq $firstCount) 'Repeated initialization ran again'
    Initialize-SayedProfile -Force -Configuration @{ Interactive = $false; EnableCustomModules = $false }
    Assert ($env:PSModulePath -eq $firstModules) 'Repeated initialization duplicated module paths'
    Assert ((Get-Location -Stack).Count -eq $stack) 'Initialization leaked a location stack entry'
    Assert ((Get-Location).Path -eq $originalLocation.Path) 'Initialization changed directory'
    $invalidRejected = $false
    try { Initialize-SayedProfile -Force -Configuration @{ TypoSetting = $true } }
    catch { $invalidRejected = $true }
    Assert $invalidRejected 'Unknown configuration setting was accepted'
    $localSettings = Join-Path $tempRoot 'settings.psd1'
    Set-Content $localSettings "@{ ThemeName = 'local-theme'; PredictionViewStyle = 'ListView' }"
    $merged = & $module { param($path) Get-SayedProfileConfiguration -ConfigurationPath $path -Overrides @{ ThemeName = 'explicit-theme' } } $localSettings
    Assert ($merged.ThemeName -eq 'explicit-theme' -and $merged.PredictionViewStyle -eq 'ListView') 'Configuration precedence failed'
    $resolved = @(Resolve-FullPath @($tempRoot, $repo))
    Assert ($resolved.Count -eq 2 -and $resolved[0] -eq $tempRoot -and $resolved[1] -eq $repo) 'Array path resolution failed'
    $one = Join-Path $tempRoot 'tools'; $two = Join-Path $tempRoot 'tools-extra'
    New-Item -ItemType Directory $one, $two | Out-Null
    $env:PATH = $two
    Add-Path @($one, $tempRoot)
    $entries = @($env:PATH -split [IO.Path]::PathSeparator)
    Assert ($entries.Count -eq 3 -and $one -in $entries -and $tempRoot -in $entries) 'PATH additions lost entries or used substring matching'
    Add-Path @($one, $tempRoot)
    Assert (@($env:PATH -split [IO.Path]::PathSeparator).Count -eq 3) 'PATH addition duplicated entries'
    $env:PATH = $originalPath
    Add-AliasForTool @{ alias = 'sayed-test-alias'; path = @((Join-Path $tempRoot 'missing.exe'), $pwshExe) }
    Assert ((Get-Alias sayed-test-alias).Definition -eq $pwshExe) 'Alias fallback failed'

    # Both modules in one directory must load, and the first directory must win.
    $rootA = Join-Path $tempRoot 'modules-a'; $rootB = Join-Path $tempRoot 'modules-b'
    New-Item -ItemType Directory $rootA, $rootB | Out-Null
    Set-Content (Join-Path $rootA 'ProfileFixtureOne.psm1') "function Get-ProfileFixtureOne { 'first' }"
    Set-Content (Join-Path $rootB 'ProfileFixtureOne.psm1') "function Get-ProfileFixtureOne { 'second' }"
    Set-Content (Join-Path $rootA 'ProfileFixtureTwo.psm1') "function Get-ProfileFixtureTwo { 'two' }"
    Initialize-SayedProfile -Force -Configuration @{ Interactive = $false; CustomModuleNames = @('ProfileFixtureOne', 'ProfileFixtureTwo'); CustomModulePaths = @($rootA, $rootB) }
    Assert ((Get-ProfileFixtureOne) -eq 'first') 'Module search precedence failed'
    Assert ((Get-ProfileFixtureTwo) -eq 'two') 'Multiple modules in one directory did not load'

    # Deterministic fault injection: no actual prompt, terminal, or network needed.
    & $module {
        $script:Events = [Collections.Generic.List[string]]::new()
        function script:Initialize-SayedReadLine { $script:Events.Add('ReadLine'); throw 'simulated rendering failure' }
        function script:Initialize-SayedZoxide { $script:Events.Add('Zoxide'); throw 'simulated missing zoxide' }
        function script:Initialize-SayedDotnetCompletions { $script:Events.Add('Dotnet'); throw 'simulated missing SDK' }
        function script:Initialize-SayedPrompt { $script:Events.Add('Prompt') }
    }
    Initialize-SayedProfile -Force -Configuration @{ Interactive = $true; EnableCustomModules = $false } -WarningVariable failures -WarningAction SilentlyContinue
    $events = & $module { $script:Events.ToArray() }
    Assert (($events -join ',') -eq 'ReadLine,Zoxide,Dotnet,Prompt') 'A failed component stopped later initialization'
    Assert (@(Get-SayedProfileStatus | Where-Object Status -EQ Failed).Count -eq 3) 'Failure details were not retained'

    # Existing configured themes work even when package enumeration is unavailable.
    $theme = Join-Path $tempRoot 'theme.omp.json'
    Set-Content $theme '{}'
    $foundTheme = & $module { param($theme) $script:Settings.ThemePath = $theme; Find-SayedTheme } $theme
    Assert ($foundTheme -eq $theme) 'Explicit theme lookup failed'
    $themeFolder = Join-Path $tempRoot 'themes'; New-Item -ItemType Directory $themeFolder | Out-Null
    Set-Content (Join-Path $themeFolder 'chips.omp.json') '{}'
    $previousThemes = $env:POSH_THEMES_PATH
    try {
        $env:POSH_THEMES_PATH = $themeFolder
        $foundTheme = & $module { $script:Settings.ThemePath = ''; Find-SayedTheme }
        Assert ($foundTheme -eq (Join-Path $themeFolder 'chips.omp.json')) 'Theme environment fallback failed'
    }
    finally { $env:POSH_THEMES_PATH = $previousThemes }

    # Native script stdout must exclude diagnostic stderr, with exit codes enforced.
    $ok = Join-Path $tempRoot 'ok.ps1'
    Set-Content $ok '[Console]::Error.WriteLine("diagnostic"); Write-Output "valid script"; exit 0'
    $native = & $module { param($exe, $file) Get-SayedNativeScript $exe @('-NoProfile', '-File', $file) } $pwshExe $ok
    Assert ($native -eq 'valid script') 'Native stderr contaminated executable script'
    foreach ($body in @('exit 0', '[Console]::Error.WriteLine("failed"); exit 2')) {
        Set-Content $ok $body
        $rejected = $false
        try { & $module { param($exe, $file) Get-SayedNativeScript $exe @('-NoProfile', '-File', $file) } $pwshExe $ok }
        catch { $rejected = $true }
        Assert $rejected 'Empty or unsuccessful native script was accepted'
    }

    # The bootstrap ignores Windows paths from a machine file on Linux and macOS.
    if (-not $IsWindows) {
        $dropbox = Join-Path $tempRoot 'dropbox'
        $machineDir = Join-Path $dropbox "Personal/PcSettings/Powershell/$([Environment]::MachineName)"
        New-Item -ItemType Directory -Path $machineDir -Force | Out-Null
        $machineFile = Join-Path $machineDir 'sayed-env.ps1'
        $check = Join-Path $tempRoot 'bootstrap.ps1'
        Set-Content $check @"
`$env:COMPUTERNAME = ''
`$env:SAYED_TOOLS_ROOT = '$repo'
`$global:DropboxHome = '$dropbox'
. '$repo/powershell/profile.ps1' 3>`$null 6>`$null
"RESULT|`$global:DropboxHome|`$global:codehome"
"@
        Set-Content $machineFile '$global:dropBoxHome = "C:\Data\Dropbox"; $global:codeHome = "C:\Data\mycode"'
        $result = & $pwshExe -NoProfile -File $check | Where-Object { $_ -like 'RESULT|*' }
        Assert ($result -ceq "RESULT|$dropbox|$(Split-Path $repo)") "Bootstrap used Windows paths: $result"
        Set-Content $machineFile "`$global:codeHome = '$tempRoot'"
        $result = & $pwshExe -NoProfile -File $check | Where-Object { $_ -like 'RESULT|*' }
        Assert ($result -ceq "RESULT|$dropbox|$tempRoot") "Bootstrap ignored a valid machine path: $result"
    }

    # Extract setup definitions only: never execute its provisioning entry point.
    $setup = Join-Path $repo 'machine-setup-new.ps1'
    foreach ($name in @('Get-Fullpath', 'Add-Path', 'ConfigurePowershell', 'LoadModules', 'Install-WezTermConfig', 'EnsureFolderExists', 'Install-ITermProfile', 'ConfigureGitForMac', 'ExtractLocalZip', 'AddMacFonts', 'Install-BrewPackage', 'IsCommandAvailable', 'Initialize-Homebrew')) { . ([scriptblock]::Create((Get-FunctionText $setup $name))) }
    $wezSource = Join-Path $repo 'dotfiles/wezterm.lua'
    $wezLocal = Join-Path $tempRoot 'home/.wezterm.lua'
    New-Item -ItemType Directory (Split-Path $wezLocal) | Out-Null
    Install-WezTermConfig -sourceFile $wezSource -localPath $wezLocal 6>$null
    Assert ((Get-FileHash $wezLocal).Hash -eq (Get-FileHash $wezSource).Hash) 'Setup did not copy the WezTerm config'
    Install-WezTermConfig -sourceFile $wezSource -localPath $wezLocal 6>$null
    Assert (-not (Get-ChildItem (Split-Path $wezLocal) -Filter '.wezterm.lua.bak-*' -Force)) 'Setup backed up an up-to-date WezTerm config'
    Set-Content $wezLocal '-- old config'
    Install-WezTermConfig -sourceFile $wezSource -localPath $wezLocal 6>$null
    $wezBackup = @(Get-ChildItem (Split-Path $wezLocal) -Filter '.wezterm.lua.bak-*' -Force)
    Assert ((Get-FileHash $wezLocal).Hash -eq (Get-FileHash $wezSource).Hash) 'Setup did not update an outdated WezTerm config'
    Assert ($wezBackup.Count -eq 1 -and (Get-Content $wezBackup[0].FullName -Raw).Trim() -eq '-- old config') 'Setup did not back up the outdated WezTerm config'
    $global:sayedhaToolsFolderPath = $repo
    $global:pcSettingsDirPath = $null

    # The macOS setup steps only touch the paths they're given, so they run on every platform.
    $itermSource = Join-Path $repo 'dotfiles/iterm2-profile.json'
    $itermLocal = Join-Path $tempRoot 'iterm/DynamicProfiles/sayed-tools.json'
    Install-ITermProfile -sourceFile $itermSource -localPath $itermLocal -pwshPath '/usr/local/bin/pwsh' 6>$null
    $itermProfile = (Get-Content $itermLocal -Raw | ConvertFrom-Json).Profiles
    Assert (@($itermProfile).Count -eq 1 -and $itermProfile[0].Guid -and $itermProfile[0].Name -eq 'sayed-tools') 'iTerm2 profile is missing a required key'
    Assert ($itermProfile[0].Command -ceq '/usr/local/bin/pwsh -Login -NoLogo') 'iTerm2 profile has the wrong command'
    $upToDate = Install-ITermProfile -sourceFile $itermSource -localPath $itermLocal -pwshPath '/usr/local/bin/pwsh' 6>&1 | Out-String
    Assert ($upToDate -like '*up to date*') 'An unchanged iTerm2 profile was installed again'
    Assert (@(Get-ChildItem (Split-Path $itermLocal)).Count -eq 1) 'iTerm2 would load an extra profile file'

    $gitCommand = (Get-Command git -CommandType Application | Select-Object -First 1).Source
    $global:gitexepath = $gitCommand
    $global:p4mergepath = '/fixture/p4merge'
    $gitLocal = Join-Path $tempRoot 'mac.gitconfig'
    ConfigureGitForMac -localPath $gitLocal -sshFolder (Join-Path $tempRoot 'no-ssh') 6>$null | Out-Null
    Assert ((& $gitCommand config --file $gitLocal core.autocrlf) -eq 'input') 'macOS .gitconfig has the wrong autocrlf value'
    Assert ((& $gitCommand config --file $gitLocal difftool.p4merge.path) -eq '/fixture/p4merge') 'macOS .gitconfig has the wrong P4Merge path'
    Assert ((& $gitCommand config --file $gitLocal user.name) -and (Get-Content $gitLocal -Raw) -notmatch 'p4merge\.exe') 'macOS .gitconfig lost settings or kept a Windows command'
    Set-Content $gitLocal 'keep'
    ConfigureGitForMac -localPath $gitLocal -sshFolder (Join-Path $tempRoot 'no-ssh') 6>$null | Out-Null
    Assert ((Get-Content $gitLocal -Raw).Trim() -eq 'keep') 'macOS setup overwrote .gitconfig'

    $global:setupOnMac = $true
    $global:machinesetupconfig = @{ MachineSetupConfigFolder = Join-Path $tempRoot 'setup-files' }
    $global:machinesetupuserconfig = @{ Fonts = @(@{ Filename = Join-Path $repo 'powershell/fonts/source-code-pro-2.030R-ro-1.050R-it.zip'; RelpathToFontsFolder = 'source-code-pro-2.030R-ro-1.050R-it/TTF' }) }
    $fontFolder = Join-Path $tempRoot 'Library/Fonts'
    AddMacFonts -fontFolder $fontFolder 6>$null
    Assert (Test-Path (Join-Path $fontFolder 'SourceCodePro-Regular.ttf')) 'macOS fonts were not copied'

    # Homebrew is replaced with a function that reports 'git' as installed.
    $global:BrewFixtureCalls = [Collections.Generic.List[string]]::new()
    function global:brew { $global:BrewFixtureCalls.Add($args -join ' '); $global:LASTEXITCODE = [int]($args[0] -eq 'list' -and $args[2] -ne 'git') }
    Install-BrewPackage -id 'git' -name 'Git' 6>$null
    Install-BrewPackage -id 'iterm2' -name 'iTerm2' -cask 6>$null
    Assert (($global:BrewFixtureCalls -join '|') -ceq 'list --formula git|list --cask iterm2|install --cask iterm2') "Homebrew calls are incorrect: $($global:BrewFixtureCalls -join '|')"
    Remove-Item Function:\brew
    Remove-Variable BrewFixtureCalls -Scope Global
    if (-not (Get-Command brew -ErrorAction SilentlyContinue)) {
        $failed = $false
        try { Initialize-Homebrew -brewDirectories (Join-Path $tempRoot 'no-brew') } catch { $failed = $true }
        Assert $failed 'Missing Homebrew was not reported'
        $brewDir = Join-Path $tempRoot 'brew bin'
        New-Item -ItemType Directory $brewDir | Out-Null
        Set-Content (Join-Path $brewDir 'brew') ''
        Initialize-Homebrew -brewDirectories $brewDir
        Assert ($env:PATH.StartsWith($brewDir + [IO.Path]::PathSeparator)) 'Homebrew was not put first on the PATH'
        $env:PATH = $originalPath
    }
    $destination = Join-Path $tempRoot 'profile-directory/profile.ps1'
    ConfigurePowershell -psProfilePath $destination
    Assert ((Get-Content $destination -Raw) -eq (Get-Content (Join-Path $repo 'powershell/profile.ps1') -Raw)) 'Setup did not install the repository bootstrap'
    Set-Content $destination 'existing profile'
    ConfigurePowershell -psProfilePath $destination
    Assert ((Get-Content $destination -Raw).Trim() -eq 'existing profile') 'Setup overwrote an existing profile'
    $explicit = Join-Path $tempRoot 'explicit-profile.ps1'
    ConfigurePowershell -psProfilePath $explicit -sourceProfilePath $destination
    Assert ((Get-Content $explicit -Raw).Trim() -eq 'existing profile') 'Explicit setup profile source stopped working'
    $realRepo = $global:sayedhaToolsFolderPath
    try {
        $global:sayedhaToolsFolderPath = Join-Path $tempRoot 'uncloned-repo'
        $global:pcSettingsDirPath = Join-Path $tempRoot 'old-settings'
        $oldSource = Join-Path $global:pcSettingsDirPath 'powershell/sayed-profile-script-current.ps1'
        New-Item -ItemType Directory (Split-Path $oldSource) -Force | Out-Null
        Set-Content $oldSource 'legacy fallback'
        $fallbackDestination = Join-Path $tempRoot 'fallback-profile.ps1'
        ConfigurePowershell -psProfilePath $fallbackDestination
        Assert ((Get-Content $fallbackDestination -Raw).Trim() -eq 'legacy fallback') 'Setup Dropbox fallback stopped working'
    }
    finally { $global:sayedhaToolsFolderPath = $realRepo }
    LoadModules 4>$null 6>$null
    Assert ($null -ne (Get-Command Sayed-ConfigureGit)) 'Setup helper API is unavailable'
    $env:PATH = $two
    Add-Path @($one, $tempRoot)
    Assert (@($env:PATH -split [IO.Path]::PathSeparator).Count -eq 3) 'Setup PATH helper lost additions'
    # Exercise real orchestration with provisioning commands replaced by inert stubs.
    foreach ($name in @('RunTask', 'ConfigureMachine')) { . ([scriptblock]::Create((Get-FunctionText $setup $name))) }
    $script:SetupEvents = [Collections.Generic.List[string]]::new()
    $global:machinesetupconfig = @{ MachineSetupAppsFolder = $tempRoot }
    function EnsureFolderExists { param($path) }
    foreach ($name in @('Install-WingetApps', 'Install-NpmGlobalPackages', 'Install-Prompt', 'ConfigureGit', 'EnsureBaseReposCloned', 'ConfigurePowershell', 'ConfigureConsole', 'LoadModules', 'ConfigureWindows', 'Install-BrewApps', 'ConfigureGitForMac', 'ConfigureMacConsole', 'ConfigureMac')) {
        Set-Item -Path "Function:$name" -Value ([scriptblock]::Create("[void]`$script:SetupEvents.Add('$name')"))
    }
    $global:setupOnMac = $false
    ConfigureMachine
    Assert (($script:SetupEvents -join ',') -eq 'Install-WingetApps,Install-NpmGlobalPackages,Install-Prompt,ConfigureGit,EnsureBaseReposCloned,ConfigurePowershell,ConfigureConsole,LoadModules,ConfigureWindows') 'Setup orchestration changed or skipped tasks'
    $script:SetupEvents.Clear()
    $global:setupOnMac = $true
    ConfigureMachine
    Assert (($script:SetupEvents -join ',') -eq 'Install-BrewApps,Install-NpmGlobalPackages,Install-Prompt,EnsureBaseReposCloned,ConfigureGitForMac,ConfigurePowershell,ConfigureMacConsole,LoadModules,ConfigureMac') 'macOS setup orchestration changed, or ran a Windows task'
    Write-Host 'PASS: parsing, import purity, repeatability, paths, aliases, module discovery, failure isolation, themes, native scripts, and setup compatibility.'
}
finally {
    Remove-Item Function:\git, Function:\winget -ErrorAction SilentlyContinue
    $env:WEZTERM_CONFIG_FILE = $originalWezConfig
    $env:PATH = $originalPath
    $env:PSModulePath = $originalModules
    Set-Location -LiteralPath $originalLocation.Path
    # Only remove this test's uniquely named directory beneath the OS temp directory.
    if ($tempRoot -and (Split-Path $tempRoot -Leaf) -like 'sayed-profile-test-*' -and (Split-Path $tempRoot -Parent) -eq ([IO.Path]::GetTempPath()).TrimEnd('\', '/')) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}
