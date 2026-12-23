;; tutorial.s - The three rules of the cats, one lesson each (STATE_TUTORIAL)
;;
;; The lessons of CatDokuApp (src/core/tutorial.ts there): a cat is already on
;; a 5x5 board and the cells to try blink. The player breaks the rule, both
;; cats turn red and the text says why; then the cells the rule excludes get
;; an X and the player places a cat where it can go. No clock, no lives.
;;
;; It opens by itself on the first NEW GAME (a bit of CATDOKU.SAV remembers
;; it) and from the rules screen. ESC skips it.

.module game_tutorial
.include "common.inc"

.area _DATA
tutorial_hold:: .db 0             ; 1: NEW GAME never opens it (tests)
tut_exit: .db 0                   ; STATE_* to go to at the end
tut_step:: .db 0                  ; 0..TUT_STEPS - 1, TUT_STEPS: the last screen
tut_phase:: .db 0                 ; 0: waiting for the cat, 1: it is on the board
;; The current step, copied from tut_steps
tut_entry:
tut_cat: .db 0, 0                 ; row, column of the cat already placed
tut_ask: .db 0                    ; TUT_*: the rule to break; 0: place a right cat
tut_done: .db 0                   ; TUT_*: rules already seen, their cells have an X
tut_title: .dw 0
tut_text: .dw 0                   ; what to do
tut_result: .dw 0                 ; what is said with the second cat on the board

.area _CODE

;; Relation of a cell with the cat (_tut_relation). Only the cell of the cat
;; itself has TUT_ROW and TUT_COLUMN together.
TUT_REGION = 0x01
TUT_ROW = 0x02
TUT_COLUMN = 0x04
TUT_TOUCH = 0x08

TUT_N = 5
TUT_CELLS = 25
TUT_STEPS = 7
TUT_STEP_SIZE = 10
TUT_TITLE_Y = 24
TUT_TEXT_Y = 152                  ; two lines under the board
TUT_CLASH_PHASES = 7              ; odd: the cells stay red

tut_grid:
    .db 0, 0, 0, 1, 1
    .db 2, 0, 1, 1, 1
    .db 2, 2, 3, 3, 1
    .db 2, 3, 3, 4, 4
    .db 2, 3, 4, 4, 4

tut_steps::
    .db 2, 3, TUT_REGION, 0
    .dw str_tut_1, str_tut_ask_1, str_tut_why_1
    .db 2, 3, 0, TUT_REGION
    .dw str_tut_1, str_tut_place, str_tut_right
    .db 1, 3, TUT_ROW, 0
    .dw str_tut_2, str_tut_ask_2, str_tut_why_2
    .db 1, 3, TUT_COLUMN, TUT_ROW
    .dw str_tut_2, str_tut_ask_3, str_tut_why_3
    .db 1, 3, 0, TUT_ROW + TUT_COLUMN
    .dw str_tut_2, str_tut_place, str_tut_right
    .db 2, 2, TUT_TOUCH, 0
    .dw str_tut_3, str_tut_ask_4, str_tut_why_4
    .db 2, 2, 0, TUT_TOUCH
    .dw str_tut_3, str_tut_place, str_tut_right

str_tut_1: .asciz "ONE CAT PER COLOUR"
str_tut_2: .asciz "ONE PER ROW AND COLUMN"
str_tut_3: .asciz "CATS NEVER TOUCH"
str_tut_ask_1: .asciz "TRY ANOTHER CAT IN ITS COLOUR"
str_tut_ask_2: .asciz "TRY ANOTHER CAT IN ITS ROW"
str_tut_ask_3: .asciz "NOW TRY IN ITS COLUMN"
str_tut_ask_4: .asciz "TRY ANOTHER CAT NEXT TO IT"
str_tut_place: .asciz "X: NO CAT CAN GO THERE"
str_tut_where: .asciz "PUT IT ON A BLINKING CELL"
str_tut_why_1: .asciz "NO! ONLY ONE CAT IN EACH COLOUR"
str_tut_why_2: .asciz "NO! ONLY ONE CAT IN EACH ROW"
str_tut_why_3: .asciz "NO! ONLY ONE CAT IN EACH COLUMN"
str_tut_why_4: .asciz "TOO CLOSE! NOT EVEN DIAGONALLY"
str_tut_right: .asciz "WELL DONE! THIS CAT IS RIGHT"
str_tut_keys: .asciz "RETURN:CAT  ESC:SKIP"
str_tut_next: .asciz "RETURN:NEXT  ESC:SKIP"
str_tut_end: .asciz "READY TO PLAY!"
str_tut_end_1: .asciz "RETURN PLACES A CAT"
str_tut_end_2: .asciz "SPACE MARKS A CELL WITH X"
str_tut_end_3: .asciz "H GIVES YOU A HINT"

;; ----------------------------------------------------------------------------
;; tutorial_open
;;   In: A = STATE_* to go to when it ends or is skipped. Modifies: AF.
;; ----------------------------------------------------------------------------
tutorial_open::
    ld (tut_exit), a
    ld a, #STATE_TUTORIAL
    ld (game_state), a
    ld a, #1
    ld (menu_dirty), a
    ret

;; ----------------------------------------------------------------------------
;; tutorial_update
;;   STATE_TUTORIAL, once per frame. Uses the board (catdoku_grid and
;;   catdoku_marks) and the blink of the hints (hint_blink, hint_pen).
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
tutorial_update::
    ld a, (menu_dirty)
    or a
    jr z, _tu_running
    xor a
    ld (menu_dirty), a
    ld (tut_step), a
    ld a, #TUT_N
    ld (catdoku_n), a
    call board_layout
    ld hl, #tut_grid
    ld de, #catdoku_grid
    ld bc, #TUT_CELLS
    ldir
    jp _tut_show_step

_tu_running:
    call game_hint_blink
    ld a, (fwk_input_pressed)
    or a
    jr z, _tu_move
    bit 7, a                      ; ESC: skip
    jp nz, _tut_leave
    ld b, a
    ld a, (tut_step)
    cp #TUT_STEPS                 ; last screen: any key
    jp z, _tut_leave
    ld a, b
    and #INPUT_CAT
    jr nz, _tu_return
_tu_move:
    ld a, (tut_step)
    cp #TUT_STEPS
    ret z
    ld a, (tut_phase)
    or a
    ret nz                        ; reading why: only RETURN and ESC
    ld a, #HINT_BLINKS            ; the cells to try never stop blinking
    ld (hint_toggles), a
    call game_move_keys
    jp game_move_cursor

_tu_return:
    ld a, (tut_phase)
    or a
    jr nz, _tu_next
    ;; A cat at the cursor: only on a blinking cell
    ld a, (cursor_row)
    ld b, a
    ld a, (cursor_col)
    ld c, a
    call _tut_index
    ld hl, #hint_blink
    add hl, de
    ld a, (hl)
    or a
    ld a, #SFX_ERROR
    jp z, music_sfx
    ld hl, #catdoku_marks
    add hl, de
    ld (hl), #CELL_CAT
    ld a, #1
    ld (tut_phase), a
    call _tut_blink_stop
    ld a, (tut_ask)
    or a
    ld a, #SFX_CAT
    jr z, _tu_sound
    ;; It breaks the rule: both cats blink in red and stay red
    ld hl, #catdoku_marks
    ld de, #hint_blink
    ld b, #TUT_CELLS
_tu_clash:
    ld a, (hl)
    cp #CELL_CAT
    ld a, #1
    jr z, _tu_clash_cell
    xor a
_tu_clash_cell:
    ld (de), a
    inc hl
    inc de
    djnz _tu_clash
    ld a, #PEN_RED
    ld (hint_pen), a
    ld a, #TUT_CLASH_PHASES
    call _tut_blink_start
    ld a, #SFX_ERROR
_tu_sound:
    call music_sfx
    call game_render_board
    call _tut_text_clear
    ld iy, (tut_result)
    ld c, #TUT_TEXT_Y
    ld a, #PEN_YELLOW
    call menu_text_centred
    call game_help_clear
    ld iy, #str_tut_next
    jp ui_help_centred

_tu_next:
    ld hl, #tut_step
    inc (hl)
    ; fall through

;; Draws the step tut_step: the whole screen when it starts a lesson, else the
;; board and the text.
_tut_show_step:
    call _tut_blink_stop
    ld a, (tut_step)
    cp #TUT_STEPS
    jp z, _tut_last_screen
    add a, a
    ld c, a
    add a, a
    add a, a
    add a, c                      ; x10 (TUT_STEP_SIZE)
    ld c, a
    ld b, #0
    ld hl, #tut_steps
    add hl, bc
    ld de, #tut_entry
    ld bc, #TUT_STEP_SIZE
    ldir
    xor a
    ld (tut_phase), a
    ;; Each cell: its mark, and whether it blinks (hint_blink)
    ld b, a
_tss_row:
    ld c, #0
_tss_col:
    call _tut_relation
    ld l, a                       ; L = relation, H = mark
    ld h, #CELL_CAT
    and #TUT_ROW + TUT_COLUMN
    cp #TUT_ROW + TUT_COLUMN
    ld a, #0                      ; A = blink
    jr z, _tss_store
    ld h, #CELL_MARK
    ld a, (tut_done)
    and l
    ld a, #0
    jr nz, _tss_store
    ld h, #CELL_EMPTY
    ld a, (tut_ask)
    or a
    jr z, _tss_place
    and l                         ; breaks the rule: try it
    jr _tss_store
_tss_place:
    or l
    ld a, #1                      ; no rule against it: a right cell
    jr z, _tss_store
    xor a
_tss_store:
    push af
    push hl
    call _tut_index
    pop hl
    ld a, h
    ld hl, #catdoku_marks
    add hl, de
    ld (hl), a
    ld hl, #hint_blink
    add hl, de
    pop af
    ld (hl), a
    inc c
    ld a, c
    cp #TUT_N
    jr nz, _tss_col
    inc b
    ld a, b
    cp #TUT_N
    jr nz, _tss_row
    ;; A lesson starts: background, title, frame, the cursor on the cat
    ld a, (tut_done)
    or a
    jr nz, _tss_same_lesson
    ld a, #UI_BG_PLAIN
    call ui_show_background
    ld iy, (tut_title)
    ld c, #TUT_TITLE_Y
    call menu_title_box
    call game_draw_frame
    ld hl, (tut_cat)
    ld a, l
    ld (cursor_row), a
    ld a, h
    ld (cursor_col), a
_tss_same_lesson:
    call game_render_board
    ld a, #HINT_BLINKS
    call _tut_blink_start
    call _tut_text_clear
    ld iy, (tut_text)
    ld c, #TUT_TEXT_Y
    ld a, #PEN_WHITE
    call menu_text_centred
    ld iy, #str_tut_where
    ld c, #TUT_TEXT_Y + 10
    ld a, #PEN_WHITE
    call menu_text_centred
    call game_help_clear
    ld iy, #str_tut_keys
    jp ui_help_centred

_tut_last_screen:
    ld a, #SFX_VICTORY
    call music_sfx
    ld a, #UI_BG_PLAIN
    call ui_show_background
    ld iy, #str_tut_end
    ld c, #MV_TITLE_Y
    call menu_title_box
    ld iy, #str_tut_end_1
    ld c, #MV_TIME_Y
    ld a, #PEN_WHITE
    call menu_text_centred
    ld iy, #str_tut_end_2
    ld c, #MV_TIME_Y + 12
    ld a, #PEN_WHITE
    call menu_text_centred
    ld iy, #str_tut_end_3
    ld c, #MV_TIME_Y + 24
    ld a, #PEN_WHITE
    call menu_text_centred
    ld iy, #str_rules_key         ; "PRESS ANY KEY"
    jp ui_help_centred

;; To tut_exit. The first time it is also remembered on the disc.
_tut_leave:
    call _tut_blink_stop
    ld a, (tut_exit)
    ld (game_state), a
    ld a, #1
    ld (menu_dirty), a
    call save_set_tutorial
    ret nz                        ; already there
    jp save_write_settings

;; In: A = phases. The cells of hint_blink start blinking on the next frame.
;; Modifies: AF.
_tut_blink_start:
    ld (hint_toggles), a
    ld a, #1
    ld (hint_active), a
    ld (hint_timer), a
    ret

;; The blink state back to rest, as the game expects it. Nothing is redrawn.
;; Modifies: AF.
_tut_blink_stop:
    xor a
    ld (hint_active), a
    ld (hint_on), a
    dec a
    ld (hint_pos), a
    ld (fc_override), a
    ld a, #PEN_WHITE
    ld (hint_pen), a
    ret

;; The two lines of text under the board, black. Modifies: AF, BC, DE, HL.
_tut_text_clear:
    ld b, #HELP_X
    ld c, #TUT_TEXT_Y
    ld d, #HELP_WIDTH
    ld e, #16
    xor a                         ; PEN_BLACK
    jp ui_rect

;; In: B = row, C = column. Out: DE = row * 5 + column. Preserves BC, HL.
_tut_index:
    ld a, b
    add a, a
    add a, a
    add a, b
    add a, c
    ld e, a
    ld d, #0
    ret

;; In: B = row, C = column. Out: A = TUT_* that the cell shares with the cat.
;; Preserves BC. Modifies: AF, DE, HL.
_tut_relation:
    push bc
    call board_get_cell           ; (destroys B)
    ld (tut_region), a
    ld hl, (tut_cat)
    ld b, l
    ld c, h
    call board_get_cell
    pop bc
    ld hl, #tut_region
    cp (hl)
    ld e, #0
    jr nz, _tr_row
    ld e, #TUT_REGION
_tr_row:
    ld hl, (tut_cat)              ; L = row, H = column
    ld d, #0                      ; D = 1: the rows touch
    ld a, b
    sub l
    jr nz, _tr_near_row
    set 1, e                      ; TUT_ROW
_tr_near_row:
    inc a                         ; difference -1..1 -> 0..2
    cp #3
    jr nc, _tr_column
    inc d
_tr_column:
    ld a, c
    sub h
    jr nz, _tr_near_column
    set 2, e                      ; TUT_COLUMN
_tr_near_column:
    inc a
    cp #3
    jr nc, _tr_done
    dec d
    jr nz, _tr_done
    set 3, e                      ; TUT_TOUCH
_tr_done:
    ld a, e
    ret

.area _DATA
tut_region: .db 0
