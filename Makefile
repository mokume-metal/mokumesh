# mokumesh の開発コマンド。検査の入口は ci-check の 1 つで、CI はそれを呼ぶだけ
# (ローカルと CI の乖離を構造的に作らない。mokume の ADR-0001 原則 8)。

.DEFAULT_GOAL := ci-check
.PHONY: build test schemas release-notes-test reuse-lint ci-check gpu-time dmg clean

# App/ はアプリの別のパッケージ (Syphon を引く。根の Package.swift の冒頭)
build:
	swift build
	swift build --package-path App

# App/ の検査は、AppKit に依存しない編集の論理 (MokumeshEditor) を主に持つ (ADR-0003 決定 4)。
# 投影の絵の検査 (mokumeshTests) は GPU で描く。GitHub のランナーの仮想の GPU でも走る
test:
	swift test
	swift test --package-path App

# プロセスの外とやりとりする JSON の正典 (Schemas/*.schema.json) と、代表例が食い違わないこと
schemas:
	check-jsonschema --schemafile Schemas/mapping.schema.json Schemas/examples/mapping.json Schemas/examples/model.json Schemas/examples/works.json

# 版とリリースノートを、コミットの題から決める所 (scripts/release.sh)
release-notes-test:
	scripts/tests/release_test.sh

reuse-lint:
	reuse lint

ci-check: release-notes-test build test schemas reuse-lint ## CI と同一の検査 — push 前に通す

# 領域と出力の数を変えて、描くのにかかる時間とメモリを測る (#64・#65)。ci-check には入れない —
# 合否を決めない計測で、値は GPU に依る。debug の数字を根拠にしないよう release で組む
gpu-time:
	MOKUMESH_GPU_TIME=1 swift test --package-path App -c release -Xswiftc -enable-testing --filter RenderingCostTests

# 手元で dist/mokumesh.app と dist/mokumesh.dmg を組む (ci-check には入れない — 検査ではなく配布物)。
# 署名は ad-hoc で、公証はしない。配る版は .github/workflows/release.yml が組む。make dmg VERSION=0.1.0
VERSION ?= 0.0.0-dev
dmg:
	scripts/build-app.sh $(VERSION)
	scripts/make-dmg.sh

clean:
	rm -rf .build dist
