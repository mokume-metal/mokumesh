// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("編集の状態")
struct EditorSessionTests {
    private let projector = DisplayInfo(id: 7, name: "PJ", pixelWidth: 1920, pixelHeight: 1080)
    private let builtIn = DisplayInfo(id: 1, name: "内蔵", pixelWidth: 3024, pixelHeight: 1964)

    @Test("消したものは選択から外れ、映像は外れない")
    func selection_is_pruned_after_edits() {
        let (document, _) = testDocument(["a", "b"])
        let session = EditorSession(document: document)
        session.selection.set([.layer(.init("a")), .layer(.init("b")), .input("gone")], primary: .layer(.init("a")))
        document.perform("消す") { $0.removeLayers([.init("a")]) }
        #expect(session.selection.items == [.layer(.init("b")), .input("gone")])
        #expect(session.selection.primary != .layer(.init("a")))
    }

    @Test("面を足すと、選んだ層の真上に置いて選ぶ。取り消すと選択からも消える")
    func add_surface_goes_above_selection() throws {
        let (document, undo) = testDocument(["a", "b", "c"])
        let session = EditorSession(document: document)
        session.selection.select(.layer(.init("a")))
        let added = try #require(session.addSurface())
        #expect(document.config.layers.map(\.id) == [.init("a"), added, .init("b"), .init("c")])
        #expect(document.config.layers[1].name == "面 1")
        #expect(session.selection.single == .layer(added))
        undo.undo()
        #expect(document.config.layers.count == 3)
        #expect(session.selection.isEmpty)
    }

    @Test("三角形の面は、ステージの中央に半分の大きさで置き、選んだ層の真上に入る")
    func add_triangle_in_the_center() throws {
        let (document, undo) = testDocument(["a", "b"])
        let session = EditorSession(document: document)
        session.selection.select(.layer(.init("a")))
        let added = try #require(session.addTriangle())
        #expect(document.config.layers.map(\.id) == [.init("a"), added, .init("b")])
        let surface = try #require(document.config.layer(added)?.surface)
        #expect(surface.name == "三角形 1")
        #expect(surface.input == MappingConfig.Quad.unit)
        #expect(surface.shape == .triangle([Point(x: 50, y: 25), Point(x: 75, y: 75), Point(x: 25, y: 75)]))
        #expect(session.selection.single == .layer(added))
        undo.undo()
        #expect(document.config.layers.count == 2)
    }

    @Test("円の面は歪まない円で置き、映像の中央の正方形を切り取る。大きさの分からない映像は切り取らない")
    func add_circle_without_distortion() throws {
        let (document, _) = testDocument([])
        let session = EditorSession(document: document)
        session.setAvailableStreams(["wide"])
        let unknown = try #require(session.addCircle())
        #expect(document.config.layer(unknown)?.surface?.input == MappingConfig.Quad.unit)

        session.setStreamSize(PixelSize(width: 400, height: 200), for: "wide")
        let surface = try #require(session.addCircle().flatMap(document.config.layer)?.surface)
        #expect(surface.name == "円 2")
        #expect(surface.stream == "wide")
        #expect(surface.input == MappingConfig.Quad.corners(of: .init(x: 0.25, y: 0, width: 0.5, height: 1)))
        // 出力も面も無いときのステージは 1920×1080
        let first = MappingConfig.Rect(x: 690, y: 270, width: 540, height: 540)
        #expect(document.config.layer(unknown)?.surface?.shape == .circle(MappingConfig.Quad.corners(of: first)))
    }

    @Test("円は、円の内側のクリックで選ばれ、外接する隅では下の層が選ばれる")
    func circle_is_hit_inside_its_outline() {
        let (document, _) = testDocument(["a"])
        document.perform("足す") {
            $0.insertLayer(
                .surface(
                    .init(
                        id: .init("circle"), name: "circle",
                        shape: .circle(MappingConfig.Quad.corners(of: .init(x: 0, y: 0, width: 100, height: 100))))))
        }
        #expect(HitTest.topmostLayer(at: Point(x: 50, y: 50), in: document.config) == .init("circle"))
        #expect(HitTest.topmostLayer(at: Point(x: 5, y: 5), in: document.config) == .init("a"))
    }

    @Test("矢印キーは三角形の点も動かし、裏返る動きは採らない")
    func nudge_triangle() throws {
        let (document, _) = testDocument([])
        let session = EditorSession(document: document)
        let id = try #require(session.addTriangle())
        func corners() -> [Point]? { document.config.layer(id)?.surface?.corners }
        let start = try #require(corners())
        #expect(session.nudgeSurface(id, corner: 0, by: Point(x: 10, y: -1)))
        #expect(corners() == [Point(x: start[0].x + 10, y: start[0].y - 1), start[1], start[2]])
        #expect(!session.nudgeSurface(id, corner: 0, by: Point(x: 0, y: 5000)))
        #expect(session.nudgeSurface(id, corner: nil, by: Point(x: 0, y: 1)))
        #expect(corners()?[1] == Point(x: start[1].x, y: start[1].y + 1))
    }

    @Test("階層の並び (上が先) で並べ替えると、設定の並びは逆から読んだ位置になる")
    func move_in_display_order() {
        // 設定 a b c d (a が一番下) → 階層の表示は d c b a
        let (document, _) = testDocument(["a", "b", "c", "d"])
        let session = EditorSession(document: document)
        // 表示で a (3 番目) を一番上 (0 の前) へ = 設定の一番上 (末尾)
        session.moveLayers(displayOffsets: [3], toDisplayOffset: 0)
        #expect(document.config.layers.map(\.name) == ["b", "c", "d", "a"])
        // 表示 a d c b で、d (1 番目) を一番下 (4 の前) へ = 設定の先頭
        session.moveLayers(displayOffsets: [1], toDisplayOffset: 4)
        #expect(document.config.layers.map(\.name) == ["d", "b", "c", "a"])
        // 表示 a c b d で、b (2) を c の上 (1 の前) へ
        session.moveLayers(displayOffsets: [2], toDisplayOffset: 1)
        #expect(document.config.layers.map(\.name) == ["d", "c", "b", "a"])
    }

    @Test("マスクを足すと、選んだ層の真上にステージの中央を残す形で置いて選ぶ。取り消すと消える")
    func add_mask_goes_above_selection() throws {
        let (document, undo) = testDocument(["a", "b"])
        let session = EditorSession(document: document)
        session.selection.select(.layer(.init("a")))
        let added = try #require(session.addMask())
        #expect(document.config.layers.map(\.id) == [.init("a"), added, .init("b")])
        let mask = try #require(document.config.layer(added)?.mask)
        #expect(mask.name == "マスク 1")
        #expect(!mask.inverted)
        // testSurface は 0〜100 を覆うので、ステージの外形は 0〜100
        #expect(mask.points == MappingConfig.Quad.corners(of: .init(x: 25, y: 25, width: 50, height: 50)))
        #expect(session.selection.single == .layer(added))
        undo.undo()
        #expect(document.config.layers.count == 2)
    }

    @Test("マスクの頂点を辺に足し・動かし・消し、3 点を下回る削除は断る。反転を切り替える")
    func edit_mask_points() throws {
        let (document, undo) = testDocument([])
        let session = EditorSession(document: document)
        let id = try #require(session.addMask())
        let start = try #require(document.config.layer(id)?.mask?.points)
        #expect(session.insertMaskPoint(id, onEdge: 3, at: Point(x: 500, y: 540)) == 4)
        #expect(document.config.layer(id)?.mask?.points.count == 5)
        #expect(document.config.layer(id)?.mask?.points[4] == Point(x: 500, y: 540))
        #expect(session.nudgeMask(id, point: 4, by: Point(x: -10, y: 0)))
        #expect(document.config.layer(id)?.mask?.points[4] == Point(x: 490, y: 540))
        #expect(session.nudgeMask(id, point: nil, by: Point(x: 1, y: 2)))
        #expect(document.config.layer(id)?.mask?.points[0] == Point(x: start[0].x + 1, y: start[0].y + 2))
        #expect(session.removeMaskPoint(id, 4))
        #expect(session.removeMaskPoint(id, 0))
        #expect(document.config.layer(id)?.mask?.points.count == 3)
        #expect(!session.removeMaskPoint(id, 0))
        #expect(!session.setMaskPoints(id, [Point(x: 0, y: 0), Point(x: 1, y: 1)]))
        session.setMaskInverted(id, true)
        #expect(document.config.layer(id)?.mask?.inverted == true)
        #expect(undo.undoActionName == "内側を覆う")
        // 面には効かない
        #expect(!session.nudgeMask(.init("none"), point: nil, by: Point(x: 1, y: 0)))
    }

    @Test("辺のドラッグ (頂点を足して動かす) は、取り消し 1 回で足す前に戻る")
    func edge_drag_undoes_at_once() throws {
        let (document, undo) = testDocument([])
        let session = EditorSession(document: document)
        let id = try #require(session.addMask())
        let start = try #require(document.config.layer(id)?.mask?.points)
        // ステージのペインがドラッグで送る順
        document.beginGesture("マスクを動かす")
        let index = try #require(session.insertMaskPoint(id, onEdge: 1, at: Point(x: 1440, y: 540)))
        var points = try #require(document.config.layer(id)?.mask?.points)
        for x in [1500.0, 1600, 1700] {
            points[index] = Point(x: x, y: 540)
            session.setMaskPoints(id, points)
        }
        document.endGesture()
        #expect(document.config.layer(id)?.mask?.points.count == 5)
        undo.undo()
        #expect(document.config.layer(id)?.mask?.points == start)
    }

    @Test("選んだ層と出力を消し、取り消すと戻る")
    func delete_selection_and_undo() throws {
        let (document, undo) = testDocument(["a", "b"])
        let session = EditorSession(document: document)
        let output = try #require(session.addOutput(display: nil))
        session.selection.set([.layer(.init("a")), .output(output)])
        #expect(session.canDeleteSelection)
        session.deleteSelection()
        #expect(document.config.layers.map(\.name) == ["b"])
        #expect(document.config.outputs.isEmpty)
        undo.undo()
        #expect(document.config.layers.map(\.name) == ["a", "b"])
        #expect(document.config.output(output) != nil)
    }

    @Test("表示装置の無い出力は、番号の名前と 1920×1080 で足す")
    func add_virtual_output() throws {
        let (document, _) = testDocument([])
        let session = EditorSession(document: document)
        let first = try #require(session.addOutput(display: nil))
        let second = try #require(session.addOutput(display: nil))
        #expect(document.config.output(first)?.display.name == "出力 1")
        #expect(document.config.output(second)?.display.name == "出力 2")
        #expect(document.config.output(second)?.regions[0].placement == .init(x: 1920, y: 0, width: 1920, height: 1080))
        // 面が無かったので 1 枚置かれる
        #expect(document.config.layers.count == 1)
        #expect(session.selection.single == .output(second))
    }

    @Test("入力のペインは、選んだ映像か選んだ面の映像を見せ、選択が離れても最後のものを見せ続ける")
    func input_stream_follows_selection() {
        let (document, _) = testDocument(["a"])
        let session = EditorSession(document: document)
        session.setAvailableStreams(["main", "syphon:App/x"])
        #expect(session.inputStream == "main")
        session.selection.select(.input("syphon:App/x"))
        #expect(session.inputStream == "syphon:App/x")
        session.selection.clear()
        #expect(session.inputStream == "syphon:App/x")
        session.selection.select(.layer(.init("a")))
        #expect(session.inputStream == "main")
        #expect(session.wantedStreams == ["main"])
    }

    @Test("面が使うのに届いていない映像も、入力の節に後ろから並ぶ")
    func input_items_include_missing_streams() {
        let (document, _) = testDocument(["a"])
        let session = EditorSession(document: document)
        session.setAvailableStreams(["syphon:App/x"])
        #expect(
            session.inputItems == [
                .init(name: "syphon:App/x", isAvailable: true, isUsed: false),
                .init(name: "main", isAvailable: false, isUsed: true),
            ])
    }

    @Test("表示装置が外れても望んだ出し方は残り、繋ぎ直すと窓が戻る")
    func desired_mode_survives_disconnect() throws {
        let (document, _) = testDocument([])
        let session = EditorSession(document: document, displays: [builtIn, projector])
        var plans = 0
        session.observePlan { plans += 1 }
        let output = try #require(session.addOutput(display: projector))
        #expect(session.mode(of: output) == .fullscreen)
        #expect(session.windowPlan == [output: .fullscreen(displayID: 7)])
        session.setDisplays([builtIn])
        #expect(session.windowPlan.isEmpty)
        #expect(session.missingDisplays.map(\.id) == [output])
        #expect(session.mode(of: output) == .fullscreen)
        session.setDisplays([builtIn, projector])
        #expect(session.windowPlan == [output: .fullscreen(displayID: 7)])
        #expect(plans >= 3)
    }

    @Test("出力を消すと、その出し方も捨てる")
    func removing_output_drops_mode() throws {
        let (document, _) = testDocument([])
        let session = EditorSession(document: document)
        let output = try #require(session.addOutput(display: nil))
        session.setMode(.window, for: output)
        #expect(session.windowPlan == [output: .window])
        document.perform("消す") { $0.removeOutputs([output]) }
        #expect(session.windowPlan.isEmpty)
        #expect(session.mode(of: output) == .preview)
    }

    // MARK: - 面の形

    @Test("例: 入力の右上 1/4 を切り取った面を、ステージの中央に台形で置ける。ドラッグの取り消しは 1 回")
    func crop_quarter_and_place_trapezoid() throws {
        let (document, undo) = testDocument([])
        let session = EditorSession(document: document)
        try #require(session.addOutput(display: nil) != nil)
        let surface = try #require(document.config.layers.first?.surface)

        // 入力のペイン: 左下の隅を右上へ引き、右上 1/4 を切り取る
        document.beginGesture("切り取りを変える")
        for step in 1...4 {
            let delta = Point(x: 0.125 * Double(step), y: -0.125 * Double(step))
            let crop = try #require(QuadDrag.rectangle(surface.input, handle: .corner(3), delta: delta, bounds: .unit))
            session.setSurfaceInput(surface.id, crop)
        }
        document.endGesture()
        #expect(document.config.layers.first?.surface?.input == MappingConfig.Quad.corners(of: .init(x: 0.5, y: 0, width: 0.5, height: 0.5)))

        // ステージのペイン: 4 隅を動かして中央に台形で置く
        let trapezoid = [Point(x: 760, y: 340), Point(x: 1160, y: 340), Point(x: 1260, y: 740), Point(x: 660, y: 740)]
        document.beginGesture("面を動かす")
        var corners = surface.corners
        for index in 0..<4 {
            corners = try #require(MappingConfig.Quad.moving(corners, index, to: trapezoid[index]))
            session.setSurfaceCorners(surface.id, corners)
        }
        document.endGesture()
        #expect(document.config.layers.first?.surface?.corners == trapezoid)
        #expect((try? document.config.validate()) != nil)

        undo.undo()
        #expect(document.config.layers.first?.surface?.corners == surface.corners)
        #expect(document.config.layers.first?.surface?.input != surface.input)
        undo.undo()
        #expect(document.config.layers.first?.surface?.input == surface.input)
    }

    @Test("凹む形・裏返る形は面に入れない")
    func rejects_concave_shapes() {
        let (document, _) = testDocument(["a"])
        let session = EditorSession(document: document)
        let concave = [Point(x: 0, y: 0), Point(x: 100, y: 0), Point(x: 10, y: 10), Point(x: 0, y: 100)]
        #expect(!session.setSurfaceCorners(.init("a"), concave))
        let flipped = [Point(x: 1, y: 0), Point(x: 0, y: 0), Point(x: 0, y: 1), Point(x: 1, y: 1)]
        #expect(!session.setSurfaceInput(.init("a"), flipped))
        #expect(document.config.layers.first?.surface?.corners == MappingConfig.Quad.corners(of: .init(x: 0, y: 0, width: 100, height: 100)))
    }

    @Test("矢印キーは選んだ隅を、隅が無ければ面全体を動かす")
    func nudge_corner_or_whole_surface() {
        let (document, _) = testDocument(["a"])
        let session = EditorSession(document: document)
        session.nudgeSurface(.init("a"), corner: nil, by: Point(x: 10, y: 0))
        #expect(document.config.layers.first?.surface?.corners == MappingConfig.Quad.corners(of: .init(x: 10, y: 0, width: 100, height: 100)))
        session.nudgeSurface(.init("a"), corner: 2, by: Point(x: 0, y: 1))
        #expect(document.config.layers.first?.surface?.corners[2] == Point(x: 110, y: 101))
        #expect(document.config.layers.first?.surface?.corners[0] == Point(x: 10, y: 0))
    }
}
