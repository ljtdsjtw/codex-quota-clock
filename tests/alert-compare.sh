#!/bin/zsh
# Point this at a v1.28.0 source tree, or use the copy in the replay ZIP.
set -euo pipefail
old="${1:-${0:A:h:h}/legacy}"
old="${old:a}"
cd "${0:A:h:h}"
[[ -r "$old/Shared.swift" && -r "$old/QuotaAlerts.swift" ]] || {
    print -u2 'Usage: zsh tests/alert-compare.sh path/to/v1.28.0'
    exit 2
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" CODEX_HOME="$work" SWIFT_MODULECACHE_PATH="$work/modules" CLANG_MODULE_CACHE_PATH="$work/modules"
print 'try AlertMatrix.run()' > "$work/main.swift"
xcrun swiftc -D OFFLINE_PREVIEW -D LEGACY_ALERT_RULES "$old/Shared.swift" "$old/QuotaAlerts.swift" \
    tests/AlertMatrix.swift "$work/main.swift" -o "$work/old"
"$work/old"
xcrun swiftc -D OFFLINE_PREVIEW Shared.swift QuotaAlerts.swift tests/AlertMatrix.swift "$work/main.swift" -o "$work/new"
"$work/new"
