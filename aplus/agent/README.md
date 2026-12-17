# ploopy-agent

The macOS helper for the Ploopy A+: one signed Swift binary that talks to the
A+ over raw HID (usage page `0xFF60`) and

- turns wheel and ball motion into smooth, trackpad-style scrolling (with
  began/changed/ended phases, so apps rubber-band at edges);
- switches desktops when the A+ asks (InstantSpaceSwitcher's `ISSCli` when it
  is installed, else the Dock swipe a trackpad sends);
- shows Rex terminal status on the LEDs:
  blocked > error > done > working > idle.

When the agent is not running, the firmware falls back to ordinary
scroll-wheel steps after at most 90 s; when it stops cleanly, at once.

## Build and install

```sh
./install.sh            # build, sign, install to ~/.local/libexec/ploopy-agent
./install.sh --launchd  # also (re)load the LaunchAgent io.github.eloualiche.ploopy-agent
swift test              # unit tests (scroll engine, reports, Rex status, config, subprocesses)
```

The agent needs permission to post input events (System Settings > Privacy &
Security; the pane is named "Accessibility" or, on recent macOS, "Device
Control and Data Access"). macOS asks on first run.

**Signing keeps that permission across rebuilds.** `install.sh` signs with
`$PLOOPY_SIGN_IDENTITY`, else the identity saved in
`~/.config/ploopy/sign-identity`, else your first "Apple Development"
identity. The designated requirement then names the certificate, not the
binary's hash, and the installer refuses a build that would not satisfy the
installed one's requirement.

Logs: `~/Library/Logs/ploopy-rex-leds.log`.
Other commands: `ploopy-agent check` (permission, current Space),
`ploopy-agent left|right` (test the Dock swipe).

## Tuning

`~/.config/ploopy/ploopy.json`, read at startup; every key is optional.
After editing: `launchctl kickstart -k gui/$(id -u)/io.github.eloualiche.ploopy-agent`.
An out-of-range value is logged and replaced by its default.

```json
{ "scroll": { "ballAccel": 0.7, "ballGainMax": 20 } }
```

Wheels (speeds in sensor units per ms; 5760 units = one turn):

| Key | Default | Range | Meaning |
|---|---|---|---|
| `pxPerUnit` | 0.08 | (0, 10] | slow rolling: one turn ~ 460 px |
| `gainMax` | 3.5 | [1, 50] | fast spins scroll up to this many times further |
| `speedLow` | 2.5 | [0, 1000), < `speedHigh` | below this, gain 1 (if not below `speedHigh`, both reset) |
| `speedHigh` | 15 | (0, 1000] | at/above this, full gain (S-curve between) |
| `releaseS` | 0.05 | (0, 1] | no motion this long = fingers off |
| `leftWheelMomentum` | false | | left wheel (vertical) glides after a fast roll |
| `rightWheelMomentum` | true | | right wheel (horizontal) glides after a fast roll |
| `momentumShare` | 0.4 | (0, 1] | share of the release speed that glides |
| `momentumMinSpeed` | 6 | [0.5, 1000] | px per 8 ms frame: only faster rolls glide |
| `momentumDecay` | 0.92 | [0, 0.98] | per 8 ms frame (~0.3 s glide); a glide never lasts over 3 s |
| `signY`, `signX` | 1 | ±1 | flip a direction |

Ball, while Top Right Right is held (speeds in counts per ms; 1200 counts = one
inch at 1200 DPI). Gain is a power curve on the smoothed speed `s`:
`1 + ballAccel × (s − ballSpeedLow)^ballAccelExponent`, capped at `ballGainMax`.

| Key | Default | Range | Meaning |
|---|---|---|---|
| `ballPxPerCount` | 0.15 | (0, 10] | slow rolling: one inch ~ 180 px |
| `ballSpeedLow` | 0.6 | [0, 100] | acceleration starts here (~0.5 in/s) |
| `ballAccel` | 0.5 | [0, 100] | strength |
| `ballAccelExponent` | 1.5 | [1, 3] | steepness: 1 linear, 2 quadratic |
| `ballGainMax` | 15 | [1, 100] | cap |
| `ballSpeedSmoothing` | 0.35 | (0, 1] | share of each new speed sample |
| `ballMomentum` | false | | glide after ball scrolling |

`onlyApp` (string): count only Rex statuses from this app (the LED test uses
`ledtest`; the `PLOOPY_LEDS_ONLY_APP` environment variable does the same).

## Test the LEDs

`../host/led_test.sh` pauses the LaunchAgent, runs the agent against a
throwaway Rex session, and walks the LEDs through every status.

## Uninstall

```sh
launchctl bootout gui/$(id -u)/io.github.eloualiche.ploopy-agent
rm ~/Library/LaunchAgents/io.github.eloualiche.ploopy-agent.plist ~/.local/libexec/ploopy-agent
```
