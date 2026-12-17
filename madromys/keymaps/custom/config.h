#pragma once

// =============================================================================
// DPI OPTIONS
// =============================================================================
// These are the DPI values you can cycle through with the DPI_CONFIG key
#define PLOOPY_DPI_OPTIONS { 400, 800, 1200, 1600, 2400 }
#define PLOOPY_DPI_DEFAULT 2  // Index 2 = 1200 DPI as default

// =============================================================================
// DRAG SCROLL SETTINGS
// =============================================================================
// Invert scroll direction for natural scrolling (finger up = scroll up)
#define PLOOPY_DRAGSCROLL_INVERT

// Divisor controls scroll speed - higher = slower, more precise scrolling
// Default is 8.0, increase if scrolling is too fast
#define PLOOPY_DRAGSCROLL_DIVISOR_H 30.0
#define PLOOPY_DRAGSCROLL_DIVISOR_V 30.0

// Uncomment these for fixed DPI during drag scroll (can make it smoother)
#define PLOOPY_DRAGSCROLL_FIXED
#define PLOOPY_DRAGSCROLL_DPI 100

// =============================================================================
// TAP DANCE TIMING
// =============================================================================
// Time in milliseconds to wait for a second tap
// Lower = faster double-tap needed, but single taps feel more responsive
// Higher = easier to double-tap, but single taps have more delay
#define TAPPING_TERM 200
