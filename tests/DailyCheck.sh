#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
out="${PWD:h}/今日预览"
mkdir -p "$out"
work=$(mktemp -d "$out/.daily.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export HOME="$work" CODEX_HOME="$work" TZ=Asia/Shanghai
export SWIFT_MODULECACHE_PATH="$work/modules" CLANG_MODULE_CACHE_PATH="$work/modules"
setopt extendedglob
sources=(*.swift~App.swift)
xcrun swiftc -parse-as-library -D OFFLINE_PREVIEW "${sources[@]}" tests/Daily*.swift -o "$work/Daily"
"$work/Daily" "$out"
