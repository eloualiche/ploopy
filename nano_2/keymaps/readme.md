# Ploopy Nano 2 Custom Keymap

A simple, clean keymap for the Ploopy Nano 2 Trackball with just two functions on the single button.

## Button Functions

| Action | Result |
|--------|--------|
| **Click / Tap** | Left click |
| **Hold** | Drag scroll (while held) |

## How It Works

The button uses QMK's `LT()` (Layer Tap) function:
- Tapping the button sends a left mouse click
- Holding the button activates Layer 1, which enables drag scroll mode
- Releasing the button exits drag scroll and returns to normal cursor movement

## Use Cases

- **Primary use**: Dedicated scroll ball alongside your main mouse/trackball
- **Browsing**: Quick scrolling through long documents and web pages
- **Coding**: Navigate through large codebases
- **Reading**: Scroll through PDFs and articles

## Configuration

### Axis Rotation

The trackball is configured for 90° rotation (sideways positioning against keyboard). 

To change rotation, edit `config.h`:

```c
// Options:
#define POINTING_DEVICE_ROTATION_90   // Default - sideways
#define POINTING_DEVICE_ROTATION_180  // Upside down
#define POINTING_DEVICE_ROTATION_270  // Sideways (other direction)
// Or remove the line entirely for no rotation
```

### Scroll Speed

Adjust scroll sensitivity in `config.h`:

```c
#define PLOOPY_DRAGSCROLL_DIVISOR_H 64.0  // Horizontal (higher = slower)
#define PLOOPY_DRAGSCROLL_DIVISOR_V 64.0  // Vertical (higher = slower)
```

## Building

```bash
qmk compile -kb ploopyco/nano_2/rev2_003 -km custom
```

## Flashing

1. Hold the button while plugging in USB
2. Device appears as mass storage drive
3. Drag and drop the `.uf2` file
4. Device auto-reboots with new firmware

## Files

| File | Purpose |
|------|---------|
| `keymap.c` | Button mapping and drag scroll logic |
| `config.h` | Rotation, scroll speed settings |
| `rules.mk` | Enable mouse keys |
