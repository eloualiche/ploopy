#!/usr/bin/env bash
# Build (and optionally flash) the custom Ploopy A+ firmware.
#
#   ./build.sh          compile -> ./ploopyco_aplus_rev2_001_custom.uf2
#   ./build.sh flash    compile, then copy onto the A+ once it's in bootloader
#                       mode (RPI-RP2 drive). Enter bootloader by holding
#                       Bottom Left while plugging in, or NAV + right wheel
#                       click (settings) then Top Left Left.
#                       (Firmware older than 2026-12-16: Top Right.)
#
# The A+ only exists in Ploopy's QMK fork (branch "ploopyco/a+"), cloned at
# ~/.local/share/qmk_firmware_ploopy. Upstream QMK doesn't have it yet.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
export QMK_HOME="${QMK_HOME:-$HOME/.local/share/qmk_firmware_ploopy}"
KB=ploopyco/aplus/rev2_001
KM=custom
UF2="ploopyco_aplus_rev2_001_${KM}.uf2"

dest="$QMK_HOME/keyboards/ploopyco/aplus/keymaps/$KM"
rm -rf "$dest"
mkdir -p "$dest"
cp "$HERE/keymaps/$KM/"* "$dest/"

(cd "$QMK_HOME" && qmk compile -kb "$KB" -km "$KM")
cp "$QMK_HOME/$UF2" "$HERE/$UF2"
echo "Built $HERE/$UF2"

if [[ "${1:-}" == "flash" ]]; then
    echo "Waiting for the A+ in bootloader mode (RPI-RP2)..."
    for _ in $(seq 120); do
        [[ -d /Volumes/RPI-RP2 ]] && break
        sleep 1
    done
    [[ -d /Volumes/RPI-RP2 ]] || { echo "RPI-RP2 never appeared" >&2; exit 1; }
    cp "$HERE/$UF2" /Volumes/RPI-RP2/
    echo "Flashed. The A+ restarts by itself."
fi
