"""End-to-end synthetic test of an app close/reopen with a busy and an idle local history."""
import argparse
import datetime as dt
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
MAIN = r"""
import Foundation
import Darwin
signal(SIGPIPE, SIG_IGN)

let args = CommandLine.arguments
let n = Int(args[1])!, warmCount = Int(args[2])!
let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"]!)
let id = args[3], file = root.appendingPathComponent("sessions/rollout-test-" + id + ".jsonl")
precondition(root.lastPathComponent == "fixture" && FileManager.default.fileExists(atPath: file.path))
let names = root.appendingPathComponent("session_index.jsonl")
let lock = NSLock()
var calls = 0
var outbound = 0
var inbound = 0
var clock = Date(timeIntervalSince1970: 1800500000)
let hooks = HistorySources(local: { job, previous in
    precondition(!Thread.isMainThread)
    let data = try job.read(previous: previous)
    lock.withLock { calls += 1; outbound += previous.count; inbound += data.count }
    return data
}, account: { _ in fatalError("fixture must stay local") }, login: { fatalError("unexpected auth lookup") },
   date: { lock.withLock { clock } })
let store = TokenHistoryStore(sources: hooks)
func visit(_ expected: Int, refresh: Bool = false) -> Double {
    let start = ProcessInfo.processInfo.systemUptime
    if refresh { store.refresh() } else { store.open() }
    while store.busy && ProcessInfo.processInfo.systemUptime - start < 30 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    }
    guard !store.busy && store.problem == nil, let history = store.history else {
        fatalError(store.problem ?? "timed out")
    }
    precondition(history.chats.count == expected && history.issues.isEmpty)
    return (ProcessInfo.processInfo.systemUptime - start) * 1000
}
func title(_ value: String) throws {
    let row = try JSONSerialization.data(withJSONObject: ["thread_name":value, "id":id])
    try (row + Data([10])).write(to: names, options: .atomic)
}
try title("first")
let cold = visit(n)
store.close()
precondition(store.history?.names[id] == "first")
var times = [Double]()
for _ in 0..<warmCount {
    times.append(visit(n))
    store.close()
}
let reopens = lock.withLock { calls - 1 }
let volume = lock.withLock { (outbound, inbound) }
let median = times.sorted()[times.count / 2]
print("chats", n, "cold ms", String(format:"%.2f", cold), "visits", warmCount, "reopen jobs", reopens,
      "median ms", String(format:"%.2f", median), "sent", volume.0, "received", volume.1)
try title("new name")
_ = visit(n)
precondition(store.history?.names[id] == "new name")
store.close()
let changed = try Data(contentsOf: root.appendingPathComponent("append"))
let handle = try FileHandle(forWritingTo: file)
try handle.seekToEnd()
try handle.write(contentsOf: changed)
try handle.close()
_ = visit(n)
precondition(store.history?.chats.first(where: { $0.id == id })?.total == 24)
store.close()
let before = lock.withLock { calls }
try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("archived_sessions/" + file.lastPathComponent))
_ = visit(n)
precondition(lock.withLock { calls == before + 1 })
_ = visit(n, refresh: true)
precondition(lock.withLock { calls == before + 2 })
store.close()
try FileManager.default.removeItem(at: root.appendingPathComponent("archived_sessions/" + file.lastPathComponent))
_ = visit(n-1)
store.close()
precondition(store.history?.names[id] == nil)
print("rename, append, archive, manual refresh, deletion passed")
if args[4] == "require" {
    precondition(reopens == 0)
    let last = lock.withLock { calls }
    for t in [59, 119, 179, 239, 299, 300, 301, 250] {
        lock.withLock { clock = Date(timeIntervalSince1970: Double(1800500000 + t)) }
        _ = visit(n-1)
        store.close()
        let expected = t == 250 ? 2 : (t >= 300 ? 1 : 0)
        precondition(lock.withLock { calls == last + expected })
    }
    print("five-minute expiry, repeated visits and clock rollback passed")
}
"""


def sample(at, kind, payload):
    iso = dt.datetime.fromtimestamp(at, dt.timezone.utc).isoformat()
    return json.dumps(dict(timestamp=iso, type=kind, payload=payload), separators=(",", ":")).encode() + b"\n"


def counter(total, last, stamp):
    return sample(stamp, "event_msg", dict(type="token_count", info={
        "total_token_usage": {"total_tokens": total}, "last_token_usage": {"total_tokens": last}}))


def run(count, repeats, required):
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp)
        root = folder / "fixture"
        root.mkdir()
        (root / "sessions").mkdir()
        (root / "archived_sessions").mkdir()
        start = 1800000000
        for i in range(count):
            key = str(uuid.UUID(int=i+1))
            record = sample(start, "session_meta", dict(id=key)) + counter(17, 17, start + i)
            (root / "sessions" / f"rollout-test-{key}.jsonl").write_bytes(record)
        (root / "append").write_bytes(counter(24, 7, start + count + 60))
        shutil.copyfile(ROOT / "token_history.py", folder / "token_history.py")
        (folder/"main.swift").write_text(MAIN)
        env = dict(os.environ, HOME=temp, CODEX_HOME=str(root), TZ="Asia/Shanghai", PYTHONDONTWRITEBYTECODE="1")
        env.setdefault("SWIFT_MODULECACHE_PATH", str(folder/"modules"))
        env.setdefault("CLANG_MODULE_CACHE_PATH", str(folder/"modules"))
        binary = folder / "verify"
        subprocess.run(["xcrun", "swiftc", "-O", ROOT/"Quota.swift", ROOT/"TokenHistory.swift", ROOT/"Shared.swift",
                       folder/"main.swift", "-o", binary], env=env, cwd=temp, check=True)
        subprocess.run([binary, str(count), str(repeats), key, "require" if required else "observe"],
                       env=env, cwd=temp, timeout=110, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--count", type=int, default=250)
    parser.add_argument("--repeats", type=int, default=5)
    parser.add_argument("--require-reuse", action="store_true")
    args = parser.parse_args()
    assert 0 < args.count <= 20000 and 0 < args.repeats <= 50
    run(args.count, args.repeats, args.require_reuse)
