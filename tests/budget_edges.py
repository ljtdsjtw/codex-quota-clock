"""Exercise the shipped binary's JSON decision across the 101 supported cutoff settings."""
from pathlib import Path
import json
import sys
import math
import os
import subprocess
import time
import tempfile

def examine(exe, home):
    env = {"PATH": os.defpath, "TZ":"Asia/Shanghai", "HOME":str(home), "CODEX_HOME":str(home), "TMPDIR":str(home)}
    results = {"above":0,"stop":0,"unknown":0}
    wrong = []
    def run(used, t, age=1, duration=10080):
        now = time.time()
        value = {"week":dict(usedPercent=used, windowDurationMins=duration, resetsAt=now+600),
                 "owner":"c"*64, "synced":now-978307200-age, "monthly":200}
        r = subprocess.run([exe, "--quota-json", "--stdin", "--stop-at", str(t)], cwd=home,
                           input=json.dumps(value).encode(), env=env,capture_output=True,timeout=5)
        assert not r.stderr and r.stdout.count(b"\n")==1, (t,used,r.stderr[:120])
        data = json.loads(r.stdout)
        if age > 120 or duration != 10080:
            expected,code = "unknown",69
        elif used >= 100-t:
            expected,code = "stop",1
        else:
            expected,code = "above",0
        if (data["decision"], r.returncode) != (expected,code):
            wrong.append((t,used,data["decision"],r.returncode))
        assert data["source"]=="stdin" and data["stopAtPercent"]==t
        assert (data["remainingPercent"] is None)==(expected=="unknown")
        if expected!="unknown":
            assert data["remainingPercent"]==100-used
        results[expected]+=1
        if t==5:
            print(f"stop-at={t} used={used} age={age} minutes={duration} -> {data['decision']} exit={r.returncode}")
    for t in range(101):
        edge = 100.0-t
        for used in [math.nextafter(edge, -math.inf), edge, math.nextafter(edge, math.inf)]:
            if 0 <= used <= 100:
                run(used,t)
    run(94,5,age=180)
    run(95,5,duration=300)
    print("counts",results,"mismatches",len(wrong))
    assert not wrong,wrong[:5]

def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    if len(sys.argv)!=2:
        raise SystemExit("Pass the path of a trusted QuotaClock executable to test")
    executable = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory() as temp:
        examine(executable,Path(temp))

if __name__=="__main__":
    main()
