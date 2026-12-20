#!/usr/bin/env python3
"""Build the Android APK of Catdoku with CPCtelera's Android exporter (RVMEngine).

The exporter puts a snapshot (SNA) of the game inside RVMEngine's prebuilt
Android app. A snapshot starts with no disc in the drive, so the APK uses the
build without a disc (CATDOKU_NO_DISK = 1 in common.inc): progress lives only
while the app is open.

Steps, as CPCtelera's cfg/modules/android.mk (GENERATE_APK_RULE) does them:
  1. build a copy of the project with CATDOKU_NO_DISK = 1 (glasnost build);
  2. turn obj/catdoku.bin into a snapshot (cpct_bin2sna, PC = _main);
  3. decode defaultRVMapp.apk (apktool), put the snapshot in assets/payload.sna,
     our conf.json (touch pad -> CPC keys), the exporter LICENSE and the
     license acceptance file, the app name, id and version;
  4. rebuild it (apktool), align it (zipalign, in Python: the exporter's
     zipalign32 is a 32-bit binary) and sign it (apksigner).

Usage:
    python3 scripts/build_apk.py                     # -> build/catdoku.apk
    python3 scripts/build_apk.py --version-code 2 --version-name 1.1
    python3 scripts/build_apk.py --accept-license    # first time: prints the license

The exporter's license (tools/android/LICENSE of CPCtelera) must be accepted
once per CPCtelera installation; --accept-license prints it and records the
acceptance as the exporter does. The signing key lives outside the repository
(--keystore, default ~/.catdoku/catdoku-android.jks; its password in the file
next to it, mode 600, or in CATDOKU_KEYSTORE_PASS). It is created the first
time: keep a copy, an app update must be signed with the same key.
"""
from __future__ import annotations

import argparse
import os
import re
import secrets
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
GLASNOST = Path(os.environ.get("GLASNOST_ROOT", PROJECT.parents[1])).resolve()

APP_ID = "com.cpctelera.rvmengine.catdoku"      # the exporter's prefix + the game
APP_NAME = "Catdoku"
LICENSE_ACCEPTED = ".CPCTRVMEngineEndUserLicenseAccepted"

# Touch pad -> CPC keys (assets/conf.json, schema in the default APK).
CONF_JSON = """{
  "splash": {
    "enabled": true,
    "background": "#000000",
    "delay": 3000,
    "orientation": "auto"
  },
  "layout": {
    "type": "gamepad",
    "orientation": "auto"
  },
  "keymap": {
    "up": "cursor_up",
    "down": "cursor_down",
    "left": "cursor_left",
    "right": "cursor_right",
    "a": "return",
    "b": "space",
    "x": "key_h",
    "y": "key_m",
    "start": "return",
    "select": "escape"
  },
  "video": {
    "overscan": 0.6
  }
}
"""


def fail(message: str) -> None:
    sys.exit(f"build_apk: {message}")


def cpctelera() -> Path:
    found = subprocess.run([str(GLASNOST / "bin" / "glasnost"), "path"], capture_output=True, text=True)
    path = Path(found.stdout.strip())
    if found.returncode != 0 or not (path / "tools" / "android").is_dir():
        fail(f"CPCtelera with tools/android not found (glasnost path: {found.stdout.strip() or found.stderr})")
    return path


def accept_license(android: Path, accept: bool) -> Path:
    accepted = android / "certs" / LICENSE_ACCEPTED
    if accepted.exists():
        return accepted
    print((android / "LICENSE").read_text())
    if not accept:
        fail("the exporter's license above is not accepted yet: run again with --accept-license")
    import datetime
    accepted.write_text(f"User accepted license on: {datetime.datetime.now().ctime()}")
    print(f"License accepted ({accepted})")
    return accepted


def build_snapshot(cpct: Path, work: Path) -> Path:
    """The game built with CATDOKU_NO_DISK = 1, as a snapshot."""
    project = work / "catdoku"                     # glasnost build wants the folder name
    shutil.copytree(PROJECT, project, ignore=shutil.ignore_patterns(".git", "build", "__pycache__"))
    common = project / "common.inc"
    text, count = re.subn(r"^CATDOKU_NO_DISK = 0", "CATDOKU_NO_DISK = 1", common.read_text(), flags=re.M)
    if count != 1:
        fail("CATDOKU_NO_DISK = 0 not found in common.inc")
    common.write_text(text)
    built = subprocess.run([str(GLASNOST / "bin" / "glasnost"), "build", "--project", str(project)],
                           capture_output=True, text=True, env={**os.environ, "GLASNOST_ROOT": str(GLASNOST)})
    if built.returncode != 0:
        fail("glasnost build failed:\n" + built.stdout[-2000:] + built.stderr[-2000:])
    obj = project / "build" / "obj"
    run = next((line.split()[2] for line in (obj / "catdoku.noi").read_text().splitlines()
                if line.startswith("DEF _main ")), None)
    if run is None:
        fail("_main not found in catdoku.noi")
    sna = work / "catdoku.sna"
    with open(sna, "wb") as out:
        made = subprocess.run([str(cpct / "tools" / "scripts" / "cpct_bin2sna"), "-pc", run,
                               str(obj / "catdoku.bin"), "0x200"], stdout=out, stderr=subprocess.PIPE)
    if made.returncode != 0 or sna.read_bytes()[:8] != b"MV - SNA":
        fail("cpct_bin2sna failed: " + made.stderr.decode(errors="replace")[-500:])
    return sna


def zipalign(source: Path, target: Path, alignment: int = 4, so_alignment: int = 4096) -> None:
    """zipalign -p: every stored (uncompressed) entry starts at a multiple of
    `alignment` (stored .so libraries at `so_alignment`), padding the local
    header's extra field. Compressed data is copied byte for byte."""
    data = source.read_bytes()
    end = data.rfind(b"PK\x05\x06")
    if end < 0:
        raise ValueError("not a zip file")
    _, _, _, _, entries, cd_size, cd_offset, comment_len = struct.unpack("<IHHHHIIH", data[end:end + 22])
    out = bytearray()
    central = bytearray()
    pos = cd_offset
    for _ in range(entries):
        header = data[pos:pos + 46]
        (sig, made_by, needed, flags, method, mtime, mdate, crc, csize, usize,
         name_len, extra_len, comment_l, disk, internal, external, local) = struct.unpack("<IHHHHHHIIIHHHHHII", header)
        name = data[pos + 46:pos + 46 + name_len]
        cextra = data[pos + 46 + name_len:pos + 46 + name_len + extra_len]
        ccomment = data[pos + 46 + name_len + extra_len:pos + 46 + name_len + extra_len + comment_l]
        pos += 46 + name_len + extra_len + comment_l
        lname_len, lextra_len = struct.unpack("<HH", data[local + 26:local + 30])
        lfixed = bytearray(data[local:local + 30])
        payload = data[local + 30 + lname_len + lextra_len:local + 30 + lname_len + lextra_len + csize]
        new_offset = len(out)
        extra = b""
        if method == 0:                          # stored: align its data
            align = so_alignment if name.endswith(b".so") else alignment
            start = new_offset + 30 + lname_len
            pad = (-start) % align
            extra = b"\x00" * pad
        struct.pack_into("<H", lfixed, 28, len(extra))
        out += lfixed + data[local + 30:local + 30 + lname_len] + extra + payload
        if flags & 0x08:                         # data descriptor after the data
            dd = data[local + 30 + lname_len + lextra_len + csize:]
            size = 16 if dd[:4] == b"PK\x07\x08" else 12
            out += dd[:size]
        central += struct.pack("<IHHHHHHIIIHHHHHII", sig, made_by, needed, flags, method, mtime, mdate, crc,
                               csize, usize, name_len, extra_len, comment_l, disk, internal, external, new_offset)
        central += name + cextra + ccomment
    cd_start = len(out)
    out += central
    out += struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, entries, entries, len(central), cd_start, comment_len)
    out += data[end + 22:end + 22 + comment_len]
    target.write_bytes(bytes(out))


def stored_entries_aligned(apk: Path, alignment: int = 4, so_alignment: int = 4096) -> list[str]:
    """Names of stored entries whose data is not aligned (empty when all are)."""
    import zipfile
    bad = []
    raw = apk.read_bytes()
    with zipfile.ZipFile(apk) as archive:
        for info in archive.infolist():
            if info.compress_type != zipfile.ZIP_STORED:
                continue
            name_len, extra_len = struct.unpack("<HH", raw[info.header_offset + 26:info.header_offset + 30])
            start = info.header_offset + 30 + name_len + extra_len
            if start % (so_alignment if info.filename.endswith(".so") else alignment):
                bad.append(info.filename)
    return bad


def keystore(path: Path, cpct: Path) -> tuple[Path, str]:
    password_file = path.with_suffix(".pass")
    password = os.environ.get("CATDOKU_KEYSTORE_PASS")
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        password = password or secrets.token_urlsafe(18)
        made = subprocess.run(["java", "-jar", str(cpct / "tools/android/bin/sun/keytool.jar"), "-genkeypair",
                               "-keystore", str(path), "-storetype", "pkcs12", "-keyalg", "RSA", "-keysize", "2048",
                               "-validity", "10000", "-alias", "catdoku", "-storepass", password,
                               "-dname", "CN=Catdoku"], capture_output=True, text=True)
        if made.returncode != 0:
            fail("keytool failed: " + made.stdout + made.stderr)
        if "CATDOKU_KEYSTORE_PASS" not in os.environ:
            password_file.write_text(password)
            password_file.chmod(0o600)
        path.chmod(0o600)
        print(f"New signing key: {path} (password in {password_file}). Keep a copy: updates need it.")
    if password is None:
        if not password_file.exists():
            fail(f"no password for {path}: set CATDOKU_KEYSTORE_PASS or write it to {password_file}")
        password = password_file.read_text().strip()
    return path, password


def build_apk(args) -> Path:
    cpct = cpctelera()
    android = cpct / "tools" / "android"
    accepted = accept_license(android, args.accept_license)
    with tempfile.TemporaryDirectory(prefix="catdoku-apk-") as tmp:
        work = Path(tmp)
        sna = build_snapshot(cpct, work)
        apk_dir = work / "apk"
        apktool = ["java", "-jar", str(android / "bin/apktool/apktool_2.4.0.jar")]
        run = subprocess.run(apktool + ["decode", str(android / "rvmengine/defaultRVMapp.apk"), "-f",
                                        "-o", str(apk_dir)], capture_output=True, text=True)
        if run.returncode != 0:
            fail("apktool decode failed: " + run.stdout[-1500:] + run.stderr[-1500:])
        assets = apk_dir / "assets"
        shutil.copy(sna, assets / "payload.sna")
        (assets / "conf.json").write_text(CONF_JSON)
        shutil.copy(android / "LICENSE", assets / "LICENSE")
        shutil.copy(accepted, assets / LICENSE_ACCEPTED)
        for path, tag, value in ((apk_dir / "res/values/strings.xml", "%%%CPCTRVMEngineAppName%%%", APP_NAME),
                                 (apk_dir / "AndroidManifest.xml", "XXXCPCT.RVMEngine.AppIDXXX", APP_ID)):
            text = path.read_text()
            if tag not in text:
                fail(f"{tag} not in {path.name}")
            path.write_text(text.replace(tag, value))
        yml = apk_dir / "apktool.yml"
        text = re.sub(r"^(\s*)versionCode:.*$", rf"\g<1>versionCode: '{args.version_code}'", yml.read_text(), flags=re.M)
        text = re.sub(r"^(\s*)versionName:.*$", rf"\g<1>versionName: {args.version_name}", text, flags=re.M)
        yml.write_text(text)
        unaligned = work / "catdoku.unaligned.apk"
        run = subprocess.run(apktool + ["build", str(apk_dir), "-o", str(unaligned)], capture_output=True, text=True)
        if run.returncode != 0:
            fail("apktool build failed: " + run.stdout[-1500:] + run.stderr[-1500:])
        aligned = work / "catdoku.aligned.apk"
        zipalign(unaligned, aligned)
        key, password = keystore(args.keystore, cpct)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        apksigner = ["java", "-jar", str(android / "bin/sun/apksigner.jar")]
        run = subprocess.run(apksigner + ["sign", "--ks", str(key), "--ks-pass", f"pass:{password}",
                                          "--out", str(args.out), str(aligned)], capture_output=True, text=True)
        if run.returncode != 0:
            fail("apksigner sign failed: " + run.stdout + run.stderr)
        run = subprocess.run(apksigner + ["verify", str(args.out)], capture_output=True, text=True)
        if run.returncode != 0:
            fail("apksigner verify failed: " + run.stdout + run.stderr)
    print(f"APK: {args.out}")
    return args.out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=PROJECT / "build" / "catdoku.apk")
    parser.add_argument("--version-code", type=int, default=1)
    parser.add_argument("--version-name", default="1.0")
    parser.add_argument("--keystore", type=Path, default=Path.home() / ".catdoku" / "catdoku-android.jks")
    parser.add_argument("--accept-license", action="store_true",
                        help="accept the exporter's license (printed) and record it, as CPCtelera does")
    build_apk(parser.parse_args())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
