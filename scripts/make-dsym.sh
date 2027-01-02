#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# クラッシュの記録から行を調べるための dSYM を作り、zip にする。使い方は docs/release.md。
#
#   scripts/make-dsym.sh <組み立てたままの実行ファイル> <配る実行ファイル> <出力する zip>
#
# 配る実行ファイルと対になっていて、行を調べられるときだけ、zip を残す。
set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "使い方: make-dsym.sh <組み立てたままの実行ファイル> <配る実行ファイル> <出力する zip>" >&2
    exit 1
fi
built="$1"
shipped="$2"
zip="$3"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
dsym="$work/$(basename "$shipped").dSYM"
rm -f "$zip"

# 「UUID (アーキテクチャ)」を並べる
uuids() {
    xcrun dwarfdump --uuid "$1" | awk '{ print $2, $3 }' | sort
}

xcrun dsymutil "$built" -o "$dsym"
expected="$(uuids "$shipped")"
actual="$(uuids "$dsym")"
if [[ -z $expected || $expected != "$actual" ]]; then
    echo "dSYM の UUID が、配る実行ファイルと合わない (配るもの: ${expected:-無し}、dSYM: ${actual:-無し})" >&2
    exit 1
fi
# dsymutil は、デバッグ情報が無くても、UUID だけが合う空の dSYM を作って成功で終わる。
# grep -q は途中で読むのをやめ、dwarfdump を失敗させるので使わない
if ! xcrun dwarfdump --debug-line "$dsym" | grep -F 'name: "' >/dev/null; then
    echo "dSYM に行の情報が無い: $built" >&2
    exit 1
fi

ditto -c -k --keepParent "$dsym" "$zip"
echo "$zip"
