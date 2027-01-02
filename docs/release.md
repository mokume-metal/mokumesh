<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

# 版を出す

[Release のワークフロー](../.github/workflows/release.yml)が毎週月曜 10:23 (日本時間) に動き、前の版からの変更をまとめて [Release](https://github.com/mokume-metal/mokumesh/releases) を出す。`feat`・`fix`・`perf`・破壊的変更 (題の `!`) が無い週は出さない。

次の週を待てないときは、手で起こす。

```bash
gh workflow run release.yml --ref main -R mokume-metal/mokumesh
```

- **版**は、前の版より後のコミットの題から決まる。1.0 未満では `feat` と破壊的変更が minor、`fix` と `perf` が patch を上げる。tag は打たない。すべて通った後に、Release と一緒に作られる
- **ノート**も同じ題から作る。PR の題がそのまま利用者に見えるので、できるようになったことが伝わる題にする

次の版とノートは、手元でも確かめられる。

```bash
git fetch --tags
scripts/release.sh next-version
scripts/release.sh notes v0.2.0
```

Release に置くもの:

| ファイル | 使い道 |
| --- | --- |
| `mokumesh.dmg` | 手で入れる人に渡す。README のリンクがいつも最新版を指すように、名前に版を入れない |
| `mokumesh-X.Y.Z.zip` | アプリの更新に使う。`appcast.xml` が指しているので、消さない |
| `mokumesh-X.Y.Z.dSYM.zip` | クラッシュの記録から、落ちた行を調べるときに使う。組み直したものでは代わりにならない |
| `appcast.xml` | アプリが新しい版を知る |

公証はアプリと DMG の両方で受ける。DMG だけだと、取り出したアプリにチケットが付かず、ネットにつながらない会場の Mac で初めて開くときに止まりうる。

更新は知らせるだけで、入れるのは人が選ぶ。終了したときに勝手に入れ替わると、本番の直前に版が変わりうる。

DMG を開いたときの絵は `scripts/dmg/background.swift`、アイコンの位置とウィンドウの大きさは `scripts/dmg/settings.py` にある。`make dmg && open dist/mokumesh.dmg` で見られる。

## 失敗したとき

Release と tag は最後に作るので、途中で失敗しても何も残らない。原因を直して、手でもう一度起こす。

| 失敗した所 | 見る所 |
| --- | --- |
| 値が揃っているか確かめる | 足りない名前が出る |
| 署名の証明書を入れる | `.p12` とパスワードの組の違いか、証明書の期限切れ |
| 組み立て・署名・公証 | 起動しないときは、足りない部品の名前がログに出る。公証の 401 は、`NOTARY_KEY` と `NOTARY_KEY_ID` (`.p8` のファイル名にある) と `NOTARY_ISSUER_ID` の組の違い。Apple の規約の更新に同意を待っていることもある |
| ノートと更新の一覧を作る | `SPARKLE_PRIVATE_KEY` と `SPARKLE_PUBLIC_KEY` の組の違い |

壊れた版を出したら、直した版を手で起こして出す。更新は大きい版へしか進まないので、Release を消しても、もう更新した人は戻らない。

## 準備 (1 度だけ)

要る値は、このリポジトリの environment `release` に置く。environment の値を読めるのは `main` で走ったジョブだけで、PR のジョブには渡らない。**値を Issue・PR・コミット・チャットに書かない。**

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

リポジトリの Settings → Environments で `release` を作り、Deployment branches and tags を「Selected branches and tags」にして、branch の規則 `main` だけを足す。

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
