// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// 入力のペイン。選んだ映像 (か、選んだ面の映像) を縦横比を保って描き、その映像を使う面の
/// 切り取り (入力の 4 隅) を重ねる。三角形と円の面では、切り取りの中で実際に映る形も描く。
///
/// 選んだ面の切り取りをドラッグで変える。既定は矩形として、辺・角で伸び縮み、内側で動かす。
/// option を押して隅を掴むと、隅を 1 つずつ動かす。切り取りは映像の外へは出ない。
struct InputPane: View {
    let context: AppContext
    private var session: EditorSession { context.session }
    /// ドラッグで掴んでいるもの。描き直しをまたいで持つ。
    @State private var grab = QuadGrab()

    var body: some View {
        if let stream = session.inputStream {
            canvas(stream: stream)
        } else {
            PanePlaceholder(
                title: "映像が届いていません", systemImage: "film.stack",
                description: "送り手 (mokume のスケッチや Syphon の送り手) を起こしてください。")
        }
    }

    private func canvas(stream: String) -> some View {
        let config = session.document.config
        let size = session.streamSizes[stream]
        let selected = session.selection.layers
        let surfaces = config.layers.compactMap(\.surface).filter { $0.stream == stream }
        let editing = surfaces.last { selected.contains($0.id) }
        return PaneCanvas(
            hub: context.hub,
            model: { [session = session] in PaneScenes.inputModel(pixelSize: session.streamSizes[stream]) },
            scene: { viewport in PaneScenes.input(stream: stream, viewport: viewport) }
        ) { viewport in
            ZStack(alignment: .topLeading) {
                PaneDrawing.viewRect(viewport.modelFrame).stroke(.gray, lineWidth: 1)
                ForEach(surfaces, id: \.id) { surface in
                    let isSelected = selected.contains(surface.id)
                    let corners = Self.inputCorners(surface, model: viewport.model)
                    let color = isSelected ? PaneDrawing.selected : PaneDrawing.unselected
                    PaneDrawing.polygon(corners, viewport).stroke(color, lineWidth: isSelected ? 2 : 1)
                    if surface.shape.isInscribed {
                        PaneDrawing.polygon(Self.onPicture(surface.inputOutline, model: viewport.model), viewport)
                            .stroke(color, lineWidth: 1)
                    }
                    PaneDrawing.tag(surface.name, selected: isSelected)
                        .offset(x: PaneDrawing.at(corners[0], viewport).x, y: PaneDrawing.at(corners[0], viewport).y)
                }
                if let editing {
                    let corners = Self.inputCorners(editing, model: viewport.model)
                    ForEach(0..<4, id: \.self) { index in
                        PaneDrawing.handle(at: corners[index], viewport, filled: true)
                        PaneDrawing.handle(at: Self.midpoint(corners[index], corners[(index + 1) % 4]), viewport, filled: false)
                    }
                }
                PaneDrawing.tag(size.map { "\(stream)  \(Int($0.width))×\(Int($0.height))" } ?? stream, selected: false)
                    .padding(6)
            }
        } onTap: { point in
            let model = PaneScenes.inputModel(pixelSize: session.streamSizes[stream])
            let hit = surfaces.last { HitTest.contains(Self.inputCorners($0, model: model), point) }
            if let hit {
                session.selection.select(.layer(hit.id))
            } else {
                session.selection.select(.input(stream))
            }
        }
        .dragging(cropDrag(stream: stream))
    }

    /// 切り取りのドラッグ。掴んだ面と、始まりの切り取り・掴んだところ・モデルの大きさを覚えておく。
    private func cropDrag(stream: String) -> PaneDrag {
        let grab = grab
        let session = session
        return PaneDrag(
            began: { viewPoint, viewport, option in
                let config = session.document.config
                let surfaces = config.layers.compactMap(\.surface).filter { $0.stream == stream }
                let selected = session.selection.layers
                // 選んだ面の取っ手か内側を先に、無ければクリックした所の一番上の面を選んで動かす
                var target: (MappingConfig.Surface, QuadHandle)?
                if let editing = surfaces.last(where: { selected.contains($0.id) }),
                    let handle = QuadHandle.hit(
                        Self.inputCorners(editing, model: viewport.model), at: viewPoint, viewport: viewport,
                        radius: PaneDrawing.handleRadius)
                {
                    target = (editing, handle)
                } else if let point = viewport.toModel(viewPoint),
                    let hit = surfaces.last(where: { HitTest.contains(Self.inputCorners($0, model: viewport.model), point) })
                {
                    session.selection.select(.layer(hit.id))
                    target = (hit, .inside)
                }
                guard let (surface, handle) = target else { return false }
                grab.surface = surface.id
                grab.start = surface.input
                grab.handle = handle
                grab.free = option && { if case .corner = handle { true } else { false } }()
                grab.model = viewport.model
                session.document.beginGesture("切り取りを変える")
                return true
            },
            changed: { delta in
                guard let id = grab.surface, grab.model.width > 0, grab.model.height > 0 else { return }
                // ペインの空間 (映像の画素) から、切り取りの空間 (映像の 0〜1) へ
                let normalized = Point(x: delta.x / grab.model.width, y: delta.y / grab.model.height)
                let moved: [Point]?
                if grab.free, case .corner(let index) = grab.handle {
                    moved = QuadDrag.corner(grab.start, index, delta: normalized, bounds: .unit)
                } else {
                    moved = QuadDrag.rectangle(grab.start, handle: grab.handle, delta: normalized, bounds: .unit)
                }
                if let moved { session.setSurfaceInput(id, moved) }
            },
            ended: {
                grab.surface = nil
                session.document.endGesture()
            })
    }

    /// 面の切り取り (映像の中で 0〜1) を、ペインのモデルの空間 (映像の画素) へ。
    private static func inputCorners(_ surface: MappingConfig.Surface, model: MappingConfig.Rect) -> [Point] {
        onPicture(surface.input, model: model)
    }

    /// 映像の中の位置 (0〜1) を、ペインのモデルの空間 (映像の画素) へ。
    private static func onPicture(_ points: [Point], model: MappingConfig.Rect) -> [Point] {
        points.map { Point(x: model.x + $0.x * model.width, y: model.y + $0.y * model.height) }
    }

    private static func midpoint(_ a: Point, _ b: Point) -> Point {
        Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
}
