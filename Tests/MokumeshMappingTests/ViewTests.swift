// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeshMapping

/// 検査のための台。`eye` から `target` を向き、縦の広がりが `1 / focal` になる。
///
/// 求める側 (`MappingConfig.View`) を使わずに、位置と向きから像の位置を計算する。
private struct Projector {
    var eye: SIMD3<Double>
    var target: SIMD3<Double>
    var focal = 1.6
    var aspect = 16.0 / 9

    func image(_ point: Point3) -> Point {
        func unit(_ v: SIMD3<Double>) -> SIMD3<Double> { v / simd_length(v) }
        let forward = unit(target - eye)
        let right = unit(simd_cross(forward, SIMD3(0, 1, 0)))
        let down = simd_cross(forward, right)
        let ray = SIMD3(point.x, point.y, point.z) - eye
        let depth = simd_dot(ray, forward)
        return Point(
            x: 0.5 + focal / aspect * simd_dot(ray, right) / depth, y: 0.5 + focal * simd_dot(ray, down) / depth)
    }

    func matches(_ points: [Point3]) -> [MappingConfig.View.Match] {
        points.map { .init(model: $0, image: image($0)) }
    }
}

@Suite("視点")
struct ViewTests {
    typealias View = MappingConfig.View

    /// 1 辺 1 の箱の頂点。最後の 1 つ (0, 0, 0) は、角の正面 (+x +y +z の側) からは見えない。
    private static let box = [
        Point3(x: 1, y: 1, z: 1), Point3(x: 1, y: 0, z: 1), Point3(x: 0, y: 1, z: 1), Point3(x: 1, y: 1, z: 0),
        Point3(x: 0, y: 0, z: 1), Point3(x: 1, y: 0, z: 0), Point3(x: 0, y: 1, z: 0), Point3(x: 0, y: 0, z: 0),
    ]
    private static let projectors = [
        Projector(eye: SIMD3(3, 2, 3), target: SIMD3(0.5, 0.5, 0.5)),
        Projector(eye: SIMD3(-2.5, 0.5, 4), target: SIMD3(0.4, 0.5, 0.6)),
        // 遠くから狭い画角で
        Projector(eye: SIMD3(14, 9, 11), target: SIMD3(0.5, 0.6, 0.5), focal: 8),
    ]

    /// 1920×1080 の像の上の、画素でのずれ。
    private func pixels(_ a: Point?, _ b: Point) -> Double {
        guard let a else { return .infinity }
        return max(abs(a.x - b.x) * 1920, abs(a.y - b.y) * 1080)
    }

    @Test("箱の 6 点から求めた視点で、残りの頂点も元の位置に戻る", arguments: projectors.indices, [6, 7, 8])
    func known_view_is_recovered(index: Int, count: Int) throws {
        let projector = Self.projectors[index]
        let view = View(points: projector.matches(Array(Self.box.prefix(count))))
        for point in Self.box { #expect(pixels(view.project(point), projector.image(point)) < 1e-3) }
    }

    @Test("単位や原点が違うモデルでも、同じ精度で求まる", arguments: [(1000.0, 0.0), (0.01, 0.0), (1.0, 50_000.0)])
    func scale_and_offset_do_not_matter(scale: Double, offset: Double) {
        let projector = Self.projectors[0]
        let points = Self.box.map { point in
            Point3(x: point.x * scale + offset, y: point.y * scale, z: point.z * scale - offset)
        }
        let view = View(points: zip(points, Self.box).map { .init(model: $0, image: projector.image($1)) })
        for (point, original) in zip(points, Self.box) {
            #expect(pixels(view.project(point), projector.image(original)) < 0.01)
        }
    }

    /// 合わせるときの手のずれ。見えている 7 点を、最大 1 画素ずらす。
    @Test("点が 1 画素ずつずれていても、箱の頂点は数画素の内に収まる")
    func small_errors_stay_small() {
        for projector in Self.projectors {
            var points = projector.matches(Array(Self.box.prefix(7)))
            for index in points.indices {
                points[index].image.x += (index % 2 == 0 ? 1 : -1) / 1920
                points[index].image.y += (index % 3 == 0 ? 1 : -1) / 1080
            }
            let view = View(points: points)
            for point in Self.box.prefix(7) { #expect(pixels(view.project(point), projector.image(point)) < 4) }
        }
    }

    @Test("行列の 3 つ目は、台からの奥行きになる")
    func depth_is_the_distance_along_the_axis() throws {
        let projector = Projector(eye: SIMD3(0.5, 0.5, 4), target: SIMD3(0.5, 0.5, 0))
        let matrix = try View.solve(projector.matches(Self.box))
        #expect(abs((matrix * SIMD4(0.2, 0.9, 1, 1)).z - 3) < 1e-6)
        // 台の後ろは映らない
        #expect(View(points: projector.matches(Self.box)).project(Point3(x: 0.5, y: 0.5, z: 5)) == nil)
    }

    private func failure(_ points: [View.Match]) -> View.Failure? {
        do {
            _ = try View.solve(points)
            return nil
        } catch {
            return error
        }
    }

    @Test("決まらない点の組は、理由を付けて断る")
    func undetermined_points_are_rejected() {
        let projector = Self.projectors[0]
        #expect(failure([]) == .tooFewPoints(0))
        #expect(failure(projector.matches(Array(Self.box.prefix(5)))) == .tooFewPoints(5))

        // 斜めの平面に並んだ 9 点
        let plane = (0..<9).map { index -> Point3 in
            let (u, v) = (Double(index % 3) / 2, Double(index / 3) / 2)
            return Point3(x: u, y: v, z: 0.3 * u + 0.6 * v)
        }
        #expect(failure(projector.matches(plane)) == .coplanar)
        // 平面から外れるのが 1 点だけでは決まらず、2 点なら決まる
        #expect(failure(projector.matches(plane + [Point3(x: 1, y: 0, z: 1)])) == .ambiguous)
        #expect(failure(projector.matches(plane + [Point3(x: 1, y: 0, z: 1), Point3(x: 0, y: 1, z: 0)])) == nil)
        // 平面の 9 点に手のずれがあっても、決まったことにしない
        var shaken = projector.matches(plane + [Point3(x: 1, y: 0, z: 1)])
        for index in shaken.indices { shaken[index].image.x += Double((index * 7) % 5 - 2) / 1920 }
        #expect(failure(shaken) == .ambiguous)

        // 同じ点を繰り返しても、数には入らない
        #expect(failure(projector.matches(Array(Self.box.prefix(5)) + [Self.box[0]])) == .ambiguous)
        #expect(failure(projector.matches(Array(repeating: Self.box[0], count: 6))) == .ambiguous)
    }

    @Test("足りない点の数と、平面から外れていなければならない点の数が分かる")
    func shortage_tells_what_is_missing() {
        func shortage(_ points: [Point3]) -> [Int]? {
            View.shortage(of: Self.projectors[0].matches(points)).map { [$0.count, $0.offPlaneCount] }
        }
        // 箱の前の面 (z = 1) の 4 点と、後ろの面の 4 点
        let front = Self.box.filter { $0.z == 1 }, back = Self.box.filter { $0.z == 0 }
        #expect(shortage([]) == [6, 2])
        #expect(shortage(Array(front.prefix(3))) == [3, 2])
        #expect(shortage(front) == [2, 2])
        #expect(shortage(front + [back[0]]) == [1, 1])
        #expect(shortage(front + [back[0], back[1]]) == nil)
        // 数が足りていても、平面から外れた点が足りない
        let more = [Point3(x: 0.5, y: 0.5, z: 1), Point3(x: 0.25, y: 0.5, z: 1)]
        #expect(shortage(front + more) == [2, 2])
        #expect(shortage(front + more + [back[0]]) == [1, 1])
        // 1 本の線に並ぶ点は、平面を決めない
        #expect(shortage((0..<7).map { Point3(x: Double($0), y: 0, z: 0) }) == [2, 2])
    }

    @Test("言われた数だけ足すと、必ず求まる")
    func filling_the_shortage_solves_the_view() {
        let projector = Self.projectors[0]
        // 箱の頂点を 6 つ選ぶどの組でも、足りないものが無ければ求まり、求まらなければ何が要るかが出る
        for mask in 0..<256 {
            let points = projector.matches(Self.box.indices.filter { mask & (1 << $0) != 0 }.map { Self.box[$0] })
            #expect((View.shortage(of: points) == nil) == (failure(points) == nil))
        }
    }

    @Test("点は、同じ頂点なら置き換わり、消して足りなくなっても行列は残る")
    func points_are_replaced_and_removed() throws {
        let matches = Self.projectors[0].matches(Array(Self.box.prefix(6)))
        var view = View(points: [])
        for (index, match) in matches.enumerated() {
            #expect(view.matrix == nil)
            view = view.matching(match.model, to: match.image)
            #expect(view.points.count == index + 1)
        }
        #expect(view == View(points: matches))
        let moved = view.matching(matches[2].model, to: Point(x: 0.1, y: 0.2))
        #expect(moved.points.count == 6 && moved.points[2].image == Point(x: 0.1, y: 0.2))
        #expect(moved.matrix != view.matrix)

        let removed = try #require(view.removing(matches[2].model))
        #expect(removed.points == matches.filter { $0.model != matches[2].model })
        #expect(removed.matrix == view.matrix)
        #expect(View(points: [matches[0]]).removing(matches[0].model) == nil)
    }

    @Test("頂点と像の位置の組を取り違えると、断るか、大きなずれとして残る")
    func swapped_points_do_not_pass_silently() {
        let projector = Self.projectors[0]
        var points = projector.matches(Array(Self.box.prefix(7)))
        (points[0].image, points[4].image) = (points[4].image, points[0].image)
        let view = View(points: points)
        #expect(points.contains { pixels(view.project($0.model), $0.image) > 20 })
    }

    @Test("箱が領域に映るかと、奥行きの範囲が分かる")
    func depth_range() throws {
        let projector = Projector(eye: SIMD3(0.5, 0.5, 4), target: SIMD3(0.5, 0.5, 0))
        let view = View(points: projector.matches(Self.box))
        func range(_ minimum: SIMD3<Double>, _ maximum: SIMD3<Double>) -> ClosedRange<Double>? {
            view.depthRange(of: .init(minimum: minimum, maximum: maximum))
        }
        let shown = try #require(range(.zero, SIMD3(1, 1, 1)))
        #expect(abs(shown.lowerBound - 3) < 1e-6 && abs(shown.upperBound - 4) < 1e-6)
        // 右へ外れた箱・台の後ろの箱は映らない
        #expect(range(SIMD3(20, 0, 0), SIMD3(21, 1, 1)) == nil)
        #expect(range(SIMD3(0, 0, 5), SIMD3(1, 1, 6)) == nil)
        // 台を囲む箱は映り、奥行きは台の前だけになる
        let around = try #require(range(SIMD3(-9, -9, -9), SIMD3(9, 9, 9)))
        #expect(around.lowerBound > 0 && abs(around.upperBound - 13) < 1e-6)
        #expect(View(points: []).depthRange(of: .init(minimum: .zero, maximum: .zero)) == nil)
    }

    // MARK: - 設定

    private func config(_ view: View) -> MappingConfig {
        MappingConfig(
            layers: [.surface(.init(id: .init("box"), name: "box", shape: .model(path: "models/box.obj")))],
            outputs: [
                .init(
                    id: .init("o"), display: .init(name: "PJ", id: 1),
                    regions: [.init(id: .init("r"), name: "r", view: view)])
            ])
    }

    @Test("モデルと視点は、書いて読み戻すと同じになる")
    func view_survives_a_round_trip() throws {
        let matches = Self.projectors[0].matches(Array(Self.box.prefix(6)))
        let solved = config(View(points: matches))
        #expect(try MappingConfig.decode(solved.encode()) == solved)
        // 点が足りない途中の較正も、点を失わない
        let halfway = config(View(points: Array(matches.prefix(3))))
        let read = try MappingConfig.decode(halfway.encode())
        #expect(read == halfway)
        #expect(read.outputs[0].regions[0].view?.matrix == nil)
    }

    @Test("行列が書かれていなければ点から求め、点から求まらなければ書かれた行列を使う")
    func points_come_before_the_written_matrix() throws {
        let matches = Self.projectors[0].matches(Array(Self.box.prefix(6)))
        let other = try View.solve(Self.projectors[1].matches(Self.box))
        let solved = try View.solve(matches)
        #expect(View(points: matches, matrix: other).matrix == solved)
        #expect(View(points: Array(matches.prefix(5)), matrix: other).matrix == other)

        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(View(points: matches))) as? [String: Any])
        json["matrix"] = nil
        let read = try JSONDecoder().decode(View.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(read.matrix == solved)
        json["matrix"] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(View.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    @Test("潰れた行列とファイルの無いモデルは読まない")
    func broken_views_are_rejected() throws {
        let flat = simd_double4x3(rows: [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(1, 1, 0, 1)])
        #expect(throws: MappingConfig.LoadError.invalidView(region: "r")) {
            try MappingConfig.decode(config(View(points: [], matrix: flat)).encode())
        }
        let nameless = MappingConfig(layers: [.surface(.init(name: "a", shape: .model(path: "")))])
        #expect(throws: MappingConfig.LoadError.invalidModelPath(name: "a")) {
            try MappingConfig.decode(nameless.encode())
        }
    }

    @Test("モデルの面は、4 隅を変えても 4 隅の面に変わらない")
    func corners_do_not_replace_a_model() {
        var surface = MappingConfig.Surface(name: "box", shape: .model(path: "box.obj"))
        surface.corners = MappingConfig.Quad.unit
        #expect(surface.shape == .model(path: "box.obj"))
        #expect(surface.corners.isEmpty && surface.triangles == nil)
        #expect(!MappingConfig.Layer.surface(surface).isShown(in: .unit))
    }

    @Test("モデルの例は、2 台とも箱の点が合い、書かれた行列は点から求めたものと同じになる")
    func example_is_calibrated() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("../../Schemas/examples/model.json").standardizedFileURL
        let config = try MappingConfig.load(from: url)
        let path = try #require(config.layers[0].surface?.modelPath)
        #expect(try ModelMesh(contentsOf: URL(fileURLWithPath: path)).positions.count == 8)
        #expect(config.outputs.count == 2)
        for output in config.outputs {
            let view = try #require(output.regions[0].view)
            for match in view.points { #expect(pixels(view.project(match.model), match.image) < 0.5) }
        }
        struct Written: Decodable {
            struct Output: Decodable { var regions: [Region] }
            struct Region: Decodable { var view: View }
            struct View: Decodable { var matrix: [[Double]]? }
            var outputs: [Output]
        }
        let written = try JSONDecoder().decode(Written.self, from: Data(contentsOf: url))
        let rows = try #require(written.outputs[0].regions[0].view.matrix)
        let matrix = try #require(config.outputs[0].regions[0].view?.matrix)
        for (index, row) in rows.enumerated() {
            let columns = matrix.columns
            let solved = [columns.0[index], columns.1[index], columns.2[index], columns.3[index]]
            for (a, b) in zip(row, solved) { #expect(abs(a - b) < 1e-3) }
        }
    }

    // MARK: - モデルの場所

    @Test("モデルの場所は設定ファイルから引き、別のフォルダへ保存しても同じファイルを指す")
    func model_path_follows_the_config() throws {
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mokumesh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let shows = root.appendingPathComponent("shows/a"), other = root.appendingPathComponent("other")
        for folder in [shows, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let first = shows.appendingPathComponent("mapping.json"), second = other.appendingPathComponent("copy.json")
        func written(_ url: URL) throws -> String? {
            try MappingConfig.decode(Data(contentsOf: url)).layers[0].surface?.modelPath
        }
        try config(View(points: [])).encode().write(to: first)

        let loaded = try MappingConfig.load(from: first)
        let path = shows.appendingPathComponent("models/box.obj").path
        #expect(loaded.layers[0].surface?.modelPath == path)
        try loaded.save(to: first)
        #expect(try written(first) == "models/box.obj")
        try loaded.save(to: second)
        #expect(try written(second) == "../shows/a/models/box.obj")
        #expect(try MappingConfig.load(from: second) == loaded)

        // macOS では、同じフォルダを /private を付けても指せる
        let aliased = URL(fileURLWithPath: "/private" + other.path)
        if FileManager.default.fileExists(atPath: aliased.path) {
            let third = aliased.appendingPathComponent("new.json")
            try loaded.save(to: third)
            #expect(try written(third) == "../shows/a/models/box.obj")
        }
    }

    @Test(
        "相対の場所は、共通のフォルダからたどる",
        arguments: [
            ("/a/b/box.obj", "/a/b", "box.obj"), ("/a/box.obj", "/a/b/c", "../../box.obj"),
            ("/a/bc/box.obj", "/a/b", "../bc/box.obj"), ("/Volumes/x/box.obj", "/Users/y", "/Volumes/x/box.obj"),
            ("box.obj", "/a", "box.obj"), ("/tmp/a/box.obj", "/private/tmp/b", "../a/box.obj"),
            ("/private/var/a/box.obj", "/var/a", "box.obj"), ("/private/a/box.obj", "/a", "/private/a/box.obj"),
        ])
    func relative_path(path: String, folder: String, expected: String) {
        #expect(MappingConfig.relativePath(to: path, from: folder) == expected)
    }
}
