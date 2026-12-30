;; game.s - Game loop, input, timer, render for Catdoku

.module game_game
.globl str_game_time
.globl str_game_victory
.globl game_update, cursor_row, cursor_col, game_timer_start, game_timer_seconds, game_won, game_dirty, seconds_dirty, str_timeup, cpct_px2byteM0_asm
.globl cursor_row, cursor_col, game_timer_start, game_timer_seconds, game_won
.include "common.inc"
.include "assets/generated/assets.inc"

;; ---- Data area ----
.area _DATA

cursor_row:: .db 0
cursor_col:: .db 0
move_keys: .db 0                  ; cursor bits for this frame (pressed or repeated)
am_cat_row: .db 0                 ; AUTO MARK: the cat just placed
am_cat_col: .db 0
am_region: .db 0
am_row: .db 0                     ; AUTO MARK: cell being checked
am_col: .db 0
fc_region: .db 0                  ; _game_fill_cell: region of the cell
fc_right: .db 0                   ; 1: right neighbour in the same region
fc_down: .db 0                    ; 1: cell below in the same region
fc_corner: .db 0                  ; 1: right, below and diagonal all the same
fc_full: .db 0                    ; region pen in both pixels
fc_override:: .db 0xFF            ; pen instead of the region one (0xFF: none)
hint_active:: .db 0               ; a hint is shown: the next H acts on it
hint_on:: .db 0                   ; its cells are white now
hint_timer:: .db 0
hint_pen:: .db PEN_BLACK         ; pen of the blinking cells
hint_pos:: .db 0xFF                ; next cell of a phase being drawn (0xFF: none)
hint_toggles:: .db 0
hint_text: .ds 40
fc_e7: .db 0                      ; last byte of the lines above the gap: region + right gap
fc_e7t: .db 0                     ; the same on the two middle lines: region + gap tick
fc_b3: .db 0                      ; gap line, 16-pixel cell, byte 3: region + tick
fc_b4: .db 0                      ; gap line, 16-pixel cell, byte 4: tick + region
fc_b7: .db 0                      ; gap line, last byte: region + corner
fc_tk: .db 0                      ; tick pen in both pixels (10-pixel cell: byte 2)
fc_last: .ds 8                    ; the gap line below, when joined
fc_w: .db 0                       ; cell width in bytes, height in lines,
fc_h: .db 0                       ; and the first of its two middle lines
fc_t1: .db 0
fc_ptr_y: .db 0
gdf_x: .db 0                      ; _game_draw_frame
gdf_y: .db 0
gdf_size: .db 0
fc_x: .db 0
cursor_px: .db 0                  ; cursor corners: left / top pixel
cursor_py: .db 0

;; Sprite descriptors (8 bytes each)
sprite_cat_desc:: .dw catdoku_cat_pixels, 0, 0
    .db 8, 16                     ; width (bytes), height (lines): .db, not .dw
sprite_mark_desc:: .dw catdoku_mark_pixels, 0, 0
    .db 8, 16
sprite_anim_desc: .dw catdoku_cat_blink_pixels, 0, 0
    .db 8, 16                     ; blink and hop frames (_game_cat_frame)
catdoku_anim_hold:: .db 0         ; 1: no new blink starts (tests take still pictures)
rng_seed: .db 0x5A
blink_cell:: .db 0xFF              ; cell with closed eyes (0xFF: none) and its frames
blink_left:: .db 0
blink_wait:: .db ANIM_BLINK_GAP    ; frames until the next blink
wave_frame:: .db 0                 ; victory wave
cell_pos: .dw 0, 0                ; screen X (bytes), Y (lines) of the cell being drawn
game_timer_start:: .dw 0
game_timer_now:: .dw 0
game_timer_seconds:: .dw 0
game_timer_base:: .dw 0            ; seconds already played (a resumed game)
game_won:: .db 0
current_level_id:: .db 0
game_dirty:: .db 1
seconds_dirty:: .db 0
game_seconds_buf:: .ds 6
gds_thousand: .db 0               ; _game_format_number: a leading digit is out
game_lives:: .db 1                 ; lives left: a wrong cat with 0 ends the game
game_hints_used:: .db 0            ; hints asked in this game (hint k costs 15*k s)
game_prev_best:: .dw 0             ; best time of the level before this win (0: none)
game_new_best:: .db 0              ; 1 if this win beat it (or there was none)

;; Time limit of each difficulty in seconds (EASY .. MASTER), index
;; current_level_id / 40. The clock shows up to 4 digits.
game_time_limits:
    .dw 1000, 1500, 2000, 3000, 4000

str_game_time:: .asciz "TIEMPO:"
str_game_victory:: .asciz "NIVEL COMPLETADO!"
str_timeup:: .asciz "SE ACABO EL TIEMPO"

;; ---- Code area ----
.area _CODE

;; ----------------------------------------------------------------------------
;; game_update
;;   In: none
;;   Out: none
;;   Modifies: cursor_row, cursor_col, game_timer_*, game_won, game_state
;; ----------------------------------------------------------------------------
game_update::
    ;; Check if game just started (timer not running)
    ld a, (game_timer_start)
    or a
    ld a, (game_timer_start + 1)
    or a
    jr nz, _gu_timer_running
    ;; Start timer
    ld hl, (fwk_system_frame_count)
    ld (game_timer_start), hl

_gu_timer_running:
    ;; Whole seconds since game_timer_start go into game_timer_base, and the
    ;; start moves on 50 frames for each: the frame difference stays under
    ;; one second, so the 16-bit counter wrapping (every 1310 s) is harmless.
    ;; (If the start lands on 0 the next frame restarts it: under 1 s lost,
    ;; once every 65536 frames.)
    ld hl, (fwk_system_frame_count)
    ld de, (game_timer_start)
    or a
    sbc hl, de                    ; HL = frames since the start
    ld de, #50
_gu_second:
    or a
    sbc hl, de
    jr c, _gu_seconds_done
    push hl
    ld hl, (game_timer_start)
    add hl, de
    ld (game_timer_start), hl
    ld hl, (game_timer_base)
    inc hl
    ld (game_timer_base), hl
    pop hl
    jr _gu_second
_gu_seconds_done:
    ld bc, (game_timer_base)
    ;; Mark dirty if seconds changed
    ld a, (game_timer_seconds)
    cp c
    jr nz, _gu_seconds_changed
    ld a, (game_timer_seconds + 1)
    cp b
    jr z, _gu_seconds_same
_gu_seconds_changed:
    ld a, #1
    ld (seconds_dirty), a
_gu_seconds_same:
    ld (game_timer_seconds), bc
    ;; Time limit of the difficulty (game_time_limits)
    ld a, (current_level_id)
    ld e, #0
_gu_diff:
    sub #CATDOKU_LEVELS_PER_DIFF
    jr c, _gu_diff_done
    inc e
    jr _gu_diff
_gu_diff_done:
    ld d, #0
    ld hl, #game_time_limits
    add hl, de
    add hl, de
    ld e, (hl)
    inc hl
    ld d, (hl)                    ; DE = limit
    ld h, b
    ld l, c
    or a
    sbc hl, de
    jr c, _gu_time_ok             ; seconds < limit
_gu_time_expired:
    ld a, (current_level_id)      ; a resumed game ends here: forget it
    call save_forget_resume
    ld a, #SFX_LOST
    call music_sfx
    ld a, #STATE_TIMEUP
    ld (game_state), a
    ld a, #1
    ld (game_dirty), a            ; main_timeup draws its screen once
    xor a
    ld (game_timer_start), a
    ld (game_timer_start + 1), a
    ret                           ; leave game_dirty for main_timeup
_gu_time_ok:
    ;; HL = seconds - limit (negative): the last ones tick, once each
    ld a, (seconds_dirty)
    or a
    jr z, _gu_no_tick
    inc h
    jr nz, _gu_no_tick            ; more than 256 s left
    ld a, l
    cp #256 - SFX_TICK_SECONDS
    ld a, #SFX_TICK
    call nc, music_sfx
_gu_no_tick:
    call _game_hint_blink
    call _game_anim_blink
    ;; Handle input: any other key ends a hint first
    call _game_move_keys
    ld b, a
    ld a, (fwk_input_pressed)
    and #INPUT_CAT | INPUT_MARK | INPUT_BACK
    or b
    call nz, _game_hint_end
    call game_move_cursor

_gu_cat:
    ld a, (fwk_input_pressed)
    bit 4, a            ; CAT pressed
    jr z, _gu_mark
    ;; Place cat
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    ld d, #CELL_CAT
    call board_set_cell
    push af                       ; Z = a solution cat
    call _game_redraw_cursor_cell
    pop af
    jr z, _gu_cat_ok
    ;; Not a solution cell. With a life left it costs the life: the cell
    ;; gets an X (no cat there) and a window says so; else the game is lost.
    ld a, (game_lives)
    or a
    jr z, _gu_cat_lost
    xor a
    ld (game_lives), a
    call _game_draw_lives          ; the box shows 0 under the window
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    ld d, #CELL_MARK
    call board_set_cell
    call _game_redraw_cursor_cell
    ld a, #SFX_ERROR
    call music_sfx
    xor a
    ld (game_timer_start), a      ; the clock stops while the window is up
    ld (game_timer_start + 1), a
    ld a, #STATE_LIFE_LOST
    ld (game_state), a
    ld a, #1
    ld (game_dirty), a            ; main_life_lost draws its window once
    ret
_gu_cat_lost:
    ld a, (current_level_id)
    call save_forget_resume
    ld a, #SFX_LOST
    call music_sfx
    xor a
    ld (game_timer_start), a      ; stop the timer
    ld (game_timer_start + 1), a
    ld a, #STATE_LOST
    ld (game_state), a
    ld a, #1
    ld (game_dirty), a            ; main_lost draws its window once
    ret
_gu_cat_ok:
    ld a, #SFX_CAT
    call music_sfx
    call _game_auto_mark

_gu_mark:
    ld a, (fwk_input_pressed)
    bit 5, a            ; MARK pressed
    jr z, _gu_hint
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    call board_get_mark           ; SPACE toggles the mark
    cp #CELL_CAT
    jr z, _gu_hint                ; a cat stays: SPACE does nothing on it
    ld d, #CELL_MARK
    cp #CELL_MARK
    jr nz, _gu_mark_set
    ld d, #CELL_EMPTY
_gu_mark_set:
    push de
    call board_set_cell
    call _game_redraw_cursor_cell
    pop de
    ld a, d
    cp #CELL_MARK
    ld a, #SFX_MARK
    jr z, _gu_mark_sound
    ld a, #SFX_ERASE
_gu_mark_sound:
    call music_sfx

_gu_hint:
    ld a, (fwk_input_pressed)
    bit 6, a            ; HINT pressed
    jp z, _gu_back
    ld a, (hint_active)
    or a
    jr z, _gu_hint_new
    ;; second H: act on the hint shown
    call _game_hint_end
    ld a, (hint_kind)
    cp #HINT_TRIAL
    jr z, _gu_hint_x
    ld a, (hint_target)
    cp #0xFF
    jr z, _gu_back
    call _game_erase_cursor       ; the selector goes to the cell
    ld a, (hint_target)
    call _game_cell_rc
    ld a, b
    ld (cursor_row), a
    ld a, c
    ld (cursor_col), a
    call _game_render_cursor
    jr _gu_back
_gu_hint_x:
    ld a, (hint_target)           ; TRIAL: the cell gets its X
    call _game_cell_rc
    ld d, #CELL_MARK
    push bc
    call board_set_cell
    pop bc
    call _game_redraw_cell
    call _game_render_cursor
    ld a, #SFX_MARK
    call music_sfx
    jr _gu_back
_gu_hint_new:
    call hint_find
    ld a, (hint_kind)
    or a
    jr z, _gu_back
    ;; Hint k of this game adds 15*k seconds to the clock
    ld hl, #game_hints_used
    inc (hl)
    ld b, (hl)
    ld hl, (game_timer_base)
    ld de, #HINT_COST_SECONDS
_gu_hint_cost:
    add hl, de
    djnz _gu_hint_cost
    ld (game_timer_base), hl
    ld a, #1
    ld (hint_active), a
    ld (hint_timer), a            ; first phase on the next frame
    xor a
    ld (hint_on), a
    ld a, #HINT_BLINKS
    ld (hint_toggles), a
    ld a, #0xFF
    ld (hint_pos), a
    ld a, #SFX_HINT
    call music_sfx
    call _game_draw_hint_cost
    call _game_hint_text

_gu_back:
    ld a, (fwk_input_pressed)
    bit 7, a            ; BACK pressed
    jr z, _gu_check_win
    ;; Keep the game for CONTINUE (writes CATDOKU.SAV), then level select
    call save_store_resume
    ld a, #STATE_LEVEL_SELECT
    ld (game_state), a
    ;; Stop timer
    xor a
    ld (game_timer_start), a
    ld (game_timer_start + 1), a
    ld (game_timer_seconds), a
    ld (game_timer_seconds + 1), a
    ;; Force menu redraw
    ld a, #1
    ld (menu_dirty), a

_gu_check_win:
    call board_check_win
    or a
    jp z, _gu_render
    ;; Victory: first the cats hop in a wave (STATE_WAVE, game_wave_update),
    ;; then game_finish_win saves and shows LEVEL COMPLETE!. The clock is
    ;; stopped: game_update no longer runs.
    ld a, #1
    ld (game_won), a
    call _game_hint_end
    call _game_blink_stop
    xor a
    ld (wave_frame), a
    ld a, #SFX_VICTORY
    call music_sfx
    ld a, #STATE_WAVE
    ld (game_state), a
    ret

;; ----------------------------------------------------------------------------
;; game_move_cursor
;;   Moves the cursor as move_keys says (game_move_keys) and redraws the cells
;;   it leaves and enters. Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
game_move_cursor::
    ld a, (move_keys)
    ;; UP
    bit 0, a
    jr z, _gu_down
    ld a, (cursor_row)
    or a
    jr z, _gu_down
    call _game_erase_cursor
    ld a, (cursor_row)
    dec a
    ld (cursor_row), a
    call _game_clamp_cursor
    call _game_render_cursor

_gu_down:
    ld a, (move_keys)
    bit 1, a
    jr z, _gu_left
    ld a, (cursor_row)
    ld b, a
    ld a, (catdoku_n)
    dec a
    cp b
    jr z, _gu_left
    call _game_erase_cursor
    ld a, (cursor_row)
    inc a
    ld (cursor_row), a
    call _game_clamp_cursor
    call _game_render_cursor

_gu_left:
    ld a, (move_keys)
    bit 2, a
    jr z, _gu_right
    ld a, (cursor_col)
    or a
    jr z, _gu_right
    call _game_erase_cursor
    ld a, (cursor_col)
    dec a
    ld (cursor_col), a
    call _game_clamp_cursor
    call _game_render_cursor

_gu_right:
    ld a, (move_keys)
    bit 3, a
    ret z
    ld a, (cursor_col)
    ld b, a
    ld a, (catdoku_n)
    dec a
    cp b
    ret z
    call _game_erase_cursor
    ld a, (cursor_col)
    inc a
    ld (cursor_col), a
    call _game_clamp_cursor
    jp _game_render_cursor

;; ----------------------------------------------------------------------------
;; game_finish_win
;;   After the wave: previous best, save, then the victory screen.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
game_finish_win::
    ld a, #1
    ld (game_dirty), a
    ;; Previous best, for the victory screen (before save_write keeps the best)
    ld a, (current_level_id)
    call save_get_time
    ld (game_prev_best), hl
    ld a, h
    or l
    ld a, #1
    jr z, _gu_new_best            ; no best yet
    ld de, (game_timer_seconds)
    or a
    sbc hl, de                    ; carry: best < this time
    ld a, #0
    jr c, _gu_new_best
    jr z, _gu_new_best            ; same time: not a new best
    inc a
_gu_new_best:
    ld (game_new_best), a
    ;; Save progress with level_id and time; a resumed game is finished
    ld a, (current_level_id)
    call save_drop_resume
    ld a, (current_level_id)
    ld hl, (game_timer_seconds)
    call save_write
    ld a, #STATE_VICTORY
    ld (game_state), a
    ret                           ; leave game_dirty for main_victory

_gu_render:
    ;; Full redraw when game_dirty
    ld a, (game_dirty)
    or a
    jp z, _gu_seconds_update
    xor a
    ld (game_dirty), a
    xor a
    ld (seconds_dirty), a
    ;; Background (panel cards, keys, help bar), then the dynamic parts
    ld a, #UI_BG_GAME
    call ui_show_background
    call _game_draw_hud
    call _game_draw_frame
    jp _game_render_board

;; 1-pixel frame two pixels around the board, black in between.
;; Modifies: AF, BC, DE, HL.
game_draw_frame::
_game_draw_frame:
    call _game_board_size
    ld a, (board_x)
    add a, a
    dec a
    ld b, a
    ld a, (board_y)
    dec a
    ld c, a
    ld a, (gbs_w)
    add a, #2
    ld d, a
    ld a, (gbs_h)
    add a, #2
    ld e, a
    xor a                         ; PEN_BLACK
    call ui_rect
    ld a, (gbs_w)
    add a, #4
    ld (gdf_size), a              ; frame width
    ld a, (gbs_h)
    add a, #4
    ld (gdf_h), a                 ; frame height
    ld a, (board_x)
    add a, a
    sub #2
    ld (gdf_x), a
    ld a, (board_y)
    sub #2
    ld (gdf_y), a
    ;; top
    call _gdf_rect_h
    ld a, (gdf_h)
    dec a
    ld e, a
    ld a, (gdf_y)
    add a, e
    ld c, a                       ; bottom
    ld a, (gdf_x)
    ld b, a
    ld a, (gdf_size)
    ld d, a
    ld e, #1
    ld a, #PEN_TEXT2
    call ui_rect
    ld a, (gdf_x)                 ; left
    ld b, a
    ld a, (gdf_y)
    ld c, a
    ld d, #1
    ld a, (gdf_h)
    ld e, a
    ld a, #PEN_TEXT2
    call ui_rect
    ld a, (gdf_size)              ; right
    dec a
    ld b, a
    ld a, (gdf_x)
    add a, b
    ld b, a
    ld a, (gdf_y)
    ld c, a
    ld d, #1
    ld a, (gdf_h)
    ld e, a
    ld a, #PEN_TEXT2
    jp ui_rect

;; ----------------------------------------------------------------------------
;; _game_board_size
;;   gbs_w = board width in pixels (n * 2 * board_cell_w), gbs_h = height in
;;   lines (n * board_cell_h). Modifies: AF, B.
;; ----------------------------------------------------------------------------
_game_board_size:
    ld a, (catdoku_n)
    ld b, a
    ld a, (board_cell_w)
    call board_mul
    add a, a
    ld (gbs_w), a
    ld a, (catdoku_n)
    ld b, a
    ld a, (board_cell_h)
    call board_mul
    ld (gbs_h), a
    ret

gbs_w: .db 0
gbs_h: .db 0
gdf_h: .db 0

_gdf_rect_h:
    ld a, (gdf_x)
    ld b, a
    ld a, (gdf_y)
    ld c, a
    ld a, (gdf_size)
    ld d, a
    ld e, #1
    ld a, #PEN_TEXT2
    jp ui_rect

_gu_seconds_update:
    ;; Redraw the time each second
    ld a, (seconds_dirty)
    or a
    ret z
    xor a
    ld (seconds_dirty), a
    jp _game_draw_time

_game_fill_cell:
    ;; In: B=row, C=col. Draws the cell: 15x15 pixels of its region colour
    ;; (pen region+3), then its gaps: the pixel column on the right and the
    ;; line below. A gap towards a cell of the same region takes the region
    ;; colour with a 2-pixel tick in the middle; towards another region it is
    ;; black. The bottom-right corner pixel joins when the right, lower and
    ;; diagonal cells are all in the region. Preserves BC.
    push bc
    call board_get_cell
    ld (fc_region), a
    pop bc
    xor a
    ld (fc_right), a
    ld (fc_down), a
    ld (fc_corner), a
    ld a, c                       ; right neighbour
    inc a
    ld hl, #catdoku_n
    cp (hl)
    jr nc, _gfc_no_right
    push bc
    inc c
    call board_get_cell
    pop bc
    ld hl, #fc_region
    cp (hl)
    jr nz, _gfc_no_right
    ld a, #1
    ld (fc_right), a
_gfc_no_right:
    ld a, b                       ; neighbour below
    inc a
    ld hl, #catdoku_n
    cp (hl)
    jr nc, _gfc_joins_done
    push bc
    inc b
    call board_get_cell
    pop bc
    ld hl, #fc_region
    cp (hl)
    jr nz, _gfc_joins_done
    ld a, #1
    ld (fc_down), a
    ld a, (fc_right)              ; corner: right, below and diagonal
    or a
    jr z, _gfc_joins_done
    push bc
    inc b
    inc c
    call board_get_cell
    pop bc
    ld hl, #fc_region
    cp (hl)
    jr nz, _gfc_joins_done
    ld a, #1
    ld (fc_corner), a
_gfc_joins_done:
    push bc
    ld a, (fc_region)
    ld e, a
    ld d, #0
    ld hl, #fc_tick_pens
    add hl, de
    ld a, (hl)
    call ui_pen_byte
    ld (fc_b4), a                 ; tick pen in both pixels, for now
    ld (fc_tk), a
    ld a, (fc_region)
    ld e, a
    ld d, #0
    ld hl, #fc_region_pens
    add hl, de
    ld a, (hl)
    ld c, a
    ld a, (fc_override)
    cp #0xFF
    jr nz, _gfc_pen
    ld a, c
_gfc_pen:
    call ui_pen_byte
    ld (fc_full), a
    ;; byte 7, lines 0..14: region pixel, then the gap (region or black)
    and #0xAA
    ld c, a                       ; C = region in the left pixel only
    ld a, (fc_right)
    or a
    ld a, c
    jr z, _gfc_e7
    ld a, (fc_full)
_gfc_e7:
    ld (fc_e7), a
    ;; lines 7 and 8: the gap holds the tick when joined
    ld a, (fc_right)
    or a
    ld a, c
    jr z, _gfc_e7t
    ld a, (fc_b4)
    and #0x55
    or c
_gfc_e7t:
    ld (fc_e7t), a
    ;; line 15 (gap below): bytes 3 and 4 hold the 2-pixel tick
    ld a, (fc_b4)
    and #0x55
    or c
    ld (fc_b3), a
    ld a, (fc_full)
    and #0x55
    ld d, a
    ld a, (fc_b4)
    and #0xAA
    or d
    ld (fc_b4), a
    ld a, (fc_corner)
    or a
    ld a, c
    jr z, _gfc_b7
    ld a, (fc_full)
_gfc_b7:
    ld (fc_b7), a
    pop bc
    push bc
    ;; The cell: lines 0..h-2 hold w-1 bytes of region and the right gap
    ;; byte (the tick on the two middle lines); line h-1 is the gap below.
    call board_cell_xy            ; D = first byte, E = first line
    ld a, d
    ld (fc_x), a
    ld a, e
    ld (fc_ptr_y), a
    ld a, (board_cell_w)
    ld (fc_w), a
    ld a, (board_cell_h)
    ld (fc_h), a
    srl a
    dec a
    ld (fc_t1), a                 ; 7 for 16 lines, 5 for 12
    ;; gap line when joined: region, the tick in the middle, the corner byte
    ld hl, #fc_last
    ld a, (fc_full)
    ld b, #8
_gfc_fill_last:
    ld (hl), a
    inc hl
    djnz _gfc_fill_last
    ld a, (fc_w)
    rra
    jr c, _gfc_last_small
    ;; even width (16 or 12 pixels): ticks on the two middle pixels, the right
    ;; one of byte w/2 - 1 and the left one of byte w/2
    ld hl, #fc_last - 1
    add a, l
    ld l, a
    adc a, h
    sub l
    ld h, a
    ld a, (fc_b3)
    ld (hl), a
    inc hl
    ld a, (fc_b4)
    ld (hl), a
    jr _gfc_last_corner
_gfc_last_small:
    ld a, (fc_tk)                 ; 10 pixels: ticks on pixels 4 and 5 (byte 2)
    ld (fc_last + 2), a
_gfc_last_corner:
    ld a, (fc_w)
    dec a
    ld hl, #fc_last
    add a, l
    ld l, a
    adc a, h
    sub l
    ld h, a
    ld a, (fc_b7)
    ld (hl), a
    ld a, (fc_ptr_y)
    ld l, a
    ld h, #0
    ld a, (fc_x)
    ld c, a
    call fwk_video_get_ptr        ; HL = first byte of line 0
    ld b, #0                      ; B = line
_gfc_line:
    ld a, (fc_h)
    dec a
    cp b
    jr z, _gfc_last
    push hl
    ld a, (fc_w)
    dec a
    ld c, a
    ld a, (fc_full)
_gfc_byte:
    ld (hl), a
    inc hl
    dec c
    jr nz, _gfc_byte
    ld a, (fc_t1)
    cp b
    jr z, _gfc_tick
    inc a
    cp b
    jr z, _gfc_tick
    ld a, (fc_e7)
    jr _gfc_put7
_gfc_tick:
    ld a, (fc_e7t)
_gfc_put7:
    ld (hl), a
    pop hl
    ld de, #0x0800                ; next line
    add hl, de
    jr nc, _gfc_same_row
    ld de, #0xC050
    add hl, de
_gfc_same_row:
    inc b
    jr _gfc_line
_gfc_last:
    ;; the gap below: fc_last when joined, black otherwise
    ld a, (fc_w)
    ld b, a
    ld a, (fc_down)
    or a
    jr nz, _gfc_last_joined
    xor a
_gfc_last_black:
    ld (hl), a
    inc hl
    djnz _gfc_last_black
    pop bc
    ret
_gfc_last_joined:
    ex de, hl
    ld hl, #fc_last
    ld c, b
    ld b, #0
    ldir
    pop bc
    ret

;; Pen of each region (the pastel set of the phone app) and of its ticks:
;; grey, white on the grey region.
fc_region_pens:
    .db PEN_PYELLOW, PEN_PCYAN, PEN_PGREEN, PEN_PMAGENTA, PEN_PINK
    .db PEN_PBLUE, PEN_ORANGE, PEN_LIME, PEN_WHITE, PEN_YELLOW, PEN_GREY
fc_tick_pens:
    .db PEN_GREY, PEN_GREY, PEN_GREY, PEN_GREY, PEN_GREY
    .db PEN_GREY, PEN_GREY, PEN_GREY, PEN_GREY, PEN_GREY, PEN_WHITE

_game_redraw_cell:
    ;; In: B=row, C=col. Redraws cell background + overlay
    call _game_fill_cell
    ;; overlay if needed
    push bc
    ;; compute index = row*n+col
    ld a, b
    ld (catdoku_temp_row), a
    ld a, c
    ld (catdoku_temp_col), a
    ld hl, #0
    ld a, (catdoku_temp_row)
    ld b, a
    or a
    jr z, _grc_no_mul
_grc_mul:
    ld a, (catdoku_n)
    add a, l
    ld l, a
    jr nc, _grc_no_carry
    inc h
_grc_no_carry:
    djnz _grc_mul
_grc_no_mul:
    ld a, (catdoku_temp_col)
    add a, l
    ld l, a
    jr nc, _grc_no_carry2
    inc h
_grc_no_carry2:
    ld de, #catdoku_marks
    add hl, de
    ld a, (hl)
    pop bc
    or a
    jr z, _grc_done
    cp #CELL_CAT
    jr z, _grc_cat
    cp #CELL_MARK
    jr z, _grc_mark
    jr _grc_done
_grc_cat:
    ld ix, #sprite_cat_desc
    jr _grc_sprite
_grc_mark:
    ld ix, #sprite_mark_desc
_grc_sprite:
    ;; IX = sprite: at the cell (B, C), drawn with the cell size's pixels
    call board_cell_xy            ; D = byte, E = line
    ld FWK_SPRITE_X(ix), d
    ld FWK_SPRITE_X + 1(ix), #0
    ld FWK_SPRITE_Y(ix), e
    ld FWK_SPRITE_Y + 1(ix), #0
    call fwk_sprite_draw_masked
_grc_done:
    ret

;; ----------------------------------------------------------------------------
;; _game_sprite_setup
;;   The cat and X descriptors take the pixels and size of the board's cells:
;;   16x16 (8 bytes x 16 lines), 12x16 (6 x 16) or 10x12 (5 x 12).
;;   Modifies: AF, HL.
;; ----------------------------------------------------------------------------

;; ----------------------------------------------------------------------------
;; _game_cell_table
;;   Out: HL = the cell_sprites entry of the board's cell class.
;;   Modifies: AF, HL.
;; ----------------------------------------------------------------------------
_game_cell_table:
    push de
    ld a, (board_cell_class)
    ld e, a
    add a, a
    add a, a
    add a, e
    add a, a                      ; class * 10
    ld e, a
    ld d, #0
    ld hl, #cell_sprites
    add hl, de
    pop de
    ret

;; Per cell class: cat, X, blinking cat, hopping cat, cursor arms.
cell_sprites:
    .dw catdoku_cat_pixels, catdoku_mark_pixels
    .dw catdoku_cat_blink_pixels, catdoku_cat_hop_pixels, cursor_arms
    .dw catdoku_cat_mid_pixels, catdoku_mark_mid_pixels
    .dw catdoku_cat_mid_blink_pixels, catdoku_cat_mid_hop_pixels, cursor_arms_mid
    .dw catdoku_cat_small_pixels, catdoku_mark_small_pixels
    .dw catdoku_cat_small_blink_pixels, catdoku_cat_small_hop_pixels, cursor_arms_small
CELL_SPRITE_ANIM = 4                ; offset of the two animation frames
CELL_SPRITE_ARMS = 8                ; offset of the cursor arms
;; ----------------------------------------------------------------------------
;; ----------------------------------------------------------------------------
_game_sprite_setup:
    push de
    call _game_cell_table
    ld e, (hl)
    inc hl
    ld d, (hl)
    inc hl
    ld (sprite_cat_desc), de
    ld e, (hl)
    inc hl
    ld d, (hl)
    ld (sprite_mark_desc), de
    pop de
    ld a, (board_cell_w)
    ld (sprite_cat_desc + FWK_SPRITE_WIDTH), a
    ld (sprite_mark_desc + FWK_SPRITE_WIDTH), a
    ld a, (board_cell_h)
    ld (sprite_cat_desc + FWK_SPRITE_HEIGHT), a
    ld (sprite_mark_desc + FWK_SPRITE_HEIGHT), a
    ret

;; Redraw the cell under the cursor (background + cat/mark), then the cursor.
_game_redraw_cursor_cell:
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    call _game_redraw_cell
    jp _game_render_cursor

game_render_board::
_game_render_board:
    ;; Draw each cell as sprite, then overlay cat/mark if present
    call _game_sprite_setup
    ld b, #0
_grb_row_loop:
    ld a, (catdoku_n)
    cp b
    jp z, _grb_done
    ld c, #0
_grb_col_loop:
    ld a, (catdoku_n)
    cp c
    jp z, _grb_next_row
    ;; Save row/col
    push bc
    ;; Screen position of the cell
    call board_cell_xy            ; D = byte, E = line
    ld a, d
    ld (cell_pos), a
    xor a
    ld (cell_pos + 1), a
    ld a, e
    ld (cell_pos + 2), a
    xor a
    ld (cell_pos + 2 + 1), a
    ;; Fill cell with region color
    call _game_fill_cell
    ;; Check cell state in marks array
    ;; index = row * n + col
    pop bc
    push bc
    ;; Calculate index
    ld a, b
    ld (catdoku_temp_row), a
    ld a, c
    ld (catdoku_temp_col), a
    ;; row * n
    ld hl, #0
    ld a, (catdoku_temp_row)
    ld b, a
    or a
    jr z, _grb_no_mul
_grb_mul:
    ld a, (catdoku_n)
    add a, l
    ld l, a
    jr nc, _grb_no_carry
    inc h
_grb_no_carry:
    djnz _grb_mul
_grb_no_mul:
    ld a, (catdoku_temp_col)
    add a, l
    ld l, a
    jr nc, _grb_no_carry2
    inc h
_grb_no_carry2:
    ;; HL = cell index
    ld de, #catdoku_marks
    add hl, de
    ld a, (hl)
    ;; A = cell state (0=empty, 1=cat, 2=mark)
    or a
    jr z, _grb_no_overlay
    cp #CELL_CAT
    jr z, _grb_draw_cat
    cp #CELL_MARK
    jr z, _grb_draw_mark
    jr _grb_no_overlay
_grb_draw_cat:
    ;; Draw cat sprite at same position
    ld a, (cell_pos)
    ld (sprite_cat_desc + FWK_SPRITE_X), a
    ld a, (cell_pos + 1)
    ld (sprite_cat_desc + FWK_SPRITE_X + 1), a
    ld a, (cell_pos + 2)
    ld (sprite_cat_desc + FWK_SPRITE_Y), a
    ld a, (cell_pos + 2 + 1)
    ld (sprite_cat_desc + FWK_SPRITE_Y + 1), a
    ld ix, #sprite_cat_desc
    call fwk_sprite_draw_masked
    jr _grb_no_overlay
_grb_draw_mark:
    ;; Draw mark sprite at same position
    ld a, (cell_pos)
    ld (sprite_mark_desc + FWK_SPRITE_X), a
    ld a, (cell_pos + 1)
    ld (sprite_mark_desc + FWK_SPRITE_X + 1), a
    ld a, (cell_pos + 2)
    ld (sprite_mark_desc + FWK_SPRITE_Y), a
    ld a, (cell_pos + 2 + 1)
    ld (sprite_mark_desc + FWK_SPRITE_Y + 1), a
    ld ix, #sprite_mark_desc
    call fwk_sprite_draw_masked
_grb_no_overlay:
    pop bc
    inc c
    jp _grb_col_loop
_grb_next_row:
    inc b
    jp _grb_row_loop
_grb_done:
    ;; Draw cursor
    call _game_render_cursor
    ret

_game_clamp_cursor:
    ;; Clamp cursor_row/col to 0..n-1
    ld a, (cursor_row)
    ld b, a
    ld a, (catdoku_n)
    or a
    jr z, _gcc_col
    dec a
    cp b
    jr nc, _gcc_row_ok
    ld a, (catdoku_n)
    dec a
    ld (cursor_row), a
_gcc_row_ok:
_gcc_col:
    ld a, (cursor_col)
    ld b, a
    ld a, (catdoku_n)
    or a
    ret z
    dec a
    cp b
    jr nc, _gcc_done
    ld a, (catdoku_n)
    dec a
    ld (cursor_col), a
_gcc_done:
    ret

;; ----------------------------------------------------------------------------
;; Cursor: four white corners inside the cell, as the design. With X, Y the
;; first pixel of cell (r,c), the corners are at X+1 / X+13 and Y+1 / Y+13,
;; each 4 pixels long. Erasing redraws the cell.
;; ----------------------------------------------------------------------------
;; ----------------------------------------------------------------------------
;; _game_auto_mark
;;   AUTO MARK option (main menu): after a right cat at the cursor, every empty
;;   cell of its row, its column, its region and its 8 neighbours gets an X,
;;   the cells where no other cat can go. Cats are never removed, so the
;;   marks never need undoing. Does nothing when the option is off.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
_game_auto_mark:
    call save_get_auto_mark
    or a
    ret z
    ld a, (cursor_row)
    ld (am_cat_row), a
    ld b, a
    ld a, (cursor_col)
    ld (am_cat_col), a
    ld c, a
    call board_get_cell           ; A = region of the cat
    ld (am_region), a
    xor a
    ld (am_row), a
_gam_row:
    ld a, (catdoku_n)
    ld hl, #am_row
    cp (hl)
    jp z, _game_render_cursor     ; done: the redraws may have hit the frame
    xor a
    ld (am_col), a
_gam_col:
    ld a, (catdoku_n)
    ld hl, #am_col
    cp (hl)
    jp z, _gam_next_row
    ld a, (am_row)
    ld b, a
    ld a, (am_col)
    ld c, a
    call board_get_mark
    or a                          ; only CELL_EMPTY cells change
    jp nz, _gam_next_col
    ld a, (am_row)                ; same row
    ld hl, #am_cat_row
    cp (hl)
    jr z, _gam_mark
    ld a, (am_col)                ; same column
    ld hl, #am_cat_col
    cp (hl)
    jr z, _gam_mark
    ld a, (am_row)                ; neighbour: row - cat_row + 1 in 0..2 ...
    ld hl, #am_cat_row
    sub (hl)
    inc a
    cp #3
    jr nc, _gam_region
    ld a, (am_col)                ; ... and col - cat_col + 1 in 0..2
    ld hl, #am_cat_col
    sub (hl)
    inc a
    cp #3
    jr c, _gam_mark
_gam_region:
    ld a, (am_row)
    ld b, a
    ld a, (am_col)
    ld c, a
    call board_get_cell
    ld hl, #am_region
    cp (hl)
    jp nz, _gam_next_col
_gam_mark:
    ld a, (am_row)
    ld b, a
    ld a, (am_col)
    ld c, a
    ld d, #CELL_MARK
    call board_set_cell
    ld a, (am_row)
    ld b, a
    ld a, (am_col)
    ld c, a
    call _game_redraw_cell
_gam_next_col:
    ld hl, #am_col
    inc (hl)
    jp _gam_col
_gam_next_row:
    ld hl, #am_row
    inc (hl)
    jp _gam_row

;; ----------------------------------------------------------------------------
;; _game_move_keys
;;   Out: A = move_keys = cursor bits (UP/DOWN/LEFT/RIGHT) to act on this
;;   frame, from fwk_input_repeat: the keys just pressed, then the held ones
;;   after 15 frames and every 4 after that (framework defaults).
;;   Modifies: AF.
;; ----------------------------------------------------------------------------
game_move_keys::
_game_move_keys:
    ld a, (fwk_input_repeat)
    and #INPUT_UP | INPUT_DOWN | INPUT_LEFT | INPUT_RIGHT
    ld (move_keys), a
    ret

;; Modifies: AF, BC, DE, HL.
_game_render_cursor:
    ld a, #CURSOR_MARK_PEN
    call _game_cursor_marks
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    call board_cell_xy            ; D = byte, E = line
    ld a, d
    add a, a                      ; pixels
    inc a
    ld (cursor_px), a
    ld a, e
    inc a
    ld (cursor_py), a
    call _game_cell_table         ; the arms of the cell size
    ld de, #CELL_SPRITE_ARMS
    add hl, de
    ld e, (hl)
    inc hl
    ld d, (hl)
    ld (cursor_table), de
    ;; shadow one pixel right and down first, then the arms on top
    ld a, #CURSOR_SHADOW_PEN
    ld (cursor_pen), a
    ld a, #1
    ld (cursor_off), a
    call _grc_pass
    ld a, #CURSOR_PEN
    ld (cursor_pen), a
    xor a
    ld (cursor_off), a
_grc_pass:
    ld hl, (cursor_table)
_grc_arm:
    ld a, (hl)
    cp #0xFF
    ret z
    ld a, (cursor_px)
    add a, (hl)
    ld b, a
    ld a, (cursor_off)
    add a, b
    ld b, a
    inc hl
    ld a, (cursor_py)
    add a, (hl)
    ld c, a
    ld a, (cursor_off)
    add a, c
    ld c, a
    inc hl
    ld d, (hl)
    inc hl
    ld e, (hl)
    inc hl
    push hl
    ld a, (cursor_pen)
    call ui_rect
    pop hl
    jr _grc_arm

cursor_pen: .db 0
cursor_off: .db 0
cursor_table: .dw 0

;; ----------------------------------------------------------------------------
;; _game_cursor_marks
;;   In: A = pen. Four marks outside the board, three pixels from it (between
;;   the board and its orange frame there is one black pixel; the third is
;;   black on every board size): left and right of the cursor row (1 pixel x
;;   8 lines), above and below its column (8 pixels x 2 lines).
;;   Modifies: AF, BC, DE, HL.
;; ----------------------------------------------------------------------------
_game_cursor_marks:
    ld (gcm_pen), a
    call _game_board_size
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    call board_cell_xy            ; D = byte, E = line of the cursor cell
    ;; rows: y = cell line + (h - 8) / 2, 8 lines
    ld a, (board_cell_h)
    sub #8
    srl a
    add a, e
    ld c, a
    ld a, (board_x)
    add a, a
    sub #3
    ld b, a                       ; left: x = board pixel x - 3
    push de
    push bc
    ld de, #0x0108
    ld a, (gcm_pen)
    call ui_rect
    pop bc
    ld a, (gbs_w)
    add a, #5
    add a, b
    ld b, a                       ; right: x = board pixel x + width + 2
    ld de, #0x0108
    ld a, (gcm_pen)
    call ui_rect
    pop de
    ;; columns: x = 2 * cell byte + (2 * w - 8) / 2, 8 pixels
    ld a, (board_cell_w)
    sub #4
    add a, d
    add a, d
    ld b, a
    ld a, (board_y)
    sub #4
    ld c, a                       ; top: lines board_y - 4 and - 3
    push bc
    ld de, #0x0802
    ld a, (gcm_pen)
    call ui_rect
    pop bc
    ld a, (gbs_h)
    add a, #6
    add a, c
    ld c, a                       ; bottom: lines board_y + height + 2 and + 3
    ld de, #0x0802
    ld a, (gcm_pen)
    jp ui_rect

gcm_pen: .db 0
gcm_size: .db 0

;; dx, dy, width, height of the 8 arms, from (X+1, Y+1)
cursor_arms:
    .db 0, 0, 4, 1,   0, 0, 1, 4      ; top left
    .db 9, 0, 4, 1,   12, 0, 1, 4     ; top right
    .db 0, 12, 4, 1,  0, 9, 1, 4      ; bottom left
    .db 9, 12, 4, 1,  12, 9, 1, 4     ; bottom right
    .db 0xFF
;; The same for 12x16 cells (11x15 inside): arms of 3 and 4, corners at 0 and
;; 8 / 12.
cursor_arms_mid:
    .db 0, 0, 3, 1,   0, 0, 1, 4      ; top left
    .db 6, 0, 3, 1,   8, 0, 1, 4      ; top right
    .db 0, 12, 3, 1,  0, 9, 1, 4      ; bottom left
    .db 6, 12, 3, 1,  8, 9, 1, 4      ; bottom right
    .db 0xFF
;; The same for 10x12 cells (9x11 inside): arms of 3, corners at 0 and 6 / 8,
;; so the shadow (one pixel right and down) stays inside the cell and never
;; covers the gap ticks.
cursor_arms_small:
    .db 0, 0, 3, 1,   0, 0, 1, 3      ; top left
    .db 4, 0, 3, 1,   6, 0, 1, 3      ; top right
    .db 0, 8, 3, 1,   0, 6, 1, 3      ; bottom left
    .db 4, 8, 3, 1,   6, 6, 1, 3      ; bottom right
    .db 0xFF

;; The corners sit inside the cell: redrawing it erases them. The marks
;; outside the board go back to the background.
_game_erase_cursor:
    ld a, #PEN_BG
    call _game_cursor_marks
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    jp _game_redraw_cell

;; ----------------------------------------------------------------------------
;; _game_draw_time
;;   The seconds, double height, in the TIEMPO card of the panel (cleared
;;   first). Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
_game_draw_time:
    ld b, #HUD_VALUE_X
    ld c, #HUD_TIME_Y
    ld de, #HUD_TIME_CLEAR
    ld a, #PEN_CARD
    call ui_rect
    ld hl, (game_timer_seconds)
    call _game_format_number
    ld iy, #game_seconds_buf
    ld b, #HUD_VALUE_X
    ld c, #HUD_TIME_Y
    ld a, #PEN_ACCENT
    jp ui_text_big

;; ----------------------------------------------------------------------------
;; _game_draw_lives
;;   The heart and the lives left in the VIDAS card. Modifies: AF, BC, DE, HL,
;;   IX, IY.
;; ----------------------------------------------------------------------------
_game_draw_lives:
    ld b, #HUD_VALUE_X
    ld c, #HUD_LIVES_Y
    ld de, #HUD_VALUE_CLEAR
    ld a, #PEN_CARD
    call ui_rect
    ld hl, #hud_heart
    ld b, #HUD_VALUE_X
    ld c, #HUD_LIVES_Y
    ld de, #0x0706
    ld a, #PEN_RED
    call ui_pattern
    ld a, (game_lives)
    ld l, a
    ld h, #0
    ld b, #HUD_VALUE_X + 10
    ld c, #HUD_LIVES_Y
    ld a, #PEN_TEXT
    jp game_draw_number_at

hud_heart: .db 0x6C, 0xFE, 0xFE, 0x7C, 0x38, 0x10

;; ----------------------------------------------------------------------------
;; _game_draw_hint_cost
;;   "+n S" in the yellow PISTA card: the seconds the next hint adds.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
_game_draw_hint_cost:
    ld b, #HUD_VALUE_X
    ld c, #HUD_HINT_Y
    ld de, #HUD_VALUE_CLEAR
    ld a, #PEN_ACCENT
    call ui_rect
    ld a, (game_hints_used)
    inc a
    ld b, a
    ld hl, #0
    ld de, #HINT_COST_SECONDS
_gdh_cost:
    add hl, de
    djnz _gdh_cost
    call _game_format_number
    ld iy, #str_hud_plus
    ld b, #HUD_VALUE_X
    ld c, #HUD_HINT_Y
    ld a, #PEN_BG
    call ui_text
    ld iy, #game_seconds_buf
    ld c, #HUD_HINT_Y
    ld a, #PEN_BG
    call ui_text
    ld iy, #str_hud_s
    ld c, #HUD_HINT_Y
    ld a, #PEN_BG
    jp ui_text

;; ----------------------------------------------------------------------------
;; _game_draw_hud
;;   The level name (difficulty and number, double height) and the board size
;;   above the panel, then every card of the panel. Modifies: everything.
;; ----------------------------------------------------------------------------
_game_draw_hud:
    ld a, (current_level_id)
    ld e, #0
_gdhud_diff:
    sub #CATDOKU_LEVELS_PER_DIFF
    jr c, _gdhud_diff_done
    inc e
    jr _gdhud_diff
_gdhud_diff_done:
    add a, #CATDOKU_LEVELS_PER_DIFF + 1
    push af                       ; level number in its difficulty, 1..40
    ld d, #0
    ld hl, #ls_diff_names
    add hl, de
    add hl, de
    ld a, (hl)
    inc hl
    ld h, (hl)
    ld l, a
    push hl
    pop iy
    ld b, #HUD_TITLE_X
    ld c, #HUD_TITLE_Y
    ld a, #PEN_ACCENT
    call ui_text_big              ; B = x after the name
    pop af
    ld hl, #hud_str
    ld (hl), #' '
    inc hl
    call _hud_two_digits
    ld (hl), #0
    ld iy, #hud_str
    ld c, #HUD_TITLE_Y
    ld a, #PEN_TEXT
    call ui_text_big
    ;; board size: "NXN"
    ld hl, #hud_str
    ld a, (catdoku_n)
    call _hud_size_digits
    ld (hl), #'X'
    inc hl
    ld a, (catdoku_n)
    call _hud_size_digits
    ld (hl), #0
    ld iy, #hud_str
    ld b, #HUD_SIZE_X
    ld c, #HUD_SIZE_Y
    ld a, #PEN_TEXT2
    call ui_text
    ;; best time of the level, or "--"
    ld a, (current_level_id)
    call save_get_time
    ld iy, #str_hud_none
    ld a, h
    or l
    jr z, _gdhud_best
    call _game_format_number
    ld iy, #game_seconds_buf
_gdhud_best:
    ld b, #HUD_VALUE_X
    ld c, #HUD_BEST_Y
    ld a, #PEN_TEXT
    call ui_text
    call _game_draw_lives
    call _game_draw_hint_cost
    jp _game_draw_time

;; In: A = 0..99, HL = buffer. Two digits at HL (a leading 0); HL after them.
;; Modifies: AF, HL.
_hud_two_digits:
    push bc
    ld b, #'0' - 1
_htd_tens:
    inc b
    sub #10
    jr nc, _htd_tens
    add a, #'0' + 10
    ld (hl), b
    inc hl
    ld (hl), a
    inc hl
    pop bc
    ret

;; In: A = 1..11, HL = buffer. One digit, or two from 10. Modifies: AF, HL.
_hud_size_digits:
    cp #10
    jr nc, _hud_two_digits
    add a, #'0'
    ld (hl), a
    inc hl
    ret

hud_str: .ds 8
str_hud_plus: .asciz "+"
str_hud_s: .asciz " S"
str_hud_none: .asciz "--"

;; ----------------------------------------------------------------------------
;; game_draw_number_at
;;   In: HL = 0..9999, B = x, C = y (pixels), A = pen. Draws it in the UI font.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
game_draw_number_at::
    push af
    push bc
    call _game_format_number
    pop bc
    pop af
    ld iy, #game_seconds_buf
    jp ui_text

;; In: HL = 0..9999. Out: game_seconds_buf = its decimal digits, NUL ended.
;; Modifies: AF, BC, DE, HL, IX.
game_format_number::
_game_format_number:
    xor a
    ld (gds_thousand), a
    ld ix, #game_seconds_buf
    ld bc, #1000
_gds_thousands:
    or a
    sbc hl, bc
    jr c, _gds_thousands_done
    inc a
    jr _gds_thousands
_gds_thousands_done:
    add hl, bc                    ; HL = 0..999
    or a
    jr z, _gds_no_thousands
    add a, #'0'
    ld (ix), a
    inc ix
    ld (gds_thousand), a          ; the hundreds and tens must show now
_gds_no_thousands:
    ex de, hl
    ;; hundreds
    ld b, #0
_gds_hundreds:
    ld a, d
    or e
    jr z, _gds_hundreds_done
    ld a, e
    sub #100
    ld c, a
    ld a, d
    sbc a, #0
    jr c, _gds_hundreds_done
    ld e, c
    ld d, a
    inc b
    jr _gds_hundreds
_gds_hundreds_done:
    ;; tens
    ld c, #0
_gds_tens:
    ld a, d
    or e
    jr z, _gds_tens_done
    ld a, e
    sub #10
    ld l, a
    ld a, d
    sbc a, #0
    jr c, _gds_tens_done
    ld e, l
    ld d, a
    inc c
    jr _gds_tens
_gds_tens_done:
    ;; hundreds if > 0 or after a thousands digit; tens if > 0 or after either
    ld a, b
    or a
    jr nz, _gds_store_hundreds
    ld a, (gds_thousand)
    or a
    jr z, _gds_skip_hundreds
_gds_store_hundreds:
    ld a, b
    add a, #'0'
    ld (ix), a
    inc ix
    ld (gds_thousand), a          ; leading digit written
_gds_skip_hundreds:
    ld a, c
    or a
    jr nz, _gds_store_tens
    ld a, (gds_thousand)
    or a
    jr z, _gds_skip_tens
_gds_store_tens:
    ld a, c
    add a, #'0'
    ld (ix), a
    inc ix
_gds_skip_tens:
    ;; ones always
    ld a, e
    add a, #'0'
    ld (ix), a
    inc ix
    ld (ix), #0
    ret

;; ----------------------------------------------------------------------------
;; Hint display
;;   _game_hint_blink: every HINT_BLINK_FRAMES, the hint cells switch between
;;   white and their colour, HINT_BLINKS times (ending in their colour).
;;   _game_hint_end: ends the hint shown (cells back, help line back).
;;   _game_hint_text: the hint in words on the help bar.
;;   _game_cell_rc: A = cell -> B = row, C = column.
;; ----------------------------------------------------------------------------
game_hint_blink::
_game_hint_blink:
    ld a, (hint_active)
    or a
    ret z
    ld a, (hint_pos)              ; a phase being drawn: the next cells
    cp #0xFF
    jr nz, _ghb_draw
    ld a, (hint_toggles)
    or a
    ret z
    ld hl, #hint_timer
    dec (hl)
    ret nz
    ld (hl), #HINT_BLINK_FRAMES
    dec a
    ld (hint_toggles), a
    ld a, (hint_on)
    xor #1
    ld (hint_on), a
    xor a
    ld (hint_pos), a
_ghb_draw:
    ld a, #HINT_CELLS_PER_FRAME
    jr _game_hint_cells

_game_hint_end:
    ld a, (hint_active)
    or a
    ret z
    xor a
    ld (hint_active), a
    ld (hint_toggles), a
    ld a, (hint_on)               ; cells white, or a phase half drawn
    ld b, a
    ld a, (hint_pos)
    inc a                         ; 0xFF -> 0
    or b
    jr z, _ghe_help
    xor a
    ld (hint_on), a
    ld (hint_pos), a
    ld a, #CATDOKU_MAX_CELLS      ; all of them now
    call _game_hint_cells
_ghe_help:
    jp _game_help_clear

;; Redraws up to A hint cells from hint_pos (white while hint_on); when the
;; last one is drawn, hint_pos = 0xFF and the cursor is drawn again.
_game_hint_cells:
    ld (ghc_left), a
    ld a, (hint_on)
    or a
    ld a, #0xFF
    jr z, _ghc_pen
    ld a, (hint_pen)
_ghc_pen:
    ld (fc_override), a
    ld a, (catdoku_n)
    ld b, a
    ld c, a
    xor a
_ghc_nn:
    add a, b
    dec c
    jr nz, _ghc_nn
    ld (ghc_nn), a
    ld a, (hint_pos)
_ghc_cell:
    ld (ghc_i), a
    ld hl, #ghc_nn
    cp (hl)
    jr z, _ghc_done
    ld hl, #hint_blink
    ld e, a
    ld d, #0
    add hl, de
    ld a, (hl)
    or a
    jr z, _ghc_next
    ld a, (ghc_left)
    or a
    jr z, _ghc_pause
    dec a
    ld (ghc_left), a
    ld a, (ghc_i)
    call _game_cell_rc
    call _game_redraw_cell
_ghc_next:
    ld a, (ghc_i)
    inc a
    jr _ghc_cell
_ghc_pause:
    ld a, (ghc_i)                 ; the rest on the next frame
    ld (hint_pos), a
    ld a, #0xFF
    ld (fc_override), a
    ret
_ghc_done:
    ld a, #0xFF
    ld (hint_pos), a
    ld (fc_override), a
    jp _game_render_cursor

_game_cell_rc:
    ld b, #0
    ld hl, #catdoku_n
_gcr:
    cp (hl)
    jr c, _gcr_done
    sub (hl)
    inc b
    jr _gcr
_gcr_done:
    ld c, a
    ret

game_help_clear::
_game_help_clear:
    ld b, #HELP_X
    ld c, #HELP_Y - 3
    ld d, #HELP_WIDTH
    ld e, #12
    ld a, #PEN_CARD
    jp ui_rect

_game_hint_text:
    ld de, #hint_text
    ld a, (hint_kind)
    cp #HINT_RULED
    ld hl, #str_hint_ruled
    jr z, _ght_copy
    cp #HINT_TRIAL
    ld hl, #str_hint_trial
    jr z, _ght_copy
    cp #HINT_ONE
    jr nz, _ght_fit
    ld hl, #str_hint_one
    call _ght_append
    ld a, (hint_fam_a)
    call _ght_name
    jr _ght_show
_ght_fit:
    ld a, (hint_k)
    cp #1
    jr nz, _ght_many
    ld hl, #str_hint_this         ; "ESTA <A> CABE EN UNA <B>"
    call _ght_append
    ld a, (hint_fam_a)
    call _ght_name
    ld hl, #str_hint_fits_one
    call _ght_append
    ld a, (hint_fam_b)
    call _ght_name
    jr _ght_show
_ght_many:
    ld hl, #str_hint_these        ; "ESTAS <k> <A>S CABEN EN <k> <B>S"
    call _ght_append
    call _ght_digit
    ld a, (hint_fam_a)
    call _ght_plural
    ld hl, #str_hint_fit_in
    call _ght_append
    call _ght_digit
    ld a, (hint_fam_b)
    call _ght_plural
    jr _ght_show
_ght_copy:
    call _ght_append
_ght_show:
    xor a
    ld (de), a
    call _game_help_clear
    ld iy, #hint_text
    jp ui_help_centred

;; Appends the string at HL to DE (without its NUL). Modifies: AF, DE, HL.
_ght_append:
    ld a, (hl)
    or a
    ret z
    ld (de), a
    inc hl
    inc de
    jr _ght_append

;; Appends "FILA", "COLUMNA" or "REGION" (A = family). Modifies: AF, DE, HL.
_ght_name:
    ld hl, #str_hint_row
    or a
    jr z, _ght_append
    ld hl, #str_hint_column
    dec a
    jr z, _ght_append
    ld hl, #str_hint_region
    jr _ght_append

;; Appends the plural: "FILAS", "COLUMNAS" or "REGIONES" (A = family).
;; Modifies: AF, DE, HL.
_ght_plural:
    push af
    call _ght_name
    pop af
    cp #2
    ld a, #'E'
    jr nz, _ghp_s
    ld (de), a
    inc de
_ghp_s:
    ld a, #'S'
    ld (de), a
    inc de
    ret

;; Appends hint_k and a space. Modifies: AF, DE.
_ght_digit:
    ld a, (hint_k)
    add a, #'0'
    ld (de), a
    inc de
    ld a, #' '
    ld (de), a
    inc de
    ret

ghc_i: .db 0
ghc_left: .db 0
ghc_nn: .db 0
str_hint_ruled: .asciz "UN GATO DESCARTA ESTAS CASILLAS"
str_hint_trial: .asciz "UN GATO AQUI LLEVA A CONTRADICCION"
str_hint_one: .asciz "SOLO QUEDA UN SITIO EN ESTA "
str_hint_this: .asciz "ESTA "
str_hint_fits_one: .asciz " CABE EN UNA "
str_hint_these: .asciz "ESTAS "
str_hint_fit_in: .asciz " CABEN EN "
str_hint_row: .asciz "FILA"
str_hint_column: .asciz "COLUMNA"
str_hint_region: .asciz "REGION"

;; ----------------------------------------------------------------------------
;; Animations
;;   game_rand: Out A = next pseudo-random byte (x * 5 + 1 mod 256, full
;;   period). Preserves BC.
;;   _game_cat_frame: In B, C = cell, A = 0 eyes closed, 1 hop. Draws that
;;   frame of the cat (the cell's size) over the cell. Preserves BC.
;;   _game_nth_cat: In A = k. Out B, C = the cell of the k-th cat, reading
;;   order. Modifies: AF, BC, DE, HL.
;;   _game_anim_blink: once per frame while playing. Every ANIM_BLINK_GAP +
;;   0..ANIM_BLINK_GAP_RANDOM frames a placed cat, at random, closes its eyes
;;   for ANIM_BLINK_FRAMES; not while a hint blinks nor with
;;   catdoku_anim_hold. _game_blink_stop opens them at once.
;;   game_wave_update: STATE_WAVE, once per frame: cat k hops from frame
;;   WAVE_STEP * k for WAVE_HOP frames; WAVE_PAUSE frames after the last one,
;;   and once SFX_VICTORY is over, game_finish_win.
;; ----------------------------------------------------------------------------
game_rand::
    push bc
    ld a, (rng_seed)
    ld b, a
    add a, a
    add a, a
    add a, b
    inc a
    ld (rng_seed), a
    pop bc
    ret

;; game_anim_reset: a new level starts with no blink pending (menu_start_level).
game_anim_reset::
    ld a, #0xFF
    ld (blink_cell), a
    ld a, #ANIM_BLINK_GAP
    ld (blink_wait), a
    ret

_game_cat_frame:
    push bc
    ld b, a
    call _game_cell_table
    ld a, b
    add a, a
    add a, #CELL_SPRITE_ANIM
    ld e, a
    ld d, #0
    add hl, de
    ld e, (hl)
    inc hl
    ld d, (hl)
    ld (sprite_anim_desc), de
    ld a, (board_cell_w)
    ld (sprite_anim_desc + FWK_SPRITE_WIDTH), a
    ld a, (board_cell_h)
    ld (sprite_anim_desc + FWK_SPRITE_HEIGHT), a
    pop bc
    push bc
    call board_cell_xy
    ld ix, #sprite_anim_desc
    ld FWK_SPRITE_X(ix), d
    ld FWK_SPRITE_X + 1(ix), #0
    ld FWK_SPRITE_Y(ix), e
    ld FWK_SPRITE_Y + 1(ix), #0
    call fwk_sprite_draw_masked
    pop bc
    ret


_game_nth_cat:
    ld d, a                       ; D = cats still to skip
    ld b, #0
_gnc_row:
    ld c, #0
_gnc_col:
    push de
    call board_get_mark
    pop de
    cp #CELL_CAT
    jr nz, _gnc_next
    ld a, d
    or a
    ret z
    dec d
_gnc_next:
    inc c
    ld a, (catdoku_n)
    cp c
    jr nz, _gnc_col
    inc b
    cp b
    jr nz, _gnc_row
    ret

;; Puts the cursor back when it is on cell (B, C). Preserves BC.
_game_cursor_if_on:
    ld a, (cursor_row)
    cp b
    ret nz
    ld a, (cursor_col)
    cp c
    ret nz
    push bc
    call _game_render_cursor
    pop bc
    ret

_game_anim_blink:
    ld a, (blink_cell)
    cp #0xFF
    jr z, _gab_wait
    ld hl, #blink_left
    dec (hl)
    ret nz
_game_blink_stop:
    ld a, (blink_cell)
    cp #0xFF
    ret z
    call _game_cell_rc            ; B, C
    call _game_redraw_cell        ; the cat with its eyes open
    call _game_cursor_if_on
    ld a, #0xFF
    ld (blink_cell), a
    jr _gab_schedule
_gab_wait:
    ld hl, #blink_wait
    dec (hl)
    ret nz
    ld a, (catdoku_anim_hold)
    or a
    jr nz, _gab_schedule
    ld a, (hint_active)
    or a
    jr nz, _gab_schedule
    ld a, (catdoku_found_cnt)
    or a
    jr z, _gab_schedule
    ld b, a                       ; k = random mod cats placed
    call game_rand
_gab_mod:
    cp b
    jr c, _gab_pick
    sub b
    jr _gab_mod
_gab_pick:
    call _game_nth_cat            ; B, C
    ld a, b                       ; blink_cell = row * n + col
    ld e, c
    ld d, a
    ld a, (catdoku_n)
    ld h, a
    xor a
_gab_index:
    dec d
    jp m, _gab_index_done
    add a, h
    jr _gab_index
_gab_index_done:
    add a, e
    ld (blink_cell), a
    ld a, #ANIM_BLINK_FRAMES
    ld (blink_left), a
    xor a                         ; eyes closed
    call _game_cat_frame
    jp _game_cursor_if_on
_gab_schedule:
    call game_rand
    and #ANIM_BLINK_GAP_RANDOM
    add a, #ANIM_BLINK_GAP
    ld (blink_wait), a
    ret

game_wave_update::
    ld a, (wave_frame)
    inc a
    ld (wave_frame), a
    dec a
    ;; a cat goes up: frame = WAVE_STEP * k
    call _gwu_div
    jr nz, _gwu_down
    ld hl, #catdoku_n
    cp (hl)
    jr nc, _gwu_down
    call _game_nth_cat
    call _game_fill_cell
    ld a, #1                      ; hop
    call _game_cat_frame
    call _game_cursor_if_on
_gwu_down:
    ;; and comes down WAVE_HOP frames later
    ld a, (wave_frame)
    dec a
    sub #WAVE_HOP
    jr c, _gwu_end
    call _gwu_div
    jr nz, _gwu_end
    ld hl, #catdoku_n
    cp (hl)
    jr nc, _gwu_end
    call _game_nth_cat
    call _game_redraw_cell
    call _game_cursor_if_on
_gwu_end:
    ;; done WAVE_PAUSE frames after the last cat came down
    ld a, (catdoku_n)
    dec a
    ld b, a
    xor a
_gwu_last:
    add a, #WAVE_STEP
    djnz _gwu_last                ; A = WAVE_STEP * (n - 1): the last cat goes up
    add a, #WAVE_HOP + WAVE_PAUSE
    ld b, a
    ld a, (wave_frame)
    cp b
    ret c
    ld a, (music_hold)            ; the disc write would cut the victory tune
    or a
    ret nz
    jp game_finish_win

;; In A = frame. Out: Z if a multiple of WAVE_STEP, A = frame / WAVE_STEP.
_gwu_div:
    ld b, #0
_gwud_loop:
    cp #WAVE_STEP
    jr c, _gwud_done
    sub #WAVE_STEP
    inc b
    jr _gwud_loop
_gwud_done:
    or a
    ld a, b
    ret

