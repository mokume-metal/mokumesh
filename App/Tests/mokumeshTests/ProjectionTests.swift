// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import Metal
import MokumeshEditor
import MokumeshMapping
import Testing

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
    /// - Parameter shown: 絵のどこかに出るはずの層の添字。設定の書き間違いで、何も映らないまま通るのを避ける。
    private func check(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], shown: Set<Int>,
        pictures: [String: Picture] = [
            "main": Picture(route: .generated, width: 256, height: 144),
            "other": Picture(route: .generated, width: 200, height: 160, swapped: true),
        ],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let renderer = try #require(Renderer(), sourceLocation: sourceLocation)
        let (width, height) = Self.size
        let image = try #require(
            renderer.image(
                regions: regions, layers: layers, frames: try pictures.mapValues { try $0.frame(for: renderer) },
                width: width, height: height), sourceLocation: sourceLocation)
        let reference = ProjectionReference(
            regions: regions, layers: layers, pictures: pictures, width: width, height: height)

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
                seen.formUnion(covering)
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

    @Test("1 つの出力を割った領域は、それぞれの受け持つ範囲と台形補正で映る")
    func output_is_split_into_regions() throws {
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
        try check(regions: regions, layers: [Self.wall, Self.box, mask], shown: [0, 1, 2])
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

    // MARK: - 設定の例

    private static let example = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../../Schemas/examples/mapping.json").standardizedFileURL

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

    @Test("書き出す大きさは、描ける大きさだけを読む")
    func size_is_parsed() {
        #expect(ProjectionExport.size("1920x1080") == PixelSize(width: 1920, height: 1080))
        for text in ["", "1920", "1920x", "0x1080", "1920x1080x1", "20000x100"] {
            #expect(ProjectionExport.size(text) == nil, "\(text)")
        }
    }
}
