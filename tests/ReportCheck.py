"""Check synthetic single and dual readings. The built app only receives stdin."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import sys

ROOT = Path(__file__).resolve().parents[1]
OWNER = "b" * 64
APPLE_REFERENCE = 978307200
KEYS = {"v", "status", "decision", "source", "windowMinutes", "observedAt", "resetsAt",
        "ageSeconds", "remainingPercent", "stopAtPercent"}
SECRET = "do-not-print-test-field"


def fixture(used=94, age=1, **extra):
    now = time.time()
    data = dict(week=dict(usedPercent=used, windowDurationMins=10080, resetsAt=now+1000),
                owner=OWNER, synced=now-APPLE_REFERENCE-age, monthly=5000, apiToken=SECRET,
                historyPatch={"email": SECRET}, accountId=SECRET, planType=SECRET)
    return {**data, **extra}


def regression(work, app=None):
    home = work/"empty-home"
    home.mkdir()
    location = home/"cache"
    env = dict(os.environ, HOME=str(home), CODEX_HOME=str(home),
               REPORT_ROOT=str(location), CLANG_MODULE_CACHE_PATH=str(work/"modules"),
               SWIFT_MODULE_CACHE_PATH=str(work/"modules"))
    binary = app or work/"probe"
    if app is None:
        sources = ["Shared.swift", "TokenHistory.swift","Quota.swift", "QuotaReport.swift", "tests/ReportProbe.swift"]
        subprocess.run(["xcrun","swiftc","-D","OFFLINE_PREVIEW","-parse-as-library",*sources,"-o",binary],
                       check=True, env=env, cwd=ROOT)
        subprocess.run([binary,"--self-test"], check=True, cwd=work, env=env)
    count = 0
    def run(status, code, data=None, args=("--stop-at","5"), *, remaining=None, decision="unknown", minutes=10080, pair=None):
        nonlocal count
        command = [binary, "--quota-json", *args]
        if data is not None:
            command.append("--stdin")
            raw = data if type(data) is bytes else json.dumps(data).encode()
        else:
            assert app is None
            raw = b""
        proc = subprocess.run(command,input=raw,env=env,cwd=work,capture_output=True,timeout=5)
        assert proc.returncode == code, (proc.returncode,code,proc.stdout,proc.stderr)
        assert proc.stdout.count(b"\n") == 1 and proc.stdout.endswith(b"\n")
        assert (b"Usage: " in proc.stderr) == (code == 64), proc.stderr
        for value in (SECRET, OWNER, str(work), "accountId", "historyPatch", "monthly"):
            assert value.encode() not in proc.stdout + proc.stderr
        value = json.loads(proc.stdout)
        expect_source = "live" if "--live" in args else ("snapshot" if data is None else "stdin")
        assert value["source"] == ("none" if code == 64 else expect_source)
        assert value["status"] == status and value["decision"] == decision, value
        if pair is not None:
            assert set(value) == {"v","status","decision","source","stopAtPercent","windows"}
            assert value["v"] == 2 and len(value["windows"]) == 2
            stop = int(args[args.index("--stop-at")+1]) if "--stop-at" in args else None
            assert value["stopAtPercent"] == stop
            times = set()
            for row, duration, (state, balance) in zip(value["windows"], (10080,300), pair):
                assert set(row) == KEYS and row["v"] == 1 and row["windowMinutes"] == duration
                assert row["status"] == state and row["source"] == value["source"] and row["stopAtPercent"] == stop
                if balance is None:
                    assert row["decision"] == "unknown"
                    assert all(row[k] is None for k in ["observedAt","resetsAt","ageSeconds","remainingPercent"])
                else:
                    assert abs(row["remainingPercent"] - balance) < 1e-10
                    assert row["decision"] == (None if stop is None else "stop" if balance <= stop else "above")
                    assert row["observedAt"] <= time.time() < row["resetsAt"]
                    times.add((row["observedAt"],row["ageSeconds"]))
            assert len(times) <= 1
            count += 1
            return
        assert set(value) == KEYS and value["v"] == 1 and value["windowMinutes"] == minutes
        if remaining is None:
            assert all(value[k] is None for k in ["observedAt","resetsAt","ageSeconds","remainingPercent"])
        else:
            assert abs(value["remainingPercent"] - remaining) < 1e-10
            assert value["observedAt"] <= time.time() < value["resetsAt"]
            assert 0 <= value["ageSeconds"] <= 300
            assert value["stopAtPercent"] == (int(args[args.index("--stop-at")+1]) if "--stop-at" in args else None)
        count += 1
    both = ("--window","both","--stop-at","5")
    five = ("--window","5h","--stop-at","5")
    def quick(used, reset=300):
        return dict(usedPercent=used,windowDurationMins=300,resetsAt=time.time()+reset)
    if app is None:
        run("missing",69)
        assert not location.exists()
        location.mkdir()
        cache = location/"week.json"
        run("missing",69)
        os.mkfifo(cache)
        run("invalid",69)
        cache.unlink()
        cache.mkdir()
        run("invalid",69)
        cache.rmdir()
        decoy = work/"decoy"
        decoy.write_text(json.dumps(fixture()))
        cache.symlink_to(decoy)
        run("invalid",69)
        cache.unlink()
        cache.write_bytes(b"\0" * 131073)
        run("invalid",69)
        cache.write_bytes(decoy.read_bytes())
        run("scope_unknown",69)
        login = home/"auth.json"
        login.write_text(SECRET)
        def mark():
            st = login.stat()
            sec, nano = divmod(st.st_ctime_ns, 1_000_000_000)
            return hashlib.sha256(f"clock.login.v1/{st.st_ino}/{sec}/{nano}".encode()).hexdigest()
        run("scope_unknown",69)
        old = mark()
        cache.write_text(json.dumps(fixture(loginMark=old)))
        old_data = cache.read_bytes()
        before = cache.stat()
        run("ok",0,remaining=6,decision="above")
        assert cache.stat().st_mtime_ns == before.st_mtime_ns and cache.read_bytes() == old_data
        stamp = login.stat().st_mtime_ns
        replacement = home/"new"
        replacement.write_text(SECRET)
        os.utime(replacement,ns=(stamp,stamp))
        replacement.replace(login)
        assert mark() != old
        run("scope_unknown",69)
        run("scope_unknown",69,args=both,pair=[("scope_unknown",None)]*2)
        cache.write_text(json.dumps(fixture(loginMark=mark(), otherWindow=quick(99))))
        run("ok",1,args=both,decision="stop",pair=[("ok",6),("ok",1)])
        cache.write_text(json.dumps(fixture(used=95,loginMark=mark())))
        run("ok",1,remaining=5,decision="stop")
        login.unlink()
        run("scope_unknown",69)
        login.write_text(SECRET)
        # A monthly price edit can rewrite a file containing an old sync time.
        cache.write_text(json.dumps(fixture(age=200,loginMark=mark())))
        os.utime(cache,None)
        run("stale",69)
        assert list(location.iterdir()) == [cache]
        peer = home/"report-peer"
        peer.write_bytes((ROOT/"tests"/"reader_peer.py").read_bytes())
        peer.chmod(0o700)
        scenario = home/"scenario"
        cache.write_text(json.dumps(fixture(used=20,loginMark=mark())))
        old = cache.read_bytes()
        run("ok",0,remaining=80,decision="above")
        flags = ("--live","--stop-at","5")
        for kind,code,remaining,decision in [
                ("equal",1,5,"stop"), ("above",0,6,"above"), ("below",1,3,"stop"), ("primary",0,70,"above")]:
            scenario.write_text(kind)
            run("ok",code,args=flags,remaining=remaining,decision=decision)
        for kind in ("scope_unknown","missing","expired","invalid","busy","disconnected","unavailable","timeout"):
            scenario.write_text(kind)
            run(kind,69,args=flags)
        assert cache.read_bytes() == old
        login.unlink()
        scenario.write_text("equal")
        run("ok",1,args=flags,remaining=5,decision="stop")
        run("scope_unknown",69)
        run("usage",64,args=("--live","--max-age","30"))
        run("usage",64,args=("--live","--live"))
        run("usage",64,b"",args=("--live",))
        for kind in ["above","primary"]:
            scenario.write_text(kind)
            run("ok",1,args=("--live",*both),decision="stop",pair=[("ok",6 if kind=="above" else 70),("ok",2)])
        scenario.write_text("missing")
        run("partial",69,args=("--live",*both),pair=[("missing",None),("ok",2)])
        run("ok",1,args=("--live",*five),decision="stop",remaining=2,minutes=300)
        for kind in ["busy","scope_unknown"]:
            scenario.write_text(kind)
            run(kind,69,args=("--live",*both),pair=[(kind,None)]*2)
        lines = (home/"events.report-peer").read_text().splitlines()
        assert lines[1::2] == ["account/rateLimits/read"] * 19
        assert cache.read_bytes() == old
        assert all(line.startswith("pid ") for line in lines[::2])
        assert list(location.iterdir()) == [cache]
    run("ok",0,fixture(otherWindow=quick(100)),args=("--window","week","--stop-at","5"),remaining=6,decision="above")
    run("ok",1,fixture(week=None,otherWindow=quick(95)),five,remaining=5,decision="stop",minutes=300)
    run("missing",69,fixture(),five,minutes=300)
    run("ok",0,fixture(otherWindow=quick(100)),("--window","both"),decision=None,pair=[("ok",6),("ok",0)])
    run("partial",69,fixture(),both,pair=[("ok",6),("missing",None)])
    run("partial",69,fixture(week=None,otherWindow=quick(5)),both,pair=[("missing",None),("ok",95)])
    run("partial",69,fixture(otherWindow=quick(100,-1)),both,pair=[("ok",6),("expired",None)])
    run("partial",69,fixture(otherWindow=quick(50,20000)),both,pair=[("ok",6),("invalid",None)])
    run("partial",69,fixture(otherWindow=quick(101)),both,pair=[("ok",6),("invalid",None)])
    run("stale",69,fixture(age=200,otherWindow=quick(50)),both,pair=[("stale",None)]*2)
    run("scope_unknown",69,fixture(owner=None,otherWindow=quick(50)),both,pair=[("scope_unknown",None)]*2)
    run("invalid",69,fixture(otherWindow=fixture()["week"]),both,pair=[("invalid",None)]*2)
    run("invalid",69,b"{}",both,pair=[("invalid",None)]*2)
    for weekly in (0,94,95,100):
        for short in (0,94.999,95,95.001,100):
            stop = weekly>=95 or short>=95
            run("ok",int(stop),fixture(weekly,otherWindow=quick(short)),both,
                decision="stop" if stop else "above",pair=[("ok",100-weekly),("ok",100-short)])
    for used in (0, 20, 94, 94.999, 95, 95.001, 100):
        run("ok",int(used >= 95),fixture(used),remaining=100-used,decision="stop" if used >= 95 else "above")
    run("ok",0,fixture(100),args=(),remaining=0,decision=None)
    run("ok",0,fixture(age=150),args=("--max-age","300"),remaining=6,decision=None)
    run("stale",69,fixture(age=150))
    run("invalid",69,fixture(age=-100))
    run("scope_unknown",69,fixture(owner=None))
    run("scope_unknown",69,fixture(owner="sample@invalid"))
    run("missing",69,fixture(week=None))
    run("invalid",69,fixture(used=True))
    run("invalid",69,fixture(used=101))
    run("invalid",69,fixture(used=-1))
    run("invalid",69,fixture(otherWindow=fixture()["week"]))
    for duration in [300,None,1]:
        run("invalid",69,fixture(week={**fixture()["week"],"windowDurationMins":duration}))
    for reset in [None,time.time()*1000]:
        run("invalid",69,fixture(week={**fixture()["week"],"resetsAt":reset}))
    run("expired",69,fixture(age=10,week={**fixture()["week"],"resetsAt":time.time()-1}))
    for raw in (b"",b"{}",b"\xff",b"[]{",b" " * 131073, b"[]" * 10000):
        run("invalid",69,raw)
    for args in [("--stop-at",value) for value in ["-1","101","NaN","+1","1.0","１","5%","1e1",""]] + [
            ("--window",),("--window","300"),("--window","both","--window","week"),
            ("--max-age","0"),("--max-age","301"),("--stop-at",), ("--max-age",),
            ("--stdin",),("--quota-json",),("--stop-at","1","--stop-at","2"),
            ("--max-age","2","--max-age","1"),("--private",SECRET)]:
        run("usage",64,b"",args=args)
    print("OK",count,"report processes, JSON contract, limits and privacy,", "packaged stdin" if app else "isolated cache")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as name:
        regression(Path(name),Path(sys.argv[1]).resolve() if len(sys.argv)>1 else None)
