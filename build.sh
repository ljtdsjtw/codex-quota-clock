#!/bin/zsh
set -eu
release=false
standalone=false
if [[ "${1:-}" == "--local" ]]; then
    [[ $# == 2 && "$2" == *.app ]] || { print -u2 '用法：./build.sh --local 输出路径.app'; exit 1; }
    standalone=true
    destination="${2:a}"
    if [[ -e "$destination" || -L "$destination" ]]; then
        print -u2 '请选择尚未使用的 .app 路径。'
        exit 1
    fi
elif [[ "${1:-}" == "--release" ]]; then
    [[ $# == 2 && "$2" == *.zip ]] || { print -u2 '用法：./build.sh --release 输出文件.zip'; exit 1; }
    release=true
    output="${2:a}"
else
    [[ $# -le 1 ]] || { print -u2 '用法：./build.sh [目标路径.app]'; exit 1; }
    destination="${1:-$HOME/Applications/Codex 额度时钟.app}"
    destination="${destination:a}"
fi

cd "${0:A:h}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
kit="$stage/CodexQuotaClock"
mkdir -p "$kit/bin" "$kit/guard"
cp -p packaging/install.command packaging/version.txt "$kit/"
cp guard/quota_guard.py "$kit/guard/"
cp token_history.py "$kit/"
xcrun swift packaging/MakeIcon.swift "$kit/AppIcon.icns"

compile() {
    local out="$2" triple="${1}-apple-macos14.0"
    mkdir -p "$out"
    local -a flags=()
    if [[ "$standalone" == true ]]; then flags=(-D LOCAL_BUILD); fi
    xcrun swiftc -O -target "$triple" "${flags[@]}" -parse-as-library App.swift Panel.swift SavedResetPanel.swift MenuDisplay.swift WeekMeter.swift ProtectionPanel.swift QuotaAlerts.swift QuotaAlertPanel.swift \
        Protection.swift ServiceCommand.swift RefreshPolicy.swift Quota.swift QuotaReport.swift Shared.swift QuotaSummary.swift Ticker.swift History.swift WeekInspector.swift WeekRange.swift WeekRangePanel.swift ReadingCSV.swift WeeklyBudget.swift LiveFee.swift ImpactAmount.swift \
        APICreditLedger.swift APICreditSync.swift APICreditPanel.swift TokenHistory.swift TokenHistoryPanel.swift TokenConsumptionCurve.swift \
        -o "$out/QuotaClock"
    if [[ "$standalone" == true ]]; then return; fi
    xcrun swiftc -O -target "$triple" -parse-as-library -application-extension -Xlinker -e \
        -Xlinker _NSExtensionMain Widget.swift Shared.swift QuotaSummary.swift Ticker.swift APICreditLedger.swift APICreditWidget.swift -o "$out/QuotaWidget"
}

if [[ "$release" == true ]]; then
    compile arm64 "$stage/arm64"
    compile x86_64 "$stage/x86_64"
    for binary in QuotaClock QuotaWidget; do
        xcrun lipo -create "$stage/arm64/$binary" "$stage/x86_64/$binary" -output "$kit/bin/$binary"
        xcrun lipo "$kit/bin/$binary" -verify_arch arm64 x86_64
    done
    cp LICENSE "$kit/"
    cp packaging/INSTALL.md "$kit/"
    mkdir -p "${output:h}"
    ditto -c -k --norsrc --noextattr --noacl --keepParent "$kit" "$output"
else
    compile "$(uname -m)" "$kit/bin"
    if [[ "$standalone" == true ]]; then
        /usr/bin/python3 -I -B packaging/make-local.py "$kit/bin/QuotaClock" "$destination"
    else
        "$kit/install.command" "$destination"
    fi
fi
