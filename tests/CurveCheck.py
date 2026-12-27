"""Build the local chart fixtures in a temporary home and render offscreen."""
import os
from pathlib import Path
import subprocess
import shutil
import tempfile

root = Path(__file__).resolve().parents[1]
output = root.parent / "本机图表预览"
output.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=output) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, SWIFT_MODULECACHE_PATH=str(work / "modules"),
               CLANG_MODULE_CACHE_PATH=str(work / "modules"))
    sources = [p.name for p in root.glob("*.swift") if p.name != "App.swift"]
    sources += [str(p.relative_to(root)) for p in (root / "tests").glob("Curve*.swift")]
    # Use one immutable source snapshot while other components are being edited.
    sources = [str(shutil.copyfile(root / name, work / Path(name).name)) for name in sources]
    binary = work / "charts"
    subprocess.run(["xcrun", "swiftc", "-j", "3", "-D", "OFFLINE_PREVIEW", "-parse-as-library",
                    *sources, "-o", binary], check=True, env=env, cwd=root)
    for zone in ["Asia/Shanghai", "America/Los_Angeles"]:
        subprocess.run([binary, output, zone], env=dict(env, TZ=zone), cwd=work, check=True)
