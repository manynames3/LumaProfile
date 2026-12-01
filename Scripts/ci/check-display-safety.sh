#!/bin/zsh
# Source-level safety invariants for anything that can change what a screen shows.
set -euo pipefail
cd "${0:A:h:h:h}"
failures=0
fail() { print -u2 "display-safety: $1"; failures=$((failures + 1)); }

# Only the profile installer may change a display's profile association.
others=$(/usr/bin/grep -rl "ColorSyncDeviceSetCustomProfiles" Sources | /usr/bin/grep -v "^Sources/LumaCore/MacProfileInstaller.swift$" || true)
[[ -z "$others" ]] || fail "ColorSyncDeviceSetCustomProfiles used outside MacProfileInstaller.swift: $others"

# LumaProfile never writes a display's gamma table itself.
if /usr/bin/grep -rqE "CGSetDisplayTransfer|CGDisplayFade" Sources; then
  fail "a direct gamma-table write (CGSetDisplayTransfer*/CGDisplayFade) is in Sources"
fi

# No background process: no LaunchAgent installation, no display-guard mode.
if /usr/bin/grep -rqE "launchctl\"?, *\[\"bootstrap|SMAppService|LaunchAgents/.*plist.*write" Sources; then
  fail "something installs a background agent"
fi

exit $failures
