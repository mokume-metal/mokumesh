// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeshMapping

@Suite("マスク")
struct MaskTests {
    /// 100×100 の正方形の内側 (25〜75) を残すマスク。
    private func window(inverted: Bool = false) -> MappingConfig.Mask {
        MappingConfig.Mask(
            id: .init("mask"), name: "mask", inverted: inverted,
            points: MappingConfig.Quad.corners(of: .init(x: 25, y: 25, width: 50, height: 50)))
    }

    @Test("外側を覆い、反転すると内側を覆う")
    func covers_outside_or_inside_when_inverted() {
        let inside = Point(x: 50, y: 50), outside = Point(x: 10, y: 50)
        #expect(!window().covers(inside))
        #expect(window().covers(outside))
        #expect(window(inverted: true).covers(inside))
        #expect(!window(inverted: true).covers(outside))
    }

    @Test("範囲のどこかを覆うときだけ映る")
    func is_shown_only_where_it_covers() {
        func shown(_ mask: MappingConfig.Mask, _ x: Double, _ y: Double, _ side: Double) -> Bool {
            MappingConfig.Layer.mask(mask).isShown(in: .init(x: x, y: y, width: side, height: side))
        }
        // 窓の内側だけの範囲・窓の外だけの範囲・縁が通る範囲・窓を丸ごと含む範囲
        #expect(!shown(window(), 30, 30, 20))
        #expect(shown(window(inverted: true), 30, 30, 20))
        #expect(shown(window(), 80, 80, 20))
        #expect(!shown(window(inverted: true), 80, 80, 20))
        for inverted in [false, true] {
            #expect(shown(window(inverted: inverted), 60, 60, 40))
            #expect(shown(window(inverted: inverted), 0, 0, 100))
        }
        var hidden = window()
        hidden.visible = false
        #expect(!shown(hidden, 80, 80, 20))
    }

    @Test("凹んだ形は、凹みの中を外側として扱う")
    func concave_polygon_uses_even_odd() {
        // コの字 (右側の中央が凹む)
        let points = [
            Point(x: 0, y: 0), Point(x: 100, y: 0), Point(x: 100, y: 30), Point(x: 40, y: 30),
            Point(x: 40, y: 70), Point(x: 100, y: 70), Point(x: 100, y: 100), Point(x: 0, y: 100),
        ]
        let mask = MappingConfig.Mask(name: "c", points: points)
        #expect(!mask.covers(Point(x: 20, y: 50)))
        #expect(mask.covers(Point(x: 70, y: 50)))
        #expect(!mask.covers(Point(x: 70, y: 15)))
    }

    @Test("頂点を辺の途中に足し、動かし、3 点を下回る削除は断る")
    func edit_points() throws {
        let mask = window()
        let inserted = try #require(mask.insertingPoint(onEdge: 1, at: Point(x: 90, y: 50)))
        #expect(inserted.points.count == 5)
        #expect(inserted.points[2] == Point(x: 90, y: 50))
        #expect(inserted.covers(Point(x: 80, y: 50)) == false)
        #expect(mask.insertingPoint(onEdge: 4, at: .init(x: 0, y: 0)) == nil)

        let moved = try #require(inserted.movingPoint(2, to: Point(x: 95, y: 50)))
        #expect(moved.points[2] == Point(x: 95, y: 50))
        #expect(inserted.movingPoint(9, to: .init(x: 0, y: 0)) == nil)

        let removed = try #require(moved.removingPoint(2))
        #expect(removed.points == mask.points)
        let triangle = try #require(removed.removingPoint(0))
        #expect(triangle.points.count == 3)
        #expect(triangle.removingPoint(0) == nil)
    }

    // MARK: - 重ね方

    /// ステージ 0〜100 を台形補正なしで映す領域。
    private let region = MappingConfig.Region(name: "r", placement: .init(x: 0, y: 0, width: 100, height: 100))

    private func surface(_ id: String) -> MappingConfig.Layer {
        .surface(.init(id: .init(id), name: id, covering: .init(x: 0, y: 0, width: 100, height: 100)))
    }

    /// 領域の 0〜1 の点。ステージの画素 / 100。
    private func shown(_ config: MappingConfig, _ x: Double, _ y: Double) -> MappingConfig.LayerID? {
        config.layerShown(atRegion: Point(x: x / 100, y: y / 100), in: region)
    }

    @Test("面 2 枚の間に挟んだマスクは、下の面だけを覆う")
    func mask_between_surfaces_cuts_only_the_lower() {
        // 下から: 面 a・マスク・面 b (b は左半分だけ)
        var upper = surface("b")
        if case .surface(var b) = upper {
            b.corners = MappingConfig.Quad.corners(of: .init(x: 0, y: 0, width: 50, height: 100))
            upper = .surface(b)
        }
        let config = MappingConfig(layers: [surface("a"), .mask(window()), upper])
        // マスクの内側: 上の b と、b の無いところは a
        #expect(shown(config, 40, 50) == .init("b"))
        #expect(shown(config, 60, 50) == .init("a"))
        // マスクの外側: b は覆われずに残り、b の無いところの a は黒
        #expect(shown(config, 10, 10) == .init("b"))
        #expect(shown(config, 90, 10) == nil)
    }

    @Test("並びを変えると覆う対象が変わる")
    func order_decides_what_is_covered() {
        let below = MappingConfig(layers: [.mask(window()), surface("a")])
        #expect(shown(below, 90, 10) == .init("a"))
        let above = MappingConfig(layers: [surface("a"), .mask(window())])
        #expect(shown(above, 90, 10) == nil)
        #expect(shown(above, 50, 50) == .init("a"))
    }

    @Test("隠したマスクは覆わない。反転は内側を覆う")
    func hidden_and_inverted() {
        var hidden = window()
        hidden.visible = false
        #expect(shown(MappingConfig(layers: [surface("a"), .mask(hidden)]), 90, 10) == .init("a"))
        let inverted = MappingConfig(layers: [surface("a"), .mask(window(inverted: true))])
        #expect(shown(inverted, 50, 50) == nil)
        #expect(shown(inverted, 90, 10) == .init("a"))
    }

    @Test("マスクはステージの点で覆う。台形補正をかけても、ステージの同じ所が覆われる")
    func mask_follows_stage_through_keystone() throws {
        var keystoned = region
        // 受け持つ範囲を領域の右半分へ縮めて映す
        keystoned.keystone = MappingConfig.Quad.corners(of: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        let config = MappingConfig(layers: [surface("a"), .mask(window())])
        // 領域の (0.75, 0.5) はステージの (50, 50) = マスクの内側
        #expect(config.layerShown(atRegion: Point(x: 0.75, y: 0.5), in: keystoned) == .init("a"))
        // 領域の (0.55, 0.5) はステージの (10, 50) = 外側
        #expect(config.layerShown(atRegion: Point(x: 0.55, y: 0.5), in: keystoned) == nil)
        // 受け持つ範囲の外は何も描かない
        let mapping = try #require(MappingConfig.mapping(mask: window(), region: keystoned))
        #expect(mapping.stagePoint(atRegion: Point(x: 0.25, y: 0.5)) == nil)
    }

    @Test("見つからない・マスクでない層は updateMask で変えない")
    func update_mask_only_touches_masks() {
        var config = MappingConfig(layers: [surface("a"), .mask(window())])
        #expect(!config.updateMask(.init("a")) { $0.inverted = true })
        #expect(config.updateMask(.init("mask")) { $0.inverted = true })
        #expect(config.layer(.init("mask"))?.mask?.inverted == true)
    }
}
