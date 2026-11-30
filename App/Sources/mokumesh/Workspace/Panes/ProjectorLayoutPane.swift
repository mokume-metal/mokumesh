// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// プロジェクタ配置のペイン。各プロジェクタ (領域) が受け持つステージの範囲を、解像度どおりの
/// 矩形として並べる。外接矩形がステージの形になる。
///
/// - 矩形のドラッグで動かす。他の矩形の辺へ吸着する (option を押すと吸着しない)
/// - 矩形を別の矩形の上で離すと、2 つの位置が入れ替わる
/// - 選んだ領域の台形補正 (keystone) の 4 隅を、矩形の中に出してドラッグで動かす
/// - 矢印キーは掴んだ keystone の隅を 1 画素 (無ければ矩形を 1 画素) 動かす。shift で 10 画素
/// - 右クリックで表示装置の付け替え・テスト用の模様・台形補正の戻し
///
/// のりしろ (重なりの画素数) は inspector で数値で決める。
struct ProjectorLayoutPane: View {
    let context: AppContext
    private var session: EditorSession { context.session }
    /// ドラッグで掴んでいるもの。描き直しをまたいで持ち、案内線と入れ替え先を描くのに使う。
    @State private var grab = PlacementGrab()
    /// 矢印キーで動かす keystone の隅 (最後に掴んだ隅。矩形を掴んだら外す)。
    @State private var selectedCorner: (region: MappingConfig.RegionID, corner: Int)?
    /// ポインタの下の領域 (右クリックの対象)。
    @State private var hovered: MappingConfig.RegionID?
    @FocusState private var focused: Bool

    /// 吸着させる距離 (point)。
    private static let snapDistance = 8.0

    var body: some View {
        let config = session.document.config
        let selection = session.selection
        let editing = selectedRegion(in: config)
        PaneCanvas(
            hub: context.hub,
            model: { [document = session.document] in document.config.stageExtent },
            scene: { [document = session.document] viewport in PaneScenes.stage(document.config, viewport: viewport) }
        ) { viewport in
            ZStack(alignment: .topLeading) {
                stageOutline(config, viewport)
                ForEach(config.outputs, id: \.id) { output in
                    ForEach(output.regions, id: \.id) { region in
                        regionMarks(
                            region, output: output, viewport: viewport,
                            selected: selection.contains(.region(region.id)) || selection.contains(.output(output.id)))
                    }
                }
                guides(viewport)
                if let editing { keystoneMarks(editing, viewport) }
            }
        } onTap: { point in
            focused = true
            selectedCorner = nil
            if let id = PlacementEditing.region(at: point, in: session.document.config) {
                session.selection.select(.region(id))
            } else {
                session.selection.clear()
            }
        }
        .dragging(placementDrag)
        .hovering { point in
            let region = point.flatMap { PlacementEditing.region(at: $0, in: session.document.config) }
            if region != hovered { hovered = region }
        }
        .freezingModelWhileDragging()
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            nudge(press)
        }
        .contextMenu { contextMenu(config) }
        .overlay {
            if config.outputs.isEmpty {
                PanePlaceholder(
                    title: "プロジェクタがありません", systemImage: "videoprojector",
                    description: "ツールバーの ＋ から出力を足してください。")
            }
        }
    }

    /// 選んでいる領域 (出力を選んでいれば、その最初の領域)。
    private func selectedRegion(in config: MappingConfig) -> MappingConfig.Region? {
        let selection = session.selection
        return PlacementEditing.regions(in: config).last { selection.contains(.region($0.id)) }
            ?? config.outputs.first { selection.contains(.output($0.id)) }?.regions.first
    }

    // MARK: - 目印

    /// ステージの外形 (外接矩形) と大きさ。
    private func stageOutline(_ config: MappingConfig, _ viewport: Viewport) -> some View {
        let bounds = config.stageBounds ?? viewport.model
        return ZStack(alignment: .topLeading) {
            PaneDrawing.rect(bounds, viewport)
                .stroke(.gray, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            PaneDrawing.tag("ステージ \(Int(bounds.width))×\(Int(bounds.height))", selected: false)
                .offset(x: viewport.toView(Point(x: bounds.x, y: bounds.y)).x, y: max(viewport.toView(Point(x: bounds.x, y: bounds.y)).y - 18, 0))
        }
    }

    private func regionMarks(
        _ region: MappingConfig.Region, output: MappingConfig.Output, viewport: Viewport, selected: Bool
    ) -> some View {
        let isSwapTarget = grab.swapTarget == region.id
        let label =
            "\(region.name) · \(output.display.name) · \(Int(region.placement.width))×\(Int(region.placement.height))"
            + (session.testPatterns.contains(output.id) ? " · 模様" : "")
        return ZStack(alignment: .topLeading) {
            PaneDrawing.rect(region.placement, viewport)
                .fill(PaneDrawing.projector.opacity(isSwapTarget ? 0.35 : (selected ? 0.18 : 0.06)))
            PaneDrawing.rect(region.placement, viewport)
                .stroke(
                    isSwapTarget || selected ? PaneDrawing.selected : PaneDrawing.projector,
                    style: StrokeStyle(lineWidth: isSwapTarget || selected ? 2 : 1, dash: isSwapTarget ? [6, 3] : []))
            PaneDrawing.tag(label, selected: selected)
                .offset(
                    x: PaneDrawing.at(Point(x: region.placement.x, y: region.placement.y), viewport).x,
                    y: PaneDrawing.at(Point(x: region.placement.x, y: region.placement.y), viewport).y)
        }
    }

    /// 吸着した辺の案内線 (ペインの端から端まで)。
    private func guides(_ viewport: Viewport) -> some View {
        Path { path in
            if let x = grab.guideX {
                let view = viewport.toView(Point(x: x, y: 0)).x
                path.move(to: CGPoint(x: view, y: 0))
                path.addLine(to: CGPoint(x: view, y: viewport.viewHeight))
            }
            if let y = grab.guideY {
                let view = viewport.toView(Point(x: 0, y: y)).y
                path.move(to: CGPoint(x: 0, y: view))
                path.addLine(to: CGPoint(x: viewport.viewWidth, y: view))
            }
        }
        .stroke(PaneDrawing.keystone.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    /// 選んだ領域の keystone の形と 4 隅。
    private func keystoneMarks(_ region: MappingConfig.Region, _ viewport: Viewport) -> some View {
        let corners = PlacementEditing.keystoneOnStage(region)
        return ZStack(alignment: .topLeading) {
            PaneDrawing.polygon(corners, viewport).stroke(PaneDrawing.keystone, lineWidth: 1)
            ForEach(0..<corners.count, id: \.self) { index in
                PaneDrawing.handle(
                    at: corners[index], viewport,
                    filled: selectedCorner?.region == region.id && selectedCorner?.corner == index)
            }
        }
    }

    // MARK: - ドラッグ

    /// 選んだ領域の keystone の隅、無ければクリックした所の一番上の領域の矩形を掴む。
    private var placementDrag: PaneDrag {
        let grab = grab
        let session = session
        return PaneDrag(
            began: { viewPoint, viewport, _ in
                focused = true
                let config = session.document.config
                guard
                    let target = PlacementEditing.hit(
                        viewPoint, in: config, selected: selectedRegion(in: config)?.id, viewport: viewport,
                        radius: PaneDrawing.handleRadius),
                    let start = viewport.toModel(viewPoint)
                else { return false }
                grab.reset()
                grab.startPoint = start
                grab.scale = viewport.scale
                switch target {
                case .keystoneCorner(let id, let corner):
                    guard let region = config.region(id) else { return false }
                    grab.region = id
                    grab.keystoneCorner = corner
                    grab.keystone = region.keystone
                    selectedCorner = (id, corner)
                    session.document.beginGesture("台形補正を動かす")
                case .region(let id):
                    guard let region = config.region(id) else { return false }
                    session.selection.select(.region(id))
                    grab.region = id
                    grab.placement = region.placement
                    selectedCorner = nil
                    session.document.beginGesture("プロジェクタを動かす")
                }
                return true
            },
            changed: { delta in
                guard let id = grab.region else { return }
                if let corner = grab.keystoneCorner {
                    session.dragKeystoneCorner(id, corner: corner, from: grab.keystone, by: delta)
                    return
                }
                var moved = grab.placement
                moved.x += delta.x
                moved.y += delta.y
                if !NSEvent.modifierFlags.contains(.option), grab.scale > 0 {
                    let others = PlacementEditing.regions(in: session.document.config)
                        .filter { $0.id != id }.map(\.placement)
                    let snapped = PlacementEditing.snap(moved, to: others, threshold: Self.snapDistance / grab.scale)
                    moved = snapped.rect
                    grab.guideX = snapped.guideX
                    grab.guideY = snapped.guideY
                } else {
                    grab.guideX = nil
                    grab.guideY = nil
                }
                session.moveRegion(id, to: Point(x: moved.x, y: moved.y))
                let pointer = Point(x: grab.startPoint.x + delta.x, y: grab.startPoint.y + delta.y)
                grab.swapTarget = PlacementEditing.region(at: pointer, in: session.document.config, excluding: id)
            },
            ended: {
                if let id = grab.region, let target = grab.swapTarget {
                    // 元の位置に戻してから入れ替える: 掴んだ台は相手の位置へ、相手は掴んだ台の元の位置へ
                    session.moveRegion(id, to: Point(x: grab.placement.x, y: grab.placement.y))
                    session.swapRegions(id, target)
                }
                grab.reset()
                session.document.endGesture()
            })
    }

    /// 矢印キー。ステージのモデルは画素なので、1 画素はそのまま 1。
    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        guard let region = selectedRegion(in: session.document.config) else { return .ignored }
        let step = press.modifiers.contains(.shift) ? 10.0 : 1.0
        let delta: Point
        switch press.key {
        case .leftArrow: delta = Point(x: -step, y: 0)
        case .rightArrow: delta = Point(x: step, y: 0)
        case .upArrow: delta = Point(x: 0, y: -step)
        case .downArrow: delta = Point(x: 0, y: step)
        default: return .ignored
        }
        if let selectedCorner, selectedCorner.region == region.id {
            session.dragKeystoneCorner(region.id, corner: selectedCorner.corner, from: region.keystone, by: delta)
        } else {
            session.nudgeRegion(region.id, by: delta)
        }
        return .handled
    }

    // MARK: - 右クリック

    @ViewBuilder
    private func contextMenu(_ config: MappingConfig) -> some View {
        if let id = hovered ?? selectedRegion(in: config)?.id, let region = config.region(id),
            let outputID = config.outputID(containing: id), let output = config.output(outputID)
        {
            Text("\(region.name) · \(output.display.name)")
            Menu("表示装置") {
                if session.displays.isEmpty { Text("繋がっている表示装置がありません") }
                ForEach(session.displays) { display in
                    Toggle(
                        display.name,
                        isOn: Binding(
                            get: { DisplayInfo.find(output.display, in: session.displays)?.id == display.id },
                            set: { if $0 { session.assignDisplay(display, to: outputID) } }))
                }
            }
            Toggle(
                "テスト用の模様",
                isOn: Binding(
                    get: { session.testPatterns.contains(outputID) },
                    set: { session.setTestPattern($0, for: outputID) }))
            Divider()
            Button("台形補正を戻す") { session.resetKeystone(id) }
                .disabled(region.keystone == MappingConfig.Quad.unit)
        }
    }
}

/// プロジェクタ配置のドラッグで掴んでいるもの。案内線と入れ替え先を目印に描くので観測する。
@Observable
final class PlacementGrab {
    var region: MappingConfig.RegionID?
    /// 掴んだ矩形の始まりの範囲。
    var placement = MappingConfig.Rect.unit
    /// 掴んだ keystone の隅 (矩形を掴んだなら `nil`) と、始まりの 4 隅。
    var keystoneCorner: Int?
    var keystone: [Point] = []
    /// 掴んだ点 (ステージの画素) と、始まりの写しの倍率。
    var startPoint = Point(x: 0, y: 0)
    var scale = 0.0
    /// 吸着した辺 (ステージの画素)。
    var guideX: Double?
    var guideY: Double?
    /// 離すと位置を入れ替える相手。
    var swapTarget: MappingConfig.RegionID?

    func reset() {
        region = nil
        keystoneCorner = nil
        keystone = []
        guideX = nil
        guideY = nil
        swapTarget = nil
    }
}
