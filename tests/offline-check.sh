#!/bin/zsh
set -eu
out="${1:?Specify a directory for PNG previews}"
out="${out:a}"
cd "${0:A:h:h}"
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" CODEX_HOME="$work" TZ=Asia/Shanghai
export SWIFT_MODULECACHE_PATH="$work/modules" CLANG_MODULE_CACHE_PATH="$work/modules"
setopt extendedglob
sources=(*.swift~App.swift)
xcrun swiftc -parse-as-library -D OFFLINE_PREVIEW "${sources[@]}" tests/OfflinePreview.swift tests/QuotaTests.swift tests/ArchiveTests.swift tests/ChartTests.swift tests/ChangeTests.swift tests/ArchiveBench.swift tests/CheckpointTests.swift tests/MenuTests.swift tests/BudgetTests.swift tests/MotionTests.swift tests/RefreshTests.swift tests/AlertTests.swift tests/AlertMatrix.swift tests/AlertIntegration.swift tests/ServiceTests.swift tests/RangeTests.swift tests/AccountTests.swift tests/ExportTests.swift tests/IndexTests.swift tests/AmountTests.swift tests/RecoveryTests.swift tests/AccountDayTests.swift tests/WakeTests.swift tests/ReserveTests.swift tests/LoginTests.swift -o "$work/preview"
"$work/preview" "$out"
python3 -B tests/csv_readback.py "$work/preview"
if [[ "${CLOCK_BENCH:-0}" == 1 ]]; then "$work/preview" --archive-bench; fi
xcrun swiftc Shared.swift APICreditLedger.swift tests/CreditBalanceTests.swift -o "$work/credits"
"$work/credits"
python3 -B tests/test_token_history.py
python3 -B tests/test_history_integrity.py
python3 -B tests/test_input_cache.py
(cd guard && python3 -B -m unittest \
    test_sample_validation test_guard_control \
    test_quota_guard.TestGuard.test_threshold_changes_accounts_and_resets \
    test_quota_guard.TestGuard.test_disabling_during_fetch_never_interrupts \
    test_quota_guard.TestGuard.test_unavailable_quota_and_non_chat_helpers \
    test_quota_guard.TestGuard.test_excludes_owned_stdio_connection_in_a_renamed_app)
