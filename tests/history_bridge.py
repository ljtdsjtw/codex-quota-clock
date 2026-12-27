"""Exercise the shipping Python -> Swift index contract without opening the app."""
import json
import os
import sqlite3
from pathlib import Path
import subprocess
import sys
import tempfile

from test_token_history import CHAT, BASE, event, usage
from test_input_cache import sample
from test_history_integrity import SECOND, THIRD, meta as page, path, request, snapshot

ROOT = Path(__file__).resolve().parents[1]
SWIFT = """
import Foundation

@main
struct VerifyHistory {
    static func main() throws {
        let index = try LocalTokenHistory(data: FileHandle.standardInput.readDataToEndOfFile())
        let expected = Int64(CommandLine.arguments[1])!
        let rows = Int(CommandLine.arguments[3])!
        precondition(index.chats.count == rows)
        precondition(index.chats.reduce(0) { $0 + $1.total } == expected)
        precondition(index.issues.isEmpty == (CommandLine.arguments[4] == "clean"))
        precondition(index.minutes.values.reduce(0, +) == expected)
        precondition(index.hours.values.reduce(0, +) == expected)
        if CommandLine.arguments.count == 6 {
            let row = index.chats[0]
            let actual = [row.chatInput, row.turnInput, row.requestInput].map {
                $0.map { item in "\\(item.input)/\\(item.cached)/\\(item.uncached)/\\(item.percentage)" } ?? "-"
            }.joined(separator: ",")
            precondition(actual == CommandLine.arguments[5], "unexpected cache totals")
        }
        let selected = index.chats.first?.id
        precondition(index.sourcesChanged(selected: selected, checkAll: true) == (CommandLine.arguments[2] == "changed"))
    }
}
"""


def run():
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="Asia/Shanghai",
                   SWIFT_MODULECACHE_PATH=str(root/"modules"), CLANG_MODULE_CACHE_PATH=str(root/"modules"))
        src = root / "Verify.swift"
        src.write_text(SWIFT)
        binary = root / "verify"
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "TokenHistory.swift", "Quota.swift",
                        "Shared.swift", str(src), "-o", str(binary)], cwd=ROOT, env=env, check=True)

        def scan(previous=b"{}"):
            return subprocess.run([sys.executable, "-I", "-B", str(ROOT / "token_history.py")],
                                  env=env, input=previous, check=True, stdout=subprocess.PIPE).stdout

        def verify(data, amount, changed=False, rows=1, partial=False, cache=None):
            subprocess.run([str(binary), str(amount), "changed" if changed else "clean", str(rows),
                            "partial" if partial else "clean"] + ([cache] if cache else []),
                           env=env, input=data, check=True)

        file = root / "sessions" / ("rollout-demo-" + CHAT + ".jsonl")
        file.parent.mkdir()
        meta = event(BASE, "session_meta", {"id": CHAT, "timestamp": "2026-01-01T00:00:00Z"})
        file.write_bytes(meta + usage(BASE + 1, 100, 10))
        initial = scan()
        verify(initial, 10)
        stamp = file.stat()
        file.write_bytes(meta + usage(BASE + 1, 120, 30))
        os.utime(file, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        verify(initial, 10, True)
        rebuilt = scan(initial)
        verify(rebuilt, 30)
        with file.open("ab") as f:
            f.write(usage(BASE + 65, 135, 15))
        verify(rebuilt, 30, True)
        updated = scan(rebuilt)
        verify(updated, 45)
        legacy = json.loads(updated)
        for entry in legacy["files"].values():
            entry.pop("ctime")
        verify(json.dumps(legacy).encode(), 45)
        # A title edit can be in a write-ahead log while the chat file,
        # the state file and their parent conversation directories are intact.
        conn = sqlite3.connect(root / "state_7.sqlite")
        try:
            mode = conn.execute("PRAGMA journal_mode=WAL").fetchone()[0]
            assert mode == "wal"
            conn.execute("CREATE TABLE threads(id TEXT, title TEXT, rollout_path TEXT)")
            conn.execute("INSERT INTO threads VALUES (?,?,?)", (CHAT, "before", str(file)))
            conn.commit()
            verify(updated, 45, True)
            titled = scan(updated)
            assert json.loads(titled)["names"][CHAT] == "before"
            verify(titled, 45)
            conn.execute("UPDATE threads SET title = 'after'")
            conn.commit()
            verify(titled, 45, True)
            renamed = scan(titled)
            assert json.loads(renamed)["names"][CHAT] == "after"
            verify(renamed, 45)
        finally:
            conn.close()
        verify(renamed, 45, True)
        refreshed = scan(renamed)
        verify(refreshed, 45)
        print("12 Swift bridge checks passed with SQLite write-ahead logging")

        file.write_bytes(meta + sample(1, 60000, 45000, 60001)
                         + sample(2, 19000, 18000, 79002, turn="b")
                         + sample(3, 1000, 1000, 80003, turn="b", direct=False))
        exact = "80000/64000/16000/80%,20000/19000/1000/95%,1000/1000/0/100%"
        snapshot1 = scan()
        verify(snapshot1, 80003, cache=exact)
        verify(scan(snapshot1), 80003, cache=exact)
        with file.open("ab") as out:
            out.write(sample(4, 50, None, 80054, turn="c"))
        snapshot2 = scan(snapshot1)
        verify(snapshot2, 80054, cache="-,-,-")
        with file.open("ab") as out:
            out.write(sample(5, 12, 0, 80067, turn="d"))
        verify(scan(snapshot2), 80067, cache="-,12/0/12/0%,12/0/12/0%")
        print("4 input cache bridge checks passed including unavailable counts and a real zero")

        pages = root / "pages"
        a, b, c = [path(pages, key) for key in (CHAT, SECOND, THIRD)]
        env["CODEX_HOME"] = str(pages)
        first = page() + request(BASE+60, 1, 40, 40, ref="first")
        second = page(2, CHAT, len(first)) + request(BASE+120, 3, 13, 53, ref="second")
        third = page(4, SECOND, len(second)) + request(BASE+180, 5, 3, 56, ref="third")
        a.write_bytes(first + request(BASE+61, 2, 200, 240, ref="removed"))
        b.write_bytes(second)
        c.write_bytes(third)
        db = sqlite3.connect(pages / "state_7.sqlite")
        try:
            db.execute("create table threads(id text primary key, title text, rollout_path text)")
            db.execute("insert into threads values(?,'sample',?)", (CHAT,str(c)))
            db.commit()
            cold = scan()
            verify(cold, 56)
            warm = scan(cold)
            verify(warm, 56)
            with c.open("ab") as stream:
                stream.write(request(BASE+240, 6, 37, 593, ref="fourth"))
            verify(warm, 56, True)
            update = scan(warm)
            verify(update, 93)
            with c.open("ab") as stream:
                stream.write(snapshot(BASE+240.002, 7, 37, 493))
            mirror = scan(update)
            verify(mirror, 93)
            with c.open("ab") as stream:
                stream.write(usage(-1,496,3) + snapshot(BASE+300, 9, 10, 506))
            damage = scan(mirror)
            verify(damage, 103, partial=True)
            db.execute("delete from threads")
            db.commit()
            missing = scan(damage)
            verify(missing, 0, rows=0, partial=True)
            db.execute("insert into threads values(?,'restored',?)", (CHAT,str(c)))
            db.commit()
            c.write_bytes(third)
            b.unlink()
            suffix = scan(missing)
            verify(suffix, 3, partial=True)
            b.write_bytes(second)
            verify(scan(suffix), 56)
        finally:
            db.close()
        print("9 Swift checks passed for reverted versions, drift, missing sources and restored indexes")


if __name__ == "__main__":
    run()
