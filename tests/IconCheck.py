"""Render three designs, decode the packaged artwork and test exclusive output."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import platform
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
base = root.parent / "图标预览"
base.mkdir(exist_ok=True)
out = Path(tempfile.mkdtemp(prefix="clock-", dir=base))
print("Preview:", out, flush=True)
source = root / "packaging/MakeIcon.swift"
with tempfile.TemporaryDirectory(dir=out) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CLANG_MODULE_CACHE_PATH=str(work / "cache"),
               SWIFT_MODULECACHE_PATH=str(work / "cache"))
    def run(*args, check=True, cwd=work):
        return subprocess.run(args, cwd=cwd, env=env, check=check, text=True, capture_output=not check)

    icns = out / "QuotaClock.icns"
    run("xcrun", "swift", "packaging/MakeIcon.swift", icns, cwd=root)
    raw = icns.read_bytes()
    assert raw[:4] == b"icns" and int.from_bytes(raw[4:8], "big") == len(raw)
    print("ICNS bytes:", len(raw), flush=True)
    unpacked = work / "Extracted.iconset"
    run("/usr/bin/iconutil", "--convert", "iconset", "--output", unpacked, icns)
    expected = {f"icon_{n}x{n}{suffix}.png" for n in [16, 32, 128, 256, 512] for suffix in ["", "@2x"]}
    assert {p.name for p in unpacked.iterdir()} == expected
    target = platform.machine() + "-apple-macos14.0"
    (work / "main.swift").write_text(source.read_text() + "\n" + (root/"tests/IconPreview.swift").read_text())
    run("xcrun", "swiftc", "-O", "-target", target, "-D", "ICON_PREVIEW", "main.swift", "-o", "test")
    run(work/"test", out, unpacked)

    tool = work/"make"
    run("xcrun", "swiftc", "-O", "-target", target, source, "-o", tool)
    bad = work/"file.png"
    directory = work/"folder.icns"
    directory.mkdir()
    link = work/"dangling.icns"
    link.symlink_to(work/"absent")
    for path in [icns, bad, directory, link]:
        assert run(tool, path, check=False).returncode != 0
    assert icns.read_bytes() == raw and directory.is_dir() and link.is_symlink()
    assert not bad.exists() and not link.exists()
    contested = work/"图标 race.icns"
    with ThreadPoolExecutor(max_workers=2) as pool:
        codes = list(pool.map(lambda _: run(tool, contested, check=False).returncode, range(2)))
    assert sorted(codes) == [0, 1] and contested.read_bytes()[:4] == b"icns"
    run("/usr/bin/iconutil", "-c", "iconset", "-o", work/"race.iconset", contested)
    assert {p.name for p in (work/"race.iconset").iterdir()} == expected
    assert all(not list(d.glob(".quota-icon.*")) for d in (out, work))
    print("10 representations verified, 4 unsafe outputs refused, concurrent writers:", codes)
