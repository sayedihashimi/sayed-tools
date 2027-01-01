$script:ModuleRoot = $PSScriptRoot
$script:Initialized = $false
# Tests set this to 'Process' so they never write the user environment.
$script:WezTermConfigTarget = [EnvironmentVariableTarget]::User
$script:StartupStatus =[Collections.Generic.List[object]]::new()
# macOS uses iTerm2 instead of WezTerm. Commands that a platform doesn't define
# are listed in the manifest but aren't exported there.
$terminal = if ($IsMacOS) { 'ITerm2' } else { 'WezTerm' }
foreach ($file in @('Configuration', 'Utilities', 'Modules', 'ReadLine', 'Integrations', 'Startup', 'Claude', $terminal)) {
    . (Join-Path $PSScriptRoot "Private/$file.ps1")
}
# The manifest defines the public interface. Importing defines commands only.
