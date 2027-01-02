// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// 走っている mokume の作品 1 つ (ADR-0004)。
public struct RunningSketch: Hashable, Sendable, Identifiable {
    /// 起動のたびに変わる、この 1 つを指す名前。
    public var id: String
    public var work: MappingConfig.Work
    /// 作者が付けた題。
    public var title: String
    public var pid: Int32
    /// 絵の大きさ。古い mokume の作品では分からず、繋げない。
    public var size: PixelSize?

    public init(id: String, work: MappingConfig.Work, title: String, pid: Int32, size: PixelSize?) {
        self.id = id
        self.work = work
        self.title = title
        self.pid = pid
        self.size = size
    }

    /// 一覧に見せる名前。題が mokume の既定のままか空なら、作品名。
    public var displayName: String { title.isEmpty || title == "mokume" ? work.sketch : title }

    /// 同じ名前の作品を見分けるための、場所と pid。
    public var detail: String { "\(work.place.label) · pid \(pid)" }
}

extension MappingConfig.Place {
    /// 画面に見せる形。
    public var label: String {
        switch self {
        case .folder(let path): path
        case .bundle(let identifier): identifier
        }
    }
}

/// 映像が指す作品を、走っている作品と照らした結果 (ADR-0004 決定 4)。
public enum SketchMatch: Equatable, Sendable {
    /// 1 つに決まった。繋ぐのはこのときだけ。
    case running(RunningSketch)
    /// 1 つに決まったが、mokume が古くて繋げない。
    case outdated(RunningSketch)
    /// 同じ作品が 2 つ以上走っている。
    case copies([RunningSketch])
    /// 作品名とウィンドウだけが同じ作品がある (フォルダを移した・`.app` に替えた)。
    case candidates([RunningSketch])
    /// 走っていない。
    case missing

    /// 人が選べる作品。
    public var choices: [RunningSketch] {
        switch self {
        case .copies(let sketches), .candidates(let sketches): sketches
        case .running, .outdated, .missing: []
        }
    }

    /// 映像 `stream` が指す作品を探す。
    ///
    /// - Parameters:
    ///   - work: 映像が指す作品。設定に書かれていなければ `nil` で、名前の合う作品を候補として出す。
    ///   - chosen: 同じ作品が 2 つ以上走っているときに、いま繋いでいる (か、人が選んだ) ほう。
    ///   - taken: ほかの映像が指している作品。候補には出さない。
    static func find(
        _ stream: String, work: MappingConfig.Work?, in sketches: [RunningSketch], chosen: String?,
        taken: Set<MappingConfig.Work>
    ) -> SketchMatch {
        let same = sketches.filter { $0.work == work }
        if let found = same.count == 1 ? same[0] : same.first(where: { $0.id == chosen }) {
            return found.size == nil ? .outdated(found) : .running(found)
        }
        guard same.isEmpty else { return .copies(same) }
        guard let name = work.map({ ($0.sketch, $0.window) }) ?? MappingConfig.nameParts(ofWorkStream: stream)
        else { return .missing }
        let candidates = sketches.filter { ($0.work.sketch, $0.work.window) == name && !taken.contains($0.work) }
        return candidates.isEmpty ? .missing : .candidates(candidates)
    }
}

/// 作品との接続の様子。
public enum SketchLinkState: Equatable, Sendable {
    case connecting
    case connected
    /// 受けられない。人に見せる訳。
    case failed(String)
}

extension EditorSession {
    // MARK: - 外から知らされること

    /// 走っている作品の一覧。
    ///
    /// - Parameter unsupported: 知らない形式で名乗っている作品の数。
    public func setSketches(_ sketches: [RunningSketch], unsupported: Int = 0) {
        if unsupported != unsupportedSketchCount { unsupportedSketchCount = unsupported }
        guard sketches != self.sketches else { return }
        // 同じ作品がもう 1 つ起きても、いま繋いでいるほうを保つ
        chosenSketches.merge(sketchTargets) { _, connected in connected }
        self.sketches = sketches
        syncSketches()
    }

    public func setSketchLinks(_ links: [String: SketchLinkState]) {
        if links != sketchLinks { sketchLinks = links }
    }

    // MARK: - 照らし合わせ

    /// 映像の名前と作品の対応をそろえ、照らし直す。作品の一覧か設定が変わるたびに呼ぶ。
    func syncSketches() {
        let config = document.config
        // 設定に無い作品にも、選んで貼れるよう名前を振る。振った名前は、作品が起動し直しても変えない
        for sketch in sketches where config.stream(of: sketch.work) == nil {
            let others = workStreams.filter { $0.key != sketch.work }.map(\.value)
            let taken = Set(config.streamsInUse + config.sources.map(\.stream) + others)
            if let stream = workStreams[sketch.work], !taken.contains(stream) { continue }
            workStreams[sketch.work] = MappingConfig.workStream(
                sketch: sketch.work.sketch, window: sketch.work.window, avoiding: taken)
        }

        var works = Dictionary(sketches.map { (stream(of: $0.work), $0.work) }) { first, _ in first }
        for stream in config.streamsInUse where MappingConfig.isWorkStream(stream) {
            if let work = config.work(of: stream) { works[stream] = work }
        }
        let streams = Set(works.keys).union(config.streamsInUse.filter(MappingConfig.isWorkStream))
        var matches: [String: SketchMatch] = [:]
        for stream in streams {
            let taken = Set(config.streamsInUse.filter { $0 != stream }.compactMap { config.work(of: $0) })
            matches[stream] = SketchMatch.find(
                stream, work: works[stream], in: sketches, chosen: chosenSketches[stream], taken: taken)
        }
        guard matches != sketchMatches else { return }
        sketchMatches = matches
        for (stream, match) in matches where streamSizes[stream] == nil { setStreamSize(match.listedSize, for: stream) }
    }

    /// 作品を指す映像の名前。
    private func stream(of work: MappingConfig.Work) -> String {
        document.config.stream(of: work) ?? workStreams[work]
            ?? MappingConfig.workStream(sketch: work.sketch, window: work.window)
    }

    /// 面が使い始めた作品を、設定に書き足す。
    ///
    /// どの操作で面に貼っても抜けないよう、設定を変える口 (`EditorDocument.perform`) が必ず通す。
    func recordWorks(in config: inout MappingConfig) {
        for stream in config.streamsInUse where config.work(of: stream) == nil {
            // 変える前から設定にある名前は、人が選ぶまでどの作品とも決めない
            guard let work = workStreams.first(where: { $0.value == stream })?.key else { continue }
            config.setWork(work, of: stream)
        }
    }

    // MARK: - 繋ぐ先

    /// 繋ぐ作品 (映像の名前 → `RunningSketch.id`)。面が使う映像 (見せていない面も) と、入力のペインが見せる
    /// 映像だけ。一覧に並べただけでは繋がない (ADR-0004 決定 5)。
    public var sketchTargets: [String: String] {
        var targets: [String: String] = [:]
        for stream in document.config.streamsInUse + [inputStream] {
            if case .running(let sketch) = sketchMatches[stream] { targets[stream] = sketch.id }
        }
        return targets
    }

    /// 候補から作品を選ぶ。場所の違う作品を選ぶと、その映像を使う面がすべて替わる。
    public func chooseSketch(_ id: String, for stream: String) {
        guard let sketch = sketchMatches[stream]?.choices.first(where: { $0.id == id }) else { return }
        if case .copies = sketchMatches[stream] {
            // どちらを映すかは、起動し直せば意味を失うので設定に残さない
            chosenSketches[stream] = id
            syncSketches()
            return
        }
        var result = stream
        document.perform("作品を選び直す") { result = $0.redirect(stream, to: sketch.work) }
        if result != stream, selection.single == .input(stream) { selection.select(.input(result)) }
    }

    // MARK: - 見せ方

    /// 画面に出す映像の名前。
    public func title(ofStream stream: String) -> String {
        guard MappingConfig.isWorkStream(stream) else { return TestPattern.title(ofStream: stream) }
        switch sketchMatches[stream] {
        case .running(let sketch), .outdated(let sketch): return sketch.displayName
        case .copies(let sketches): return sketches[0].displayName
        case .candidates, .missing, nil:
            let config = document.config
            return config.work(of: stream)?.sketch ?? MappingConfig.nameParts(ofWorkStream: stream)?.sketch ?? stream
        }
    }

    /// 映像が指す作品が、いくつ走っているか。
    public func copyCount(ofStream stream: String) -> Int {
        switch sketchMatches[stream] {
        case .copies(let copies): copies.count
        case .running(let sketch), .outdated(let sketch): sketches.count { $0.work == sketch.work }
        case .candidates, .missing, nil: 0
        }
    }

    /// 同じ名前の映像を見分けるための添え書き。並んでいなければ `nil`。
    public func detail(ofStream stream: String) -> String? {
        guard let match = sketchMatches[stream] else { return nil }
        let name = title(ofStream: stream)
        guard sketchMatches.keys.contains(where: { $0 != stream && title(ofStream: $0) == name }) else { return nil }
        switch match {
        case .running(let sketch), .outdated(let sketch): return sketch.detail
        case .copies(let copies): return copies[0].work.place.label
        case .candidates, .missing: return document.config.work(of: stream)?.place.label
        }
    }

    /// 映像が届かない訳。届いている・繋いでいる途中・作品でない映像なら `nil`。
    public func problem(ofStream stream: String) -> String? {
        switch sketchMatches[stream] {
        case .running:
            if case .failed(let reason) = sketchLinks[stream] { reason } else { nil }
        case .outdated: "作品の mokume が古くて受けられません。作品を mokume v0.47.0 以降に上げてください"
        case .copies(let sketches): "同じ作品が \(sketches.count) つ走っています。映すほうを選んでください"
        case .candidates: "同じ名前の作品が、設定と違う場所で走っています。映すなら選んでください"
        case .missing: "作品が走っていません"
        case nil: nil
        }
    }

    /// 面が使う作品のうち届かないものの、訳と候補。操作窓を出さない本番で、端末に 1 行ずつ出す。
    public var sketchProblems: [String] {
        document.config.streamsInUse.compactMap { stream in
            guard let problem = problem(ofStream: stream) else { return nil }
            let choices = (sketchMatches[stream]?.choices ?? []).map(\.detail)
            return "\(stream): \(problem)" + (choices.isEmpty ? "" : " (\(choices.joined(separator: "、")))")
        }
    }
}

extension SketchMatch {
    /// 繋ぐ前から分かっている、絵の大きさ。
    var listedSize: PixelSize? {
        if case .running(let sketch) = self { sketch.size } else { nil }
    }
}
