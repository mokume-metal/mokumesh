// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import Testing

@Suite("四角形の編集")
struct QuadEditingTests {
    /// (10,10)–(30,20) の矩形。
    private let rect = MappingConfig.Quad.corners(of: .init(x: 10, y: 10, width: 20, height: 10))
    /// モデルの 1 単位が 1 point の写し (余白なし)。
    private let viewport = Viewport(
        model: .init(x: 0, y: 0, width: 100, height: 100), viewWidth: 100, viewHeight: 100)

    private func p(_ x: Double, _ y: Double) -> Point { Point(x: x, y: y) }

    /// 浮動小数点の誤差を許して比べる。
    private func close(_ a: [Point]?, _ b: [Point]) -> Bool {
        guard let a, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { abs($0.x - $1.x) < 1e-9 && abs($0.y - $1.y) < 1e-9 }
    }

    // MARK: - 当たり判定

    @Test("隅を辺と内側より先に当て、辺を内側より先に当てる")
    func hit_prefers_corner_then_edge_then_inside() {
        #expect(QuadHandle.hit(rect, at: p(11, 11), viewport: viewport, radius: 4) == .corner(0))
        #expect(QuadHandle.hit(rect, at: p(20, 11), viewport: viewport, radius: 4) == .edge(0))
        #expect(QuadHandle.hit(rect, at: p(29, 15), viewport: viewport, radius: 4) == .edge(1))
        #expect(QuadHandle.hit(rect, at: p(20, 15), viewport: viewport, radius: 2) == .inside)
        #expect(QuadHandle.hit(rect, at: p(50, 50), viewport: viewport, radius: 4) == nil)
    }

    @Test("辺を当てないときは、辺の近くは内側か外になる")
    func hit_without_edges() {
        #expect(QuadHandle.hit(rect, at: p(20, 11), viewport: viewport, radius: 4, edges: false) == .inside)
        #expect(QuadHandle.hit(rect, at: p(20, 9), viewport: viewport, radius: 4, edges: false) == nil)
    }

    @Test("円は外接する 4 隅を掴め、4 隅と円の間は内側に数えない")
    func hit_uses_the_outline_for_inside() {
        let corners = MappingConfig.Quad.corners(of: .init(x: 10, y: 10, width: 80, height: 80))
        func hit(_ x: Double, _ y: Double) -> QuadHandle? {
            QuadHandle.hit(
                corners, outline: MappingConfig.Shape.circle(corners).outline, at: p(x, y), viewport: viewport, radius: 4,
                edges: false)
        }
        #expect(hit(89, 89) == .corner(2))
        #expect(hit(80, 80) == nil)
        #expect(hit(75, 75) == .inside)
    }

    // MARK: - 矩形として

    @Test("隅のドラッグは対角を止めて伸び縮みする")
    func rectangle_corner_keeps_opposite() {
        let moved = QuadDrag.rectangle(rect, handle: .corner(1), delta: p(10, -5))
        #expect(moved == MappingConfig.Quad.corners(of: .init(x: 10, y: 5, width: 30, height: 15)))
    }

    @Test("辺のドラッグはその軸だけ動かす")
    func rectangle_edge_moves_one_axis() {
        let moved = QuadDrag.rectangle(rect, handle: .edge(3), delta: p(-5, 7))
        #expect(moved == MappingConfig.Quad.corners(of: .init(x: 5, y: 10, width: 25, height: 10)))
    }

    @Test("内側のドラッグは平行移動する")
    func rectangle_inside_translates() {
        let moved = QuadDrag.rectangle(rect, handle: .inside, delta: p(3, 4))
        #expect(moved == MappingConfig.Quad.corners(of: .init(x: 13, y: 14, width: 20, height: 10)))
    }

    @Test("反対側の辺を越えても裏返らず、最小の幅で止まる")
    func rectangle_does_not_flip() throws {
        let moved = try #require(QuadDrag.rectangle(rect, handle: .edge(1), delta: p(-50, 0), minimumSize: 1))
        #expect(moved[0] == p(10, 10))
        #expect(moved[1] == p(11, 10))
        #expect(Homography.isConvex(moved))
    }

    @Test("範囲を渡すと、その外へは出ない")
    func rectangle_stays_in_bounds() {
        let unit = MappingConfig.Rect.unit
        let crop = MappingConfig.Quad.corners(of: .init(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
        #expect(
            close(
                QuadDrag.rectangle(crop, handle: .inside, delta: p(0.5, -0.5), bounds: unit),
                MappingConfig.Quad.corners(of: .init(x: 0.5, y: 0, width: 0.5, height: 0.5))))
        #expect(
            close(
                QuadDrag.rectangle(crop, handle: .corner(2), delta: p(1, 1), bounds: unit),
                MappingConfig.Quad.corners(of: .init(x: 0.2, y: 0.2, width: 0.8, height: 0.8))))
    }

    @Test("歪めた形は、外接矩形に対する位置を保って伸び縮みする")
    func rectangle_scales_skewed_shape() {
        let skewed = [p(10, 10), p(30, 10), p(20, 20), p(10, 20)]
        let moved = QuadDrag.rectangle(skewed, handle: .edge(1), delta: p(20, 0))
        #expect(moved == [p(10, 10), p(50, 10), p(30, 20), p(10, 20)])
    }

    // MARK: - 隅を 1 つずつ

    @Test("隅を 1 つ動かし、凹む・裏返る動きは採らない")
    func free_corner_rejects_concave() {
        #expect(QuadDrag.corner(rect, 2, delta: p(5, 5)) == [p(10, 10), p(30, 10), p(35, 25), p(10, 20)])
        // 右下を左上の向こうまで引くと凹む
        #expect(QuadDrag.corner(rect, 2, delta: p(-25, -15)) == nil)
    }

    @Test("範囲を渡すと、隅も範囲に収める")
    func free_corner_clamps_to_bounds() {
        let crop = MappingConfig.Quad.corners(of: .init(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
        #expect(QuadDrag.corner(crop, 1, delta: p(1, -1), bounds: .unit)?[1] == p(1, 0))
    }
}
