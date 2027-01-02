// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import Metal
import MokumeshEditor
import MokumeshMapping
import Testing
import simd

@testable import mokumesh

/// `Renderer` の絵を、計算で求めた絵 (`ProjectionReference`) と画素ごとに比べる (#63)。
@MainActor
@Suite(
    "投影の絵", .serialized,
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "GPU の無い実行環境ではスキップする"))
struct ProjectionTests {
    /// 許す差 (8 bit の段)。
    private static let tolerance = 1
    private static let size = (width: 256, height: 144)
    private static let placement = MappingConfig.Rect(x: 0, y: 0, width: 1920, height: 1080)

    private static func quad(_ points: [(Double, Double)]) -> [Point] { points.map { Point(x: $0.0, y: $0.1) } }

    /// 受け持つ範囲を覆う面。
    private static let wall = MappingConfig.Layer.surface(
        .init(id: .init("wall"), name: "wall", stream: "main", covering: placement))
    /// 遠近の付いた 4 隅の面。
    private static let box = MappingConfig.Layer.surface(
        .init(
            id: .init("box"), name: "box", stream: "other",
            corners: quad([(500, 150), (1500, 330), (1380, 900), (380, 760)])))
    private static let keystone = quad([(0.12, 0.05), (0.93, 0.16), (0.86, 0.94), (0.04, 0.82)])
    /// 凹んだ多角形。
    private static let arrow = quad([(300, 200), (1650, 300), (1100, 560), (1600, 950), (420, 880)])

    /// 描いて、計算と比べる。
    ///
    /// 輪郭の真上に来た画素は、どちら側に転んでもよいので比べない。まわりの 4 点で重なる層が変わる画素を
    /// 輪郭と見なし、その数に上限を置く (比べる画素が減って通るのを避ける)。
    ///
    /// - Parameters:
    ///   - shown: 絵のどこかに出るはずの層の添字。設定の書き間違いで、何も映らないまま通るのを避ける。
    ///   - blended: 領域の重なりをブレンドするか。
    private func check(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], shown: Set<Int>,
        pictures: [String: Picture] = [
            "main": Picture(route: .generated, width: 256, height: 144),
            "other": Picture(route: .generated, width: 200, height: 160, swapped: true),
        ],
        projectors: [MappingConfig.RegionID: TestProjector] = [:], solids: [String: TestSolid] = [:],
        blended: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let renderer = try #require(Renderer(), sourceLocation: sourceLocation)
        let (width, height) = Self.size
        let config = MappingConfig(
            layers: layers, outputs: [.init(display: .init(name: "PJ", id: 0), regions: regions)])
        let weights: Blending = try #require(renderer.blending(for: config, models: [:]))
        let image = try #require(
            renderer.image(
                regions: regions, layers: layers, frames: try pictures.mapValues { try $0.frame(for: renderer) },
                models: try solids.mapValues { try $0.model(for: renderer) }, blending: blended ? weights : nil,
                width: width, height: height),
            sourceLocation: sourceLocation)
        let reference = ProjectionReference(
            regions: regions, layers: layers, pictures: pictures, width: width, height: height, projectors: projectors,
            solids: solids, blended: blended)

        var seen: Set<Int> = []
        var edges = 0
        var wrong = 0
        var first = ""
        let reach = 1.0 / 32
        for row in 0..<height {
            for column in 0..<width {
                let x = Double(column) + 0.5, y = Double(row) + 0.5
                let covering = reference.covering(x, y)
                let isEdge = [(-reach, -reach), (reach, -reach), (reach, reach), (-reach, reach)].contains {
                    reference.covering(x + $0.0, y + $0.1) != covering
                }
                if isEdge {
                    edges += 1
                    continue
                }
                seen.formUnion(covering.map(\.layer))
                let expected = reference.color(x, y)
                let offset = (row * width + column) * 4
                let drawn = SIMD3(
                    Int(image.bytes[offset + 2]), Int(image.bytes[offset + 1]), Int(image.bytes[offset]))
                let difference = drawn &- expected
                let worst = max(abs(difference.x), abs(difference.y), abs(difference.z))
                if worst > Self.tolerance || image.bytes[offset + 3] != 255 {
                    if wrong == 0 { first = "(\(column), \(row)) は \(drawn)、計算では \(expected)、層 \(covering)" }
                    wrong += 1
                }
            }
        }
        #expect(wrong == 0, "計算と違う画素が \(wrong) 個。最初の \(first)", sourceLocation: sourceLocation)
        #expect(edges * 100 < width * height, "輪郭と見なした画素が多すぎる", sourceLocation: sourceLocation)
        #expect(seen == shown, "絵に出た層が違う", sourceLocation: sourceLocation)
    }

    private static func region(
        rect: MappingConfig.Rect = .unit, placement: MappingConfig.Rect = Self.placement,
        keystone: [Point] = MappingConfig.Quad.unit
    ) -> MappingConfig.Region {
        .init(id: .init("region-\(rect.x)"), name: "region", rect: rect, placement: placement, keystone: keystone)
    }

    // MARK: - 設定ごとの絵

    @Test("4 隅の歪んだ面は遠近の付いた補間で載り、並びの後の層が上になる", arguments: [false, true])
    func surfaces_are_warped_and_stacked_in_order(reversed: Bool) throws {
        var tilted = MappingConfig.Surface(
            id: .init("tilted"), name: "tilted", stream: "main",
            corners: Self.quad([(900, 60), (1840, 260), (1700, 640), (820, 1020)]))
        let hidden: MappingConfig.Layer = {
            var surface = tilted
            surface.visible = false
            return .surface(surface)
        }()
        tilted.id = .init("shown")
        let pair = [Self.box, .surface(tilted)]
        try check(regions: [Self.region()], layers: (reversed ? pair.reversed() : pair) + [hidden], shown: [0, 1])
    }

    @Test("入力の切り取りは、切り取った四角形だけを面に載せる")
    func input_is_cropped() throws {
        let cropped = MappingConfig.Surface(
            id: .init("cropped"), name: "cropped", stream: "main",
            input: Self.quad([(0.2, 0.1), (0.9, 0.25), (0.75, 0.95), (0.1, 0.7)]),
            corners: Self.quad([(200, 100), (1700, 180), (1600, 980), (320, 900)]))
        try check(regions: [Self.region()], layers: [.surface(cropped)], shown: [0])
    }

    @Test("台形補正は、受け持つ範囲の全部の層を 4 隅へ写し、外は黒のまま残す")
    func keystone_warps_the_placement() throws {
        let part = MappingConfig.Rect(x: 240, y: 90, width: 1200, height: 900)
        try check(
            regions: [Self.region(placement: part, keystone: Self.keystone)], layers: [Self.wall, Self.box],
            shown: [0, 1])
    }

    @Test("マスクは外側 (反転なら内側) の下の層だけを黒くする", arguments: [false, true])
    func mask_covers_only_layers_below(inverted: Bool) throws {
        let mask = MappingConfig.Layer.mask(
            .init(id: .init("mask"), name: "mask", inverted: inverted, points: Self.arrow))
        try check(
            regions: [Self.region(keystone: Self.keystone)], layers: [Self.wall, mask, Self.box], shown: [0, 1, 2])
    }

    @Test("1 つの出力を割った領域は、それぞれの受け持つ範囲と台形補正で映り、重なりはブレンドできる", arguments: [false, true])
    func output_is_split_into_regions(blended: Bool) throws {
        let mask = MappingConfig.Layer.mask(
            .init(id: .init("mask"), name: "mask", inverted: true, points: Self.quad([(700, 380), (1250, 420), (960, 800)])))
        let regions = [
            Self.region(
                rect: .init(x: 0, y: 0, width: 0.5, height: 1), placement: .init(x: 0, y: 0, width: 1060, height: 1080),
                keystone: Self.keystone),
            Self.region(
                rect: .init(x: 0.5, y: 0, width: 0.5, height: 1),
                placement: .init(x: 860, y: 0, width: 1060, height: 1080)),
        ]
        try check(regions: regions, layers: [Self.wall, Self.box, mask], shown: [0, 1, 2], blended: blended)
    }

    @Test("画素に揃わない縁で割っても、領域の間に隙間も重なりもできない", arguments: [false, true])
    func regions_with_fractional_edges(blended: Bool) throws {
        let regions = (0..<3).map { index in
            Self.region(
                rect: .init(x: Double(index) / 3, y: 0, width: 1.0 / 3, height: 0.7),
                placement: .init(x: Double(index) * 600, y: 0, width: 720, height: 1080))
        }
        try check(regions: regions, layers: [Self.wall, Self.box], shown: [0, 1], blended: blended)
    }

    /// 台形補正を強く傾けると、受け持つ範囲の外の面は、投影の後ろ (同次座標の z が負) まで続く。
    @Test("受け持つ範囲のはるか外まで続く面も、範囲の中は計算のとおりに映る")
    func surface_reaches_behind_the_projection() throws {
        let region = Self.region(
            placement: .init(x: 800, y: 400, width: 480, height: 270),
            keystone: Self.quad([(0.35, 0.1), (0.62, 0.12), (0.98, 0.93), (0.03, 0.9)]))
        let huge = MappingConfig.Layer.surface(
            .init(
                id: .init("huge"), name: "huge", stream: "main",
                corners: Self.quad([(-4000, -3000), (5200, -2600), (6000, 3500), (-3600, 4000)])))
        let toRegion = try #require(region.stageToRegion)
        #expect((toRegion * SIMD3(6000, 3500, 1)).z < 0)
        try check(
            regions: [region], layers: [huge], shown: [0],
            pictures: ["main": Picture(route: .generated, width: 1280, height: 720)])
    }

    /// 1 枚重ねるごとに 8 bit へ丸めると、誤差が積もって許す差を越える。
    ///
    /// 映像は Syphon の読み方で渡す。`_srgb` の texture は GPU が読むときに線形の値を粗く丸めるので、
    /// 暗い所ではその誤差が層の数だけ積もり、重ねる絵の精度を見られない。
    @Test("暗い半透明の層を重ねても、丸めの誤差が積もらない")
    func dark_translucent_layers_are_rounded_once() throws {
        let layers = (0..<8).map { index in
            MappingConfig.Layer.surface(
                .init(
                    id: .init("veil-\(index)"), name: "veil", stream: index % 2 == 0 ? "main" : "other",
                    covering: Self.placement))
        }
        try check(
            regions: [Self.region()], layers: layers, shown: Set(0..<8),
            pictures: [
                "main": Picture(route: .syphon, width: 256, height: 144, alpha: 20),
                "other": Picture(route: .syphon, width: 256, height: 144, swapped: true, alpha: 20),
            ])
    }

    @Test("来た道ごとの読み方で、半透明の映像を下の層に重ねる", arguments: Picture.Route.allCases)
    func translucent_picture_is_read_by_route(route: Picture.Route) throws {
        try check(
            regions: [Self.region()], layers: [Self.wall, Self.box], shown: [0, 1],
            pictures: [
                "main": Picture(route: .generated, width: 256, height: 144),
                "other": Picture(route: route, width: 200, height: 160, swapped: true, alpha: 150),
            ])
    }

    // MARK: - モデル

    /// 角の正面と、左の低い所から箱を見る 2 台。
    private static let projectors = [
        TestProjector(eye: SIMD3(2.2, 1.9, 2.4), target: SIMD3(0.5, 0.45, 0.5), focal: 1.9),
        TestProjector(eye: SIMD3(-1.6, 0.8, 2.6), target: SIMD3(0.5, 0.5, 0.5), focal: 1.7),
    ]
    private static let cube = TestSolid.box(.zero, SIMD3(1, 1, 1))

    private static func model(
        _ path: String, stream: String = "main", input: [Point] = MappingConfig.Quad.unit
    ) -> MappingConfig.Layer {
        .surface(.init(id: .init(path), name: path, stream: stream, input: input, shape: .model(path: path)))
    }

    /// 箱の頂点を対応させて較正した領域と、その台。
    private static func calibrated(
        _ projector: TestProjector, rect: MappingConfig.Rect = .unit, placement: MappingConfig.Rect = Self.placement,
        keystone: [Point] = MappingConfig.Quad.unit
    ) -> (region: MappingConfig.Region, projectors: [MappingConfig.RegionID: TestProjector]) {
        var projector = projector
        projector.aspect = rect.width * Double(size.width) / (rect.height * Double(size.height))
        var region = Self.region(rect: rect, placement: placement, keystone: keystone)
        region.view = .init(
            points: cube.vertices.map { .init(model: $0, image: projector.image($0)) })
        return (region, [region.id: projector])
    }

    @Test("対応させた点から較正すると、箱の見えている面の全部に絵が合う", arguments: [0, 1])
    func model_is_projected_from_the_view(index: Int) throws {
        let (region, projectors) = Self.calibrated(Self.projectors[index])
        try check(
            regions: [region], layers: [Self.model("cube")], shown: [0], projectors: projectors,
            solids: ["cube": Self.cube])
    }

    @Test("2 台がそれぞれの視点で同じ箱を照らすと、どちらの像でも頂点が正しい位置に載る")
    func two_projectors_light_the_same_model() throws {
        let left = Self.calibrated(Self.projectors[0], rect: .init(x: 0, y: 0, width: 0.5, height: 1))
        let right = Self.calibrated(Self.projectors[1], rect: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        try check(
            regions: [left.region, right.region], layers: [Self.model("cube")], shown: [0],
            projectors: left.projectors.merging(right.projectors) { $1 }, solids: ["cube": Self.cube])
    }

    /// 手前の箱を先に描いても後に描いても、奥の箱はその後ろに隠れる。半透明の映像でも透けない。
    @Test("モデルの中では手前の面だけが見え、隠れた面は半透明でも透けない", arguments: [false, true])
    func nearer_faces_hide_farther_ones(reversed: Bool) throws {
        let (region, projectors) = Self.calibrated(Self.projectors[0])
        var pair = Self.cube
        pair.triangles += TestSolid.box(SIMD3(1.1, 0.1, 1), SIMD3(1.4, 0.6, 1.3)).triangles
        if reversed { pair.triangles.reverse() }
        try check(
            regions: [region], layers: [Self.wall, Self.model("pair", stream: "veil")], shown: [0, 1],
            pictures: [
                "main": Picture(route: .generated, width: 256, height: 144),
                "veil": Picture(route: .syphon, width: 200, height: 160, swapped: true, alpha: 150),
            ],
            projectors: projectors, solids: ["pair": pair])
    }

    @Test("モデルどうし・面・マスクは、奥行きに依らず並びの順に重なる", arguments: [false, true])
    func layers_are_stacked_in_order_regardless_of_depth(reversed: Bool) throws {
        let (region, projectors) = Self.calibrated(Self.projectors[0], keystone: Self.keystone)
        // 箱の手前に、箱の一部を隠す位置の小さな箱
        let small = TestSolid.box(SIMD3(1.1, 0.3, 1), SIMD3(1.4, 0.8, 1.3))
        let models = [Self.model("cube"), Self.model("small", stream: "other")]
        let mask = MappingConfig.Layer.mask(
            .init(id: .init("mask"), name: "mask", inverted: true, points: Self.quad([(700, 380), (1250, 420), (960, 800)])))
        try check(
            regions: [region], layers: [Self.wall] + (reversed ? models.reversed() : models) + [mask, Self.box],
            shown: [0, 1, 2, 3, 4], projectors: projectors, solids: ["cube": Self.cube, "small": small])
    }

    @Test("モデルにも、入力の切り取りと来た道ごとの読み方が効く", arguments: Picture.Route.allCases)
    func model_uses_the_cropped_input(route: Picture.Route) throws {
        let (region, projectors) = Self.calibrated(Self.projectors[1])
        let crop = Self.quad([(0.2, 0.1), (0.9, 0.25), (0.75, 0.95), (0.1, 0.7)])
        try check(
            regions: [region], layers: [Self.model("cube", input: crop)], shown: [0],
            pictures: ["main": Picture(route: route, width: 256, height: 144, alpha: 200)], projectors: projectors,
            solids: ["cube": Self.cube])
    }

    /// 台が箱の中にあると、箱は台の後ろまで続く。
    @Test("台の後ろまで続くモデルも、前にある所は計算のとおりに映る")
    func model_reaches_behind_the_projector() throws {
        let (region, projectors) = Self.calibrated(Self.projectors[0])
        let room = TestSolid.box(SIMD3(-3, -2, -3), SIMD3(4, 3, 4))
        try check(
            regions: [region], layers: [Self.model("room")], shown: [0], projectors: projectors,
            solids: ["room": room])
    }

    @Test("視点の無い領域・映らない所・読めないモデルは描かない")
    func models_without_a_view_are_not_drawn() throws {
        let renderer = try #require(Renderer())
        let (seen, _) = Self.calibrated(Self.projectors[0])
        let frames = ["main": try Picture(route: .generated, width: 64, height: 64).frame(for: renderer)]
        let models = [
            "cube": try Self.cube.model(for: renderer),
            "away": try TestSolid.box(SIMD3(50, 0, 0), SIMD3(51, 1, 1)).model(for: renderer),
        ]
        let target = try Self.target(for: renderer)
        func count(_ region: MappingConfig.Region, _ path: String) throws -> Int {
            try #require(
                renderer.draw(
                    regions: [region], layers: [Self.model(path)], frames: frames, models: models, into: target)
            ).layerCount
        }
        #expect(try count(seen, "cube") == 1)
        #expect(try count(Self.region(), "cube") == 0)
        #expect(try count(seen, "away") == 0)
        #expect(try count(seen, "missing") == 0)
    }

    /// 頂点が多いと、GPU はパスを分けて描く。
    @Test("合わせて数百万の三角形でも、投入が失敗しない")
    func many_triangles_are_drawn() throws {
        let renderer = try #require(Renderer())
        let (region, _) = Self.calibrated(Self.projectors[0])
        let frames = ["main": try Picture(route: .generated, width: 64, height: 64).frame(for: renderer)]
        let models = ["wave": try TestSolid.wave(side: 100).model(for: renderer)]
        let layers = Array(repeating: Self.model("wave"), count: 100)
        let cost = renderer.draw(
            regions: [region], layers: layers, frames: frames, models: models, into: try Self.target(for: renderer))
        #expect(try #require(cost).layerCount == 100)
    }

    private static func target(for renderer: Renderer) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Renderer.drawablePixelFormat, width: size.width, height: size.height, mipmapped: false)
        descriptor.usage = .renderTarget
        return try #require(renderer.device.makeTexture(descriptor: descriptor))
    }

    // MARK: - 描く層

    /// 1920×1080 を 2×2 に割った領域。
    private static let quarters = (0..<4).map { index -> MappingConfig.Region in
        let x = Double(index % 2), y = Double(index / 2)
        return Self.region(
            rect: .init(x: x / 2, y: y / 2, width: 0.5, height: 0.5),
            placement: .init(x: x * 960, y: y * 540, width: 960, height: 540))
    }

    @Test("領域に映らない層は描かない")
    func layers_outside_the_region_are_not_drawn() throws {
        let renderer = try #require(Renderer())
        let picture = Picture(route: .generated, width: 64, height: 64)
        let frames = ["main": try picture.frame(for: renderer)]
        let target = try Self.target(for: renderer)
        func count(_ layers: [MappingConfig.Layer]) throws -> Int {
            try #require(renderer.draw(regions: Self.quarters, layers: layers, frames: frames, into: target)).layerCount
        }
        let corner = MappingConfig.Layer.surface(
            .init(
                id: .init("corner"), name: "corner",
                corners: Self.quad([(100, 80), (800, 120), (760, 500), (60, 450)])))
        let hole = Self.quad([(1100, 100), (1300, 100), (1300, 300), (1100, 300)])
        #expect(try count([corner]) == 1)
        #expect(try count([Self.wall]) == 4)
        #expect(try count([Self.wall, corner]) == 5)
        #expect(try count([.mask(.init(name: "inside", inverted: true, points: hole))]) == 1)
        #expect(try count([.mask(.init(name: "outside", points: hole))]) == 4)
        // 映像の無い面は描かない
        #expect(try count([Self.box]) == 0)
    }

    @Test("割った領域の画素は、隙間も重なりもなく並ぶ", arguments: [1, 1000, 1366, 1920, 3840], [2, 3, 7])
    func region_pixels_tile_the_target(side: Int, parts: Int) {
        var next = 0
        for index in 0..<parts {
            let rect = MappingConfig.Rect(
                x: Double(index) / Double(parts), y: 0, width: 1 / Double(parts), height: 1)
            guard let scissor = Renderer.scissor(rect, width: side, height: 10) else { continue }
            #expect(scissor.x == next)
            #expect(scissor.y == 0 && scissor.height == 10)
            next = scissor.x + scissor.width
        }
        #expect(next == side)
    }

    @Test("描く先からはみ出した領域は、はみ出した所を除く")
    func region_pixels_are_clipped_to_the_target() throws {
        let zoomed = try #require(Renderer.scissor(.init(x: -1, y: 0.5, width: 4, height: 4), width: 100, height: 50))
        #expect(zoomed.x == 0 && zoomed.y == 25 && zoomed.width == 100 && zoomed.height == 25)
        #expect(Renderer.scissor(.init(x: 1, y: 0, width: 1, height: 1), width: 100, height: 50) == nil)
    }

    // MARK: - 設定の例

    private static let examples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../../Schemas/examples").standardizedFileURL
    private static let example = examples.appendingPathComponent("mapping.json")

    @Test("設定の例は、出力ごとに計算のとおりに映る", arguments: [(0, Set([0, 1, 2])), (1, Set([0, 1]))])
    func example_config_is_projected(index: Int, shown: Set<Int>) throws {
        let config = try MappingConfig.decode(Data(contentsOf: Self.example))
        try check(regions: config.outputs[index].regions, layers: config.layers, shown: shown)
    }

    @Test("設定から、出力ごとの絵を PNG に書き出す")
    func example_config_is_exported() throws {
        let config = try MappingConfig.decode(Data(contentsOf: Self.example))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ProjectionExport.write(config, to: folder, size: PixelSize(width: 320, height: 180))
        #expect(files.map(\.lastPathComponent) == ["output-1.png", "output-2.png"])
        for file in files {
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 320 && image.height == 180)
            #expect(image.colorSpace?.isWideGamutRGB == true)
        }
    }

    @Test("新規の設定を書き出すと、面に貼った模様が、番号でなく円の付いた絵のまま映る")
    func new_document_is_exported_with_its_pattern() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ProjectionExport.write(.newDocument(), to: folder, size: PixelSize(width: 1920, height: 1080))
        let file = try #require(files.first)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // 中心 (960, 540)・半径 432 の円の、右上 30 度の点
        let point = try #require(image.cropping(to: CGRect(x: 1334, y: 324, width: 1, height: 1)))
        var pixel: [UInt8] = [0, 0, 0, 0]
        let context = try #require(
            CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(point, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(pixel[0] < 100 && pixel[1] > 200 && pixel[2] > 200, "円の色が違う: \(pixel)")
    }

    @Test("選んだ面は白一色に光り、上の面とマスクに覆われた所と、隠した面は光らない")
    func highlighted_surface_is_white_only_where_it_shows() throws {
        let renderer = try #require(Renderer())
        let placement = Self.placement
        func surface(_ name: String, x: Double, width: Double) -> MappingConfig.Layer {
            .surface(
                .init(
                    id: .init(name), name: name, stream: TestPattern.surfaceStream,
                    covering: .init(x: x, y: 0, width: width, height: 1080)))
        }
        // 左から: 光る・上の面に覆われる・マスクに覆われる・面の外
        let mask = MappingConfig.Mask(
            id: .init("mask"), name: "mask", inverted: true,
            points: Self.quad([(960, -10), (1440, -10), (1440, 1090), (960, 1090)]))
        let config = MappingConfig(
            layers: [surface("lit", x: 0, width: 1440), surface("over", x: 480, width: 480), .mask(mask)],
            outputs: [
                .init(
                    display: .init(name: "PJ", id: 0),
                    regions: [.init(id: .init("a"), name: "a", placement: placement)])
            ])
        let session = EditorSession(document: EditorDocument(config: config))
        session.selection.select(.layer(.init("lit")))
        session.highlightsSelection = true

        let textures = TestPatternTextures(device: renderer.device)
        /// 横に 4 等分した所ごとの、白い画素の割合。
        func whites() throws -> [Double] {
            let output = try #require(session.document.config.outputs.first)
            let content = session.content(for: output)
            let image = try #require(
                renderer.image(
                    regions: output.regions, layers: content.layers, frames: textures.frames(for: content.patterns),
                    width: Self.size.width, height: Self.size.height))
            let quarter = Self.size.width / 4
            return (0..<4).map { part in
                var count = 0
                // 継ぎ目の画素は数えない
                for row in 0..<Self.size.height {
                    for column in (part * quarter + 2)..<((part + 1) * quarter - 2) {
                        let offset = (row * Self.size.width + column) * 4
                        if image.bytes[offset..<(offset + 3)].allSatisfy({ $0 >= 254 }) { count += 1 }
                    }
                }
                return Double(count) / Double(Self.size.height * (quarter - 4))
            }
        }
        let lit = try whites()
        #expect(lit[0] == 1)
        #expect(lit[1] < 0.2)
        #expect(lit[2] == 0 && lit[3] == 0)
        session.setVisible(false, for: .init("lit"))
        #expect(try whites()[0] == 0)
    }

    @Test("モデルの例も書き出せ、2 台とも箱が映る")
    func model_example_is_exported() throws {
        let config = try MappingConfig.load(from: Self.examples.appendingPathComponent("model.json"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ProjectionExport.write(config, to: folder, size: PixelSize(width: 320, height: 180))
        #expect(files.count == 2)

        let renderer = try #require(Renderer())
        let library = ModelLibrary(device: renderer.device)
        library.update(config)
        #expect(library.problems.isEmpty && config.viewProblems.isEmpty)
        let frames = ["main": try Picture(route: .generated, width: 64, height: 64).frame(for: renderer)]
        for output in config.outputs {
            let cost = renderer.draw(
                regions: output.regions, layers: config.layers, frames: frames, models: library.models,
                into: try Self.target(for: renderer))
            #expect(cost?.layerCount == 1)
        }
    }

    @Test("モデルが読めないか視点が決まらなければ、理由を示して書き出さない")
    func unusable_models_are_reported() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("box.obj")
        try Data("v 0 0 x\n".utf8).write(to: file)
        var region = Self.calibrated(Self.projectors[0]).region
        region.view = .init(points: Array(try #require(region.view).points.prefix(4)))
        let config = MappingConfig(
            layers: [Self.model(file.path)], outputs: [.init(display: .init(name: "PJ", id: 1), regions: [region])])
        #expect(
            throws: ProjectionExport.Failure.notReady([
                "モデルを読めない: box.obj: 1 行目: 「x」は数でない",
                "視点が決まらない: region: 点が 4 つしかない。6 つ以上を対応させる",
            ])
        ) { try ProjectionExport.write(config, to: folder, size: nil) }

        // 直したファイルは、次に設定が変わったときに読み直す
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = ModelLibrary(device: device)
        library.update(config)
        #expect(library.problems.count == 1 && library.models.isEmpty)
        try Data(Self.cube.obj.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 10)], ofItemAtPath: file.path)
        library.update(config)
        #expect(library.problems.isEmpty && library.models.count == 1)
        library.update(MappingConfig())
        #expect(library.models.isEmpty)
    }

    @Test("書き出す大きさは、描ける大きさだけを読む")
    func size_is_parsed() {
        #expect(ProjectionExport.size("1920x1080") == PixelSize(width: 1920, height: 1080))
        for text in ["", "1920", "1920x", "0x1080", "1920x1080x1", "20000x100"] {
            #expect(ProjectionExport.size(text) == nil, "\(text)")
        }
    }
}
