#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 手で入れる人に渡す dmg を作る。開いたウィンドウで、アプリを「アプリケーション」へドラッグしてもらう。
# 署名と公証は package-release.sh が行う。Python 3.11 以上が要る。
#
#   scripts/make-dmg.sh [<アプリ> [<出力先>]]
set -euo pipefail
cd "$(dirname "$0")/.."

app="${1:-dist/mokumesh.app}"
dmg="${2:-dist/mokumesh.dmg}"
work="$(mktemp -d)"
mounted=""
cleanup() {
    [[ -z $mounted ]] || hdiutil detach -quiet -force "$work/mount" || true
    rm -rf "$work"
}
trap cleanup EXIT

python3 -m venv "$work/venv"
"$work/venv/bin/pip" install --quiet --disable-pip-version-check --require-hashes --only-binary :all: \
    -r scripts/dmg/requirements.txt
swift scripts/dmg/background.swift "$work"

rm -f "$dmg"
"$work/venv/bin/dmgbuild" -s scripts/dmg/settings.py -D app="$app" -D background="$work/background.png" \
    mokumesh "$dmg" >/dev/null

# 開いて、入れるのに要るものが揃っているか確かめる
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$dmg"
mounted=yes
codesign --verify --strict --deep "$work/mount/$(basename "$app")"
if [[ $(readlink "$work/mount/アプリケーション") != /Applications ]]; then
    echo "dmg に「アプリケーション」への入口が無い" >&2
    exit 1
fi
for part in .DS_Store .background.tiff; do
    if [[ ! -s "$work/mount/$part" ]]; then
        echo "dmg に $part が無い" >&2
        exit 1
    fi
done
# 名前の綴りが合わないと、アイコンが矢印から外れた所に並ぶ
"$work/venv/bin/python" - "$work/mount" <<'EOF'
import os, sys
from ds_store import DSStore

root = sys.argv[1]
with DSStore.open(os.path.join(root, ".DS_Store"), "r") as store:
    placed = {entry.filename for entry in store if entry.code == b"Iloc"}
missing = [name for name in os.listdir(root) if not name.startswith(".") and name not in placed]
if missing:
    sys.exit(f"dmg の中に、位置の決まっていないものがある: {missing}")
EOF
echo "$dmg"
