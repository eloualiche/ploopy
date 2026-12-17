#!/bin/zsh
# Walk the A+ LEDs through each Rex status, using a throwaway Rex session
# ("ledtest") whose terminal reports statuses with OSC 7501.
# The background helper is paused meanwhile and a test helper that only
# watches "ledtest" runs instead, so your real tabs can't mask the colours.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# The helper's LaunchAgent: override with PLOOPY_PLIST, else the first *ploopy* plist.
plists=("$HOME"/Library/LaunchAgents/*ploopy*.plist(N))
PLIST="${PLOOPY_PLIST:-${plists[1]:-}}"
[[ -n "$PLIST" ]] || { echo "no ploopy LaunchAgent found; set PLOOPY_PLIST" >&2; exit 1; }
AGENT="gui/$(id -u)/$(basename "$PLIST" .plist)"

inner='
st() { printf "\033]7501;state=%s:app=ledtest:msg=%s\033\\" "$1" "$(printf %s "$2" | base64)"; }
st idle    "test idle";     sleep 5
st working "test working";  sleep 8
st blocked "test blocked";  sleep 14
st error   "test error";    sleep 14
st done    "test done";     sleep 8
printf "\033]7501;state=clear\033\\"; sleep 3
'

cleanup() {
    rex kill ledtest >/dev/null 2>&1 || true
    if [[ -n "${helper_pid:-}" ]]; then
        kill "$helper_pid" 2>/dev/null || true
        wait "$helper_pid" 2>/dev/null || true  # gone before launchd's job comes back
    fi
    launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || true
}
trap cleanup EXIT

launchctl bootout "$AGENT" 2>/dev/null || true
rex kill ledtest >/dev/null 2>&1 || true
PLOOPY_LEDS_ONLY_APP=ledtest "$HOME/.local/libexec/ploopy-agent" run >"${LEDTEST_LOG:-/dev/null}" 2>&1 &
helper_pid=$!
sleep 4
rex new ledtest --shell=none -- /bin/sh -c "$inner" >/dev/null

step() { printf '%-8s %s\n' "$1" "$2"; sleep "$3"; }
step "idle"    "blue"                                5
step "working" "dark blue, very slow pulse"           8
step "blocked" "amber, pulsing 10 s, then solid"     14
step "error"   "red, fast pulse 5 s, then solid"     14
step "done"    "green"                               8
step "cleared" "blue"                                3
echo "Test over; background helper restarted."
