// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import Testing
import simd

@Suite("反転と遅延の設定")
struct FlipTests {
    private typealias Flip = MappingConfig.Flip

    /// 左右も上下も対称でない台形補正。
    private static let keystone = [
        Point(x: 0.12, y: 0.05), Point(x: 0.93, y: 0.16), Point(x: 0.86, y: 0.94), Point(x: 0.04, y: 0.82),
    ]
    private static let placement = MappingConfig.Rect(x: 300, y: 200, width: 1600, height: 900)

    private func config(flip: Flip = Flip(), delay: Int = 0) -> MappingConfig {
        let region = MappingConfig.Region(
            id: .init("r0"), name: "PJ", placement: Self.placement, keystone: Self.keystone, flip: flip)
        return MappingConfig(
            outputs: [.init(id: .init("o0"), display: .init(name: "PJ", id: 1), regions: [region], delay: delay)])
    }

    /// 受け持つ範囲の左上・右上・右下・左下の順に、映る先の隅の添字を並べる。
    @Test(
        "反転すると、受け持つ範囲の隅が、台形補正の反対側の隅に映る",
        arguments: [
            (false, false, [0, 1, 2, 3]), (true, false, [1, 0, 3, 2]), (false, true, [3, 2, 1, 0]),
            (true, true, [2, 3, 0, 1]),
        ])
    func corners_swap_inside_the_keystone(horizontal: Bool, vertical: Bool, order: [Int]) throws {
        let region = try #require(
            config(flip: Flip(horizontal: horizontal, vertical: vertical)).region(.init("r0")))
        let toRegion = try #require(region.stageToRegion), toStage = try #require(region.regionToStage)
        #expect(region.keystone == Self.keystone)
        for (corner, target) in zip(MappingConfig.Quad.corners(of: Self.placement), order) {
            let shown = toRegion * SIMD3(corner.x, corner.y, 1)
            #expect(abs(shown.x / shown.z - Self.keystone[target].x) < 1e-9)
            #expect(abs(shown.y / shown.z - Self.keystone[target].y) < 1e-9)
            let back = toStage * SIMD3(Self.keystone[target].x, Self.keystone[target].y, 1)
            #expect(abs(back.x / back.z - corner.x) < 1e-6)
            #expect(abs(back.y / back.z - corner.y) < 1e-6)
        }
    }

    @Test("反転と遅延は書いて読み戻せ、書かれていない設定では、反転なし・遅延 0 になる")
    func round_trips() throws {
        let changed = config(flip: Flip(horizontal: true), delay: 8)
        #expect(try MappingConfig.decode(changed.encode()) == changed)

        var json = try #require(JSONSerialization.jsonObject(with: changed.encode()) as? [String: Any])
        var outputs = try #require(json["outputs"] as? [[String: Any]])
        var regions = try #require(outputs[0]["regions"] as? [[String: Any]])
        #expect(regions[0].removeValue(forKey: "flip") != nil)
        #expect(outputs[0].removeValue(forKey: "delay") != nil)
        outputs[0]["regions"] = regions
        json["outputs"] = outputs
        #expect(try MappingConfig.decode(JSONSerialization.data(withJSONObject: json)) == config())
    }

    @Test("選べない遅延は読まない", arguments: [-1, 9])
    func out_of_range_delay_is_rejected(delay: Int) throws {
        let data = try config(delay: delay).encode()
        #expect(throws: MappingConfig.LoadError.invalidDelay(output: "PJ")) { try MappingConfig.decode(data) }
    }

    @Test("出力を割り直すと、反転は失われるものに数え、遅延は残る")
    func split_drops_flip_and_keeps_delay() {
        #expect(config().outputs[0].splitLoss.flipped.isEmpty)
        var flipped = config(flip: Flip(vertical: true), delay: 3)
        #expect(flipped.outputs[0].splitLoss.flipped == ["PJ"])
        let isSplit = flipped.splitOutput(.init("o0"), into: .init(columns: 2, rows: 1), size: (1920, 1080))
        #expect(isSplit)
        #expect(flipped.outputs[0].regions.map(\.flip) == [Flip(), Flip()])
        #expect(flipped.outputs[0].delay == 3)
    }
}
