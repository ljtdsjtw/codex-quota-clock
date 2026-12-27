"""Check the two windows against independent expected values in a packaged, offline process."""
from pathlib import Path
from collections import Counter
import json
import math
import os
import subprocess
import sys
import tempfile
import time


def check(exe, work):
    env = dict(PATH=os.defpath, TZ="UTC", HOME=str(work), CODEX_HOME=str(work), TMPDIR=str(work))
    counts = Counter()
    def run(used, stop, *, delay=1, resets=(70000, 60)):
        now = time.time()
        data = {"owner":"e"*64, "synced":now-978307200-delay}
        expected = []
        for key, minutes, value, reset in zip(("week","otherWindow"), (10080,300), used, resets):
            if value is not None:
                data[key] = dict(windowDurationMins=minutes, usedPercent=value, resetsAt=now+reset)
            if value is None:
                state = "missing"
            elif reset <= 0:
                state = "expired"
            elif delay > 120:
                state = "stale"
            else:
                state = "ok"
            decision = "unknown" if state != "ok" else "stop" if value >= 100-stop else "above"
            expected.append((minutes,state,decision))
        valid = all(row[1] == "ok" for row in expected)
        action = "unknown" if not valid else "stop" if max(used) >= 100-stop else "above"
        expected_code = {"unknown":69, "stop":1, "above":0}[action]
        proc = subprocess.run([exe,"--quota-json","--stdin","--window","both","--stop-at",str(stop)],
                              input=json.dumps(data).encode(),cwd=work,env=env,capture_output=True,timeout=5)
        assert not proc.stderr and proc.stdout.count(b"\n")==1
        value=json.loads(proc.stdout)
        assert value["v"]==2 and value["source"]=="stdin" and value["stopAtPercent"]==stop
        status=expected[0][1] if expected[0][1]==expected[1][1] else "partial"
        assert (value["status"],value["decision"],proc.returncode)==(status,action,expected_code), (used,stop,value)
        rows=value["windows"]
        assert [(r["windowMinutes"],r["status"],r["decision"]) for r in rows] == expected
        for row, source in zip(rows, used):
            if row["status"]=="ok":
                assert row["remainingPercent"]==100-source
            else:
                assert row["remainingPercent"] is None and row["resetsAt"] is None
        if valid:
            assert rows[0]["observedAt"] == rows[1]["observedAt"]
        counts[action] += 1

    for stop in range(101):
        edge = float(100-stop)
        for point in (math.nextafter(edge,-math.inf), edge, math.nextafter(edge,math.inf)):
            if 0 <= point <= 100:
                run((0,point),stop)
                run((point,0),stop)
    for pair in ((None,0),(0,None),(None,100),(100,None),(None,None)):
        run(pair,5)
    for resets in [(-1,60),(70000,-1),(-1,-1)]:
        run((94,100),5,resets=resets)
    run((94,94),5,delay=240)
    assert counts=={"above":200,"stop":402,"unknown":9}
    print("Dual windows:",sum(counts.values()),"processes,",dict(counts),"0 mismatches")


if __name__=="__main__":
    if not __debug__ or len(sys.argv)!=2:
        raise SystemExit("Run with Python assertions enabled and the path of a trusted QuotaClock executable")
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(strict=True),Path(tmp))
