#!/usr/bin/python3 -I
"""JSONL peer for the reader tests. Only handles simulated, non-billable replies."""
import json
import os
from pathlib import Path
import signal
import sys
import time

work = Path(__file__).parent
scenario = Path(sys.argv[0]).name.split(".")[-1]
log = work / f"events.{scenario}"
week = dict(windowDurationMins=10080, usedPercent=22, resetsAt=1800302400)
short = dict(windowDurationMins=300, usedPercent=98, resetsAt=1800003000)
valid = dict(accountId="fixture", rateLimits=dict(limitId="codex", primary=short, secondary=week))
start = not log.exists()
if scenario in ("keyring","mixed"):
    cached = int((work / "profile").read_text())
    valid["accountId"] = f"fixture-{cached}"
    week["usedPercent"] = cached


def record(text):
    with log.open("a") as file:
        print(text, file=file)


def send(obj):
    print(json.dumps(obj), flush=True)


record("pid " + str(os.getpid()))
assert sys.argv[1:] == ["app-server"]
first = json.loads(sys.stdin.readline())
assert first["method"] == "initialize"
if scenario in ("stall_init", "account_init"):
    if scenario == "account_init": signal.signal(signal.SIGTERM, signal.SIG_IGN)
    time.sleep(4)
send({"id": first["id"], "result": {}})
assert json.loads(sys.stdin.readline())["method"] == "initialized"
for index, raw in enumerate(sys.stdin):
    q = json.loads(raw)
    request_id = q["id"]
    record(q["method"])
    if Path(sys.argv[0]).name == "report-peer":
        assert q["method"] == "account/rateLimits/read" and index == 0
        assert q["params"] == {"excludeResetCreditDetails": True}
        action = (work/"scenario").read_text()
        if action == "timeout":
            time.sleep(4)
        if action == "disconnected":
            sys.exit(0)
        if action in ("busy", "unavailable"):
            code = -32001 if action == "busy" else -32603
            send({"id":request_id,"error":{"code":code,"message":"do-not-print-test-field"}})
            continue
        week["resetsAt"] = time.time() + (8000 if action != "expired" else -5)
        short["resetsAt"] = time.time() + 200
        week["usedPercent"] = {"above":94,"equal":95,"below":97,"invalid":154}.get(action,30)
        valid["accountId"] = " " if action == "scope_unknown" else "do-not-print-test-field"
        if action == "missing":
            valid["rateLimits"]["secondary"] = None
        if action == "primary":
            valid["rateLimits"]["primary"] = week
            valid["rateLimits"]["secondary"] = short
        send({"id":request_id,"result":valid})
        continue
    if scenario.startswith("account_"):
        assert first["params"]["capabilities"]["experimentalApi"] is True
        assert q["method"] == "account/usage/read" and q["params"] == {}
        if scenario == "account_cancel":
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            time.sleep(5)
        if scenario == "account_switched":
            (work / "auth.json").write_text("switched")
        summary = {} if scenario == "account_empty" else {"lifetimeTokens": 1234, "peakDailyTokens": 600}
        row = [{"startDate": "2026-12-26", "tokens": 17}]
        send({"id": request_id, "result": {"summary": summary, "dailyUsageBuckets": row}})
        continue
    assert q["method"] == "account/rateLimits/read"
    assert q["params"] == {"excludeResetCreditDetails": True}
    if scenario == "stall_read" and start:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        time.sleep(4)
    elif scenario == "hang_noise" and start:
        while True:
            send({"method": "notice", "params": {}})
            time.sleep(0.02)
    elif scenario == "ended" and index == 1 and start:
        sys.exit(0)
    elif scenario == "rpc_rejected" and index == 1 and start:
        send({"id": request_id, "error": {"code": -32603, "message": "sensitive fake data"}})
        continue
    elif scenario == "bad_payload" and start:
        send({"id": request_id, "result": {"rateLimits": 2}})
        continue
    elif scenario in ("change_auth", "unstable_auth", "preserve_times"):
        auth = work / "auth.json"
        if (start and index == 0) or scenario == "unstable_auth":
            if scenario == "preserve_times":
                info = auth.stat()
                auth.write_bytes(b"new!")
                os.utime(auth, ns=(info.st_atime_ns, info.st_mtime_ns))
            else:
                auth.write_text(str(os.getpid()))
        else:
            valid["accountId"] = "reloaded"
            valid["rateLimits"]["secondary"]["usedPercent"] = 76
    elif scenario == "oversize" and start:
        sys.stdout.buffer.write(b"x" * (16 * 1024 * 1024) + b"\n")
        sys.stdout.flush()
        continue
    elif scenario == "busy" and start:
        send({"id": request_id, "error": {"code": -32001, "message": "sensitive"}})
        continue
    elif scenario == "noise":
        send({"id": request_id, "method": "future/server/request", "params": {}})
        send({"id": "1", "result": valid})
        send({"id": -1, "error": {"code": -1}})
        send({"method": "account/rateLimits/updated", "params": valid})
        line = json.dumps({"id": request_id, "result": valid, "extra": "x" * 524288}) + "\n"
        for i in range(0, len(line), 1001):
            sys.stdout.write(line[i:i+1001])
            sys.stdout.flush()
        continue
    send({"id": request_id, "result": valid})
