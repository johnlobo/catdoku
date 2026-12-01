;; music.s - Music on/off (tecla M y opción MUSIC del menú)
;;
;; The AKG player plays the music and the sound effects together, so turning
;; the music off cannot stop the player: it plays catdoku_silence (a subsong
;; with empty tracks, generated/catdoku_music.s) and the effects still sound.

.module game_music
.include "common.inc"

.area _DATA
music_key_prev: .db 0             ; M held in the previous frame

.area _CODE

;; ----------------------------------------------------------------------------
;; music_init
;;   Starts the player with the song or the silence, as CATDOKU.SAV says. The
;;   first call (boot, after save_load) registers it with fwk_audio_start; a
;;   later one only re-initialises it, interrupts off, so the IRQ callback never
;;   changes while it is live and PLY_AKG_Stop never runs: stopping the player
;;   from the main program left CATDOKU.SAV writes returning to a corrupted
;;   stack (seen in BluePixel: the game restarted or hung after the write).
;;   Modifies: AF, BC, DE, HL.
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
    call save_get_music
    or a
    ld hl, #audio_songStart
    jr nz, _mi_song
    ld hl, #catdoku_silence
_mi_song:
    ld a, (fwk_audio_active)
    push af
    xor a                         ; subsong 0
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

music_toggle::
    call save_toggle_music
    call music_init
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
