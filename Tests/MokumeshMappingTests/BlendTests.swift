// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import Testing
import simd

@Suite("重なりの重み")
struct BlendTests {
    private typealias Rect = MappingConfig.Rect

    private static func quad(_ points: [(Double, Double)]) -> [Point] { points.map { Point(x: $0.0, y: $0.1) } }

    /// 領域を 1 つずつ持つ出力を並べた設定。領域の ID は `r0`・`r1`…
    private func config(_ regions: [MappingConfig.Region]) -> MappingConfig {
        MappingConfig(
            outputs: regions.enumerated().map { index, region in
                var region = region
                region.id = .init("r\(index)")
                return .init(display: .init(name: "PJ \(index)", id: UInt32(index)), regions: [region])
            })
    }

    /// 1920×1080 の台を、横に 200・縦に 160 画素ずつ重ねて並べる。
    private func grid(_ columns: Int, _ rows: Int) -> MappingConfig {
        config(
            (0..<columns * rows).map { index in
                .init(
                    name: "PJ",
                    placement: Rect(
                        x: Double(index % columns) * 1720, y: Double(index / columns) * 920, width: 1920, height: 1080))
            })
    }

    private func weight(_ config: MappingConfig, _ index: Int, _ x: Double, _ y: Double) -> Double {
        config.blendWeights(at: Point(x: x, y: y))[.init("r\(index)")] ?? 0
    }

    /// ステージの外形の中を、縁を避けて `step` 画素おきに調べる。
    private func points(_ config: MappingConfig, step: Double) throws -> [Point] {
        let bounds = try #require(config.stageBounds)
        return stride(from: bounds.y + 0.5, to: bounds.maxY, by: step).flatMap { y in
            stride(from: bounds.x + 0.5, to: bounds.maxX, by: step).map { Point(x: $0, y: y) }
        }
    }

    @Test("1・2・4・9 台の並びで、ステージのどの点でも重みの合計が 1 になる", arguments: [(1, 1), (2, 1), (2, 2), (3, 3)])
    func weights_sum_to_one(columns: Int, rows: Int) throws {
        let config = grid(columns, rows)
        for point in try points(config, step: 23) {
            let weights = config.blendWeights(at: point)
            #expect(abs(weights.values.reduce(0, +) - 1) < 1e-12, "\(point)")
            #expect(weights.values.allSatisfy { $0 > 0 && $0 <= 1 })
        }
    }

    @Test("ほかの台が照らす縁で 0 になり、そこまで段も折れ目も無くつながる")
    func weight_fades_smoothly() {
        // 右の台は、上へ 100 画素ずれている
        let config = config([
            .init(name: "左", placement: Rect(x: 0, y: 0, width: 1920, height: 1080)),
            .init(name: "右", placement: Rect(x: 1720, y: -100, width: 1920, height: 1080)),
        ])
        #expect(weight(config, 0, 1719, 500) == 1)
        #expect(weight(config, 0, 1919.999, 500) < 1e-9)
        #expect(weight(config, 0, 1921, 500) == 0)
        var last = 1.0
        var lastStep = 0.0
        for x in stride(from: 1715.5, to: 1925, by: 1) {
            let value = weight(config, 0, x, 500)
            #expect(value <= last)
            // 200 画素で 1 から 0 まで下がる。1 画素の変わりようも、その変わり方もわずか
            #expect(last - value < 0.012)
            #expect(abs(last - value - lastStep) < 0.0005)
            (last, lastStep) = (value, last - value)
        }
        // 上の縁も、右の台が続けて照らす所では 0 に近づく
        #expect(weight(config, 0, 1820, 0.01) < 1e-6)
        // 右の台だけが照らす所は、縁の際まで弱めない
        #expect(weight(config, 1, 2500, -99.999) == 1)
    }

    @Test("上下がそろった 2 台では、重みは横の位置だけで決まり、重なりの真ん中で半分ずつになる")
    func level_pair_blends_horizontally() {
        let pair = grid(2, 1)
        for y in [0.5, 3, 200, 540, 1079.5] {
            #expect(abs(weight(pair, 0, 1820, y) - 0.5) < 1e-12)
            #expect(abs(weight(pair, 0, 1770, y) - weight(pair, 0, 1770, 540)) < 1e-12)
        }
        // 2×2 の角の真ん中では 4 台が等しく照らす
        let four = grid(2, 2)
        for index in 0..<4 { #expect(abs(weight(four, index, 1820, 1000) - 0.25) < 1e-12) }
    }

    @Test("台を足す・動かすと重みが変わり、切った台はほかの台の重みに数えない")
    func weights_follow_the_config() throws {
        var config = grid(2, 1)
        let id = MappingConfig.RegionID("r1")
        #expect(weight(config, 0, 1820, 540) < 0.51)
        config.updateRegion(id) { $0.placement.x = 1900 }
        #expect(weight(config, 0, 1820, 540) == 1)
        config.updateRegion(id) { $0.placement.x = 1720 }
        #expect(config.blendRanges[.init("r0")]?.map(\.region.rawValue) == ["r0", "r1"])
        config.updateRegion(id) { $0.blend = false }
        #expect(config.blendWeights(at: Point(x: 1820, y: 540)) == [.init("r0"): 1])
        #expect(config.blendRanges[.init("r0")]?.map(\.region.rawValue) == ["r0"])
        #expect(config.blendRanges[id] == nil)
    }

    @Test("重ならない台は、重みを決める台に入らない")
    func only_overlapping_projectors_count() {
        let nine = grid(3, 3)
        #expect(Set(nine.blendRanges[.init("r0")]?.map(\.region.rawValue) ?? []) == ["r0", "r1", "r3", "r4"])
        #expect(nine.blendRanges[.init("r4")]?.count == 9)
        #expect(nine.blendRanges[.init("r4")]?.first?.region.rawValue == "r4")
        // 縁が触れるだけの台は重ならない
        let touching = config([
            .init(name: "左", placement: Rect(x: 0, y: 0, width: 100, height: 100)),
            .init(name: "右", placement: Rect(x: 100, y: 0, width: 100, height: 100)),
        ])
        #expect(touching.blendRanges[.init("r0")]?.count == 1)
    }

    @Test("台形補正が領域の中に収まっていれば、重みは変わらない")
    func keystone_inside_the_region_keeps_weights() throws {
        let plain = grid(2, 2)
        var keystoned = plain
        for index in 0..<4 {
            keystoned.updateRegion(.init("r\(index)")) {
                $0.keystone = Self.quad([(0.3, 0), (0.8, 0.1), (1, 0.9), (0, 0.7)])
            }
        }
        for point in try points(plain, step: 131) {
            let before = plain.blendWeights(at: point), after = keystoned.blendWeights(at: point)
            #expect(before.allSatisfy { abs($0.value - (after[$0.key] ?? 0)) < 1e-12 })
        }
    }

    @Test("台形補正で領域の外へはみ出した所は、照らさないものとして、残りの台で 1 にする")
    func clipped_range_does_not_count() throws {
        var config = grid(2, 1)
        // 左の台の右上の隅を、領域の外へ引く
        config.updateRegion(.init("r0")) { $0.keystone = Self.quad([(0, 0), (1.05, 0), (1, 1), (0, 1)]) }
        let region = try #require(config.region(.init("r0")))
        let toRegion = try #require(region.stageToRegion)
        var clipped = 0
        for point in try points(config, step: 7) where point.x < 1920 {
            let p = toRegion * SIMD3(point.x, point.y, 1)
            let isShown = p.x < p.z
            let weights = config.blendWeights(at: point)
            #expect((weights[region.id] ?? 0 > 0) == isShown, "\(point)")
            if !isShown, point.x > 1720 {
                clipped += 1
                #expect(weights == [.init("r1"): 1])
            }
        }
        #expect(clipped > 0)
        // はみ出した縁へ近づくと、段を作らずに 0 へ下がる
        let edge = try #require(
            stride(from: 1920.0, to: 1720, by: -0.01).first {
                let p = toRegion * SIMD3($0, 20, 1)
                return p.x < p.z
            })
        #expect(weight(config, 0, edge - 0.1, 20) < 1e-3)
    }

    @Test("隙間なく並べた台は 1 台と同じに扱い、出力を割っても、ほかの台の重みも割った台の重みも変わらない")
    func split_keeps_weights() throws {
        let whole = grid(2, 2)
        // 横 3 つは 1920 を割り切り、縦 7 つは割り切れない
        for split in [SplitGrid(columns: 2, rows: 1), SplitGrid(columns: 2, rows: 2), SplitGrid(columns: 3, rows: 7)] {
            var config = whole
            let isSplit = config.splitOutput(config.outputs[0].id, into: split, size: (1920, 1080))
            #expect(isSplit)
            let parts = Set(config.outputs[0].regions.map(\.id))
            #expect(parts.count == split.count)
            for point in try points(whole, step: 17) {
                let before = whole.blendWeights(at: point), after = config.blendWeights(at: point)
                let own = after.filter { parts.contains($0.key) }
                // どの点も、割った領域の 1 つだけが受け持つ
                #expect(own.count == (before[.init("r0")] == nil ? 0 : 1), "\(point)")
                #expect(abs((own.first?.value ?? 0) - (before[.init("r0")] ?? 0)) < 1e-9, "\(point)")
                for id in ["r1", "r2", "r3"].map(MappingConfig.RegionID.init) {
                    #expect(abs((after[id] ?? 0) - (before[id] ?? 0)) < 1e-9, "\(point)")
                }
            }
        }
    }

    @Test("つなぎ目は、辺をそっくり分け合い、どちらもブレンドする台の間だけ、縁に数えない")
    func only_full_seams_are_joined() {
        /// 右の領域を変えたときの、つなぎ目の際の左の重み。
        func seam(_ change: (inout MappingConfig.Region) -> Void = { _ in }) -> Double {
            var config = config([
                .init(name: "左", placement: Rect(x: 0, y: 0, width: 960, height: 1080)),
                .init(name: "右", placement: Rect(x: 960, y: 0, width: 960, height: 1080)),
                .init(name: "下", placement: Rect(x: 0, y: 900, width: 1920, height: 1080)),
            ])
            config.updateRegion(.init("r1"), change)
            return weight(config, 0, 959.99, 950)
        }
        let joined = seam(), unblended = seam { $0.blend = false }
        let shifted = seam { $0.placement.y = 100 }, apart = seam { $0.placement.x = 962 }
        // 台形補正ではみ出した台は、つなぎ目の際を照らすとは限らない
        let clipped = seam { $0.keystone = Self.quad([(-0.1, 0), (1, 0), (1, 1), (0, 1)]) }
        #expect(joined > 0.5)
        #expect([unblended, shifted, apart, clipped].allSatisfy { $0 < 1e-6 })
    }

    @Test("切ったことは書いて読み戻せ、書かれていない設定では入になる")
    func blend_round_trips() throws {
        var config = grid(2, 1)
        config.updateRegion(.init("r1")) { $0.blend = false }
        let data = try config.encode()
        #expect(try MappingConfig.decode(data).outputs.flatMap(\.regions).map(\.blend) == [true, false])
        let text = try #require(String(data: data, encoding: .utf8))
        let old = text.replacing(/"blend" : (true|false),\s*/, with: "")
        #expect(!old.contains("blend"))
        #expect(try MappingConfig.decode(Data(old.utf8)).outputs.flatMap(\.regions).map(\.blend) == [true, true])
        #expect(config.outputs[1].splitLoss.unblended == ["PJ"])
        #expect(!config.outputs[1].splitLoss.isEmpty)
    }
}
