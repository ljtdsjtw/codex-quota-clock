#!/usr/bin/env python3
"""Assemble a local, ad-hoc signed app without an Apple developer membership."""

import ctypes
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile


def assemble(binary: Path, target: Path):
    if target.suffix != ".app" or os.path.lexists(target):
        raise SystemExit("请选择尚未使用的 .app 路径。")
    packaging = Path(__file__).resolve().parent
    version, build = (packaging / "version.txt").read_text().split()
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".clock-", dir=target.parent) as work:
        app = Path(work) / target.name
        contents = app / "Contents"
        executable = contents / "MacOS" / "QuotaClock"
        executable.parent.mkdir(parents=True)
        resources = contents / "Resources"
        resources.mkdir()
        shutil.copyfile(binary, executable)
        executable.chmod(0o755)
        shutil.copyfile(packaging.parent / "token_history.py", resources / "token_history.py")
        shutil.copyfile(binary.parent.parent / "AppIcon.icns", resources / "AppIcon.icns")
        props = dict(CFBundleIconFile="AppIcon.icns", CFBundleInfoDictionaryVersion="6.0", CFBundleSupportedPlatforms=["MacOSX"],
                     CFBundleVersion=build, CFBundleShortVersionString=version, LSMinimumSystemVersion="14.0",
                     CFBundleDevelopmentRegion="zh_CN", CFBundleExecutable="QuotaClock",
                     CFBundleIdentifier="io.github.ljtdsjtw.codex-quota-clock.local",
                     CFBundlePackageType="APPL", CFBundleName="Codex 额度时钟·本机版",
                     NSHighResolutionCapable=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(props))
        subprocess.run(["/usr/bin/codesign", "-f", "-s", "-", "--timestamp=none", app], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
        # Fail atomically if another build appears while compiling or signing.
        rename = ctypes.CDLL(None, use_errno=True).renamex_np
        rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        if rename(os.fsencode(app), os.fsencode(target), 4) != 0:  # RENAME_EXCL
            raise SystemExit("无法保存应用。" + os.strerror(ctypes.get_errno()))
        print(target)


if __name__ == "__main__":
    assemble(Path(sys.argv[1]), Path(sys.argv[2]).absolute())
