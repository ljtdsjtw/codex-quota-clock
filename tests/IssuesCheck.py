"""Exercise history UI with in-memory sources in a disposable, offline Swift build."""
import os
from pathlib import Path
import platform
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
out = root.parent / "历史状态预览"
out.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=out) as tmp:
    work = Path(tmp)
    env = dict(os.environ, HOME=tmp, CODEX_HOME=tmp, TZ="Asia/Shanghai",
               CLANG_MODULE_CACHE_PATH=str(work/"cache"), SWIFT_MODULECACHE_PATH=str(work/"cache"))
    app = [p for p in sorted(root.glob("*.swift")) if p.name not in {"App.swift", "Widget.swift", "APICreditWidget.swift"}]
    tests = [root/"tests"/name for name in ("DailyTests.swift", "AccountTests.swift")]
    tests += sorted((root/"tests").glob("Issues*.swift"))
    for p in app + tests:
        src = p.read_text()
        if p.name == "Panel.swift":
            assert src.count("var onAC = Power.onAC") == 1
            src = src.replace("var onAC = Power.onAC", "var onAC = false")
        if p.name == "TokenHistoryPanel.swift":
            assert src.count("        let request = key\n") == 1 and "showCurve(chat.id)" in src
            # Capture only the two local Button actions in this temporary copy.
            # SwiftUI need not back a Button with a public AppKit subview.
            for anchor in ('Button(busy ? "读取中…" : issues.localAction)', 'Button(issues.localAction)'):
                assert src.count(anchor) == 1
                src = src.replace(anchor, anchor.replace("Button(", "IssuesPreview.button("))
        (work / p.name).write_text(src)
    cmd = ["xcrun", "swiftc", "-j", "4", "-parse-as-library", "-target",
           platform.machine() + "-apple-macos14.0", "-D", "OFFLINE_PREVIEW"]
    subprocess.run(cmd + [p.name for p in app + tests] + ["-o", "issues"], check=True, env=env, cwd=work)
    subprocess.run([work/"issues", out], check=True, env=env, cwd=work)
