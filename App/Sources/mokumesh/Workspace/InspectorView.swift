// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// inspector (操作窓の右端)。選んだもの 1 つの数値を出す。
///
/// 選んだものの種類ごとに項を分ける。新しい種類 (マスク・グループなど) は、ここに項を 1 つ足す。
struct InspectorView: View {
    let context: AppContext
    private var session: EditorSession { context.session }

    var body: some View {
        let config = session.document.config
        Group {
            switch session.selection.single {
            case .layer(let id):
                if let layer = config.layer(id) {
                    LayerInspector(context: context, layer: layer)
                }
            case .output(let id):
                if let output = config.output(id) {
                    OutputInspector(context: context, output: output)
                }
            case .region(let id):
                if let region = config.region(id) {
                    RegionInspector(context: context, region: region)
                }
            case .input(let name):
                InputInspector(context: context, name: name)
            case nil:
                if session.selection.isEmpty {
                    PanePlaceholder(
                        title: "何も選んでいません", systemImage: "sidebar.right",
                        description: "階層かペインで面・マスク・出力・映像を選ぶと、ここに数値が出ます。")
                } else {
                    PanePlaceholder(
                        title: "\(session.selection.items.count) 項目を選んでいます",
                        systemImage: "square.stack.3d.up",
                        description: "数値は 1 つだけ選んだときに出ます。")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 選び直したら、打ちかけの名前を持ち越さない
        .id(session.selection.single)
    }
}

// MARK: - 面とマスク

private struct LayerInspector: View {
    let context: AppContext
    let layer: MappingConfig.Layer

    private var session: EditorSession { context.session }

    var body: some View {
        Form {
            Section(layer.surface != nil ? "面" : "マスク") {
                CommitTextField(title: "名前", value: layer.name) { session.renameLayer(layer.id, to: $0) }
                Toggle(
                    "見せる",
                    isOn: Binding(
                        get: { layer.surface?.visible ?? layer.mask?.visible ?? true },
                        set: { session.setVisible($0, for: layer.id) }))
            }
            if let surface = layer.surface {
                Section("映像") {
                    Picker(
                        "映像",
                        selection: Binding(get: { surface.stream }, set: { session.setStream($0, for: surface.id) })
                    ) {
                        ForEach(streamChoices(surface.stream), id: \.self) { stream in
                            let title = session.title(ofStream: stream)
                            Text(session.detail(ofStream: stream).map { "\(title) — \($0)" } ?? title).tag(stream)
                        }
                    }
                    SketchNotice(session: session, stream: surface.stream)
                }
                Section("切り取り (映像の中で 0〜1)") { QuadRows(points: surface.input, digits: 3) }
                switch surface.shape {
                case .quad(let corners):
                    Section("置く先 (ステージの画素)") { QuadRows(points: corners, digits: 1) }
                case .model(let path):
                    Section {
                        LabeledContent("ファイル", value: URL(fileURLWithPath: path).lastPathComponent).help(path)
                    } header: {
                        Text("モデル")
                    } footer: {
                        Text("ツールバーの「モデル合わせ」で頂点を合わせたプロジェクタに映ります。ステージには出ません。")
                    }
                }
            }
            if let mask = layer.mask {
                Section {
                    Picker(
                        "覆う側",
                        selection: Binding(get: { mask.inverted }, set: { session.setMaskInverted(mask.id, $0) })
                    ) {
                        Text("外側").tag(false)
                        Text("内側").tag(true)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("マスク")
                } footer: {
                    Text("自分より下の層を、覆う側で黒くします。上の層は覆いません。")
                }
                Section("頂点 (ステージの画素)") {
                    PointRows(points: mask.points, digits: 1)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func streamChoices(_ current: String) -> [String] {
        var names = session.inputItems.map(\.name)
        if !names.contains(current) { names.append(current) }
        return names
    }
}

// MARK: - 出力と領域

private struct OutputInspector: View {
    let context: AppContext
    let output: MappingConfig.Output

    private var session: EditorSession { context.session }

    var body: some View {
        let connected = DisplayInfo.find(output.display, in: session.displays)
        Form {
            Section("出力") {
                LabeledContent("表示装置", value: output.display.name)
                LabeledContent("繋がり", value: connected.map { "\(Int($0.pixelWidth))×\(Int($0.pixelHeight))" } ?? "見つからない")
                Picker(
                    "出し方",
                    selection: Binding(
                        get: { session.mode(of: output.id) }, set: { context.requestMode($0, for: output.id) })
                ) {
                    ForEach(OutputMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                DisplayPicker(title: "全画面の先", session: session, output: output)
                TestPatternToggle(session: session, output: output.id)
            }
            Section("プロジェクタ") {
                ForEach(output.regions, id: \.id) { region in
                    LabeledContent(region.name, value: "\(Int(region.placement.width))×\(Int(region.placement.height))")
                }
            }
            SplitSection(context: context, output: output)
        }
        .formStyle(.grouped)
    }
}

/// 出力を行と列で割る。数を選んでから、ボタンで割る。
private struct SplitSection: View {
    let context: AppContext
    let output: MappingConfig.Output
    @State private var grid = SplitGrid(columns: 1, rows: 1)

    /// 選べる列と行の数。
    private static let choices = 1...16

    private var session: EditorSession { context.session }

    var body: some View {
        let current = session.splitGrid(of: output)
        let size = session.pixelSize(of: output)
        let cells = grid.cells(width: size.width, height: size.height)
        Section {
            Stepper(value: $grid.columns, in: Self.choices) { LabeledContent("列", value: "\(grid.columns)") }
                // 割った後と、取り消した後も、欄をいまの割り方に揃える
                .onChange(of: current, initial: true) { _, new in
                    if let new { grid = new }
                }
            Stepper(value: $grid.rows, in: Self.choices) { LabeledContent("行", value: "\(grid.rows)") }
            LabeledContent("1 台の画素", value: cells.map { Self.sizes($0) } ?? "割れない")
            Button(grid.count == 1 ? "1 台に戻す" : "\(grid.count) 台に割る") { context.requestSplit(output.id, into: grid) }
                .disabled(cells == nil || grid == current)
        } header: {
            Text("分割")
        } footer: {
            Text("画面を分ける装置の割り方に合わせます。1 台あたりの画素数は、台数で割った分に減ります。")
        }
    }

    /// 1 台の大きさ。割り切れなければ、1 画素違う大きさを「1365〜1366」と幅で書く。
    private static func sizes(_ cells: [MappingConfig.Rect]) -> String {
        func range(_ sides: [Double]) -> String {
            let low = Int(sides.min() ?? 0), high = Int(sides.max() ?? 0)
            return low == high ? "\(low)" : "\(low)〜\(high)"
        }
        return "\(range(cells.map(\.width)))×\(range(cells.map(\.height)))"
    }
}

extension AppContext {
    /// 出力を割る。手で決めたものが失われるときは、それを示して確かめてから割る。
    func requestSplit(_ id: MappingConfig.OutputID, into grid: SplitGrid) {
        guard let output = document.config.output(id) else { return }
        let loss = output.splitLoss
        if !loss.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(output.display.name) を割ると、次のものが失われます"
            alert.informativeText = loss.explanation
            alert.addButton(withTitle: "割る")
            alert.addButton(withTitle: "キャンセル")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        session.splitOutput(id, into: grid)
    }
}

extension SplitLoss {
    /// 失うものを 1 行ずつ並べた説明。
    var explanation: String {
        var lines: [String] = []
        if !keystones.isEmpty { lines.append("・台形補正: \(keystones.joined(separator: "、"))") }
        if !views.isEmpty { lines.append("・モデルに合わせた視点: \(views.joined(separator: "、"))") }
        if !unblended.isEmpty { lines.append("・ブレンドを切った設定: \(unblended.joined(separator: "、"))") }
        if arrangement { lines.append("・ステージの上の並べ方とのりしろ") }
        if !names.isEmpty { lines.append("・プロジェクタの名前: \(names.joined(separator: "、"))") }
        return (lines + ["", "割った後でも「取り消す」で元に戻せます。"]).joined(separator: "\n")
    }
}

private struct RegionInspector: View {
    let context: AppContext
    let region: MappingConfig.Region

    private var session: EditorSession { context.session }

    var body: some View {
        let output = session.document.config.outputID(containing: region.id).flatMap(session.document.config.output)
        Form {
            Section("プロジェクタ") {
                CommitTextField(title: "名前", value: region.name) { session.renameRegion(region.id, to: $0) }
                if let output {
                    DisplayPicker(title: "表示装置", session: session, output: output)
                    TestPatternToggle(session: session, output: output.id)
                }
            }
            Section("受け持つ範囲 (ステージの画素)") { RectRows(rect: region.placement, digits: 0) }
            CalibrationSection(session: session, region: region)
            OverlapSection(session: session, region: region.id)
            Section {
                Toggle(
                    "重なりをブレンドする",
                    isOn: Binding(get: { region.blend }, set: { session.setBlend($0, for: region.id) }))
            } header: {
                Text("ブレンド")
            } footer: {
                Text("ほかのプロジェクタと重なる所を、合わせて 1 台分の明るさにします。切ると、重なりもそのままの明るさで映します。")
            }
            Section("表示装置の中の位置 (0〜1)") { RectRows(rect: region.rect, digits: 3) }
            Section("台形補正 (領域の中で 0〜1)") {
                QuadRows(points: region.keystone, digits: 3)
                Button("台形補正を戻す") { session.resetKeystone(region.id) }
                    .disabled(region.keystone == MappingConfig.Quad.unit)
            }
        }
        .formStyle(.grouped)
    }
}

/// 領域の視点を、モデルの頂点に合わせる。点ごとのずれと、あと何が要るかを出す。
private struct CalibrationSection: View {
    let session: EditorSession
    let region: MappingConfig.Region

    var body: some View {
        let marks = session.calibrationMarks(in: region)
        let hasModel = session.document.config.layers.contains { $0.surface?.modelPath != nil }
        if hasModel || region.view != nil {
            Section {
                Toggle(
                    "頂点を合わせる",
                    isOn: Binding(get: { session.isCalibrating }, set: { session.isCalibrating = $0 }))
                ForEach(marks.filter { $0.isPlaced || session.isCalibrating }, id: \.number) { mark in
                    row(mark)
                }
                if region.view != nil {
                    Button("視点を消す", role: .destructive) { session.resetView(region.id) }
                }
            } header: {
                Text("モデルに合わせる")
            } footer: {
                Text(session.calibrationGuide(for: region))
            }
        }
    }

    private func row(_ mark: CalibrationMark) -> some View {
        HStack(spacing: 6) {
            Button {
                session.isCalibrating = true
                session.selectCalibrationVertex(mark.model)
            } label: {
                HStack(spacing: 6) {
                    Text("\(mark.number)")
                        .foregroundStyle(mark.isSelected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    Text(Self.coordinates(mark.model)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(mark.isPlaced ? mark.error.map(EditorSession.pixels) ?? "—" : "動かすと決まる")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fontWeight(mark.isSelected ? .semibold : .regular)
            .help("この頂点を選ぶ")
            if mark.isPlaced {
                Button("消す", systemImage: "minus.circle") { session.removeCalibrationPoint(mark.model, in: region.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("この頂点の対応を消す")
            }
        }
        .monospacedDigit()
    }

    private static func coordinates(_ point: Point3) -> String {
        [point.x, point.y, point.z].map { $0.formatted(.number.precision(.significantDigits(1...4)).grouping(.never)) }
            .joined(separator: ", ")
    }
}

/// 出力の表示装置を選ぶ。別の出力が使っている表示装置を選ぶと、2 つの出力で入れ替える。
private struct DisplayPicker: View {
    let title: String
    let session: EditorSession
    let output: MappingConfig.Output

    var body: some View {
        let connected = DisplayInfo.find(output.display, in: session.displays)
        Picker(
            title,
            selection: Binding(
                get: { connected?.id ?? 0 },
                set: { id in
                    if let display = session.displays.first(where: { $0.id == id }) {
                        session.assignDisplay(display, to: output.id)
                    }
                })
        ) {
            if connected == nil { Text("\(output.display.name) (見つからない)").tag(UInt32(0)) }
            ForEach(session.displays) { Text($0.name).tag($0.id) }
        }
    }
}

private struct TestPatternToggle: View {
    let session: EditorSession
    let output: MappingConfig.OutputID

    var body: some View {
        Toggle(
            "テスト用の模様",
            isOn: Binding(
                get: { session.testPatterns.contains(output) }, set: { session.setTestPattern($0, for: output) }))
    }
}

/// 隣のプロジェクタごとの、のりしろ (重なりの画素数)。値を決めると右 (下) の台から先をずらす。
private struct OverlapSection: View {
    let session: EditorSession
    let region: MappingConfig.RegionID
    private static let sideNames: [MappingConfig.Side: String] = [
        .left: "左", .right: "右", .top: "上", .bottom: "下",
    ]

    var body: some View {
        let config = session.document.config
        let neighbors = config.neighbors(of: region)
        Section("のりしろ (重なりの画素数)") {
            if neighbors.isEmpty {
                Text("辺を接した隣のプロジェクタがありません").foregroundStyle(.secondary)
            }
            ForEach(neighbors, id: \.region) { neighbor in
                let name = config.region(neighbor.region)?.name ?? ""
                CommitTextField(
                    title: "\(Self.sideNames[neighbor.side] ?? "") · \(name)",
                    value: String(Int(neighbor.overlap.rounded()))
                ) { text in
                    guard let value = Double(text.trimmingCharacters(in: .whitespaces)) else { return }
                    session.setOverlap(value, between: region, and: neighbor.region)
                }
                .monospacedDigit()
            }
        }
    }
}

// MARK: - 映像

private struct InputInspector: View {
    let context: AppContext
    let name: String

    private var session: EditorSession { context.session }

    var body: some View {
        let item = session.inputItems.first { $0.name == name }
        let users = session.document.config.layers.compactMap(\.surface).filter { $0.stream == name }
        Form {
            Section("映像") {
                LabeledContent("名前") { Text(session.title(ofStream: name)).textSelection(.enabled) }
                LabeledContent("来た道", value: InputRoute(stream: name).title)
                if case .running(let sketch) = session.sketchMatches[name] {
                    LabeledContent("作品名", value: sketch.work.sketch)
                    LabeledContent("場所") {
                        Text(sketch.work.place.label).lineLimit(2).truncationMode(.head).textSelection(.enabled)
                    }
                    LabeledContent("pid") { Text(String(sketch.pid)).monospacedDigit().textSelection(.enabled) }
                }
                if name != TestPattern.surfaceStream {
                    LabeledContent("状態", value: state(isAvailable: item?.isAvailable == true))
                }
                SketchNotice(session: session, stream: name)
                if let size = session.streamSizes[name] {
                    LabeledContent("大きさ", value: "\(Int(size.width))×\(Int(size.height))")
                }
            }
            Section("使っている面") {
                if users.isEmpty { Text("なし").foregroundStyle(.secondary) }
                ForEach(users, id: \.id) { surface in
                    Button(surface.name) { session.selection.select(.layer(surface.id)) }.buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func state(isAvailable: Bool) -> String {
        guard isAvailable else { return "届いていない" }
        guard MappingConfig.isWorkStream(name) else { return "届いている" }
        switch session.sketchLinks[name] {
        case .connected: return "届いている"
        case .connecting: return "繋いでいる"
        case .failed: return "受けられない"
        case nil: return "走っている"
        }
    }
}

// MARK: - 部品

/// 作品が届かない訳と、選べる作品。届いていれば何も出さない。
private struct SketchNotice: View {
    let session: EditorSession
    let stream: String

    var body: some View {
        if let problem = session.problem(ofStream: stream) {
            Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout)
                .symbolRenderingMode(.multicolor)
            ForEach(session.sketchMatches[stream]?.choices ?? []) { sketch in
                LabeledContent {
                    Button("これを映す") { session.chooseSketch(sketch.id, for: stream) }
                } label: {
                    Text(sketch.displayName)
                    Text(sketch.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
                }
            }
        }
    }
}

/// 確定 (return・別の欄へ移る) したときにだけ値を送る欄。打つたびに取り消しを積まない。
private struct CommitTextField: View {
    let title: String
    let value: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .focused($focused)
            .onAppear { draft = value }
            // 値が変わったら (確定した直後も) 欄を値に揃える。揃えないと確定前の値が欄に残り、
            // 欄から離れたときにその古い値を送り直して、確定した値を戻してしまう
            .onChange(of: value) { _, new in draft = new }
            .onSubmit { send() }
            .onChange(of: focused) { _, now in if !now { send() } }
    }

    private func send() {
        guard draft != value else { return }
        commit(draft)
        draft = value
    }
}

/// 番号を振った点の並び (マスクの頂点)。
private struct PointRows: View {
    let points: [Point]
    let digits: Int

    var body: some View {
        ForEach(Array(points.enumerated()), id: \.offset) { index, point in
            LabeledContent("\(index + 1)") {
                Text("\(point.x, format: .number.precision(.fractionLength(digits)))  \(point.y, format: .number.precision(.fractionLength(digits)))")
                    .monospacedDigit()
            }
        }
    }
}

private struct QuadRows: View {
    let points: [Point]
    let digits: Int
    private static let names = ["左上", "右上", "右下", "左下"]

    var body: some View {
        ForEach(Array(points.enumerated()), id: \.offset) { index, point in
            LabeledContent(Self.names.indices.contains(index) ? Self.names[index] : "\(index + 1)") {
                Text("\(point.x, format: .number.precision(.fractionLength(digits)))  \(point.y, format: .number.precision(.fractionLength(digits)))")
                    .monospacedDigit()
            }
        }
    }
}

private struct RectRows: View {
    let rect: MappingConfig.Rect
    let digits: Int

    var body: some View {
        LabeledContent("位置") {
            Text("\(rect.x, format: .number.precision(.fractionLength(digits)))  \(rect.y, format: .number.precision(.fractionLength(digits)))")
                .monospacedDigit()
        }
        LabeledContent("大きさ") {
            Text("\(rect.width, format: .number.precision(.fractionLength(digits)))  \(rect.height, format: .number.precision(.fractionLength(digits)))")
                .monospacedDigit()
        }
    }
}
