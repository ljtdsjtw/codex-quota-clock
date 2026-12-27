"""Compare the two macOS amount views with synthetic prices, offline."""
import argparse
import hashlib
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent
FAMILIES = ("idle", "single", "single", "pair", "single", "many", "carry", "single", "idle")
LABELS = ("before", "after")


def instrument(source, label):
    # Only the validation executable gets these counters.
    if label == "before":
        patches = [("            AmountRow(before:", "            let _ = (Counters.rowCalls.withLock { $0 += 1 })\n")]
    else:
        patches = [
            ("        let font = Face(", "        Counters.stage = stage\n        Counters.builds += 1\n"),
            ("        let image = render.cgImage", "        Counters.masks += 1\n"),
        ]
    for needle, prefix in patches:
        if source.count(needle) != 1:
            raise ValueError(f"{label}: expected one match for {needle.strip()}")
        source = source.replace(needle, prefix + needle)
    return source


def compile_test(path, label, temp, env, verify):
    flags = []
    work = temp / label
    if verify:
        source = work / "Validation.swift"
        source.write_text(instrument(path.read_text(), label))
        flags = ["-D", "OFFLINE_PREVIEW", TESTS / "AmountFrames.swift"]
        if label == "after":
            flags.extend(["-D", "LAYER_MOTION"])
        path = source
    binary = work / ("validation" if verify else "timed")
    subprocess.run(["xcrun", "swiftc", "-O", "-parse-as-library", "-module-cache-path",
                    temp / "modules", *flags, path, TESTS / "AmountRuntime.swift", "-o", binary],
                   check=True, env=env)
    return binary


def output(binary, env, *args):
    return subprocess.check_output([binary, *args], text=True, env=env, timeout=45).splitlines()


def check_frames(dirs, sizes):
    if sizes[0] != sizes[1] or len(sizes[0]) != 8:
        raise ValueError("Different layouts or missing scenarios")
    count = 0
    print("case width height max_frame_mean_8bit start_peak final_equal")
    for line in sizes[0]:
        case, width, height = line.split()
        n = int(width) * int(height)
        worst = 0
        first = None
        for i in range(21):
            a, b = ((folder / f"{case}-{i}.raw").read_bytes() for folder in dirs)
            if len(a) != n * 4 or len(a) != len(b):
                raise ValueError("Truncated pixels")
            if i == 20 and a != b:
                raise ValueError(f"{case}: different settled image")
            distances = [max(abs(x - y) for x, y in zip(a[j:j + 4], b[j:j + 4]))
                         for j in range(0, len(a), 4)]
            if i == 0:
                first = max(distances)
            worst = max(worst, sum(distances) / n)
            count += 1
        print(case, width, height, f"{worst:.3f}", first, "yes")
    print(f"PASS {count} phase pairs, 8 identical settled images", flush=True)


def compare(binaries, env, pairs):
    readings = {label: {group: [] for group in set(FAMILIES)} for label in LABELS}
    print("pair renderer step group cpu_ms wall_s")
    for pair in range(1, pairs + 1):
        for name in (LABELS if pair % 2 else LABELS[::-1]):
            rows = output(binaries[name], env)
            if len(rows) != len(FAMILIES):
                raise ValueError("Incomplete run")
            for i, (row, family) in enumerate(zip(rows, FAMILIES), 1):
                step, ms, wall = row.split()
                if int(step) != i or not (0.99 <= float(wall) < 1.20):
                    raise ValueError(f"Timing interrupted at {row}")
                readings[name][family].append(float(ms))
                print(pair, name, step, family, ms, wall)
            print(flush=True)
    print("group samples_per_renderer median_before_ms median_after_ms delta_percent")
    for group in dict.fromkeys(FAMILIES):
        a, b = (median(readings[k][group]) for k in LABELS)
        print(group, len(readings["before"][group]), f"{a:.3f} {b:.3f} {100 * (b / a - 1):+.1f}%")
    print(f"PASS {pairs} pairs, {2 * pairs * len(FAMILIES)} one-second intervals")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, default=ROOT / "baseline" / "ImpactAmount.swift",
                        help="Path to v1.29.0 ImpactAmount.swift")
    parser.add_argument("--pairs", type=int, default=4, help="Even number of alternating pairs")
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    if args.pairs < 2 or args.pairs % 2:
        parser.error("--pairs needs an even number >= 2")
    if not args.baseline.is_file():
        parser.error("Specify --baseline or use the self-contained motion replay archive")
    with tempfile.TemporaryDirectory() as name:
        temp = Path(name)
        env = dict(os.environ, HOME=name, CODEX_HOME=name, SWIFT_DETERMINISTIC_HASHING="1")
        sizes, dirs, timed = [], [], {}
        for label, source in zip(LABELS, (args.baseline.resolve(), ROOT / "ImpactAmount.swift")):
            folder = temp / label
            folder.mkdir()
            dirs.append(folder)
            print(label, "SHA256", hashlib.sha256(source.read_bytes()).hexdigest(), flush=True)
            probe = compile_test(source, label, temp, env, True)
            sizes.append(output(probe, env, folder))
            print("step row_calls builds masks pieces active_tracks remaining")
            for row in output(probe, env):
                print(row)
            if not args.verify_only:
                timed[label] = compile_test(source, label, temp, env, False)
        check_frames(dirs, sizes)
        print("PASS motion and layer lifetime checks", flush=True)
        if not args.verify_only:
            compare(timed, env, args.pairs)


if __name__ == "__main__":
    main()
