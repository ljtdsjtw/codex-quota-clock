"""Exercise SwiftUI interaction closures on offscreen copies. No UserDefaults or event injection."""
from pathlib import Path
import os
import platform
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
output = root.parent / "周曲线交互预览"
output.mkdir(exist_ok=True)

def inject(name, source):
    def once(old, new):
        nonlocal source
        assert source.count(old) == 1, (name, old)
        source = source.replace(old, new)
    if name == "History.swift":
        source, n = re.subn(r'@AppStorage\("[^"]+"\) private var ', '@State private var ', source)
        assert n == 3
        once("let measured = CGMutablePath()", "Inspect.traces += 1\n        let measured = CGMutablePath()")
        once("let valueFont = Font.system", "Inspect.paints += 1\n        let valueFont = Font.system")
        once('Text("本周累计已用")', 'let _ = Inspect.styles({ self.style = $0 }, { self.connectGaps.toggle() }, { self.showSamples.toggle() })\n                Text("本周累计已用")')
    elif name == 'WeekRange.swift':
        once('var totals = [0]', 'Inspect.ranges += 1\n        var totals = [0]')
    elif name == "WeekInspector.swift":
        def handler(marker):
            return source.split(marker, 1)[1].split('\n                    }', 1)[0]
        tap = handler('.onTapGesture { point in').replace("focused = true", "")
        hover = handler('.onContinuousHover { phase in')
        def key(name):
            return source.split('.onKeyPress(.' + name + ') { ', 1)[1].split(";", 1)[0]
        once('VStack(alignment: .leading, spacing: 3)', '''
            let _ = Inspect.bind(selected, tap: { point in ''' + tap + '''
            }, hover: { phase in ''' + hover + '''
            }, step: { ''' + key("rightArrow") + ''' }, back: { ''' + key("leftArrow") + ''' },
               first: { ''' + key("home") + ''' }, last: { ''' + key("end") + ''' },
               clear: { clearPin() }, pinned: { (pinned, highlighted) })
            VStack(alignment: .leading, spacing: 3)''')
    return source

with tempfile.TemporaryDirectory(dir=output) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
               CLANG_MODULE_CACHE_PATH=str(work / "modules"), SWIFT_MODULECACHE_PATH=str(work / "modules"))
    app = sorted(p for p in root.glob("*.swift") if p.name not in {"App.swift", "Widget.swift", "APICreditWidget.swift"})
    tests = [root / "tests" / f"{name}Tests.swift" for name in ("Inspect", "Chart", "Range")]
    sources = {p.name: p.read_text() for p in app + tests}
    for name, content in sources.items():
        (work / name).write_text(content)
    subprocess.run(["xcrun", "swiftc", "-typecheck", "-parse-as-library", "-target",
                    platform.machine() + "-apple-macos14.0", *[p.name for p in app]],
                   cwd=work, env=env, check=True)
    for name in ("History.swift", "WeekInspector.swift", "WeekRange.swift"):
        (work / name).write_text(inject(name, sources[name]))
    cmd = ["xcrun", "swiftc", "-j", "4", "-O", "-parse-as-library", "-D", "OFFLINE_PREVIEW",
           *[p.name for p in app + tests], "-o", "inspect"]
    subprocess.run(cmd, cwd=work, env=env, check=True)
    subprocess.run([work / "inspect", output], cwd=work, env=env, check=True)
