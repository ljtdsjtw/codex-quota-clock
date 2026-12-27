"""Build an offline copy and reuse the chart fixture and tests. Never open a real history store."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
output = root.parent / "查找对话预览"
output.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=output) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, SWIFT_MODULECACHE_PATH=str(work / "modules"),
               CLANG_MODULE_CACHE_PATH=str(work / "modules"))
    app = [p for p in root.glob("*.swift") if p.name not in {"App.swift", "Widget.swift", "APICreditWidget.swift"}]
    tests = [root / "tests" / name for name in ("CurveTests.swift", "CurvePreview.swift", "ConversationTests.swift")]
    for p in app + tests:
        source = p.read_text()
        if p.name == "CurvePreview.swift":
            source = source.replace("@main @MainActor", "@MainActor")
        if p.name == "TokenHistoryPanel.swift":
            key = "        let request = key\n"
            assert source.count(key) == 1
            source = source.replace(key, key + """        ConversationTests.bind(navigate: { _ = navigate($0) }, submit: { submit() })
""")
            source = source.replace("showCurve(chat.id)", "ConversationTests.opened = chat.id")
        (work / p.name).write_text(source)
    binary = work / "conversations"
    subprocess.run(["xcrun", "swiftc", "-O", "-j", "4", "-parse-as-library", "-D", "OFFLINE_PREVIEW",
                    *[p.name for p in app + tests], "-o", binary], check=True, env=env, cwd=work)
    for zone in ["Asia/Shanghai", "America/Los_Angeles"]:
        subprocess.run([binary, output, zone], env=dict(env, TZ=zone), cwd=work, check=True)
