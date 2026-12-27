#!/bin/zsh
# Builds and audits the kit without executing its installer.
set -euo pipefail
[[ $# == 1 && "$1" == *.zip ]] || { print -u2 'Usage: tests/release-check.sh output.zip'; exit 2; }
zip="${1:a}"
if [[ -e "$zip" || -L "$zip" ]]; then
    print -u2 '请选择尚未使用的 .zip 路径。'
    exit 1
fi
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" CODEX_HOME="$work"
export SWIFT_MODULECACHE_PATH="$work/modules" CLANG_MODULE_CACHE_PATH="$work/modules"
./build.sh --release "$zip"
ditto -x -k "$zip" "$work/check"
kit="$work/check/CodexQuotaClock"
for binary in QuotaClock QuotaWidget; do
    test -x "$kit/bin/$binary"
    xcrun lipo "$kit/bin/$binary" -verify_arch arm64 x86_64
done
test -x "$kit/install.command"
zsh -n "$kit/install.command"
for f in LICENSE token_history.py guard/quota_guard.py; do cmp "$kit/$f" "$f"; done
for f in install.command INSTALL.md version.txt; do cmp "$kit/$f" "packaging/$f"; done
/usr/bin/python3 -IB - "$zip" <<'PY'
import sys
from zipfile import ZipFile
with ZipFile(sys.argv[1]) as z:
    assert not z.testzip()
    files = [item.filename for item in z.infolist() if not item.is_dir()]
    expected = {"bin/QuotaClock","bin/QuotaWidget","install.command","version.txt",
                "AppIcon.icns","LICENSE","token_history.py","guard/quota_guard.py","INSTALL.md"}
    assert sorted(files) == sorted("CodexQuotaClock/" + f for f in expected), files
    icon = z.read("CodexQuotaClock/AppIcon.icns")
    assert icon[:4] == b"icns" and int.from_bytes(icon[4:8], "big") == len(icon) > 1024
print("OK universal macOS release kit, 9 files, installer not run")
PY
shasum -a 256 "$zip"
