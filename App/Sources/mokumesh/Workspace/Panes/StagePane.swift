// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// ステージのペイン。プロジェクタ配置の外形を下地に、面を重ねた絵を描く。
///
/// 選んだ面の 4 隅をドラッグで動かし、内側のドラッグで面ごと動かす。矢印キーは掴んだ隅
/// (無ければ面全体) を 1 画素、shift で 10 画素動かす。面が裏返る・凹む動きは採らない。
struct StagePane: View {
    let context: AppContext
    private var session: EditorSession { context.session }
    /// ドラッグで掴んでいるもの。描き直しをまたいで持つ。
    @State private var grab = QuadGrab()
    /// 矢印キーで動かす隅 (最後に掴んだ隅。内側を掴んだら外す)。
    @State private var selectedCorner: (surface: MappingConfig.LayerID, corner: Int)?
    @FocusState private var focused: Bool

    var body: some View {
        let config = session.document.config
        let selected = session.selection.layers
        let editing = config.layers.compactMap(\.surface).last { selected.contains($0.id) }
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
                    if let surface = layer.surface {
                        let isSelected = selected.contains(surface.id)
                        PaneDrawing.polygon(surface.corners, viewport)
                            .stroke(
                                isSelected ? PaneDrawing.selected : PaneDrawing.unselected,
                                lineWidth: isSelected ? 2 : 1)
                        PaneDrawing.tag(surface.name, selected: isSelected)
                            .offset(x: PaneDrawing.at(surface.corners[0], viewport).x, y: PaneDrawing.at(surface.corners[0], viewport).y)
                    }
                }
                if let editing {
                    ForEach(0..<4, id: \.self) { index in
                        PaneDrawing.handle(
                            at: editing.corners[index], viewport,
                            filled: selectedCorner?.surface == editing.id && selectedCorner?.corner == index)
                    }
                }
            }
        } onTap: { point in
            focused = true
            selectedCorner = nil
            if let id = HitTest.topmostSurface(at: point, in: session.document.config) {
                session.selection.select(.layer(id))
            } else {
                session.selection.clear()
            }
        }
        .dragging(surfaceDrag)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            nudge(press)
        }
        .overlay {
            if config.layers.isEmpty && config.outputs.isEmpty {
                PanePlaceholder(
                    title: "面も出力もありません", systemImage: "square.on.square.dashed",
                    description: "ツールバーの ＋ から足してください。")
            }
        }
    }

    /// 面のドラッグ。選んだ面の隅か内側、無ければクリックした所の一番上の面の内側を掴む。
    private var surfaceDrag: PaneDrag {
        let grab = grab
        let session = session
        return PaneDrag(
            began: { viewPoint, viewport, _ in
                focused = true
                let config = session.document.config
                let selected = session.selection.layers
                var target: (MappingConfig.Surface, QuadHandle)?
                if let editing = config.layers.compactMap(\.surface).last(where: { selected.contains($0.id) }),
                    let handle = QuadHandle.hit(
                        editing.corners, at: viewPoint, viewport: viewport, radius: PaneDrawing.handleRadius,
                        edges: false)
                {
                    target = (editing, handle)
                } else if let point = viewport.toModel(viewPoint),
                    let id = HitTest.topmostSurface(at: point, in: config), let hit = config.layer(id)?.surface
                {
                    session.selection.select(.layer(id))
                    target = (hit, .inside)
                }
                guard let (surface, handle) = target else { return false }
                grab.surface = surface.id
                grab.start = surface.corners
                grab.handle = handle
                if case .corner(let index) = handle {
                    selectedCorner = (surface.id, index)
                } else {
                    selectedCorner = nil
                }
                session.document.beginGesture("面を動かす")
                return true
            },
            changed: { delta in
                guard let id = grab.surface else { return }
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

    /// 矢印キー。ステージのモデルは画素なので、1 画素はそのまま 1。
    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        let selected = session.selection.layers
        guard
            let surface = session.document.config.layers.compactMap(\.surface).last(where: { selected.contains($0.id) })
        else { return .ignored }
        let step = press.modifiers.contains(.shift) ? 10.0 : 1.0
        let delta: Point
        switch press.key {
        case .leftArrow: delta = Point(x: -step, y: 0)
        case .rightArrow: delta = Point(x: step, y: 0)
        case .upArrow: delta = Point(x: 0, y: -step)
        case .downArrow: delta = Point(x: 0, y: step)
        default: return .ignored
        }
        let corner = selectedCorner?.surface == surface.id ? selectedCorner?.corner : nil
        session.nudgeSurface(surface.id, corner: corner, by: delta)
        return .handled
    }
}
