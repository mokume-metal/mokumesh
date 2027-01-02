#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 配布するものを作る。
#   dist/mokumesh.dmg                   手で入れる人に渡す
#   dist/mokumesh-<VERSION>.zip         アプリの更新に使う
#   dist/mokumesh-<VERSION>.dSYM.zip    クラッシュの記録を調べるときに使う
# 署名・公証・Gatekeeper の判定まで行う。
#
#   VERSION            版 (例 0.1.0)
#   SIGN_IDENTITY      Developer ID の証明書の名前
#   SPARKLE_PUBLIC_KEY 更新の署名を確かめる公開鍵。無いと、更新の起きない版ができる
#   NOTARY_KEY_PATH    App Store Connect の API キー (.p8) の場所
#   NOTARY_KEY_ID      そのキーの ID
#   NOTARY_ISSUER_ID   発行者の ID
set -euo pipefail
cd "$(dirname "$0")/.."

for name in VERSION SIGN_IDENTITY SPARKLE_PUBLIC_KEY NOTARY_KEY_PATH NOTARY_KEY_ID NOTARY_ISSUER_ID; do
    if [[ -z ${!name:-} ]]; then
        echo "$name が要る" >&2
        exit 1
    fi
done

notary=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
app=dist/mokumesh.app
upload=dist/notarization.zip
dmg=dist/mokumesh.dmg
zip="dist/mokumesh-$VERSION.zip"

notarize() {
    local result=dist/notarization.json submitted=0 status id
    rm -f "$result"
    # 断られても終了コードが 0 のことがあるので、結果の status で判断する
    xcrun notarytool submit "$1" "${notary[@]}" --wait --timeout 30m --output-format json >"$result" || submitted=$?
    status="$(plutil -extract status raw -o - "$result" 2>/dev/null || true)"
    if [[ $submitted -ne 0 || $status != Accepted ]]; then
        echo "公証が通らなかった: $1 (終了コード $submitted、status: ${status:-不明})" >&2
        cat "$result" >&2
        if id="$(plutil -extract id raw -o - "$result" 2>/dev/null)"; then
            xcrun notarytool log "$id" "${notary[@]}" >&2 || true
        fi
        exit 1
    fi
}

./scripts/build-app.sh "$VERSION"
./scripts/check-launch.sh

echo "== アプリの公証"
rm -f "$upload" "$zip" "$dmg"
ditto -c -k --keepParent "$app" "$upload"
notarize "$upload"

# 公証のチケットをアプリに付け、オフラインの Mac でも開けるようにする
xcrun stapler staple "$app"
spctl --assess --type execute --verbose "$app"

ditto -c -k --keepParent "$app" "$zip"

# チケットの付いたアプリを入れてから、dmg も公証する。中のアプリだけでは、dmg を開くときに確かめてもらえない
echo "== dmg の公証"
./scripts/make-dmg.sh "$app" "$dmg"
codesign --sign "$SIGN_IDENTITY" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"

mv dist/mokumesh.dSYM.zip "dist/mokumesh-$VERSION.dSYM.zip"
printf '%s\n' "$dmg" "$zip"
