#!/usr/bin/env bash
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
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ID_FILE="$HOME/.config/ploopy/sign-identity"
DEST="$HOME/.local/libexec/ploopy-agent"
LABEL="io.github.eloualiche.ploopy-agent"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$HOME/.local/libexec" "$HOME/.config/ploopy"

ID="${PLOOPY_SIGN_IDENTITY:-}"
if [[ -z "$ID" && -s "$ID_FILE" ]]; then
    ID="$(cat "$ID_FILE")"
fi
if [[ -z "$ID" ]]; then
    ID="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
    [[ -n "$ID" ]] || { echo "no code-signing identity found; set PLOOPY_SIGN_IDENTITY" >&2; exit 1; }
    echo "$ID" > "$ID_FILE"
fi

cd "$HERE"
swift build -c release
mkdir -p bin
cp "$(swift build -c release --show-bin-path)/ploopy-agent" bin/ploopy-agent
codesign --force --sign "$ID" --identifier "$LABEL" bin/ploopy-agent
codesign -d -r- bin/ploopy-agent 2>&1 | grep '^designated'

# A new build must satisfy the installed one's requirement, or macOS would
# treat it as a different program and drop the permission.
if [[ -x "$DEST" ]]; then
    old_req="$(codesign -d -r- "$DEST" 2>&1 | sed -n 's/^designated => //p')"
    if ! codesign --verify -R "=$old_req" bin/ploopy-agent; then
        echo "new build does not satisfy the installed binary's requirement:" >&2
        echo "  $old_req" >&2
        exit 1
    fi
fi

# Replace by rename: overwriting a running signed binary in place gets it killed.
cp bin/ploopy-agent "$DEST.new"
codesign --verify "$DEST.new"
mv -f "$DEST.new" "$DEST"
echo "installed $DEST"

[[ -e "$HOME/.config/ploopy/ploopy.json" ]] || cp ploopy.json "$HOME/.config/ploopy/ploopy.json"

if [[ "${1:-}" == "--launchd" ]]; then
    sed "s|@HOME@|$HOME|g" launchd.plist.in > "$PLIST"
    plutil -lint "$PLIST"
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "loaded $LABEL"
fi
