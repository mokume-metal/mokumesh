// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// ステージのペイン。プロジェクタ配置の外形を下地に、面とマスクを重ねた絵を描く。
///
/// - 面: 選んだ面の 4 隅をドラッグで動かし、内側のドラッグで面ごと動かす。裏返る・凹む動きは採らない
/// - マスク: 選んだマスクの頂点をドラッグで動かし、辺のドラッグでそこに頂点を足して掴み、内側の
///   ドラッグで全体を動かす。頂点をクリックして ⌫ で消す (3 点は下回らない)
///
/// 階層の「入力」の映像を落とすと、落とした所にその映像の面ができる。
///
/// ピンチ・マウスのホイール・⌘ を押しながらのスクロールで、ポインタの位置を中心に拡大し、
/// トラックパッドのスクロールで動かす (表示メニューにも同じ操作がある)。
///
/// 矢印キーは掴んだ隅・頂点 (無ければ全体) を 1 画素、shift で 10 画素動かす。
struct StagePane: View {
    let context: AppContext
    private var session: EditorSession { context.session }
    /// ドラッグで掴んでいるもの。描き直しをまたいで持つ。
    @State private var grab = QuadGrab()
    /// 矢印キーで動かし、⌫ で消す点 (最後に掴んだ面の隅かマスクの頂点。内側を掴んだら外す)。
    @State private var selectedPoint: (layer: MappingConfig.LayerID, index: Int)?
    @FocusState private var focused: Bool

    /// 形を編集する層 (選んでいるうち一番上のもの)。
    private static func editing(_ config: MappingConfig, _ selected: Set<MappingConfig.LayerID>) -> MappingConfig.Layer? {
        config.layers.last { selected.contains($0.id) }
    }

    var body: some View {
        let config = session.document.config
        let selected = session.selection.layers
        let editing = Self.editing(config, selected)
        PaneCanvas(
            hub: context.hub,
            model: { [document = session.document] in document.config.stageExtent },
            scene: { [document = session.document] viewport in PaneScenes.stage(document.config, viewport: viewport) }
        ) { viewport in
            ZStack(alignment: .topLeading) {
                PaneDrawing.rect(viewport.model, viewport)
                    .stroke(.gray, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(config.outputs.flatMap(\.regions), id: \.id) { region in
                    PaneDrawing.rect(region.placement, viewport).stroke(PaneDrawing.projector.opacity(0.5), lineWidth: 1)
                }
                ForEach(config.layers, id: \.id) { layer in
                    outline(layer, selected: selected.contains(layer.id), viewport)
                }
                if let editing {
                    let points = editing.surface?.corners ?? editing.mask?.points ?? []
                    ForEach(points.indices, id: \.self) { index in
                        PaneDrawing.handle(
                            at: points[index], viewport,
                            filled: selectedPoint?.layer == editing.id && selectedPoint?.index == index)
                    }
                }
            }
        }
        .tapping { viewPoint, viewport in tap(at: viewPoint, viewport) }
        .dragging(layerDrag)
        // 出力が無いと面の外形が見せる範囲になるので、面を動かす間は写しを保つ
        .freezingModelWhileDragging()
        .zooming({ [session = session] in session.stageZoom }) { [session = session] in session.stageZoom = $0 }
        .droppingStream { [session = session] stream, point in
            session.addSurface(showing: stream, at: point) != nil
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            nudge(press)
        }
        // 素の ⌫ は選んだ頂点だけを消す (層ごと消すのは ⌘⌫ と階層の ⌫)
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            removeSelectedPoint() ? .handled : .ignored
        }
        .onDeleteCommand {
            if !removeSelectedPoint() { session.deleteSelection() }
        }
        .overlay {
            if config.layers.isEmpty && config.outputs.isEmpty {
                PanePlaceholder(
                    title: "面も出力もありません", systemImage: "square.on.square.dashed",
                    description: "ツールバーの ＋ から足すか、「入力」の映像をここへ落としてください。")
                    .allowsHitTesting(false)
            }
        }
    }

    /// 層の輪郭と名前の札。マスクは破線で描く。
    @ViewBuilder
    private func outline(_ layer: MappingConfig.Layer, selected: Bool, _ viewport: Viewport) -> some View {
        let points = layer.surface?.corners ?? layer.mask?.points ?? []
        if let first = points.first {
            let color = selected ? PaneDrawing.selected : PaneDrawing.unselected
            let width: CGFloat = selected ? 2 : 1
            if layer.mask != nil {
                PaneDrawing.polygon(points, viewport)
                    .stroke(color, style: StrokeStyle(lineWidth: width, dash: PaneDrawing.maskDash.dash))
            } else {
                PaneDrawing.polygon(points, viewport).stroke(color, lineWidth: width)
            }
            PaneDrawing.tag(layer.name, selected: selected)
                .offset(x: PaneDrawing.at(first, viewport).x, y: PaneDrawing.at(first, viewport).y)
        }
    }

    /// クリック。選んだ層の隅・頂点に当たればそれを選び、無ければ一番上の層を選ぶ。
    private func tap(at viewPoint: Point, _ viewport: Viewport) {
        focused = true
        let config = session.document.config
        if let editing = Self.editing(config, session.selection.layers) {
            let points = editing.surface?.corners ?? editing.mask?.points ?? []
            if let index = viewport.nearest(points, to: viewPoint, within: PaneDrawing.handleRadius) {
                selectedPoint = (editing.id, index)
                return
            }
        }
        selectedPoint = nil
        if let point = viewport.toModel(viewPoint), let id = HitTest.topmostLayer(at: point, in: config) {
            session.selection.select(.layer(id))
        } else {
            session.selection.clear()
        }
    }

    /// 層のドラッグ。選んだ層の隅・頂点・辺・内側、無ければクリックした所の一番上の層の内側を掴む。
    private var layerDrag: PaneDrag {
        let grab = grab
        let session = session
        return PaneDrag(
            began: { viewPoint, viewport, _ in
                focused = true
                let config = session.document.config
                var target: (id: MappingConfig.LayerID, points: [Point], isMask: Bool, handle: QuadHandle)?
                var insert: (edge: Int, point: Point)?
                switch Self.editing(config, session.selection.layers) {
                case .surface(let surface):
                    if let handle = QuadHandle.hit(
                        surface.corners, at: viewPoint, viewport: viewport, radius: PaneDrawing.handleRadius,
                        edges: false)
                    {
                        target = (surface.id, surface.corners, false, handle)
                    }
                case .mask(let mask):
                    let radius = PaneDrawing.handleRadius
                    if let index = viewport.nearest(mask.points, to: viewPoint, within: radius) {
                        target = (mask.id, mask.points, true, .corner(index))
                    } else if let edge = HitTest.nearestEdge(
                        mask.points, to: viewPoint, viewport: viewport, within: radius)
                    {
                        // 辺を掴んだら、そこに頂点を足して掴む
                        insert = (edge.index, edge.point)
                        target = (mask.id, mask.points, true, .corner(edge.index + 1))
                    } else if let point = viewport.toModel(viewPoint), Polygon.contains(mask.points, point) {
                        target = (mask.id, mask.points, true, .inside)
                    }
                case nil:
                    break
                }
                if target == nil, let point = viewport.toModel(viewPoint),
                    let id = HitTest.topmostLayer(at: point, in: config), let layer = config.layer(id)
                {
                    session.selection.select(.layer(id))
                    let points = layer.surface?.corners ?? layer.mask?.points ?? []
                    target = (id, points, layer.mask != nil, .inside)
                }
                guard let target else { return false }
                session.document.beginGesture(target.isMask ? "マスクを動かす" : "面を動かす")
                grab.surface = target.id
                grab.isMask = target.isMask
                grab.start = target.points
                grab.handle = target.handle
                if let insert {
                    session.insertMaskPoint(target.id, onEdge: insert.edge, at: insert.point)
                    grab.start.insert(insert.point, at: insert.edge + 1)
                }
                if case .corner(let index) = target.handle {
                    selectedPoint = (target.id, index)
                } else {
                    selectedPoint = nil
                }
                return true
            },
            changed: { delta in
                guard let id = grab.surface else { return }
                if grab.isMask {
                    var points = grab.start
                    if case .corner(let index) = grab.handle, points.indices.contains(index) {
                        points[index] = Point(x: points[index].x + delta.x, y: points[index].y + delta.y)
                    } else {
                        points = QuadDrag.translated(points, by: delta)
                    }
                    session.setMaskPoints(id, points)
                    return
                }
                let moved: [Point]?
                if case .corner(let index) = grab.handle {
                    moved = QuadDrag.corner(grab.start, index, delta: delta)
                } else {
                    moved = QuadDrag.translated(grab.start, by: delta)
                }
                if let moved { session.setSurfaceCorners(id, moved) }
            },
            ended: {
                grab.surface = nil
                session.document.endGesture()
            })
    }

    /// 選んだ頂点を消す。マスクの頂点を選んでいなければ `false`。
    private func removeSelectedPoint() -> Bool {
        guard let point = selectedPoint, session.document.config.layer(point.layer)?.mask != nil,
            session.selection.layers.contains(point.layer)
        else { return false }
        if session.removeMaskPoint(point.layer, point.index) { selectedPoint = nil }
        // 3 点を下回るので消せないときも、層ごと消さずに受け止める
        return true
    }

    /// 矢印キー。ステージのモデルは画素なので、1 画素はそのまま 1。
    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        guard let editing = Self.editing(session.document.config, session.selection.layers) else { return .ignored }
        let step = press.modifiers.contains(.shift) ? 10.0 : 1.0
        let delta: Point
        switch press.key {
        case .leftArrow: delta = Point(x: -step, y: 0)
        case .rightArrow: delta = Point(x: step, y: 0)
        case .upArrow: delta = Point(x: 0, y: -step)
        case .downArrow: delta = Point(x: 0, y: step)
        default: return .ignored
        }
        let point = selectedPoint?.layer == editing.id ? selectedPoint?.index : nil
        if editing.mask != nil {
            session.nudgeMask(editing.id, point: point, by: delta)
        } else {
            session.nudgeSurface(editing.id, corner: point, by: delta)
        }
        return .handled
    }
}
