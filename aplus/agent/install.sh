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
trap 'rm -f "$STAGE"' EXIT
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

# launchd.plist.in with @HOME@ replaced, XML-escaped, written to $2 via a
# checked temporary file and an atomic rename.
render_plist() {
    local home_xml="${1//"&"/"&amp;"}"
    home_xml="${home_xml//"<"/"&lt;"}"
    home_xml="${home_xml//">"/"&gt;"}"
    local template
    template="$(cat "$HERE/launchd.plist.in")"
    local tmp
    tmp="$(mktemp "$(dirname "$2")/.ploopy-plist.XXXXXX")"
    printf '%s\n' "${template//"@HOME@"/"$home_xml"}" > "$tmp"
    if ! plutil -lint -s "$tmp" ||
        [[ "$(plutil -extract ProgramArguments.0 raw -o - "$tmp")" != "$1/.local/libexec/ploopy-agent" ]]; then
        echo "rendered plist is invalid: $tmp" >&2
        return 1
    fi
    mv -f "$tmp" "$2"
}

if [[ "${1:-}" == "--launchd" ]]; then
    render_plist "$HOME" "$PLIST"
    job="gui/$(id -u)/$LABEL"
    if launchctl print "$job" >/dev/null 2>&1; then
        launchctl bootout "$job" 2>/dev/null || true
        # bootout returns before the job is gone; bootstrapping too early fails (error 5).
        for _ in $(seq 50); do
            launchctl print "$job" >/dev/null 2>&1 || break
            sleep 0.1
        done
    fi
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "loaded $LABEL"
fi
