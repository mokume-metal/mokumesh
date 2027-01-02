#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# scripts/release.sh のテスト。一時的なリポジトリに履歴を作って確かめる。
set -euo pipefail
release="$(cd "$(dirname "$0")/.." && pwd)/release.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 手元の git の設定 (署名やフック) と、実際のリポジトリに影響されないようにする
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GITHUB_REPOSITORY

failures=0
number=0

# 新しいリポジトリを作る。引数はコミットの題。`tag:` で始まるものは、その位置にタグを打つ
history() {
    number=$((number + 1))
    cd "$work"
    git init -q "repo$number"
    cd "repo$number"
    local entry
    for entry in "$@"; do
        case "$entry" in
            tag:*) git tag "${entry#tag:}" ;;
            *) git commit -q --allow-empty -m "$entry" ;;
        esac
    done
}

check() {
    if [[ $2 == "$3" ]]; then return; fi
    failures=$((failures + 1))
    printf '失敗: %s\n  期待: %s\n  実際: %s\n' "$1" "$2" "$3" >&2
}

expect_version() {
    local name="$1" expected="$2"
    shift 2
    history "$@"
    check "$name" "$expected" "$("$release" next-version)"
}

expect_failure() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then check "$name" "失敗して終わる" "成功した"; fi
}

expect_version "最初の版" v0.1.0 "feat: 作る"
expect_version "最初でも、見える変更が無ければ出さない" "" "chore: 土台" "docs: 説明"
expect_version "前の版から何も無ければ出さない" "" "feat: 作る" tag:v0.1.0
expect_version "見えない変更だけなら出さない" "" "feat: 作る" tag:v0.1.0 "ci: 直す" "chore(deps): 上げる" "refactor: 整理"
expect_version "fix は patch" v0.1.1 "feat: 作る" tag:v0.1.0 "fix: 直す"
expect_version "perf は patch" v0.1.1 "feat: 作る" tag:v0.1.0 "perf(core): 速く"
expect_version "feat は後の fix に負けない" v0.2.0 "feat: 作る" tag:v0.1.3 "feat(ui): 足す" "fix: 直す"
expect_version "1.0 未満の破壊的変更は minor" v0.2.0 "feat: 作る" tag:v0.1.3 "feat!: 変える"
expect_version "1.0 以上の破壊的変更は major" v2.0.0 "feat: 作る" tag:v1.4.2 "refactor(core)!: 変える" "feat: 足す"
expect_version "2 桁へ繰り上がる" v0.10.0 "feat: 作る" tag:v0.9.0 "feat: 足す"
expect_version "2 桁の版を文字の順で比べない" v0.10.1 "feat: 作る" tag:v0.9.0 "feat: 足す" tag:v0.10.0 "fix: 直す"
expect_version "版ではないタグを見ない" v0.1.1 "feat: 作る" tag:v0.1.0 "chore: 印" tag:v9.0.0-beta.1 tag:nightly "fix: 直す"
expect_version "型に似ているだけの題を数えない" "" "feat: 作る" tag:v0.1.0 "feature: 足す" "fix 直す"

history "feat: 前の版の機能" tag:v0.1.0 "feat(ui): 並べ替える (#5)" "fix: 金額: 0 円を読む (#6)" "ci: 見えない変更 (#7)" "feat!: 名前を変える (#8)"
# shellcheck disable=SC2016 # バッククォートは Markdown の記号で、展開させない
check "ノートの中身" '## 互換性のない変更

- 名前を変える (#8)

## 新しくできること

- 並べ替える (#5)

## 直したこと

- 金額: 0 円を読む (#6)

## 入れ方

`mokumesh.dmg` を開き、出てきたウィンドウでアプリを「アプリケーション」へドラッグします。macOS 26 以上の Apple Silicon の Mac で動きます。

[v0.1.0 からのすべての変更](https://github.com/example/app/compare/v0.1.0...v0.2.0)' \
    "$(GITHUB_REPOSITORY=example/app "$release" notes v0.2.0)"
check "アプリ内の案内には、手で入れる手順を出さない" '## 互換性のない変更

- 名前を変える (#8)

## 新しくできること

- 並べ替える (#5)

## 直したこと

- 金額: 0 円を読む (#6)

[v0.1.0 からのすべての変更](https://github.com/example/app/compare/v0.1.0...v0.2.0)' \
    "$(GITHUB_REPOSITORY=example/app "$release" changes v0.2.0 || true)"
expect_failure "案内でも、読めないタグを断る" "$release" changes 0.2.0
expect_failure "案内でも、打ってあるタグを断る" "$release" changes v0.1.0
expect_failure "読めないタグを断る" "$release" notes 0.2.0
expect_failure "打ってあるタグを断る" "$release" notes v0.1.0

git clone -q --depth 1 "file://$PWD" "$work/shallow"
cd "$work/shallow"
expect_failure "履歴が途中までなら断る" "$release" next-version

if [[ $failures -gt 0 ]]; then
    echo "$failures 件が失敗" >&2
    exit 1
fi
echo "release.sh のテストはすべて通った"
