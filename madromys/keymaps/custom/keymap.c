/* Ploopy Madromys/Adept Keymap
 *
 * 2 Layers:
 * - Layer 0: Browser/Navigation mode (Back, Forward, DragScroll)
 * - Layer 1: macOS Window Management
 *
 * Features:
 * - Double-tap top left left = toggle selection mode (holds left click)
 * - Double-tap right click = cancel all modes + escape
 * - Triple-tap = cancel all modes + escape
 * - macOS window management layer
 */

#include QMK_KEYBOARD_H

// Access the drag scroll state from ploopyco.c
extern bool is_drag_scroll;

// =============================================================================
// ENUMS AND DEFINITIONS
// =============================================================================

// Tap Dance keycodes
enum td_keycodes {
    TD_BTN1_SELECT,    // Left click / Double-tap = selection mode / Triple = cancel
    TD_BTN1_DRAG,      // Left click / Double-tap = drag scroll / Triple = cancel
    TD_BTN2_ESC,       // Right click / Double-tap = cancel all + escape
    TD_APP_SWITCH,     // Single tap = prev app, Double-tap = Cmd held for cycling
    TD_PASTE_DRAG,     // Single tap = paste, Double-tap = drag scroll
    TD_LAYER_CYCLE,    // Single tap = cycle layer, Double-tap = cancel + reset to layer 0
    TD_BACK_MIDDLE,    // Single tap = back, Double-tap = middle click
};

// Custom keycodes
enum custom_keycodes {
    LAYER_CYCLE = SAFE_RANGE,
};

// Tap dance states
typedef enum {
    TD_NONE,
    TD_UNKNOWN,
    TD_SINGLE_TAP,
    TD_SINGLE_HOLD,
    TD_DOUBLE_TAP,
    TD_DOUBLE_HOLD,
    TD_TRIPLE_TAP,
} td_state_t;

// Global state
static td_state_t td_state_select;
static td_state_t td_state_drag;
static td_state_t td_state_esc;
static bool selection_mode = false;
static uint8_t current_layer = 0;
static bool app_switch_active = false;  // Track if app switcher is open

// =============================================================================
// FUNCTION DECLARATIONS
// =============================================================================

td_state_t cur_dance(tap_dance_state_t *state);
void cancel_all_modes(void);
void btn1_select_finished(tap_dance_state_t *state, void *user_data);
void btn1_select_reset(tap_dance_state_t *state, void *user_data);
void btn1_drag_finished(tap_dance_state_t *state, void *user_data);
void btn1_drag_reset(tap_dance_state_t *state, void *user_data);
void btn2_esc_finished(tap_dance_state_t *state, void *user_data);
void btn2_esc_reset(tap_dance_state_t *state, void *user_data);
void app_switch_finished(tap_dance_state_t *state, void *user_data);
void app_switch_reset(tap_dance_state_t *state, void *user_data);
void paste_drag_finished(tap_dance_state_t *state, void *user_data);
void paste_drag_reset(tap_dance_state_t *state, void *user_data);
void layer_cycle_finished(tap_dance_state_t *state, void *user_data);
void layer_cycle_reset(tap_dance_state_t *state, void *user_data);
void back_middle_finished(tap_dance_state_t *state, void *user_data);
void back_middle_reset(tap_dance_state_t *state, void *user_data);

// =============================================================================
// KEYMAP LAYERS
// =============================================================================

const uint16_t PROGMEM keymaps[][MATRIX_ROWS][MATRIX_COLS] = {

    /* Layer 0: Browser/Navigation Mode
     *
     *   [DblTap=Select]  [Back/2x=Middle]  [DragScroll]  [DblTap=Cancel]
     *                              [Left]  [Layer Cycle]
     */
    [0] = LAYOUT(
        TD(TD_BTN1_SELECT),   // Top Left Left - Left click / Double-tap for selection mode
        TD(TD_BACK_MIDDLE),   // Top Left - Back / Double-tap = middle click (close tabs)
        DRAG_SCROLL,          // Top Right - Toggle drag scroll (single press)
        TD(TD_BTN2_ESC),      // Top Right Right - Right click / Double-tap = cancel all + escape
        MS_BTN1,              // Bottom Left - Left click
        TD(TD_LAYER_CYCLE)    // Bottom Right - Tap = cycle, Double-tap = cancel + layer 0
    ),

    /* Layer 1: macOS Window Management
     *
     *   [Mission Control]  [App Switch]  [Cmd+`]  [Show Desktop]
     *                    [DblTap=DragLock]  [Layer Cycle]
     *
     * App Switch: Tap = prev app, Double-tap = keep Cmd held to cycle through apps
     * Bottom Left: Left click / Double-tap = lock click for dragging windows
     */
    [1] = LAYOUT(
        KC_MISSION_CONTROL,   // Top Left Left - Mission Control / Expose
        TD(TD_APP_SWITCH),    // Top Left - Tap = prev app, Double-tap = cycle apps
        G(KC_GRV),            // Top Right - Cmd+` (cycle windows of same app)
        KC_F11,               // Top Right Right - Show Desktop (default macOS shortcut)
        TD(TD_BTN1_SELECT),   // Bottom Left - Left click / Double-tap = lock click for window dragging
        TD(TD_LAYER_CYCLE)    // Bottom Right - Tap = cycle, Double-tap = cancel + layer 0
    ),
};

// =============================================================================
// ARCHIVED LAYER (Original Layer 0 - Copy/Paste Mode)
// =============================================================================
/*
 * This was the original Layer 0 with copy/paste functionality.
 * Kept here for reference in case you want to restore it later.
 *
 *    [0] = LAYOUT(
 *        TD(TD_BTN1_SELECT),   // Top Left Left - Left click / Double-tap for selection mode
 *        C(KC_C),              // Top Left - Copy
 *        TD(TD_PASTE_DRAG),    // Top Right - Paste / Double-tap for drag scroll
 *        MS_BTN2,              // Top Right Right - Right click
 *        TD(TD_BTN1_DRAG),     // Bottom Left - Left click / Double-tap for drag scroll
 *        TD(TD_LAYER_CYCLE)    // Bottom Right - Tap = cycle, Double-tap = cancel + clean layer
 *    ),
 */

// =============================================================================
// HELPER FUNCTIONS
// =============================================================================

// Cancel all active modes
void cancel_all_modes(void) {
    // Cancel selection mode
    if (selection_mode) {
        unregister_code16(MS_BTN1);
        selection_mode = false;
    }
    // Cancel drag scroll if active
    if (is_drag_scroll) {
        toggle_drag_scroll();
    }
    // Cancel app switcher if active
    if (app_switch_active) {
        unregister_code(KC_LGUI);
        app_switch_active = false;
    }
    // Send Escape key
    tap_code(KC_ESC);
}

// =============================================================================
// TAP DANCE IMPLEMENTATION
// =============================================================================

td_state_t cur_dance(tap_dance_state_t *state) {
    if (state->count == 1) {
        if (state->interrupted || !state->pressed) {
            return TD_SINGLE_TAP;
        } else {
            return TD_SINGLE_HOLD;
        }
    }
    if (state->count == 2) {
        if (state->pressed) {
            return TD_DOUBLE_HOLD;
        } else {
            return TD_DOUBLE_TAP;
        }
    }
    if (state->count >= 3) {
        return TD_TRIPLE_TAP;
    }
    return TD_UNKNOWN;
}

// --- Top Left Left: Left Click + Selection Mode ---

void btn1_select_finished(tap_dance_state_t *state, void *user_data) {
    td_state_select = cur_dance(state);
    switch (td_state_select) {
        case TD_SINGLE_TAP:
            // Handled in reset
            break;
        case TD_SINGLE_HOLD:
            register_code16(MS_BTN1);
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Toggle selection mode
            if (selection_mode) {
                unregister_code16(MS_BTN1);
                selection_mode = false;
            } else {
                register_code16(MS_BTN1);
                selection_mode = true;
            }
            break;
        case TD_TRIPLE_TAP:
            cancel_all_modes();
            break;
        default:
            break;
    }
}

void btn1_select_reset(tap_dance_state_t *state, void *user_data) {
    switch (td_state_select) {
        case TD_SINGLE_TAP:
            // If app switcher is active, release Cmd first then click
            if (app_switch_active) {
                unregister_code(KC_LGUI);
                app_switch_active = false;
            }
            tap_code16(MS_BTN1);
            break;
        case TD_SINGLE_HOLD:
            unregister_code16(MS_BTN1);
            break;
        default:
            break;
    }
    td_state_select = TD_NONE;
}

// --- Bottom Left: Left Click + Drag Scroll ---

void btn1_drag_finished(tap_dance_state_t *state, void *user_data) {
    td_state_drag = cur_dance(state);
    switch (td_state_drag) {
        case TD_SINGLE_TAP:
            // Handled in reset
            break;
        case TD_SINGLE_HOLD:
            register_code16(MS_BTN1);
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Toggle drag scroll
            toggle_drag_scroll();
            break;
        case TD_TRIPLE_TAP:
            cancel_all_modes();
            break;
        default:
            break;
    }
}

void btn1_drag_reset(tap_dance_state_t *state, void *user_data) {
    switch (td_state_drag) {
        case TD_SINGLE_TAP:
            // If app switcher is active, release Cmd first then click
            if (app_switch_active) {
                unregister_code(KC_LGUI);
                app_switch_active = false;
            }
            tap_code16(MS_BTN1);
            break;
        case TD_SINGLE_HOLD:
            unregister_code16(MS_BTN1);
            break;
        default:
            break;
    }
    td_state_drag = TD_NONE;
}

// --- Layer 0: Right Click + Escape/Cancel ---

void btn2_esc_finished(tap_dance_state_t *state, void *user_data) {
    td_state_esc = cur_dance(state);
    switch (td_state_esc) {
        case TD_SINGLE_TAP:
            // Handled in reset
            break;
        case TD_SINGLE_HOLD:
            register_code16(MS_BTN2);
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Cancel all modes and press escape
            cancel_all_modes();
            break;
        default:
            break;
    }
}

void btn2_esc_reset(tap_dance_state_t *state, void *user_data) {
    switch (td_state_esc) {
        case TD_SINGLE_TAP:
            tap_code16(MS_BTN2);
            break;
        case TD_SINGLE_HOLD:
            unregister_code16(MS_BTN2);
            break;
        default:
            break;
    }
    td_state_esc = TD_NONE;
}

// =============================================================================
// TAP DANCE ACTIONS REGISTRATION
// =============================================================================

tap_dance_action_t tap_dance_actions[] = {
    [TD_BTN1_SELECT] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, btn1_select_finished, btn1_select_reset),
    [TD_BTN1_DRAG] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, btn1_drag_finished, btn1_drag_reset),
    [TD_BTN2_ESC] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, btn2_esc_finished, btn2_esc_reset),
    [TD_APP_SWITCH] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, app_switch_finished, app_switch_reset),
    [TD_PASTE_DRAG] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, paste_drag_finished, paste_drag_reset),
    [TD_LAYER_CYCLE] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, layer_cycle_finished, layer_cycle_reset),
    [TD_BACK_MIDDLE] = ACTION_TAP_DANCE_FN_ADVANCED(NULL, back_middle_finished, back_middle_reset),
};

// --- Back + Middle Click ---

static td_state_t td_state_back;

void back_middle_finished(tap_dance_state_t *state, void *user_data) {
    td_state_back = cur_dance(state);
    switch (td_state_back) {
        case TD_SINGLE_TAP:
            // Back
            tap_code16(MS_BTN4);
            break;
        case TD_SINGLE_HOLD:
            // Hold back
            register_code16(MS_BTN4);
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Middle click (close tabs)
            tap_code16(MS_BTN3);
            break;
        default:
            break;
    }
}

void back_middle_reset(tap_dance_state_t *state, void *user_data) {
    switch (td_state_back) {
        case TD_SINGLE_HOLD:
            unregister_code16(MS_BTN4);
            break;
        default:
            break;
    }
    td_state_back = TD_NONE;
}

// --- Paste + Drag Scroll ---

static td_state_t td_state_paste;

void paste_drag_finished(tap_dance_state_t *state, void *user_data) {
    td_state_paste = cur_dance(state);
    switch (td_state_paste) {
        case TD_SINGLE_TAP:
            // Paste
            tap_code16(C(KC_V));
            break;
        case TD_SINGLE_HOLD:
            // Hold = just paste
            tap_code16(C(KC_V));
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Toggle drag scroll
            toggle_drag_scroll();
            break;
        case TD_TRIPLE_TAP:
            cancel_all_modes();
            break;
        default:
            break;
    }
}

void paste_drag_reset(tap_dance_state_t *state, void *user_data) {
    td_state_paste = TD_NONE;
}

// --- App Switch: Tap = prev app, Double-tap = hold Cmd for app switcher ---

static td_state_t td_state_app;

void app_switch_finished(tap_dance_state_t *state, void *user_data) {
    td_state_app = cur_dance(state);
    switch (td_state_app) {
        case TD_SINGLE_TAP:
            // Quick switch to previous app
            tap_code16(G(KC_TAB));
            break;
        case TD_SINGLE_HOLD:
            // Just send Cmd+Tab once on hold
            tap_code16(G(KC_TAB));
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Double tap = open app switcher and keep Cmd held
            // User can then move mouse and left click to select
            register_code(KC_LGUI);
            tap_code(KC_TAB);
            app_switch_active = true;
            break;
        default:
            break;
    }
}

void app_switch_reset(tap_dance_state_t *state, void *user_data) {
    // Don't release Cmd here - we want it held until user clicks
    td_state_app = TD_NONE;
}

// --- Layer Cycle: Tap = cycle, Double-tap = cancel + reset to layer 0 ---

static td_state_t td_state_layer;

void layer_cycle_finished(tap_dance_state_t *state, void *user_data) {
    td_state_layer = cur_dance(state);
    switch (td_state_layer) {
        case TD_SINGLE_TAP:
            // Cycle to next layer (now only 2 layers: 0 and 1)
            if (current_layer != 0) {
                layer_off(current_layer);
            }
            current_layer = (current_layer + 1) % 2;
            if (current_layer != 0) {
                layer_on(current_layer);
            }
            // Send key combo for Hammerspoon
            switch (current_layer) {
                case 0:
                    tap_code16(C(S(A(KC_F18))));  // Browser/Navigation layer
                    break;
                case 1:
                    tap_code16(C(S(A(KC_F19))));  // macOS Window Management layer
                    break;
            }
            break;
        case TD_DOUBLE_TAP:
        case TD_DOUBLE_HOLD:
            // Cancel all modes and go to layer 0
            cancel_all_modes();
            if (current_layer != 0) {
                layer_off(current_layer);
            }
            current_layer = 0;
            tap_code16(C(S(A(KC_F18))));  // Hammerspoon: Browser/Navigation layer
            break;
        default:
            break;
    }
}

void layer_cycle_reset(tap_dance_state_t *state, void *user_data) {
    td_state_layer = TD_NONE;
}

// =============================================================================
// CUSTOM KEYCODE HANDLING
// =============================================================================

bool process_record_user(uint16_t keycode, keyrecord_t *record) {
    // LAYER_CYCLE is now handled by tap dance TD_LAYER_CYCLE
    return true;
}
