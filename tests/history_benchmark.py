"""Median wall time, using generated rollouts only. No access to the user's home."""
import argparse
import datetime as dt
import importlib.util
import json
from pathlib import Path
from statistics import median
import tempfile
import time

CHAT = "00000000-0000-4000-9000-000000000001"


def load(path):
    spec = importlib.util.spec_from_file_location("index", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def row(kind, data, index=0):
    stamp = dt.datetime.fromtimestamp(1800000000 + index * 6, dt.timezone.utc).isoformat()
    return json.dumps(dict(timestamp=stamp, type=kind, payload=data),
                      separators=(",", ":")).encode() + b"\n"


def usage(i):
    return row("event_msg", dict(type="token_count", info={
        "total_token_usage": {"total_tokens": i}, "last_token_usage": {"total_tokens": 1}}), i)


def run(module, count, rounds):
    metrics = {}
    with tempfile.TemporaryDirectory() as d:
        home = Path(d)
        file = home / "sessions" / ("rollout-test-" + CHAT + ".jsonl")
        file.parent.mkdir()
        archive = home / "archived_sessions"
        archive.mkdir()
        padding = row("response_item", dict(type="message", text="x" * 1024))
        with file.open("wb") as out:
            out.write(row("session_meta", dict(id=CHAT, timestamp="2026-01-10T14:00:00Z")))
            for i in range(count):
                out.write(padding + usage(i + 1))
        print("rows", count * 2 + 1, "bytes", file.stat().st_size, "rounds", rounds)

        def measure(label, old):
            t = time.perf_counter_ns()
            index = module.scan(home, old)
            metrics.setdefault(label, []).append((time.perf_counter_ns() - t) / 1e6)
            entry = index["files"][index["chosen"][CHAT]]
            if entry["total"] != expected or sum(entry["minutes"].values()) != expected:
                raise AssertionError(label)
            return index

        expected = count
        for _ in range(rounds):
            previous = measure("full", {})
            previous = measure("unchanged", previous)
            expected += 1
            with file.open("ab") as stream:
                stream.write(usage(expected))
            previous = measure("append", previous)
            target = (archive if file.parent != archive else home / "sessions") / file.name
            file.rename(target)
            file = target
            previous = measure("rename", previous)
        with file.open("ab") as stream:
            stream.write(b'{"type":"response_item","payload":"' + b"x" * (12 * 1024 * 1024))
        previous = measure("open-tail", previous)
        for _ in range(rounds):
            with file.open("ab") as stream:
                stream.write(b"y" * 256)
            previous = measure("tail-append", previous)
        with file.open("ab") as stream:
            expected += 1
            stream.write(b'"}\n' + usage(expected))
        measure("tail-close", previous)
        for label, samples in metrics.items():
            print(label, "%.3f ms" % median(samples), "n =", len(samples))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--module", type=Path, default=Path(__file__).resolve().parents[1] / "token_history.py")
    parser.add_argument("--count", type=int, default=25000)
    parser.add_argument("--rounds", type=int, default=7)
    options = parser.parse_args()
    run(load(options.module), options.count, options.rounds)
