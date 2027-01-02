// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// 階層 (操作窓の左端)。入力・面・プロジェクタの 3 節を 1 本の木に並べる。マスクは面の節に混ざる。
///
/// 選んだものは `EditorSession.selection` に入り、全ペインと inspector がそれを見る。
/// 面の節は上に重なる層を先に見せる (`HierarchyOrder`)。
struct HierarchyView: View {
    let context: AppContext
    @State private var renaming: MappingConfig.LayerID?
    @State private var draftName = ""
    @FocusState private var renameFocused: Bool

    private var session: EditorSession { context.session }

    var body: some View {
        let config = session.document.config
        List(selection: Binding(get: { session.selection.items }, set: { session.selection.set($0) })) {
            Section("入力") {
                let items = Dictionary(grouping: session.inputItems, by: \.route)
                ForEach(InputRoute.allCases, id: \.self) { route in
                    if route == .sketch || items[route] != nil {
                        Text(route.title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    if route == .sketch { sketchNotes }
                    ForEach(items[route] ?? []) { item in
                        inputRow(item).tag(ItemID.input(item.name))
                    }
                }
            }
            Section("面") {
                ForEach(HierarchyOrder.displayed(config.layers), id: \.id) { layer in
                    layerRow(layer).tag(ItemID.layer(layer.id))
                }
                .onMove { session.moveLayers(displayOffsets: $0, toDisplayOffset: $1) }
            }
            Section("プロジェクタ") {
                ForEach(config.outputs, id: \.id) { output in
                    outputRow(output).tag(ItemID.output(output.id))
                    ForEach(output.regions, id: \.id) { region in
                        regionRow(region).tag(ItemID.region(region.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand { session.deleteSelection() }
        .contextMenu(forSelectionType: ItemID.self) { items in
            contextMenu(items)
        } primaryAction: { items in
            if items.count == 1, case .layer(let id) = items.first { beginRenaming(id) }
        }
    }

    // MARK: - 行

    /// 作品の見出しの下に出す、一覧に出ないもののこと。受け手からは、走っていない・古い・断っているの
    /// どれかを見分けられないので、3 つとも案内する (ADR-0004 決定 3)。
    @ViewBuilder
    private var sketchNotes: some View {
        if session.sketches.isEmpty {
            Text("走っている作品なし。走らせているのに出ないときは、作品の mokume が v0.45.0 より古いか、設定の sharesFrames が false です。")
                .font(.caption).foregroundStyle(.secondary).lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true).selectionDisabled()
        }
        if session.unsupportedSketchCount > 0 {
            Text("この mokumesh では受けられない、新しい形式の作品が \(session.unsupportedSketchCount) つあります。")
                .font(.caption).foregroundStyle(.secondary).lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true).selectionDisabled()
        }
    }

    private func inputRow(_ item: EditorSession.InputItem) -> some View {
        let problem = session.problem(ofStream: item.name)
        return HStack(spacing: 8) {
            if let symbol = inputSymbol(item) {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(item.isAvailable ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: InputThumbnail.size.width)
            } else {
                InputThumbnail(context: context, stream: item.name)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                let copies = session.copyCount(ofStream: item.name)
                if copies > 1 {
                    Text("\(copies) つ走っています").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let detail = session.detail(ofStream: item.name) {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
            if let problem, item.isUsed || session.sketchMatches[item.name] != .missing {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    .accessibilityLabel(problem)
            }
        }
        .contentShape(Rectangle())
        .foregroundStyle(item.isAvailable ? .primary : .secondary)
        .draggable(item.name)
        .help(problem.map { "\(item.title): \($0)" } ?? (item.isAvailable ? item.title : "\(item.title) (届いていない)"))
    }

    /// 絵の代わりに出す記号。絵が届いていれば `nil`。
    private func inputSymbol(_ item: EditorSession.InputItem) -> String? {
        // 模様は縮めると線が消える
        if item.name == TestPattern.surfaceStream { return "checkerboard.rectangle" }
        guard item.isAvailable else { return "film.fill" }
        // 作品は、面に貼るか選ぶまで繋がない
        return item.route == .sketch && session.sketchLinks[item.name] != .connected ? "film" : nil
    }

    @ViewBuilder
    private func layerRow(_ layer: MappingConfig.Layer) -> some View {
        let visible = layer.surface?.visible ?? layer.mask?.visible ?? true
        // 記号は Label に持たせ、色を固定しない。sidebar の List が、選んでいなければ accent 色、
        // 選んでいれば選択の地に映る色へ切り替える (入力・プロジェクタの行と同じ。#38)
        Label {
            layerTitle(layer, visible: visible)
        } icon: {
            Image(systemName: Self.symbol(layer)).symbolRenderingMode(.hierarchical)
        }
        .opacity(visible ? 1 : 0.6)
    }

    @ViewBuilder
    private func layerTitle(_ layer: MappingConfig.Layer, visible: Bool) -> some View {
        HStack(spacing: 6) {
            if renaming == layer.id {
                TextField("名前", text: $draftName)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onSubmit { commitRenaming() }
                    .onExitCommand { renaming = nil }
                    .onChange(of: renameFocused) { _, focused in if !focused { commitRenaming() } }
            } else {
                Text(layer.name).lineLimit(1)
                if let stream = layer.surface?.stream {
                    Text(session.title(ofStream: stream)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button {
                session.setVisible(!visible, for: layer.id)
            } label: {
                Image(systemName: visible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(visible ? .secondary : .tertiary)
            .help(visible ? "隠す" : "見せる")
        }
    }

    private func outputRow(_ output: MappingConfig.Output) -> some View {
        let mode = session.mode(of: output.id)
        let missing = session.missingDisplays.contains { $0.id == output.id }
        return HStack(spacing: 6) {
            Label(output.display.name, systemImage: "display").lineLimit(1)
                .symbolRenderingMode(.hierarchical)
            Spacer(minLength: 4)
            if missing {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    .help("表示装置 \(output.display.name) が見つからない")
            }
            Text(mode.label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(mode == .preview ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(
                    mode == .preview ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.accentColor), in: .capsule)
        }
    }

    private func regionRow(_ region: MappingConfig.Region) -> some View {
        HStack(spacing: 6) {
            Label(region.name, systemImage: "videoprojector").lineLimit(1)
                .symbolRenderingMode(.hierarchical)
            Spacer(minLength: 4)
            Text("\(Int(region.placement.width))×\(Int(region.placement.height))")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.leading, 18)
    }

    // MARK: - 操作

    @ViewBuilder
    private func contextMenu(_ items: Set<ItemID>) -> some View {
        if items.count == 1, case .layer(let id) = items.first {
            Button("名前を変える") { beginRenaming(id) }
        }
        if items.contains(where: { if case .layer = $0 { true } else if case .output = $0 { true } else { false } }) {
            Button("消す", role: .destructive) {
                session.selection.set(items)
                session.deleteSelection()
            }
        }
        if items.count == 1, case .input(let stream) = items.first {
            Button("この映像の面を足す") { session.addSurface(showing: stream) }
            Button("選んだ面に映す") { session.showOnSelectedSurfaces(stream) }
                .disabled(session.selectedSurfaces.isEmpty)
        }
        if items.isEmpty {
            Button("面を足す") { session.addSurface() }
            Button("マスクを足す") { session.addMask() }
        }
    }

    /// 層の記号。マスクは覆う側で変える (外側を覆う = 窓・内側を覆う = 塗り)。
    private static func symbol(_ layer: MappingConfig.Layer) -> String {
        switch layer {
        case .surface(let surface): surface.modelPath == nil ? "square.on.square" : "cube"
        case .mask(let mask): mask.inverted ? "square.dashed.inset.filled" : "square.dashed"
        }
    }

    private func beginRenaming(_ id: MappingConfig.LayerID) {
        guard let layer = session.document.config.layer(id) else { return }
        draftName = layer.name
        renaming = id
        renameFocused = true
    }

    /// 名前の変更は確定したときに 1 回だけ文書へ送る (打つたびに取り消しを積まない)。
    private func commitRenaming() {
        guard let id = renaming else { return }
        renaming = nil
        session.renameLayer(id, to: draftName)
    }
}

/// 「入力」の行に出す、映像の小さな絵。
private struct InputThumbnail: View {
    let context: AppContext
    let stream: String
    /// 大きさ (point)。映像の縦横比はこの中に収める。
    static let size = CGSize(width: 40, height: 24)

    var body: some View {
        let session = context.session
        let stream = stream
        // 一覧の小さな絵なので、動きが分かるだけの回数にとどめる
        MetalCanvas(hub: context.hub, frameRate: 15) { size in
            PaneScenes.input(
                stream: stream,
                viewport: Viewport(
                    model: PaneScenes.inputModel(pixelSize: session.streamSizes[stream]), viewWidth: size.width,
                    viewHeight: size.height))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(.rect(cornerRadius: 3))
        // 行を掴んで引けるよう、絵の上の操作も行に渡す
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension OutputMode {
    var label: String {
        switch self {
        case .preview: "プレビューのみ"
        case .window: "別窓"
        case .fullscreen: "全画面"
        }
    }
}
