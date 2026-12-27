import datetime as dt
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import token_history as history

CHAT = "00000000-0000-4000-9000-000000000001"
BASE = 1800000000


def event(at, kind, payload):
    stamp = dt.datetime.fromtimestamp(at, dt.timezone.utc).isoformat()
    return json.dumps({"timestamp": stamp, "type": kind, "payload": payload}, separators=(",", ":")).encode() + b"\n"


def usage(at, total, last, reset=None):
    info = {"total_token_usage": {"total_tokens": total}, "last_token_usage": {"total_tokens": last}}
    rate = {"limit_id": "codex", "secondary": {"resets_at": reset, "window_minutes": 10080, "used_percent": 34}}
    return event(at, "event_msg", {"type": "token_count", "info": info, "rate_limits": rate if reset else None})


class IndexTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        folder = self.home / "sessions"
        folder.mkdir()
        self.file = folder / ("rollout-test-" + CHAT + ".jsonl")
        self.meta = event(BASE, "session_meta", {"id": CHAT, "timestamp": dt.datetime.fromtimestamp(BASE, dt.timezone.utc).isoformat(),
                                                  "forked_from_id": "parent"})
        self.file.write_bytes(self.meta)

    def row(self, index):
        return index["files"][index["chosen"][CHAT]]

    def test_incremental_turns_partial_lines_and_reset(self):
        at = BASE + 100
        first = usage(at, 1_050, 50, at + 100)
        mid = usage(at + 7200, 1_075, 25, at + 604800)
        self.file.write_bytes(self.meta + event(at, "event_msg", {"type": "task_started", "turn_id": CHAT})
                              + first + first + mid[:32])
        initial = history.scan(self.home, {})
        self.assertEqual(self.row(initial)["total"], 50)
        self.assertEqual(history.scan(self.home, initial)["read"], 0)
        with self.file.open("ab") as f:
            f.write(mid[32:] + event(at + 7201, "turn_context", {"turn_id": "00000000-0000-4000-9000-000000000002"})
                    + usage(at + 7202, 10, 10))
        latest = history.scan(self.home, initial)
        rec = self.row(latest)
        self.assertEqual((rec["total"], rec["turnTokens"], rec["latest"]), (85, 10, 10))
        self.assertEqual(sorted(rec["hours"].values()), [35, 50])
        self.assertEqual(len(rec["weeks"]), 2)
        self.assertEqual(latest["files"], history.scan(self.home, {})["files"])

    def test_minute_boundaries_and_upgrade_from_hourly_cache(self):
        hour = int(history.hour_start(BASE + 7200))
        self.file.write_bytes(self.meta + usage(hour + 0.5, 100, 100) + usage(hour + 59.999, 107, 7))
        first = history.scan(self.home, {})
        self.assertEqual(self.row(first)["minutes"], {str(hour): 107})
        del self.row(first)["minutes"]  # An hourly-only cursor cannot supply earlier minute totals.
        rebuilt = history.scan(self.home, first)
        self.assertEqual(self.row(rebuilt)["minutes"], {str(hour): 107})
        with self.file.open("ab") as f:
            f.write(usage(hour + 60, 118, 11) + usage(hour + 61, 118, 11) + usage(hour + 3600, 131, 13))
        row = self.row(history.scan(self.home, rebuilt))
        self.assertEqual(row["minutes"], {str(hour): 107, str(hour + 60): 11, str(hour + 3600): 13})
        self.assertEqual(sum(row["minutes"].values()), sum(row["hours"].values()))

    def test_replacement_and_duplicate_archived_copy(self):
        self.file.write_bytes(self.meta + usage(BASE + 90, 1020, 20))
        before = history.scan(self.home, {})
        self.file.write_bytes(self.meta + usage(BASE + 90, 1040, 40) + usage(BASE + 95, 1060, 20))
        after = history.scan(self.home, before)
        self.assertEqual(self.row(after)["total"], 60)
        archive = self.home / "archived_sessions"
        archive.mkdir()
        shutil.copyfile(self.file, archive / self.file.name)
        self.assertEqual(len(history.scan(self.home, after)["chosen"]), 1)
        self.file.unlink()
        moved = history.scan(self.home, after)
        self.assertEqual(self.row(moved)["total"], 60)

    def test_subagent_inherits_a_counter_before_its_first_request(self):
        def v7(seconds):
            return str(uuid.UUID(int=((seconds * 1000) << 80) | (7 << 76) | (2 << 62)))
        parent_turn, child, child_turn = v7(BASE - 100), v7(BASE), v7(BASE + 1)
        metadata = event(BASE, "session_meta", {"id": child, "session_id": CHAT})
        replay = usage(BASE, 1050, 50)
        self.file.write_bytes(metadata + event(BASE, "turn_context", {"turn_id": parent_turn}) + replay
                              + event(BASE + 1, "event_msg", {"type": "task_started", "turn_id": child_turn})
                              + replay + usage(BASE + 3, 1075, 25))
        index = history.scan(self.home, {})
        row = index["files"][index["chosen"][child]]
        self.assertEqual((row["total"], row["turnTokens"], row["latest"]), (25, 25, 25))
        self.assertEqual(sum(row["minutes"].values()), 25)

    def test_archived_zstd_and_partial_corruption(self):
        exe = shutil.which("zstd")
        if not exe:
            self.skipTest("requires zstd to create a fixture")
        raw = self.meta + usage(BASE + 2, 140, 14)
        target = self.file.with_suffix(".jsonl.zst")
        target.write_bytes(subprocess.run([exe, "-qc"], input=raw, stdout=subprocess.PIPE, check=True).stdout)
        self.file.unlink()
        scan = history.scan(self.home, {})
        self.assertEqual(self.row(scan)["total"], 14)
        target.write_bytes(b"bad archive")
        self.assertTrue(history.scan(self.home, scan)["issues"])

    def test_same_size_rewrite_restored_mtime(self):
        self.file.write_bytes(self.meta + usage(BASE + 1, 110, 10))
        stat = self.file.stat()
        old = history.scan(self.home, {})
        self.file.write_bytes(self.meta + usage(BASE + 1, 125, 25))
        os.utime(self.file, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        self.assertEqual(self.file.stat().st_size, stat.st_size)
        self.assertEqual(self.row(history.scan(self.home, old))["total"], 25)

    def test_append_after_prefix_rewrite(self):
        pad = event(BASE, "response_item", {"text": "x" * 4096})
        self.file.write_bytes(self.meta + usage(BASE + 1, 110, 10) + pad)
        old = history.scan(self.home, {})
        self.file.write_bytes(self.meta + usage(BASE + 1, 125, 25) + pad + usage(BASE + 2, 135, 10))
        self.assertEqual(self.row(history.scan(self.home, old))["total"], 35)

    def test_schema_and_prior_immutability(self):
        self.file.write_bytes(self.meta + usage(BASE + 1, 100, 20))
        old = history.scan(self.home, {})
        with self.file.open("ab") as f:
            f.write(usage(BASE + 2, 109, 9))
        new = history.scan(self.home, old)
        self.assertEqual(self.row(old)["total"], 20)
        self.row(new)["total"] = 1234
        new["version"] = -1
        self.assertEqual(self.row(history.scan(self.home, new))["total"], 29)

    def test_inherited_ordinal_and_foreign_thread(self):
        child = "00000000-0000-4000-9000-000000000002"
        def ordinal(row, n):
            return b'{"ordinal":%d,' % n + row[1:]
        meta = event(BASE, "session_meta", {"id": child, "timestamp": "2026-01-01T00:00:00Z",
                                           "parent_thread_id": CHAT, "subagent_history_start_ordinal": 8})
        self.file.write_bytes(meta + ordinal(usage(BASE, 110, 110, BASE + 600), 7)
                              + ordinal(usage(BASE + 1, 125, 15), 8)
                              + ordinal(usage(BASE + 1, 135, 10), 8))
        old = history.scan(self.home, {})
        rec = old["files"][old["chosen"][child]]
        self.assertEqual((rec["total"], rec["weeks"], rec["parent"]), (15, {}, CHAT))

    def test_usage_records_and_independent_tools(self):
        def request(owner, rid, count, total=None):
            data = {"thread_id": owner, "response_id": rid, "usage": {"total_tokens": count}}
            if total is not None:
                data["thread_token_usage"] = {"total_tokens": total}
            return event(BASE + 2, "token_usage_record", data)
        first = request(CHAT, "first", 12, 112)
        self.file.write_bytes(self.meta + request("parent", "copied", 500, 500) + first + first
                              + usage(BASE + 2, 112, 12, BASE + 400))
        old = history.scan(self.home, {})
        self.assertEqual(self.row(old)["total"], 12)
        with self.file.open("ab") as f:
            f.write(request(CHAT, "tool-a", 15) + request(CHAT, "tool-b", 15) + first)
        updated = history.scan(self.home, old)
        self.assertEqual(self.row(updated)["total"], 42)
        self.assertEqual(len(self.row(updated)["weeks"]), 1)
        self.assertEqual(updated["files"], history.scan(self.home, {})["files"])

    def test_large_valid_metadata_and_partial_tail(self):
        meta = event(BASE, "session_meta", {"id": CHAT, "timestamp": "2026-01-01T00:00:00Z",
                                           "instructions": "x" * 400000, "creator_account_id": "test"})
        counter = usage(BASE + 10, 10, 10).replace(b'"info":', b'"pad":"' + b'y' * 400000 + b'","info":')
        self.file.write_bytes(meta + counter[:-1])
        old = history.scan(self.home, {})
        self.assertTrue(self.row(old)["account"])
        self.assertEqual(self.row(old)["total"], 0)
        with self.file.open("ab") as f:
            f.write(b"\n")
        self.assertEqual(self.row(history.scan(self.home, old))["total"], 10)

    def test_malformed_values_do_not_poison_swift_index(self):
        self.file.write_bytes(self.meta + usage(BASE + 1, True, True) + usage(BASE + 2, 10**30, 10**30)
                              + usage(BASE + 3, 8, 8) + b'{"type":"event_msg","payload":null}\n')
        self.assertEqual(self.row(history.scan(self.home, {}))["total"], 8)

    def test_no_alias_when_active_and_archived_metadata_match(self):
        self.file.write_bytes(self.meta + usage(BASE + 1, 100, 12))
        other = self.home / "archived_sessions" / self.file.name
        other.parent.mkdir()
        shutil.copyfile(self.file, other)
        old = history.scan(self.home, {})
        self.assertEqual(old["chosen"][CHAT], str(self.file.relative_to(self.home)))
        self.file.unlink()
        new = history.scan(self.home, old)
        self.assertEqual(new["chosen"][CHAT], str(other.relative_to(self.home)))
        self.assertEqual(self.row(new)["total"], 12)

    def test_parent_discovered_after_legacy_child(self):
        child = "00000000-0000-4000-9000-000000000002"
        path = self.file.with_name("rollout-child-" + child + ".jsonl")
        start = event(BASE + 1, "turn_context", {"turn_id": CHAT})
        own = event(BASE + 5, "turn_context", {"turn_id": child})
        path.write_bytes(event(BASE, "session_meta", {"id": child, "parent_thread_id": CHAT}) +
                         start + usage(BASE + 2, 100, 100, BASE + 3600) + own + usage(BASE + 6, 120, 20))
        old = history.scan(self.home, {})
        self.file.write_bytes(event(BASE, "session_meta", {"id": CHAT, "creator_account_id": "A"}) +
                              start + usage(BASE + 1, 100, 100))
        updated = history.scan(self.home, old)
        record = updated["files"][updated["chosen"][child]]
        self.assertEqual((record["total"], record["turnTokens"], record["weeks"]), (20, 20, {}))
        self.assertTrue(record["account"])
        self.assertEqual(updated["files"], history.scan(self.home, {})["files"])
        self.assertEqual(history.scan(self.home, updated)["read"], 0)
        self.file.write_bytes(event(BASE, "session_meta", {"id": CHAT, "creator_account_id": "B"}) +
                              start + usage(BASE + 1, 100, 100))
        changed = history.scan(self.home, updated)
        self.assertNotEqual(record["account"], changed["files"][changed["chosen"][child]]["account"])

    def test_independent_threads_with_equal_token_counts(self):
        other = "00000000-0000-4000-9000-000000000002"
        for ident in (CHAT, other):
            path = self.file.with_name("rollout-test-" + ident + ".jsonl")
            path.write_bytes(event(BASE, "session_meta", {"id": ident}) +
                             event(BASE + 1, "turn_context", {"turn_id": CHAT}) + usage(BASE + 2, 15, 15))
        index = history.scan(self.home, {})
        self.assertEqual(sum(index["files"][key]["total"] for key in index["chosen"].values()), 30)

    def test_rollout_repeats_and_new_records_split_across_scans(self):
        payload = {"thread_id": CHAT, "response_id": "test-response", "usage": {"total_tokens": 18}}
        request = event(BASE + 14, "token_usage_record", payload)
        self.file.write_bytes(self.meta + usage(BASE + 3, 100, 10) + request)
        old = history.scan(self.home, {})
        self.assertEqual(self.row(old)["total"], 28)
        with self.file.open("ab") as out:
            out.write(request + usage(BASE + 16, 118, 18) + usage(BASE + 17, 118, 18, BASE + 480))
        current = history.scan(self.home, old)
        self.assertEqual(self.row(current)["total"], 28)
        self.assertEqual(len(self.row(current)["weeks"]), 1)
        self.assertEqual(current["files"], history.scan(self.home, {})["files"])

    def test_huge_incomplete_non_counter_then_valid_counter(self):
        self.file.write_bytes(self.meta + usage(BASE + 1, 20, 20) +
                              b'{"type":"response_item","payload":"' + b"x" * (6 * 1024 * 1024))
        old = history.scan(self.home, {})
        self.assertTrue(self.row(old)["skipping"])
        self.assertEqual(self.row(old)["offset"], self.file.stat().st_size)
        with self.file.open("ab") as f:
            f.write(usage(BASE + 2, 100, 80) + usage(BASE + 3, 130, 30))
        new = history.scan(self.home, old)
        self.assertEqual(self.row(new)["total"], 50)
        self.assertEqual(new["files"], history.scan(self.home, {})["files"])
        self.assertFalse(new["issues"])

    def test_oversized_counter_warning_survives_cache(self):
        large = usage(BASE, 10, 10).replace(b'"info":', b'"pad":"' + b'x' * history.MAX_EVENT + b'","info":')
        self.file.write_bytes(self.meta + large + usage(BASE + 1, 15, 5))
        first = history.scan(self.home, {})
        self.assertEqual(self.row(first)["total"], 5)
        self.assertTrue(first["issues"])
        self.assertEqual(first["issues"], history.scan(self.home, first)["issues"])

    def test_corrupt_cache_and_invalid_json_fragments(self):
        self.file.write_bytes(self.meta + b'{"type":"event_msg","payload":{}\n' +
                              b"[" * 2000 + b"]" * 2000 + b"\n" + usage(BASE, 30, 30))
        for old in (None, [], {"version": -1}, {"files": None}):
            self.assertEqual(self.row(history.scan(self.home, old))["total"], 30)
        old = history.scan(self.home, {})
        old["files"][old["chosen"][CHAT]] = {"minutes": {}}
        self.assertEqual(self.row(history.scan(self.home, old))["total"], 30)

    def test_rechunk_at_every_boundary(self):
        prefix = self.meta + usage(BASE + 1, 101, 1)
        suffix = usage(BASE + 2, 120, 19) + usage(BASE + 3, 121, 1)
        for cut in (0, 1, 3, 64, 100, len(suffix) // 2, len(suffix) - 1, len(suffix)):
            self.file.write_bytes(prefix + suffix[:cut])
            partial = history.scan(self.home, {})
            with self.file.open("ab") as f:
                f.write(suffix[cut:])
            index = history.scan(self.home, json.loads(json.dumps(partial)))
            self.assertEqual(self.row(index)["total"], 21)
            self.assertEqual(index["files"], history.scan(self.home, {})["files"])

    def test_reordered_event_and_tool_echo(self):
        record = json.loads(usage(BASE + 1, 101, 11))
        reordered = json.dumps({"payload": record["payload"], "timestamp": record["timestamp"],
                                "type": "event_msg"}).encode() + b"\n"
        echo = event(BASE + 2, "event_msg", {"type": "exec_command_end", "output": record})
        self.file.write_bytes(self.meta + reordered + echo)
        self.assertEqual(self.row(history.scan(self.home, {}))["total"], 11)

    def test_explicit_ordinal_supersedes_older_turn_clock(self):
        meta = event(BASE + 5, "session_meta", {"id": CHAT, "subagent_history_start_ordinal": 5})
        before = event(BASE, "turn_context", {"turn_id": "old"})
        self.file.write_bytes(meta + b'{"ordinal":4,' + before[1:] + b'{"ordinal":5,' + usage(BASE + 2, 25, 15)[1:])
        self.assertEqual(self.row(history.scan(self.home, {}))["total"], 15)

    def test_named_response_after_matching_token_counter(self):
        record = event(BASE + 2, "token_usage_record", {"response_id": "late", "thread_id": CHAT,
                       "usage": {"total_tokens": 11}, "thread_token_usage": {"total_tokens": 111}})
        self.file.write_bytes(self.meta + usage(BASE + 1, 111, 11) + record + record)
        self.assertEqual(self.row(history.scan(self.home, {}))["total"], 11)

    def test_plain_shadows_broken_archive_and_tracks_an_empty_restore(self):
        twin = self.file.with_name(self.file.name + ".zst")
        twin.write_bytes(b"bad frame")
        self.file.write_bytes(self.meta + usage(BASE + 1, 17, 17))
        data = history.scan(self.home, {})
        self.assertEqual(self.row(data)["total"], 17)
        self.assertEqual(data["read"], 1)
        self.assertEqual(data["issues"], [])
        self.assertEqual(len(data["files"]), 1)
        self.file.write_bytes(b"")
        second = history.scan(self.home, data)
        self.assertTrue(second["issues"])
        self.assertEqual(self.row(second)["total"], 0)
        self.file.write_bytes(b"not metadata\n")
        self.assertTrue(history.scan(self.home, second)["issues"])

    def test_discovery_handles_changes_after_directory_listing(self):
        twin = self.file.with_name(self.file.name + ".zst")
        twin.write_bytes(b"only inspected by stat")
        folder = str(twin.parent)
        failures = set()

        def paths(leaves):
            return [path for path, *_ in history.discover_logs(folder, leaves, failures)]
        self.assertEqual(paths([twin.name, self.file.name]), [self.file])
        self.assertEqual(paths([self.file.name, twin.name]), [self.file])
        self.assertEqual(paths([twin.name]), [self.file])  # restore finished
        self.file.unlink()
        self.assertEqual(paths([self.file.name]), [twin])  # compression finished
        self.assertEqual(paths([self.file.name, twin.name]), [twin])
        twin.unlink()
        self.assertEqual(paths([self.file.name]), [])
        self.assertEqual(failures, set())
        os.mkfifo(self.file)
        self.assertEqual(paths([self.file.name]), [])
        self.assertTrue(failures)

    def test_plain_beats_newer_sibling_until_removed(self):
        try:
            from compression.zstd import compress
        except ImportError:
            self.skipTest("requires Python 3.14 zstd fixture")
        twin = self.file.with_name(self.file.name + ".zst")
        twin.write_bytes(compress(self.meta + usage(BASE + 2, 40, 40)))
        self.file.unlink()
        packed = history.scan(self.home, {})
        self.assertEqual(self.row(packed)["total"], 40)
        self.file.write_bytes(self.meta + usage(BASE + 1, 17, 17))
        both = history.scan(self.home, packed)
        self.assertEqual(self.row(both)["total"], 17)
        self.assertEqual(len(both["files"]), 1)
        self.file.unlink()
        self.assertEqual(self.row(history.scan(self.home, both))["total"], 40)

    def test_compressed_copy_and_live_copy_resolve_to_one(self):
        exe = shutil.which("zstd")
        if not exe:
            self.skipTest("requires zstd to create a fixture")
        self.file.write_bytes(self.meta + usage(BASE + 2, 140, 14))
        target = self.home / "archived_sessions" / (self.file.name + ".zst")
        target.parent.mkdir()
        target.write_bytes(subprocess.run([exe, "-qc"], input=self.file.read_bytes()[:-1],
                                          stdout=subprocess.PIPE, check=True).stdout)
        old = history.scan(self.home, {})
        self.assertEqual(len(old["chosen"]), 1)
        self.assertEqual(old["chosen"][CHAT], str(self.file.relative_to(self.home)))
        self.file.unlink()
        moved = history.scan(self.home, old)
        self.assertEqual(self.row(moved)["total"], 14)
        self.assertEqual(moved["read"], 0)


if __name__ == "__main__":
    unittest.main()
