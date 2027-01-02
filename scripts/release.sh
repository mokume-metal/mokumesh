#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 次の版とリリースノートを、git の履歴だけから決める。GitHub には触れない。
#
#   scripts/release.sh next-version   次のタグ (例 v0.2.0) を出す。出すものが無ければ何も出さない
#   scripts/release.sh notes <tag>    そのタグのリリースノートを出す。タグを打つ前に呼ぶ
#   scripts/release.sh changes <tag>  ノートから、手で入れる手順を除いたもの。アプリ内の更新の案内に使う
#
# 材料は、前のタグより後のコミットの題。squash merge なので PR のタイトルと同じになる。
# 破壊的変更の印は題の `!` だけを見る。本文の BREAKING CHANGE は、dependabot が引用する
# ほかのリポジトリの変更履歴にも現れるので使わない。
set -euo pipefail

first_version=v0.1.0
title_pattern='^([a-z]+)(\([^)]*\))?(!)?: (.+)$'

fail() {
    echo "release.sh: $1" >&2
    exit 1
}

# いちばん新しい版のタグ。無ければ空
latest_tag() {
    git tag --merged HEAD --sort=-version:refname |
        awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ && !found++'
}

# 前の版より後のコミットの題を、古い順に出す
titles_since() {
    git log --reverse --format=%s "${1:+$1..}HEAD"
}

# 題の分類。利用者に見えない変更は空
kind_of() {
    [[ $1 =~ $title_pattern ]] || return 0
    if [[ -n ${BASH_REMATCH[3]} ]]; then
        echo breaking
        return
    fi
    case ${BASH_REMATCH[1]} in
        feat | fix | perf) echo "${BASH_REMATCH[1]}" ;;
    esac
}

next_version() {
    local latest titles title bump=""
    latest="$(latest_tag)"
    # 先に変数へ受ける。git log の失敗を「変更が無い」と取り違えないため
    titles="$(titles_since "$latest")"
    while IFS= read -r title; do
        case "$(kind_of "$title")" in
            breaking) bump=breaking ;;
            feat) [[ $bump == breaking ]] || bump=feat ;;
            fix | perf) [[ -n $bump ]] || bump=fix ;;
        esac
    done <<<"$titles"

    [[ -n $bump ]] || return 0
    if [[ -z $latest ]]; then
        echo "$first_version"
        return
    fi

    local major minor patch
    IFS=. read -r major minor patch <<<"${latest#v}"
    if [[ $bump == breaking && $major -ge 1 ]]; then
        echo "v$((major + 1)).0.0"
    elif [[ $bump == fix ]]; then
        echo "v$major.$minor.$((patch + 1))"
    else
        echo "v$major.$((minor + 1)).0"
    fi
}

# 変更内容を出す。2 つ目の引数は、変更の一覧の後に足す「入れ方」
changes() {
    local tag="$1" install="${2:-}" latest titles title
    local breaking="" feat="" fix="" perf=""
    latest="$(latest_tag)"
    [[ $tag != "$latest" ]] || fail "$tag はもう打ってある"
    titles="$(titles_since "$latest")"
    while IFS= read -r title; do
        local kind item
        kind="$(kind_of "$title")"
        [[ -n $kind ]] || continue
        item="- ${title#*: }"$'\n'
        case "$kind" in
            breaking) breaking+="$item" ;;
            feat) feat+="$item" ;;
            fix) fix+="$item" ;;
            perf) perf+="$item" ;;
        esac
    done <<<"$titles"

    section "互換性のない変更" "$breaking"
    section "新しくできること" "$feat"
    section "直したこと" "$fix"
    section "速くなったこと" "$perf"
    section "入れ方" "$install"
    if [[ -n $latest && -n ${GITHUB_REPOSITORY:-} ]]; then
        echo "[$latest からのすべての変更](https://github.com/$GITHUB_REPOSITORY/compare/$latest...$tag)"
    fi
}

notes() {
    changes "$1" "\`mokumesh.dmg\` を開き、出てきたウィンドウでアプリを「アプリケーション」へドラッグします。macOS 26 以上の Apple Silicon の Mac で動きます。"$'\n'
}

section() {
    [[ -z $2 ]] || printf '## %s\n\n%s\n' "$1" "$2"
}

# 履歴が途中で切れていると、前の版を見落として同じ版を作り直してしまう
[[ $(git rev-parse --is-shallow-repository) == false ]] || fail "履歴が途中までしか無い (fetch-depth: 0 が要る)"

case "${1:-}" in
    next-version) next_version ;;
    notes | changes)
        [[ ${2:-} =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "タグの綴りとして読めない: ${2:-(無し)}"
        "$1" "$2"
        ;;
    *) fail "使い方: release.sh next-version | notes <tag> | changes <tag>" ;;
esac
