#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 更新の一覧 dist/appcast.xml を作り、更新に使う zip に EdDSA の署名を付ける (#85)。アプリはこれを
# 最新の Release から読んで、新しい版を知る。
#
#   SPARKLE_PRIVATE_KEY=<秘密鍵> scripts/make-appcast.sh VERSION NOTES.md
#
# dist/mokumesh-<VERSION>.zip を使う。NOTES.md は、更新の窓に出す変更点 (release.sh changes の出力)。
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:?使い方: make-appcast.sh <版> <変更内容>}"
notes="${2:?使い方: make-appcast.sh <版> <変更内容>}"
: "${SPARKLE_PRIVATE_KEY:?更新の署名に使う秘密鍵が無い (docs/release.md)}"
releases=https://github.com/mokume-metal/mokumesh/releases
name="mokumesh-$version"
appcast=dist/appcast.xml

# フォルダの中の zip をすべて載せる道具なので、この版だけを入れる
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "dist/$name.zip" "$work/"
cp "$notes" "$work/$name.md"
rm -f "$appcast"
# 秘密鍵は引数に書かない (プロセスの一覧から読める)
printf '%s\n' "$SPARKLE_PRIVATE_KEY" |
    App/.build/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - \
        --download-url-prefix "$releases/download/v$version/" --link "$releases/tag/v$version" \
        --embed-release-notes --maximum-deltas 0 -o "$appcast" "$work"

# アプリの公開鍵と秘密鍵の組が違っても、道具は警告だけで通り、署名の無い一覧を作る。
# そのまま出すと、配ったアプリはこの版を断る
for part in "<sparkle:shortVersionString>$version</sparkle:shortVersionString>" 'sparkle:edSignature="' \
    "url=\"$releases/download/v$version/$name.zip\""; do
    if ! grep -qF "$part" "$appcast"; then
        echo "更新の一覧に $part が無い。アプリの SUPublicEDKey と秘密鍵の組を確かめる (docs/release.md)" >&2
        rm -f "$appcast"
        exit 1
    fi
done
echo "$appcast"
