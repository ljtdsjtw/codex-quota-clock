"""Compare the two-day, 16:00 example to native budgets, including short/long days."""
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import tempfile
from zoneinfo import ZoneInfo

root = Path(__file__).resolve().parents[1]
swift = """import Foundation
struct Case: Codable {
    let zone: String
    let start: Double
    let end: Double
    let balance: Int
    let reserve: Int
}
let rows = try JSONDecoder().decode([Case].self, from: FileHandle.standardInput.readDataToEndOfFile())
var output = [[Int]]()
for c in rows {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: c.zone)!
    let w = QuotaWindow(usedPercent: Double(10000 - c.balance)/100, windowDurationMins: 10080, resetsAt: c.end)
    let budget = WeeklyBudget(week:w, now:Date(timeIntervalSince1970:c.start), reserve:c.reserve, calendar:cal)!
    let p = w.progress(at:Date(timeIntervalSince1970:c.start))!
    let remainder = WeeklyBudget.Remainder(used:w.usedPercent,reserve:c.reserve)!
    let menu = MenuDisplay.budget.text(week:p,short:nil,stale:false,budget:remainder,resetWhenEmpty:false)
    let automatic = MenuDisplay.budget.text(week:p,short:nil,stale:false,budget:remainder)
    precondition(p.used == 1 ? automatic.hasPrefix("↻ ") : automatic == menu)
    let stale = MenuDisplay.budget.text(week:p,short:nil,stale:true,budget:remainder)
    precondition(menu == "周预算 " + budget.totalText)
    precondition(stale == "上次余 " + pct(p.quotaLeft))
    precondition(MenuDisplay.budget.text(week:nil,short:nil,stale:false,budget:remainder) == "额度")
    var values = [budget.units]
    for d in budget.days { values.append(d.units); values.append(Int(d.seconds)) }
    output.append(values)
}
FileHandle.standardOutput.write(try JSONEncoder().encode(output))
"""
groups = [
    ("Asia/Shanghai","2026-12-31",24),
    ("America/Los_Angeles","2027-03-13",23),
    ("America/Los_Angeles","2027-11-06",25),
    ("Europe/Berlin","2027-03-27",23),
    ("Europe/Berlin","2027-10-30",25),
    ("Australia/Lord_Howe","2027-04-03",24.5),
    ("Australia/Lord_Howe","2027-10-02",23.5),
    ("Asia/Kathmandu","2026-12-31",24),
    ("Pacific/Kiritimati","2026-12-31",24),
    ("Pacific/Pago_Pago","2026-12-31",24),
]

def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    balances = [1000, 630, 500, 300]  # hundredths of one percentage point
    source, expected = [], []
    for zone, day, hours in groups:
        start = dt.datetime.fromisoformat(day+"T16:00").replace(tzinfo=ZoneInfo(zone))
        t0 = int(start.timestamp())
        t1 = int((start+dt.timedelta(days=1)).timestamp())
        midnight = int((start+dt.timedelta(hours=8)).timestamp())
        assert t1-t0 == 3600*hours
        for left in balances:
            for reserve in range(11):
                source.append(dict(zone=zone,start=t0,end=t1,balance=left,reserve=reserve))
                total=max(0,left-100*reserve)
                today=total*(midnight-t0)//(t1-t0)
                expected.append([total,today,midnight-t0,total-today,t1-midnight])
                if hours==24:
                    assert today == total//3
    with tempfile.TemporaryDirectory() as work:
        wd = Path(work)
        env = dict(os.environ,HOME=work,CODEX_HOME=work,SWIFT_MODULECACHE_PATH=str(wd/"cache"),
                   CLANG_MODULE_CACHE_PATH=str(wd/"cache"))
        data = (root/"WeeklyBudget.swift").read_text()
        (wd/"WeeklyBudget.swift").write_text(data[:data.index("struct ReserveTiming")])
        menu = (root/"MenuDisplay.swift").read_text()
        (wd/"MenuDisplay.swift").write_text(menu[:menu.index("extension Model")])
        (wd/"Shared.swift").write_bytes((root/"Shared.swift").read_bytes())
        (wd/"main.swift").write_text(swift)
        subprocess.run(["xcrun","swiftc","main.swift","WeeklyBudget.swift","Shared.swift","MenuDisplay.swift","-o","probe"],env=env,cwd=wd,check=True)
        raw = subprocess.run([wd/"probe"],env=env,cwd=wd,input=json.dumps(source).encode(),stdout=subprocess.PIPE,check=True)
    values=json.loads(raw.stdout)
    for i,(want,actual) in enumerate(zip(expected,values,strict=True)):
        assert want==actual,(source[i],want,actual)
    for i,(zone,day,hours) in enumerate(groups):
        total,first,_,second,_=values[i*44+5]
        print(zone,day,f"{hours:g}h  {first/100:.2f}% + {second/100:.2f}% = {total/100:.2f}%")
    print(len(values),"native budgets checked against elapsed seconds and integer allocation.")
    print(len(values)*4,"menu checks for reset display on/off, stale and missing readings.")

if __name__=="__main__":
    main()
