// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// モデルのペイン。モデルに合わせている間、ステージのペインの代わりに出る。
///
/// ドラッグでモデルを回し、クリックで頂点を選ぶ。選んだ頂点の印は、出力のペインと出力の窓に出る。
/// 矢印キーは、選んだ頂点の印を動かす。
struct ModelPane: View {
    let context: AppContext
    @State private var state = ModelPaneState()
    @FocusState private var focused: Bool

    private var session: EditorSession { context.session }

    /// 見せる像の大きさ。ペインの中に、縦横比を保って収まる。
    private static let frame = MappingConfig.Rect(x: 0, y: 0, width: 1600, height: 900)
    private static let aspect = frame.width / frame.height
    /// 頂点を選べる距離 (point)。
    private static let pickRadius = 14.0
    /// 案内の高さ (point)。文の行数が変わっても、モデルの絵が動かないように決めておく。
    private static let guideHeight = 104.0

    var body: some View {
        let outlines = context.hub.models.outlines(in: session.document.config)
        if let region = session.calibrationRegion, let bounds = Self.bounds(outlines) {
            canvas(outlines, bounds: bounds, region: region)
                .safeAreaInset(edge: .bottom, spacing: 0) { guide(region) }
        } else if outlines.isEmpty {
            PanePlaceholder(
                title: "見せているモデルがありません", systemImage: "cube.transparent",
                description: "ツールバーの ＋ から、モデル (OBJ) を足してください。")
        } else {
            PanePlaceholder(
                title: "プロジェクタがありません", systemImage: "videoprojector",
                description: "ツールバーの ＋ から出力を足してください。")
        }
    }

    /// 合わせている領域と、次にすること。
    private func guide(_ region: MappingConfig.Region) -> some View {
        let isWaiting = session.calibrationVertex.map { vertex in
            !(region.view?.points.contains { $0.model == vertex } ?? false)
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(region.name): \(session.calibrationGuide(for: region))")
            Group {
                switch isWaiting {
                case nil: Text("頂点をクリックして選びます。ドラッグで回せます。")
                case true?: Text("プロジェクタの赤い印を、実物の同じ角へ動かします。位置が合っていれば return で決めます。")
                case false?: Text("ドラッグか矢印キー (shift で 10 画素) で直せます。⌫ で消します。")
                }
            }
            .foregroundStyle(.secondary)
        }
        .font(.callout)
        .minimumScaleFactor(0.7)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.guideHeight, alignment: .bottomLeading)
    }

    private func canvas(
        _ outlines: [ModelOutline], bounds: ModelMesh.Bounds, region: MappingConfig.Region
    ) -> some View {
        let state = state
        let session = session
        let marks = session.calibrationMarks(in: region)
        /// ペインの点で選ぶ頂点。
        func pick(_ viewPoint: Point, _ viewport: Viewport) -> Point3? {
            ModelPick.vertex(
                at: viewPoint, in: outlines, view: state.orbit.view(of: bounds, aspect: Self.aspect),
                eye: state.orbit.eye(of: bounds), viewport: viewport, within: Self.pickRadius)
        }
        return PaneCanvas(
            hub: context.hub, inset: 4,
            model: { Self.frame },
            scene: { viewport in
                PaneScenes.model(
                    session.document.config, view: state.orbit.view(of: bounds, aspect: Self.aspect),
                    viewport: viewport)
            }
        ) { viewport in
            let view = state.orbit.view(of: bounds, aspect: Self.aspect)
            ModelMarks(
                outlines: outlines, view: view, eye: state.orbit.eye(of: bounds), marks: marks,
                hovered: state.hovered.flatMap { pick(viewport.toView($0), viewport) }, viewport: viewport)
        }
        .tapping { viewPoint, viewport in
            focused = true
            session.selectCalibrationVertex(pick(viewPoint, viewport))
        }
        .dragging(
            PaneDrag(
                began: { _, _, _ in
                    focused = true
                    state.start = state.orbit
                    return true
                },
                changed: { delta in
                    state.orbit = state.start.turned(
                        by: Point(x: delta.x / Self.frame.height, y: delta.y / Self.frame.height))
                },
                ended: {}))
        .hovering { state.hovered = $0 }
        .calibrationKeys(session, focused: $focused)
    }

    /// すべてのモデルを囲む箱。モデルはどれも同じ空間に置く。
    private static func bounds(_ outlines: [ModelOutline]) -> ModelMesh.Bounds? {
        guard var bounds = outlines.first?.bounds else { return nil }
        for other in outlines.dropFirst().map(\.bounds) {
            for axis in 0..<3 {
                bounds.minimum[axis] = min(bounds.minimum[axis], other.minimum[axis])
                bounds.maximum[axis] = max(bounds.maximum[axis], other.maximum[axis])
            }
        }
        return bounds
    }
}

/// モデルのペインの見る向きと、ポインタの位置。描く閉包からも同じ値を読む。
@Observable
private final class ModelPaneState {
    var orbit = ModelOrbit()
    /// ドラッグの始まりの向き。
    @ObservationIgnored var start = ModelOrbit()
    /// ポインタの下の点 (`Viewport.model` の中)。
    var hovered: Point?
}

/// モデルのペインに重ねる、輪郭と頂点の目印。
private struct ModelMarks: View {
    let outlines: [ModelOutline]
    let view: MappingConfig.View
    let eye: Point3
    let marks: [CalibrationMark]
    let hovered: Point3?
    let viewport: Viewport

    /// 隠れているかを調べる手間 (頂点の数 × 三角形の数) の上限。越えたら、すべて見えているものとして描く。
    private static let hiddenLimit = 300_000
    /// 点を打つ頂点の数の上限。越えたら輪郭だけを描く。
    private static let dotLimit = 400

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(outlines.indices, id: \.self) { index in lines(outlines[index]) }
            if let hovered, let at = position(hovered) {
                Circle().stroke(.white, lineWidth: 1.5).frame(width: 14, height: 14).position(at)
            }
            ForEach(marks, id: \.number) { mark in
                if let at = position(mark.model) {
                    let color = PaneDrawing.calibration(selected: mark.isSelected)
                    Circle().fill(color).frame(width: 9, height: 9).position(at)
                    PaneDrawing.calibrationTag("\(mark.number)", selected: mark.isSelected)
                        .position(x: at.x + 13, y: at.y - 11)
                }
            }
        }
    }

    private func position(_ vertex: Point3) -> CGPoint? {
        view.project(vertex).map(place)
    }

    /// 像の中の位置 (0〜1) を、ペインの点へ。
    private func place(_ image: Point) -> CGPoint {
        let point = viewport.toView(viewport.model.point(at: image))
        return CGPoint(x: point.x, y: point.y)
    }

    private func lines(_ outline: ModelOutline) -> some View {
        let corners = outline.corners
        let hidden = hiddenCorners(outline, corners)
        var front = Path(), back = Path(), dots = Path()
        for segment in outline.segments(from: view) {
            let isHidden = hidden.contains(segment.edge.a) || hidden.contains(segment.edge.b)
            let from = place(segment.from), to = place(segment.to)
            if isHidden {
                back.move(to: from)
                back.addLine(to: to)
            } else {
                front.move(to: from)
                front.addLine(to: to)
            }
        }
        if corners.count <= Self.dotLimit {
            for corner in corners where !hidden.contains(corner) {
                guard let at = position(outline.vertices[corner]) else { continue }
                dots.addEllipse(in: CGRect(x: at.x - 2.5, y: at.y - 2.5, width: 5, height: 5))
            }
        }
        return ZStack {
            back.stroke(.white.opacity(0.25), lineWidth: 1)
            front.stroke(.white.opacity(0.9), lineWidth: 1)
            dots.fill(.white)
        }
    }

    /// 手前の面に隠れた頂点。
    private func hiddenCorners(_ outline: ModelOutline, _ corners: [Int]) -> Set<Int> {
        let triangles = outlines.reduce(0) { $0 + $1.triangles.count }
        guard corners.count * triangles <= Self.hiddenLimit else { return [] }
        return Set(corners.filter { corner in outlines.contains { $0.isHidden(outline.vertices[corner], from: eye) } })
    }
}
