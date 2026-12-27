"""Build an isolated native preview. The weekly chart uses in-memory style values."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
out = root.parent / "图表辨识预览"
out.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=out) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
               SWIFT_MODULECACHE_PATH=str(work / "modules"), CLANG_MODULE_CACHE_PATH=str(work / "modules"))
    app = sorted(p for p in root.glob("*.swift") if p.name not in {"App.swift", "Widget.swift", "APICreditWidget.swift"})
    for source in app + [root / "tests/ContrastTests.swift"]:
        text = source.read_text()
        if source.name in {"QuotaSummary.swift", "History.swift", "TokenConsumptionCurve.swift"}:
            # NSAppearance alone doesn't set the read-only SwiftUI contrast environment offscreen.
            prop = r"@Environment(\.colorSchemeContrast) private var contrast"
            assert text.count(prop) == 1
            text = text.replace(prop, "private var contrast: ColorSchemeContrast { ContrastTests.level }")
        if source.name == "History.swift":
            text = text.replace(r"@Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate",
                                "private var differentiate: Bool { ContrastTests.noHue }")
            text = text.replace("showSamples = false", "showSamples = ContrastTests.noHue")
            text, n = re.subn(r'@AppStorage\("[^"]+"\) private var ', '@State private var ', text)
            assert n == 3
            text = text.replace("style = WeeklyChartStyle.line", "style = WeeklyChartStyle.difference")
        (work / source.name).write_text(text)
    exe = work / "contrast"
    subprocess.run(["xcrun", "swiftc", "-j", "4", "-parse-as-library", "-D", "OFFLINE_PREVIEW",
                    *[p.name for p in app], "ContrastTests.swift", "-o", exe], cwd=work, env=env, check=True)
    subprocess.run([exe, out], cwd=work, env=env, check=True)
