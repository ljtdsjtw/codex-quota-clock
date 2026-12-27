"""Only generated histories. No login, process control, network or user files."""
import datetime as dt
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from test_token_history import BASE, CHAT, event, history, usage

SECOND = "00000000-0000-4000-9000-000000000002"
THIRD = "00000000-0000-4000-9000-000000000003"
OTHER = "00000000-0000-4000-9000-000000000099"


def tokens(amount, output=1):
    return dict(input_tokens=amount-output, output_tokens=output, cached_input_tokens=0,
                reasoning_output_tokens=0, cache_write_input_tokens=0, total_tokens=amount)


def row(at, seq, name, **payload):
    line = json.loads(event(at, name, payload))
    if seq is not None:
        line["ordinal"] = seq
    return json.dumps(line, separators=(",", ":")).encode() + b"\n"


def request(at, seq, amount, total, turn="turn", ref="r"):
    return row(at, seq, "token_usage_record", thread_id=CHAT, turn_id=turn,
               response_id=ref, usage=tokens(amount), thread_token_usage=tokens(total))


def snapshot(at, seq, amount, total, turn="turn", output=1, **fields):
    return row(at, seq, "event_msg", type="token_count", turn_id=turn, info=dict(
        total_token_usage=tokens(total), last_token_usage=tokens(amount, output)), **fields)


def meta(n=0, parent=None, offset=0, account="account", **extra):
    if parent is not None:
        extra["history_base"] = dict(thread_id=parent, end_byte_offset=offset, end_ordinal_exclusive=n)
    return row(BASE + n, n, "session_meta", id=CHAT, history_mode="paginated",
               session_id=CHAT, creator_account_id=account, **extra)


def path(home, roll):
    prefix = home / "sessions" / "2026" / "12" / "11"
    prefix.mkdir(parents=True, exist_ok=True)
    extra = "_" + roll if roll != CHAT else ""
    return prefix / f"rollout-2026-12-11T09-10-11-{CHAT}{extra}.jsonl"


class Check(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.a = path(self.home, CHAT)

    def scan(self, expected, old=None, issue=None):
        result = history.scan(self.home, json.loads(json.dumps(old or {})))
        # Exercise the actual child-process encoding.
        json.dumps(result, ensure_ascii=False, allow_nan=False).encode("utf-8")
        if old:
            clean = history.scan(self.home, {})
            for key in ("chosen", "files", "issues", "segments"):
                self.assertEqual(result[key], clean[key], key)
        if expected is None:
            self.assertNotIn(CHAT, result["chosen"])
        else:
            chosen = result["files"][result["chosen"][CHAT]]
            self.assertEqual(chosen["total"], expected)
            self.assertEqual(sum(chosen["minutes"].values()), expected)
            self.assertEqual(sum(chosen["hours"].values()), expected)
        if issue is not None:
            self.assertIn(issue, result["issues"])
        else:
            self.assertEqual(result["issues"], [])
        return result


class Versions(Check):
    def setUp(self):
        super().setUp()
        self.b, self.c = path(self.home, SECOND), path(self.home, THIRD)
        self.db = sqlite3.connect(self.home / "state_7.sqlite")
        self.addCleanup(self.db.close)
        self.db.execute("create table threads(id text primary key, name text, title text, rollout_path text)")
        self.prefix = meta() + request(BASE+60, 1, 40, 40, ref="a")
        self.a.write_bytes(self.prefix + request(BASE+120, 2, 400, 440, ref="discard1"))
        self.mid = meta(2, CHAT, len(self.prefix)) + request(BASE+180, 3, 13, 53, ref="b")
        self.b.write_bytes(self.mid + request(BASE+240, 4, 20, 73, ref="discard2"))
        self.tail = meta(4, SECOND, len(self.mid)) + request(BASE+300, 5, 3, 56, ref="c")
        self.c.write_bytes(self.tail)
        self.choose(self.c)

    def choose(self, file):
        self.db.execute("insert or replace into threads values(?,null,'label',?)", (CHAT,str(file)))
        self.db.commit()

    def test_two_reverts_reopen_append_and_switch_head(self):
        cold = self.scan(56)
        key = cold["chosen"][CHAT]
        self.assertEqual(sorted(cold["files"][key]["minutes"].values()), [3,13,40])
        self.assertEqual(cold["segments"][key]["total"], 3)
        with patch.object(history, "open_log", side_effect=AssertionError("reread")):
            warm = history.scan(self.home, cold)
            self.assertEqual(warm["read"], 0)
        self.assertEqual(cold["files"], warm["files"])
        with self.c.open("ab") as stream:
            stream.write(request(BASE+360, 6, 11, 67, ref="d"))
        with patch.object(history, "read_prefixes", side_effect=AssertionError("prefix reread")):
            resumed = history.scan(self.home, json.loads(json.dumps(warm)))
        self.assertEqual(resumed["files"][key]["total"], 67)
        self.assertEqual(self.scan(67, warm)["files"], resumed["files"])
        self.choose(self.a)
        original = self.scan(440, resumed)
        self.choose(self.b)
        second = self.scan(73, original)
        self.choose(self.c)
        self.scan(67, second)

    def test_replay_and_prefix_replacement(self):
        self.c.write_bytes(self.tail + request(BASE+360, 6, 40, 96, ref="a"))
        old = self.scan(56)
        changed = meta() + request(BASE+60, 1, 21, 21, ref="a")
        self.assertEqual(len(self.prefix), len(changed))
        self.a.write_bytes(changed)
        self.scan(37, old)

    def test_compressed_decoded_bytes(self):
        try:
            from compression import zstd
        except ImportError:
            self.skipTest("Python zstd unavailable")
        current = self.scan(56)
        for file in (self.a, self.b, self.c):
            file.with_suffix(".jsonl.zst").write_bytes(zstd.compress(file.read_bytes()))
            file.unlink()
            current = self.scan(56, current)

    def test_missing_and_wrong_cutoff_recovery(self):
        ok = self.scan(56)
        self.b.unlink()
        incomplete = self.scan(3, ok, history.CHAIN_PROBLEM)
        self.b.write_bytes(self.mid)
        self.scan(56, incomplete)
        for cutoff in (0, 1, len(self.mid)-1, len(self.mid)+1, len(self.mid)+800):
            self.c.write_bytes(meta(4, SECOND, cutoff) + self.tail.split(b"\n", 1)[1])
            self.scan(3, ok, history.CHAIN_PROBLEM)

    def test_inconsistent_ordinal_wrong_thread_cycle_account_duplicate(self):
        good = self.scan(56)
        tail = self.mid.split(b"\n",1)[1]
        for changed in [
            self.mid.replace(b'"ordinal":3', b'"ordinal":5'),
            self.mid.replace(CHAT.encode(), OTHER.encode(), 1),
            meta(2, THIRD, len(self.tail)) + tail,
            meta(2, CHAT, len(self.prefix), account="another") + tail,
            meta(2, CHAT, len(self.prefix), forked_from_id=OTHER) + tail,
        ]:
            self.b.write_bytes(changed)
            self.c.write_bytes(meta(4,SECOND,len(changed)) + self.tail.split(b"\n",1)[1])
            self.scan(3, good, history.CHAIN_PROBLEM)
        self.b.write_bytes(self.mid)
        self.c.write_bytes(self.tail)
        (self.home / "archived_sessions").mkdir()
        duplicate = self.home / "archived_sessions" / self.b.name
        duplicate.write_bytes(self.mid)
        self.scan(3, good, history.CHAIN_PROBLEM)

    def test_unknown_head_and_recovery(self):
        old = self.scan(56)
        self.db.execute("delete from threads")
        self.db.commit()
        unknown = self.scan(None, old, history.UNKNOWN_VERSION)
        self.choose(self.c)
        valid = self.scan(56, unknown)
        self.choose(self.c.with_name("missing.jsonl"))
        self.scan(None, valid, history.UNKNOWN_VERSION)

    def test_active_version_no_longer_on_disk(self):
        old = self.scan(56)
        self.c.unlink()
        self.b.unlink()
        self.scan(None, old, history.UNKNOWN_VERSION)

    def test_title_priority(self):
        index = self.home / "session_index.jsonl"
        index.write_text("".join(json.dumps(dict(id=CHAT,thread_name=t))+"\n" for t in ("old","new")))
        renamed = self.scan(56)
        self.assertEqual(renamed["names"][CHAT], "new")
        self.db.execute("update threads set name='explicit'")
        self.db.commit()
        updated = self.scan(56, renamed)
        self.assertEqual(updated["names"][CHAT], "explicit")


class Mirror(Check):
    def test_drift_either_order_with_or_without_ordinals(self):
        for seq in [None,1]:
            following = None if seq is None else 2
            for direction in [True,False]:
                one = request(BASE+60, seq if direction else following, 37, 537)
                two = snapshot(BASE+60.002, following if direction else seq, 37, 437)
                first, second = (one,two) if direction else (two,one)
                self.a.write_bytes(meta() + first)
                old = self.scan(37)
                self.a.write_bytes(meta() + first + second)
                self.scan(37, old)

    def test_no_merge_different_turn_ordinal_time_or_components(self):
        first = meta() + request(BASE+60,1,37,537)
        for second in [snapshot(BASE+60.002,2,37,437,turn="different"),
                       snapshot(BASE+60.002,3,37,437),
                       snapshot(BASE+60.030,2,37,437),
                       snapshot(BASE+60.002,2,37,437,output=2),
                       snapshot(BASE+60.002,2,37,437,response_id="other"),
                       request(BASE+60.001,2,37,574,ref="independent"),
                       request(BASE+60.001,2,37,537,ref="independent")]:
            self.a.write_bytes(first + second)
            self.scan(74)

    def test_repeated_pairs_replayed_response_and_later_snapshot(self):
        first = meta() + request(BASE+60,1,37,537) + snapshot(BASE+60.002,2,37,437)
        second = request(BASE+120,3,37,574,ref="another") + snapshot(BASE+120.002,4,37,474)
        self.a.write_bytes(first + second + request(BASE+180,5,37,537) + snapshot(BASE+240,6,37,474))
        old = self.scan(74)
        with self.a.open("ab") as stream:
            stream.write(snapshot(BASE+300,7,37,511))
        self.scan(111, old)


class Damage(Check):
    def test_wrong_dates_and_invalid_utf8_do_not_hide_healthy_minutes(self):
        for broken in [
            usage(-1,22,5),
            row(-1, 100, "turn_context", turn_id="future"),
            b'{"type":"event_msg",\xff}\n',
            row(BASE, 80, "turn_context", turn_id="\udddd"),
        ]:
            self.a.write_bytes(meta() + snapshot(BASE+60,1,17,17) + broken)
            old = self.scan(17, issue=history.ROW_PROBLEM)
            with self.a.open("ab") as stream:
                stream.write(snapshot(BASE+180,3,23,45))
            self.scan(40, old, history.ROW_PROBLEM)

    def test_missing_amount_cannot_jump_over_bad_time(self):
        self.a.write_bytes(meta() + usage(BASE+60,17,17) + usage(-1,22,5)
                           + usage(BASE+180,45,None) + usage(BASE+240,48,None))
        self.scan(20, issue=history.ROW_PROBLEM)

    def test_bad_surrogate_in_rename_and_metadata(self):
        index = self.home / "session_index.jsonl"
        index.write_bytes(json.dumps(dict(id=CHAT, thread_name="before\ud800after")).encode() + b"\n")
        self.a.write_bytes(row(BASE, 0, "session_meta", id="\ud800") + usage(BASE+60,5,5))
        result = self.scan(5, issue=history.ROW_PROBLEM)
        self.assertEqual(result["names"][CHAT], "before\ufffdafter")
        index.write_text(json.dumps(dict(id=CHAT, thread_name="fixed")) + "\n")
        self.a.write_bytes(meta() + usage(BASE+60,5,5))
        new = self.scan(5, result)
        self.assertEqual(new["names"][CHAT], "fixed")

    def test_inaccessible_subfolder_reported_optional_absence_ignored(self):
        self.a.write_bytes(meta() + usage(BASE+60,5,5))
        old = self.scan(5)
        walk = history.os.walk
        def fail(directory, *, onerror):
            if directory.name == "sessions":
                onerror(PermissionError(13, "unreadable", str(directory / "bad")))
            return walk(directory, onerror=onerror)
        with patch.object(history.os, "walk", fail):
            new = self.scan(5, old, history.FOLDER_PROBLEM)
        self.scan(5, new)

    def test_fifo_title_index_and_invalid_database_name(self):
        self.a.write_bytes(meta() + usage(BASE+60,5,5))
        (self.home / "state_².sqlite").write_bytes(b"ignored")
        history.os.mkfifo(self.home / "session_index.jsonl")
        self.scan(5, issue=history.INDEX_PROBLEM)

    def test_zero_and_unrelated_log_lines(self):
        self.a.write_bytes(meta() + usage(BASE,0,0) + row(BASE,1,"response_item",type="message")
                           + row(BASE+2,2,"event_msg",type="token_count",info=None))
        self.scan(0)


if __name__ == "__main__":
    unittest.main()
