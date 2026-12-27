#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
target="$stage/本机 额度时钟.app"
export HOME="$stage" CODEX_HOME="$stage"
export SWIFT_MODULECACHE_PATH="$stage/modules" CLANG_MODULE_CACHE_PATH="$stage/modules"
printf 'keep\n' > "$stage/existing.app"
ln -s "$stage/missing" "$stage/symlink.app"
for name in existing.app symlink.app; do
    if ./build.sh --local "$stage/$name" > "$stage/log" 2>&1; then exit 1; fi
    grep -q '尚未使用' "$stage/log"
done
[[ -L "$stage/symlink.app" && "$(<"$stage/existing.app")" == keep ]]
./build.sh --local "$target"
codesign --verify --strict --deep "$target"
codesign -dv "$target" >"$stage/signature" 2>&1
grep -q '^Signature=adhoc$' "$stage/signature"
binary="$target/Contents/MacOS/QuotaClock"
xcrun lipo "$binary" -verify_arch "$(uname -m)"
/usr/bin/python3 -IB - "$target" <<'PY'
from pathlib import Path
import plistlib
import subprocess
import sys

root = Path(sys.argv[1]) / "Contents"
version, build = Path("packaging/version.txt").read_text().split()
manifest = plistlib.loads((root / "Info.plist").read_bytes())
assert manifest["CFBundleIdentifier"].endswith(".local") and "QuotaGroup" not in manifest
assert manifest["CFBundleVersion"] == build and manifest["CFBundleShortVersionString"] == version
assert not (root / "PlugIns").exists() and not (root / "Resources/quota_guard.py").exists()
assert (root / "Resources/token_history.py").read_bytes() == Path("token_history.py").read_bytes()
assert manifest["CFBundleIconFile"] == "AppIcon.icns"
icon = (root / "Resources" / manifest["CFBundleIconFile"]).read_bytes()
assert icon[:4] == b"icns" and int.from_bytes(icon[4:8], "big") == len(icon) > 1024
binary = root / "MacOS/QuotaClock"
out = subprocess.check_output([binary, "--version"], text=True, timeout=5)
assert out.strip() == manifest["CFBundleName"] + " " + version
assert subprocess.run([binary, "--quota-feed"], input=b"", timeout=5).returncode == 64
print("OK", out.strip(), "standalone bundle, signature, path collision, isolation")
PY
python3 -I -B tests/ReportCheck.py "$binary"
