"""Render synthetic weekly meters on macOS. --native also displays a temporary menu extra."""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent
MODEL = """import SwiftUI
struct Settings { let interval = 300 }
@MainActor final class Model: ObservableObject {
    static let shared = Model()
    @Published var snapshot: Snapshot?
    @Published var now = Date(timeIntervalSince1970: 1_800_000_000)
    var updated: Date?
    var problem: String?
    var wakePending = false
    var readingAfterWake = false
    var settings = Settings()

    func read(_ left: Double, _ time: Double, _ age: Double = 0) {
        updated = now.addingTimeInterval(-age)
        let reset = now.timeIntervalSince1970 + 604800 * time
        let week = QuotaWindow(usedPercent: 100 - left, windowDurationMins: 10080, resetsAt: reset)
        let quick = QuotaWindow(usedPercent: 30, windowDurationMins: 300, resetsAt: now.timeIntervalSince1970 + 900)
        snapshot = Snapshot(accountId: nil, rateLimits: Limit(primary: quick, secondary: week), rateLimitsByLimitId: nil)
    }
"""


def prepare(work, src, legacy):
    def part(name, start, end=None):
        text = (src / (name + ".swift")).read_text()
        a = text.index(start)
        return text[a:text.index(end, a) if end else None]

    # Only the model's data sources are synthetic. Keep the app's status,
    # formatting, SwiftUI layout, and accessibility paths in both builds.
    pieces = {
        "Quota": part("Quota", "import", "struct QuotaError:"),
        "Budget": part("WeeklyBudget", "import", "struct ReserveTiming"),
        "Model": MODEL + part("Panel", "    var status: WeekStatus",
                              "    private var backgroundProvidesSamples") + "}\n",
        "Menu": part("MenuDisplay", "import", "private struct PanelHeightKey"),
        "Card": part("LiveFee", "import", "struct DesktopFeeCard:") + part("LiveFee", "struct DesktopFeeContent:")
    }
    if not legacy:
        pieces["WeekMeter"] = (src / "WeekMeter.swift").read_text()
    for name in ("Ticker", "Shared", "ImpactAmount"):
        pieces[name] = (src / (name + ".swift")).read_text()
    for name, text in pieces.items():
        (work / (name + ".swift")).write_text(text)
    print("Swift inputs SHA256", hashlib.sha256("".join(pieces.values()).encode()).hexdigest(), flush=True)


def run(work, env, legacy, native, folder):
    binary = work / ("status" if native else "frames")
    flags = ["-D", "LEGACY"] if legacy else []
    main = TESTS / ("MeterStatus.swift" if native else "MeterFrames.swift")
    files = sorted(work.glob("*.swift"))
    if native:
        files = [p for p in files if p.stem not in ("Card", "Ticker", "ImpactAmount")]
    elif not legacy:
        # NSAppearance on an offscreen panel does not change SwiftUI's read-only
        # contrast environment. Supply that input only for the synthetic frames.
        meter = work / "WeekMeter.swift"
        key = r"@Environment(\.colorSchemeContrast) private var contrast"
        code = meter.read_text()
        if code.count(key) != 1:
            raise ValueError("Weekly contrast input changed")
        variant = work / "preview" / meter.name
        variant.parent.mkdir()
        variant.write_text(code.replace(key, "private var contrast: ColorSchemeContrast { MeterFrames.level }"))
        files[files.index(meter)] = variant
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-module-cache-path", work.parent / "modules",
                    *flags, *files, main, "-o", binary], env=env, check=True)
    rows = subprocess.check_output([binary, str(folder)], env=env, text=True, timeout=60).splitlines()
    for row in rows:
        print(row, flush=True)
    return rows


def summary(native):
    before, after = ({s.split()[0]: s.split()[1:] for s in rows} for rows in native)
    if len(before) != 10 or set(before) != set(after):
        raise ValueError("Incomplete native readback")
    if any(values[1] != "full" for values in after.values()):
        raise ValueError("Incomplete menu accessibility label")
    print("case before_pt after_pt saved_pt")
    for case in before:
        a, b = (int(data[case][0]) for data in (before, after))
        print(case, a, b, a-b)
    print("PASS 20 native menu states, 10 complete new accessibility labels")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, default=ROOT / "baseline", help="Directory containing 1.30.0 sources")
    parser.add_argument("--output", type=Path, help="New directory for PNG previews")
    parser.add_argument("--native", action="store_true", help="Also show each version's temporary status item on this Mac")
    args = parser.parse_args()
    if not (args.baseline / "MenuDisplay.swift").exists():
        parser.error("Supply --baseline or use the standalone meter replay archive")
    if args.output:
        args.output.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory() as d:
        temp = Path(d)
        env = dict(os.environ, HOME=d, CODEX_HOME=d, TZ="Asia/Shanghai")
        native = []
        for name, src in (("before", args.baseline.resolve()), ("after", ROOT)):
            print(name, flush=True)
            work = temp / name
            work.mkdir()
            previews = (args.output or temp / "renders") / name
            previews.mkdir(parents=True)
            prepare(work, src, name == "before")
            run(work, env, name == "before", False, previews)
            if args.native:
                native.append(run(work, env, name == "before", True, previews))
        if args.native:
            summary(native)


if __name__ == "__main__":
    main()
