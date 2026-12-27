#!/usr/bin/env python3
"""Offline regression tests for connection handling. Never starts the actual Codex executable."""
import os
from pathlib import Path
import subprocess
import tempfile
import time

MAIN = r"""
import Foundation
signal(SIGPIPE, SIG_IGN)
let tool = CommandLine.arguments[1]
let reader = Reader(executable: tool, timeout: 1.2)
if tool.contains("peer.account_") {
    let task = ReadCancellation()
    if tool.hasSuffix("_init") || tool.hasSuffix("_cancel") {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.55) { task.cancel() }
    }
    do {
        let data = try Reader.accountTokenHistory(task, executable: tool, timeout: 3.0)
        print("daily", data.summary.lifetimeTokens ?? -1, data.dailyUsageBuckets?.first?.tokens ?? -1)
    } catch is CancellationError {
        print("cancelled")
    } catch {
        print("error", error.localizedDescription)
    }
    exit(0)
}
for index in 0..<Int(CommandLine.arguments[2])! {
    if tool.hasSuffix(".keyring") || tool.hasSuffix(".mixed") {
        try Data(String([22,95,13][index]).utf8).write(to:URL(fileURLWithPath:"profile"))
        if tool.hasSuffix(".mixed") && index == 1 { reader.close() }
    }
    do {
        let snapshot = try reader.read()
        print("ok", Int(snapshot.week?.usedPercent ?? -1))
    } catch {
        print("error", error.localizedDescription)
    }
}
reader.close()
"""

# Expected stdout prefixes and number of child launches. No replay on server errors or timeout.
cases = {
    "normal": (["ok 22"] * 3, 1),
    "keyring": (["ok 22", "ok 95", "ok 13"], 3),
    "mixed": (["ok 22", "ok 95", "ok 95"], 2),
    "account_usage": (["daily 1234 17"], 1),
    "account_empty": (["daily -1 17"], 1),
    "account_cancel": (["cancelled"], 1),
    "account_init": (["cancelled"], 1),
    "account_switched": (["error 登录信息已更新"], 1),
    "noise": (["ok 22"] * 2, 1),
    "ended": (["ok 22"] * 3, 2),
    "rpc_rejected": (["ok 22", "error", "ok 22"], 2),
    "bad_payload": (["error", "ok 22"], 2),
    "change_auth": (["ok 76", "ok 76"], 2),
    "preserve_times": (["ok 76", "ok 76"], 2),
    "unstable_auth": (["error 登录信息已更新"], 2),
    "busy": (["error Codex 正忙", "ok 22"], 2),
    "oversize": (["error 额度数据格式异常", "ok 22"], 2),
    "stall_init": (["error"], 1),
    "stall_read": (["error", "ok 22"], 2),
    "hang_noise": (["error", "ok 22"], 2),
}


def exists(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def run(folder):
    source = Path(__file__).resolve().parents[1]
    (folder / "main.swift").write_text(MAIN)
    subprocess.run(["xcrun", "swiftc", *(source / x for x in ("Shared.swift", "Quota.swift", "TokenHistory.swift")),
                    folder / "main.swift", "-o", folder / "client"], check=True)
    for kind, (prefixes, expected_launches) in cases.items():
        # The synthetic credential file is never read. Test both presence
        # and absence explicitly, independent of case order.
        auth = folder / "auth.json"
        if kind == "keyring":
            auth.unlink(missing_ok=True)
        else:
            auth.write_bytes(b"old!")
        fixture = folder / ("peer." + kind)
        fixture.write_bytes(Path(__file__).with_name("reader_peer.py").read_bytes())
        fixture.chmod(0o700)
        start = time.monotonic()
        output = subprocess.run([folder / "client", fixture, str(len(prefixes))], text=True, timeout=7,
                                capture_output=True, cwd=folder,
                                env={"HOME": str(folder), "CODEX_HOME": str(folder),
                                     "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"})
        duration = time.monotonic() - start
        events = (folder / ("events." + kind)).read_text().splitlines()
        pids = [int(e[4:]) for e in events if e.startswith("pid ")]
        lines = output.stdout.splitlines()
        assert not output.returncode, (kind, output.stderr[:200])
        assert len(prefixes) == len(lines), (kind, lines)
        assert all(line.startswith(want) for line, want in zip(lines, prefixes)), (kind, lines)
        assert "sensitive" not in output.stdout, kind
        assert len(pids) == expected_launches, (kind, events)
        if kind in ("keyring", "normal", "mixed"):
            assert events.count("account/rateLimits/read") == len(prefixes), (kind, events)
        assert duration < 3.5, (kind, "request exceeded deadline", duration)
        if kind == "account_cancel":
            assert events[-1] == "account/usage/read", events
        if kind in ("account_init", "account_cancel"):
            assert duration < 2.0, (kind, duration)
        until = time.monotonic() + 1.5
        while any(map(exists, pids)) and time.monotonic() < until:
            time.sleep(0.02)
        assert not any(map(exists, pids)), (kind, "orphan child", pids)
        print(f"OK {kind} ({duration:.2f}s)")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="quota-reader-") as test_directory:
        run(Path(test_directory))
