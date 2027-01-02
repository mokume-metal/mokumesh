// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("ペインの拡大")
struct PaneZoomTests {
    /// 1920×1080 のステージを、上下に余りのある 480×400 のペインで見る。
    private func viewport(_ zoom: PaneZoom = .init()) -> Viewport {
        Viewport(
            model: .init(x: 100, y: -50, width: 1920, height: 1080), viewWidth: 480, viewHeight: 400, inset: 16,
            zoom: zoom)
    }

    private func isClose(_ a: Point?, _ b: Point?, _ tolerance: Double = 1e-6) -> Bool {
        guard let a, let b else { return false }
        return abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    @Test(
        "拡大しても、ポインタの下の点は動かない",
        arguments: [Point(x: 20, y: 90), Point(x: 240, y: 200), Point(x: 470, y: 310), Point(x: 3, y: 395)])
    func point_under_pointer_stays(pointer: Point) {
        var viewport = viewport()
        let model = viewport.toModel(pointer)
        for _ in 0..<12 {
            viewport.zoom = viewport.zoomed(by: 1.3, at: pointer)
            #expect(isClose(viewport.toModel(pointer), model))
        }
        #expect(viewport.zoom.scale > 20)
    }

    @Test("拡大した写しでも、ペインの点とモデルの点は往復し、枠の位置とも合う")
    func zoomed_viewport_round_trips() throws {
        let zoomed = viewport(viewport().zoomed(by: 7, at: Point(x: 400, y: 120)))
        let point = Point(x: 1700.25, y: 33.5)
        #expect(isClose(zoomed.toModel(zoomed.toView(point)), point))
        let frame = zoomed.modelFrame
        #expect(isClose(zoomed.toView(Point(x: 100, y: -50)), Point(x: frame.x, y: frame.y)))
        #expect(abs(frame.width - 1920 * zoomed.scale) < 1e-6)
        #expect(abs(zoomed.scale - viewport().scale * 7) < 1e-9)
    }

    @Test("倍率は 1 から 32 まで。数でない値は 1 とみなす")
    func scale_is_limited() {
        #expect(PaneZoom(scale: 1000).scale == 32)
        #expect(PaneZoom(scale: 0).scale == 1)
        #expect(PaneZoom(scale: .nan).scale == 1)
        #expect(viewport().zoomed(by: 1e9, at: Point(x: 0, y: 0)).scale == 32)
    }

    @Test("どこへ動かしても、全体を収めたときに見えた範囲から出ない。行き過ぎた分は溜まらない")
    func panning_stays_in_the_whole_view() throws {
        let whole = viewport()
        let topLeft = try #require(whole.toModel(Point(x: 0, y: 0)))
        let bottomRight = try #require(whole.toModel(Point(x: 480, y: 400)))
        var zoomed = viewport(PaneZoom(scale: 4))
        zoomed.zoom = zoomed.panned(by: Point(x: 1e6, y: 1e6))
        #expect(isClose(zoomed.toModel(Point(x: 0, y: 0)), topLeft))
        // すぐ戻せる
        let before = zoomed.center
        zoomed.zoom = zoomed.panned(by: Point(x: -10, y: -20))
        #expect(isClose(zoomed.center, Point(x: before.x + 10 / zoomed.scale, y: before.y + 20 / zoomed.scale)))
        zoomed.zoom = zoomed.panned(by: Point(x: -1e6, y: -1e6))
        #expect(isClose(zoomed.toModel(Point(x: 480, y: 400)), bottomRight))
        // 縮めきれば、動かす前の見え方へ戻る
        zoomed.zoom = zoomed.zoomed(by: 0.01, at: Point(x: 10, y: 10))
        #expect(zoomed.zoom.isWhole)
        #expect(zoomed.modelFrame == whole.modelFrame)
        #expect(whole.panned(by: Point(x: 50, y: 50)).isWhole)
        #expect(isClose(viewport(whole.panned(by: Point(x: 50, y: 50))).center, whole.center))
    }

    @Test("大きさの無いペインでは、拡大は変わらない")
    func empty_pane_keeps_its_zoom() {
        let empty = Viewport(model: .unit, viewWidth: 0, viewHeight: 0, zoom: PaneZoom(scale: 3))
        #expect(empty.zoomed(by: 2, at: Point(x: 0, y: 0)) == empty.zoom)
        #expect(empty.panned(by: Point(x: 5, y: 5)) == empty.zoom)
    }

    @Test("輪郭は、ペインに見える所だけに切る。見えない線は描かない")
    func segments_are_clipped() throws {
        // 1 point = 1 のモデルを 2 倍にし、中央 (50, 50) を見る。見えるのはモデルの 25〜75
        let viewport = Viewport(
            model: .init(x: 0, y: 0, width: 100, height: 100), viewWidth: 100, viewHeight: 100, zoom: PaneZoom(scale: 2))
        let crossing = try #require(
            viewport.visibleSegment(from: Point(x: 0, y: 50), to: Point(x: 100, y: 50), margin: 10))
        #expect(isClose(crossing.start, Point(x: -10, y: 50)))
        #expect(isClose(crossing.end, Point(x: 110, y: 50)))
        let inside = try #require(viewport.visibleSegment(from: Point(x: 30, y: 30), to: Point(x: 70, y: 60)))
        #expect(inside.start == viewport.toView(Point(x: 30, y: 30)))
        #expect(inside.end == viewport.toView(Point(x: 70, y: 60)))
        #expect(viewport.visibleSegment(from: Point(x: 0, y: 0), to: Point(x: 100, y: 0)) == nil)
        #expect(viewport.visibleSegment(from: Point(x: 0, y: 20), to: Point(x: 20, y: 0)) == nil)
    }

    @Test("ステージが見えているのは、畳んでおらず、ほかを最大化もモデル合わせもしていないとき")
    func stage_visibility() {
        let session = EditorSession(document: EditorDocument(config: .newDocument()))
        #expect(session.isStageShown)
        session.paneLayout.toggleMaximized(.output)
        #expect(!session.isStageShown)
        session.paneLayout.toggleMaximized(.stage)
        #expect(session.isStageShown)
        session.isCalibrating = true
        #expect(!session.isStageShown)
        session.isCalibrating = false
        session.paneLayout.toggleCollapsed(.stage)
        #expect(!session.isStageShown)
    }
}
