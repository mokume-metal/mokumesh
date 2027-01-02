#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 更新の一覧 (appcast) を作り、DMG に EdDSA の署名を付ける (#85)。build-dmg.sh の後に呼ぶ。
#
#   SPARKLE_PRIVATE_KEY=<秘密鍵> scripts/make-appcast.sh VERSION [NOTES.md]
#
# 出力は dist/appcast.xml。載せるのはこの版だけで、アプリはこれを最新の Release から読む。
# NOTES.md は、更新の窓に出す変更点。
set -euo pipefail

VERSION="${1:?版を渡す (例 0.1.0)}"
NOTES="${2:-}"
: "${SPARKLE_PRIVATE_KEY:?更新の署名に使う秘密鍵が無い (docs/release.md)}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPOSITORY="https://github.com/mokume-metal/mokumesh"
NAME="mokumesh-$VERSION"
OUTPUT="$ROOT/dist/appcast.xml"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$ROOT/dist/$NAME.dmg" "$WORK/"
if [[ -n "$NOTES" ]]; then cp "$NOTES" "$WORK/$NAME.md"; fi

rm -f "$OUTPUT"
# 秘密鍵は引数に書かない (プロセスの一覧から読める)
"$ROOT/App/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" --ed-key-file - \
    --download-url-prefix "$REPOSITORY/releases/download/v$VERSION/" \
    --link "$REPOSITORY/releases/tag/v$VERSION" \
    --embed-release-notes --maximum-deltas 0 -o "$OUTPUT" "$WORK" <<<"$SPARKLE_PRIVATE_KEY"

# アプリの公開鍵と秘密鍵の組が違っても、generate_appcast は警告だけで通り、署名の無い一覧を作る。
# そのまま出すと、配ったアプリはこの版を断る
if ! grep -q 'sparkle:edSignature=' "$OUTPUT"; then
    echo "一覧に署名が入らなかった。アプリの SUPublicEDKey と秘密鍵の組が違う" >&2
    exit 1
fi
echo "$OUTPUT"
