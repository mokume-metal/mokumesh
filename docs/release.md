<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

# 版を出す

`v` で始まる tag を push すると、[Release のワークフロー](../.github/workflows/release.yml)が DMG を組み、Developer ID で署名して公証し、更新の一覧 (`appcast.xml`) と一緒に Release として公開する。

```bash
git tag v0.1.0 && git push origin v0.1.0
```

`v0.1.0-beta.1` のような試用版は prerelease になり、アプリの更新の対象にはならない。

## 準備 (1 度だけ)

要る値は、このリポジトリの environment `release` に置く。environment の値を読めるのは、許した tag から走ったジョブだけで、PR のジョブには渡らない。**値を Issue・PR・コミット・チャットに書かない。**

| 名前 | 種類 | 中身 |
| --- | --- | --- |
| `DEVELOPER_ID_P12` | secret | Developer ID Application の証明書と秘密鍵 (`.p12`) を base64 にしたもの |
| `DEVELOPER_ID_P12_PASSWORD` | secret | その `.p12` に付けたパスワード |
| `NOTARY_KEY` | secret | App Store Connect の Team API キー (`.p8`) の中身 |
| `NOTARY_KEY_ID` | variable | その Key ID |
| `NOTARY_ISSUER_ID` | variable | その Issuer ID |
| `SPARKLE_PRIVATE_KEY` | secret | 更新の署名に使う EdDSA の秘密鍵 |
| `SPARKLE_PUBLIC_KEY` | variable | その公開鍵。アプリに焼き込まれる |

### 1. environment を作る

リポジトリの Settings → Environments で `release` を作り、Deployment branches and tags を「Selected branches and tags」にして、tag の規則 `v*` を足す。

### 2. Developer ID の証明書

作れるのは Apple Developer Program の Account Holder だけである。

**発行元 (Sub-CA) は G2 を選ぶ。** 前の発行元は 2027-02-01 に切れ、そこから出た証明書はその日から使えない ([Apple の知らせ](https://developer.apple.com/news?id=w4atic4c))。既に持っている証明書を使うなら、キーチェーンアクセスで開き、「発行者名」の「部署」が `G2` であることを見る。`Apple Certification Authority` なら、下の手順で作り直す。

1. Xcode の Settings → Accounts → Manage Certificates の ＋ から「Developer ID Application」を作る。[証明書の画面](https://developer.apple.com/account/resources/certificates/list)で作るときは、発行元を尋ねられたら「G2 Sub-CA」を選ぶ
2. キーチェーンアクセスの「自分の証明書」で、`Developer ID Application: …` を右クリックして `.p12` に書き出す。パスワードを付ける
3. 登録する

```bash
base64 -i ~/Desktop/developer-id.p12 | gh secret set DEVELOPER_ID_P12 --env release -R mokume-metal/mokumesh
gh secret set DEVELOPER_ID_P12_PASSWORD --env release -R mokume-metal/mokumesh   # 尋ねられたら貼る
```

**G2 の証明書は 1 年で切れる** ([Apple の説明](https://developer.apple.com/help/account/certificates/replace-developer-id-certificates))。切れる前に同じ手順で作り直し、`DEVELOPER_ID_P12` と `DEVELOPER_ID_P12_PASSWORD` を入れ替える。配った版は切れた後も動き、入れ替えた証明書で出した版へも更新できる。切れている間は、新しい版を出せない。

### 3. 公証に使うキー

[App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) の「ユーザとアクセス → 統合」で、**チームキー**を Developer の権限で作る (個人のキーでは公証できない)。`.p8` は 1 度しか落とせない。

```bash
gh secret set NOTARY_KEY --env release -R mokume-metal/mokumesh < ~/Downloads/AuthKey_XXXXXXXXXX.p8
gh variable set NOTARY_KEY_ID --env release -R mokume-metal/mokumesh --body "XXXXXXXXXX"
gh variable set NOTARY_ISSUER_ID --env release -R mokume-metal/mokumesh --body "<Issuer ID>"
```

### 4. 更新の署名の鍵

```bash
swift package resolve --package-path App
cd App/.build/artifacts/sparkle/Sparkle/bin
./generate_keys --account mokumesh                      # キーチェーンに作り、公開鍵を出す
./generate_keys --account mokumesh -x ~/Desktop/mokumesh-sparkle.key
gh secret set SPARKLE_PRIVATE_KEY --env release -R mokume-metal/mokumesh < ~/Desktop/mokumesh-sparkle.key
gh variable set SPARKLE_PUBLIC_KEY --env release -R mokume-metal/mokumesh --body "$(./generate_keys --account mokumesh -p)"
```

`mokumesh-sparkle.key` と `developer-id.p12` は、パスワードの管理ソフトなどに控えを取ってから、机の上から消す。

## 鍵を失ったとき

配ったアプリは、更新を EdDSA の鍵か Developer ID の署名のどちらかで本物と確かめる。

- **EdDSA の鍵だけを失った**: 新しい組を作って登録し直し、同じ Developer ID で署名した版を出せば、更新は続く
- **Developer ID の証明書だけが変わった**: EdDSA の鍵が同じなら、更新は続く
- **両方を同時に変えた**: 配ったアプリは更新を断る。全員が DMG から入れ直すことになる。1 度に変えるのは片方だけにする
