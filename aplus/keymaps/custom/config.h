#pragma once

// DPI steps cycled by SETTINGS > Top Left (same steps as the Adept).
#define PLOOPY_DPI_OPTIONS { 400, 800, 1200, 1600, 2400 }
#define PLOOPY_DPI_DEFAULT 2  // 1200

// Top Right Right: released faster than this without using NAV or the ball
// = a tap (previous app, or the first half of a double tap).
#define TAPPING_TERM 200

// Double clicks. Back / Forward wait this long for a second click (a single
// click is delayed by this much). ~120 is about the floor for reliable doubles.
#define DOUBLE_TAP_MS    220   // measured doubles: 160-170 ms press to press
// Top Right Right: a tap waits this long (after release) for a second tap =
// Mission Control; otherwise it fires "previous app".
#define TR_DOUBLE_TAP_MS 250
// A Top Right Right press only counts as a tap if the ball moved less than this.
#define BALL_TAP_SLOP    20

// Wheel travel per step. One wheel revolution = 5760 units.
#define SCROLL_TICK_SIZE 480   // 12 scroll notches per revolution (factory)
#define NAV_TICK_SIZE    720   //  8 tab/zoom steps per revolution
#define VOLUME_TICK_SIZE 200   // factory volume speed

// Ball scrolling (hold Top Right Right) when the Mac helper isn't running: ball
// counts per wheel step. The board default (0.3 vertical) was far too fast;
// with the helper, smooth ball scrolling is tuned in host/rex_leds.py instead.
#define BALL_SCROLL_DIVISOR 40.0f

// Pointer acceleration (firmware curve; turn OFF macOS "Pointer acceleration").
// Ball speed is measured in sensor counts per ms (at 1200 DPI, 1.2 counts/ms
// = 1 inch/s of ball surface). The gain eases smoothly from MIN to MAX:
//   slower than ACCEL_SPEED_LOW  -> ACCEL_GAIN_MIN (precise aiming)
//   faster than ACCEL_SPEED_HIGH -> ACCEL_GAIN_MAX (cross the screen with less rolling)
#define ACCEL_GAIN_MIN   0.5f   // history: 0.75/2.4 (with macOS accel on), 0.65/2.0
#define ACCEL_GAIN_MAX   2.5f
#define ACCEL_SPEED_LOW  0.4f
#define ACCEL_SPEED_HIGH 4.0f
#define ACCEL_SMOOTHING  0.5f  // 0..1, share of the new speed sample per report

// Rex status LEDs (see host/rex_leds.py).
#define WORKING_PULSE_PERIOD_MS 5000   // working: very slow dark-blue breath
#define BLOCKED_PULSE_MS        10000  // blocked: pulse this long, then solid amber
#define BLOCKED_PULSE_PERIOD_MS 1000
#define ERROR_PULSE_MS          5000   // error: pulse this long, then solid red
#define ERROR_PULSE_PERIOD_MS   200
// Smooth scrolling (Mac side, host/rex_leds.py): wheel motion smaller than
// this (sensor units, 5760 = one turn) is held back so jitter never scrolls.
#define SMOOTH_MIN_UNITS 6
#define HOST_STATUS_TIMEOUT_MS 90000  // helper silent this long -> back to idle blue

// Forget partial wheel travel after this much stillness, so sensor
// jitter never adds up to a phantom step.
#define WHEEL_IDLE_RESET_MS 500
