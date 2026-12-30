// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import Testing
import simd

@Suite("出力の分割")
struct SplitTests {
    private typealias Rect = MappingConfig.Rect
    private let id = MappingConfig.OutputID("o")

    /// `size` の画素の全体を 1 台で映す出力。ステージの `origin` に置く。
    private func config(
        _ size: (width: Double, height: Double), origin: (x: Double, y: Double) = (0, 0), name: String = "PJ"
    ) -> MappingConfig {
        let placement = Rect(x: origin.x, y: origin.y, width: size.width, height: size.height)
        return MappingConfig(
            layers: [.surface(.init(name: "面", covering: placement))],
            outputs: [.init(id: id, display: .init(name: "分配器", id: 1), regions: [.init(name: name, placement: placement)])])
    }

    private func split(
        _ config: MappingConfig, _ columns: Int, _ rows: Int, size: (width: Double, height: Double)
    ) -> MappingConfig {
        var edited = config
        let done = edited.splitOutput(id, into: .init(columns: columns, rows: rows), size: size)
        #expect(done)
        return edited
    }

    @Test("4K の出力を 2×2 に割ると、1920×1080 の領域が 4 つ、元の範囲を分け合って並ぶ")
    func split_4k_into_quarters() throws {
        let original = config((3840, 2160), origin: (100, 50))
        let edited = split(original, 2, 2, size: (3840, 2160))
        let output = try #require(edited.output(id))
        #expect(
            output.regions.map(\.rect) == [
                .init(x: 0, y: 0, width: 0.5, height: 0.5), .init(x: 0.5, y: 0, width: 0.5, height: 0.5),
                .init(x: 0, y: 0.5, width: 0.5, height: 0.5), .init(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            ])
        #expect(
            output.regions.map(\.placement) == [
                .init(x: 100, y: 50, width: 1920, height: 1080), .init(x: 2020, y: 50, width: 1920, height: 1080),
                .init(x: 100, y: 1130, width: 1920, height: 1080), .init(x: 2020, y: 1130, width: 1920, height: 1080),
            ])
        #expect(output.regions.map(\.name) == ["PJ 1", "PJ 2", "PJ 3", "PJ 4"])
        #expect(output.regions.allSatisfy { $0.keystone == MappingConfig.Quad.unit })
        // ステージの外形と面は変わらない
        #expect(edited.stageBounds == original.stageBounds)
        #expect(edited.layers == original.layers)
        #expect((try? edited.validate()) != nil)
    }

    @Test(
        "割り切れない大きさでも、縁は画素の境に揃い、隙間も重なりもできない",
        arguments: [(1366.0, 768.0), (1920, 1080), (3840, 2160), (3456, 2234), (7, 7)],
        [(1, 1), (3, 1), (3, 2), (5, 7), (7, 5)])
    func cells_tile_the_output(size: (Double, Double), grid: (Int, Int)) throws {
        let edited = split(config((size.0, size.1)), grid.0, grid.1, size: (size.0, size.1))
        let regions = try #require(edited.output(id)?.regions)
        #expect(regions.count == grid.0 * grid.1)
        var covered = 0.0
        for (index, region) in regions.enumerated() {
            let column = index % grid.0, row = index / grid.0
            let left = region.rect.x * size.0, right = region.rect.maxX * size.0
            let top = region.rect.y * size.1, bottom = region.rect.maxY * size.1
            for edge in [left, right, top, bottom] { #expect(abs(edge - edge.rounded()) < 1e-6) }
            // 右と下の縁は、隣の左と上の縁か、出力の端
            let nextRight = column + 1 < grid.0 ? regions[index + 1].rect.x * size.0 : size.0
            let nextBottom = row + 1 < grid.1 ? regions[index + grid.0].rect.y * size.1 : size.1
            #expect(abs(right - nextRight) < 1e-6)
            #expect(abs(bottom - nextBottom) < 1e-6)
            // 等分との差は 1 画素に収まる
            #expect(abs(right - left - size.0 / Double(grid.0)) <= 1)
            #expect(abs(bottom - top - size.1 / Double(grid.1)) <= 1)
            #expect(region.placement.width == (right - left).rounded())
            #expect(region.placement.height == (bottom - top).rounded())
            covered += region.placement.width * region.placement.height
        }
        #expect(covered == size.0 * size.1)
        #expect(edited.stageBounds == Rect(x: 0, y: 0, width: size.0, height: size.1))
    }

    @Test("割った領域は、割る前と同じステージの位置を映す")
    func split_keeps_the_picture() throws {
        let before = config((1366, 768), origin: (-200, 40))
        let after = split(before, 3, 2, size: (1366, 768))
        let whole = try #require(before.outputs[0].regions[0].regionToStage)
        for region in after.outputs[0].regions {
            let part = try #require(region.regionToStage)
            for inside in [(0.1, 0.2), (0.5, 0.5), (0.9, 0.7)] {
                let a = part * SIMD3(inside.0, inside.1, 1)
                let b = whole * SIMD3(
                    region.rect.x + inside.0 * region.rect.width, region.rect.y + inside.1 * region.rect.height, 1)
                #expect(abs(a.x / a.z - b.x / b.z) < 1e-6 && abs(a.y / a.z - b.y / b.z) < 1e-6)
            }
        }
    }

    @Test("割れない数・無い出力は何もしない", arguments: [(0, 1), (1, 0), (-1, 2), (1921, 1), (1, 1081)])
    func impossible_split_is_noop(columns: Int, rows: Int) {
        let original = config((1920, 1080))
        var edited = original
        let done = edited.splitOutput(id, into: .init(columns: columns, rows: rows), size: (1920, 1080))
        let unknown = edited.splitOutput(.init("zz"), into: .init(columns: 2, rows: 2), size: (1920, 1080))
        #expect(!done && !unknown)
        #expect(edited == original)
    }

    @Test("割っただけの出力は、割り直しても 1 台に戻しても失うものが無い", arguments: [(1366.0, 768.0), (3840, 2160)])
    func fresh_split_loses_nothing(width: Double, height: Double) throws {
        let original = config((width, height), origin: (300, 0), name: "左")
        let size = (width: width, height: height)
        #expect(original.outputs[0].splitLoss.isEmpty)
        let first = split(original, 3, 2, size: size)
        #expect(first.outputs[0].splitLoss.isEmpty)
        #expect(first.outputs[0].stageArea == original.outputs[0].regions[0].placement)
        #expect(first.outputs[0].splitGrid(width: width, height: height) == .init(columns: 3, rows: 2))
        let second = split(first, 4, 1, size: size)
        #expect(second.outputs[0].regions.map(\.name) == ["左 1", "左 2", "左 3", "左 4"])
        #expect(second.stageBounds == original.stageBounds)
        let back = split(second, 1, 1, size: size).outputs[0].regions[0]
        #expect(back.name == "左")
        #expect(back.rect == .unit)
        #expect(back.placement == original.outputs[0].regions[0].placement)
    }

    @Test("台形補正・並べ方・名前を変えてあれば、失うものとして挙げる")
    func loss_lists_what_was_set_by_hand() {
        var edited = split(config((3840, 1080)), 2, 1, size: (3840, 1080))
        let left = edited.outputs[0].regions[0].id, right = edited.outputs[0].regions[1].id
        edited.updateRegion(right) { $0.keystone[0] = Point(x: 0.1, y: 0.1) }
        #expect(edited.outputs[0].splitLoss == SplitLoss(keystones: ["PJ 2"]))
        // 1 画素の重なりでも、並べ方を変えたことになる
        edited.setOverlap(1, between: left, and: right)
        #expect(edited.outputs[0].splitLoss == SplitLoss(keystones: ["PJ 2"], arrangement: true))
        edited.updateRegion(left) { $0.name = "壁" }
        #expect(
            edited.outputs[0].splitLoss
                == SplitLoss(keystones: ["PJ 2"], arrangement: true, names: ["壁", "PJ 2"]))
        edited.updateRegion(left) { $0.view = .init(points: []) }
        #expect(edited.outputs[0].splitLoss.views == ["壁"])
        #expect(!SplitLoss(views: ["壁"]).isEmpty)
    }

    @Test("並べ方を変えた出力を割り直すと、左上に、出力の画素の大きさで並べ直す")
    func split_after_rearranging() {
        var edited = split(config((3840, 2160)), 2, 2, size: (3840, 2160))
        // 4 台を横一列に並べる
        for (index, region) in edited.outputs[0].regions.enumerated() {
            edited.moveRegion(region.id, to: Point(x: 500 + Double(index) * 1800, y: 70))
        }
        #expect(edited.outputs[0].stageArea == nil)
        let again = split(edited, 1, 2, size: (3840, 2160))
        #expect(
            again.outputs[0].regions.map(\.placement) == [
                .init(x: 500, y: 70, width: 3840, height: 1080), .init(x: 500, y: 1150, width: 3840, height: 1080),
            ])
    }

    @Test("他の出力の領域は変えない。3 つの出力をそれぞれ 2×2 に割ると 12 台になる")
    func split_several_outputs() {
        var edited = MappingConfig()
        let ids = (1...3).map { number in
            edited.appendOutput(
                display: .init(name: "分配器 \(number)", id: UInt32(number)), regionName: "分配器 \(number)",
                size: (3840, 2160), stream: "main", surfaceName: "面 1")
        }
        let last = edited.output(ids[2])
        edited.splitOutput(ids[0], into: .init(columns: 2, rows: 2), size: (3840, 2160))
        #expect(edited.output(ids[2]) == last)
        edited.splitOutput(ids[1], into: .init(columns: 2, rows: 2), size: (3840, 2160))
        edited.splitOutput(ids[2], into: .init(columns: 2, rows: 2), size: (3840, 2160))
        let regions = edited.outputs.flatMap(\.regions)
        #expect(regions.count == 12)
        #expect(Set(regions.map(\.id)).count == 12)
        #expect(edited.stageBounds == Rect(x: 0, y: 0, width: 11520, height: 2160))
    }

    @Test("等分でない割り方は、列と行の数で表さない")
    func uneven_division_has_no_grid() {
        var edited = split(config((1920, 1080)), 2, 1, size: (1920, 1080))
        edited.outputs[0].regions[0].rect.width = 0.4
        #expect(edited.outputs[0].splitGrid(width: 1920, height: 1080) == nil)
    }

    @Test("割った設定は、書いて読み戻しても変わらない")
    func split_round_trips() throws {
        let edited = split(config((1366, 768)), 3, 3, size: (1366, 768))
        let reread = try MappingConfig.decode(edited.encode())
        #expect(reread == edited)
        #expect(reread.outputs[0].splitGrid(width: 1366, height: 768) == .init(columns: 3, rows: 3))
    }
}
