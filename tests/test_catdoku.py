"""Catdoku tests.

Host checks run anywhere. The emulator checks build the game with GlasnostFWK and play it
in BluePixel headless; they are skipped when the emulator is not found.

    python3 -m unittest discover -s tests -v

Locations (environment variables, all optional):
    GLASNOST_ROOT        GlasnostFWK checkout (default: two folders above this project)
    BLUEPIXEL_HEADLESS   bluepixel-headless binary (default: <GlasnostFWK>/../BluePixel/build/)
    BLUEPIXEL_ROMS       ROM folder (default: <GlasnostFWK>/../BluePixel/web/roms)
    CATDOKU_SLOW=1       also regenerate the 200 levels and compare (about 1.5 minutes)
"""
from __future__ import annotations

import base64
import struct
import random
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import hint_model  # noqa: E402
GLASNOST = Path(os.environ.get("GLASNOST_ROOT", PROJECT.parents[1])).resolve()
BLUEPIXEL = GLASNOST.parent / "BluePixel"
HEADLESS = Path(os.environ.get("BLUEPIXEL_HEADLESS", BLUEPIXEL / "build" / "bluepixel-headless"))
ROMS = Path(os.environ.get("BLUEPIXEL_ROMS", BLUEPIXEL / "web" / "roms"))
DSK = PROJECT / "build" / "catdoku.dsk"
NOI = PROJECT / "build" / "obj" / "catdoku.noi"

# Keyboard matrix (row, mask with the key's bit at 0), as the BluePixel adapter expects.
KEYS = {"up": (0, 0xFE), "right": (0, 0xFD), "down": (0, 0xFB), "left": (1, 0xFE),
        "return": (2, 0xFB), "space": (5, 0x7F), "esc": (8, 0xFB), "h": (5, 0xEF), "m": (4, 0xBF)}

STATE_MENU, STATE_LEVEL_SELECT, STATE_RULES, STATE_CONFIRM_NEW, STATE_TUTORIAL = 0, 1, 7, 8, 11
# Pens of assets/palette.json (PEN_* in common.inc)
PEN_BLACK, PEN_BG, PEN_GREY, PEN_CARD, PEN_YELLOW, PEN_TEXT2 = 0, 1, 2, 3, 4, 5
PEN_DARK_RED, PEN_ORANGE, PEN_TEXT, PEN_DONE, PEN_RED, PEN_WHITE = 6, 7, 8, 9, 11, 12
# Pen of each region (game.s fc_region_pens): its ticks are grey, white on the grey one
REGION_PENS = (8, 10, 9, 5, 13, 15, 7, 14, 12, 4, 2)
MENU_CONTINUE, MENU_RULES, MENU_AUTO_MARK = 1, 2, 3
SAVE_FLAG_AUTO_MARK = 0x80
SAVE_RESUME, SAVE_ENTRIES = 8, 134                # CATDOKU.SAV version 6 (save.s)
SAVE_RESUME_LIVES, SAVE_RESUME_HINTS = 124, 125   # inside the unfinished game
SAVE_ENTRIES_V5, SAVE_LIVES_V5 = 94, 92           # versions 4 and 5 (81 cells)
HINT_MAX_FRAMES = 110                             # 2.2 s: the slowest hint on 11x11 takes 100


def common_constant(name: str) -> int:
    match = re.search(rf"^{name}\s*=\s*(\S+)", (PROJECT / "common.inc").read_text(), re.M)
    return int(match.group(1), 0)


class HostChecks(unittest.TestCase):
    def test_states_and_save_layout_match_common_inc(self):
        for name, value in (("STATE_MENU", STATE_MENU), ("STATE_LEVEL_SELECT", STATE_LEVEL_SELECT),
                            ("STATE_RULES", STATE_RULES), ("STATE_CONFIRM_NEW", STATE_CONFIRM_NEW),
                            ("STATE_TUTORIAL", STATE_TUTORIAL)):
            self.assertEqual(common_constant(name), value, name)
        save = (PROJECT / "save.s").read_text()
        self.assertRegex(save, r"SAVE_FLAG_AUTO_MARK = 0x80")

    def test_level_table_is_consistent(self):
        text = (PROJECT / "generated" / "catdoku_levels.s").read_text()
        # 3 bytes a level: offset of its last packed byte, unpacked size
        entries = [tuple(map(int, m)) for m in re.findall(r"^\s+\.dw (\d+)\n\s+\.db (\d+)$", text, re.M)]
        self.assertEqual(len(entries), 200)
        offset = 0
        for index, (last, unpacked) in enumerate(entries):
            packed = last + 1 - offset
            self.assertGreater(packed, 0, f"level {index} does not follow the previous one")
            # EASY: 20 5x5, 20 6x6; MEDIUM 7, HARD 8, EXPERT 9; MASTER: 20 10x10, 20 11x11
            n = (5, 6)[index // 20] if index < 40 else 6 + index // 40 if index < 160 else 10 + (index - 160) // 20
            self.assertEqual(unpacked, 6 + n * n + 2 * n, f"level {index}: header + grid + cats")
            offset += packed
        packed_bytes = sum(len(re.findall(r"0x[0-9A-F]{2}", line))
                           for line in text.split("catdoku_levels_packed::", 1)[1].splitlines()
                           if line.strip().startswith(".db"))
        self.assertEqual(packed_bytes, offset)

    def test_the_three_copies_of_the_palette_agree(self):
        # assets/palette.json (sprites, backgrounds), main.s (hardware colours) and
        # save.s (firmware colours while AMSDOS writes) must list the same 16 colours.
        firmware = json.loads((PROJECT / "assets" / "palette.json").read_text())["values"]
        to_hardware = [0x14, 0x04, 0x15, 0x1C, 0x18, 0x1D, 0x0C, 0x05, 0x0D, 0x16, 0x06, 0x17, 0x1E, 0x00,
                       0x1F, 0x0E, 0x07, 0x0F, 0x12, 0x02, 0x13, 0x1A, 0x19, 0x1B, 0x0A, 0x03, 0x0B]
        main = (PROJECT / "main.s").read_text().split("catdoku_game_palette::", 1)[1]
        hardware = [int(v, 16) for v in re.search(r"\.db ([^\n;]+)", main).group(1).split(",")]
        self.assertEqual(hardware, [to_hardware[v] for v in firmware])
        save = re.search(r"^save_palette_fw: \.db ([^\n;]+)", (PROJECT / "save.s").read_text(), re.M)
        self.assertEqual([int(v) for v in save.group(1).split(",")][:16], firmware)

    def test_the_ui_data_is_up_to_date(self):
        result = subprocess.run([sys.executable, str(PROJECT / "scripts" / "gen_ui.py"), "--check"],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_the_effects_match_the_arkos_song(self):
        # common.inc numbers the effects from 1, as the player does, and music.s
        # keeps their frames: both must follow assets/audio/catdoku-efectos.aks,
        # which generated/catdoku_sfx.s was exported from.
        import xml.etree.ElementTree as ElementTree
        import zipfile
        with zipfile.ZipFile(PROJECT / "assets" / "audio" / "catdoku-efectos.aks") as archive:
            song = ElementTree.fromstring(archive.read(archive.namelist()[0]))
        effects = [(i.findtext("name"), int(i.findtext("endIndex")) + 1)
                   for i in song.find("instruments") if i.findtext("isSfxExported") == "true"]
        names = {"SFX_CAT": "gato", "SFX_MARK": "marca", "SFX_ERROR": "error", "SFX_VICTORY": "victoria",
                 "SFX_ERASE": "borrar", "SFX_HINT": "pista", "SFX_TICK": "reloj", "SFX_LOST": "derrota"}
        self.assertEqual(common_constant("SFX_COUNT"), len(effects))
        self.assertEqual({common_constant(name): effect for name, effect in names.items()},
                         {index + 1: name for index, (name, _) in enumerate(effects)})
        table = (PROJECT / "music.s").read_text().split("music_sfx_table:", 1)[1].split("catdoku_silence:", 1)[0]
        frames = [int(m) for m in re.findall(r"^\s+\.db (\d+), [01]\b", table, re.M)]
        self.assertEqual(frames, [length for _, length in effects])
        exported = (PROJECT / "generated" / "catdoku_sfx.s").read_text()
        self.assertEqual(len(re.findall(r"^\s+\.dw audio_sfxSoundEffects_Sound\d+", exported, re.M)), len(effects))

    def test_zipalign_aligns_stored_entries_and_keeps_the_contents(self):
        # scripts/build_apk.py aligns the APK in Python (CPCtelera's zipalign32 is
        # a 32-bit binary): stored entries on 4 bytes, stored .so on 4096.
        import zipfile
        sys.path.insert(0, str(PROJECT / "scripts"))
        import build_apk
        with tempfile.TemporaryDirectory() as tmp:
            source, target = Path(tmp) / "in.zip", Path(tmp) / "out.zip"
            files = {"a.txt": b"x" * 3, "lib/arm64/libx.so": bytes(range(256)) * 9,
                     "res.arsc": b"arsc" * 7, "deflated.bin": b"z" * 500}
            with zipfile.ZipFile(source, "w") as archive:
                for name, data in files.items():
                    method = zipfile.ZIP_DEFLATED if name == "deflated.bin" else zipfile.ZIP_STORED
                    archive.writestr(name, data, compress_type=method)
            self.assertTrue(build_apk.stored_entries_aligned(source), "the sample starts unaligned")
            build_apk.zipalign(source, target)
            self.assertEqual(build_apk.stored_entries_aligned(target), [])
            with zipfile.ZipFile(target) as archive:
                self.assertIsNone(archive.testzip())
                self.assertEqual({name: archive.read(name) for name in archive.namelist()}, files)

    @unittest.skipUnless(os.environ.get("CATDOKU_SLOW") == "1", "set CATDOKU_SLOW=1 (about 1.5 minutes)")
    def test_the_generator_reproduces_the_levels(self):
        result = subprocess.run([sys.executable, str(PROJECT / "scripts" / "gen_catdoku_levels.py"), "--check"],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


def emulator_available() -> bool:
    return HEADLESS.exists() and ROMS.is_dir() and (GLASNOST / "bin" / "glasnost").exists()


@unittest.skipUnless(emulator_available(), f"BluePixel headless not found at {HEADLESS}")
class Emulator(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, str(GLASNOST / "tools" / "glasnost"))
        global BluePixel
        from bluepixel_adapter import BluePixel  # noqa: PLW0603 (imported only when present)
        build = subprocess.run([str(GLASNOST / "bin" / "glasnost"), "build", "--project", str(PROJECT)],
                               capture_output=True, text=True)
        if build.returncode != 0:
            raise RuntimeError("glasnost build failed:\n" + build.stdout[-2000:] + build.stderr[-2000:])

    # -- helpers ------------------------------------------------------------------
    def boot(self, disk: Path = DSK):
        emu = BluePixel(HEADLESS, ROMS)
        self.addCleanup(emu.close)
        emu.load(disk, NOI)
        emu.boot('run"catdoku', "catdoku_save_loaded", 1)
        emu.write("tutorial_hold", 1)      # NEW GAME goes straight to the levels (tutorial tests undo it)
        emu.write("catdoku_anim_hold", 1)  # still pictures: no blink starts (animation tests undo it)
        emu.run(300)                       # menu drawn
        return emu

    @staticmethod
    def tap(emu, key: str, frames: int = 12):
        row, mask = KEYS[key]
        emu.key(row, mask, True)
        emu.run(4)
        emu.key(row, mask, False)
        emu.run(frames)

    @staticmethod
    def byte(emu, symbol: str) -> int:
        return emu.read(symbol)[0]

    def open_level(self, emu, difficulty: int = 0, item: int = 0):
        self.tap(emu, "return", 30)        # NEW GAME (no progress: no question)
        for _ in range(difficulty):
            self.tap(emu, "space", 40)
        for _ in range(item // 8):         # the levels are an 8x5 grid
            self.tap(emu, "down", 12)
        for _ in range(item % 8):
            self.tap(emu, "right", 12)
        self.tap(emu, "return", 150)
        self.assertEqual(self.byte(emu, "game_state"), 2)

    @staticmethod
    def screen(emu, x: int, y: int, length: int) -> bytes:
        return emu.read(0xC000 + 80 * (y // 8) + 2048 * (y & 7) + x, length)

    @staticmethod
    def pens(emu) -> list[list[int]]:
        """The 160x200 Mode 0 screen as pens, [y][x]."""
        vram = b"".join(emu.read(0xC000 + i * 4096, 4096) for i in range(4))
        rows = []
        for y in range(200):
            row = []
            for b in vram[(y & 7) * 2048 + (y >> 3) * 80:][:80]:
                row.append((b >> 7 & 1) | (b >> 3 & 1) << 1 | (b >> 5 & 1) << 2 | (b >> 1 & 1) << 3)
                row.append((b >> 6 & 1) | (b >> 2 & 1) << 1 | (b >> 4 & 1) << 2 | (b & 1) << 3)
            rows.append(row)
        return rows

    @staticmethod
    def background(name: str) -> list[list[int]]:
        """assets/src/ui_<name>.png as pens, [y][x]."""
        from PIL import Image
        values = json.loads((PROJECT / "assets" / "palette.json").read_text())["values"]
        level = (0, 128, 255)
        pen = {}
        for p, v in enumerate(values):
            pen.setdefault((level[v // 3 % 3], level[v // 9], level[v % 3]), p)
        image = Image.open(PROJECT / "assets" / "src" / f"ui_{name}.png").convert("RGB")
        return [[pen[image.getpixel((x, y))] for x in range(160)] for y in range(200)]

    @staticmethod
    def rect(x: int, y: int, w: int, h: int) -> set:
        return {(x + i, y + j) for i in range(w) for j in range(h)}

    def menu_cards(self) -> set:
        """The pixels of the five menu cards (drawn by menu_draw_item)."""
        x, y = common_constant("MENU_BOX_X"), common_constant("MENU_ITEM_Y")
        return self.rect(x, y, common_constant("MENU_BOX_W"),
                         4 * common_constant("MENU_ITEM_STEP") + common_constant("MENU_BOX_H"))

    def export(self, emu) -> Path:
        image = base64.b64decode(emu.call("disc.export", {"drive": 0})["data_base64"])
        path = Path(tempfile.mkdtemp(prefix="catdoku-")) / "catdoku.dsk"
        path.write_bytes(image)
        return path

    def toggle_auto_mark(self, emu):
        for _ in range(4):                 # down to AUTO MARK (CONTINUE may be skipped)
            if self.byte(emu, "menu_selection") == MENU_AUTO_MARK:
                break
            self.tap(emu, "down")
        self.assertEqual(self.byte(emu, "menu_selection"), MENU_AUTO_MARK)
        self.tap(emu, "return", 200)       # flips it and writes CATDOKU.SAV

    # -- tests --------------------------------------------------------------------
    def test_auto_mark_marks_row_column_region_and_neighbours(self):
        for enabled in (False, True):
            with self.subTest(auto_mark=enabled):
                emu = self.boot()
                if enabled:
                    self.toggle_auto_mark(emu)
                    for _ in range(3):
                        self.tap(emu, "up")
                self.open_level(emu)
                n = self.byte(emu, "catdoku_n")
                grid = list(emu.read("catdoku_grid", n * n))
                row, col = emu.read("catdoku_cats", 2)
                for _ in range(row):
                    self.tap(emu, "down")
                for _ in range(col):
                    self.tap(emu, "right")
                self.tap(emu, "return", 40)
                marks = list(emu.read("catdoku_marks", n * n))
                expected = []
                for r in range(n):
                    for c in range(n):
                        if (r, c) == (row, col):
                            expected.append(1)
                        elif enabled and (r == row or c == col or (abs(r - row) <= 1 and abs(c - col) <= 1)
                                          or grid[r * n + c] == grid[row * n + col]):
                            expected.append(2)
                        else:
                            expected.append(0)
                self.assertEqual(marks, expected)

    def test_auto_mark_option_survives_a_reboot(self):
        emu = self.boot()
        self.toggle_auto_mark(emu)
        self.assertTrue(emu.read("catdoku_save_buffer", 8)[7] & SAVE_FLAG_AUTO_MARK)
        disk = self.export(emu)
        again = self.boot(disk)
        self.assertTrue(again.read("catdoku_save_buffer", 8)[7] & SAVE_FLAG_AUTO_MARK)

    def test_rules_screen_and_cursor_leave_the_board_intact(self):
        emu = self.boot()
        self.tap(emu, "down")              # CONTINUE is disabled: down goes to RULES
        self.assertEqual(self.byte(emu, "menu_selection"), MENU_RULES)
        self.tap(emu, "return", 30)
        self.assertEqual(self.byte(emu, "game_state"), STATE_RULES)
        self.tap(emu, "esc", 30)           # RETURN would open the tutorial
        self.assertEqual(self.byte(emu, "game_state"), STATE_MENU)
        self.tap(emu, "up")
        self.open_level(emu)
        n, bx, by = self.byte(emu, "catdoku_n"), self.byte(emu, "board_x"), self.byte(emu, "board_y")

        def board():
            return b"".join(self.screen(emu, bx - 1, y, 8 * n + 2) for y in range(by - 1, by + 16 * n + 1))

        before = board()
        for key in ["right", "down", "right", "down", "left", "up", "left", "up"]:
            self.tap(emu, key)
        for key in ("right", "down", "left", "up"):
            for _ in range(n - 1):
                self.tap(emu, key)
        self.assertEqual(board(), before, "moving the cursor around changed the board")

    def geometry(self, emu):
        """n, first byte and line of the board, cell width in bytes and height in lines."""
        return (self.byte(emu, "catdoku_n"), self.byte(emu, "board_x"), self.byte(emu, "board_y"),
                self.byte(emu, "board_cell_w"), self.byte(emu, "board_cell_h"))

    def test_the_cursor_has_a_black_shadow_down_and_right(self):
        big = [(0, 0, 4, 1), (0, 0, 1, 4), (9, 0, 4, 1), (12, 0, 1, 4),
               (0, 12, 4, 1), (0, 9, 1, 4), (9, 12, 4, 1), (12, 9, 1, 4)]
        mid = [(0, 0, 3, 1), (0, 0, 1, 4), (6, 0, 3, 1), (8, 0, 1, 4),
               (0, 12, 3, 1), (0, 9, 1, 4), (6, 12, 3, 1), (8, 9, 1, 4)]
        small = [(0, 0, 3, 1), (0, 0, 1, 3), (4, 0, 3, 1), (6, 0, 1, 3),
                 (0, 8, 3, 1), (0, 6, 1, 3), (4, 8, 3, 1), (6, 6, 1, 3)]
        for difficulty, item in ((0, 0), (2, 0), (4, 20)):                 # 5x5, 8x8 and 11x11
            emu = self.boot()
            self.open_level(emu, difficulty, item)
            self.tap(emu, "right", 40)     # cell (0, 1): the shadow must follow the cursor
            n, bx, by, cw, ch = self.geometry(emu)
            px, py = 2 * (bx + cw) + 1, by + 1     # top-left pixel of the corners
            white, black = common_constant("PEN_WHITE"), common_constant("PEN_BLACK")
            screen = self.pens(emu)
            arms = {8: big, 6: mid, 5: small}[cw]
            lit = {(px + dx + i, py + dy + j) for dx, dy, w, h in arms for i in range(w) for j in range(h)}
            shadow = {(x + 1, y + 1) for x, y in lit} - lit
            self.assertEqual({screen[y][x] for x, y in lit}, {white}, f"n={n}")
            self.assertEqual({screen[y][x] for x, y in shadow}, {black}, f"n={n}")
            inside = {(2 * (bx + cw) + i, by + j) for i in range(2 * cw - 1) for j in range(ch - 1)}
            self.assertLessEqual(lit | shadow, inside, f"n={n}: the corners leave the cell (gap ticks)")

    def test_cell_ticks_are_grey(self):
        # Between two cells of one region, the 2-pixel tick in the middle of the
        # gap (16x16: pixels 7-8 / lines 7-8; 12x16: 5-6 / 7-8; 10x12: 4-5 /
        # 5-6): grey, white on the grey region.
        for difficulty, item in ((0, 0), (3, 0), (4, 20)):                 # 5x5, 9x9 and 11x11
            emu = self.boot()
            self.open_level(emu, difficulty, item)
            n, bx, by, cw, ch = self.geometry(emu)
            screen = self.pens(emu)
            grid = emu.read("catdoku_grid", n * n)
            mid_x, mid_y = cw - 1, ch // 2 - 1
            for r in range(n):
                for c in range(n):
                    region = grid[r * n + c]
                    tick = PEN_WHITE if REGION_PENS[region] == PEN_GREY else PEN_GREY
                    x0, y0 = 2 * (bx + cw * c), by + ch * r
                    self.assertEqual(screen[y0 + ch // 2 - 3][x0 + cw], REGION_PENS[region], f"n={n} cell {(r, c)}")
                    if c + 1 < n and region == grid[r * n + c + 1]:
                        self.assertEqual({screen[y0 + mid_y + j][x0 + 2 * cw - 1] for j in (0, 1)}, {tick},
                                         f"n={n} cell {(r, c)}: tick on the right")
                    if r + 1 < n and region == grid[(r + 1) * n + c]:
                        self.assertEqual({screen[y0 + ch - 1][x0 + mid_x + i] for i in (0, 1)}, {tick},
                                         f"n={n} cell {(r, c)}: tick below")

    def test_yellow_marks_show_the_cursor_row_and_column(self):
        yellow, black = PEN_YELLOW, PEN_BG         # off: the background colour
        for difficulty, item in ((0, 0), (3, 0), (4, 20)):                 # 5x5, 9x9, 11x11
            emu = self.boot()
            self.open_level(emu, difficulty, item)
            n, bx, by, cw, ch = self.geometry(emu)
            x0, width, height = 2 * bx, 2 * cw * n, ch * n
            for key in ("right", "right", "down"):
                self.tap(emu, key, 20)
            r, c = self.byte(emu, "cursor_row"), self.byte(emu, "cursor_col")
            screen = self.pens(emu)
            for row in range(n):
                want = yellow if row == r else black
                for x in (x0 - 3, x0 + width + 2):
                    pens = {screen[by + ch * row + (ch - 8) // 2 + j][x] for j in range(8)}
                    self.assertEqual(pens, {want}, f"n={n} row {row} x={x}")
            for col in range(n):
                want = yellow if col == c else black
                for y in (by - 4, by - 3, by + height + 2, by + height + 3):
                    pens = {screen[y][x0 + 2 * cw * col + cw - 4 + i] for i in range(8)}
                    self.assertEqual(pens, {want}, f"n={n} col {col} y={y}")

    def test_master_cells_draw_the_small_cat_and_x(self):
        # MASTER 21 (11x11): a cat and an X in 10x12 cells, the same pixels as
        # assets/src/sprites_small.png (pen 0 transparent: the region shows).
        from PIL import Image
        emu = self.boot()
        self.open_level(emu, 4, 20)
        n, bx, by, cw, ch = self.geometry(emu)
        self.assertEqual((n, cw, ch), (11, 5, 12))
        cats = emu.read("catdoku_cats", 2 * n)
        r, c = cats[0], cats[1]
        x_cell = next((rr, cc) for rr in range(n) for cc in range(n)
                      if abs(rr - r) > 1 and all((rr, cc) != (cats[2 * i], cats[2 * i + 1]) for i in range(n)))
        emu.write("cursor_row", r)
        emu.write("cursor_col", c)
        self.tap(emu, "return", 30)
        emu.write("cursor_row", x_cell[0])
        emu.write("cursor_col", x_cell[1])
        self.tap(emu, "space", 30)
        emu.write("cursor_row", n - 1)                                  # cursor away from both
        emu.write("cursor_col", n - 1)
        emu.write("game_dirty", 1)
        emu.run(30)
        values = json.loads((PROJECT / "assets" / "palette.json").read_text())["values"]
        level = (0, 128, 255)
        pen = {}
        for p, v in enumerate(values):
            pen.setdefault((level[v // 3 % 3], level[v // 9], level[v % 3]), p)
        art = Image.open(PROJECT / "assets" / "src" / "sprites_small.png").convert("RGB")
        screen = self.pens(emu)
        for (row, col), x_art in (((r, c), 0), (x_cell, 10)):
            for y in range(12):
                for x in range(10):
                    want = pen[art.getpixel((x_art + x, y))]
                    if want:
                        got = screen[by + ch * row + y][2 * (bx + cw * col) + x]
                        self.assertEqual(got, want, f"cell {(row, col)} pixel {(x, y)}")

    @staticmethod
    def border(emu) -> tuple[int, int, int]:
        """RGB of the top-left pixel of the whole picture: the border."""
        shot = emu.call("screen.capture")
        rgba = base64.b64decode(shot["data_base64"])
        return tuple(rgba[0:3])

    def test_the_border_is_black_from_the_start_and_after_a_save(self):
        emu = BluePixel(HEADLESS, ROMS)
        self.addCleanup(emu.close)
        emu.load(DSK, NOI)
        emu.boot('run"catdoku', "catdoku_save_loaded", 1)              # CATDOKU.SAV just read,
        self.assertEqual(self.border(emu), (0, 0, 0), "while loading")  # firmware still on
        emu.run(300)
        self.assertEqual(self.border(emu), (0, 0, 0), "menu")
        self.toggle_auto_mark(emu)                                      # writes CATDOKU.SAV
        self.assertEqual(self.border(emu), (0, 0, 0), "after a disc write")

    def test_titles_are_double_height(self):
        emu = self.boot()
        self.tap(emu, "down")              # CONTINUE is disabled: down goes to RULES
        self.tap(emu, "return", 30)
        self.assertEqual(self.byte(emu, "game_state"), STATE_RULES)
        screen = self.pens(emu)
        top = 16 + 5                       # menu_title_box at line 16, text 5 lines below
        yellow, fill = PEN_YELLOW, PEN_CARD
        lines = [screen[top + y] for y in range(12)]
        self.assertTrue(any(yellow in line for line in lines), "no title text")
        for k in range(6):
            self.assertEqual(lines[2 * k], lines[2 * k + 1], f"glyph row {k} is not drawn twice")
        self.assertNotIn(yellow, screen[top + 12], "the title is taller than 12 lines")
        self.assertNotIn(yellow, screen[top - 1], "the title starts too high")
        box = common_constant("MENU_TITLE_BOX_H")
        self.assertIn(fill, screen[16 + box - 2], "the box is shorter than MENU_TITLE_BOX_H")

    # -- clock, time limits and the victory screen --------------------------------
    @staticmethod
    def word(emu, symbol: str) -> int:
        low, high = emu.read(symbol, 2)
        return low | high << 8

    @staticmethod
    def write_word(emu, symbol: str, value: int):
        address = next(int(line.split()[2], 16) for line in NOI.read_text().splitlines()
                       if line.split()[1:2] == [symbol])
        emu.write(address, value & 0xFF)
        emu.write(address + 1, value >> 8)

    def solve(self, emu):
        """Puts every cat of the solution (catdoku_cats) with RETURN."""
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2 * n)
        for i in range(n):
            emu.write("cursor_row", cats[2 * i])
            emu.write("cursor_col", cats[2 * i + 1])
            self.tap(emu, "return", 20)

    def test_the_clock_keeps_under_a_second_of_frames_and_shows_four_digits(self):
        emu = self.boot()
        self.open_level(emu, 3)
        self.write_word(emu, "game_timer_base", 1004)
        emu.run(200)                       # 4 more seconds
        seconds = self.word(emu, "game_timer_seconds")
        self.assertIn(seconds, (1007, 1008), "the base plus the frames played")
        pending = (self.word(emu, "fwk_system_frame_count") - self.word(emu, "game_timer_start")) & 0xFFFF
        self.assertLess(pending, 50, "whole seconds must leave game_timer_start (16-bit wrap after 1310 s)")
        self.assertEqual(emu.read("game_seconds_buf", 5), f"{seconds}".encode() + b"\0", "TIME shows 4 digits")

    def test_each_difficulty_has_its_time_limit(self):
        limits = (1000, 1500, 2000, 3000, 4000)                       # EASY .. MASTER
        for difficulty in (0, 1, 3, 4):
            limit = limits[difficulty]
            emu = self.boot()
            self.open_level(emu, difficulty)
            self.write_word(emu, "game_timer_base", limit - 3)
            emu.run(50)
            self.assertEqual(self.byte(emu, "game_state"), 2, f"difficulty {difficulty}: too early")
            emu.run(150)
            self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_TIMEUP"),
                             f"difficulty {difficulty}: no TIME UP at {limit} s")

    def test_victory_shows_the_best_and_return_plays_the_next_level(self):
        emu = self.boot()
        self.open_level(emu)
        self.solve(emu)
        emu.run(200)                       # saving
        self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_VICTORY"))
        self.assertEqual(self.byte(emu, "game_new_best"), 1, "first win: NEW BEST!")
        best = self.word(emu, "game_timer_seconds")
        line = self.pens(emu)[common_constant("MV_BEST_Y") + 2]
        self.assertIn(PEN_YELLOW, line)
        self.assertNotIn(PEN_TEXT, line, "NUEVO RECORD! has no number")
        self.tap(emu, "return", 150)       # next level
        self.assertEqual(self.byte(emu, "game_state"), 2)
        self.assertEqual(self.byte(emu, "current_level_id"), 1)
        self.assertEqual((self.byte(emu, "level_select_diff"), self.byte(emu, "level_select_item")), (0, 1))

        # Level 0 again, slower: the old best is shown and kept
        self.tap(emu, "esc", 200)          # keeps the game, level select
        self.tap(emu, "left", 20)
        self.tap(emu, "return", 150)
        self.assertEqual(self.byte(emu, "current_level_id"), 0)
        self.write_word(emu, "game_timer_base", best + 50)
        self.solve(emu)
        emu.run(200)
        self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_VICTORY"))
        self.assertEqual(self.byte(emu, "game_new_best"), 0)
        self.assertEqual(self.word(emu, "game_prev_best"), best)
        self.assertIn(PEN_TEXT, self.pens(emu)[common_constant("MV_BEST_Y") + 2], "MEJOR:n: the number")
        self.tap(emu, "esc", 100)
        self.assertEqual(self.byte(emu, "game_state"), STATE_LEVEL_SELECT)

    def test_held_cursor_repeats_after_15_frames_then_every_4(self):
        emu = self.boot()
        self.open_level(emu)
        self.tap(emu, "right", 40)
        self.assertEqual(self.byte(emu, "cursor_col"), 1, "a tap moves one cell")
        self.tap(emu, "left", 40)
        emu.key(*KEYS["right"], True)
        trace = []
        for _ in range(30):
            emu.run(1)
            trace.append(self.byte(emu, "cursor_col"))
        emu.key(*KEYS["right"], False)
        steps = [i for i in range(1, 30) if trace[i] != trace[i - 1]]
        self.assertEqual([b - a for a, b in zip(steps, steps[1:])], [15, 4, 4], trace)

    def differences(self, screen, design):
        return sorted((x, y) for y in range(200) for x in range(160) if screen[y][x] != design[y][x])

    def test_menu_and_level_select_match_their_backgrounds(self):
        # The code draws only the menu cards; on the level select, the
        # difficulty card, the selected level, the best time and the help.
        emu = self.boot()
        cards = self.menu_cards()
        changed = set(self.differences(self.pens(emu), self.background("menu")))
        self.assertTrue(changed, "the cards are drawn")
        self.assertLessEqual(changed, cards)
        self.tap(emu, "return", 60)
        allowed = (self.rect(common_constant("LS_DIFF_X"), common_constant("LS_DIFF_Y"),
                             common_constant("LS_DIFF_W"), common_constant("LS_DIFF_H"))
                   | self.rect(common_constant("LS_BOX_X"), common_constant("LS_BOX_Y"),
                               common_constant("LS_BOX_W"), common_constant("LS_BOX_H"))
                   | self.rect(common_constant("LS_BEST_X"), common_constant("LS_BEST_Y"),
                               common_constant("LS_BEST_W"), common_constant("LS_BEST_H"))
                   | self.rect(4, 182, 152, 14))
        changed = set(self.differences(self.pens(emu), self.background("levels")))
        self.assertLessEqual(changed, allowed)
        screen = self.pens(emu)
        self.assertEqual(screen[common_constant("LS_BOX_Y") + 1][common_constant("LS_BOX_X") + 1], PEN_YELLOW,
                         "the selected level is a yellow card")

    def test_the_paw_follows_the_menu_selection(self):
        emu = self.boot()
        x0, y0, step = common_constant("MENU_BOX_X"), common_constant("MENU_ITEM_Y"), common_constant("MENU_ITEM_STEP")
        paw = [(1, 0), (3, 0), (0, 1), (2, 1), (4, 1), (2, 2)]
        def item(screen, n):
            y = y0 + step * n
            return screen[y + 1][x0 + 5], [screen[y + 6 + py][x0 + 3 + px] for px, py in paw]
        screen = self.pens(emu)
        self.assertEqual(item(screen, 0), (PEN_YELLOW, [PEN_BG] * 6))
        self.tap(emu, "down")                                               # CONTINUE is disabled: RULES
        screen = self.pens(emu)
        self.assertEqual(item(screen, 0), (PEN_CARD, [PEN_CARD] * 6), "old card back to normal")
        self.assertEqual(item(screen, 2), (PEN_YELLOW, [PEN_BG] * 6))

    def test_completed_levels_are_green_in_their_difficulty_only(self):
        emu = self.boot()
        for offset, value in enumerate((1, 77, 0, 0, 0)):                   # level id 1: EASY 02
            emu.write(f"catdoku_save_buffer + {SAVE_ENTRIES + offset}", value)
        emu.write("catdoku_save_count", 1)
        emu.write("menu_dirty", 1)
        emu.run(30)
        self.tap(emu, "return", 60)
        self.assertEqual(self.byte(emu, "game_state"), STATE_CONFIRM_NEW)
        self.tap(emu, "esc", 30)
        self.tap(emu, "down")                                               # CONTINUE: first not completed
        self.tap(emu, "return", 60)
        def number_pens(screen, item):
            x = common_constant("LS_BOX_X") + 18 * (item % 8) + 4
            y = common_constant("LS_BOX_Y") + 20 * (item // 8) + 4
            return {screen[y + r][x + c] for r in range(6) for c in range(7)} - {PEN_CARD}
        screen = self.pens(emu)
        self.assertEqual(number_pens(screen, 1), {PEN_DONE})
        self.assertEqual(number_pens(screen, 2), {PEN_TEXT})
        self.tap(emu, "space", 30)                                          # MEDIO: 02 not completed
        self.assertEqual(number_pens(self.pens(emu), 1), {PEN_TEXT})

    def test_every_board_size_is_centred(self):
        # The frame two pixels around the board (black in between): centred in
        # the area left of the panel (pixels 4..121) and on line 102.5. Cells:
        # 16x16 up to 6x6, 12x16 from 7x7 to 9x9, 10x12 in MASTER.
        for difficulty, item, n in ((0, 0, 5), (0, 20, 6), (1, 0, 7), (2, 0, 8), (3, 0, 9),
                                    (4, 0, 10), (4, 20, 11)):
            with self.subTest(n=n):
                emu = self.boot()
                self.open_level(emu, difficulty, item)
                n2, bx, by, cw, ch = self.geometry(emu)
                self.assertEqual(n2, n)
                w, h = (16, 16) if n < 7 else (12, 16) if n < 10 else (10, 12)
                self.assertEqual((cw, ch), (w // 2, h))
                left, top, right, bottom = 2 * bx - 2, by - 2, 2 * bx + w * n + 1, by + h * n + 1
                screen = self.pens(emu)
                frame = {(x, y) for x in range(left, right + 1) for y in (top, bottom)}
                frame |= {(x, y) for y in range(top, bottom + 1) for x in (left, right)}
                self.assertEqual({screen[y][x] for x, y in frame}, {PEN_TEXT2})
                ring = {(x, y) for x in range(left + 1, right) for y in (top + 1, bottom - 1)}
                self.assertEqual({screen[y][x] for x, y in ring}, {PEN_BLACK})
                self.assertIn(left + right, (123, 125))
                self.assertEqual(top + bottom, 205)

    def test_new_game_asks_before_erasing_and_continue_needs_progress(self):
        emu = self.boot()
        self.assertEqual(self.byte(emu, "catdoku_save_count"), 0)
        self.tap(emu, "down")
        self.assertEqual(self.byte(emu, "menu_selection"), MENU_RULES, "disabled CONTINUE is skipped")
        self.tap(emu, "up")
        self.assertEqual(self.byte(emu, "menu_selection"), 0)
        # One completed level (id 3, 77 s), then redraw the menu.
        for offset, value in enumerate((3, 77, 0, 0, 0)):
            emu.write(f"catdoku_save_buffer + {SAVE_ENTRIES + offset}", value)
        emu.write("catdoku_save_count", 1)
        emu.write("menu_dirty", 1)
        emu.run(30)
        self.tap(emu, "down")
        self.assertEqual(self.byte(emu, "menu_selection"), MENU_CONTINUE)
        self.tap(emu, "up")
        self.tap(emu, "return", 60)
        self.assertEqual(self.byte(emu, "game_state"), STATE_CONFIRM_NEW)
        self.tap(emu, "esc", 60)
        self.assertEqual((self.byte(emu, "game_state"), self.byte(emu, "catdoku_save_count")), (STATE_MENU, 1))
        self.tap(emu, "return", 60)
        self.tap(emu, "return", 300)
        self.assertEqual((self.byte(emu, "game_state"), self.byte(emu, "catdoku_save_count")),
                         (STATE_LEVEL_SELECT, 0))
        again = self.boot(self.export(emu))
        self.assertEqual(self.byte(again, "catdoku_save_count"), 0)
        self.assertEqual(again.read("catdoku_save_buffer", 7), b"CATDOKU")

    def test_the_panel_shows_lives_time_best_and_the_hint_cost(self):
        emu = self.boot()
        self.open_level(emu)
        emu.run(100)
        screen = self.pens(emu)
        x = common_constant("HUD_VALUE_X")
        def area(y, h=6):
            return {screen[y + j][x + i] for i in range(29) for j in range(h)}
        self.assertEqual(area(common_constant("HUD_LIVES_Y")), {PEN_CARD, PEN_RED, PEN_TEXT}, "heart and lives")
        time = [screen[common_constant("HUD_TIME_Y") + j][x:x + 29] for j in range(12)]
        self.assertTrue(any(PEN_YELLOW in row for row in time), "the time")
        for k in range(6):
            self.assertEqual(time[2 * k], time[2 * k + 1], "the time is double height")
        self.assertEqual(area(common_constant("HUD_BEST_Y")), {PEN_CARD, PEN_TEXT}, "MEJOR: --")
        cost = area(common_constant("HUD_HINT_Y"))
        self.assertEqual(cost, {PEN_YELLOW, PEN_BG}, "+15 S on the yellow card")
        title = {screen[common_constant("HUD_TITLE_Y") + j][common_constant("HUD_TITLE_X") + i]
                 for i in range(40) for j in range(12)}
        self.assertEqual(title, {PEN_BG, PEN_YELLOW, PEN_TEXT}, "FACIL 01")
        before = [screen[common_constant("HUD_HINT_Y") + j][x:x + 29] for j in range(6)]
        self.tap(emu, "h", 40)
        self.assertEqual(self.byte(emu, "game_hints_used"), 1)
        after = [self.pens(emu)[common_constant("HUD_HINT_Y") + j][x:x + 29] for j in range(6)]
        self.assertNotEqual(after, before, "+30 S for the next one")

    def test_a_version_1_save_forgets_progress_and_keeps_auto_mark(self):
        emu = self.boot()
        # A version-1 file with AUTO MARK off and one completed level: the toggle
        # below sets AUTO MARK and writes these bytes to the disc as they are.
        emu.write("catdoku_save_buffer + 7", 0x01)
        for offset, value in enumerate((3, 77, 0, 0, 0)):
            emu.write(f"catdoku_save_buffer + {8 + offset}", value)
        emu.write("catdoku_save_count", 1)
        self.toggle_auto_mark(emu)
        self.assertEqual(emu.read("catdoku_save_buffer", 9)[7:], bytes((0x81, 3)))
        again = self.boot(self.export(emu))
        self.assertEqual(self.byte(again, "catdoku_save_count"), 0)
        self.assertEqual(again.read("catdoku_save_buffer", 9)[7:], bytes((0x86, 0xFF)),
                         "version 6 with AUTO MARK kept, no game, no level")
        self.assertEqual(again.read("catdoku_save_buffer", SAVE_ENTRIES + 1)[SAVE_ENTRIES], 0xFF)

    def test_a_version_2_save_keeps_its_levels(self):
        # Version 2 has the same boards: its entries move after the new block and
        # are renumbered to 160 levels (2 -> 1, 85 -> 45; 3 left the game).
        emu = self.boot()
        emu.write("catdoku_save_buffer + 7", 0x02)
        for offset, value in enumerate((2, 77, 0, 0, 0, 3, 9, 0, 0, 0, 85, 1, 1, 0, 0, 0xFF)):
            emu.write(f"catdoku_save_buffer + {8 + offset}", value)
        emu.write("catdoku_save_count", 3)
        self.toggle_auto_mark(emu)
        again = self.boot(self.export(emu))
        buffer = again.read("catdoku_save_buffer", SAVE_ENTRIES + 16)
        self.assertEqual(self.byte(again, "catdoku_save_count"), 2)
        self.assertEqual((buffer[7], buffer[SAVE_RESUME]), (0x86, 0xFF), "version 6, AUTO MARK, no game")
        self.assertEqual(bytes(buffer[SAVE_ENTRIES:]), bytes((1, 77, 0, 0, 0, 45, 1, 1, 0, 0) + (0xFF,) * 6))

    def test_a_version_3_save_keeps_its_levels_and_its_game_gets_a_life(self):
        # Version 3: unfinished game of 84 bytes, entries at 92. They move to 94
        # and the game gets 1 life and 0 hints.
        emu = self.boot()
        emu.write("catdoku_save_buffer + 7", 0x03)
        for offset, value in enumerate((40, 0x2C, 0x01)):           # level 40 (old EASY 01), 300 s
            emu.write(f"catdoku_save_buffer + {SAVE_RESUME + offset}", value)
        for offset, value in enumerate((3, 77, 0, 0, 0, 120, 9, 0, 0, 0, 0xFF)):
            emu.write(f"catdoku_save_buffer + {92 + offset}", value)
        emu.write("catdoku_save_count", 2)
        self.toggle_auto_mark(emu)
        again = self.boot(self.export(emu))
        buffer = again.read("catdoku_save_buffer", SAVE_ENTRIES + 6)
        self.assertEqual(self.byte(again, "catdoku_save_count"), 1)
        self.assertEqual(buffer[7], 0x86, "version 6 with AUTO MARK")
        self.assertEqual(bytes(buffer[SAVE_RESUME:SAVE_RESUME + 3]), bytes((20, 0x2C, 0x01)), "the game is kept: 40 -> 20")
        self.assertEqual((buffer[SAVE_RESUME + SAVE_RESUME_LIVES], buffer[SAVE_RESUME + SAVE_RESUME_HINTS]), (1, 0))
        self.assertEqual(bytes(buffer[SAVE_ENTRIES:]), bytes((80, 9, 0, 0, 0, 0xFF)), "3 left the game, 120 -> 80")

    def test_a_version_4_save_is_renumbered_to_160_levels(self):
        # Every old id: EASY keeps the even levels of BEGINNER (0..38 -> 0..19) and
        # EASY (40..78 -> 20..39); 80..199 -> 40..159. A game on a level that left
        # the game is forgotten.
        emu = self.boot()
        emu.write("catdoku_save_buffer + 7", 0x04)
        for offset, value in enumerate((79, 0x10, 0x00)):           # unfinished game on old 79: gone
            emu.write(f"catdoku_save_buffer + {SAVE_RESUME + offset}", value)
        old = [0, 1, 38, 39, 40, 41, 78, 79, 80, 199]
        for k, level in enumerate(old):
            for offset, value in enumerate((level, k + 1, 0, 0, 0)):
                emu.write(f"catdoku_save_buffer + {SAVE_ENTRIES_V5 + 5 * k + offset}", value)
        emu.write(f"catdoku_save_buffer + {SAVE_ENTRIES_V5 + 5 * len(old)}", 0xFF)
        emu.write("catdoku_save_count", len(old))
        self.toggle_auto_mark(emu)
        again = self.boot(self.export(emu))
        buffer = again.read("catdoku_save_buffer", SAVE_ENTRIES + 5 * len(old) + 1)
        self.assertEqual((buffer[7], buffer[SAVE_RESUME]), (0x86, 0xFF))
        kept = [(0, 1), (19, 3), (20, 5), (39, 7), (40, 9), (159, 10)]
        expected = b"".join(bytes((level, time, 0, 0, 0)) for level, time in kept)
        self.assertEqual(bytes(buffer[SAVE_ENTRIES:SAVE_ENTRIES + len(expected)]), expected)
        self.assertEqual(set(buffer[SAVE_ENTRIES + len(expected):]), {0xFF}, "the space left is 0xFF")
        self.assertEqual(self.byte(again, "catdoku_save_count"), len(kept))

    def test_a_version_5_save_moves_to_the_121_cell_layout(self):
        # Version 5 kept 81 cells: lives and hints at 92/93, entries at 94. They move
        # 40 bytes on; the level ids stay; AUTO MARK and MUSIC OFF are kept.
        emu = self.boot()
        emu.write("catdoku_save_buffer + 7", 0x05 | 0x40)               # MUSIC OFF
        for offset, value in enumerate((45, 0x2C, 0x01)):           # MEDIUM 06, 300 s
            emu.write(f"catdoku_save_buffer + {SAVE_RESUME + offset}", value)
        emu.write(f"catdoku_save_buffer + {SAVE_RESUME + 3 + 7}", 1)    # a cat in cell 7
        emu.write(f"catdoku_save_buffer + {SAVE_LIVES_V5}", 0)          # life spent
        emu.write(f"catdoku_save_buffer + {SAVE_LIVES_V5 + 1}", 2)      # 2 hints
        for offset, value in enumerate((3, 77, 0, 0, 0, 120, 9, 0, 0, 0, 0xFF)):
            emu.write(f"catdoku_save_buffer + {SAVE_ENTRIES_V5 + offset}", value)
        emu.write("catdoku_save_count", 2)
        self.toggle_auto_mark(emu)
        again = self.boot(self.export(emu))
        buffer = again.read("catdoku_save_buffer", SAVE_ENTRIES + 11)
        self.assertEqual(buffer[7], 0x80 | 0x40 | 0x06, "version 6, AUTO MARK and MUSIC OFF kept")
        self.assertEqual(bytes(buffer[SAVE_RESUME:SAVE_RESUME + 3]), bytes((45, 0x2C, 0x01)))
        self.assertEqual(buffer[SAVE_RESUME + 3 + 7], 1, "the cells stay")
        self.assertEqual(set(buffer[SAVE_RESUME + 3 + 81:SAVE_RESUME + 3 + 121]), {0}, "40 new empty cells")
        self.assertEqual((buffer[SAVE_RESUME + SAVE_RESUME_LIVES], buffer[SAVE_RESUME + SAVE_RESUME_HINTS]), (0, 2))
        self.assertEqual(bytes(buffer[SAVE_ENTRIES:]), bytes((3, 77, 0, 0, 0, 120, 9, 0, 0, 0, 0xFF)))
        self.assertEqual(self.byte(again, "catdoku_save_count"), 2)

    # -- unfinished game ------------------------------------------------------------
    def test_esc_keeps_the_game_and_continue_brings_it_back(self):
        emu = self.boot()
        self.assertEqual(self.byte(emu, "menu_selection"), 0)
        self.open_level(emu, 1)
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2)
        cat = cats[0] * n + cats[1]
        x_cell = next(i for i in range(n * n) if abs(i // n - cats[0]) > 1 and i % n != cats[1])
        for _ in range(cats[0]):
            self.tap(emu, "down")
        for _ in range(cats[1]):
            self.tap(emu, "right")
        self.tap(emu, "return", 30)                                     # a right cat
        emu.write(f"catdoku_marks + {x_cell}", 2)
        emu.run(50 * 3)
        seconds = self.byte(emu, "game_timer_seconds")
        self.tap(emu, "esc", 200)                                       # writes CATDOKU.SAV
        self.assertEqual(self.byte(emu, "game_state"), STATE_LEVEL_SELECT)
        again = self.boot(self.export(emu))
        block = again.read("catdoku_save_buffer", SAVE_RESUME + 3)[SAVE_RESUME:]
        self.assertEqual((block[0], block[1] | block[2] << 8), (40, seconds), "level 40 (MEDIUM 01) and its time")
        self.tap(again, "down")
        self.assertEqual(self.byte(again, "menu_selection"), MENU_CONTINUE, "CONTINUE is enabled")
        self.tap(again, "return", 150)
        self.assertEqual(self.byte(again, "game_state"), 2)
        marks = again.read("catdoku_marks", n * n)
        self.assertEqual((marks[cat], marks[x_cell], sum(1 for m in marks if m)), (1, 2, 2))
        self.assertEqual(self.byte(again, "catdoku_found_cnt"), 1, "the cat counts as found")
        self.assertGreaterEqual(self.byte(again, "game_timer_seconds"), seconds, "the time goes on")

    def test_losing_the_resumed_game_forgets_it(self):
        emu = self.boot()
        self.open_level(emu)
        self.tap(emu, "esc", 200)
        self.tap(emu, "esc", 60)                                        # back to the menu
        self.tap(emu, "down")
        self.tap(emu, "return", 150)                                    # CONTINUE
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2 * n)
        self.wrong_cat(emu, 0)                                          # costs the life
        self.tap(emu, "space", 60)                                      # closes the window
        self.wrong_cat(emu, 1)                                          # game over
        self.assertEqual(self.byte(emu, "game_state"), 6)
        self.assertEqual(emu.read("catdoku_save_buffer", SAVE_RESUME + 1)[SAVE_RESUME], 0xFF)

    # -- music --------------------------------------------------------------------------
    @staticmethod
    def loudness(emu, frames: int = 50, press: str | None = None) -> float:
        """Peak-to-peak of the sound of the next frames (BluePixel audio.read),
        pressing a key at their start when asked."""
        while emu.call("audio.read")["frames"]:
            pass
        if press:
            emu.key(*KEYS[press], True)
            emu.run(4)
            emu.key(*KEYS[press], False)
        emu.run(frames)
        samples = []
        while True:
            chunk = emu.call("audio.read", {"frames": 8192})
            if not chunk["frames"]:
                break
            pcm = base64.b64decode(chunk["data_base64"])
            samples += struct.unpack(f"<{len(pcm) // 4}f", pcm)
        return max(samples) - min(samples)

    def test_the_m_key_stops_the_music_and_the_effects_still_sound(self):
        emu = self.boot()
        self.assertGreater(self.loudness(emu), 0.05, "music at the menu")
        self.tap(emu, "m", 4)
        self.assertEqual(self.byte(emu, "catdoku_save_buffer + 7") & 0x40, 0x40, "MUSIC OFF in the save buffer")
        emu.run(30)
        self.assertLess(self.loudness(emu), 0.01, "silence with the music off")
        self.tap(emu, "m", 30)
        self.assertGreater(self.loudness(emu), 0.05, "M again: music back")
        # In a game: M stops it too, and an effect (the wrong cat, SFX_ERROR) sounds
        self.open_level(emu)
        self.tap(emu, "m", 30)
        self.assertLess(self.loudness(emu), 0.01, "M during a game")
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2 * n)
        wrong = next(c for c in range(n) if all((0, c) != (cats[2 * i], cats[2 * i + 1]) for i in range(n)))
        emu.write("cursor_row", 0)
        emu.write("cursor_col", wrong)
        self.assertGreater(self.loudness(emu, 40, press="return"), 0.05, "the effects still sound")
        # M and ESC in the same frame: the player changes song right before the
        # CATDOKU.SAV write (stopping it there once left the write returning to a
        # corrupted stack)
        self.tap(emu, "space", 60)                                      # closes the life window
        emu.key(*KEYS["m"], True)
        emu.key(*KEYS["esc"], True)
        emu.run(4)
        emu.key(*KEYS["m"], False)
        emu.key(*KEYS["esc"], False)
        emu.run(200)
        self.assertEqual(self.byte(emu, "game_state"), STATE_LEVEL_SELECT)
        frames = self.word(emu, "fwk_system_frame_count")
        emu.run(50)
        self.assertNotEqual(self.word(emu, "fwk_system_frame_count"), frames, "the game goes on after the write")
        again = self.boot(self.export(emu))
        self.assertEqual(self.byte(again, "catdoku_save_buffer + 7") & 0x40, 0, "M again: music on, written by ESC")
        self.assertNotEqual(self.byte(again, f"catdoku_save_buffer + {SAVE_RESUME}"), 0xFF, "the game was kept")

    def test_the_song_plays_on_the_menus_and_stops_during_play(self):
        emu = self.boot()
        self.assertGreater(self.loudness(emu), 0.05, "the song at the menu")
        self.open_level(emu)
        self.assertEqual(self.byte(emu, "music_song"), 0)
        self.assertLess(self.loudness(emu), 0.01, "silence while playing")
        self.assertGreater(self.loudness(emu, 10, press="space"), 0.05, "SFX_MARK")
        emu.run(20)
        self.assertGreater(self.loudness(emu, 10, press="space"), 0.05, "SFX_ERASE")
        emu.run(20)
        self.assertGreater(self.loudness(emu, 60, press="h"), 0.05, "SFX_HINT")
        self.tap(emu, "up", 60)                                         # ends the hint
        self.assertLess(self.loudness(emu), 0.01, "silence again")
        # The life window: the effect first, then the song; back to the game, silence
        row, mask = KEYS["return"]
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2 * n)
        wrong = next(c for c in range(n) if all((0, c) != (cats[2 * i], cats[2 * i + 1]) for i in range(n)))
        emu.write("cursor_row", 0)
        emu.write("cursor_col", wrong)
        emu.key(row, mask, True)
        emu.run(6)
        emu.key(row, mask, False)
        self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_LIFE_LOST"))
        self.assertEqual(self.byte(emu, "music_song"), 0, "SFX_ERROR is not cut")
        emu.run(60)
        self.assertEqual(self.byte(emu, "music_song"), 1)
        self.assertGreater(self.loudness(emu), 0.05, "the song under the window")
        self.tap(emu, "space", 60)
        self.assertLess(self.loudness(emu), 0.01, "back to the game")
        # ESC: the level select has the song
        self.tap(emu, "esc", 200)
        self.assertGreater(self.loudness(emu), 0.05, "the song at the level select")

    def test_the_last_seconds_tick_and_time_up_sounds(self):
        emu = self.boot()
        self.open_level(emu)
        count = lambda: self.byte(emu, "fwk_audio_sfx_count")           # noqa: E731
        self.write_word(emu, "game_timer_base", 1000 - 14)              # EASY: 1000 s
        emu.run(100)
        before = count()
        emu.run(50)
        self.assertEqual(count(), before, "more than 10 s left: no tick")
        emu.run(100)
        before = count()
        self.assertGreater(self.loudness(emu, 50), 0.05, "SFX_TICK")
        emu.run(150)
        self.assertEqual(count() - before, 4, "one tick a second")
        self.write_word(emu, "game_timer_base", 999)
        for _ in range(120):
            if self.byte(emu, "game_state") == common_constant("STATE_TIMEUP"):
                break
            emu.run(1)
        self.assertGreater(self.byte(emu, "music_hold"), 40, "SFX_LOST")
        self.assertGreater(self.loudness(emu, 20), 0.05, "SFX_LOST sounds")
        emu.run(100)
        self.assertEqual(self.byte(emu, "music_song"), 1, "then the song")

    def test_the_victory_tune_ends_before_the_disc_write(self):
        emu = self.boot()
        self.open_level(emu)
        self.solve(emu)
        for _ in range(100):
            if self.byte(emu, "game_state") == common_constant("STATE_WAVE"):
                break
            emu.run(1)
        self.assertGreater(self.loudness(emu, 20), 0.05, "SFX_VICTORY")
        while self.byte(emu, "game_state") == common_constant("STATE_WAVE"):
            hold = self.byte(emu, "music_hold")
            emu.run(1)
        self.assertLessEqual(hold, 1)
        emu.run(200)
        self.assertGreater(self.loudness(emu), 0.05, "the song with LEVEL COMPLETE!")

    def test_the_menu_has_five_items_and_music_is_kept_on_the_disc(self):
        emu = self.boot()
        for _ in range(4):
            self.tap(emu, "down")
        self.assertEqual(self.byte(emu, "menu_selection"), common_constant("MENU_ITEM_MUSIC"))
        top = common_constant("MENU_ITEM_Y") + 4 * common_constant("MENU_ITEM_STEP")
        screen = self.pens(emu)
        self.assertEqual(screen[top + 1][common_constant("MENU_BOX_X") + 5], PEN_YELLOW, "MUSICA card selected")
        self.assertLess(top + common_constant("MENU_BOX_H"), 182, "the last card stays above the help bar")
        h = common_constant("MENU_BOX_H")
        before = [row[:] for row in screen[top:top + h]]
        self.tap(emu, "return", 200)                                    # MUSICA:NO, written
        self.assertNotEqual([row[:] for row in self.pens(emu)[top:top + h]], before, "the item shows NO")
        self.tap(emu, "down")
        self.assertEqual(self.byte(emu, "menu_selection"), common_constant("MENU_ITEM_MUSIC"), "last item")
        again = self.boot(self.export(emu))
        self.assertEqual(self.byte(again, "catdoku_save_buffer + 7") & 0x40, 0x40, "MUSIC OFF kept")
        self.assertLess(self.loudness(again), 0.01, "boots without music")

    def tutorial_cells(self, emu):
        """The cells that blink, as (row, column)."""
        return [divmod(i, 5) for i, v in enumerate(emu.read("hint_blink", 25)) if v]

    def tutorial_cat(self, emu, cell):
        for symbol, target, back, forward in (("cursor_row", cell[0], "up", "down"),
                                              ("cursor_col", cell[1], "left", "right")):
            while (now := self.byte(emu, symbol)) != target:
                self.tap(emu, back if now > target else forward)
        self.tap(emu, "return", 30)

    def test_the_tutorial_teaches_the_three_rules_the_first_time(self):
        emu = self.boot()
        emu.write("tutorial_hold", 0)
        self.tap(emu, "return", 40)                                     # NEW GAME
        self.assertEqual(self.byte(emu, "game_state"), STATE_TUTORIAL)
        grid = list(emu.read("catdoku_grid", 25))
        region = lambda a, b: grid[5 * a[0] + a[1]] == grid[5 * b[0] + b[1]]
        row, column = (lambda a, b: a[0] == b[0]), (lambda a, b: a[1] == b[1])
        touch = lambda a, b: abs(a[0] - b[0]) <= 1 and abs(a[1] - b[1]) <= 1
        # cat, rule to break (None: place a right cat), rules whose cells have an X
        steps = [((2, 3), region, []), ((2, 3), None, [region]),
                 ((1, 3), row, []), ((1, 3), column, [row]), ((1, 3), None, [row, column]),
                 ((2, 2), touch, []), ((2, 2), None, [touch])]
        cells = [(r, c) for r in range(5) for c in range(5)]
        for step, (cat, rule, done) in enumerate(steps):
            with self.subTest(step=step):
                self.assertEqual((self.byte(emu, "tut_step"), self.byte(emu, "tut_phase")), (step, 0))
                crossed = [c for c in cells if c != cat and any(f(cat, c) for f in done)]
                tries = [c for c in cells if c != cat and c not in crossed and
                         (rule(cat, c) if rule else not any(f(cat, c) for f in (region, row, column, touch)))]
                marks = list(emu.read("catdoku_marks", 25))
                self.assertEqual(marks, [1 if c == cat else 2 if c in crossed else 0 for c in cells])
                self.assertEqual(self.tutorial_cells(emu), tries)
                self.tutorial_cat(emu, cat)                             # not a blinking cell: refused
                self.assertEqual(self.byte(emu, "tut_phase"), 0)
                self.tutorial_cat(emu, tries[-1])
                self.assertEqual(self.byte(emu, "tut_phase"), 1)
                emu.run(160)                                            # the blink is over
                bx, by, screen = self.byte(emu, "board_x"), self.byte(emu, "board_y"), self.pens(emu)
                for r, c in (cat, tries[-1]):
                    red = sum(row.count(common_constant("PEN_RED")) for row in
                              (line[2 * bx + 16 * c:][:16] for line in screen[by + 16 * r:][:16]))
                    self.assertEqual(red > 40, rule is not None, (r, c, red))
                self.tap(emu, "return", 40)
        self.assertEqual(self.byte(emu, "tut_step"), len(steps))        # the last screen
        self.tap(emu, "return", 300)
        self.assertEqual(self.byte(emu, "game_state"), STATE_LEVEL_SELECT)
        # Once is enough, also after a reboot; the blink state is back to rest
        self.assertEqual([self.byte(emu, s) for s in ("hint_active", "hint_on", "hint_pos", "fc_override")],
                         [0, 0, 0xFF, 0xFF])
        again = self.boot(self.export(emu))
        again.write("tutorial_hold", 0)
        self.tap(again, "return", 40)
        self.assertEqual(self.byte(again, "game_state"), STATE_LEVEL_SELECT)

    def test_the_tutorial_blinks_can_be_skipped_and_opens_from_the_rules(self):
        emu = self.boot()
        emu.write("tutorial_hold", 0)
        self.tap(emu, "return", 40)
        r, c = next(cell for cell in self.tutorial_cells(emu))
        x, y = 2 * self.byte(emu, "board_x") + 16 * c + 5, self.byte(emu, "board_y") + 16 * r + 4
        seen = []
        for _ in range(40):                                             # longer than a hint blinks
            emu.run(9)
            seen.append(self.pens(emu)[y][x] == PEN_BLACK)             # hint_pen
        self.assertEqual((set(seen[:20]), set(seen[20:])), ({False, True}, {False, True}))
        self.tap(emu, "esc", 300)
        self.assertEqual(self.byte(emu, "game_state"), STATE_LEVEL_SELECT)
        self.tap(emu, "esc", 40)
        self.tap(emu, "return", 40)                                     # NEW GAME: not again
        self.assertEqual(self.byte(emu, "game_state"), STATE_LEVEL_SELECT)
        self.tap(emu, "esc", 40)
        self.tap(emu, "down")
        self.tap(emu, "return", 40)
        self.assertEqual(self.byte(emu, "game_state"), STATE_RULES)
        self.tap(emu, "return", 40)
        self.assertEqual(self.byte(emu, "game_state"), STATE_TUTORIAL)
        self.tap(emu, "esc", 40)
        self.assertEqual(self.byte(emu, "game_state"), STATE_MENU)
        # A level played after it is as clean as ever: its cells are not red nor white
        self.tap(emu, "up")
        self.open_level(emu)
        self.assertEqual(set(emu.read("catdoku_marks", 25)), {0})
        self.assertEqual(self.byte(emu, "fc_override"), 0xFF)

    def test_space_on_a_cat_does_nothing(self):
        # A cat cannot be taken away: SPACE on it neither turns it into an X nor
        # empties the cell (it used to, while still counting the cat as found).
        emu = self.boot()
        self.open_level(emu)
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2)
        cell = cats[0] * n + cats[1]
        emu.write("cursor_row", cats[0])
        emu.write("cursor_col", cats[1])
        self.tap(emu, "return", 30)
        self.assertEqual((emu.read("catdoku_marks", cell + 1)[cell], self.byte(emu, "catdoku_found_cnt")), (1, 1))
        for _ in range(2):
            self.tap(emu, "space", 30)
            self.assertEqual(emu.read("catdoku_marks", cell + 1)[cell], 1, "the cat stays")
        self.assertEqual(self.byte(emu, "catdoku_found_cnt"), 1)

    # -- Android (snapshot without a disc) --------------------------------------------
    def test_the_build_without_a_disc_boots_from_a_snapshot_with_no_disc(self):
        # The APK runs a snapshot of the CATDOKU_NO_DISK = 1 build (scripts/build_apk.py)
        # on a CPC 464 with no disc: it must reach the menu (the disc build waits for
        # the firmware forever), keep the border black and keep games in memory.
        sys.path.insert(0, str(PROJECT / "scripts"))
        import build_apk
        with tempfile.TemporaryDirectory() as tmp:
            sna = build_apk.build_snapshot(build_apk.cpctelera(), Path(tmp)).read_bytes()
            noi = (Path(tmp) / "catdoku" / "build" / "obj" / "catdoku.noi").read_text()
        symbols = {line.split()[1]: int(line.split()[2], 16) for line in noi.splitlines() if line.startswith("DEF ")}
        emu = BluePixel(HEADLESS, ROMS)
        self.addCleanup(emu.close)
        emu.call("machine.set_model", {"model": "464"})
        emu.call("snapshot.load", {"data_base64": base64.b64encode(sna).decode()})
        emu.run(300)
        byte = lambda name: emu.read(symbols[name])[0]
        self.assertEqual((byte("game_status"), byte("game_state")), (0x5A, STATE_MENU), "menu, no disc")
        self.assertEqual(self.border(emu), (0, 0, 0))
        self.tap(emu, "return", 30)                                     # NEW GAME
        self.assertEqual(byte("game_state"), STATE_TUTORIAL, "the first time")
        self.tap(emu, "esc", 60)                                        # skipped, nothing to write
        self.tap(emu, "return", 150)                                    # EASY 01
        self.assertEqual(byte("game_state"), 2)
        self.tap(emu, "esc", 100)                                       # would write CATDOKU.SAV
        self.assertEqual(byte("game_state"), STATE_LEVEL_SELECT)
        frames = emu.read(symbols["fwk_system_frame_count"], 2)
        emu.run(50)
        self.assertNotEqual(emu.read(symbols["fwk_system_frame_count"], 2), frames, "running after ESC")
        self.tap(emu, "esc", 60)
        self.tap(emu, "down")
        self.assertEqual(byte("menu_selection"), MENU_CONTINUE, "the game is kept in memory")

    @unittest.skipUnless(shutil.which("java"), "java not installed")
    def test_the_apk_holds_the_snapshot_and_the_touch_keys(self):
        import json as jsonlib
        import zipfile
        sys.path.insert(0, str(PROJECT / "scripts"))
        import build_apk
        android = build_apk.cpctelera() / "tools" / "android"
        if not (android / "certs" / build_apk.LICENSE_ACCEPTED).exists():
            self.skipTest("the exporter's license is not accepted (scripts/build_apk.py --accept-license)")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "catdoku.apk"
            env = {**os.environ, "CATDOKU_KEYSTORE_PASS": "catdoku-test", "GLASNOST_ROOT": str(GLASNOST)}
            run = subprocess.run([sys.executable, str(PROJECT / "scripts" / "build_apk.py"), "--out", str(out),
                                  "--keystore", str(Path(tmp) / "test.jks"), "--version-code", "7",
                                  "--version-name", "7.0-test"], capture_output=True, text=True, env=env)
            self.assertEqual(run.returncode, 0, run.stdout[-2000:] + run.stderr[-2000:])   # includes apksigner verify
            self.assertEqual(build_apk.stored_entries_aligned(out), [])
            with zipfile.ZipFile(out) as apk:
                self.assertEqual(apk.read("assets/payload.sna")[:8], b"MV - SNA")
                keys = jsonlib.loads(apk.read("assets/conf.json"))["keymap"]
                self.assertEqual({k: keys[k] for k in ("a", "b", "x", "y", "select")},
                                 {"a": "return", "b": "space", "x": "key_h", "y": "key_m", "select": "escape"})
                self.assertIn("assets/LICENSE", apk.namelist())
                manifest = apk.read("AndroidManifest.xml")
                self.assertIn("com.cpctelera.rvmengine.catdoku".encode("utf-16-le"), manifest)

    # -- animations -----------------------------------------------------------------
    def art(self, small: bool, tile: int):
        """Pens of a tile of sprites.png / sprites_small.png (0 = transparent)."""
        from PIL import Image
        values = json.loads((PROJECT / "assets" / "palette.json").read_text())["values"]
        level = (0, 128, 255)
        pen = {}
        for p, v in enumerate(values):
            pen.setdefault((level[v // 3 % 3], level[v // 9], level[v % 3]), p)
        name, w, h = ("sprites_small.png", 10, 12) if small else ("sprites.png", 16, 16)
        image = Image.open(PROJECT / "assets" / "src" / name).convert("RGB")
        return [[pen[image.getpixel((tile * w + x, y))] for x in range(w)] for y in range(h)]

    def shows(self, emu, row, col, art):
        """The cell (row, col) shows the opaque pixels of art."""
        n, bx, by, cw, ch = self.geometry(emu)
        screen = self.pens(emu)
        return all(screen[by + ch * row + y][2 * (bx + cw * col) + x] == p
                   for y, line in enumerate(art) for x, p in enumerate(line) if p)

    def test_placed_cats_blink_and_open_their_eyes_again(self):
        for difficulty, item in ((0, 0), (4, 20)):                         # 16x16 and 10x12 cells
            emu = self.boot()
            self.open_level(emu, difficulty, item)
            n = self.byte(emu, "catdoku_n")
            cats = emu.read("catdoku_cats", 2)
            r, c = cats[0], cats[1]
            emu.write("cursor_row", r)
            emu.write("cursor_col", c)
            self.tap(emu, "return", 30)                                 # the only cat: it blinks
            emu.write("cursor_row", (r + 2) % n)                        # cursor away
            emu.write("game_dirty", 1)
            emu.run(60)                                                 # full redraw
            small = n >= 10
            self.assertTrue(self.shows(emu, r, c, self.art(small, 0)), f"n={n}: open eyes")
            emu.write("catdoku_anim_hold", 0)
            emu.write("blink_wait", 1)
            emu.run(2)
            self.assertEqual(self.byte(emu, "blink_cell"), r * n + c)
            self.assertTrue(self.shows(emu, r, c, self.art(small, 2)), f"n={n}: eyes closed")
            emu.run(common_constant("ANIM_BLINK_FRAMES") + 1)
            self.assertEqual(self.byte(emu, "blink_cell"), 0xFF)
            self.assertTrue(self.shows(emu, r, c, self.art(small, 0)), f"n={n}: eyes open again")
            wait = self.byte(emu, "blink_wait")
            gap, extra = common_constant("ANIM_BLINK_GAP"), common_constant("ANIM_BLINK_GAP_RANDOM")
            self.assertTrue(gap - 2 <= wait <= gap + extra, f"next blink in {wait} frames")

    def test_menu_cats_blink_and_come_back_as_the_background(self):
        emu = self.boot()
        boxes = self.menu_cards()
        design = self.background("menu")
        emu.write("catdoku_anim_hold", 0)
        eyes = {0: self.rect(48, 132, 14, 4),                                   # grey cat
                1: self.rect(12, 120, 14, 10)}                                  # orange cat
        seen = set()
        for _ in range(8):
            emu.write("menu_blink_wait", 1)
            emu.run(2)
            cat = self.byte(emu, "menu_blink_cat")
            changed = {d for d in self.differences(self.pens(emu), design) if d not in boxes}
            self.assertTrue(changed, "eyes closed")
            self.assertLessEqual(changed, eyes[cat], f"only the eyes of cat {cat} change")
            seen.add(cat)
            emu.run(common_constant("ANIM_BLINK_FRAMES") + 1)
            self.assertEqual([d for d in self.differences(self.pens(emu), design) if d not in boxes], [],
                             f"cat {cat} opens its eyes: the background again")
        self.assertEqual(seen, {0, 1}, "both cats blink")

    def test_the_cats_hop_in_a_wave_before_level_complete(self):
        emu = self.boot()
        self.open_level(emu)
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2 * n)
        for i in range(n - 1):
            emu.write("cursor_row", cats[2 * i])
            emu.write("cursor_col", cats[2 * i + 1])
            self.tap(emu, "return", 20)
        emu.write("cursor_row", cats[2 * n - 2])
        emu.write("cursor_col", cats[2 * n - 1])
        emu.key(*KEYS["return"], True)
        emu.run(4)
        emu.key(*KEYS["return"], False)
        for _ in range(100):
            if self.byte(emu, "game_state") == common_constant("STATE_WAVE"):
                break
            emu.run(1)
        else:
            self.fail("no wave after the last cat")
        seconds = self.word(emu, "game_timer_seconds")
        order = sorted((cats[2 * i], cats[2 * i + 1]) for i in range(n))  # reading order
        cursor = (self.byte(emu, "cursor_row"), self.byte(emu, "cursor_col"))   # its corners cover the cat
        up, normal = self.art(False, 3), self.art(False, 0)
        step, hop = common_constant("WAVE_STEP"), common_constant("WAVE_HOP")
        hopped = []

        def check(k):
            # the drawing of wave frame k is over once frame k + 1 has begun
            if k % step == 0 and k // step < n:
                r, c = order[k // step]
                if (r, c) != cursor and k + 1 < step * (k // step) + hop:
                    self.assertTrue(self.shows(emu, r, c, up), f"cat {k // step} up after frame {k}")
                hopped.append((r, c))
            if k >= hop and (k - hop) % step == 0 and (k - hop) // step < n:
                r, c = order[(k - hop) // step]
                if (r, c) != cursor:
                    self.assertTrue(self.shows(emu, r, c, normal), f"cat {(k - hop) // step} down after frame {k}")

        started = self.byte(emu, "wave_frame")                         # frame 0 may have begun
        previous = started - 1 if started else None
        for _ in range(4 * (step * n + hop + common_constant("WAVE_PAUSE"))):
            if self.byte(emu, "game_state") != common_constant("STATE_WAVE"):
                break
            emu.run(1)
            k = self.byte(emu, "wave_frame") - 1
            if previous is not None and k != previous:
                check(previous)
            previous = k
        self.assertEqual(hopped, order, "every cat hops, in reading order")
        self.assertEqual(self.word(emu, "game_timer_seconds"), seconds, "the clock is stopped")
        emu.run(200)
        self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_VICTORY"))

    # -- lives and the cost of hints --------------------------------------------------
    def wrong_cat(self, emu, nth: int):
        """Puts a cat on the nth cell of row 0 that has no cat in the solution."""
        n = self.byte(emu, "catdoku_n")
        cats = emu.read("catdoku_cats", 2 * n)
        solution = {(cats[2 * i], cats[2 * i + 1]) for i in range(n)}
        wrong = [c for c in range(n) if (0, c) not in solution][nth]
        emu.write("cursor_row", 0)
        emu.write("cursor_col", wrong)
        self.tap(emu, "return", 60)
        return wrong

    def test_the_first_wrong_cat_costs_the_life_and_the_second_ends_the_game(self):
        emu = self.boot()
        self.open_level(emu)
        self.assertEqual(self.byte(emu, "game_lives"), 1)
        screen = self.pens(emu)
        lives_y, lives_x = common_constant("HUD_LIVES_Y"), common_constant("HUD_VALUE_X")
        box = [screen[y][lives_x:lives_x + 29] for y in range(lives_y, lives_y + 6)]
        self.assertTrue(any(PEN_RED in row for row in box) and any(PEN_TEXT in row for row in box),
                        "VIDAS: the heart and the number")
        col = self.wrong_cat(emu, 0)
        self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_LIFE_LOST"))
        self.assertEqual(self.byte(emu, "game_lives"), 0)
        self.assertEqual(emu.read("catdoku_marks", col + 1)[col], 2, "the wrong cell gets an X, not a cat")
        lives_box = [row[lives_x:lives_x + 29] for row in self.pens(emu)[lives_y:lives_y + 6]]
        self.assertNotEqual(lives_box, box, "the VIDAS card shows 0 under the window")
        window = self.pens(emu)[80 + 8]                                 # ML_BOX_Y + 6..: "AHI NO HABIA GATO"
        self.assertIn(PEN_YELLOW, window)
        seconds = self.word(emu, "game_timer_seconds")
        emu.run(150)
        self.assertEqual(self.byte(emu, "game_state"), common_constant("STATE_LIFE_LOST"), "waits for a key")
        self.assertEqual(self.word(emu, "game_timer_seconds"), seconds, "the clock stops under the window")
        self.tap(emu, "space", 60)
        self.assertEqual(self.byte(emu, "game_state"), 2, "any key: back to the game")
        self.assertLessEqual(self.word(emu, "game_timer_seconds"), seconds + 2,
                             "the 3 s under the window do not count")
        self.assertEqual(self.pens(emu)[80 + 8][24:100].count(PEN_YELLOW), 0,
                         "the window is gone (board redrawn)")
        self.wrong_cat(emu, 1)
        self.assertEqual(self.byte(emu, "game_state"), 6, "the second wrong cat: GAME OVER")

    def test_each_hint_adds_15_seconds_times_its_number(self):
        emu = self.boot()
        self.open_level(emu)
        before = self.word(emu, "game_timer_base")
        added = []
        for k in (1, 2, 3):
            self.write_word(emu, "game_timer_start", self.word(emu, "fwk_system_frame_count") or 1)
            base = self.word(emu, "game_timer_base")              # no whole second passes in the tap
            self.tap(emu, "h", 4)
            added.append(self.word(emu, "game_timer_base") - base)
            self.tap(emu, "right", 12)                                  # ends the hint
        self.assertEqual(added, [15, 30, 45])
        self.assertEqual(self.byte(emu, "game_hints_used"), 3)
        self.assertGreaterEqual(self.word(emu, "game_timer_seconds"), before + 90)

    def test_esc_keeps_the_lives_and_the_hints_used(self):
        emu = self.boot()
        self.open_level(emu)
        self.wrong_cat(emu, 0)
        self.tap(emu, "space", 60)
        self.tap(emu, "h", 4)
        self.tap(emu, "right", 12)
        self.tap(emu, "esc", 200)                                       # writes CATDOKU.SAV
        again = self.boot(self.export(emu))
        block = again.read("catdoku_save_buffer", SAVE_RESUME + 126)[SAVE_RESUME:]
        self.assertEqual((block[SAVE_RESUME_LIVES], block[SAVE_RESUME_HINTS]), (0, 1))
        self.tap(again, "down")
        self.tap(again, "return", 150)                                  # CONTINUE
        self.assertEqual((self.byte(again, "game_lives"), self.byte(again, "game_hints_used")), (0, 1))
        self.write_word(again, "game_timer_start", self.word(again, "fwk_system_frame_count") or 1)
        base = self.word(again, "game_timer_base")
        self.tap(again, "h", 4)
        self.assertEqual(self.word(again, "game_timer_base") - base, 30, "the next hint is the second")

    # -- hints ----------------------------------------------------------------------
    def board(self, emu):
        n = self.byte(emu, "catdoku_n")
        grid = list(emu.read("catdoku_grid", n * n))
        raw = emu.read("catdoku_cats", 2 * n)
        return n, grid, [(raw[2 * i], raw[2 * i + 1]) for i in range(n)]

    def ask_hint(self, emu, n, marks):
        for i, m in enumerate(marks):
            emu.write(f"catdoku_marks + {i}", m)
        emu.write("hint_active", 0)
        emu.write("game_hints_used", 0)                                 # hint costs: their own test
        self.write_word(emu, "game_timer_base", 0)
        emu.run(2)
        emu.write("hint_kind", 0xEE)
        self.tap(emu, "h", 0)
        frames = 4                                                      # the press itself
        for _ in range(3000):
            if self.byte(emu, "hint_kind") != 0xEE:
                break
            emu.run(1)
            frames += 1
        self.hint_frames = frames
        blink = {i for i, v in enumerate(emu.read("hint_blink", n * n)) if v}
        result = (self.byte(emu, "hint_kind"), self.byte(emu, "hint_target"), blink)
        self.tap(emu, "right", 12)                                      # ends the hint
        self.tap(emu, "left", 12)
        return result

    def test_hints_match_the_model(self):
        # Random states of every difficulty, then the hints met while solving two
        # EXPERT levels with the model's own hints (they reach FIT and TRIAL).
        rng = random.Random(7)
        seen = set()
        for difficulty in range(5):
            emu = self.boot()
            self.open_level(emu, difficulty)
            n, grid, cats = self.board(emu)
            solution = {r * n + c for r, c in cats}
            for _ in range(12):
                marks = [1 if i in solution and rng.random() < 0.3 else 0 for i in range(n * n)]
                cand = hint_model.compute(n, grid, [0] * (n * n), [m == 1 for m in marks])[0]
                for i in range(n * n):
                    if marks[i] == 0 and (not cand[i] and rng.random() < 0.95 or i not in solution and rng.random() < 0.15):
                        marks[i] = 2
                if rng.random() < 0.1:
                    marks[rng.choice(sorted(solution))] = 2
                if all(marks[i] == 1 for i in solution):
                    continue
                kind, target, blink, _ = hint_model.hint(n, grid, cats, marks)
                seen.add(kind)
                with self.subTest(difficulty=difficulty, marks=marks):
                    self.assertEqual(self.ask_hint(emu, n, marks), (kind, target, blink))
        for item in (0, 20):
            emu = self.boot()
            self.tap(emu, "return", 30)
            for _ in range(3):                                          # EXPERT
                self.tap(emu, "space", 30)
            for _ in range(item):
                self.tap(emu, "right", 4)
            self.tap(emu, "return", 150)
            n, grid, cats = self.board(emu)
            marks = [0] * (n * n)
            while True:
                kind, target, blink, extra = hint_model.hint(n, grid, cats, marks)
                if kind == hint_model.NONE:
                    break
                seen.add(kind)
                if kind in (hint_model.FIT, hint_model.TRIAL):
                    with self.subTest(item=item, marks=marks):
                        self.assertEqual(self.ask_hint(emu, n, marks), (kind, target, blink))
                hint_model.apply(n, grid, marks, (kind, target, blink, extra))
        self.assertEqual(seen, {hint_model.RULED, hint_model.ONE, hint_model.FIT, hint_model.TRIAL})
        self.assertNotIn(hint_model.ERR, seen, "X marks are not checked")

    def test_a_wrong_x_is_not_reported_and_does_not_mislead_the_hint(self):
        # An X on a cell of the solution: the hint neither mentions it nor uses
        # it, so it gives exactly the hint of the same board without that X.
        emu = self.boot()
        self.open_level(emu, 3)                                         # 9x9
        n, grid, cats = self.board(emu)
        rng = random.Random(3)
        for _ in range(6):
            r, c = cats[rng.randrange(n)]
            marks = [0] * (n * n)
            marks[r * n + c] = 2                                        # the wrong X
            with_x = self.ask_hint(emu, n, marks)
            marks[r * n + c] = 0
            without = self.ask_hint(emu, n, marks)
            self.assertNotEqual(with_x[0], hint_model.ERR)
            self.assertEqual(with_x, without, f"X on {(r, c)}")
            marks[r * n + c] = 2
            self.assertEqual(with_x, hint_model.hint(n, grid, cats, marks)[:3])

    def test_master_hints_match_the_model_and_are_quick(self):
        # Solving MASTER 01 (10x10) and MASTER 40 (11x11) with the model's hints:
        # every FIT and TRIAL hint is asked to the game. The slowest one must stay
        # under HINT_MAX_FRAMES (50 frames a second).
        slowest = {}
        for item in (0, 39):
            emu = self.boot()
            self.open_level(emu, 4, item)
            n, grid, cats = self.board(emu)
            marks = [0] * (n * n)
            while True:
                kind, target, blink, extra = hint_model.hint(n, grid, cats, marks)
                if kind == hint_model.NONE:
                    break
                if kind in (hint_model.FIT, hint_model.TRIAL):
                    with self.subTest(n=n, marks=marks):
                        self.assertEqual(self.ask_hint(emu, n, marks), (kind, target, blink))
                    slowest[n] = max(slowest.get(n, 0), self.hint_frames)
                hint_model.apply(n, grid, marks, (kind, target, blink, extra))
        print(f"slowest hint (frames): {slowest}", file=sys.stderr)
        self.assertEqual(set(slowest), {10, 11})
        self.assertLessEqual(max(slowest.values()), HINT_MAX_FRAMES, slowest)

    def test_a_second_h_moves_the_selector_or_marks_the_trial_cell(self):
        emu = self.boot()
        self.open_level(emu)
        n, grid, cats = self.board(emu)
        # ONE: a single candidate left in a row -> the selector goes there
        r, c = cats[1]
        marks = [2 if i // n == r and i % n != c else 0 for i in range(n * n)]
        kind, target, _, _ = hint_model.hint(n, grid, cats, marks)
        self.assertEqual((kind, target), (hint_model.ONE, r * n + c))
        self.ask_hint(emu, n, marks)
        self.tap(emu, "h", 8)
        self.tap(emu, "h", 30)
        self.assertEqual((self.byte(emu, "cursor_row"), self.byte(emu, "cursor_col")), (r, c))
        # TRIAL on an EXPERT level: the second H puts the X
        emu = self.boot()
        self.open_level(emu, 3)
        n, grid, cats = self.board(emu)
        marks = [0] * (n * n)
        while True:
            hint = hint_model.hint(n, grid, cats, marks)
            if hint[0] == hint_model.TRIAL:
                break
            hint_model.apply(n, grid, marks, hint)
        for i, m in enumerate(marks):
            emu.write(f"catdoku_marks + {i}", m)
        self.tap(emu, "h", 120)
        self.assertEqual(self.byte(emu, "hint_kind"), hint_model.TRIAL)
        self.tap(emu, "h", 30)
        self.assertEqual(emu.read("catdoku_marks", n * n)[hint[1]], 2)


if __name__ == "__main__":
    unittest.main()
