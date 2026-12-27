"""Exercise compiled menu and accessibility text across single, dual and changing quota windows."""
from pathlib import Path
import tempfile
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
DRIVER = r"""
import Foundation

struct Settings { let interval = 300 }
struct Model {
    var snapshot: Snapshot?
    var now: Date
    var updated: Date?
    var problem: String?
    var wakePending = false
    var readingAfterWake = false
    var settings = Settings()
    // STALE_AND_STATUS
}

let reference = Date(timeIntervalSince1970: 1798729500)
func sample(_ length: Int, _ used: Double, _ offset: Double) -> QuotaWindow {
    QuotaWindow(usedPercent:used, windowDurationMins:length, resetsAt:reference.timeIntervalSince1970 + offset)
}
let week = sample(10080,22,46000), small = sample(300,95,600)
let other = sample(60,40,120)
let options: [(QuotaWindow?, String)] = [
    (nil,"none"), (week,"week"), (small,"short"), (other,"other"),
    (sample(10080,70,-2),"pastWeek"),(sample(300,10,-1),"pastShort"),
    (sample(10080,101,500),"invalidWeek"),(sample(300,-1,500),"invalidShort"),
    (sample(10080,100,46000),"emptyWeek"),(sample(300,100,600),"emptyShort")]
var n = 0
for (one, first) in options {
    for (two, second) in options {
        let pair = Limit(primary:one, secondary:two)
        let names = [first,second]
        let ambiguous = one != nil && two != nil && one?.windowDurationMins == two?.windowDurationMins && one != two
        for route in 0...3 {
            let backup = Limit(limitId:"other",primary:week, secondary:small)
            let life: [String:Limit]? = route==1 ? ["codex":pair] : (route==2 ? ["other":pair] : (route==3 ? ["codex":backup] : nil))
            let source = Snapshot(accountId:nil, rateLimits:route==1 ? backup : pair,rateLimitsByLimitId:life)
            let item = try JSONDecoder().decode(Snapshot.self,from:JSONEncoder().encode(source))
            for sec in [0,299,300,599,600,601,1799,1800,45999,46000] {
                for state in 0...2 {
                    let model = Model(snapshot:item, now:reference.addingTimeInterval(Double(sec)),updated:reference,
                                      problem:state==1 ? "offline" : nil, wakePending:state==2)
                    let allowed = !ambiguous && route < 2
                    let stale = state==1 || sec>=1800 || (state==2 && sec>=300)
                    let w = allowed && (names.contains("week") || names.contains("emptyWeek")) && sec<46000
                    let s = allowed && (names.contains("short") || names.contains("emptyShort")) && sec<600
                    let w0 = w && names.contains("emptyWeek")
                    let s0 = s && names.contains("emptyShort")
                    for reset in [false, true] {
                        let meter = model.menuMeter(.standard, resetWhenEmpty:reset)
                        let show = w && !stale && !(reset && w0)
                        precondition((meter != nil) == show)
                        if let meter {
                            precondition(abs(meter.balance - (w0 ? 0 : 0.78)) < 1e-12)
                            precondition(abs(meter.time - Double(46000-sec)/604800) < 1e-12)
                        }
                        let label = model.menuAccessibility(.standard,resetWhenEmpty:reset)
                        precondition(label.contains("本周时间剩余") == show)
                        precondition(!label.contains("五小时"))
                        for mode in MenuDisplay.allCases where mode != .standard {
                            precondition(model.menuMeter(mode, resetWhenEmpty:reset) == nil)
                        }
                    }
                    let budget = model.menuBudget(.budget,reserve:5)
                    let both = MenuDisplay.both.text(week:model.visibleWeek,short:model.shortPace,stale:model.stale)
                    let voice = model.menuAccessibility(.both)
                    let weekText = !w0 ? "78%" : stale ? "0%" : "↻ " + MenuDisplay.countdown(Double(46000-sec))
                    let shortText = !s0 ? "5%" : stale ? "0%" : "↻ " + MenuDisplay.countdown(Double(600-sec))
                    let want = w ? "周 " + weekText + (s ? " · 5h " + shortText : "") : s ? "5h " + shortText : "额度"
                    precondition(both == ((w || s) && stale ? "上次 " : "") + want)
                    precondition(voice.contains("五小时")==s)
                    precondition(voice.contains("78%") == (w && !w0))
                    precondition(voice.contains("本周额度已用尽") == (w0 && !stale))
                    precondition(voice.contains("五小时额度已用尽") == (s0 && !stale))
                    let plain = MenuDisplay.both.text(week:model.visibleWeek,short:model.shortPace,stale:model.stale,resetWhenEmpty:false)
                    precondition(!plain.contains("↻"))
                    precondition((budget != nil) == (w && !stale))
                    if let budget { precondition(budget.units == (w0 ? 0 : 7300)) }
                    n += 1
                }
            }
        }
    }
}
print(n,"combinations: window order, named limits, expiration, failure, wake, voice, budget and meter eligibility passed.")
"""
def main():
    with tempfile.TemporaryDirectory() as temp:
        wd=Path(temp)
        def read(f):
            return (ROOT / f"{f}.swift").read_text()
        for f,marker in [("Shared",""),("WeekMeter",""),("Quota","struct QuotaError:"),("MenuDisplay","struct MenuReadout:"),
                         ("WeeklyBudget","struct ReserveTiming")]:
            text=read(f)
            (wd/(f+".swift")).write_text(text[:text.index(marker)] if marker else text)
        panel=read("Panel")
        status=panel[panel.index("    var status: WeekStatus"):panel.index("    private var backgroundProvidesSamples")]
        (wd/"main.swift").write_text(DRIVER.replace("    // STALE_AND_STATUS",status))
        env=dict(os.environ,HOME=temp,CODEX_HOME=temp,SWIFT_MODULECACHE_PATH=str(wd/"cache"),CLANG_MODULE_CACHE_PATH=str(wd/"cache"))
        subprocess.run(["xcrun","swiftc",*sorted(wd.glob("*.swift")),"-o","check"],cwd=wd,check=True,env=env)
        subprocess.run([wd/"check"],cwd=wd,check=True,env=env)
if __name__=="__main__":
    main()
