"""Use synthetic stdio peers in a temporary HOME. The app and the user's actual logs are never opened."""
import os
from pathlib import Path
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
MAIN = r"""
import Foundation
import Darwin

let mode = CommandLine.arguments[1]
let task = UsageReadJob(timeout: mode == "timeout" || mode == "early_close" ? 0.65 : 5,
                        indexLimit: mode == "flood" ? 262144 : 8 * 1024 * 1024)
let data = Data(repeating: 120, count: mode == "empty" ? 0 : 2048000)
let ready = "ready-" + mode
if mode == "prior" { task.cancel() }
if mode.hasPrefix("cancel_") {
    DispatchQueue.global().async {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !FileManager.default.fileExists(atPath: ready) && ProcessInfo.processInfo.systemUptime < deadline {
            usleep(3000)
        }
        let request = ProcessInfo.processInfo.systemUptime
        task.cancel()
        precondition(ProcessInfo.processInfo.systemUptime - request < 0.1)
    }
}
do {
    let result = try task.read(previous: data)
    if mode == "duplex" {
        precondition(result == Data(repeating: 121, count: 2048000) + data)
    } else if mode == "boundary" {
        precondition(result == Data(repeating: 97, count: 8 * 1024 * 1024))
    } else if mode == "echo" { precondition(result == data) }
    else { precondition(mode == "empty" && result == Data("{}".utf8)) }
    print("ok")
} catch is CancellationError { print("cancelled") }
catch { print(error.localizedDescription) }
"""
STUB = r"""
import os
from pathlib import Path
import signal
import sys
import time

mode = Path("mode").read_text()
Path("pid-" + mode).write_text(str(os.getpid()))
signal.signal(signal.SIGTERM, signal.SIG_IGN)
print("synthetic-private-diagnostic", file=sys.stderr)
if mode == "duplex":
    sys.stdout.buffer.write(b"y" * 2048000)
    sys.stdout.buffer.flush()
if mode == "broken":
    sys.exit(3)
if mode not in ("cancel_write", "timeout"):
    received = sys.stdin.buffer.read()
if mode in ("early_close", "cancel_wait"):
    os.close(1)
if mode in ("timeout", "early_close", "cancel_read", "cancel_write", "cancel_wait"):
    Path("ready-" + mode).write_text("ready")
    time.sleep(3.0)
    os._exit(1)
if mode == "flood":
    sys.stdout.buffer.write(b"z" * 1_000_000)
elif mode == "boundary":
    sys.stdout.buffer.write(b"a" * (8 * 1024 * 1024))
elif mode == "fail":
    sys.stdout.buffer.write(b"{}")
    sys.exit(2)
elif mode == "empty":
    assert received == b""
    sys.stdout.buffer.write(b"{}")
else:
    sys.stdout.buffer.write(received)
"""


def run():
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
                   SWIFT_MODULECACHE_PATH=str(root/"modules"), CLANG_MODULE_CACHE_PATH=str(root/"modules"))
        (root / "main.swift").write_text(MAIN)
        (root / "token_history.py").write_text(STUB)
        binary = root / "index"
        subprocess.run(["xcrun", "swiftc", ROOT/"TokenHistory.swift", ROOT/"Quota.swift", ROOT/"Shared.swift",
                        root/"main.swift", "-o", binary], cwd=temp, env=env, check=True)
        cases = {"prior": "cancelled", "cancel_write": "cancelled", "cancel_read": "cancelled",
                 "cancel_wait": "cancelled", "timeout": "本机用量读取超时", "early_close": "本机用量读取超时",
                 "flood": "本机用量索引过大", "broken": "本机用量读取中断", "fail": "本机用量读取中断",
                 "duplex": "ok", "boundary": "ok", "echo": "ok", "empty": "ok"}
        for kind, expected in cases.items():
            (root / "mode").write_text(kind)
            start = time.monotonic()
            result = subprocess.run([binary, kind], cwd=temp, env=env, check=True, capture_output=True,
                                    timeout=7, text=True)
            elapsed = time.monotonic() - start
            assert result.stdout.strip() == expected and "synthetic-private" not in result.stderr, (kind, result)
            pid = root / ("pid-" + kind)
            if kind == "prior":
                assert not pid.exists()
            else:
                try:
                    os.kill(int(pid.read_text()), 0)
                except ProcessLookupError:
                    pass
                else:
                    raise AssertionError("test helper still running after " + kind)
            if kind.startswith("cancel_") or kind in ("timeout", "early_close"):
                assert elapsed < 2.4, (kind, elapsed)
            print("index", kind, "ok", f"{elapsed:.2f}s")
        print(len(cases), "usage reader subprocess checks passed")


if __name__ == "__main__":
    run()
