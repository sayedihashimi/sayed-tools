# Personal PowerShell profile

The local `$PROFILE` contains the small entry point in `../profile.ps1`.
Maintained startup code lives here, in Git. PowerShell 7.2 or later is required.
Set `SAYED_TOOLS_ROOT` to use a checkout other than `C:\data\mycode\sayed-tools`
(or `~/data/mycode/sayed-tools` on Unix).

Importing `Sayed.Profile.psd1` defines commands without initializing the shell.
`Initialize-SayedProfile` runs startup once. Use `-Force` to apply changed
configuration; modules are not forcibly unloaded or reimported.

## Windows and macOS

The profile and `../../machine-setup-new.ps1` support both. On a new Mac, run:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/sayedihashimi/sayed-tools/master/machine-setup-macos.sh)"
```

It installs Homebrew and PowerShell, clones this repo to `~/data/mycode`, and
runs the setup script. Don't use `sudo`. Setup installs the apps with Homebrew
and skips the settings VHDX, so copy or create SSH keys yourself. Homebrew
has no ready-made PowerShell build for Intel Macs, so it's compiled there.

What differs on macOS:

- The terminal is iTerm2. Setup installs `../../dotfiles/iterm2-profile.json` as
  a dynamic profile named `sayed-tools`; select it in Settings > Profiles and
  choose Other Actions > Set as Default. Edit the repo file and rerun setup to
  change it.
- `Set-TabColor` and `Split-Terminal` (Right or Bottom) work in iTerm2. The other
  WezTerm commands, `wezkeys` and the `WezTermConfig` step are left out. To name
  a tab, use iTerm2's Edit Tab Title: the prompt theme resets titles set by a command.
- Homebrew, `~/.local/bin` and `~/.dotnet/tools` are added to the front of PATH
  when missing.
- `head`, `tail`, `touch` and `uptime` are the native commands (also on Linux).
- `winutil`, `ConfigureGit` and other Windows-only commands aren't defined.
- Option+Left/Right move by word, and Ctrl+A/E go to the start and end of the line.
- Dropbox is looked for in `~/data/Dropbox`, `~/Dropbox`, then
  `~/Library/CloudStorage/Dropbox`. `C:\` paths in a machine `sayed-env.ps1` are ignored.

## Configuration and order

The entry point loads the existing Dropbox machine `sayed-env.ps1`, imports
this module, and loads `<codehome>/machine-profile.ps1` before initialization.
The latter can define the existing `Set-PredictionSource_Override` hook.
These legacy scripts remain executable and retain their own side effects.

Settings are merged in this order:

1. `profile.defaults.psd1`, with checkout-derived CodeHome and platform defaults.
2. Existing `codehome` / `DropboxHome` globals for compatibility.
3. `profile.local.psd1` (ignored by Git), or `-ConfigurationPath`.
4. `Initialize-SayedProfile -Configuration @{ ... }` overrides.

Copy `profile.local.example.psd1` to `profile.local.psd1` to customize settings.
Unknown settings and invalid prediction modes are reported as configuration
errors. Legacy `MyProfileSettings`, `sayedssettings`, `codehome`, `DropboxHome`,
`dropboxPsHome`, and `isLinuxOrMac` globals remain available after initialization.
The obsolete Pester test environment flags are no longer set for every shell;
set them explicitly when a particular test suite needs them.

Startup order is tools, paths, custom modules, aliases, PSReadLine, zoxide,
.NET completions, then the prompt. Machine overrides precede these stages.
Interactive features are skipped for redirected input/output and hosts without
VT support; `Interactive` can be overridden explicitly for diagnostics.
No initializer installs software, updates Git configuration, or performs remote
theme downloads. General utilities remain available through explicit exports.
The terminal owns scrollback; startup no longer changes its buffer size.

Custom modules are searched by module name, then by directory. The first
matching file wins. Already imported files are retained. Optional missing modules
produce warnings and appear in the status report. KDiff3 aliases check PATH and
per-user/system install folders. PATH changes are process-only during startup,
deduplicated by directory, and use the platform's separator.

## Claude launcher

Run `Init-MyClaudeProject` (alias `imc`) to create `.claude-project` in the
current directory, or use `imc -Path 'C:\path\to\project'` for another existing
directory. The marker contains a reminder not to delete it. Existing marker
contents are preserved, and the command returns the marker file.
It also ensures `.claude/settings.local.json` lists
`C:\data\Dropbox\sayedha-notes\jetbrains\JetBrains` in
`permissions.additionalDirectories`. The file is created if missing; otherwise
the directory is appended only when absent, and other settings are kept.
(The path starts with the machine's Dropbox folder.)

Run `New-MyClaudeFeature <name>` (alias `nmf`) to create `features/<name>` in
the Claude project root, the nearest folder at or above the current directory
(or `-Path`) that contains `.claude-project`, so it works from inside
`features` or a feature too. It creates `features` if needed and fails if
there is no project root. Existing folders are reused, and the command returns
the feature folder.

Run `Start-MyClaude` (alias `smc`) from a project directory containing `.claude-project`, or
any of its descendants. The nearest ancestor with that marker file becomes
Claude's working directory. The original relative directory is included in the
system prompt. For paths under `features/`, the launcher also sends
`/work-on-feature "<relative-path>"` as the initial message to invoke the skill.
The `work-on-feature` skill must be available in Claude for that project.
New sessions are named after the folder `smc` was run in (`--name <folder>`),
the same as running `/rename <folder>`.
The caller's location is restored when Claude exits, including on errors.
Use `Start-MyClaude -MarkerFile '.other-marker'` to select a different marker.
Use `smc -Resume` (or `Start-MyClaude -Resume`) to pass `--resume` to Claude
while retaining the project context. Resuming skips the initial
`/work-on-feature` command so feature initialization is not repeated.
Use `smc -Resume <session-id>` to resume a specific session (`--resume <session-id>`).
Run `Enter-MyClaudeProjects` (alias `cdcp`) to `cd` into
`<DropboxHome>/sayedha-notes/jetbrains/JetBrains/_claude-code-projects`.
The `claude` command must already be installed and available in the shell.

## Diagnostics

Run `Get-SayedProfileAlias` to show a table of the aliases defined by the
profile, `sayed-tools`, and the configured custom modules. The Description
column shows the target command's help synopsis, or an exe's file description.

Run `Get-SayedWezTermKeys` (alias `wezkeys`) to show a table of the custom
key and mouse bindings in the WezTerm config (`$env:WEZTERM_CONFIG_FILE`, or
`~/.wezterm.lua` when that isn't set), plus the leader key if one is set.
The description comes from the `--` comment above each binding (or the comment
above the table when it has only one binding). Use `-Path` to read another
file. WezTerm's built-in defaults are not listed; it warns if the file is missing.

```powershell
Get-SayedProfileStatus | Format-Table Component, Status, DurationMs, Message
Get-SayedProfileStatus | Where-Object Status -eq Failed | Select-Object -ExpandProperty ErrorRecord
Initialize-SayedProfile -Force -Verbose
```

Each stage catches its own failure and reports one concise warning. Detailed
errors remain in the session status. Native initializer exit codes and empty
scripts are checked; stderr is never executed as PowerShell. Prompt configuration
checks explicit ThemePath, local themes folders, then the registered Windows
package location, without embedding a package version.

The caller's working directory and location stack are preserved unless
InitialDirectory is configured. Reinitialization does not duplicate PATH or
PSModulePath entries. Do not enable global StrictMode in startup: it would change
the behavior of unrelated scripts. Apply stricter validation within maintained
helpers instead.

## Machine setup and compatibility

`../../machine-setup-new.ps1` owns installation and Git provisioning. It now
includes zoxide in its application list and installs `../profile.ps1` for new
profiles after cloning repositories. Existing profiles are preserved; an explicit
sourceProfilePath is still honored, and older Dropbox profile sources remain a
fallback. Setup's module loader uses the current sayed-tools manifest location.
The setup script retains its standalone helpers so it can bootstrap a checkout.

## WezTerm config

The repo's `../../dotfiles/wezterm.lua` is the source of truth. On Windows, the
profile's `WezTermConfig` step sets the `WEZTERM_CONFIG_FILE` user environment
variable to that file if the variable isn't saved yet, so WezTerm reads the repo
file directly and reloads it when it changes. The step never changes a value
that's already saved, so a machine can point elsewhere. Restart WezTerm after
the first run. Set `EnableWezTermConfig = $false` in `profile.local.psd1` to
skip the step, or `WezTermConfigPath` to use another file. WezTerm sets
`WEZTERM_CONFIG_FILE` in the shells it starts, so the step only checks the saved
user value.

Setup installs WezTerm and copies the config to `~/.wezterm.lua`. That copy
bootstraps a new machine: without a config, WezTerm starts `cmd.exe` and the
PowerShell profile never runs. If the copy differs from the repo, setup saves it
as `.wezterm.lua.bak-<timestamp>` and replaces it. Edit the repo copy, not the
installed one.

### WezTerm commands

These run in a WezTerm pane and warn (without failing) anywhere else.
They use `wezterm cli`, except `Set-TabColor`.

```powershell
Set-TabTitle 'Rider'                 # empty string restores the default title
Split-Terminal -Direction Right      # or Left, Bottom, Top; returns the new pane id
Get-TerminalPanes                    # every pane; IsCurrent marks this one
Set-TabColor Red                     # Red, Green, Blue, Yellow, Purple, Orange, Reset
```

WezTerm has no per-tab color setting, so the config's `format-tab-title`
handler draws colored tabs. Ctrl+Shift+K picks a color from a menu.
`Set-TabColor` sends an OSC 1337 `SetUserVar` sequence for the `TAB_COLOR`
user variable, and the config's `user-var-changed` handler applies it. Colors
are kept in `wezterm.GLOBAL` by tab id: they survive a config reload, but not
a WezTerm restart, or detaching from and reattaching to the `unix` domain.

`../my-profile.psm1` and `../sayed-profile-compat.psm1` import the new module for
older callers. `Sayed-InitailizeProfile` and `InitalizeEnv` forward to the single
initializer. The Dropbox shim can be replaced with `sayed-profile-compat.psm1`.
The old `sayed-profile-xplat.psm1` remains an empty compatibility file.

To adopt the bootstrap manually, back up `$PROFILE`, then copy `../profile.ps1`
over it. This deliberately replaces the former Dropbox wrapper chain; Dropbox
machine environment files and custom modules are still supported.

## Validation

Run in a disposable process:

```powershell
pwsh -NoProfile -File ./Tests/Test-Profile.ps1
```

Checks include import purity, repeated initialization, path and module fallback,
failure isolation, theme lookup, native stdout/stderr handling, and setup profile
installation. Setup function definitions are extracted from its AST so the real
installer, administrative checks, downloads, and machine configuration never run.
Use a real terminal to check prompt appearance and PSReadLine interaction.
