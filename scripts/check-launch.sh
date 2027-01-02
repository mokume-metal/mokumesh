#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 組み立てた dist/mokumesh.app が起動するかを確かめる。
#
# 起動しない版が自動の更新で入ると、アプリの中からは直せなくなる。
# 同梱や署名の誤りは、組み立てと署名の検査を通っても、起動したときに初めて現れる。
set -euo pipefail
cd "$(dirname "$0")/.."

app="${1:-dist/mokumesh.app}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 動いている mokumesh の受け口を奪わないように、別のチャンネルで開く
"$app/Contents/MacOS/mokumesh" --channel launch-check >"$work/log" 2>&1 &
pid=$!
sleep 5
if ! kill -0 "$pid" 2>/dev/null; then
    status=0
    wait "$pid" || status=$?
    echo "起動してすぐに終わった (終了コード $status): $app" >&2
    cat "$work/log" >&2
    exit 1
fi
kill "$pid"
wait "$pid" 2>/dev/null || true
echo "起動した: $app"
