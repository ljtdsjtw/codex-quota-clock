"""Exercise placement with synthetic visible frames, never restore or save real window preferences."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
output = root.parent / "桌面金额卡预览"
output.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=output) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
               CLANG_MODULE_CACHE_PATH=str(work/"modules"), SWIFT_MODULECACHE_PATH=str(work/"modules"))
    app = sorted(p for p in root.glob("*.swift") if p.name not in {"Widget.swift", "APICreditWidget.swift"})
    test = sorted((root / "tests").glob("Desktop*.swift")) + [root/"tests/MotionTests.swift"]
    for source in app + test:
        shutil.copyfile(source, work / source.name)
    cmd = ["xcrun", "swiftc", "-j", "3", "-parse-as-library", "-target",
           platform.machine() + "-apple-macos14.0", *[source.name for source in app]]
    subprocess.run(cmd + ["-typecheck"], cwd=work, env=env, check=True)
    subprocess.run(cmd + ["-D", "OFFLINE_PREVIEW", *[source.name for source in test],
                          "-o", "desktop"], cwd=work, env=env, check=True)
    subprocess.run([work/"desktop", output], cwd=work, env=env, check=True)
