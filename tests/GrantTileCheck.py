"""Offline widget suite. Keep all generated output and compiler caches under 赠额组件预览."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
output = root.parent / ("赠额连接预览" if "--link" in sys.argv else "赠额组件预览")
output.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=output) as temp:
    work = Path(temp) / "src"
    (work / "tests").mkdir(parents=True)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, SWIFT_MODULECACHE_PATH=str(work / "modules"),
               CLANG_MODULE_CACHE_PATH=str(work / "modules"))
    base = ["Shared.swift", "APICreditLedger.swift", "APICreditWidget.swift"]
    for name in base + ["APICreditSync.swift", "APICreditPanel.swift", "tests/credit_check.py",
                        "Ticker.swift", "QuotaSummary.swift", "Widget.swift"]:
        shutil.copyfile(root / name, work / name)
    for pattern in ("Credit*.swift", "GrantTile*.swift"):
        for path in (root / "tests").glob(pattern):
            shutil.copyfile(path, work / "tests" / path.name)
    compiler = ["xcrun", "swiftc", "-j", "3", "-parse-as-library", "-target",
                platform.machine() + "-apple-macos14.0"]
    subprocess.run(compiler + ["-application-extension", "-typecheck", *base,
                               "Ticker.swift", "QuotaSummary.swift", "Widget.swift"],
                   cwd=work, env=env, check=True)
    subprocess.run(compiler + ["-O", "-D", "OFFLINE_PREVIEW", *base,
                               *sorted((work / "tests").glob("GrantTile*.swift")), "-o", "tiles"],
                   cwd=work, env=env, check=True)
    for zone in ["Asia/Shanghai", "America/Los_Angeles"]:
        subprocess.run([work / "tiles", output, zone], cwd=work, env=dict(env, TZ=zone), check=True)
    if "--regression" in sys.argv:
        subprocess.run([sys.executable, "-B", "tests/credit_check.py"], cwd=work, env=env, check=True)
