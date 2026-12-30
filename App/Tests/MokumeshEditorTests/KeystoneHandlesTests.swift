// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import Testing

@Suite("台形補正の隅を掴む")
struct KeystoneHandlesTests {
    /// 960×540 の窓に出した、2×2 に割った出力。4 台の内側の隅が (480, 270) に集まる。
    private static let quarters = (0..<4).map { index in
        MappingConfig.Region(
            id: .init("r\(index + 1)"), name: "PJ \(index + 1)",
            rect: .init(x: Double(index % 2) / 2, y: Double(index / 2) / 2, width: 0.5, height: 0.5))
    }

    private func hit(
        _ x: Double, _ y: Double, regions: [MappingConfig.Region] = Self.quarters, selected: String? = nil
    ) -> KeystoneHandles.Hit? {
        KeystoneHandles.hit(
            Point(x: x, y: y), regions: regions, width: 960, height: 540,
            isSelected: { $0.rawValue == selected })
    }

    @Test("重なった隅は、選んでいる領域のものを掴む", arguments: [("r1", 2), ("r2", 3), ("r3", 1), ("r4", 0)])
    func selected_region_wins(region: String, corner: Int) {
        // どの領域の側から掴んでも同じ
        for (dx, dy) in [(-5.0, -5.0), (5, -5), (-5, 5), (5, 5), (0, 0)] {
            #expect(hit(480 + dx, 270 + dy, selected: region) == .init(region: .init(region), corner: corner))
        }
    }

    @Test("重なった隅のどの領域も選んでいなければ、掴んだ所にある領域のものを掴む")
    func region_under_the_pointer_wins() {
        #expect(hit(475, 265) == .init(region: .init("r1"), corner: 2))
        #expect(hit(485, 265) == .init(region: .init("r2"), corner: 3))
        #expect(hit(475, 275) == .init(region: .init("r3"), corner: 1))
        #expect(hit(485, 275) == .init(region: .init("r4"), corner: 0))
    }

    @Test("見分けられるだけ離れた隅は、選んでいない領域のものでも掴める")
    func separate_corner_of_another_region() {
        var regions = Self.quarters
        // PJ 2 の左下の隅だけを、右へ 24 point 離す
        regions[1].keystone[3] = Point(x: 0.05, y: 1)
        #expect(hit(480, 270, regions: regions, selected: "r2")?.region != .init("r2"))
        #expect(hit(504, 270, regions: regions, selected: "r1") == .init(region: .init("r2"), corner: 3))
    }

    @Test("届く隅が無ければ掴まない")
    func nothing_in_reach() {
        #expect(hit(240, 135, selected: "r1") == nil)
        #expect(hit(480 + 33, 270) == nil)
    }
}
