"""Only simulated charges, isolated storage and offline UI. No app startup."""
from pathlib import Path
import os
import subprocess
import tempfile
import sys

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT.parent / ("赠额连接预览" if "--link" in sys.argv else "赠额预览")
OUTPUT.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=OUTPUT) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
               SWIFT_MODULECACHE_PATH=str(work/"modules"), CLANG_MODULE_CACHE_PATH=str(work/"modules"))
    sources = ["Shared.swift", "APICreditLedger.swift", "APICreditSync.swift", "tests/CreditCostsTests.swift"]
    if "--probe" in sys.argv:
        main = work / "Probe.swift"
        main.write_text('@main enum Probe { static func main() async { _ = await CreditCostsTests.run() } }')
        sources.append(str(main))
    else:
        sources.extend(["APICreditPanel.swift", "APICreditWidget.swift", "tests/CreditStoreTests.swift",
                        "tests/CreditPreview.swift"])
    binary = work / "tests"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-D", "OFFLINE_PREVIEW", "-D", "LOCAL_BUILD",
                    *sources, "-o", binary], cwd=ROOT, env=env, check=True)
    subprocess.run([binary, OUTPUT], cwd=work, env=env, check=True)
    if "--probe" not in sys.argv:
        # The release widget and the application are separate compilation targets.
        common = ["xcrun", "swiftc", "-parse-as-library", "Shared.swift", "APICreditLedger.swift"]
        subprocess.run([*common, "-typecheck", "-application-extension", "APICreditWidget.swift"],
                       cwd=ROOT, env=env, check=True)
        subprocess.run([*common, "-typecheck", "APICreditSync.swift", "APICreditPanel.swift"],
                       cwd=ROOT, env=env, check=True)
        subprocess.run([*common, "tests/CreditBalanceTests.swift", "-o", work/"original"],
                       cwd=ROOT, env=env, check=True)
        subprocess.run([work/"original"], cwd=work, env=env, check=True)
        print("App and extension typechecks, original credit checks passed")
