#!/bin/zsh
# Offline and synthetic tests only. Never invokes the live guard process test.
set -euo pipefail
cd "${0:A:h:h}"
mode="${1:---offline}"
case "$mode" in
  --offline|--package) ;;
  *) print -u2 "Usage: tests/check-all.sh [--offline|--package]"; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" CODEX_HOME="$work" TZ=Asia/Shanghai
export SWIFT_MODULECACHE_PATH="$work/modules" CLANG_MODULE_CACHE_PATH="$work/modules" CLOCK_BENCH=1
export PYTHONDONTWRITEBYTECODE=1
version=$(cut -d' ' -f1 packaging/version.txt)
zsh tests/offline-check.sh "../预览-v${version%.*}"
zsh tests/DailyCheck.sh
python3 -I -B tests/ReportCheck.py
python3 -B tests/reader_integration.py
python3 -B tests/verify_polling.py
python3 -B tests/history_bridge.py
python3 -B tests/lineage_bench.py --size 2097152
python3 -B tests/lineage_bench.py --depth 3 --size 5242880
python3 -B tests/index_job.py
python3 -B tests/reopen_index.py --require-reuse
python3 -B tests/DesktopCheck.py
python3 -B tests/InspectCheck.py
python3 -B tests/credit_check.py
python3 -B tests/CurveCheck.py
python3 -B tests/ConversationCheck.py
python3 -B tests/ContrastCheck.py
python3 -B tests/BudgetCheck.py
python3 -B tests/IssuesCheck.py
python3 -B tests/IconCheck.py
python3 -I -B tests/SettingsCheck.py
python3 -B tests/WidgetCheck.py
python3 -B tests/GrantTileCheck.py
if [[ "$mode" == "--package" ]]; then
    zsh tests/local-check.sh
    zsh tests/release-check.sh "$work/release.zip"
fi
print 'Clock checks passed.'
