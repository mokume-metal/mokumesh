#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# mokumesh.app を組み、DMG に包む。ローカル (make dmg) と CI (release.yml) の唯一の入口で、
# CI はこれを呼ぶだけにする (ローカルと CI の乖離を作らない。mokume の ADR-0001 原則 8)。
#
#   scripts/build-dmg.sh [VERSION]     既定は 0.0.0-dev。出力は dist/mokumesh-<VERSION>.dmg
#
# 既定では ad-hoc 署名 (`-`) だけを付け、更新 (Sparkle) も起こさない。配る版にするのは次の環境変数で、
# Release のジョブだけが全部を渡す (値の作り方は docs/release.md)。
#
#   SIGN_IDENTITY        Developer ID Application の名前。hardened runtime も有効にする
#   NOTARY_KEY_PATH      App Store Connect の Team API キー (.p8)。渡すと DMG を公証する
#   NOTARY_KEY_ID        その Key ID
#   NOTARY_ISSUER_ID     その Issuer ID
#   SPARKLE_PUBLIC_KEY   更新の署名を確かめる EdDSA の公開鍵。渡すと、アプリが更新を確かめる
#   SPARKLE_FEED_URL     更新の一覧の置き場。試すときだけ差し替える
set -euo pipefail

VERSION="${1:-${VERSION:-0.0.0-dev}}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
# 配った版に焼き込まれるので、動かさない。latest は、prerelease でない最新の Release を指す
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-https://github.com/mokume-metal/mokumesh/releases/latest/download/appcast.xml}"
BUNDLE_ID="io.github.mokume-metal.mokumesh"
# 床は Package.swift の platforms と同じ (mokume の ADR-0009)
MINIMUM_SYSTEM="26.0"

# Info.plist に載るので、版として読めない綴りは先に止める
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "版の綴りとして読めない: $VERSION (例 0.1.0)" >&2
    exit 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/mokumesh.app"
DMG="$DIST/mokumesh-$VERSION.dmg"

cd "$ROOT"
swift build -c release --package-path App --product mokumesh
BIN="$(swift build -c release --package-path App --show-bin-path)"

rm -rf "$APP" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
cp "$BIN/mokumesh" "$APP/Contents/MacOS/mokumesh"
# framework を macOS の形 (実体は Versions/A、他はそこを指す symlink) に組み直して写す。
# mokume-syphon の Release の zip は symlink を潰して焼かれており (v0.3.0 時点)、
# Versions/Current と最上位の Headers などが実体の写しになっている。そのままだと
# codesign が「bundle format is ambiguous」で署名を拒む
FRAMEWORK="$APP/Contents/Frameworks/Syphon.framework"
mkdir -p "$FRAMEWORK/Versions"
ditto "$BIN/Syphon.framework/Versions/A" "$FRAMEWORK/Versions/A"
rm -rf "$FRAMEWORK/Versions/A/_CodeSignature" "$FRAMEWORK/Versions/A/Headers" "$FRAMEWORK/Versions/A/Modules"
ln -s A "$FRAMEWORK/Versions/Current"
ln -s Versions/Current/Syphon "$FRAMEWORK/Syphon"
ln -s Versions/Current/Resources "$FRAMEWORK/Resources"

# Sparkle は symlink の揃った形で配られるので、そのまま写す。外すのは、使わない口と、サンドボックスの
# アプリだけが要る XPC サービス
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$BIN/Sparkle.framework" "$SPARKLE"
for name in XPCServices Headers PrivateHeaders Modules; do
    rm -rf "${SPARKLE:?}/$name" "$SPARKLE/Versions/B/$name"
done
# 再配布の条件として、ライセンスの文を添える
mkdir -p "$APP/Contents/Resources/Licenses"
cp App/.build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Licenses/Sparkle.txt"

# SwiftPM が付ける rpath は @loader_path (bin path に framework が並ぶ前提) だけなので、
# .app の中の Frameworks を引けるように足す
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/mokumesh"

# CFBundleVersion は数字とドットしか許されないので、-dev などの後ろを落とす
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>ja</string>
    <key>CFBundleExecutable</key><string>mokumesh</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>mokumesh</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>${VERSION%%-*}</string>
    <key>LSMinimumSystemVersion</key><string>$MINIMUM_SYSTEM</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
if [[ -n "$SPARKLE_PUBLIC_KEY" ]]; then
    # 確認は尋ねずに始め、入れるのは必ず人に選ばせる
    plutil -insert SUFeedURL -string "$SPARKLE_FEED_URL" "$APP/Contents/Info.plist"
    plutil -insert SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"
    plutil -insert SUEnableAutomaticChecks -bool YES "$APP/Contents/Info.plist"
    plutil -insert SUAllowsAutomaticUpdates -bool NO "$APP/Contents/Info.plist"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# 内側から外側へ署名する (--deep は使わない — 何に署名したかが読めなくなる)。
# install_name_tool で実行ファイルの署名は壊れているので、ここで付け直す
SIGN=(codesign --force --sign "$SIGN_IDENTITY")
# hardened runtime は公証の条件だが、同じ Team の署名の無い framework を読ませないので、
# ad-hoc では有効にしない (Syphon と Sparkle を読めずに落ちる)
if [[ "$SIGN_IDENTITY" != - ]]; then SIGN+=(--options runtime --timestamp); fi
"${SIGN[@]}" "$FRAMEWORK"
"${SIGN[@]}" "$SPARKLE/Versions/B/Autoupdate"
"${SIGN[@]}" "$SPARKLE/Versions/B/Updater.app"
"${SIGN[@]}" "$SPARKLE"
"${SIGN[@]}" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict "$APP"

# DMG の中身: .app と /Applications への symlink (ドラッグで入れられるように)
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/mokumesh.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "mokumesh $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

if [[ "$SIGN_IDENTITY" != - ]]; then codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"; fi
if [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    notary=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    result="$(xcrun notarytool submit "$DMG" "${notary[@]}" --wait --output-format json)"
    if [[ "$(plutil -extract status raw -o - - <<<"$result")" != Accepted ]]; then
        echo "公証が通らなかった: $result" >&2
        xcrun notarytool log "$(plutil -extract id raw -o - - <<<"$result")" "${notary[@]}" >&2
        exit 1
    fi
    xcrun stapler staple "$DMG" >/dev/null
    spctl --assess --type open --context context:primary-signature "$DMG"
fi

echo "$DMG"
