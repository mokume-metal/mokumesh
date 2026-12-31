// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeshMapping

@Suite("面の形")
struct ShapeTests {
    private typealias Shape = MappingConfig.Shape

    private static func points(_ points: [(Double, Double)]) -> [Point] { points.map { Point(x: $0.0, y: $0.1) } }

    /// 傾いた三角形。
    private static let gable = points([(400, 100), (900, 500), (100, 420)])
    /// 斜めから見た正方形。
    private static let tilted = points([(500, 150), (1500, 330), (1380, 900), (380, 760)])
    private static let crop = points([(0.2, 0.1), (0.9, 0.25), (0.75, 0.95), (0.1, 0.7)])
    private static let shapes: [Shape] = [.quad(tilted), .triangle(gable), .circle(tilted)]

    private func close(_ a: Point, _ b: Point, _ tolerance: Double = 1e-9) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    private func flat(_ p: SIMD3<Double>) -> Point { Point(x: p.x / p.z, y: p.y / p.z) }

    private func area(_ polygon: [Point]) -> Double {
        var twice = 0.0
        for (index, a) in polygon.enumerated() {
            let b = polygon[(index + 1) % polygon.count]
            twice += a.x * b.y - b.x * a.y
        }
        return twice / 2
    }

    // MARK: - 置く先

    @Test("三角形には、切り取りの上の辺の真ん中と、下の 2 隅が載る")
    func triangle_shows_the_inscribed_triangle() throws {
        let surface = MappingConfig.Surface(name: "gable", input: Self.crop, shape: .triangle(Self.gable))
        let triangles = try #require(surface.triangles)
        let cropped = try #require(Homography(corners: Self.crop))
        let expected = [cropped.apply(0.5, 0), cropped.apply(1, 1), cropped.apply(0, 1)]
        #expect(triangles.count == 3)
        for (index, vertex) in triangles.enumerated() {
            #expect(close(flat(vertex.stage), Self.gable[index]))
            #expect(close(flat(vertex.input), expected[index]))
        }
    }

    @Test("4 隅が正方形なら、円はどの向きにも同じ半径になり、真の円とのずれは 0.1 画素に満たない")
    func circle_in_a_square_is_round() {
        let square = MappingConfig.Quad.corners(of: .init(x: 100, y: 50, width: 2000, height: 2000))
        let outline = Shape.circle(square).outline
        func radius(_ p: Point) -> Double { hypot(p.x - 1100, p.y - 1050) }
        for (index, a) in outline.enumerated() {
            let b = outline[(index + 1) % outline.count]
            #expect(abs(radius(a) - 1000) < 1e-6)
            #expect(radius(Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)) > 999.9)
        }
    }

    /// 射影変換は接することを保つので、斜めから見た円も、4 隅の四角形のどの辺にも 1 点で触れる。
    @Test("4 隅が台形なら、4 辺に触れる楕円になり、円の中心は対角線の交点に載る")
    func circle_in_a_trapezoid_is_an_ellipse() throws {
        let shape = Shape.circle(Self.tilted)
        let outline = shape.outline
        for (index, a) in Self.tilted.enumerated() {
            let b = Self.tilted[(index + 1) % 4]
            let length = hypot(b.x - a.x, b.y - a.y)
            let distances = outline.map { ((b.x - a.x) * ($0.y - a.y) - (b.y - a.y) * ($0.x - a.x)) / length }
            #expect(try #require(distances.min()) > -1e-9)
            #expect(try #require(distances.min()) < 1e-6)
        }
        let center = flat(try #require(shape.cropToStage) * SIMD3(0.5, 0.5, 1))
        for (a, b) in [(0, 2), (1, 3)] {
            let (p, q) = (Self.tilted[a], Self.tilted[b])
            #expect(abs((q.x - p.x) * (center.y - p.y) - (q.y - p.y) * (center.x - p.x)) < 1e-6)
        }
    }

    @Test("凸な形は、重なりも隙間もない三角形に分かれる", arguments: [3, 4, 5, 6, 7, 256])
    func convex_shape_is_filled(count: Int) {
        let polygon = (0..<count).map { index in
            let angle = Double(index) / Double(count) * 2 * .pi
            return Point(x: 100 * cos(angle), y: 60 * sin(angle))
        }
        let indices = Polygon.convexTriangles(count: count)
        #expect(indices.count == (count - 2) * 3)
        let areas = stride(from: 0, to: indices.count, by: 3).map { start in
            area(indices[start..<start + 3].map { polygon[$0] })
        }
        // どれも同じ向きで、合わせた面積が元と同じなら、重なりも隙間も無い
        #expect(areas.allSatisfy { $0 > 0 })
        #expect(abs(areas.reduce(0, +) - area(polygon)) < 1e-6)
    }

    // MARK: - 映る所

    @Test("面は形の中だけに、切り取りの中の同じ位置を映す")
    func surface_shows_only_inside_the_shape() throws {
        let region = MappingConfig.Region(name: "r", placement: .init(x: 0, y: 0, width: 1920, height: 1080))
        let cropped = try #require(Homography(corners: Self.crop))
        // 切り取りの中の位置と、三角形・円の中にあるか
        let samples: [(point: Point, triangle: Bool, circle: Bool)] = [
            (Point(x: 0.5, y: 0.5), true, true), (Point(x: 0.1, y: 0.1), false, false),
            (Point(x: 0.95, y: 0.95), true, false), (Point(x: 0.2, y: 0.3), false, true),
            (Point(x: 0.5, y: 0.02), true, true), (Point(x: 0.02, y: 0.5), false, true),
        ]
        for shape in Self.shapes {
            let surface = MappingConfig.Surface(name: "s", input: Self.crop, shape: shape)
            let mapping = try #require(MappingConfig.mapping(surface: surface, region: region))
            let toStage = try #require(shape.cropToStage)
            for sample in samples {
                let stage = flat(toStage * SIMD3(sample.point.x, sample.point.y, 1))
                let shown = mapping.inputPoint(atRegion: Point(x: stage.x / 1920, y: stage.y / 1080))
                let expected =
                    switch shape {
                    case .triangle: sample.triangle
                    case .circle: sample.circle
                    default: true
                    }
                #expect((shown != nil) == expected, "\(shape) \(sample.point)")
                if let shown { #expect(close(shown, cropped.apply(sample.point.x, sample.point.y))) }
                #expect(Polygon.contains(shape.outline, stage) == expected)
                #expect(Polygon.contains(surface.inputOutline, cropped.apply(sample.point.x, sample.point.y)) == expected)
            }
        }
    }

    @Test("マスクは、三角形と円の面も、下にあるときだけ覆う", arguments: shapes)
    func mask_covers_every_shape(shape: MappingConfig.Shape) throws {
        let region = MappingConfig.Region(name: "r", placement: .init(x: 0, y: 0, width: 1920, height: 1080))
        let center = flat(try #require(shape.cropToStage) * SIMD3(0.5, 0.5, 1))
        let at = Point(x: center.x / 1920, y: center.y / 1080)
        let surface = MappingConfig.Layer.surface(.init(id: .init("s"), name: "s", shape: shape))
        let mask = MappingConfig.Layer.mask(
            .init(
                name: "m", inverted: true,
                points: MappingConfig.Quad.corners(of: .init(x: center.x - 10, y: center.y - 10, width: 20, height: 20))))
        #expect(MappingConfig(layers: [mask, surface]).layerShown(atRegion: at, in: region) == .init("s"))
        #expect(MappingConfig(layers: [surface, mask]).layerShown(atRegion: at, in: region) == nil)
    }

    @Test("外接する四角形だけが掛かる範囲には、円も三角形も映らない")
    func bounding_corners_are_not_shown() {
        let square = MappingConfig.Quad.corners(of: .init(x: 100, y: 100, width: 200, height: 200))
        let triangle = Self.points([(200, 100), (300, 300), (100, 300)])
        func shown(_ shape: Shape, _ x: Double, _ y: Double) -> Bool {
            MappingConfig.Layer.surface(.init(name: "s", shape: shape))
                .isShown(in: .init(x: x, y: y, width: 100, height: 100))
        }
        // 左上の隅だけが掛かる・左上から深く掛かる・辺が触れるだけ・中に丸ごと入る
        #expect(shown(.quad(square), 20, 20))
        #expect(!shown(.circle(square), 20, 20))
        #expect(!shown(.triangle(triangle), 20, 20))
        for shape in [Shape.quad(square), .circle(square), .triangle(triangle)] {
            #expect(shown(shape, 90, 180))
            #expect(!shown(shape, 150, 300))
            #expect(shown(shape, 150, 180))
        }
    }

    // MARK: - 設定

    @Test("形は、書いて読み戻しても保たれる", arguments: shapes)
    func shape_round_trips(shape: MappingConfig.Shape) throws {
        let config = MappingConfig(layers: [
            .surface(.init(id: .init("s"), name: "s", visible: false, input: Self.crop, shape: shape))
        ])
        #expect(try MappingConfig.decode(config.encode()) == config)
    }

    @Test("三角形と円の例を読め、書いて読み戻すと同じ設定になる")
    func example_round_trips() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("../../Schemas/examples/shapes.json").standardizedFileURL
        let config = try MappingConfig.decode(Data(contentsOf: url))
        let kinds = config.layers.compactMap { layer -> Int? in
            switch layer.surface?.shape {
            case .triangle: 3
            case .circle: 0
            default: nil
            }
        }
        #expect(kinds == [3, 0, 0])
        #expect(try MappingConfig.decode(config.encode()) == config)
    }

    @Test(
        "形を成さない三角形と円は読まない",
        arguments: [
            // 一直線・裏返り・点の数の違い
            Shape.triangle(points([(0, 0), (100, 100), (200, 200)])),
            .triangle(points([(400, 100), (100, 420), (900, 500)])),
            .triangle(tilted),
            .circle(gable),
            .circle(points([(0, 0), (100, 0), (10, 10), (0, 100)])),
        ])
    func broken_shapes_are_rejected(shape: MappingConfig.Shape) throws {
        let config = MappingConfig(layers: [.surface(.init(name: "s", shape: shape))])
        #expect(throws: MappingConfig.LoadError.invalidSurface(name: "s")) {
            try MappingConfig.decode(config.encode())
        }
    }

    @Test("三角形の点も円の隅も動かせ、裏返る動きは採らない")
    func corners_move_and_keep_the_kind() throws {
        let triangle = MappingConfig.Surface(name: "t", shape: .triangle(Self.gable))
        let moved = try #require(triangle.movingCorner(0, to: Point(x: 500, y: 0)))
        #expect(moved.shape == .triangle([Point(x: 500, y: 0)] + Self.gable.dropFirst()))
        #expect(triangle.movingCorner(0, to: Point(x: 500, y: 800)) == nil)
        #expect(triangle.movingCorner(3, to: Point(x: 0, y: 0)) == nil)
        let circle = MappingConfig.Surface(name: "c", shape: .circle(Self.tilted))
        #expect(try #require(circle.movingCorner(2, to: Point(x: 1400, y: 950))).shape.cropToStage != nil)
        #expect(circle.movingCorner(2, to: Point(x: 0, y: 0)) == nil)
    }
}
