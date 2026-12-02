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

# The wake restorer is the only background agent; nothing else may install one.
agents=$(/usr/bin/grep -rlE "LaunchAgents|\"bootstrap\"|SMAppService" Sources \
  | /usr/bin/grep -vE "^Sources/LumaProfileApp/(WakeRestorerAgent|LegacyGuardRemoval)\.swift$" || true)
[[ -z "$agents" ]] || fail "background agent code outside WakeRestorerAgent.swift: $agents"

exit $failures
