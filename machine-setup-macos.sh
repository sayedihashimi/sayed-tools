#!/bin/bash
# Sets up a new Mac: installs Homebrew and PowerShell, clones sayed-tools, then
# runs machine-setup-new.ps1. It's safe to run again. To run it on a new Mac:
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/sayedihashimi/sayed-tools/master/machine-setup-macos.sh)"
set -euo pipefail

find_brew() {
    local candidate
    for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [ -x "$candidate" ]; then
            echo "$candidate"
            return
        fi
    done
}

main() {
    if [ "$(uname -s)" != "Darwin" ]; then
        echo "This script is for macOS. On Windows, run machine-setup-new.ps1." >&2
        exit 1
    fi
    if [ "$(id -u)" -eq 0 ]; then
        echo "Run this script as your own user, not with sudo." >&2
        exit 1
    fi

    local brew_path
    brew_path="$(find_brew)"
    if [ -z "$brew_path" ]; then
        # This also installs Apple's Command Line Tools, which include git.
        /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        brew_path="$(find_brew)"
    fi
    if [ -z "$brew_path" ]; then
        echo "Homebrew was not found after installing it." >&2
        exit 1
    fi
    eval "$("$brew_path" shellenv)"

    if ! command -v pwsh >/dev/null 2>&1; then
        brew install --formula powershell
    fi

    local tools_root="$HOME/data/mycode/sayed-tools"
    if [ ! -d "$tools_root" ]; then
        mkdir -p "$(dirname "$tools_root")"
        git clone https://github.com/sayedihashimi/sayed-tools.git "$tools_root"
    fi

    exec pwsh -NoProfile -File "$tools_root/machine-setup-new.ps1"
}

main "$@"
