"""Reproducible cache-hit checks. All records are generated under a temporary home."""
import json
import random
import unittest
from unittest.mock import patch

import test_history_integrity as fixtures
from cache_replay import records
from test_token_history import BASE, CHAT, event, history


def part(inputs, cached):
    return dict(input=inputs, cached=cached)


def sample(i, inputs, cached, total, *, turn="a", direct=True, response=None, output=1):
    body = dict(input_tokens=inputs, output_tokens=output, total_tokens=inputs+output)
    if cached is not None:
        body["cached_input_tokens"] = cached
    fields = dict(turn_id=turn, response_id=response or f"r{i}")
    if direct:
        return fixtures.row(BASE+i, i, "token_usage_record", thread_id=CHAT, usage=body,
                            thread_token_usage=dict(total_tokens=total), **fields)
    return fixtures.row(BASE+i, i, "event_msg", type="token_count", info=dict(
        last_token_usage=body, total_token_usage=dict(total_tokens=total)), **fields)


def summary(snapshot):
    return snapshot["files"][snapshot["chosen"][CHAT]]["inputCache"]


class InputCache(fixtures.Check):
    def test_weighted_at_all_three_scopes(self):
        self.a.write_bytes(fixtures.meta() + sample(1, 60000, 45000, 60001)
                           + sample(2, 19000, 18000, 79002, turn="b")
                           + sample(3, 1000, 1000, 80003, turn="b", direct=False))
        data = self.scan(80003)
        self.assertEqual(summary(data), dict(total=part(80000, 64000),
                         turn=part(20000, 19000), latest=part(1000, 1000)))
        with patch.object(history, "open_log", side_effect=AssertionError("reread")):
            warm = history.scan(self.home, data)
        self.assertEqual(warm["read"], 0)
        self.assertEqual(summary(warm), summary(data))

    def test_repeated_snapshot_and_dual_writes(self):
        for direct in (True, False):
            self.a.write_bytes(fixtures.meta() + sample(1, 1000, 800, 1001, direct=direct, response="one"))
            old = self.scan(1001)
            with self.a.open("ab") as out:
                out.write(sample(2, 1000, 800, 1001, direct=not direct, response="one"))
                out.write(sample(3, 1000, 800, 1001, direct=False, response="one"))
                out.write(sample(4, 1000, 800, 1001, direct=True, response="one"))
            same = self.scan(1001, old)
            self.assertEqual(summary(same), summary(old))
            self.assertEqual(summary(same)["total"], part(1000, 800))

    def test_incomplete_record_only_affects_its_scopes(self):
        for cached in (None, -1, True, 10.5, 101, "80"):
            self.a.write_bytes(fixtures.meta() + sample(1, 100, cached, 101))
            old = self.scan(101)
            self.assertEqual(summary(old), dict(total=None, turn=None, latest=None))
            with self.a.open("ab") as stream:
                stream.write(sample(2, 100, 0, 202))
            now = self.scan(202, old)
            self.assertEqual(summary(now), dict(total=None, turn=None, latest=part(100, 0)))
            with self.a.open("ab") as stream:
                stream.write(sample(3, 300, 150, 503, turn="b"))
            self.assertEqual(summary(self.scan(503, now)), dict(
                total=None, turn=part(300, 150), latest=part(300, 150)))

    def test_delayed_views_after_stale_snapshot(self):
        for gap in (1, 2, 3, 9):
            for delay in (0.001, 0.058, 1.25, 3.5):
                for reverse in (False, True):
                    events = records(gap, delay, reverse)
                    self.a.write_bytes(b"".join(events[:-1]))
                    first = self.scan(81350)
                    with self.a.open("ab") as stream:
                        stream.write(events[-1])
                    state = self.scan(81350, first)
                    self.assertEqual(summary(state), dict(total=part(80000,64000),
                                     turn=part(20000,19000), latest=part(1000,1000)))

    def test_similar_but_independent_delayed_requests(self):
        for reason in ("different-turn", "named", "different-parts", "different-step", "missing-step"):
            for reverse in (False, True):
                with self.subTest(reason=reason, reverse=reverse):
                    self.a.write_bytes(b"".join(records(reverse=reverse, variant=reason)))
                    self.scan(82400)

    def test_zero_input_and_new_empty_turn(self):
        self.a.write_bytes(fixtures.meta() + sample(1, 0, 0, 1))
        old = self.scan(1)
        self.assertEqual(summary(old)["total"], part(0, 0))
        with self.a.open("ab") as out:
            out.write(sample(2, 1000, 333, 1002))
            out.write(event(BASE+3, "turn_context", {"turn_id": "new"}))
        state = self.scan(1002, old)
        self.assertEqual(summary(state), dict(total=part(1000,333), turn=part(0,0), latest=part(1000,333)))
        self.assertEqual(state["files"][state["chosen"][CHAT]]["turnTokens"], 0)

    def test_snapshot_delta_not_claimed_as_full_input(self):
        self.a.write_bytes(fixtures.meta() + sample(1, 50, 10, 51)
                           + event(BASE+2, "event_msg", dict(type="token_count", info=dict(
                               total_token_usage=dict(total_tokens=77)))))
        self.assertEqual(summary(self.scan(77)), dict(total=None, turn=None, latest=None))

    def test_bad_components_do_not_corrupt_total(self):
        for new in (dict(input_tokens=102), dict(output_tokens=2), dict(input_tokens=True),
                    dict(output_tokens=False), dict(input_tokens=-1)):
            data = json.loads(sample(1, 100, 50, 101))
            data["payload"]["usage"].update(new)
            self.a.write_bytes(fixtures.meta() + json.dumps(data).encode() + b"\n")
            self.assertEqual(summary(self.scan(101))["total"], None)

    def test_reordered_nested_type_and_chunk_boundaries(self):
        for padding in (0, history.MAX_LINE-180, history.MAX_LINE, history.MAX_LINE*3):
            for direct in (False, True):
                item = json.loads(sample(1, 80, 64, 100, direct=direct, output=20))
                body = {"detail": {"type":"compacted"}, "extra": "x"*padding, **item.pop("payload")}
                line = json.dumps(dict(payload=body, **item)).encode() + b"\n"
                self.a.write_bytes(fixtures.meta() + line[:-10])
                before = self.scan(0)
                with self.a.open("ab") as out:
                    out.write(line[-10:])
                    out.write(event(BASE+3, "response_item", dict(type="message", text=line.decode())))
                self.assertEqual(summary(self.scan(100, before))["total"], part(80,64))

    def test_reopen_after_partial_or_stale_index(self):
        self.a.write_bytes(fixtures.meta() + sample(1, 100, 40, 101))
        for mode in ("old", "missing", "invalid"):
            index = self.scan(101)
            if mode == "old":
                index["version"] = 3
                summary(index)["total"] = part(50, 50)
            elif mode == "missing":
                del summary(index)["total"]
            else:
                summary(index)["turn"] = part(2, 3)
            self.assertEqual(summary(self.scan(101,index))["total"], part(100,40))

    def test_fork_does_not_inherit_parent_cache(self):
        self.a.write_bytes(fixtures.meta(subagent_history_start_ordinal=2)
                           + sample(1, 9000, 8999, 9001)
                           + sample(2, 10, 1, 9012, turn="b"))
        self.assertEqual(summary(self.scan(11))["total"], part(10, 1))

    def test_append_multiple_turns_and_duplicate_requests(self):
        rng = random.Random(70046)
        prefix, total, inputs, cached = fixtures.meta(), 0, 0, 0
        self.a.write_bytes(prefix)
        state = self.scan(0)
        for turn in range(25):
            turn_input, turn_hits = 0, 0
            with self.a.open("ab") as out:
                for j in range(10):
                    i = 1 + 2*(turn*10+j)
                    n = rng.randrange(1, 100000)
                    hits = rng.randrange(n+1)
                    inputs += n
                    cached += hits
                    turn_input += n
                    turn_hits += hits
                    total += n+1
                    for k in range(2):
                        out.write(sample(i+k, n, hits, total, turn=str(turn), response=str(i),
                                         direct=bool((j+k)%2)))
            frozen = json.dumps(state, sort_keys=True)
            resumed = history.scan(self.home, state)
            self.assertEqual(frozen, json.dumps(state, sort_keys=True))
            state = self.scan(total, state)
            self.assertEqual(resumed["files"], state["files"])
            self.assertEqual(summary(state), dict(total=part(inputs, cached),
                             turn=part(turn_input, turn_hits), latest=part(n,hits)))


class Rollbacks(fixtures.Check):
    def test_retained_prefix_and_selected_version_only(self):
        child = fixtures.path(self.home, fixtures.SECOND)
        prefix = fixtures.meta() + sample(1,100,40,101)
        self.a.write_bytes(prefix + sample(2,9000,9000,9102))
        child.write_bytes(fixtures.meta(2,CHAT,len(prefix)) + sample(3,300,160,402,turn="child"))
        with fixtures.sqlite3.connect(self.home / "state_8.sqlite") as db:
            db.execute("create table threads(id text primary key, rollout_path text)")
            db.execute("insert into threads values(?,?)",(CHAT,str(child)))
        db.close()
        state = self.scan(402)
        self.assertEqual(summary(state), dict(total=part(400,200), turn=part(300,160), latest=part(300,160)))
        with child.open("ab") as out:
            out.write(sample(4,50,20,453,turn="child"))
        self.assertEqual(summary(self.scan(453,state))["total"], part(450,220))


if __name__ == "__main__":
    unittest.main(verbosity=2)
