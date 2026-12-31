// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// 出力のペイン。出力ごとに、出力の窓に映るもののプレビューを描き、出し方 (プレビューのみ /
/// 別窓 / 全画面) と全画面の先の表示装置を切り替える。
///
/// モデルに合わせている間は、頂点の印を重ね、ドラッグと矢印キーで動かす。
struct OutputPane: View {
    let context: AppContext
    /// 選択が出力を指していないときに見せる出力 (タブで選んだもの)。
    @State private var fallback: MappingConfig.OutputID?
    /// ドラッグで掴んでいる頂点の印。
    @State private var grab = CalibrationGrab()
    @FocusState private var focused: Bool

    private var session: EditorSession { context.session }

    /// 見せる出力。選んでいる出力か、選んでいる領域の出力。どちらでもなければタブで選んだもの。
    private var current: MappingConfig.Output? {
        let config = session.document.config
        switch session.selection.primary {
        case .output(let id): if let output = config.output(id) { return output }
        case .region(let id):
            if let output = config.outputID(containing: id).flatMap(config.output) { return output }
        default:
            if session.isCalibrating, let region = session.calibrationRegion,
                let output = config.outputID(containing: region.id).flatMap(config.output)
            {
                return output
            }
        }
        return fallback.flatMap(config.output) ?? config.outputs.first
    }

    var body: some View {
        if let output = current {
            // 切り替えはプレビューの上に浮くガラスに載せる (内容の上の操作の層)
            preview(output)
                .safeAreaInset(edge: .top, spacing: 0) {
                    controls(output).padding(.top, 8)
                }
        } else {
            PanePlaceholder(
                title: "出力がありません", systemImage: "display",
                description: "ツールバーの ＋ から出力を足してください。")
        }
    }

    // MARK: - 切り替え

    private func controls(_ output: MappingConfig.Output) -> some View {
        let config = session.document.config
        return HStack(spacing: 8) {
            if config.outputs.count > 1 {
                Picker(
                    "出力",
                    selection: Binding(
                        get: { output.id },
                        set: { id in
                            fallback = id
                            session.selection.select(.output(id))
                        })
                ) {
                    ForEach(config.outputs, id: \.id) { Text($0.display.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Picker(
                "出し方",
                selection: Binding(
                    get: { session.mode(of: output.id) },
                    set: { context.requestMode($0, for: output.id) })
            ) {
                ForEach(OutputMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if session.mode(of: output.id) == .fullscreen {
                DisplayPicker(context: context, output: output)
            }
        }
        // 4 隅の入り切りはツールバーにある
        .controlSize(.small)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
    }

    // MARK: - プレビュー

    private func preview(_ output: MappingConfig.Output) -> some View {
        let id = output.id
        let selection = session.selection
        let calibrating = session.isCalibrating ? session.calibrationRegion : nil
        return PaneCanvas(
            hub: context.hub,
            model: { [session = session] in
                session.document.config.output(id).map { PaneScenes.outputModel($0, displays: session.displays) }
                    ?? .unit
            },
            scene: { [session = session] viewport in
                session.document.config.output(id).map { output in
                    let content = session.content(for: output)
                    return PaneScenes.output(
                        output, layers: content.layers, patterns: content.patterns, isBlended: content.isBlended,
                        viewport: viewport)
                }
            }
        ) { viewport in
            ZStack(alignment: .topLeading) {
                PaneDrawing.viewRect(viewport.modelFrame).stroke(.gray, lineWidth: 1)
                ForEach(output.regions, id: \.id) { region in
                    let frame = PaneScenes.regionFrame(region, viewport: viewport)
                    let isSelected = selection.contains(.region(region.id))
                    PaneDrawing.viewRect(frame)
                        .stroke(
                            isSelected ? PaneDrawing.selected : PaneDrawing.projector,
                            style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: [4, 3]))
                    if session.showsKeystoneHandles {
                        Path { path in
                            let points = region.keystone.map {
                                CGPoint(x: frame.x + $0.x * frame.width, y: frame.y + $0.y * frame.height)
                            }
                            path.addLines(points + [points[0]])
                        }
                        .stroke(PaneDrawing.keystone, lineWidth: 1)
                    }
                    PaneDrawing.tag(region.name, selected: isSelected).offset(x: frame.x + 3, y: frame.y + 3)
                }
                if let calibrating, output.regions.contains(where: { $0.id == calibrating.id }) {
                    CalibrationOverlay(
                        outlines: context.hub.models.outlines(in: session.document.config), region: calibrating,
                        marks: session.calibrationMarks(in: calibrating),
                        frame: PaneScenes.regionFrame(calibrating, viewport: viewport))
                }
            }
        }
        .tapping { viewPoint, viewport in
            focused = true
            if let (_, mark) = calibrationMark(at: viewPoint, viewport, in: output.id) {
                session.selectCalibrationVertex(mark.model)
                return
            }
            guard let point = viewport.toModel(viewPoint) else { return }
            // プレビューのモデルの空間は表示装置の画素。領域の rect (0〜1) と比べる
            let model = PaneScenes.outputModel(output, displays: session.displays)
            let unit = Point(x: point.x / model.width, y: point.y / model.height)
            if let region = output.regions.last(where: {
                HitTest.contains(MappingConfig.Quad.corners(of: $0.rect), unit)
            }) {
                session.selection.select(.region(region.id))
            } else {
                session.selection.select(.output(id))
            }
        }
        .dragging(session.isCalibrating ? calibrationDrag(output.id) : nil)
        .calibrationKeys(session, focused: $focused)
    }

    // MARK: - モデルに合わせる

    /// ペインの点で掴む、合わせている領域の印。
    private func calibrationMark(
        at viewPoint: Point, _ viewport: Viewport, in id: MappingConfig.OutputID
    ) -> (region: MappingConfig.Region, mark: CalibrationMark)? {
        guard session.isCalibrating, let region = session.calibrationRegion,
            session.document.config.outputID(containing: region.id) == id
        else { return nil }
        let frame = PaneScenes.regionFrame(region, viewport: viewport)
        return CalibrationMark.hit(
            viewPoint, marks: session.calibrationMarks(in: region), position: { frame.point(at: $0) }
        ).map { (region, $0) }
    }

    private func calibrationDrag(_ id: MappingConfig.OutputID) -> PaneDrag {
        let grab = grab
        let session = session
        return PaneDrag(
            began: { viewPoint, viewport, _ in
                focused = true
                guard let (region, mark) = calibrationMark(at: viewPoint, viewport, in: id) else { return false }
                session.selectCalibrationVertex(mark.model)
                grab.region = region.id
                grab.start = mark.image
                grab.width = viewport.model.width * region.rect.width
                grab.height = viewport.model.height * region.rect.height
                session.document.beginGesture(EditorSession.calibrationAction)
                return true
            },
            changed: { delta in
                guard let region = grab.region, grab.width > 0, grab.height > 0 else { return }
                session.moveCalibrationVertex(
                    in: region,
                    to: Point(x: grab.start.x + delta.x / grab.width, y: grab.start.y + delta.y / grab.height))
            },
            ended: {
                grab.region = nil
                session.document.endGesture()
            })
    }
}

/// ドラッグで掴んでいる頂点の印。描き直しをまたいで覚える。
private final class CalibrationGrab {
    var region: MappingConfig.RegionID?
    /// 始まりの位置 (領域の中で 0〜1)。
    var start = Point(x: 0, y: 0)
    /// 領域の大きさ (出力の画素)。
    var width = 0.0
    var height = 0.0
}

/// 全画面に出す先の表示装置を選ぶ。設定の参照が繋がっていなければ、その名前も並べる。
private struct DisplayPicker: View {
    let context: AppContext
    let output: MappingConfig.Output

    var body: some View {
        let displays = context.session.displays
        let connected = DisplayInfo.find(output.display, in: displays)
        Menu {
            ForEach(displays) { display in
                Button {
                    context.session.setDisplay(display, for: output.id)
                } label: {
                    if display.id == connected?.id {
                        Label(display.name, systemImage: "checkmark")
                    } else {
                        Text(display.name)
                    }
                }
            }
        } label: {
            Label(
                connected?.name ?? "\(output.display.name) (見つからない)",
                systemImage: connected == nil ? "exclamationmark.triangle" : "display")
        }
        .fixedSize()
        .help("全画面に出す表示装置")
    }
}

extension AppContext {
    /// 出力の出し方を変える。全画面にすると操作窓を覆うときは、確かめてから変える。
    func requestMode(_ mode: OutputMode, for id: MappingConfig.OutputID) {
        if mode == .fullscreen, let output = document.config.output(id),
            session.policy.coversControlWindow(output, displays: session.displays)
        {
            let alert = NSAlert()
            alert.messageText = "操作窓のある表示装置を全画面で覆います"
            alert.informativeText = "出力の窓が操作窓の上に重なります。出力の窓で Esc を押すと、プレビューのみに戻ります。"
            alert.addButton(withTitle: "全画面にする")
            alert.addButton(withTitle: "キャンセル")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        session.setMode(mode, for: id)
    }
}
