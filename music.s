;; music.s - Music and sound effects
;;
;; The song plays on the menus and while the game is stopped (the life window,
;; game over, time up, level complete); during play only the effects sound.
;; MUSIC (tecla M y opción del menú) turns the song off; the effects stay.
;;
;; The AKG player plays the music and the sound effects together, so turning
;; the music off cannot stop the player: it plays catdoku_silence (a subsong
;; with empty tracks, below) and the effects still sound.

.module game_music
.include "common.inc"

.area _DATA
music_key_prev: .db 0             ; M held in the previous frame
music_song:: .db 0                ; 1: the song is playing, 0: the silence
music_hold:: .db 0                ; frames left of the effect that is sounding

.area _CODE

;; Frames and channel (0 A, 1 B) of each effect, from SFX_CAT. The short ones
;; use B, so a mark or the clock never cuts a cat.
music_sfx_table:
    .db 16, 0                     ; SFX_CAT
    .db 3, 1                      ; SFX_MARK, SFX_NAV
    .db 24, 0                     ; SFX_ERROR
    .db 64, 0                     ; SFX_VICTORY
    .db 3, 1                      ; SFX_ERASE
    .db 18, 0                     ; SFX_HINT
    .db 2, 1                      ; SFX_TICK
    .db 60, 0                     ; SFX_LOST

;; catdoku_silence: a song with the tables of the real one and one position
;; whose three channels play an empty track (no note, wait 128 lines) in a loop.
catdoku_silence:
    .str \AT30\
_silence_tables:
    .dw 0, 0, 0, 0                ; the song's tables, copied by music_init
    .dw _silence_subsong
_silence_subsong:
    .db 2, 0, 1, 0, 0, 6, 0       ; 50 Hz, digichannel, PSGs, loop, end, speed, base note
_silence_loop:
    .dw _silence_track
    .dw _silence_track
    .dw _silence_track
    .dw _silence_block
    .dw 0
    .dw _silence_loop
_silence_block:
    .db 64, 0, 0, 0               ; height, transpositions
    .dw _silence_wait             ; speed track
    .dw _silence_wait             ; event track
_silence_track:
    .db 61, 127
_silence_wait:
    .db 255

;; ----------------------------------------------------------------------------
;; music_init
;;   Starts the player with the song or the silence, as the state and
;;   CATDOKU.SAV say. The first call (boot, after save_load) registers it with
;;   fwk_audio_start; a later one only re-initialises it, interrupts off, so
;;   the IRQ callback never changes while it is live and PLY_AKG_Stop never
;;   runs: stopping the player from the main program left CATDOKU.SAV writes
;;   returning to a corrupted stack (seen in BluePixel: the game restarted or
;;   hung after the write). It cuts the effect that is sounding.
;;   Modifies: AF, BC, DE, HL.
;; _music_wanted
;;   Out: A = 1 for the song, 0 for the silence. Modifies: AF.
;; music_update
;;   Once per frame: changes between song and silence when the state asks for
;;   it, once the effect that is sounding is over. Modifies: AF, BC, DE, HL.
;; music_sfx
;;   In: A = SFX_*. Plays it at full volume. Modifies: AF, BC, DE, HL.
;; music_toggle
;;   Flips the MUSIC option (in the save buffer, not written) and applies it;
;;   on the main menu it also redraws the MUSIC item.
;;   Modifies: AF, BC, DE, HL, IY.
;; music_check_key
;;   Once per frame: a new press of M is music_toggle. Modifies: AF, BC, DE,
;;   HL, IY.
;; ----------------------------------------------------------------------------
music_init::
    di
    ld hl, #audio_songStart + 4   ; after its 4-byte mark: the four tables
    ld de, #_silence_tables
    ld bc, #8
    ldir
    call _music_wanted
    ld (music_song), a
    or a
    ld hl, #audio_songStart
    jr nz, _mi_song
    ld hl, #catdoku_silence
_mi_song:
    ld a, (fwk_audio_active)
    push af
    xor a                         ; subsong 0
    ld (music_hold), a
    call fwk_audio_init_music     ; (clears fwk_audio_active)
    ld hl, #audio_sfxSoundEffects
    call fwk_audio_init_sfx
    pop af
    or a
    jr z, _mi_first
    ld (fwk_audio_active), a      ; already registered: plays again
    ei
    ret
_mi_first:
    call fwk_audio_start
    ei
    ret

_music_wanted:
    ld a, (game_state)
    cp #STATE_GAME
    jr z, _mw_silence
    cp #STATE_TUTORIAL
    jr z, _mw_silence
    cp #STATE_WAVE
    jp nz, save_get_music
_mw_silence:
    xor a
    ret

music_update::
    ld hl, #music_hold
    ld a, (hl)
    or a
    jr z, _mup_free
    dec (hl)
    ret nz
_mup_free:
    call _music_wanted
    ld hl, #music_song
    cp (hl)
    ret z
    jr music_init

music_sfx::
    ld e, a
    ld d, #0
    ld hl, #music_sfx_table - 2
    add hl, de
    add hl, de
    ld b, (hl)                    ; frames
    inc hl
    ld c, (hl)                    ; channel
    ld hl, #music_hold            ; the longest of the effects sounding
    ld a, b
    cp (hl)
    jr c, _msf_play
    ld (hl), a
_msf_play:
    ld a, e
    ld b, d                       ; inverted volume 0: full
    di                            ; the player reads the effect in the interrupt
    call fwk_audio_play_sfx
    ei
    ret

music_toggle::
    call save_toggle_music
    call _music_wanted
    ld hl, #music_song
    cp (hl)
    call nz, music_init
    ld a, (game_state)
    cp #STATE_MENU
    ret nz
    ld a, #MENU_ITEM_MUSIC
    jp menu_draw_item

music_check_key::
    ld hl, #Key_M
    call cpct_isKeyPressed_asm    ; A != 0: held
    ld b, a
    ld a, (music_key_prev)
    ld c, a
    ld a, b
    ld (music_key_prev), a
    or a
    ret z                         ; not held
    ld a, c
    or a
    ret nz                        ; held before: not a new press
    jp music_toggle
