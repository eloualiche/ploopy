# ploopy

Custom QMK keymaps for three [Ploopy](https://ploopy.co) trackballs, plus a
macOS helper for the A+. Each folder holds one device's files and gets copied
into a QMK tree to build.

| Folder     | Device         | QMK tree                                                  |
|------------|----------------|-----------------------------------------------------------|
| `aplus/`   | Ploopy A+      | Ploopy's QMK fork, branch `ploopyco/a+` (not upstream yet) |
| `madromys/`| Madromys/Adept | upstream QMK                                              |
| `nano_2/`  | Nano 2         | upstream QMK                                              |

## A+

- `keymaps/custom/keymap.c`: the layout. The header comment shows every button
  on each layer.
- `build.sh`: copies the keymap into the fork and compiles it. `./build.sh flash`
  also copies the firmware onto the A+ once it's in bootloader mode.
- `cheatsheet.html` / `cheatsheet.pdf`: a printable reference card.
- `agent/`: the macOS helper, `ploopy-agent` (Swift). It talks to the A+ over
  raw HID to:
  - turn wheel and ball motion into smooth, trackpad-style scrolling, with an
    acceleration curve on the ball;
  - switch desktops (through InstantSpaceSwitcher's CLI when it's installed);
  - show Rex terminal status (working, done, blocked, error) on the A+ LEDs.

  See `agent/README.md` for install, permission and tuning.
- `host/led_test.sh`: walks the LEDs through every status.

The firmware works without the helper: wheels and ball scrolling fall back to
ordinary scroll-wheel steps.

## License

GPL-2.0-or-later, like QMK, which the keymaps build on. See `LICENSE`.
