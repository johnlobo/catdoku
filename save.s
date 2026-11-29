;; save.s - Save/load progress for Catdoku
;; Reads CATDOKU.SAV at boot (fwk_disk_load) and writes it with fwk_disk_save
;; after every completed level and option change.

.module game_save
.globl catdoku_save_buffer, catdoku_save_count, catdoku_save_loaded
.globl save_load, save_is_completed, save_write, save_get_time
.globl save_get_auto_mark, save_toggle_auto_mark, save_write_settings, save_reset_progress
.globl save_get_resume, save_store_resume, save_forget_resume, save_drop_resume
.include "common.inc"

;; ---- Data area ----
.area _DATA

;; "CATDOKU" + version, then the unfinished game (level id, 0xFF for none;
;; seconds, low and high; the 81 cells of catdoku_marks; lives left; hints
;; used), then one 5-byte
;; entry per completed level: level id, time low, time high, 0, 0. 0xFF ends
;; the list. Bit 7 of the version byte (offset 7) is the AUTO MARK option.
SAVE_HEADER_SIZE = 8
SAVE_RESUME_SIZE = 86
SAVE_ENTRIES_OFFSET = 94          ; SAVE_RESUME_OFFSET (common.inc) + SAVE_RESUME_SIZE
SAVE_ENTRY_SIZE = 5
SAVE_ENTRIES_V3 = 92              ; where version 3 kept its entries
SAVE_FLAGS_OFFSET = 7
SAVE_FLAG_AUTO_MARK = 0x80
;; Version 3 added the unfinished game, version 4 its lives and hints used.
;; Versions 2 and 3 have the same levels: their entries move after the
;; current block (a version-3 unfinished game gets 1 life and 0 hints). A
;; version-1 file refers to other boards, so loading one forgets its progress
;; and keeps AUTO MARK.
SAVE_VERSION = 4
SAVE_ENTRIES_SIZE = 1000          ; CATDOKU_NUM_LEVELS * SAVE_ENTRY_SIZE
SAVE_BUFFER_SIZE = 1094           ; SAVE_ENTRIES_OFFSET + SAVE_ENTRIES_SIZE

catdoku_save_buffer:: .ds SAVE_BUFFER_SIZE
catdoku_save_count:: .db 0        ; number of completed levels in buffer
catdoku_save_loaded:: .db 0       ; 1 once save_load ran
catdoku_save_filename:: .asciz "CATDOKU.SAV"
catdoku_save_filename_len = 11
sw_level: .db 0
sl_keep: .db 0                    ; AUTO MARK bit carried over a version change
sw_time: .dw 0

;; "SAVING" message: a box over the board (bytes 24..55 = pixels 48..111,
;; lines 88..111). The background is captured first and put back afterwards.
SAVE_MSG_WIDTH = 32
SAVE_MSG_HEIGHT = 24
save_msg_window: .db 24
    .dw 88
    .db SAVE_MSG_WIDTH, SAVE_MSG_HEIGHT, 0x00, 0x00
save_msg_background: .ds SAVE_MSG_WIDTH * SAVE_MSG_HEIGHT

;; fwk_disk_save descriptor (resources/disk.inc). The firmware keeps Mode 0
;; and the game's inks while it writes, so the screen does not change.
save_descriptor:
    .dw catdoku_save_filename
    .db catdoku_save_filename_len
    .dw catdoku_save_buffer
    .dw SAVE_BUFFER_SIZE
    .dw save_disk_buffer
    .dw save_palette_fw
    .db 0
;; catdoku_game_palette as firmware colour numbers (assets/palette.json), then
;; the border (blue).
save_palette_fw: .db 0, 1, 13, 10, 24, 17, 3, 15, 12, 19, 23, 6, 26, 5, 21, 25, 1
save_disk_buffer: .ds FWK_DISK_BUFFER_SIZE

;; ---- Code area ----
.area _CODE

;; ----------------------------------------------------------------------------
;; save_load
;;   Reads CATDOKU.SAV if the disc has one, else starts an empty save.
;;   Called once at boot, while the firmware is still on.
;;   Modifies: AF, BC, DE, HL, catdoku_save_*.
;; ----------------------------------------------------------------------------
save_load::
    ;; Whole buffer to 0xFF first, so a short file still ends with the marker
    ld hl, #catdoku_save_buffer
    ld (hl), #0xFF
    ld de, #catdoku_save_buffer + 1
    ld bc, #SAVE_BUFFER_SIZE - 1
    ldir
    ld hl, #catdoku_save_filename
    ld b, #catdoku_save_filename_len
    ld de, #catdoku_save_buffer
    call fwk_disk_load
    jr nc, _sl_empty
    ld a, (catdoku_save_buffer)
    cp #'C'
    jr nz, _sl_empty
    ld a, (catdoku_save_buffer + 1)
    cp #'A'
    jr nz, _sl_empty
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #0x7F
    cp #SAVE_VERSION
    jr z, _sl_current
    cp #3
    jr z, _sl_from_3
    cp #2
    jr z, _sl_from_2
    ;; Another version: its levels are other boards. Keep only AUTO MARK.
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_FLAG_AUTO_MARK
    ld (sl_keep), a
    jr _sl_reset
_sl_current:
    ;; Count entries up to the 0xFF marker
    ld hl, #catdoku_save_buffer + SAVE_ENTRIES_OFFSET
    ld de, #SAVE_ENTRY_SIZE
    ld c, #0
_sl_count:
    ld a, (hl)
    cp #0xFF
    jr z, _sl_counted
    ld a, c
    cp #CATDOKU_NUM_LEVELS
    jr z, _sl_counted
    inc c
    add hl, de
    jr _sl_count
_sl_counted:
    ld a, c
    jr _sl_done

_sl_from_3:
    ;; Version 3: entries from offset 92 move to SAVE_ENTRIES_OFFSET (copied
    ;; backwards, the areas overlap); its unfinished game gets 1 life, 0 hints.
    ld hl, #catdoku_save_buffer + SAVE_ENTRIES_V3 + SAVE_ENTRIES_SIZE - 1
    call _sl_move_entries
    ld a, #1
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET + SAVE_RESUME_LIVES), a
    xor a
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET + SAVE_RESUME_HINTS), a
    jr _sl_version

_sl_from_2:
    ;; Version 2: entries from offset 8 move to SAVE_ENTRIES_OFFSET, no
    ;; unfinished game.
    ld hl, #catdoku_save_buffer + SAVE_HEADER_SIZE + SAVE_ENTRIES_SIZE - 1
    call _sl_move_entries
    ld a, #0xFF
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET), a
_sl_version:
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_FLAG_AUTO_MARK
    or #SAVE_VERSION
    ld (catdoku_save_buffer + SAVE_FLAGS_OFFSET), a
    jr _sl_current

_sl_empty:
    xor a
    ld (sl_keep), a
_sl_reset:
    ld hl, #catdoku_save_buffer
    ld (hl), #0xFF
    ld de, #catdoku_save_buffer + 1
    ld bc, #SAVE_BUFFER_SIZE - 1
    ldir
    ld hl, #_save_magic
    ld de, #catdoku_save_buffer
    ld bc, #SAVE_HEADER_SIZE
    ldir
    ld hl, #catdoku_save_buffer + SAVE_FLAGS_OFFSET
    ld a, (sl_keep)
    or (hl)
    ld (hl), a
    xor a
_sl_done:
    ld (catdoku_save_count), a
    ld a, #1
    ld (catdoku_save_loaded), a
    ret

;; In: HL = last byte of the old entries. Moves them to SAVE_ENTRIES_OFFSET
;; (backwards: the areas overlap). Modifies: BC, DE, HL.
_sl_move_entries:
    ld de, #catdoku_save_buffer + SAVE_BUFFER_SIZE - 1
    ld bc, #SAVE_ENTRIES_SIZE
    lddr
    ret

_save_magic: .ascii "CATDOKU"
    .db SAVE_VERSION

;; ----------------------------------------------------------------------------
;; _save_find
;;   In: A = level id.
;;   Out: Z and HL = its entry when found; NZ and HL = first free entry.
;;   Modifies: AF, BC, HL.
;; ----------------------------------------------------------------------------
_save_find:
    ld b, a
    ld hl, #catdoku_save_buffer + SAVE_ENTRIES_OFFSET
    ld a, (catdoku_save_count)
    ld c, a
_sf_loop:
    ld a, c
    or a
    jr z, _sf_missing
    ld a, (hl)
    cp b
    ret z
    push de
    ld de, #SAVE_ENTRY_SIZE
    add hl, de
    pop de
    dec c
    jr _sf_loop
_sf_missing:
    inc a                         ; A = 1: NZ
    ret

;; ----------------------------------------------------------------------------
;; save_is_completed
;;   In: A = level id. Out: A = 1 if completed, 0 otherwise.
;;   Modifies: AF, BC, HL.
;; ----------------------------------------------------------------------------
save_is_completed::
    call _save_find
    ld a, #1
    ret z
    xor a
    ret

;; ----------------------------------------------------------------------------
;; save_get_time
;;   In: A = level id. Out: HL = best time in seconds, 0 if not completed.
;;   Modifies: AF, BC, DE, HL.
;; ----------------------------------------------------------------------------
save_get_time::
    call _save_find
    jr nz, _sgt_none
    inc hl
    ld e, (hl)
    inc hl
    ld d, (hl)
    ex de, hl
    ret
_sgt_none:
    ld hl, #0
    ret

;; ----------------------------------------------------------------------------
;; _save_message_show / _save_message_hide
;;   Window with "SAVING..." and its background capture.
;;   Modify: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
_save_message_show:
    ld ix, #save_msg_window
    ld de, #save_msg_background
    call fwk_window_capture
    ld b, #48
    ld c, #88
    ld d, #64
    ld e, #24
    ld h, #PEN_ORANGE
    ld l, #PEN_DARK_RED
    call ui_box
    ld iy, #_str_saving
    ld b, #48
    ld d, #64
    ld c, #97
    ld a, #PEN_YELLOW
    jp ui_text_in

_save_message_hide:
    ld ix, #save_msg_window
    ld hl, #save_msg_background
    jp fwk_window_restore

_str_saving: .asciz "SAVING"     ; the big font has no "."

;; ----------------------------------------------------------------------------
;; save_write
;;   In: A = level id, HL = time in seconds.
;;   Adds the level, or keeps the lower of the stored and the new time.
;;   Then writes CATDOKU.SAV to the disc (_save_write_disk).
;;   Shows the "SAVING" window while the disc is written.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
save_write::
    ld (sw_level), a
    ld (sw_time), hl
    call _save_message_show
    call _save_store
    call _save_write_disk
    jp _save_message_hide

;; ----------------------------------------------------------------------------
;; save_get_auto_mark
;;   Out: A = 1 if AUTO MARK is on, 0 otherwise. Modifies: AF.
;; save_toggle_auto_mark
;;   Flips AUTO MARK in the buffer (not written yet). Modifies: AF.
;; save_write_settings
;;   Writes the buffer to the disc with the "SAVING" window, like save_write.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
save_get_auto_mark::
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    rlca
    and #1
    ret

save_toggle_auto_mark::
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    xor #SAVE_FLAG_AUTO_MARK
    ld (catdoku_save_buffer + SAVE_FLAGS_OFFSET), a
    ret

;; ----------------------------------------------------------------------------
;; save_reset_progress
;;   NEW GAME: forgets the unfinished game, every completed level and best
;;   time (all back to 0xFF, count 0) and writes CATDOKU.SAV. The header and
;;   the AUTO MARK option are kept. Modifies: AF, BC, DE, HL, IX, IY.
;; ----------------------------------------------------------------------------
save_reset_progress::
    ld hl, #catdoku_save_buffer + SAVE_HEADER_SIZE
    ld (hl), #0xFF
    ld de, #catdoku_save_buffer + SAVE_HEADER_SIZE + 1
    ld bc, #SAVE_BUFFER_SIZE - SAVE_HEADER_SIZE - 1
    ldir
    xor a
    ld (catdoku_save_count), a
    ;; fall through: write it

save_write_settings::
    call _save_message_show
    call _save_write_disk
    jp _save_message_hide

;; ----------------------------------------------------------------------------
;; save_get_resume
;;   Out: A = level id of the unfinished game, 0xFF when there is none.
;;   Modifies: AF.
;; save_store_resume
;;   Keeps the game in progress (current_level_id, game_timer_seconds,
;;   catdoku_marks, game_lives and game_hints_used) as the unfinished game and
;;   writes CATDOKU.SAV.
;;   Modifies: AF, BC, DE, HL, IX, IY.
;; save_forget_resume
;;   In: A = level id. When it is the unfinished game, forgets it and writes
;;   CATDOKU.SAV; otherwise does nothing. Modifies: AF, BC, DE, HL, IX, IY.
;; save_drop_resume
;;   The same without writing (save_write follows). Modifies: AF, HL.
;; ----------------------------------------------------------------------------
save_get_resume::
    ld a, (catdoku_save_buffer + SAVE_RESUME_OFFSET)
    ret

save_store_resume::
    ld a, (current_level_id)
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET), a
    ld hl, (game_timer_seconds)
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET + 1), hl
    ld hl, #catdoku_marks
    ld de, #catdoku_save_buffer + SAVE_RESUME_OFFSET + 3
    ld bc, #CATDOKU_MAX_CELLS
    ldir
    ld a, (game_lives)
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET + SAVE_RESUME_LIVES), a
    ld a, (game_hints_used)
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET + SAVE_RESUME_HINTS), a
    jp save_write_settings

save_forget_resume::
    ld hl, #catdoku_save_buffer + SAVE_RESUME_OFFSET
    cp (hl)
    ret nz
    ld (hl), #0xFF
    jp save_write_settings

save_drop_resume::
    ld hl, #catdoku_save_buffer + SAVE_RESUME_OFFSET
    cp (hl)
    ret nz
    ld (hl), #0xFF
    ret

;; ----------------------------------------------------------------------------
;; _save_write_disk
;;   Writes catdoku_save_buffer to CATDOKU.SAV. A disc error is ignored (no
;;   retry): progress stays in memory. Music and the frame counter stop while
;;   it writes. Modifies: AF, BC, DE, HL.
;; ----------------------------------------------------------------------------
_save_write_disk:
    push ix
    ld ix, #save_descriptor
    call fwk_disk_save
    pop ix
    ret

_save_store:
    ld a, (sw_level)
    call _save_find
    jr nz, _sw_new
    inc hl                        ; existing: keep the best time
    ld e, (hl)
    inc hl
    ld d, (hl)                    ; DE = stored time, HL -> high byte
    push hl
    ld hl, (sw_time)
    or a
    sbc hl, de                    ; carry when new < stored
    pop hl
    ret nc
    ld de, (sw_time)
    ld (hl), d
    dec hl
    ld (hl), e
    ret
_sw_new:
    ld a, (catdoku_save_count)
    cp #CATDOKU_NUM_LEVELS
    ret nc
    ld a, (sw_level)
    ld (hl), a
    inc hl
    ld de, (sw_time)
    ld (hl), e
    inc hl
    ld (hl), d
    inc hl
    ld (hl), #0
    inc hl
    ld (hl), #0
    ld hl, #catdoku_save_count
    inc (hl)
    ret
