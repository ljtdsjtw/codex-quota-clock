"""Replay two cumulative series from a synthetic, three-request conversation."""
import argparse
import datetime as dt
from fractions import Fraction
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
THREAD = "00000000-0000-4000-9000-000000000001"
TRIAL = ((60000, 45000, 1000), (19000, 18000, 300), (1000, 1000, 50))


def usage(key):
    inputs, hits, outputs = key
    return dict(input_tokens=inputs, cached_input_tokens=hits, output_tokens=outputs,
                reasoning_output_tokens=0, cache_write_input_tokens=0, total_tokens=inputs+outputs)


def cumulative(indices):
    return usage(tuple(map(sum, zip(*(TRIAL[i] for i in indices)))))


def line(seq, kind, payload, seconds):
    stamp = dt.datetime.fromtimestamp(1797000000 + seconds, dt.timezone.utc).isoformat()
    item = dict(timestamp=stamp, ordinal=seq, type=kind, payload=payload)
    return json.dumps(item, separators=(",", ":")).encode() + b"\n"


def records(gap=3, delay=3, reverse=False, variant=""):
    """The second snapshot repeats the first one. The direct series still advances."""
    def direct(i, seq, when):
        return line(seq, "token_usage_record", dict(
            thread_id=THREAD, turn_id="first" if i == 0 else "second", response_id=f"answer-{i}",
            usage=usage(TRIAL[i]), thread_token_usage=cumulative(range(i+1))), when)

    def snapshot(i, seq, when):
        totals = cumulative([0] if i == 0 else [0,2])
        last = usage(TRIAL[i])
        payload = dict(type="token_count", turn_id="first" if i == 0 else "second",
                       info=dict(last_token_usage=last, total_token_usage=totals))
        if i == 2:
            if variant == "different-turn":
                payload["turn_id"] = "other"
            if variant == "named":
                payload["response_id"] = "independent"
            if variant == "different-parts":
                last["cached_input_tokens"] -= 1
                totals["cached_input_tokens"] -= 1
            if variant == "different-step":
                totals["cached_input_tokens"] -= 1
            if variant == "missing-step":
                del totals["cached_input_tokens"]
        return line(seq, "event_msg", payload, when)

    events = [
        line(0, "session_meta", {"id": THREAD}, 0),
        direct(0, 1, 1), snapshot(0, 2, 1.001),
        direct(1, 3, 2), snapshot(0, 4, 2.001),
    ]
    a, b = (snapshot, direct) if reverse else (direct, snapshot)
    events.append(a(2, 5, 3))
    for i in range(1, gap):
        events.append(line(5+i, "response_item", {"type": "message"}, 3))
    events.append(b(2, 5+gap, 3+delay))
    return events


def replay(module, baseline=False):
    with tempfile.TemporaryDirectory() as temp:
        home = Path(temp)
        file = home / "sessions" / f"rollout-example-{THREAD}.jsonl"
        file.parent.mkdir()
        env = dict(os.environ, HOME=temp, CODEX_HOME=temp, TZ="UTC")

        def run(old=b"{}"):
            encoded = subprocess.check_output([sys.executable, "-IB", str(module)],
                                              env=env, cwd=temp, input=old)
            index = json.loads(encoded)
            row = index["files"][index["chosen"][THREAD]]
            if index["issues"] or sum(row["minutes"].values()) != row["total"]:
                raise ValueError("inconsistent minute buckets")
            return row, encoded, index["read"]

        for label, gap, delay in (("adjacent", 1, 0.001), ("delayed", 3, 3.0)):
            events = records(gap=gap, delay=delay)
            file.write_bytes(b"".join(events[:-1]))
            _, previous, _ = run()
            with file.open("ab") as stream:
                stream.write(events[-1])
            row, saved, _ = run(previous)
            clean, _, _ = run()
            warm, _, opened = run(saved)
            if clean != row or warm != row or opened != 0:
                raise ValueError("full, incremental and repeated scans disagree")
            total = cumulative(range(3))
            print(f"{label:<10} tokens={row['total']} expected={total['total_tokens']} unchanged_reads={opened}")
            if baseline:
                continue
            if row["total"] != total["total_tokens"]:
                raise ValueError("duplicate or missing response")
            for key, ids in (("total", (0,1,2)), ("turn", (1,2)), ("latest", (2,))):
                expected = cumulative(ids)
                inputs, hits = expected["input_tokens"], expected["cached_input_tokens"]
                if row["inputCache"][key] != dict(input=inputs, cached=hits):
                    raise ValueError(f"incorrect counts for {key}")
                print(f"  {key:<7} input={inputs} cached={hits} uncached={inputs-hits} hit={100*float(Fraction(hits,inputs)):g}%")
        mean = sum(Fraction(hit, n) for n,hit,_ in TRIAL) / len(TRIAL)
        print(f"Unweighted average of request rates: {100*float(mean):.3f}%")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", action="store_true", help="report only the pre-cache total")
    parser.add_argument("--module", type=Path, default=ROOT / "token_history.py",
                        help="path to a local copy of the history reader to execute")
    args = parser.parse_args()
    replay(args.module.resolve(strict=True), args.baseline)
