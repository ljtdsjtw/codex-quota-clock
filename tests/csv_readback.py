"""Read back the actual exporter in three time zones including a repeated local hour."""
import csv
import datetime as dt
import io
import os
import subprocess
import sys

start = dt.datetime(2026, 11, 1, 8, 30, tzinfo=dt.timezone.utc)
previous = None
for zone in ["UTC", "Asia/Shanghai", "America/Los_Angeles"]:
    raw = subprocess.check_output([sys.argv[1], "--csv"], env=dict(os.environ, TZ=zone))
    assert previous is None or previous == raw
    previous = raw
    assert b"private-fixture" not in raw and raw.count(b"\r\n") == 10081
    rows = csv.reader(io.StringIO(raw.decode("ascii"), newline=""), strict=True)
    assert next(rows) == ["observed_at_utc", "weekly_used_percent", "gap_before"]
    for i in range(10080):
        expected = (start + dt.timedelta(minutes=i)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        assert next(rows) == [expected, str(i // 101), "" if i == 0 else "0"]
    assert next(rows, None) is None
print("CSV 10,080 observations match in UTC, Shanghai and Los Angeles")
