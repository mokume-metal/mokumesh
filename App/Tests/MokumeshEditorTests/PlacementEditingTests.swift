// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshMapping
import Testing

/// 1920×1080 の範囲を受け持つ領域を、`origins` の左上に 1 つずつ置いた出力を並べた設定。
/// 出力の ID は `o0`・`o1`…、領域の ID は `r0`・`r1`…
func placementConfig(_ origins: [(Double, Double)]) -> MappingConfig {
    MappingConfig(
        outputs: origins.enumerated().map { index, origin in
            MappingConfig.Output(
                id: .init("o\(index)"), display: .init(name: "PJ \(index)", id: UInt32(index + 1)),
                regions: [
                    .init(
                        id: .init("r\(index)"), name: "r\(index)",
                        placement: .init(x: origin.0, y: origin.1, width: 1920, height: 1080))
                ])
        })
}

@Suite("プロジェクタ配置の吸着と当たり判定")
struct PlacementSnapTests {
    private typealias Rect = MappingConfig.Rect
    private let other = Rect(x: 0, y: 0, width: 1920, height: 1080)

    @Test("閾値の内側なら隣の辺へ吸着し、案内線の位置を返す")
    func snaps_within_threshold() {
        let snapped = PlacementEditing.snap(
            .init(x: 1925, y: 3, width: 1920, height: 1080), to: [other], threshold: 8)
        #expect(snapped.rect == .init(x: 1920, y: 0, width: 1920, height: 1080))
        #expect(snapped.guideX == 1920)
        #expect(snapped.guideY == 0)
    }

    @Test("閾値ちょうどは吸着し、外側は吸着しない", arguments: [(8.0, true), (8.01, false)])
    func threshold_boundary(offset: Double, snaps: Bool) {
        let snapped = PlacementEditing.snap(
            .init(x: 1920 + offset, y: 500, width: 1920, height: 1080), to: [other], threshold: 8)
        #expect((snapped.guideX != nil) == snaps)
        #expect(snapped.rect.x == (snaps ? 1920 : 1920 + offset))
        // y はどの辺からも遠い
        #expect(snapped.guideY == nil)
        #expect(snapped.rect.y == 500)
    }

    @Test("最も近い辺を選ぶ (右端どうしが左端どうしより近い)")
    func picks_nearest_edge() {
        // 左端は 0 から 6、右端は 1920 から 2 離れている
        let snapped = PlacementEditing.snap(
            .init(x: 6, y: 2000, width: 1916, height: 100), to: [other], threshold: 8)
        #expect(snapped.rect.x == 4)
        #expect(snapped.guideX == 1920)
    }

    @Test("他に矩形が無ければ動かさない")
    func no_others_no_snap() {
        let rect = Rect(x: 3, y: 4, width: 10, height: 10)
        #expect(PlacementEditing.snap(rect, to: [], threshold: 8) == .init(rect: rect))
    }

    @Test("入れ替え先は、掴んでいる領域を除いた一番上の領域")
    func swap_target_excludes_dragged() {
        let config = placementConfig([(0, 0), (1000, 0)])
        let point = Point(x: 1500, y: 500)  // 両方が重なる所
        #expect(PlacementEditing.region(at: point, in: config) == .init("r1"))
        #expect(PlacementEditing.region(at: point, in: config, excluding: .init("r1")) == .init("r0"))
        #expect(PlacementEditing.region(at: Point(x: 5000, y: 0), in: config, excluding: .init("r1")) == nil)
    }

    @Test("選んだ領域の keystone の隅を、矩形より先に当てる")
    func keystone_corner_wins() {
        var config = placementConfig([(0, 0)])
        config.updateRegion(.init("r0")) { $0.keystone[2] = Point(x: 0.5, y: 0.5) }
        let viewport = Viewport(model: .init(x: 0, y: 0, width: 1920, height: 1080), viewWidth: 192, viewHeight: 108)
        let corner = viewport.toView(Point(x: 960, y: 540))
        #expect(
            PlacementEditing.hit(corner, in: config, selected: .init("r0"), viewport: viewport, radius: 6)
                == .keystoneCorner(.init("r0"), 2))
        // 選んでいなければ矩形を掴む
        #expect(
            PlacementEditing.hit(corner, in: config, selected: nil, viewport: viewport, radius: 6)
                == .region(.init("r0")))
        #expect(
            PlacementEditing.keystoneOnStage(config.region(.init("r0"))!)[2] == Point(x: 960, y: 540))
    }
}

@MainActor
@Suite("プロジェクタ配置の意図")
struct PlacementIntentTests {
    private func session(_ origins: [(Double, Double)]) -> (EditorSession, UndoManager) {
        let document = EditorDocument(config: placementConfig(origins))
        let undo = UndoManager()
        undo.groupsByEvent = false
        document.undoManager = undo
        return (EditorSession(document: document), undo)
    }

    @Test("ドラッグで動かしてから入れ替えると、取り消し 1 回で元に戻る")
    func drag_and_swap_is_one_undo() {
        let (session, undo) = session([(0, 0), (1920, 0)])
        let original = session.document.config
        session.document.beginGesture("プロジェクタを動かす")
        session.moveRegion(.init("r0"), to: Point(x: 1500, y: 40))
        session.moveRegion(.init("r0"), to: Point(x: 0, y: 0))
        session.swapRegions(.init("r0"), .init("r1"))
        session.document.endGesture()
        #expect(session.document.config.region(.init("r0"))?.placement.x == 1920)
        #expect(session.document.config.region(.init("r1"))?.placement.x == 0)
        undo.undo()
        #expect(session.document.config == original)
        #expect(!undo.canUndo)
    }

    @Test("ペインの上の keystone のドラッグは、領域の 0〜1 に収め、凹む形は採らない")
    func keystone_drag() {
        let (session, _) = session([(0, 0)])
        let id = MappingConfig.RegionID("r0")
        let start = MappingConfig.Quad.unit
        // 192 画素 = 幅の 0.1
        session.dragKeystoneCorner(id, corner: 0, from: start, by: Point(x: 192, y: 108))
        #expect(session.document.config.region(id)?.keystone[0] == Point(x: 0.1, y: 0.1))
        // 外へ出す動きは 0 で止まる
        session.dragKeystoneCorner(id, corner: 0, from: start, by: Point(x: -500, y: -500))
        #expect(session.document.config.region(id)?.keystone[0] == Point(x: 0, y: 0))
        // 対角を越える (裏返る) 動きは採らない
        let flipped = session.dragKeystoneCorner(id, corner: 0, from: start, by: Point(x: 1900, y: 1070))
        #expect(!flipped)
        #expect(session.document.config.region(id)?.keystone[0] == Point(x: 0, y: 0))
    }

    @Test("反転した領域では、隅は映った幕の上の並びで見え、ドラッグした向きへ絵の縁が動く")
    func keystone_drag_when_flipped() throws {
        let (session, _) = session([(0, 0)])
        let id = MappingConfig.RegionID("r0")
        session.setFlip(.init(horizontal: true), for: id)
        let region = try #require(session.document.config.region(id))
        // 領域の右上の隅が、絵の左上になる
        #expect(PlacementEditing.keystoneOnStage(region)[1] == Point(x: 0, y: 0))
        session.dragKeystoneCorner(id, corner: 1, from: region.keystone, by: Point(x: 480, y: 270))
        let dragged = try #require(session.document.config.region(id))
        #expect(dragged.keystone[1] == Point(x: 0.75, y: 0.25))
        #expect(PlacementEditing.keystoneOnStage(dragged)[1] == Point(x: 480, y: 270))
    }

    @Test("模様を出すと、その出力の層は模様の面だけになり、やめると元に戻る")
    func test_pattern_replaces_layers() throws {
        let (session, _) = session([(0, 0), (1920, 0)])
        session.document.perform("面を足す") {
            $0.insertLayer(.surface(.init(name: "面", covering: .init(x: 0, y: 0, width: 10, height: 10))))
        }
        let second = try #require(session.document.config.output(.init("o1")))
        #expect(session.content(for: second).layers == session.document.config.layers)
        #expect(session.content(for: second).patterns.isEmpty)
        #expect(session.content(for: second).isBlended)

        session.setTestPattern(true, for: second.id)
        let content = session.content(for: second)
        let stream = TestPattern.stream(for: .init("r1"))
        #expect(content.layers.map { $0.surface?.stream } == [stream])
        #expect(content.layers.first?.surface?.corners == MappingConfig.Quad.corners(of: second.regions[0].placement))
        #expect(content.patterns[stream] == .init(width: 1920, height: 1080, number: 2, name: "r1"))
        // 重なりを合わせる模様は、縁まで見せる
        #expect(!content.isBlended)
        // 他の出力は変わらない
        let first = try #require(session.document.config.output(.init("o0")))
        #expect(session.content(for: first).layers == session.document.config.layers)

        session.setTestPattern(false, for: second.id)
        #expect(session.content(for: second).layers == session.document.config.layers)
    }

    @Test("消した出力の模様の印は外れる")
    func test_pattern_is_pruned() {
        let (session, _) = session([(0, 0)])
        session.setTestPattern(true, for: .init("o0"))
        session.setTestPattern(true, for: .init("nope"))
        #expect(session.testPatterns == [.init("o0")])
        session.document.perform("出力を消す") { $0.removeOutputs([.init("o0")]) }
        #expect(session.testPatterns.isEmpty)
    }

    @Test("台ごとにブレンドを切れ、取り消すと入に戻る")
    func blend_is_switched_per_projector() {
        let (session, undo) = session([(0, 0), (1720, 0)])
        session.setBlend(false, for: .init("r1"))
        #expect(session.document.config.outputs.flatMap(\.regions).map(\.blend) == [true, false])
        undo.undo()
        #expect(session.document.config.outputs.flatMap(\.regions).map(\.blend) == [true, true])
    }

    @Test("反転しても台形補正と視点は変わらず、取り消し 1 回で戻る")
    func flip_keeps_calibration() throws {
        let (session, undo) = session([(0, 0)])
        let id = MappingConfig.RegionID("r0")
        session.document.perform("較正") {
            $0.updateRegion(id) {
                $0.keystone[0] = Point(x: 0.1, y: 0.2)
                $0.view = .init(points: [.init(model: Point3(x: 0, y: 0, z: 0), image: Point(x: 0.3, y: 0.4))])
            }
        }
        let before = try #require(session.document.config.region(id))
        session.setFlip(.init(horizontal: true, vertical: true), for: id)
        var expected = before
        expected.flip = .init(horizontal: true, vertical: true)
        #expect(session.document.config.region(id) == expected)
        #expect(undo.undoActionName == "反転を変える")
        undo.undo()
        #expect(session.document.config.region(id) == before)
    }

    @Test("出力ごとに遅延を決められ、選べない数は採らず、取り消し 1 回で戻る")
    func delay_is_set_per_output() {
        let (session, undo) = session([(0, 0), (1920, 0)])
        session.setDelay(2, for: .init("o1"))
        session.setDelay(9, for: .init("o1"))
        session.setDelay(-1, for: .init("o0"))
        #expect(session.document.config.outputs.map(\.delay) == [0, 2])
        undo.undo()
        #expect(session.document.config.outputs.map(\.delay) == [0, 0])
        #expect(!undo.canUndo)
    }

    @Test("使用中の表示装置を割り当てると、2 つの出力で入れ替わる")
    func assign_display_swaps() {
        let (session, undo) = session([(0, 0), (1920, 0)])
        session.assignDisplay(.init(id: 2, name: "PJ 1", pixelWidth: 1920, pixelHeight: 1080), to: .init("o0"))
        #expect(session.document.config.outputs.map(\.display.id) == [2, 1])
        undo.undo()
        #expect(session.document.config.outputs.map(\.display.id) == [1, 2])
    }
}
