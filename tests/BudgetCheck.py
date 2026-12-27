"""Compile one snapshot of the budget and its dependencies, with no app entry point."""
import os
from pathlib import Path
import platform
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
out = root.parent / "每周预算预览"
out.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=out) as tmp:
    work = Path(tmp)
    env = dict(os.environ, HOME=tmp, CODEX_HOME=tmp, TZ="Asia/Shanghai",
               CLANG_MODULE_CACHE_PATH=str(work/"cache"), SWIFT_MODULECACHE_PATH=str(work/"cache"))
    app = [p for p in sorted(root.glob("*.swift")) if p.name not in {"App.swift", "Widget.swift", "APICreditWidget.swift"}]
    tests = [root/"tests/BudgetTests.swift", *sorted((root/"tests").glob("BudgetInteraction*.swift"))]
    for p in app + tests:
        (work / p.name).write_bytes(p.read_bytes())
    cmd = ["xcrun", "swiftc", "-j", "4", "-parse-as-library", "-target",
           platform.machine() + "-apple-macos14.0", "-D", "OFFLINE_PREVIEW"]
    subprocess.run(cmd + [p.name for p in app + tests] + ["-o", "budget"], check=True, env=env, cwd=work)
    subprocess.run([work/"budget", out], check=True, env=env, cwd=work)
