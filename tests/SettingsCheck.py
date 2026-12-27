"""Check isolated SwiftUI settings with a fake model, no app or service entry points."""
from pathlib import Path
import ast
import hashlib
import os
import platform
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
out = root.parent / "设置复核预览"
out.mkdir(exist_ok=True)

# Only the two pure decision functions. No guard module imports, process lookups or signals.
tree = ast.parse((root/"guard/quota_guard.py").read_text())
funcs = [f for f in tree.body if isinstance(f, ast.FunctionDef) and f.name in ("weekly_quota", "observe")]
assert len(funcs) == 2
scope = {"THRESHOLD": 8, "hashlib": hashlib}
exec(compile(ast.Module(body=funcs, type_ignores=[]), "<fixture>", "exec"), scope)
for threshold in (1, 5, 8, 100):
    state, seen = {}, []
    def read(remaining, account="example", offset=0):
        now = 1800000000 + offset
        result = {"accountId": account, "rateLimits": {"primary": {
            "usedPercent": 100 - remaining, "resetsAt": now + 900, "windowDurationMins": 10080}}}
        scope["observe"](state, result, now, lambda: ["fixture"],
                         lambda batch: seen.append(batch) or [], lambda _: None, threshold)
    read(threshold)
    assert not seen and state["phase"] == "armed"
    read(threshold - 0.01)
    read(threshold - 0.5)
    assert seen == [["fixture"]]
    read(threshold - 0.5, "other")
    read(threshold - 0.5, offset=604800)
    assert len(seen) == 3
print("4 synthetic thresholds passed equality, below, repeat, account and reset checks", flush=True)

with tempfile.TemporaryDirectory(dir=out) as temp:
    work = Path(temp)
    env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
               CLANG_MODULE_CACHE_PATH=str(work/"cache"), SWIFT_MODULECACHE_PATH=str(work/"cache"))
    protection = (root/"Protection.swift").read_text()
    shared = (root/"Shared.swift").read_text()
    definitions = "import SwiftUI\n" + protection[protection.index("struct GuardSettings:"):protection.index("struct GuardReport:")]
    definitions += shared[shared.index("func refreshIntervalText("):shared.index("func pct(")]
    titles = re.findall(r'static let title = "[^"]+"', protection)
    assert len(titles) == 2
    definitions += "enum Protection {\n#if LOCAL_BUILD\n" + titles[0] + "\n#else\n" + titles[1] + "\n#endif\n}\n"
    (work/"Definitions.swift").write_text(definitions)
    panel = (root/"ProtectionPanel.swift").read_text()
    (work/"ProtectionPanel.swift").write_text(panel)
    tests = sorted((root/"tests").glob("Settings*.swift"))
    for test in tests:
        (work/test.name).write_bytes(test.read_bytes())
    cmd = ["xcrun", "swiftc", "-parse-as-library", "-target", platform.machine()+"-apple-macos14.0",
           "Definitions.swift", "ProtectionPanel.swift", *[p.name for p in tests]]
    for name, flags in [("full", []), ("local", ["-D", "LOCAL_BUILD"])]:
        (work/"ProtectionPanel.swift").write_text(panel)
        subprocess.run(cmd + flags + ["-typecheck"], cwd=work, env=env, check=True)
        # Bind to the real @State and action closures in the offline copy only.
        key = "        VStack(alignment: .leading, spacing: 15) {"
        assert panel.count(key) == 1
        hook = "        let _ = SettingsPreview.hook($draft, save: save, reload: reload)\n"
        (work/"ProtectionPanel.swift").write_text(panel.replace(key, hook+key))
        subprocess.run(cmd + flags + ["-o", name], cwd=work, env=env, check=True)
        subprocess.run([work/name, out, name], cwd=work, env=env, check=True)
