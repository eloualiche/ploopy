#!/bin/zsh
# Build, sign and install ploopy-agent.
#
#   ./install.sh            build, sign, install to ~/.local/libexec/ploopy-agent
#   ./install.sh --launchd  also (re)load the LaunchAgent from launchd.plist.in
#
# Signing: $PLOOPY_SIGN_IDENTITY (a name or SHA-1), else the SHA-1 saved in
# ~/.config/ploopy/sign-identity, else the first "Apple Development" identity
# (saved there for next time). A stable identity keeps the macOS permission to
# post events across rebuilds: the designated requirement names the
# certificate, not the binary's hash.
#
# zsh, not bash: every Mac has a current zsh at /bin/zsh, while its bash is
# frozen at 3.2.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ID_FILE="$HOME/.config/ploopy/sign-identity"
DEST="$HOME/.local/libexec/ploopy-agent"
LABEL="io.github.eloualiche.ploopy-agent"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$HOME/.local/libexec" "$HOME/.config/ploopy" "$HOME/Library/LaunchAgents"

# The SHA-1 of a valid code-signing identity matching $1 (a SHA-1 or a name).
resolve_identity() {
    security find-identity -v -p codesigning |
        awk -v id="$1" '$2 == id || index($0, "\"" id "\"") { print $2; exit }'
}

# Pick the identity, and save its SHA-1 so every later install signs with the
# same certificate (a different one would drop the macOS permission).
if [[ -n "${PLOOPY_SIGN_IDENTITY:-}" ]]; then
    ID="$(resolve_identity "$PLOOPY_SIGN_IDENTITY")"
    [[ -n "$ID" ]] || { echo "PLOOPY_SIGN_IDENTITY matches no valid code-signing identity" >&2; exit 1; }
elif [[ -s "$ID_FILE" ]]; then
    ID="$(resolve_identity "$(cat "$ID_FILE")")"
    [[ -n "$ID" ]] || { echo "the identity in $ID_FILE is no longer valid; set PLOOPY_SIGN_IDENTITY" >&2; exit 1; }
else
    ID="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
    [[ -n "$ID" ]] || { echo "no code-signing identity found; set PLOOPY_SIGN_IDENTITY" >&2; exit 1; }
fi
echo "$ID" > "$ID_FILE"

cd "$HERE"
swift build -c release
mkdir -p bin
cp "$(swift build -c release --show-bin-path)/ploopy-agent" bin/ploopy-agent
codesign --force --sign "$ID" --identifier "$LABEL" bin/ploopy-agent

designated() { codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'; }

new_req="$(designated bin/ploopy-agent)"
echo "designated => $new_req"
# Without a certificate in the requirement (ad-hoc signing), every rebuild
# would look like a new program to macOS.
if [[ "$new_req" != *"certificate leaf"* ]]; then
    echo "signature has no certificate requirement; refusing to install" >&2
    exit 1
fi

# Stage under a unique name next to the destination, check that exact file,
# then rename over the old one: overwriting a running signed binary in place
# gets it killed, and a shared staging name could race another install.
STAGE="$(mktemp "$HOME/.local/libexec/.ploopy-agent.XXXXXX")"
PLIST_TMP=""
trap 'rm -f "$STAGE" ${PLIST_TMP:+"$PLIST_TMP"}' EXIT
cp bin/ploopy-agent "$STAGE"
chmod 755 "$STAGE"
codesign --verify "$STAGE"
# A new build must satisfy the installed one's requirement, or macOS would
# treat it as a different program and drop the permission.
if [[ -x "$DEST" ]]; then
    old_req="$(designated "$DEST")"
    if ! codesign --verify -R "=$old_req" "$STAGE"; then
        echo "new build does not satisfy the installed binary's requirement:" >&2
        echo "  $old_req" >&2
        exit 1
    fi
fi
mv -f "$STAGE" "$DEST"
echo "installed $DEST"

[[ -e "$HOME/.config/ploopy/ploopy.json" ]] || cp ploopy.json "$HOME/.config/ploopy/ploopy.json"

# launchd.plist.in with this user's paths set by plutil (no text substitution,
# so any path is safe, in any bash), checked, then renamed over $2.
render_plist() {
    local home="$1" out="$2" log="$1/Library/Logs/ploopy-rex-leds.log"
    PLIST_TMP="$(mktemp "$(dirname "$out")/.ploopy-plist.XXXXXX")"
    cp "$HERE/launchd.plist.in" "$PLIST_TMP"
    # -replace on an array index inserts; remove the old element instead.
    plutil -remove ProgramArguments.0 "$PLIST_TMP"
    plutil -insert ProgramArguments.0 -string "$home/.local/libexec/ploopy-agent" "$PLIST_TMP"
    plutil -replace EnvironmentVariables.PATH -string "$home/.local/bin:/opt/homebrew/bin:/usr/bin:/bin" "$PLIST_TMP"
    plutil -replace WorkingDirectory -string "$home/.config/ploopy" "$PLIST_TMP"
    plutil -replace StandardOutPath -string "$log" "$PLIST_TMP"
    plutil -replace StandardErrorPath -string "$log" "$PLIST_TMP"
    if ! plutil -lint -s "$PLIST_TMP" || grep -q '@HOME@' "$PLIST_TMP" ||
        [[ "$(plutil -extract ProgramArguments.0 raw -o - "$PLIST_TMP")" != "$home/.local/libexec/ploopy-agent" ]] ||
        [[ "$(plutil -extract ProgramArguments.1 raw -o - "$PLIST_TMP")" != run ]] ||
        plutil -extract ProgramArguments.2 raw -o - "$PLIST_TMP" >/dev/null 2>&1; then
        echo "rendered plist is invalid: $PLIST_TMP" >&2
        return 1
    fi
    mv -f "$PLIST_TMP" "$out"
    PLIST_TMP=""
}

# Bootstraps $1, retrying: launchd refuses for a moment after a bootout.
bootstrap_plist() {
    local attempt
    for attempt in 1 2 3 4 5; do
        if launchctl bootstrap "gui/$(id -u)" "$1" 2>/dev/null; then
            return 0
        fi
        sleep 1
    done
    launchctl bootstrap "gui/$(id -u)" "$1"  # last try, showing launchd's error
}

# (Re)loads the LaunchAgent. Waits until the old job is really gone, and if
# the new definition will not load, puts the previous one back and loads it,
# so a failed reinstall does not leave the agent stopped.
load_agent() {
    local job backup gone="" i
    job="gui/$(id -u)/$LABEL"
    backup="$HOME/.config/ploopy/launchd-prev.plist"
    if [[ -e "$PLIST" ]]; then
        cp "$PLIST" "$backup"
    fi
    render_plist "$HOME" "$PLIST"
    if launchctl print "$job" >/dev/null 2>&1; then
        launchctl bootout "$job" 2>/dev/null || true
        # bootout returns before the job is gone. The agent stops within about
        # 3 s; launchd itself kills it after 20 s.
        for i in $(seq 300); do
            if ! launchctl print "$job" >/dev/null 2>&1; then
                gone=1
                break
            fi
            sleep 0.1
        done
        if [[ -z "$gone" ]]; then
            echo "$LABEL did not stop within 30 s; once it has, run ./install.sh --launchd again" >&2
            exit 1
        fi
    fi
    if ! bootstrap_plist "$PLIST"; then
        echo "could not load $PLIST" >&2
        if [[ -e "$backup" ]] && cp "$backup" "$PLIST" && bootstrap_plist "$PLIST"; then
            echo "loaded the previous LaunchAgent definition instead" >&2
        else
            echo "$LABEL is not loaded" >&2
        fi
        exit 1
    fi
    if ! launchctl print "$job" >/dev/null 2>&1; then
        echo "$LABEL did not load" >&2
        exit 1
    fi
    echo "loaded $LABEL"
}

if [[ "${1:-}" == "--launchd" ]]; then
    load_agent
fi
