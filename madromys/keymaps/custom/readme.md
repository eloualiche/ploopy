# Custom Ploopy Madromys/Adept Keymap

## Features
- **Layer Cycling**: Bottom right button cycles through 2 layers
- **Tap Dance**: Double-tap buttons for special functions
- **Selection Mode**: Double-tap to lock left click for text selection
- **App Switcher**: Double-tap to hold Cmd and cycle through apps with trackball

## Layers

### Layer 0 (Browser/Navigation)
- Top Left Left: Left click / Double-tap = selection mode (locks click)
- Top Left: Back / Double-tap = middle click (close tabs)
- Top Right: Toggle drag scroll
- Top Right Right: Right click / Double-tap = cancel all + escape
- Bottom Left: Left click
- Bottom Right: Cycle layers / Double-tap = cancel + reset to layer 0

### Layer 1 (macOS Window Management)
- Top Left Left: Mission Control
- Top Left: App Switch (tap = prev app, double-tap = hold Cmd to cycle)
- Top Right: Cmd+` (cycle windows of same app)
- Top Right Right: Show Desktop (F11)
- Bottom Left: Left click / Double-tap = lock click for window dragging
- Bottom Right: Cycle layers / Double-tap = cancel + reset to layer 0

## Special Features

### Selection Mode
Double-tap the top left left button to lock the left click. This allows you to select text by moving the trackball without holding the button. Double-tap again to release.

### App Switcher (Layer 1)
- Single tap: Quick switch to previous app (Cmd+Tab)
- Double tap: Opens app switcher with Cmd held - use trackball to highlight apps, then click to select

### Cancel All
Double-tap the right click button (or triple-tap selection/drag buttons) to:
- Release any locked clicks
- Exit drag scroll mode
- Close app switcher
- Send Escape key

## Building
```bash
qmk compile -kb ploopyco/madromys -km custom
```

## Archived Layer
The original Layer 0 with Copy/Paste functionality is preserved as a comment in keymap.c if you want to restore it later.
