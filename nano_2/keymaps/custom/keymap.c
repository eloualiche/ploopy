/* Ploopy Nano 2 Simple Keymap
 *
 * - Click = Left click
 * - Hold = Drag scroll (momentary)
 */

#include QMK_KEYBOARD_H

// Access drag scroll state from ploopyco.c
extern bool is_drag_scroll;

const uint16_t PROGMEM keymaps[][MATRIX_ROWS][MATRIX_COLS] = {
    [0] = LAYOUT( LT(1, MS_BTN1) ),
    [1] = LAYOUT( KC_TRNS )
};

// Layer 1 activates drag scroll while held
layer_state_t layer_state_set_user(layer_state_t state) {
    if (layer_state_cmp(state, 1)) {
        // Entering layer 1 - enable drag scroll
        if (!is_drag_scroll) {
            toggle_drag_scroll();
        }
    } else {
        // Leaving layer 1 - disable drag scroll
        if (is_drag_scroll) {
            toggle_drag_scroll();
        }
    }
    return state;
}
