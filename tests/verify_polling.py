#!/usr/bin/env python3
"""Check the installed protocol schemas and replay a synthetic stdio stream offline.

Usage: python3 tests/verify_polling.py
No account call is sent to a real Codex process. The only server used is the
temporary fixture below. Guard tests call its pure weekly_quota function only.
"""
import importlib.util
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

NOW = 1800000000
RESET = NOW + 302400
WEEK = dict(usedPercent=22, windowDurationMins=10080, resetsAt=RESET)
SHORT = dict(usedPercent=87, windowDurationMins=300, resetsAt=NOW+600)
DEFAULT = dict(limitId="codex", primary=SHORT, secondary=WEEK)
OTHER = dict(limitId="other", primary=dict(WEEK, usedPercent=99))


def payload(limit=DEFAULT, **extra):
    return dict(dict(accountId="sample", rateLimits=limit), **extra)


# Expected remaining percentage. The anonymous response may be displayed, but
# must never authorize a per-account guard action.
CASES = [
    ("short first", payload(), 78),
    ("week first", payload(dict(primary=WEEK, secondary=SHORT)), 78),
    ("multiple buckets", payload(OTHER, rateLimitsByLimitId={"other": OTHER, "codex": DEFAULT}), 78),
    ("100% remaining", payload(dict(primary=dict(WEEK, usedPercent=0))), 100),
    ("0% remaining", payload(dict(primary=dict(WEEK, usedPercent=100))), 0),
    ("no weekly window", payload(dict(primary=SHORT)), None),
    ("wrong bucket", payload(OTHER), None),
    ("just expired", payload(dict(primary=dict(WEEK, resetsAt=NOW))), None),
    ("missing reset", payload(dict(primary=dict(WEEK, resetsAt=None))), None),
    ("missing span", payload(dict(primary=dict(WEEK, windowDurationMins=None))), None),
    ("out of range", payload(dict(primary=dict(WEEK, usedPercent=101))), None),
    ("milliseconds", payload(dict(primary=dict(WEEK, resetsAt=RESET*1000))), None),
    ("too far", payload(dict(primary=dict(WEEK, resetsAt=NOW+604800+301))), None),
    ("conflicting ID", payload(rateLimitsByLimitId={"codex":OTHER}), None),
    ("ambiguous bucket", payload(dict(primary=WEEK),rateLimitsByLimitId={"other":OTHER}), None),
    ("explicit fallback", payload(rateLimitsByLimitId={"other":OTHER}), 78),
    ("legacy empty map", payload(dict(primary=WEEK),rateLimitsByLimitId={}), 78),
    ("missing codex window", payload(rateLimitsByLimitId={"codex":{}}), None),
    ("anonymous", payload(accountId=None), 78),
    ("whitespace account", payload(accountId=" \n "), 78),
    ("duplicate week", payload(dict(primary=WEEK, secondary=WEEK)), 78),
    ("conflicting week", payload(dict(primary=dict(WEEK, usedPercent=99), secondary=WEEK)), None),
    ("conflicting reset", payload(dict(primary=dict(WEEK, resetsAt=RESET+120), secondary=WEEK)), None),
    ("fractional near empty", payload(dict(primary=dict(WEEK, usedPercent=99.99))), 0.01),
    ("reset balance", payload(dict(primary=dict(WEEK, usedPercent=4, resetsAt=NOW+604800)),
                               rateLimitResetCredits={"availableCount": 3, "credits": None}), 96),
]

SERVER = r'''
import json, sys
from pathlib import Path
folder = Path(__file__).parent
rows = json.loads((folder / "cases.json").read_text())
def read():
    return json.loads(sys.stdin.readline())
def reply(obj):
    print(json.dumps(obj), flush=True)
def require(condition, reason):
    if not condition:
        (folder / "problem").write_text(reason)
        sys.exit(1)
hello = read()
require(hello["method"] == "initialize", "initialize missing")
reply({"id": hello["id"], "result": {}})
require(read()["method"] == "initialized", "initialized missing")
for row in rows:
    req = read()
    require(req["method"] == "account/rateLimits/read", "unexpected method")
    require(req["params"] == {"excludeResetCreditDetails": True}, "poll asks for redundant details")
    reply({"method": "heartbeat", "params": {}})
    reply({"id": -1, "result": {"rateLimits": {}}})
    reply({"id": req["id"], "result": row})
'''

SWIFT = r'''
import Foundation
signal(SIGPIPE, SIG_IGN)
let reader = Reader(executable: CommandLine.arguments[2])
let when = Date(timeIntervalSince1970: 1800000000)
let encoder = JSONEncoder()
let decoder = JSONDecoder()
struct ResultRow: Encodable {
    let response: Snapshot
    let remaining: Double?
    let restored: Double?
}
for _ in 0..<Int(CommandLine.arguments[1])! {
    let snapshot: Snapshot
    do { snapshot = try reader.read() }
    catch {
        FileHandle.standardError.write(Data(error.localizedDescription.utf8))
        exit(1)
    }
    let cache = WidgetData(week: snapshot.week, synced: when, monthly: 123)
    let saved = try decoder.decode(WidgetData.self, from: encoder.encode(cache))
    let row = ResultRow(response: snapshot,
                        remaining: snapshot.week?.progress(at: when).map { 100 * (1 - $0.used) },
                        restored: saved.week?.progress(at: when).map { 100 * (1 - $0.used) })
    print(String(decoding: try encoder.encode(row), as: UTF8.self))
}
reader.close()
'''


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def verify_schema(binary, temp):
    home = temp / "profile"
    home.mkdir(parents=True)
    env = {"CODEX_HOME": str(home), "HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
    version = subprocess.check_output([binary, "--version"], text=True, env=env, timeout=10).strip()
    subprocess.run([binary, "app-server", "generate-json-schema", "--out", temp],
                   check=True, env=env, timeout=30, stdout=subprocess.DEVNULL)
    request = json.loads((temp / "v2/NullableGetAccountRateLimitsParams.json").read_text())
    fields = request["definitions"]["GetAccountRateLimitsParams"]["properties"]
    require(fields.get("excludeResetCreditDetails", {}).get("type") == "boolean",
            version + " does not declare excludeResetCreditDetails")
    data = json.loads((temp / "v2/GetAccountRateLimitsResponse.json").read_text())
    require({"accountId", "rateLimits", "rateLimitsByLimitId"} <= data["properties"].keys(),
            version + " changed the response")
    window = data["definitions"]["RateLimitWindow"]["properties"]
    require({"usedPercent", "windowDurationMins", "resetsAt"} <= window.keys(),
            version + " changed the window")
    experimental = temp / "experimental"
    subprocess.run([binary, "app-server", "generate-json-schema", "--experimental", "--out", experimental],
                   env=env, check=True, timeout=15, capture_output=True)
    usage = json.loads((experimental / "v2/GetAccountTokenUsageResponse.json").read_text())
    require({"dailyUsageBuckets", "summary"} <= usage["properties"].keys(), version + " changed daily response")
    summary = usage["definitions"]["AccountTokenUsageSummary"]["properties"]
    daily = usage["definitions"]["AccountTokenUsageDailyBucket"]["properties"]
    require({"lifetimeTokens", "peakDailyTokens"} <= summary.keys(), version + " changed daily summary")
    require({"startDate", "tokens"} <= daily.keys(), version + " changed daily fields")
    print("OK", version, "quota and daily schemas")


def run(source, temp):
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("guard", source / "guard/quota_guard.py")
    guard = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(guard)
    binaries = list(dict.fromkeys(guard.codex_binaries()))
    if not binaries:
        require("--require-schema" not in sys.argv, "No installed CLI found")
        print("SKIP local CLI schema check (no executable installed)")
    for index, binary in enumerate(binaries):
        verify_schema(binary, temp / str(index))

    # A stable file version lets all scheduled polls reuse one connection.
    (temp / "auth.json").write_bytes(b"fixed-fixture")
    (temp / "cases.json").write_text(json.dumps([data for _, data, _ in CASES]))
    server = temp / "fixture"
    server.write_text("#!/usr/bin/python3 -I\n" + SERVER)
    server.chmod(0o700)
    (temp / "main.swift").write_text(SWIFT)
    subprocess.run(["xcrun", "swiftc", source / "Shared.swift", source / "TokenHistory.swift",
                    source / "Quota.swift", temp / "main.swift", "-o", temp / "verify"],
                   check=True, timeout=90)
    result = subprocess.run([temp / "verify", str(len(CASES)), server], cwd=temp,
                            env={"HOME": str(temp), "CODEX_HOME": str(temp), "PATH": "/usr/bin:/bin"},
                            capture_output=True, text=True, timeout=30)
    if (temp / "problem").exists():
        raise SystemExit((temp / "problem").read_text())
    require(result.returncode == 0, result.stderr[:300] or "reader failed")
    observed = [json.loads(line) for line in result.stdout.splitlines()]
    require(len(observed) == len(CASES), "incomplete stream")
    for (label, sample, want), row in zip(CASES, observed):
        for field in ("remaining", "restored"):
            actual = row.get(field)
            require(actual == want or (None not in (actual, want) and math.isclose(actual, want)),
                    f"{label}: {field} was {actual}, expected {want}")
        try:
            _, balance, reset = guard.weekly_quota(row["response"], NOW)
            require(reset == (NOW+604800 if label == "reset balance" else RESET), label + " reset")
        except ValueError:
            balance = None
        expected = want if (sample.get("accountId") or "").strip() else None
        require(balance == expected or (None not in (balance, expected) and math.isclose(balance, expected)),
                label + " guard")
    print(f"OK {len(CASES)} polls, one stdio session, Swift reader + widget cache + Python guard")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="quota-poll-") as tmp:
        paths = [s for s in sys.argv[1:] if s != "--require-schema"]
        run(Path(paths[0]).resolve() if paths else Path(__file__).resolve().parents[1], Path(tmp))
