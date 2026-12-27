#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" CODEX_HOME="$tmp" SWIFT_MODULECACHE_PATH="$tmp/modules" CLANG_MODULE_CACHE_PATH="$tmp/modules"
print 'try AlertTests.run()' > "$tmp/main.swift"
xcrun swiftc -D OFFLINE_PREVIEW Shared.swift QuotaAlerts.swift tests/AlertTests.swift "$tmp/main.swift" -o "$tmp/replay"
"$tmp/replay"
