// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping
import Observation

/// 編集の状態 (ADR-0003 決定 1)。保存しない実行時の状態をまとめて持つ。
///
/// - 選択 (全ペインと inspector が共有する)
/// - 出力ごとの出し方と、そこから求める開いておくべき窓
/// - ペインの配置
/// - 外から知らされる、繋がっている表示装置と届いている映像
///
/// 文書が変わると、消えたものを選択から外し、新しい出力に出し方を決める。ビューは
/// ここの意図の関数 (`EditorSession+Intents.swift`) を呼び、文書を直接は変えない。
@MainActor
@Observable
public final class EditorSession {
    public let document: EditorDocument
    public var policy: PresentationPolicy {
        didSet { planChanged() }
    }

    public var selection = Selection() {
        didSet {
            if let stream = Self.stream(of: selection.primary, in: document.config) { lastInputStream = stream }
            if let region = selectedRegion { lastRegion = region }
        }
    }
    public var paneLayout = PaneLayout()
    /// 出力の窓に出し、ドラッグと矢印キーで動かせるようにする印。同時に出すのは 1 種類だけ。
    public internal(set) var handles: OutputHandles?
    /// モデルに合わせるとき、いま動かす頂点 (モデルの空間)。まだ点に加えていないこともある。
    public internal(set) var calibrationVertex: Point3?
    /// テスト用の模様を出している出力。
    public private(set) var testPatterns: Set<MappingConfig.OutputID> = []
    /// 出力ごとの、望んだ出し方。
    public private(set) var modes: [MappingConfig.OutputID: OutputMode] = [:]
    public private(set) var displays: [DisplayInfo] = []
    /// 届いている映像 (専用の受け渡しと Syphon)。
    public private(set) var availableStreams: [String] = []
    /// 走っている mokume の作品 (`RunningSketches.swift`)。
    public internal(set) var sketches: [RunningSketch] = []
    /// 知らない形式で名乗っている作品の数。
    public internal(set) var unsupportedSketchCount = 0
    /// 作品を指す映像それぞれの、走っている作品と照らした結果。面が使う映像と、走っている作品の分だけある。
    public internal(set) var sketchMatches: [String: SketchMatch] = [:]
    public internal(set) var sketchLinks: [String: SketchLinkState] = [:]
    /// 設定に無い作品に振った、映像の名前。
    var workStreams: [MappingConfig.Work: String] = [:]
    /// 映像ごとに、最後に繋ぐと決めた `RunningSketch.id`。同じ作品が増えても、繋ぎ替えないために覚える。
    @ObservationIgnored var chosenSketches: [String: String] = [:]
    /// 映像ごとの絵の大きさ (画素)。1 枚でも届いたもの・走っている作品・面に貼るテスト用の模様。
    public private(set) var streamSizes: [String: PixelSize] = [
        TestPattern.surfaceStream: PixelSize(
            width: Double(TestPattern.surfaceSpec.width), height: Double(TestPattern.surfaceSpec.height))
    ]
    /// 届いている映像を、面が使わないものも含めて「入力」の節に絵で見せるか。操作窓を出すときに入れる。
    public var previewsInputs = false
    /// 選んだ面を、出力で白く光らせるか (どの面を触っているかを、投影先で確かめるため)。
    public var highlightsSelection = false
    /// ステージのペインの拡大。
    public var stageZoom = PaneZoom()
    /// 入力のペインが最後に見せた映像。選択が映像から離れても、入力のペインはこれを見せ続ける。
    private var lastInputStream: String?
    /// 最後に選んだ領域。選択が領域から離れても、モデルに合わせる領域はこれのまま変えない。
    var lastRegion: MappingConfig.RegionID?

    /// 開いておくべき窓が変わったかもしれないときに呼ぶ。
    @ObservationIgnored private var planHandlers: [() -> Void] = []

    public init(document: EditorDocument, policy: PresentationPolicy = .init(), displays: [DisplayInfo] = []) {
        self.document = document
        self.policy = policy
        self.displays = displays
        syncModes()
        document.completeChanges { [weak self] in self?.recordWorks(in: &$0) }
        document.observeChanges { [weak self] _, new in
            guard let self else { return }
            syncSketches()
            selection = selection.pruned(against: new)
            let patterns = testPatterns.filter { new.output($0) != nil }
            if patterns != testPatterns { testPatterns = patterns }
            syncModes()
            planChanged()
        }
    }

    // MARK: - 外から知らされること

    public func setDisplays(_ displays: [DisplayInfo]) {
        guard displays != self.displays else { return }
        self.displays = displays
        planChanged()
    }

    public func setAvailableStreams(_ streams: [String]) {
        let streams = streams.filter { !$0.hasPrefix(TestPattern.prefix) && !MappingConfig.isWorkStream($0) }
        guard streams != availableStreams else { return }
        availableStreams = streams
    }

    public func setStreamSize(_ size: PixelSize?, for stream: String) {
        // 繋いでいない作品でも、走っていれば大きさは分かっている
        let size = size ?? sketchMatches[stream]?.listedSize
        guard streamSizes[stream] != size else { return }
        streamSizes[stream] = size
    }

    // MARK: - テスト用の模様

    /// 出力にテスト用の模様を出す・やめる。
    public func setTestPattern(_ shown: Bool, for output: MappingConfig.OutputID) {
        guard document.config.output(output) != nil || !shown else { return }
        if shown { testPatterns.insert(output) } else { testPatterns.remove(output) }
    }

    /// 出力に描くもの (層と、使う模様と、台の重なりをブレンドするか)。模様を出していれば、層は模様だけになる。
    /// 模様は、重なりを合わせるために縁まで見えるよう、ブレンドしない。模様を出していなければ、
    /// `highlightsSelection` のとき、選んだ面を白一色にする。
    public func content(for output: MappingConfig.Output) -> (
        layers: [MappingConfig.Layer], patterns: [String: TestPattern.Spec], isBlended: Bool
    ) {
        let config = document.config
        guard testPatterns.contains(output.id), let index = config.outputIndex(output.id) else {
            let layers = highlightsSelection
                ? TestPattern.highlighting(selectedSurfaces, in: config.layers) : config.layers
            return (layers, TestPattern.used(by: layers), true)
        }
        let before = config.outputs[..<index].reduce(0) { $0 + $1.regions.count }
        let (layers, patterns) = TestPattern.content(for: output, firstNumber: before + 1)
        return (layers, patterns, false)
    }

    /// ステージのペインに、ステージが見えているか (モデルに合わせている間は、モデルに替わる)。
    public var isStageShown: Bool { paneLayout.isShown(.stage) && !isCalibrating }

    // MARK: - 出し方

    /// 開いておくべき窓。
    public var windowPlan: [MappingConfig.OutputID: OutputWindowTarget] {
        policy.plan(config: document.config, modes: modes, displays: displays)
    }

    /// 出力のどれかを、表示装置に全画面で映しているか。
    public var isProjecting: Bool {
        windowPlan.values.contains { if case .fullscreen = $0 { true } else { false } }
    }

    /// 全画面を望んだのに表示装置が見つからない出力。
    public var missingDisplays: [MappingConfig.Output] {
        policy.missingDisplays(config: document.config, modes: modes, displays: displays)
    }

    public func mode(of output: MappingConfig.OutputID) -> OutputMode {
        modes[output] ?? .preview
    }

    public func setMode(_ mode: OutputMode, for output: MappingConfig.OutputID) {
        guard document.config.output(output) != nil, modes[output] != mode else { return }
        modes[output] = mode
        planChanged()
    }

    /// すべての出力を同じ出し方にする (本番の起動・Esc で窓を閉じる)。
    public func setAllModes(_ mode: OutputMode) {
        for output in document.config.outputs { modes[output.id] = mode }
        planChanged()
    }

    /// 開いておくべき窓が変わったかもしれないときに受ける。
    public func observePlan(_ handler: @escaping () -> Void) {
        planHandlers.append(handler)
    }

    private func planChanged() {
        for handler in planHandlers { handler() }
    }

    /// 新しく現れた出力に出し方を決め、消えた出力のものを捨てる。
    private func syncModes() {
        let outputs = document.config.outputs
        let ids = Set(outputs.map(\.id))
        modes = modes.filter { ids.contains($0.key) }
        for output in outputs where modes[output.id] == nil {
            modes[output.id] = policy.initialMode(for: output, displays: displays)
        }
    }

    // MARK: - 映像

    /// 入力の節に並べる映像 1 つ。
    public struct InputItem: Hashable, Sendable, Identifiable {
        public var name: String
        /// いま使えるか (届いているか、面に貼るテスト用の模様)。
        public var isAvailable: Bool
        /// どれかの面が使っているか。
        public var isUsed: Bool
        public var id: String { name }
        /// 画面に出す名前。
        public var title: String

        public init(name: String, isAvailable: Bool, isUsed: Bool, title: String? = nil) {
            self.name = name
            self.isAvailable = isAvailable
            self.isUsed = isUsed
            self.title = title ?? TestPattern.title(ofStream: name)
        }

        /// 来た道。「入力」の節の見出しになる。
        public var route: InputRoute { InputRoute(stream: name) }
    }

    /// 入力の節に並べる映像。mokume の作品、ほかの届いているもの、面が使っているのに届いていないもの、面に
    /// 貼るテスト用の模様の順。
    public var inputItems: [InputItem] {
        let used = Set(document.config.streamsInUse)
        let sketches = sketchMatches.map { stream, match in
            let isRunning = if case .running = match { true } else { false }
            return InputItem(
                name: stream, isAvailable: isRunning, isUsed: used.contains(stream), title: title(ofStream: stream))
        }
        // 走っていないものは、走っているものの後に
        let running = sketches.sorted {
            ($0.isAvailable ? 0 : 1, $0.title, $0.name) < ($1.isAvailable ? 0 : 1, $1.title, $1.name)
        }
        let available = running + availableStreams.map { InputItem(name: $0, isAvailable: true, isUsed: used.contains($0)) }
        let pattern = TestPattern.surfaceStream
        let listed = Set(available.map(\.name))
        let missing = document.config.streamsInUse.filter { !listed.contains($0) && $0 != pattern }
            .map { InputItem(name: $0, isAvailable: false, isUsed: true) }
        return available + missing + [InputItem(name: pattern, isAvailable: true, isUsed: used.contains(pattern))]
    }

    /// 入力のペインが見せる映像。選んだ映像か、選んだ面の映像。どちらでもなければ、最後に見せた映像か
    /// 最初の映像。
    public var inputStream: String {
        if let stream = Self.stream(of: selection.primary, in: document.config) { return stream }
        let known = Set(inputItems.map(\.name))
        if let lastInputStream, known.contains(lastInputStream) { return lastInputStream }
        return inputItems.first?.name ?? TestPattern.surfaceStream
    }

    /// 足した面に貼る映像。入力の節で選んだものか、入力のペインが見せている届いた映像。無ければ、届いている
    /// 最初の映像。何も届いていなければ、黒いままにせずテスト用の模様を貼る。
    var streamForNewSurface: String {
        let arriving = inputItems.filter(\.isAvailable).map(\.name).filter { $0 != TestPattern.surfaceStream }
        // 選んだ映像なら、どの作品を映すかがまだ決まっていなくても貼る
        if case .input(let name) = selection.primary,
            arriving.contains(name) || name == TestPattern.surfaceStream || sketchMatches[name] != nil
        {
            return name
        }
        if arriving.contains(inputStream) { return inputStream }
        return arriving.first ?? TestPattern.surfaceStream
    }

    /// 専用の受け渡しと Syphon から取り込む映像。見せている面が使う映像と、入力のペインが見せる映像。
    /// 「入力」の節に絵を見せていれば、届いている映像のすべて。作品を指す映像は `sketchTargets` が持つ。
    public var wantedStreams: Set<String> {
        var streams = Set(document.config.layers.compactMap { $0.surface.flatMap { $0.visible ? $0.stream : nil } })
        streams.insert(inputStream)
        if previewsInputs { streams.formUnion(availableStreams) }
        // 模様は送り手から届かない
        streams.remove(TestPattern.surfaceStream)
        return streams.filter { !MappingConfig.isWorkStream($0) }
    }

    private static func stream(of item: ItemID?, in config: MappingConfig) -> String? {
        switch item {
        case .input(let name): name
        case .layer(let id): config.layer(id)?.surface?.stream
        default: nil
        }
    }
}

/// 映像の来た道。並びは「入力」の節の見出しの順 (ADR-0004 決定 1)。
public enum InputRoute: CaseIterable, Hashable, Sendable {
    case sketch, syphon, link, builtIn

    public static let syphonPrefix = "syphon:"

    public init(stream: String) {
        self =
            if MappingConfig.isWorkStream(stream) { .sketch }
            else if stream.hasPrefix(Self.syphonPrefix) { .syphon }
            else if stream.hasPrefix(TestPattern.prefix) { .builtIn }
            else { .link }
    }

    public var title: String {
        switch self {
        case .sketch: "mokume の作品"
        case .syphon: "Syphon"
        case .link: "専用の受け渡し"
        case .builtIn: "mokumesh に内蔵"
        }
    }
}

/// 出力の窓に出す印の種類。
public enum OutputHandles: Hashable, Sendable {
    /// 台形補正の 4 隅。
    case keystone
    /// モデルに合わせる頂点。
    case calibration
}

/// 絵の大きさ (画素)。
public struct PixelSize: Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}
