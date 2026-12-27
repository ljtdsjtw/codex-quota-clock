"""Type-check the widget and run only the isolated synthetic timeline and tile fixtures."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
output = root.parent / "周组件预览"
output.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=output) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, SWIFT_MODULECACHE_PATH=str(work / "modules"),
               CLANG_MODULE_CACHE_PATH=str(work / "modules"))
    base = ["Widget.swift", "Shared.swift", "QuotaSummary.swift", "Ticker.swift"]
    extension = base + ["APICreditLedger.swift", "APICreditWidget.swift"]
    for name in extension:
        shutil.copyfile(root / name, work / name)
    tests = sorted((root / "tests").glob("Widget*.swift"))
    for path in tests:
        shutil.copyfile(path, work / path.name)
    compiler = ["xcrun", "swiftc", "-j", "3", "-parse-as-library", "-target",
                platform.machine() + "-apple-macos14.0"]
    subprocess.run(compiler + ["-application-extension", "-typecheck", *extension],
                   cwd=work, env=env, check=True)
    subprocess.run(compiler + ["-D", "OFFLINE_PREVIEW", *base, *[p.name for p in tests], "-o", "tiles"],
                   cwd=work, env=env, check=True)
    for zone in ["Asia/Shanghai", "America/Los_Angeles"]:
        subprocess.run([work / "tiles", output, zone], cwd=work, env=dict(env, TZ=zone), check=True)
