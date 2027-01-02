// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeshMapping
import Testing
import simd

@testable import mokumesh

/// 一様な白を台ごとに描き、量子化の前の明るさを、同じ点を照らす台どうしで足し合わせる (#68)。
@MainActor
@Suite(
    "重なりのブレンドの絵", .serialized,
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "GPU の無い実行環境ではスキップする"))
struct BlendProjectionTests {
    private typealias Rect = MappingConfig.Rect

    /// 台 1 つの像の明るさ (線形)。
    private struct Light {
        let width: Int
        let height: Int
        let values: [Float16]

        subscript(_ column: Int, _ row: Int) -> Double { Double(values[(row * width + column) * 4]) }

        /// 像の中の位置 (画素) の明るさ。まわりの 4 画素を線形に補間する。
        func at(_ x: Double, _ y: Double) -> Double {
            let left = Int((x - 0.5).rounded(.down)), top = Int((y - 0.5).rounded(.down))
            let fx = x - 0.5 - Double(left), fy = y - 0.5 - Double(top)
            return (self[left, top] * (1 - fx) + self[left + 1, top] * fx) * (1 - fy)
                + (self[left, top + 1] * (1 - fx) + self[left + 1, top + 1] * fx) * fy
        }
    }

    /// 領域を 1 つずつ持つ出力を並べた設定。
    private static func config(_ regions: [MappingConfig.Region], layers: [MappingConfig.Layer] = []) -> MappingConfig {
        var config = MappingConfig(
            outputs: regions.map { .init(id: .init($0.name), display: .init(name: $0.name, id: 0), regions: [$0]) })
        if let bounds = config.stageBounds {
            config.layers = [.surface(.init(id: .init("wall"), name: "wall", covering: bounds))] + layers
        }
        return config
    }

    /// 全部の面に白を映したときの、台ごとの像。
    ///
    /// - Parameter level: 白の明るさ (線形)。作品の絵は 1 を超えうる。
    private static func lights(
        _ config: MappingConfig, width: Int, height: Int, solids: [String: TestSolid] = [:], level: Float16 = 1
    ) throws -> [Light] {
        let renderer = try #require(Renderer(targetFormat: .rgba16Float))
        let texel = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        texel.usage = .shaderRead
        let white = try #require(renderer.device.makeTexture(descriptor: texel))
        white.replace(
            region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [level, level, level, 1],
            bytesPerRow: 8)
        let frames = ["main": SourceFrame(generated: white)]
        let models = try solids.mapValues { try $0.model(for: renderer) }
        let blending = try #require(renderer.blending(for: config, models: models))
        return try config.outputs.map { output in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .shared
            let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
            try #require(
                renderer.draw(
                    regions: output.regions, layers: config.layers, frames: frames, models: models, blending: blending,
                    into: target) != nil)
            var values = [Float16](repeating: 0, count: width * height * 4)
            target.getBytes(
                &values, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return Light(width: width, height: height, values: values)
        }
    }

    // MARK: - 平面

    /// 240×135 の台を、横に 40・縦に 35 画素ずつ重ねて並べる。像の 1 画素が、ステージの 1 画素になる。
    private static func grid(_ columns: Int, _ rows: Int, shift: Int = 0) -> [MappingConfig.Region] {
        (0..<columns * rows).map { index in
            let column = index % columns, row = index / columns
            return .init(
                id: .init("r\(index)"), name: "r\(index)",
                placement: Rect(
                    x: Double(column * 200 + row * shift), y: Double(row * 100 + column * shift), width: 240, height: 135))
        }
    }

    /// ステージの画素ごとの、照らす台の数と、明るさの合計。
    private static func total(_ regions: [MappingConfig.Region], _ lights: [Light]) -> [SIMD2<Int>: (count: Int, sum: Double)]
    {
        var total: [SIMD2<Int>: (count: Int, sum: Double)] = [:]
        for (region, light) in zip(regions, lights) {
            for row in 0..<light.height {
                for column in 0..<light.width {
                    let point = SIMD2(Int(region.placement.x) + column, Int(region.placement.y) + row)
                    let known = total[point] ?? (0, 0)
                    total[point] = (known.count + 1, known.sum + light[column, row])
                }
            }
        }
        return total
    }

    @Test(
        "1・2・4・9 台で照らした白は、どの点でも合わせて 1 台分の明るさになる",
        arguments: [(1, 1), (2, 1), (2, 2), (3, 3)], [0, 7])
    func white_adds_up_to_one(grid: (columns: Int, rows: Int), shift: Int) throws {
        let regions = Self.grid(grid.columns, grid.rows, shift: shift)
        let lights = try Self.lights(Self.config(regions), width: 240, height: 135)
        let total = Self.total(regions, lights)
        let worst = total.values.map { abs($0.sum - 1) }.max() ?? 1
        #expect(worst <= 0.001, "1 からの差の最大 \(worst)")
        #expect(total.values.map(\.count).max() == min(grid.columns, 2) * min(grid.rows, 2))
    }

    @Test("1 を超える明るさの絵でも、重なりだけが明るくならない")
    func bright_picture_has_no_bright_band() throws {
        let regions = Self.grid(2, 2)
        let lights = try Self.lights(Self.config(regions), width: 240, height: 135, level: 3)
        let worst = Self.total(regions, lights).values.map { abs($0.sum - 1) }.max() ?? 1
        #expect(worst <= 0.001, "1 からの差の最大 \(worst)")
    }

    @Test("重みは、ほかの台が照らす縁で 0 になり、途中で段が付かない")
    func weight_fades_without_steps() throws {
        let light = try Self.lights(Self.config(Self.grid(3, 3)), width: 240, height: 135)[4]
        for column in 0..<240 {
            #expect(light[column, 0] < 0.001 && light[column, 134] < 0.001)
            for row in 0..<134 {
                // 35 画素で 1 から 0 まで下がる曲線の、いちばん急な所は 1 画素に 2/35
                #expect(abs(light[column, row] - light[column, row + 1]) < 0.06)
            }
        }
        #expect(light[120, 67] == 1)
    }

    @Test("ブレンドを切った台はそのままの明るさで映り、ほかの台は残りで 1 にする")
    func unblended_projector_is_left_out() throws {
        var regions = Self.grid(3, 1)
        regions[1].blend = false
        let lights = try Self.lights(Self.config(regions), width: 240, height: 135)
        for light in lights { #expect(light.values.allSatisfy { $0 == 1 }) }
    }

    @Test("1 つの出力を割っても、重なる台を含めて絵が変わらない")
    func split_keeps_the_picture() throws {
        let whole = Self.config(Self.grid(2, 2))
        var split = whole
        let isSplit = split.splitOutput(.init("r0"), into: SplitGrid(columns: 2, rows: 2), size: (240, 135))
        #expect(isSplit)
        let before = try Self.lights(whole, width: 240, height: 135)
        let after = try Self.lights(split, width: 240, height: 135)
        let worst = zip(before, after).map { before, after in
            zip(before.values, after.values).map { abs(Double($0) - Double($1)) }.max() ?? 1
        }
        #expect(worst.allSatisfy { $0 <= 0.001 }, "出力ごとの差の最大 \(worst)")
    }

    // MARK: - モデル

    private static let size = (width: 960, height: 540)
    private static let cube = TestSolid.box(.zero, SIMD3(1, 1, 1))
    /// 箱の角の手前に立つ細い柱。
    private static let pole = TestSolid.box(SIMD3(1.15, 0, 1.15), SIMD3(1.3, 0.9, 1.3))
    private static let projectors = [
        TestProjector(eye: SIMD3(2.2, 1.9, 2.4), target: SIMD3(0.5, 0.45, 0.5), focal: 1.6),
        TestProjector(eye: SIMD3(-1.6, 0.8, 2.6), target: SIMD3(0.5, 0.5, 0.5), focal: 1.5),
        TestProjector(eye: SIMD3(0.7, 2.6, 2.9), target: SIMD3(0.6, 0.4, 0.6), focal: 1.6),
    ]

    /// 箱へ向けた 3 台。壁の受け持つ範囲も、横に重なる。
    private static func scene(_ solids: [String: TestSolid]) -> MappingConfig {
        let regions = projectors.enumerated().map { index, projector in
            MappingConfig.Region(
                id: .init("r\(index)"), name: "r\(index)",
                placement: Rect(x: Double(index) * 600, y: 0, width: 1920, height: 1080),
                view: .init(points: (cube.vertices + pole.vertices).map { .init(model: $0, image: projector.image($0)) }))
        }
        return config(
            regions,
            layers: solids.keys.sorted().map { .surface(.init(id: .init($0), name: $0, shape: .model(path: $0))) })
    }

    /// 像の位置のまわりで、`isLit` がそろっているか。境の近くで混じるなら `nil`。
    private static func agreed(_ image: Point, _ isLit: (Point) -> Bool) -> Bool? {
        let first = isLit(image)
        for x in [-2.0, 0, 2] {
            for y in [-2.0, 0, 2] {
                let near = Point(x: image.x + x / Double(size.width), y: image.y + y / Double(size.height))
                if isLit(near) != first { return nil }
            }
        }
        return first
    }

    private static func isInside(_ image: Point) -> Bool {
        (0...1).contains(image.x) && (0...1).contains(image.y)
    }

    /// 立体の面の上の点と、点を照らす台ごとの明るさ。照らすかどうかが決まらない、境の近くの点は除く。
    private static func samples(
        _ solid: TestSolid, _ lights: [Light]
    ) -> [(point: SIMD3<Double>, normal: SIMD3<Double>, lights: [Int: Double])] {
        var samples: [(point: SIMD3<Double>, normal: SIMD3<Double>, lights: [Int: Double])] = []
        let steps = 14
        for (part, corners) in solid.triangles.enumerated() {
            let (a, b, c) = (corners[0].position, corners[1].position, corners[2].position)
            let normal = simd_normalize(simd_cross(b - a, c - a))
            for i in 1..<steps - 1 {
                for j in 1..<steps - i {
                    let point = a + (b - a) * (Double(i) / Double(steps)) + (c - a) * (Double(j) / Double(steps))
                    if let seen = Self.lights(of: part, at: point, solid, lights) { samples.append((point, normal, seen)) }
                }
            }
        }
        return samples
    }

    /// 三角形 `part` の上の点を照らす台ごとの明るさ。どれかの台で、照らすかどうかが決まらなければ `nil`。
    private static func lights(
        of part: Int, at point: SIMD3<Double>, _ solid: TestSolid, _ lights: [Light]
    ) -> [Int: Double]? {
        var seen: [Int: Double] = [:]
        for (index, projector) in projectors.enumerated() {
            let image = projector.image(Point3(x: point.x, y: point.y, z: point.z))
            // 箱の 1 つの面は、続いた 2 つの三角形
            let isLit = agreed(image) { at in
                guard isInside(at), let hit = solid.hit(from: projector, at: at) else { return false }
                return hit.part / 2 == part / 2
            }
            guard let isLit else { return nil }
            if isLit { seen[index] = lights[index].at(image.x * Double(size.width), image.y * Double(size.height)) }
        }
        return seen
    }

    @Test("モデルの面は、見えている台だけで、合わせて 1 台分の明るさになる。隠れた所も、後ろの壁も同じ")
    func solids_are_lit_once() throws {
        let solids = ["cube": Self.cube, "pole": Self.pole]
        let config = Self.scene(solids)
        let lights = try Self.lights(config, width: Self.size.width, height: Self.size.height, solids: solids)
        var both = Self.cube
        both.triangles += Self.pole.triangles

        var counts: [Int: Int] = [:]
        var worst = 0.0
        for sample in Self.samples(both, lights) where !sample.lights.isEmpty {
            counts[sample.lights.count, default: 0] += 1
            worst = max(worst, abs(sample.lights.values.reduce(0, +) - 1))
        }
        #expect(worst < 0.02, "1 からの差の最大 \(worst)")
        #expect((1...3).allSatisfy { counts[$0, default: 0] > 20 }, "照らす台の数ごとの点 \(counts)")

        // 壁の点は、台から見て立体の後ろになる所だけ、その台では照らせない
        counts = [:]
        worst = 0
        for y in stride(from: 11.0, to: 1080, by: 17) {
            for x in stride(from: 11.0, to: 3120, by: 17) {
                var sum = 0.0, count = 0, isClear = true
                for (index, region) in config.outputs.flatMap(\.regions).enumerated() {
                    let image = Point(x: (x - region.placement.x) / 1920, y: y / 1080)
                    let isLit = Self.agreed(image) {
                        Self.isInside($0) && both.hit(from: Self.projectors[index], at: $0) == nil
                    }
                    guard let isLit else {
                        isClear = false
                        break
                    }
                    if isLit {
                        sum += lights[index].at(image.x * Double(Self.size.width), image.y * Double(Self.size.height))
                        count += 1
                    }
                }
                guard isClear, count > 0 else { continue }
                counts[count, default: 0] += 1
                worst = max(worst, abs(sum - 1))
            }
        }
        #expect(worst < 0.02, "壁の、1 からの差の最大 \(worst)")
        #expect((1...3).allSatisfy { counts[$0, default: 0] > 20 }, "照らす台の数ごとの壁の点 \(counts)")
    }

    /// 箱だけなら、ほかの面に隠れる境は無く、重みは像の縁までの距離と角度だけで決まる。
    @Test("モデルの面では、正面から当たる台ほど重みが大きい")
    func facing_projector_weighs_more() throws {
        let solids = ["cube": Self.cube]
        let lights = try Self.lights(
            Self.scene(solids), width: Self.size.width, height: Self.size.height, solids: solids)
        var count = 0
        var worst = 0.0
        for sample in Self.samples(Self.cube, lights) where sample.lights.count > 1 {
            let reaches = sample.lights.keys.reduce(into: [Int: Double]()) { reaches, index in
                let projector = Self.projectors[index]
                let image = projector.image(Point3(x: sample.point.x, y: sample.point.y, z: sample.point.z))
                let edge = min(image.x, 1 - image.x) * min(image.y, 1 - image.y)
                reaches[index] = pow(edge * simd_dot(sample.normal, simd_normalize(projector.eye - sample.point)), 2)
            }
            let sum = reaches.values.reduce(0, +)
            for (index, light) in sample.lights { worst = max(worst, abs(light - reaches[index, default: 0] / sum)) }
            count += 1
        }
        #expect(worst < 0.01, "式との差の最大 \(worst)")
        #expect(count > 50)
    }

    @Test("奥行きの絵は、モデルか視点が変わったときだけ描き直す")
    func depth_is_reused() throws {
        let renderer = try #require(Renderer())
        let models = ["cube": try Self.cube.model(for: renderer)]
        var config = Self.scene(["cube": Self.cube])
        let first = try #require(renderer.blending(for: config, models: models))
        #expect(first.solids.slices.count == 3)
        config.updateRegion(.init("r0")) { $0.placement.x = 50 }
        #expect(try #require(renderer.blending(for: config, models: models)).solids === first.solids)
        config.updateRegion(.init("r0")) { $0.blend = false }
        let fewer = try #require(renderer.blending(for: config, models: models))
        #expect(fewer.solids !== first.solids && fewer.solids.slices.count == 2)
        #expect(fewer.stages[.init("r0")] == nil)
    }
}
