;; main.s - Entry point for Catdoku

.module game_main
.globl game_timer_seconds
.globl _main, game_state
.include "common.inc"
.include "generated/project.inc"

.area _DATA
game_status:: .db 0              ; 0x5A once running, else error code
catdoku_game_palette::
    ;; The 13 colours of the design (assets/palette.json, PEN_* in common.inc),
    ;; pen 13 violet (region 1), pens 14 lime and 15 pastel blue (regions 9 and
    ;; 10 of the 11x11 boards).
    .db 0x14, 0x04, 0x00, 0x06, 0x0A, 0x0F, 0x1C, 0x0E, 0x1E, 0x02, 0x1B, 0x0C, 0x0B, 0x1D, 0x1A, 0x1F

.area _CODE

;; ----------------------------------------------------------------------------
;; _main
;;   Entry point (0x0200). Initializes framework, audio, palette, save.
;;   Enters state machine loop.
;; ----------------------------------------------------------------------------
_main::
    ;; Black border from the first instruction (BASIC leaves it blue), set
    ;; through the firmware while it is still on, so it stays black while the
    ;; save file loads and after the firmware is turned off.
    ld bc, #0x0000                ; B = C = firmware colour 0 (black)
    call 0xBC38                   ; SCR SET BORDER
    ;; Initialize disk first (before system init disables firmware); it also
    ;; keeps the firmware interrupt that fwk_disk_save needs later. Not in the
    ;; version without a disc (common.inc).
.ifeq CATDOKU_NO_DISK
    call fwk_disk_init
.endif

    ;; Load save file while firmware is still available (creates if missing)
    call save_load

    ;; Initialize project (disables firmware and installs IRQ handler)
    call fwk_project_init
    call fwk_video_init

    ;; Install fixed palette
    ld hl, #catdoku_game_palette
    ld de, #16
    call cpct_setPalette_asm
    ;; Border black on the Gate Array too: the firmware applies SCR SET BORDER
    ;; at its next frame, which the build without a disc (no CATDOKU.SAV to
    ;; read) never reaches before fwk_project_init turns the firmware off.
    ld hl, #0x1410                ; L = pen 16 (border), H = hardware black
    call cpct_setPALColour_asm

    ;; Clear screen
    xor a
    call fwk_video_clear_visible

    ;; Initialize input
    call fwk_input_init

    ;; Set up keyboard bindings
    ld hl, #catdoku_bindings
    call fwk_input_set_bindings

    ;; Audio: the song, or the silence when MUSIC is off (music.s)
    call music_init

    ;; Set initial state to MENU
    xor a
    ld (game_state), a

    ;; Mark as running
    ld a, #0x5A
    ld (game_status), a

;; ----------------------------------------------------------------------------
;; Main loop - dispatch by game_state
;; ----------------------------------------------------------------------------
main_loop:
    call fwk_system_wait_frame
    call fwk_input_update
    call music_check_key          ; M: music on/off, on every screen
    call music_update             ; song or silence, as the state asks

    ld a, (game_state)
    cp #STATE_MENU
    jr z, main_menu
    cp #STATE_LEVEL_SELECT
    jr z, main_level_select
    cp #STATE_GAME
    jr z, main_game
    cp #STATE_VICTORY
    jp z, main_victory
    cp #STATE_TIMEUP
    jp z, main_timeup
    cp #STATE_LOST
    jp z, main_lost               ; too far for jr
    cp #STATE_RULES
    jp z, main_rules
    cp #STATE_CONFIRM_NEW
    jp z, main_confirm_new
    cp #STATE_LIFE_LOST
    jp z, main_life_lost
    cp #STATE_WAVE
    jp z, main_wave
    cp #STATE_TUTORIAL
    jp z, main_tutorial
    jr main_loop

main_menu:
    call menu_update
    jr main_loop

main_level_select:
    call level_select_update
    jr main_loop

main_rules:
    call rules_update
    jp main_loop

main_tutorial:
    call tutorial_update
    jp main_loop

main_confirm_new:
    call confirm_new_update
    jp main_loop

main_game:
    call game_update
    jr main_loop

main_wave:
    ;; The level is solved: the cats hop in a wave, then game_finish_win
    call game_wave_update
    jp main_loop

main_victory:
    ;; Drawn once (game_dirty is set by the win): the title, the time, the
    ;; previous best or NEW BEST!, then RETURN plays the next level and ESC
    ;; goes back to level select.
    ld a, (game_dirty)
    or a
    jr z, _mv_wait
    xor a
    ld (game_dirty), a
    ld a, #UI_BG_PLAIN
    call ui_show_background
    ld iy, #str_game_victory      ; "LEVEL COMPLETE!" in a title box
    ld c, #MV_TITLE_Y
    call menu_title_box
    ld iy, #str_game_time         ; "TIME:" yellow, the seconds white
    ld hl, (game_timer_seconds)
    ld c, #MV_TIME_Y
    call _mv_label_number
    ld a, (game_new_best)
    or a
    jr z, _mv_old_best
    ld iy, #str_new_best
    ld c, #MV_BEST_Y
    ld a, #PEN_YELLOW
    call menu_text_centred
    jr _mv_help
_mv_old_best:
    ld iy, #str_best
    ld hl, (game_prev_best)
    ld c, #MV_BEST_Y
    call _mv_label_number
_mv_help:
    ld iy, #str_victory_help
    ld a, (current_level_id)
    cp #CATDOKU_NUM_LEVELS - 1
    jr c, _mv_help_draw
    ld iy, #str_victory_help_last ; the last level has no next one
_mv_help_draw:
    call ui_help_centred
_mv_wait:
    ld a, (fwk_input_pressed)
    bit 7, a                      ; INPUT_BACK: level select
    jp nz, _main_to_level_select
    and #INPUT_CAT                ; RETURN: the next level
    jp z, main_loop
    ld a, (current_level_id)
    inc a
    cp #CATDOKU_NUM_LEVELS
    jp nc, _main_to_level_select
    ;; The level select shows the new level when we get back to it
    ld c, #0
_mv_diff:
    cp #CATDOKU_LEVELS_PER_DIFF
    jr c, _mv_diff_done
    sub #CATDOKU_LEVELS_PER_DIFF
    inc c
    jr _mv_diff
_mv_diff_done:
    ld (level_select_item), a
    ld a, c
    ld (level_select_diff), a
    ld a, (current_level_id)
    inc a
    call menu_start_level
    jp main_loop

;; _mv_label_number
;;   In: IY = label, HL = number, C = line. Draws "<label><number>" centred on
;;   the screen, the label yellow and the number white.
;;   Modifies: AF, BC, DE, HL, IX, IY.
_mv_label_number:
    push bc
    push iy
    call game_format_number       ; game_seconds_buf
    pop iy
    push iy
    ld e, #0                      ; E = characters in label + number
    push iy
    pop hl
    call _mv_count
    ld hl, #game_seconds_buf
    call _mv_count
    ld a, e
    add a, a
    add a, a
    dec a                         ; width in pixels
    ld d, a
    ld a, #160
    sub d
    srl a
    ld b, a
    pop iy
    pop de                        ; E = line (pushed as C)
    ld c, e
    push bc
    ld a, #PEN_YELLOW
    call ui_text                  ; B = x after the label
    pop de
    ld c, e
    ld iy, #game_seconds_buf
    ld a, #PEN_WHITE
    jp ui_text

;; E += length of the NUL-ended string at HL. Modifies: AF, HL, E.
_mv_count:
    ld a, (hl)
    or a
    ret z
    inc hl
    inc e
    jr _mv_count

main_timeup:
    ld a, (game_dirty)
    or a
    jr z, _mt_wait
    xor a
    ld (game_dirty), a
    ld a, #UI_BG_PLAIN
    call ui_show_background
    ld iy, #str_timeup            ; "TIME UP" in a title box
    ld c, #80
    call menu_title_box
    ld iy, #str_press_key
    call ui_help_centred
_mt_wait:
    ld a, (fwk_input_pressed)
    or a
    jp z, main_loop
    jp _main_to_level_select

main_life_lost:
    ;; The life is gone: a window over the board, drawn once; any key goes
    ;; back to the game (full redraw, the clock restarts).
    ld a, (game_dirty)
    or a
    jr z, _mll_wait
    xor a
    ld (game_dirty), a
    ld iy, #str_lost_1            ; "NO CAT THERE"
    ld hl, #str_life_lost
    call _ml_window
_mll_wait:
    ld a, (fwk_input_pressed)
    or a
    jp z, main_loop
    ld a, #STATE_GAME
    ld (game_state), a
    ld a, #1
    ld (game_dirty), a
    jp main_loop

;; _ml_window
;;   In: IY = first line (yellow), HL = second line (white). The ML_BOX window
;;   over the board with both lines and PRESS ANY KEY.
;;   Modifies: AF, BC, DE, HL, IX, IY.
_ml_window:
    push hl
    push iy
    ld b, #ML_BOX_X
    ld c, #ML_BOX_Y
    ld d, #ML_BOX_W
    ld e, #ML_BOX_H
    ld h, #PEN_ORANGE
    ld l, #PEN_DARK_RED
    call ui_box
    pop iy
    ld b, #ML_BOX_X
    ld d, #ML_BOX_W
    ld c, #ML_BOX_Y + 6
    ld a, #PEN_YELLOW
    call ui_text_in
    pop iy
    ld b, #ML_BOX_X
    ld d, #ML_BOX_W
    ld c, #ML_BOX_Y + 16
    ld a, #PEN_WHITE
    call ui_text_in
    ld iy, #str_press_key
    ld b, #ML_BOX_X
    ld d, #ML_BOX_W
    ld c, #ML_BOX_Y + 26
    ld a, #PEN_WHITE
    jp ui_text_in

main_lost:
    ;; A box over the board, drawn once, then back to level select
    ld a, (game_dirty)
    or a
    jr z, _ml_wait
    xor a
    ld (game_dirty), a
    ld iy, #str_lost_1            ; "NO CAT THERE"
    ld hl, #str_lost_2            ; "GAME OVER"
    call _ml_window
_ml_wait:
    ld a, (fwk_input_pressed)
    or a
    jp z, main_loop
_main_to_level_select:
    ld a, #STATE_LEVEL_SELECT
    ld (game_state), a
    ld a, #1
    ld (menu_dirty), a
    jp main_loop

ML_BOX_X = 36                     ; game over box over the board
ML_BOX_Y = 80
ML_BOX_W = 88
ML_BOX_H = 39
str_lost_1: .asciz "NO CAT THERE"
str_lost_2: .asciz "GAME OVER"
str_life_lost: .asciz "0 LIVES LEFT"
str_press_key: .asciz "PRESS ANY KEY"
str_best: .asciz "BEST:"
str_new_best: .asciz "NEW BEST!"
str_victory_help: .asciz "RETURN:NEXT LEVEL  ESC:LEVEL SELECT"
str_victory_help_last: .asciz "ESC:LEVEL SELECT"

;; ---- Keyboard bindings table ----
catdoku_bindings:
    .dw Key_CursorUp
    .db INPUT_UP
    .dw Key_CursorDown
    .db INPUT_DOWN
    .dw Key_CursorLeft
    .db INPUT_LEFT
    .dw Key_CursorRight
    .db INPUT_RIGHT
    .dw Key_Return
    .db INPUT_CAT
    .dw Key_Space
    .db INPUT_MARK
    .dw Key_H
    .db INPUT_HINT
    .dw Key_Esc
    .db INPUT_BACK
    .dw 0
    .db 0

;; ---- Strings ----
