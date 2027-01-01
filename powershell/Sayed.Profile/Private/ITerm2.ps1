function Set-TabColor {
    <#
    .SYNOPSIS
    Sets the color of the current iTerm2 tab, or resets it.
    .EXAMPLE
    Set-TabColor Red
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateSet('Red', 'Green', 'Blue', 'Yellow', 'Purple', 'Orange', 'Reset')]
        [string]$Color
    )
    if (-not (Test-SayedITerm)) { return }
    if ([Console]::IsOutputRedirected) {
        Write-Warning 'Output is redirected, so the tab color cannot be sent to iTerm2.'
        return
    }
    [Console]::Write((Get-SayedITermColorSequence $Color))
}

function Split-Terminal {
    <#
    .SYNOPSIS
    Splits the current iTerm2 pane.
    .DESCRIPTION
    Uses AppleScript, so macOS asks once for permission to control iTerm2. The
    new pane opens on the right or at the bottom; iTerm2 has no left or top split.
    .EXAMPLE
    Split-Terminal -Direction Bottom
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [ValidateSet('Right', 'Bottom')]
        [string]$Direction = 'Right'
    )
    if (-not (Test-SayedITerm)) { return }
    # iTerm2 names the split after the divider: a vertical divider opens a pane on the right.
    $split = if ($Direction -eq 'Right') { 'vertically' } else { 'horizontally' }
    $null = osascript -e "tell application `"iTerm2`" to tell current session of current window to split $split with same profile"
    if ($LASTEXITCODE -ne 0) { Write-Error "iTerm2 could not split the pane (exit code $LASTEXITCODE)." }
}

function Test-SayedITerm {
    # Returns $true in an iTerm2 session. Warns and returns $false otherwise.
    if ($env:TERM_PROGRAM -eq 'iTerm.app') { return $true }
    Write-Warning 'This shell is not running in iTerm2.'
    $false
}

function Get-SayedITermColorSequence {
    # Same colors as the WezTerm config. https://iterm2.com/documentation-escape-codes.html
    param([string]$Color)
    if ($Color -eq 'Reset') { return "`e]6;1;bg;*;default`a" }
    $rgb = @{
        Red    = 0xDC, 0x26, 0x26
        Green  = 0x16, 0xA3, 0x4A
        Blue   = 0x25, 0x63, 0xEB
        Yellow = 0xEA, 0xB3, 0x08
        Purple = 0x93, 0x33, 0xEA
        Orange = 0xEA, 0x58, 0x0C
    }[$Color]
    "`e]6;1;bg;red;brightness;$($rgb[0])`a`e]6;1;bg;green;brightness;$($rgb[1])`a`e]6;1;bg;blue;brightness;$($rgb[2])`a"
}
