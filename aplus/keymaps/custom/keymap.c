/* Ploopy A+ keymap (macOS: browser, Rex, 3-4 desktops)
 *
 * Principles:
 *  - Left / right click never wait on a tap-dance. Back and Forward wait
 *    DOUBLE_TAP_MS (220 ms) to see whether a second click follows.
 *  - Layers are held, not toggled: no mode to get stuck in.
 *  - Holding Top Right Right turns the wheels into navigation (zoom, tabs).
 *
 *  BASE                        NAV (hold Top Right Right)   SETTINGS (NAV + right wheel click)
 *  TLL  Left click             Left click                   Bootloader (flash mode)
 *  TL   Back / x2: reopen tab  Previous desktop (via Mac)   DPI step (blinks 1-5x)
 *  TR   Forward / x2: copy     Next desktop (via Mac)       LED brightness
 *  TRR  hold: NAV + ball scrolls / tap: prev app (Cmd+Tab)  Exit settings
 *       x2: Mission Control
 *  BL   Left click             Drag lock on/off             Left click
 *  BR   Right click            Next Rex pane (Cmd+])        -
 *  L wheel        vertical scroll   prev/next tab (Shift+Cmd+[ / ])  volume
 *  L wheel click  middle click      reset zoom (Cmd+0)      -
 *  R wheel        horizontal scroll zoom (Cmd+= / Cmd+-)    volume
 *  R wheel click  last tab (Ctrl+Tab)  enter SETTINGS       exit settings
 *
 * LEDs: see the LEDs section below (Rex status from the Mac + layer colours).
 */

#include QMK_KEYBOARD_H
#include <math.h>
#include "rgblight.h"
#include "raw_hid.h"
#include "../../../common/tmag5273wheel.h"

enum layers { L_BASE = 0, L_NAV, L_SET };

enum custom_keycodes {
    NAV_KEY = SAFE_RANGE, // hold = NAV layer + the ball scrolls (smooth, via
                          //   the Mac helper); tap = previous app (after
                          //   TR_DOUBLE_TAP_MS); double tap = Mission Control
    DRAG_LOCK,            // latch the left button down / release it
    SET_TOGGLE,           // enter / leave SETTINGS
    LED_STEP,             // cycle LED brightness
    DPI_STEP,             // cycle DPI and blink the new step number
    DESK_PREV,            // ask the Mac helper to switch one desktop left
    DESK_NEXT,            //   ... or right (a real Dock swipe, no shortcut)
    BACK_DBL,             // Back; double click: reopen closed tab
    FWD_DBL,              // Forward; double click: copy
};

#define PREV_APP  G(KC_TAB)
#define PANE_NEXT G(KC_RBRC)
#define TAB_NEXT  S(G(KC_RBRC))
#define TAB_PREV  S(G(KC_LBRC))
#define TAB_LAST  C(KC_TAB)
#define ZOOM_IN   G(KC_EQL)
#define ZOOM_OUT  G(KC_MINS)
#define ZOOM_RST  G(KC_0)
#define REOPEN_TAB S(G(KC_T))
#define COPY       G(KC_C)

// clang-format off
// Order: Top Left Left, Top Left, Top Right, Top Right Right,
//        Bottom Left, Bottom Right, Left wheel click, Right wheel click
const uint16_t PROGMEM keymaps[][MATRIX_ROWS][MATRIX_COLS] = {
    [L_BASE] = LAYOUT( MS_BTN1,     BACK_DBL,  FWD_DBL,   NAV_KEY,
                       MS_BTN1,     MS_BTN2,
                       MS_BTN3,     TAB_LAST ),
    [L_NAV]  = LAYOUT( _______,     DESK_PREV, DESK_NEXT, _______,
                       DRAG_LOCK,   PANE_NEXT,
                       ZOOM_RST,    SET_TOGGLE ),
    [L_SET]  = LAYOUT( QK_BOOT,     DPI_STEP,  LED_STEP,  SET_TOGGLE,
                       MS_BTN1,     XXXXXXX,
                       XXXXXXX,     SET_TOGGLE ),
};
// clang-format on

/* ------------------------------------------------------- persistent state */

#define USER_CONFIG_MAGIC 0xA7 // anything else = factory data, reinitialise

typedef union {
    uint32_t raw;
    struct {
        uint8_t magic;
        uint8_t led_brightness; // 1..4
    };
} user_config_t;

static user_config_t user_config;

void eeconfig_init_user(void) {
    user_config.raw            = 0;
    user_config.magic          = USER_CONFIG_MAGIC;
    user_config.led_brightness = 2;
    eeconfig_update_user(user_config.raw);
}

/* ----------------------------------------------------------------- state */

static bool     drag_locked          = false;
static bool     swallow_btn1_release = false;
static bool     nav_used             = false;
static bool     ball_scrolling       = false;
static uint16_t ball_travel          = 0; // ball counts moved during this NAV hold

/* ---------------------------------------------------------- double clicks
 * Back / Forward: the first click is held back DOUBLE_TAP_MS; a second click
 * on the same button in that time does the double action instead. Any other
 * button press settles a waiting click first, so order is kept.
 * Top Right Right (NAV): a quick tap that used nothing (no other button, wheel
 * or ball travel) is held back TR_DOUBLE_TAP_MS, then = previous app; a second
 * press in that time = Mission Control instead (that press doesn't enter NAV).
 */
static uint16_t dbl_key    = 0; // BACK_DBL / FWD_DBL waiting for a 2nd click
static uint16_t dbl_timer  = 0;
static uint16_t dbl_last[2] = {0, 0}; // last press of Back / Forward, for the log
static bool     tr_tapped  = false; // NAV tap waiting: previous app or a double
static bool     tr_swallow = false;
static uint16_t tr_timer   = 0;

static void dbl_flush(void) {
    if (dbl_key) {
        tap_code_delay(dbl_key == BACK_DBL ? MS_BTN4 : MS_BTN5, 10);
        dbl_key = 0;
    }
}

static void tr_flush(void) {
    if (tr_tapped) {
        tr_tapped = false;
        tap_code16(PREV_APP);
    }
}
static uint16_t nav_timer            = 0;

/* ------------------------------------------------------------------ LEDs
 *
 * The firmware draws both LEDs itself, highest priority first:
 *   Settings layer  magenta
 *   option blink    white flashes (DPI / brightness change)
 *   drag lock       white
 *   NAV held        cyan
 *   Rex status, sent by the Mac helper (host/rex_leds.py) over raw HID:
 *     blocked  amber, pulsing (1 s) for 10 s, then solid
 *     error    red, pulsing very fast for 5 s, then solid
 *     done     green
 *     working  dark blue, very slow pulse
 *     idle     blue
 * If the helper goes quiet for HOST_STATUS_TIMEOUT_MS the status falls back
 * to idle, so a crashed helper can't leave a stale colour behind.
 */

enum host_status { ST_IDLE = 0, ST_WORKING, ST_DONE, ST_BLOCKED, ST_ERROR, ST_COUNT };

static uint8_t  host_status      = ST_IDLE;
static bool     host_smooth      = false; // helper asked for raw wheel data
static uint32_t host_status_time = 0;
static uint32_t flash_start      = 0; // when blocked/error began
static uint8_t  blink_phases     = 0; // counts down; even = lit
static uint32_t blink_time       = 0;
static uint32_t last_led_hsv     = 0xFFFFFFFF;

static void blink(uint8_t times) {
    blink_phases = times * 2;
    blink_time   = timer_read32();
}

// Smooth 0..255..0 wave over `period` ms, eased so the dim end lingers.
static uint8_t pulse(uint32_t t, uint16_t period) {
    uint32_t phase = t % period;
    uint32_t tri   = phase < period / 2 ? phase * 510 / period : (period - phase) * 510 / period;
    if (tri > 255) tri = 255;
    return (uint8_t)(tri * tri / 255);
}

// Scale `top` down to somewhere between `floor_pct`% and 100% by wave w.
static uint8_t pulse_level(uint8_t top, uint8_t floor_pct, uint8_t w) {
    uint16_t lo = (uint16_t)top * floor_pct / 100;
    return (uint8_t)(lo + (uint16_t)(top - lo) * w / 255);
}

static uint32_t last_render = 0;

static void render_leds(void) {
    uint32_t now   = timer_read32();
    uint8_t  value = RGBLIGHT_VAL_STEP * user_config.led_brightness;
    uint8_t  h = 0, s = 0, v = value;
    bool     lit = true;

    if (host_status != ST_IDLE && TIMER_DIFF_32(now, host_status_time) > HOST_STATUS_TIMEOUT_MS) {
        host_status = ST_IDLE;
    }
    if (blink_phases && TIMER_DIFF_32(now, blink_time) >= OPTION_CHANGE_BLINK_TIMEOUT) {
        blink_phases--;
        blink_time = now;
    }
    uint32_t since_change = TIMER_DIFF_32(now, flash_start);

    if (layer_state_is(L_SET) && !blink_phases) {
        h = 213; s = 255;                           // magenta
    } else if (blink_phases) {
        h = 0; s = 0; lit = (blink_phases % 2) == 0; // white flashes
    } else if (drag_locked) {
        h = 0; s = 0;                               // white
    } else if (layer_state_is(L_NAV)) {
        h = 128; s = 255;                           // cyan
    } else {
        switch (host_status) {
            case ST_BLOCKED:
                h = 22; s = 255;                    // amber
                if (since_change < BLOCKED_PULSE_MS) v = pulse_level(value, 10, pulse(since_change, BLOCKED_PULSE_PERIOD_MS));
                break;
            case ST_ERROR:
                h = 0; s = 255;                     // red
                if (since_change < ERROR_PULSE_MS) v = pulse_level(value, 5, pulse(since_change, ERROR_PULSE_PERIOD_MS));
                break;
            case ST_DONE:
                h = 85; s = 255;                    // green
                break;
            case ST_WORKING:
                h = 170; s = 255;                   // dark blue, slow breath
                v = pulse_level(value / 2 < 24 ? 24 : value / 2, 25, pulse(now, WORKING_PULSE_PERIOD_MS));
                break;
            default:
                h = 180; s = 220;                   // blue
                break;
        }
    }
    if (!lit) v = 0;

    uint32_t hsv = ((uint32_t)h << 16) | ((uint32_t)s << 8) | v;
    if (hsv != last_led_hsv) {
        last_led_hsv = hsv;
        rgblight_sethsv_noeeprom(h, s, v);
    }
}

static void update_leds(layer_state_t state) {
    (void)state;
    render_leds();
}

void housekeeping_task_user(void) {
    if (dbl_key && timer_elapsed(dbl_timer) >= DOUBLE_TAP_MS) {
        dbl_flush();
    }
    if (tr_tapped && timer_elapsed(tr_timer) >= TR_DOUBLE_TAP_MS) {
        tr_flush();
    }
    // ~60 fps is plenty for smooth pulses.
    if (TIMER_DIFF_32(timer_read32(), last_render) >= 16) {
        last_render = timer_read32();
        render_leds();
    }
}

layer_state_t layer_state_set_user(layer_state_t state) {
    // layer_state isn't updated yet when this runs; render on the next tick.
    return state;
}

/* Raw HID from the Mac helper: 32-byte reports, data[0] = 'P'.
 *   'P' 0x01 <status> <smooth>   set Rex status (also the heartbeat);
 *                                smooth = 1: send raw wheel motion (below)
 * And to it:
 *   'P' 0x02 <0|1>      switch desktop left / right
 *   'P' 0x03 <v lo> <v hi> <h lo> <h hi>   base-layer wheel motion, int16
 *        sensor units (5760 = one turn); v > 0 = down, h > 0 = right
 */
static void send_to_host(uint8_t cmd, uint8_t arg) {
    uint8_t report[32] = {'P', cmd, arg};
    raw_hid_send(report, sizeof(report));
}

void raw_hid_receive(uint8_t *data, uint8_t length) {
    if (length < 3 || data[0] != 'P') {
        return;
    }
    if (data[1] == 0x01 && data[2] < ST_COUNT) {
        uint8_t status = data[2];
        if (status != host_status && (status == ST_BLOCKED || status == ST_ERROR)) {
            flash_start = timer_read32();
        }
        host_status      = status;
        host_status_time = timer_read32();
        host_smooth      = length >= 4 && data[3] == 1;
    }
}

/* --------------------------------------------------------- init (wheels) */

static uint16_t lwheel_pos = 0;
static uint16_t rwheel_pos = 0;

void keyboard_pre_init_user(void) {
    gpio_set_pin_output_push_pull(TMAG5273_D0_PWR_PIN);
    gpio_set_pin_output_push_pull(TMAG5273_D1_PWR_PIN);
    gpio_write_pin_low(TMAG5273_D0_PWR_PIN);
    gpio_write_pin_low(TMAG5273_D1_PWR_PIN);
}

void keyboard_post_init_user(void) {
    tmag5273_init();

    gpio_write_pin_high(TMAG5273_D0_PWR_PIN); // left wheel
    wait_us(370);
    tmag5273_init_device(TMAG5273_D0_I2C_ADDRESS);
    wait_ms(20);
    lwheel_pos = tmag5273_get_angle(TMAG5273_D0_I2C_ADDRESS);

    gpio_write_pin_high(TMAG5273_D1_PWR_PIN); // right wheel
    wait_us(370);
    tmag5273_init_device(TMAG5273_D1_I2C_ADDRESS);
    wait_ms(20);
    rwheel_pos = tmag5273_get_angle(TMAG5273_D1_I2C_ADDRESS);

    user_config.raw = eeconfig_read_user();
    if (user_config.magic != USER_CONFIG_MAGIC || user_config.led_brightness < 1 || user_config.led_brightness > 4) {
        eeconfig_init_user();
    }

    rgblight_enable_noeeprom();
    rgblight_mode_noeeprom(RGBLIGHT_MODE_STATIC_LIGHT);
    update_leds(layer_state);
}

/* --------------------------------------------------------------- buttons */

bool process_record_user(uint16_t keycode, keyrecord_t *record) {
    bool pressed = record->event.pressed;

    if (pressed && dbl_key && keycode != dbl_key) {
        dbl_flush();
    }
    if (pressed && tr_tapped && keycode != NAV_KEY) {
        tr_flush();
    }

    // Anything pressed while NAV is held means Top Right Right was a hold, not a tap.
    if (pressed && keycode != NAV_KEY && layer_state_is(L_NAV)) {
        nav_used = true;
    }

    switch (keycode) {
        case NAV_KEY:
            if (pressed) {
                if (tr_tapped && timer_elapsed(tr_timer) < TR_DOUBLE_TAP_MS) {
                    tr_tapped  = false;
                    tr_swallow = true;
                    tap_code_delay(KC_MCTL, 10);
                    return false;
                }
                tr_flush(); // (only if housekeeping hasn't fired it yet)
                nav_used       = false;
                nav_timer      = timer_read();
                ball_scrolling = true;
                ball_travel    = 0;
                layer_on(L_NAV);
            } else {
                if (tr_swallow) {
                    tr_swallow = false;
                    return false;
                }
                layer_off(L_NAV);
                ball_scrolling = false;
                tr_tapped      = !nav_used && timer_elapsed(nav_timer) < TAPPING_TERM && ball_travel < BALL_TAP_SLOP;
                tr_timer       = timer_read();
            }
            return false;

        case MS_BTN1:
            // A click while drag-locked just releases the lock.
            if (pressed && drag_locked) {
                unregister_code16(MS_BTN1);
                drag_locked          = false;
                swallow_btn1_release = true;
                update_leds(layer_state);
                return false;
            }
            if (!pressed && swallow_btn1_release) {
                swallow_btn1_release = false;
                return false;
            }
            return true;

        case DRAG_LOCK:
            if (pressed) {
                drag_locked = !drag_locked;
                if (drag_locked) {
                    register_code16(MS_BTN1);
                } else {
                    unregister_code16(MS_BTN1);
                }
                update_leds(layer_state);
            }
            return false;

        case SET_TOGGLE:
            if (pressed) {
                if (layer_state_is(L_SET)) {
                    layer_off(L_SET);
                } else {
                    layer_on(L_SET);
                }
            }
            return false;

        case BACK_DBL:
        case FWD_DBL:
            if (pressed) {
                uint8_t  i     = keycode == FWD_DBL;
                uint16_t since = timer_elapsed(dbl_last[i]);
                bool     dbl   = dbl_key == keycode && timer_elapsed(dbl_timer) < DOUBLE_TAP_MS;
                dbl_last[i]    = timer_read();
                if (since < 1000) {
                    // Tell the Mac helper, for its log: 'P' 0x05 <btn> <double> <ms lo> <ms hi>
                    uint8_t report[32] = {'P', 0x05, i, dbl, (uint8_t)since, (uint8_t)(since >> 8)};
                    raw_hid_send(report, sizeof(report));
                }
                if (dbl) {
                    dbl_key = 0;
                    tap_code16(keycode == BACK_DBL ? REOPEN_TAB : COPY);
                } else {
                    dbl_key   = keycode;
                    dbl_timer = timer_read();
                }
            }
            return false;

        case DESK_PREV:
        case DESK_NEXT:
            if (pressed) {
                send_to_host(0x02, keycode == DESK_NEXT);
            }
            return false;

        case DPI_STEP:
            if (pressed) {
                cycle_dpi();
                blink(keyboard_config.dpi_config + 1);
            }
            return false;

        case LED_STEP:
            if (pressed) {
                user_config.led_brightness = user_config.led_brightness >= 4 ? 1 : user_config.led_brightness + 1;
                eeconfig_update_user(user_config.raw);
                rgblight_sethsv_noeeprom(0, 0, RGBLIGHT_VAL_STEP * user_config.led_brightness);
                blink(1);
            }
            return false;
    }
    return true;
}

/* ---------------------------------------------------------------- wheels */

static int16_t  lwheel_acc = 0, rwheel_acc = 0;
static int16_t  lsmooth_acc = 0, rsmooth_acc = 0;

// Smooth scrolling is done on the Mac while the helper is alive and asks for it.
static bool smooth_scroll_active(void) {
    return host_smooth && TIMER_DIFF_32(timer_read32(), host_status_time) < HOST_STATUS_TIMEOUT_MS;
}

static void send_wheel_motion(int16_t v, int16_t h) {
    uint8_t report[32] = {'P', 0x03, (uint8_t)v, (uint8_t)(v >> 8), (uint8_t)h, (uint8_t)(h >> 8)};
    raw_hid_send(report, sizeof(report));
}
static uint32_t lwheel_idle = 0, rwheel_idle = 0;
static uint32_t last_wheel_read = 0;

// Accumulate travel; return +1/-1 once a full step has built up.
static int8_t wheel_step(int16_t *acc, int16_t delta, int16_t step_size) {
    *acc += delta;
    if (*acc > step_size) {
        *acc = 0;
        return 1;
    }
    if (*acc < -step_size) {
        *acc = 0;
        return -1;
    }
    return 0;
}

// For scrolling: whole notches rolled since last time, keeping the remainder
// so the notch rhythm matches the wheel exactly (no dropped or bunched ticks).
static int8_t wheel_notches(int16_t *acc, int16_t delta, int16_t step_size) {
    *acc += delta;
    int16_t n = *acc / step_size;
    if (n > 8) n = 8;
    if (n < -8) n = -8;
    *acc -= n * step_size;
    return (int8_t)n;
}

static void track_idle(int16_t delta, uint32_t elapsed, uint32_t *idle, int16_t *acc) {
    if (abs(delta) > 2) {
        *idle = 0;
    } else if (*idle < WHEEL_IDLE_RESET_MS) {
        *idle += elapsed;
        if (*idle >= WHEEL_IDLE_RESET_MS) {
            *acc = 0;
        }
    }
}

/* --------------------------------------------------- pointer acceleration */

static float    accel_speed = 0, accel_carry_x = 0, accel_carry_y = 0;
static uint32_t accel_last  = 0;

static void apply_accel(report_mouse_t *r) {
    if (r->x == 0 && r->y == 0) {
        return;
    }
    // Speed between moving reports; a long pause counts as a slow start.
    uint32_t now = timer_read32();
    uint32_t dt  = TIMER_DIFF_32(now, accel_last);
    accel_last   = now;
    if (dt < 1) dt = 1;
    if (dt > 50) {
        dt            = 50;
        accel_speed   = 0;
        accel_carry_x = accel_carry_y = 0;
    }
    float x     = r->x, y = r->y;
    float speed = sqrtf(x * x + y * y) / (float)dt;
    accel_speed += ACCEL_SMOOTHING * (speed - accel_speed);

    float t = (accel_speed - ACCEL_SPEED_LOW) / (ACCEL_SPEED_HIGH - ACCEL_SPEED_LOW);
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    float gain = ACCEL_GAIN_MIN + (ACCEL_GAIN_MAX - ACCEL_GAIN_MIN) * t * t * (3 - 2 * t);

    // Keep the fractional remainder so slow movement isn't lost to rounding.
    float fx = x * gain + accel_carry_x;
    float fy = y * gain + accel_carry_y;
    int16_t ox = (int16_t)fx, oy = (int16_t)fy;
    accel_carry_x = fx - ox;
    accel_carry_y = fy - oy;
    r->x = ox;
    r->y = oy;
}

/* ----------------------------------------------------------- ball scroll
 * While Top Right Right (NAV) is held the ball scrolls instead of moving the pointer.
 * With the Mac helper alive, raw ball counts go to it ('P' 0x04 y x) and it
 * turns them into smooth pixel scrolling (tuned in host/rex_leds.py).
 * Without it, counts are divided down into ordinary wheel steps.
 */

static float    ball_acc_v = 0, ball_acc_h = 0;
static int16_t  ball_pend_y = 0, ball_pend_x = 0;
static uint32_t ball_last_send = 0;

static void ball_scroll(report_mouse_t *r) {
    int16_t x = r->x, y = r->y; // y > 0 = ball rolled down
    r->x = r->y = 0;
    uint16_t moved = abs(x) + abs(y);
    ball_travel    = ball_travel > 60000 - moved ? 60000 : ball_travel + moved;
    if (smooth_scroll_active()) {
        // Batch to one report per 8 ms frame, the helper's own frame rate.
        ball_pend_y += y;
        ball_pend_x += x;
        if ((ball_pend_y || ball_pend_x) && TIMER_DIFF_32(timer_read32(), ball_last_send) >= 8) {
            uint8_t report[32] = {'P', 0x04, (uint8_t)ball_pend_y, (uint8_t)(ball_pend_y >> 8), (uint8_t)ball_pend_x, (uint8_t)(ball_pend_x >> 8)};
            raw_hid_send(report, sizeof(report));
            ball_pend_y = ball_pend_x = 0;
            ball_last_send = timer_read32();
        }
        return;
    }
    if (x == 0 && y == 0) {
        return;
    }
    ball_acc_v += (float)y / BALL_SCROLL_DIVISOR;
    ball_acc_h += (float)x / BALL_SCROLL_DIVISOR;
    int8_t v = (int8_t)ball_acc_v, h = (int8_t)ball_acc_h;
    ball_acc_v -= v;
    ball_acc_h -= h;
    r->v = -v; // ball down = scroll down
    r->h = h;
}

/* ---------------------------------------------------------------- main */

report_mouse_t pointing_device_task_user(report_mouse_t mouse_report) {
    if (ball_scrolling) {
        ball_scroll(&mouse_report);
    } else {
        ball_acc_v = ball_acc_h = 0;
        ball_pend_y = ball_pend_x = 0;
        apply_accel(&mouse_report);
    }

    uint32_t elapsed = timer_elapsed32(last_wheel_read);
    if (elapsed <= 10) {
        return mouse_report;
    }
    last_wheel_read = timer_read32();

    uint16_t l_raw = tmag5273_get_angle(TMAG5273_D0_I2C_ADDRESS);
    uint16_t r_raw = tmag5273_get_angle(TMAG5273_D1_I2C_ADDRESS);
    int16_t  l_d   = calculate_wheel_delta(l_raw, lwheel_pos);
    int16_t  r_d   = calculate_wheel_delta(r_raw, rwheel_pos);
    lwheel_pos     = l_raw;
    rwheel_pos     = r_raw;

    track_idle(l_d, elapsed, &lwheel_idle, &lwheel_acc);
    track_idle(r_d, elapsed, &rwheel_idle, &rwheel_acc);

    // Pressing a wheel shouldn't also scroll it.
    if (matrix_is_on(0, 6)) l_d = 0;
    if (matrix_is_on(0, 7)) r_d = 0;

    // Positive left = "down" (same as scroll down), positive right = "right".
    switch (get_highest_layer(layer_state)) {
        case L_SET: {
            int8_t l = wheel_step(&lwheel_acc, l_d, VOLUME_TICK_SIZE);
            int8_t r = wheel_step(&rwheel_acc, r_d, VOLUME_TICK_SIZE);
            if (l) tap_code(l > 0 ? KC_VOLD : KC_VOLU);
            if (r) tap_code(r > 0 ? KC_VOLU : KC_VOLD);
            mouse_report.v = mouse_report.h = 0;
            break;
        }
        case L_NAV: {
            int8_t l = wheel_step(&lwheel_acc, l_d, NAV_TICK_SIZE);
            int8_t r = wheel_step(&rwheel_acc, r_d, NAV_TICK_SIZE);
            if (l) tap_code16(l > 0 ? TAB_NEXT : TAB_PREV);
            if (r) tap_code16(r > 0 ? ZOOM_IN : ZOOM_OUT);
            if (l || r) nav_used = true;
            mouse_report.v = mouse_report.h = 0;
            break;
        }
        default: {
            if (smooth_scroll_active()) {
                // Batch tiny movements so sensor jitter never scrolls.
                lsmooth_acc += l_d;
                rsmooth_acc += r_d;
                int16_t v = abs(lsmooth_acc) >= SMOOTH_MIN_UNITS ? lsmooth_acc : 0;
                int16_t h = abs(rsmooth_acc) >= SMOOTH_MIN_UNITS ? rsmooth_acc : 0;
                if (v) lsmooth_acc = 0;
                if (h) rsmooth_acc = 0;
                if (v || h) send_wheel_motion(v, h);
                if (lwheel_idle >= WHEEL_IDLE_RESET_MS) lsmooth_acc = 0;
                if (rwheel_idle >= WHEEL_IDLE_RESET_MS) rsmooth_acc = 0;
                break;
            }
            int8_t l = wheel_notches(&lwheel_acc, l_d, SCROLL_TICK_SIZE);
            int8_t r = wheel_notches(&rwheel_acc, r_d, SCROLL_TICK_SIZE);
            if (l) mouse_report.v = -l;
            if (r) mouse_report.h = r;
            break;
        }
    }
    return mouse_report;
}
