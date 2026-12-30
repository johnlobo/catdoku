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
;; seconds, low and high; the 121 cells of catdoku_marks; lives left; hints
;; used), then one 5-byte
;; entry per completed level: level id, time low, time high, 0, 0. 0xFF ends
;; the list. Bit 7 of the version byte (offset 7) is the AUTO MARK option, bit 6
;; is MUSIC OFF (0: music on, so older files keep the music), bit 5 is the
;; tutorial seen or skipped.
SAVE_HEADER_SIZE = 8
SAVE_RESUME_SIZE = 126           ; 3 + CATDOKU_MAX_CELLS + 2
SAVE_ENTRIES_OFFSET = 134         ; SAVE_RESUME_OFFSET (common.inc) + SAVE_RESUME_SIZE
SAVE_ENTRIES_V5 = 94              ; versions 4 and 5: 81 cells, so the entries were here
SAVE_LIVES_V5 = 92                ; and the lives and hints used here (absolute offsets)
SAVE_ENTRY_SIZE = 5
SAVE_ENTRIES_V3 = 92              ; where version 3 kept its entries
SAVE_FLAGS_OFFSET = 7
SAVE_FLAG_AUTO_MARK = 0x80
SAVE_FLAG_MUSIC_OFF = 0x40
SAVE_FLAG_TUTORIAL = 0x20         ; the tutorial has been seen or skipped
SAVE_VERSION_MASK = 0x1F
;; Version 3 added the unfinished game, version 4 its lives and hints used,
;; version 5 the 160-level numbering (EASY = the old BEGINNER and EASY, one
;; level of two; see _sl_map) and the MUSIC option. Versions 2 to 4 have the
;; same boards: their entries move after the current block (a version-3
;; unfinished game gets 1 life and 0 hints), then every level id is renumbered
;; and the levels that left the game are forgotten. Version 6 holds up to
;; 11x11 boards (MASTER, levels 160..199): the unfinished game has 121 cells,
;; so in a file of version 4 or 5 the lives, the hints used and the entries
;; move 40 bytes on (_sl_move_v5). A version-1 file refers to other boards, so
;; loading one forgets its progress and keeps AUTO MARK.
SAVE_VERSION = 6
SAVE_ENTRIES_SIZE = 1000          ; 200 entries (CATDOKU_NUM_LEVELS)
SAVE_BUFFER_SIZE = 1134           ; SAVE_ENTRIES_OFFSET + SAVE_ENTRIES_SIZE (older files are
                                  ; smaller: fwk_disk_load reads a whole file)

catdoku_save_buffer:: .ds SAVE_BUFFER_SIZE
catdoku_save_count:: .db 0        ; number of completed levels in buffer
catdoku_save_loaded:: .db 0       ; 1 once save_load ran
catdoku_save_filename:: .asciz "CATDOKU.SAV"
catdoku_save_filename_len = 11
sw_level: .db 0
sl_keep: .db 0                    ; AUTO MARK bit carried over a version change
sw_time: .dw 0

;; "GUARDANDO" message: a box in the middle of the screen (bytes 28..51 =
;; pixels 56..103, lines 94..107). The background is captured first and put
;; back afterwards.
SAVE_MSG_X = 28
SAVE_MSG_Y = 94
SAVE_MSG_WIDTH = 24
SAVE_MSG_HEIGHT = 14
save_msg_window: .db SAVE_MSG_X
    .dw SAVE_MSG_Y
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
;; the border (black, as main.s sets it at boot).
save_palette_fw: .db 0, 4, 13, 5, 24, 17, 3, 15, 25, 22, 23, 6, 26, 16, 21, 14, 0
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
.ifne CATDOKU_NO_DISK
    jp _sl_empty                  ; no disc: an empty save (common.inc)
.endif
    ld hl, #catdoku_save_filename
    ld b, #catdoku_save_filename_len
    ld de, #catdoku_save_buffer
    call fwk_disk_load
    jp nc, _sl_empty
    ld a, (catdoku_save_buffer)
    cp #'C'
    jp nz, _sl_empty
    ld a, (catdoku_save_buffer + 1)
    cp #'A'
    jp nz, _sl_empty
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_VERSION_MASK
    cp #SAVE_VERSION
    jr z, _sl_current
    cp #5
    jr z, _sl_from_5
    cp #4
    jr z, _sl_from_4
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

_sl_from_5:
    ;; Version 5: the 160-level numbering already; only the layout changes.
    call _sl_move_v5
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_FLAG_AUTO_MARK | SAVE_FLAG_MUSIC_OFF
    or #SAVE_VERSION
    ld (catdoku_save_buffer + SAVE_FLAGS_OFFSET), a
    jr _sl_current

_sl_from_4:
    ;; Version 4: the version-5 layout with 200-level ids.
    call _sl_move_v5
    jr _sl_version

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
    ;; Version 5 (AUTO MARK kept; MUSIC OFF is 0 in older files), then the
    ;; 200-level ids become the 160-level ones.
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_FLAG_AUTO_MARK
    or #SAVE_VERSION
    ld (catdoku_save_buffer + SAVE_FLAGS_OFFSET), a
    call _sl_renumber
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

;; _sl_move_v5: versions 4 and 5 kept 81 cells: the entries move from
;; SAVE_ENTRIES_V5 to SAVE_ENTRIES_OFFSET, the lives and hints used to their new
;; place, and the 40 new cells become 0. Modifies: AF, BC, DE, HL.
_sl_move_v5:
    ld hl, (catdoku_save_buffer + SAVE_LIVES_V5)            ; L = lives, H = hints
    push hl
    ld hl, #catdoku_save_buffer + SAVE_ENTRIES_V5 + SAVE_ENTRIES_SIZE - 1
    call _sl_move_entries
    ld hl, #catdoku_save_buffer + SAVE_LIVES_V5             ; cells 81..120: empty
    ld de, #catdoku_save_buffer + SAVE_LIVES_V5 + 1
    ld (hl), #0
    ld bc, #SAVE_ENTRIES_OFFSET - SAVE_LIVES_V5 - 3
    ldir
    pop hl
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET + SAVE_RESUME_LIVES), hl
    ret

;; In: HL = last byte of the old entries. Moves them to SAVE_ENTRIES_OFFSET
;; (backwards: the areas overlap). Modifies: BC, DE, HL.
_sl_move_entries:
    ld de, #catdoku_save_buffer + SAVE_BUFFER_SIZE - 1
    ld bc, #SAVE_ENTRIES_SIZE
    lddr
    ret

;; ----------------------------------------------------------------------------
;; _sl_renumber
;;   200-level ids to 160-level ids (_sl_map) in the unfinished game and in
;;   every entry; entries of levels that left the game are removed and the
;;   space they leave becomes 0xFF. Modifies: AF, BC, DE, HL.
;; _sl_map
;;   In: A = old level id (0..199). Out: A = new id, or 0xFF if it left:
;;   0..79 even -> EASY (0, 2.. 38 -> 0..19; 40, 42.. 78 -> 20..39), odd -> 0xFF;
;;   80..199 -> 40..159. Modifies: AF.
;; ----------------------------------------------------------------------------
_sl_renumber:
    ld a, (catdoku_save_buffer + SAVE_RESUME_OFFSET)
    cp #0xFF
    jr z, _slr_entries
    call _sl_map
    ld (catdoku_save_buffer + SAVE_RESUME_OFFSET), a
_slr_entries:
    ld hl, #catdoku_save_buffer + SAVE_ENTRIES_OFFSET    ; read
    ld de, #catdoku_save_buffer + SAVE_ENTRIES_OFFSET    ; write
    ld b, #SAVE_ENTRIES_SIZE / SAVE_ENTRY_SIZE
_slr_entry:
    ld a, (hl)
    cp #0xFF
    jr z, _slr_fill
    call _sl_map
    cp #0xFF
    jr z, _slr_drop
    ld (de), a
    inc hl
    inc de
    push bc
    ld bc, #SAVE_ENTRY_SIZE - 1
    ldir
    pop bc
    jr _slr_next
_slr_drop:
    push de
    ld de, #SAVE_ENTRY_SIZE
    add hl, de
    pop de
_slr_next:
    djnz _slr_entry
_slr_fill:
    ld a, e                       ; 0xFF from the write pointer to the read one
    cp l
    jr nz, _slr_ff
    ld a, d
    cp h
    ret z
_slr_ff:
    ld a, #0xFF
    ld (de), a
    inc de
    jr _slr_fill

_sl_map:
    cp #80
    jr c, _slm_easy
    sub #40
    ret
_slm_easy:
    bit 0, a
    jr nz, _slm_gone
    cp #40
    jr c, _slm_half               ; 0..38 -> 0..19
    sub #40
    srl a
    add a, #20                    ; 40..78 -> 20..39
    ret
_slm_half:
    srl a
    ret
_slm_gone:
    ld a, #0xFF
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
.ifne CATDOKU_NO_DISK
    ret                           ; no disc: nothing is written, no window
.endif
    ld ix, #save_msg_window
    ld de, #save_msg_background
    call fwk_window_capture
    ld b, #SAVE_MSG_X * 2
    ld c, #SAVE_MSG_Y
    ld d, #SAVE_MSG_WIDTH * 2
    ld e, #SAVE_MSG_HEIGHT
    ld h, #PEN_ACCENT
    ld l, #PEN_CARD
    call ui_box
    ld iy, #_str_saving
    ld b, #SAVE_MSG_X * 2
    ld d, #SAVE_MSG_WIDTH * 2
    ld c, #SAVE_MSG_Y + 4
    ld a, #PEN_ACCENT
    jp ui_text_in

_save_message_hide:
.ifne CATDOKU_NO_DISK
    ret
.endif
    ld ix, #save_msg_window
    ld hl, #save_msg_background
    jp fwk_window_restore

_str_saving: .asciz "GUARDANDO"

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

;; save_get_music: Out: A = 1 if the music is on, 0 otherwise. Modifies: AF.
;; save_toggle_music: flips the MUSIC option in the buffer (not written).
;; Modifies: AF.
save_get_music::
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_FLAG_MUSIC_OFF
    ld a, #1
    ret z
    xor a
    ret

save_toggle_music::
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    xor #SAVE_FLAG_MUSIC_OFF
    ld (catdoku_save_buffer + SAVE_FLAGS_OFFSET), a
    ret

;; save_get_tutorial: Out: NZ if the tutorial was seen or skipped. Modifies: AF.
;; save_set_tutorial: marks it as seen in the buffer (not written). Out: NZ if
;; it already was. Modifies: AF, HL.
save_get_tutorial::
    ld a, (catdoku_save_buffer + SAVE_FLAGS_OFFSET)
    and #SAVE_FLAG_TUTORIAL
    ret

save_set_tutorial::
    ld hl, #catdoku_save_buffer + SAVE_FLAGS_OFFSET
    bit 5, (hl)
    set 5, (hl)                   ; SAVE_FLAG_TUTORIAL; the flags stay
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
.ifne CATDOKU_NO_DISK
    ret                           ; no disc: the buffer stays in memory
.endif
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
