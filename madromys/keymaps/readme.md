# Ploopy Madromys/Adept Custom Keymap

A feature-rich keymap for the Ploopy Madromys (Adept) Trackball with 3 layers, tap dance functionality, and Hammerspoon integration for layer indicators.

## Button Layout

```
Physical Layout:
   [Top Left Left]  [Top Left]  [Top Right]  [Top Right Right]
                 [Bottom Left]  [Bottom Right]
```

## Layers Overview

| Layer | Name | Purpose |
|-------|------|---------|
| 0 | Default | Daily use with copy/paste and tap dance features |
| 1 | Clean | Standard mouse, minimal tap dance, instant response |
| 2 | macOS | Window management shortcuts |

---

## Layer 0: Default

Optimized for productivity with copy/paste and advanced tap dance.

| Button | Tap | Double-Tap | Triple-Tap | Hold |
|--------|-----|------------|------------|------|
| Top Left Left | Left click | **Selection mode** (lock click) | Cancel all + Esc | Hold click |
| Top Left | Copy (Cmd+C) | - | - | - |
| Top Right | Paste (Cmd+V) | **Drag scroll** | Cancel all + Esc | - |
| Top Right Right | Right click | - | - | - |
| Bottom Left | Left click | **Drag scroll** | Cancel all + Esc | Hold click |
| Bottom Right | Cycle layer | - | - | - |

### Selection Mode
Double-tap Top Left Left to lock left click down. Move trackball to select text or drag items. Double-tap again to release.

### Drag Scroll
Double-tap Bottom Left or Top Right to toggle scroll mode. Trackball movement becomes scrolling instead of cursor movement. Double-tap again to exit.

---

## Layer 1: Clean Mode

Standard mouse operation with minimal tap dance. Best for gaming or when you need instant response.

| Button | Tap | Double-Tap | Hold |
|--------|-----|------------|------|
| Top Left Left | Back | **Middle click** (close tabs) | Hold back |
| Top Left | Forward | - | - |
| Top Right | **Drag scroll toggle** | - | - |
| Top Right Right | Right click | Cancel all + Esc | Hold click |
| Bottom Left | Left click | - | - |
| Bottom Right | Cycle layer | Cancel + Clean layer | - |

---

## Layer 2: macOS Window Management

Dedicated shortcuts for managing windows on macOS.

| Button | Tap | Double-Tap | Hold |
|--------|-----|------------|------|
| Top Left Left | **Mission Control** | - | - |
| Top Left | Switch to previous app (Cmd+Tab) | **App Switcher** (hold Cmd) | - |
| Top Right | Cycle windows of same app (Cmd+`) | - | - |
| Top Right Right | Show Desktop (F11) | - | - |
| Bottom Left | Left click | **Selection mode** (for dragging windows) | Hold click |
| Bottom Right | Cycle layer | - | - |

### App Switcher
- **Single tap**: Quick switch to previous app
- **Double tap**: Opens app switcher with Cmd held. Move trackball to highlight app, then left click to select.

---

## Special Features

### Cancel All Modes
Triple-tap on any tap-dance left click button, or double-tap the right click on Layer 1 to:
- Exit selection mode (release locked click)
- Exit drag scroll mode
- Close app switcher
- Send Escape key

### Hammerspoon Integration
Layer changes send keyboard shortcuts that Hammerspoon can detect:
- Layer 0 (Default): `Ctrl+Shift+Alt+F17`
- Layer 1 (Clean): `Ctrl+Shift+Alt+F18`
- Layer 2 (macOS): `Ctrl+Shift+Alt+F19`

Add this to your `~/.hammerspoon/init.lua`:

```lua
-- Ploopy Mouse Layer Indicator
local layerAlert = nil

local function showLayerAlert(layerName, layerColor)
    if layerAlert then
        hs.alert.closeSpecific(layerAlert)
    end
    hs.alert.defaultStyle.fillColor = layerColor
    hs.alert.defaultStyle.textColor = { white = 1, alpha = 1 }
    hs.alert.defaultStyle.textSize = 24
    layerAlert = hs.alert.show("🖲 " .. layerName, 1.5)
end

hs.hotkey.bind({"ctrl", "shift", "alt"}, "F17", function()
    showLayerAlert("Default", { red = 0.2, green = 0.6, blue = 0.2, alpha = 0.9 })
end)

hs.hotkey.bind({"ctrl", "shift", "alt"}, "F18", function()
    showLayerAlert("Clean Mode", { red = 0.2, green = 0.4, blue = 0.8, alpha = 0.9 })
end)

hs.hotkey.bind({"ctrl", "shift", "alt"}, "F19", function()
    showLayerAlert("Window Mgmt", { red = 0.6, green = 0.2, blue = 0.7, alpha = 0.9 })
end)
```

---

## Configuration

### Drag Scroll Speed
Edit `config.h` to adjust scroll sensitivity:

```c
#define PLOOPY_DRAGSCROLL_DIVISOR_H 30.0  // Horizontal (higher = slower)
#define PLOOPY_DRAGSCROLL_DIVISOR_V 30.0  // Vertical (higher = slower)
```

### Tap Dance Timing
Adjust double-tap window in `config.h`:

```c
#define TAPPING_TERM 200  // milliseconds
```

### DPI Options
Customize available DPI values:

```c
#define PLOOPY_DPI_OPTIONS { 400, 800, 1200, 1600, 2400 }
#define PLOOPY_DPI_DEFAULT 2  // Index (0-based), so 1200 DPI
```

---

## Building

```bash
qmk compile -kb ploopyco/madromys/rev1_001 -km custom
```

## Flashing

1. Connect boot vias with paperclip/tweezers while plugging in USB
2. Device appears as mass storage drive
3. Drag and drop the `.uf2` file
4. Device auto-reboots with new firmware

---

## Files

| File | Purpose |
|------|---------|
| `keymap.c` | Layer definitions and tap dance logic |
| `config.h` | DPI, scroll speed, timing settings |
| `rules.mk` | Enable tap dance, mouse keys, VIA |

---

## Quick Reference Card

```
LAYER 0 (Default) - Green
┌─────────────┬─────────┬─────────┬─────────────┐
│ L-Click     │ Copy    │ Paste   │ R-Click     │
│ 2x=Select   │         │ 2x=Scrl │             │
├─────────────┴────┬────┴─────────┴─────────────┤
│ L-Click          │ Layer Cycle               │
│ 2x=Scroll        │                           │
└──────────────────┴───────────────────────────┘

LAYER 1 (Clean) - Blue
┌─────────────┬─────────┬─────────┬─────────────┐
│ Back        │ Forward │ Drag    │ R-Click     │
│ 2x=Middle   │         │ Scroll  │ 2x=Cancel   │
├─────────────┴────┬────┴─────────┴─────────────┤
│ L-Click          │ Layer Cycle               │
│                  │ 2x=Cancel+Clean           │
└──────────────────┴───────────────────────────┘

LAYER 2 (macOS) - Purple
┌─────────────┬─────────┬─────────┬─────────────┐
│ Mission     │ App     │ Cmd+`   │ Show        │
│ Control     │ Switch  │ Windows │ Desktop     │
├─────────────┴────┬────┴─────────┴─────────────┤
│ L-Click          │ Layer Cycle               │
│ 2x=Select        │                           │
└──────────────────┴───────────────────────────┘
```
