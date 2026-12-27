"""Synthetic saved resets, native SwiftUI and the CLI contract. No live account calls."""
import argparse
import json
import os
from pathlib import Path
import subprocess as sp
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
MARK = "do-not-emit-grant"
PEER = r'''
import json, sys, time
from pathlib import Path
root = Path(__file__).parent
def get():
    return json.loads(sys.stdin.readline())
def reply(packet, result):
    print(json.dumps({"id": packet["id"], "result": result}), flush=True)
hello = get()
assert hello["method"] == "initialize"
reply(hello, {})
assert get()["method"] == "initialized"
while line := sys.stdin.readline():
    req = json.loads(line)
    assert req["method"] == "account/rateLimits/read"
    skip = req["params"]["excludeResetCreditDetails"]
    assert type(skip) == bool and len(req["params"]) == 1
    mode = (root/"mode").read_text().strip()
    with (root/"calls").open("a") as log:
        print(mode, skip, file=log)
    assert skip == (mode == "poll")
    if mode == "cancel":
        time.sleep(10)
    if mode == "switch":
        (root/"auth.json").write_text("changed fixture")
    now = int(time.time())
    row = dict(id="do-not-emit-grant", grantedAt=now-100, expiresAt=now+800,
               status="available", resetType="codexRateLimits", title="do-not-emit-grant")
    payload = dict(availableCount=3, credits=None if skip else [row])
    reply(req, dict(accountId="sample", rateLimits=dict(primary=dict(usedPercent=22,
          windowDurationMins=10080, resetsAt=now+30000)), rateLimitResetCredits=payload))
'''


def command_checks(binary, env):
    assertions = 0
    for window in ("week", "5h", "both"):
        for value in [None, {}, 42, True, [], {"availableCount": -1}, {"availableCount": 1.75},
                      {"availableCount": True}, {"availableCount": "9"}, {"availableCount": 2**63},
                      {"availableCount": 0}, {"availableCount": 2**63-1},
                      {"availableCount": 7, "credits": [{"id": MARK}], "extra": MARK}]:
            for flags in ([], ["--include-resets"]):
                now = time.time()
                data = dict(synced=now-978307200-2, owner="a"*64,
                            week=dict(usedPercent=95,windowDurationMins=10080,resetsAt=now+900),
                            otherWindow=dict(usedPercent=12,windowDurationMins=300,resetsAt=now+600),
                            savedResets=value)
                cmd = [binary, "--quota-json", "--stdin", "--window", window, "--stop-at", "5", *flags]
                r = sp.run(cmd, env=env, text=True, input=json.dumps(data), capture_output=True, timeout=10)
                assert r.returncode == int(window != "5h") and not r.stderr and MARK not in r.stdout
                obj = json.loads(r.stdout)
                assert obj["v"] == (2 if window=="both" else 1) and obj["status"] == "ok"
                assert obj["decision"] == ("above" if window == "5h" else "stop")
                n = value.get("availableCount") if isinstance(value, dict) else None
                expect = bool(flags) and type(n) is int and 0 <= n < 2**63
                assert ("savedResets" in obj) == expect, (value, window, flags)
                if expect:
                    assert obj["savedResets"] == {"availableCount": n}
                assert all("savedResets" not in row for row in obj.get("windows", []))
                assertions += 1

    cmd = [binary, "--quota-json", "--stdin", "--window", "both", "--include-resets"]
    now = time.time()
    data = dict(synced=now-978307200-2, owner="a"*64, savedResets={"availableCount": 3},
                week=dict(usedPercent=95,windowDurationMins=10080,resetsAt=now+900),
                otherWindow=dict(usedPercent=12,windowDurationMins=300,resetsAt=now+600))
    for change, status in [({"owner":None},"scope_unknown"), ({"synced":time.time()-978307200-130},"stale"),
                           ({"synced":time.time()-978307200+45},"invalid"),
                           ({"otherWindow":None},"partial"), ({"week":None,"otherWindow":None},"missing")]:
        r = sp.run(cmd, env=env, text=True, input=json.dumps({**data, **change}), capture_output=True, timeout=10)
        obj = json.loads(r.stdout)
        assert r.returncode == 69 and MARK not in r.stdout and not r.stderr
        assert obj["status"] == status and ("savedResets" in obj) == (status=="partial"), (obj["status"],status)
        assertions += 1
    bad = sp.run(cmd+["--include-resets"], env=env, input="", capture_output=True, text=True, timeout=10)
    assert bad.returncode == 64 and "savedResets" not in json.loads(bad.stdout)
    print("PASS", assertions+1, "CLI checks including old JSON, freshness, zero, unknown, account and partial windows")


def run(work, dest, binary):
    env = dict(os.environ, HOME=str(work), CODEX_HOME=str(work), TZ="Asia/Shanghai",
               CLANG_MODULE_CACHE_PATH=str(work/"modules"), SWIFT_MODULECACHE_PATH=str(work/"modules"))
    if binary:
        command_checks(binary, env)
        return
    (work/"mode").write_text("poll")
    (work/"auth.json").write_text("synthetic")
    peer = work/"peer"
    peer.write_text("#!/usr/bin/env python3\n"+PEER)
    peer.chmod(0o700)
    swift = sorted(p for p in ROOT.glob("*.swift") if p.name not in {"App.swift","Widget.swift","APICreditWidget.swift"})
    exe = work/"Replay"
    sp.run(["xcrun","swiftc","-parse-as-library","-j","6","-D","OFFLINE_PREVIEW",
            *swift, ROOT/"tests/ResetReplay.swift", "-o", exe], env=env, cwd=work, check=True, timeout=270)
    sp.run([exe, dest, peer], env=env, cwd=work, check=True, timeout=65)
    log = (work/"calls").read_text().splitlines()
    assert log == ["poll True"]*360 + ["open False","cancel False","switch False"], log[-8:]
    print("PASS 360 background reads, 0 detail lookups in polls, 3 explicit inspections including cancel and login change")
    command_checks(exe, env)


if __name__=="__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--binary", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        work = Path(folder)
        dest = (options.output or work/"art").resolve()
        dest.mkdir(exist_ok=True, parents=True)
        run(work, dest, options.binary.resolve() if options.binary else None)
