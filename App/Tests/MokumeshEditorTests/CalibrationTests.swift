// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import Testing

@testable import MokumeshEditor

@MainActor
@Suite("モデルに合わせる")
struct CalibrationTests {
    private typealias View = MappingConfig.View
    private let left = MappingConfig.RegionID("left"), right = MappingConfig.RegionID("right")

    /// 1 辺 1 の箱の頂点。
    private static let box = [
        Point3(x: 1, y: 1, z: 1), Point3(x: 1, y: 0, z: 1), Point3(x: 0, y: 1, z: 1), Point3(x: 1, y: 1, z: 0),
        Point3(x: 0, y: 0, z: 1), Point3(x: 1, y: 0, z: 0), Point3(x: 0, y: 1, z: 0),
    ]
    private static let bounds = ModelMesh.Bounds(minimum: .zero, maximum: SIMD3(1, 1, 1))
    /// 較正で求めたい視点。
    private static let truth = ModelOrbit(yaw: 0.7, pitch: 0.5).view(of: bounds, aspect: 16.0 / 9)

    private func image(_ vertex: Point3) throws -> Point { try #require(Self.truth.project(vertex)) }

    /// 3840×1080 の出力 1 つを左右に割り、右だけ先に合わせてある設定。
    private func makeSession() throws -> (session: EditorSession, document: EditorDocument, undo: UndoManager) {
        let (document, undo) = testDocument([])
        let calibrated = View(points: try Self.box.prefix(6).map { .init(model: $0, image: try image($0)) })
        document.perform("用意") {
            $0.layers = [.surface(.init(id: .init("box"), name: "box", shape: .model(path: "/box.obj")))]
            $0.outputs = [
                .init(
                    id: .init("o"), display: .init(name: "PJ", id: 1),
                    regions: [
                        .init(id: left, name: "左", rect: .init(x: 0, y: 0, width: 0.5, height: 1)),
                        .init(
                            id: right, name: "右", rect: .init(x: 0.5, y: 0, width: 0.5, height: 1),
                            placement: .init(x: 1920, y: 0, width: 1920, height: 1080), view: calibrated),
                    ])
            ]
        }
        let display = DisplayInfo(id: 1, name: "PJ", pixelWidth: 3840, pixelHeight: 1080)
        return (EditorSession(document: document, displays: [display]), document, undo)
    }

    /// 頂点を選び、印を正しい位置へドラッグする。
    private func align(_ vertex: Point3, in session: EditorSession) throws {
        session.selectCalibrationVertex(vertex)
        session.document.beginGesture(EditorSession.calibrationAction)
        let target = try image(vertex)
        session.moveCalibrationVertex(in: left, to: Point(x: target.x + 0.1, y: target.y))
        session.moveCalibrationVertex(in: left, to: target)
        session.document.endGesture()
    }

    @Test("6 点を順に合わせると視点が求まり、他の台の視点は変わらない")
    func six_points_calibrate_one_region() throws {
        let (session, document, _) = try makeSession()
        let other = document.config.region(right)
        session.isCalibrating = true
        #expect(session.calibrationRegion?.id == left && session.selection.single == .region(left))
        for (index, vertex) in Self.box.prefix(6).enumerated() {
            let region = try #require(document.config.region(left))
            #expect(session.calibrationGuide(for: region).hasPrefix("あと \(6 - index) 点"))
            try align(vertex, in: session)
        }
        let region = try #require(document.config.region(left))
        #expect(session.calibrationGuide(for: region).hasPrefix("合いました"))
        for vertex in Self.box {
            let projected = try #require(region.view?.project(vertex)), expected = try image(vertex)
            #expect(abs(projected.x - expected.x) < 1e-6 && abs(projected.y - expected.y) < 1e-6)
        }
        #expect(document.config.region(right) == other)
        // 右を直しても、左は変わらない
        session.selectCalibrationVertex(Self.box[0])
        session.moveCalibrationVertex(in: right, to: Point(x: 0.4, y: 0.4))
        #expect(document.config.region(left) == region && document.config.region(right) != other)
    }

    @Test("頂点を選んだだけでは点に加えず、動かすか決めると加わる")
    func selecting_does_not_add_a_point() throws {
        let (session, document, undo) = try makeSession()
        let before = document.config
        func marks() throws -> [CalibrationMark] { session.calibrationMarks(in: try #require(document.config.region(left))) }
        session.selectCalibrationVertex(Self.box[0])
        #expect(document.config == before)
        // 視点が分からない間は中央に出る
        #expect(try marks().map(\.image) == [Point(x: 0.5, y: 0.5)])
        #expect(try marks().map(\.isPlaced) == [false])
        #expect(session.placeCalibrationVertex(in: left))
        #expect(try marks().map(\.isPlaced) == [true])
        #expect(!session.placeCalibrationVertex(in: left))
        undo.undo()
        #expect(document.config == before)
        #expect(try marks().map(\.isPlaced) == [false])

        // 視点が求まっていれば、映るはずの位置に出る
        session.selectCalibrationVertex(Self.box[6])
        let region = try #require(document.config.region(right))
        let mark = try #require(session.calibrationMarks(in: region).last), expected = try image(Self.box[6])
        #expect(!mark.isPlaced && mark.number == 7)
        #expect(abs(mark.image.x - expected.x) < 1e-6 && abs(mark.image.y - expected.y) < 1e-6)
    }

    @Test("矢印キーは出力の 1 画素ずつ動かし、押し続けた分は取り消し 1 回にまとまる")
    func arrow_keys_move_by_pixels() throws {
        let (session, document, undo) = try makeSession()
        session.selectCalibrationVertex(Self.box[0])
        session.placeCalibrationVertex(in: left)
        let placed = document.config
        session.nudgeCalibrationVertex(in: left, by: Point(x: 1, y: 0))
        for _ in 0..<4 { session.nudgeCalibrationVertex(in: left, by: Point(x: 1, y: 0), continuing: true) }
        session.nudgeCalibrationVertex(in: left, by: Point(x: 0, y: -10))
        let image = try #require(document.config.region(left)?.view?.points.first?.image)
        // 領域は 3840×1080 の左半分なので、幅は 1920 画素
        #expect(abs(image.x - (0.5 + 5.0 / 1920)) < 1e-9 && abs(image.y - (0.5 - 10.0 / 1080)) < 1e-9)
        undo.undo()
        undo.undo()
        #expect(document.config == placed)
        undo.redo()
        #expect(abs(try #require(document.config.region(left)?.view?.points.first?.image.x) - (0.5 + 5.0 / 1920)) < 1e-9)
        // 取り消した後に続きとして来たキーは、前の操作にまとめない
        undo.undo()
        session.nudgeCalibrationVertex(in: left, by: Point(x: 1, y: 0), continuing: true)
        undo.undo()
        #expect(document.config == placed)
    }

    @Test("キーは、合わせている間の、選んだ頂点にだけ効く")
    func keys_act_on_the_selected_vertex() throws {
        let (session, document, undo) = try makeSession()
        let before = document.config
        func points() -> [MappingConfig.View.Match] { document.config.region(left)?.view?.points ?? [] }
        session.selectCalibrationVertex(Self.box[0])
        #expect(!session.perform(.place, isLarge: false, isRepeating: false))
        session.isCalibrating = true
        session.selectCalibrationVertex(nil)
        #expect(!session.perform(.place, isLarge: false, isRepeating: false))
        #expect(document.config == before)

        session.selectCalibrationVertex(Self.box[0])
        #expect(session.perform(.place, isLarge: false, isRepeating: false) && points().count == 1)
        #expect(session.perform(.move(x: -1, y: 0), isLarge: true, isRepeating: false))
        #expect(session.perform(.move(x: 0, y: 1), isLarge: false, isRepeating: true))
        let image = try #require(points().first?.image)
        #expect(abs(image.x - (0.5 - 10.0 / 1920)) < 1e-9 && abs(image.y - (0.5 + 1.0 / 1080)) < 1e-9)
        undo.undo()
        #expect(points().map(\.image) == [Point(x: 0.5, y: 0.5)])
        #expect(session.perform(.remove, isLarge: false, isRepeating: false) && points().isEmpty)
        #expect(document.config == before)
    }

    @Test("取り消しとやり直しは 1 点ずつ効き、保存して読み戻しても点が保たれる")
    func undo_and_save_keep_points() throws {
        let (session, document, undo) = try makeSession()
        for vertex in Self.box { try align(vertex, in: session) }
        let finished = document.config
        func count() -> Int { document.config.region(left)?.view?.points.count ?? 0 }
        for expected in [6, 5, 4] {
            undo.undo()
            #expect(count() == expected)
        }
        #expect(document.config.region(left)?.view?.matrix == nil)
        for _ in 0..<3 { undo.redo() }
        #expect(document.config == finished)
        #expect(session.removeCalibrationPoint(Self.box[1], in: left) && count() == 6)
        undo.undo()
        #expect(document.config == finished)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try document.save(to: url)
        #expect(try MappingConfig.load(from: url) == finished)
    }

    @Test("点ごとのずれを出力の画素で出し、何が要るかを言葉で伝える")
    func errors_and_guide() throws {
        let (session, document, _) = try makeSession()
        func region() throws -> MappingConfig.Region { try #require(document.config.region(left)) }
        // 前の面 (z = 1) の 4 点だけでは決まらない
        for vertex in Self.box where vertex.z == 1 { try align(vertex, in: session) }
        #expect(session.calibrationMarks(in: try region()).allSatisfy { $0.error == nil })
        let guide = session.calibrationGuide(for: try region())
        #expect(guide.contains("あと 2 点") && guide.contains("うち 2 点") && guide.contains("4 隅"))
        for vertex in Self.box where vertex.z == 0 { try align(vertex, in: session) }
        #expect(session.calibrationMarks(in: try region()).compactMap(\.error).allSatisfy { $0 < 0.01 })

        // 1 点を 30 画素ずらすと、ずれとして出る
        session.selectCalibrationVertex(Self.box[0])
        session.nudgeCalibrationVertex(in: left, by: Point(x: 30, y: 0))
        let errors = session.calibrationMarks(in: try region()).compactMap(\.error)
        #expect(errors.count == 7)
        #expect(try #require(errors.max()) > 1 && #require(errors.max()) < 30)
        // 消して足りなくなっても、前の視点を映し続け、それを伝える
        for vertex in Self.box.prefix(2) { session.removeCalibrationPoint(vertex, in: left) }
        #expect(try region().view?.matrix != nil)
        #expect(session.calibrationGuide(for: try region()).contains("前に求めた視点のまま"))
        session.resetView(left)
        #expect(try region().view == nil)
    }

    @Test("4 隅とは同時に入らず、合わせる領域は選択が離れても変わらない")
    func handles_are_exclusive() throws {
        let (session, _, _) = try makeSession()
        session.showsKeystoneHandles = true
        session.isCalibrating = true
        #expect(!session.showsKeystoneHandles)
        session.selection.select(.region(right))
        session.selection.select(.layer(.init("box")))
        #expect(session.calibrationRegion?.id == right)
        session.showsKeystoneHandles = true
        #expect(!session.isCalibrating)
        session.isCalibrating = false
        #expect(session.showsKeystoneHandles)

        // 別の設定に替えたら、前のモデルの頂点を持ち越さない
        session.isCalibrating = true
        session.selectCalibrationVertex(Self.box[0])
        session.finishCalibration()
        #expect(!session.isCalibrating && session.calibrationVertex == nil)
    }

    @Test("近い印を掴み、重なっていれば、いま動かす印を優先する")
    func hit_prefers_the_selected_mark() {
        func mark(_ number: Int, _ x: Double, selected: Bool = false) -> CalibrationMark {
            .init(
                number: number, model: Point3(x: x, y: 0, z: 0), image: Point(x: x, y: 0.5), isPlaced: true,
                isSelected: selected)
        }
        func hit(_ x: Double, _ marks: [CalibrationMark]) -> Int? {
            CalibrationMark.hit(Point(x: x, y: 50), marks: marks) { Point(x: $0.x * 100, y: $0.y * 100) }?.number
        }
        #expect(hit(52, [mark(1, 0.5), mark(2, 0.55)]) == 1)
        #expect(hit(52, [mark(1, 0.5), mark(2, 0.55, selected: true)]) == 2)
        #expect(hit(52, [mark(1, 0.5), mark(2, 0.75, selected: true)]) == 1)
        #expect(hit(90, [mark(1, 0.5)]) == nil)
    }

    @Test("モデルを足すと、選んだ層の真上に置いて選ぶ")
    func add_model() throws {
        let (document, undo) = testDocument(["a", "b"])
        let session = EditorSession(document: document)
        session.selection.select(.layer(.init("a")))
        let added = try #require(session.addModel(at: URL(fileURLWithPath: "/models/箱.obj")))
        #expect(document.config.layers.map(\.id) == [.init("a"), added, .init("b")])
        #expect(document.config.layer(added)?.surface?.modelPath == "/models/箱.obj")
        #expect(document.config.layer(added)?.name == "箱" && session.selection.single == .layer(added))
        undo.undo()
        #expect(document.config.layers.count == 2)
    }
}
