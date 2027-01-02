// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshLink
import MokumeshMapping

/// 映像の取り込みと、すべての出力の更新を 1 か所に束ねる (ADR-0003 決定 6・ADR-0005 決定 4)。
///
/// 取り込むのは、出力の載っている表示装置の更新に合わせた 1 回だけで、出力もペインも同じ組を描く
/// (`OutputLoop`)。出力の窓が無い間は、ペインの載っている表示装置に合わせる。
///
/// 映像の一覧は 1 秒ごとに比べ、変わったときだけ `onStreamsChanged` で知らせる
/// (毎フレーム知らせると、操作窓が毎フレーム描き直される)。
@MainActor
final class FrameHub {
    let renderer: Renderer?
    /// 設定が使うモデル。設定が変わるたびに `AppDelegate` がそろえる。
    let models: ModelLibrary
    /// 設定のとおりに、台の重なりをブレンドする重み。設定かモデルが変わるたびに `OutputFeed` がそろえる。
    private(set) var blending: Blending?
    let loop: OutputLoop
    private let intake: FrameIntake?
    private let syphon: SyphonSources?
    /// テスト用の模様の絵。
    private let patterns: TestPatternTextures?
    private lazy var clock = DisplayClock { [loop = self.loop] screen, time in loop.refreshed(screen, at: time) }
    private(set) var receiver: LinkReceiver?
    /// 走っている mokume の作品への接続。
    private let sketches = SketchConnections()
    /// 最後に読んだ目録。
    private var listing = SketchListing()
    /// 繋ぐ作品 (映像の名前 → 作品の `serviceName`)。
    private var sketchTargets: [String: String] = [:]
    /// 受け手を起こせなかったときの訳。
    private(set) var receiverError: String?

    /// 取り込む映像。
    var wanted: Set<String> = [] {
        didSet {
            guard wanted != oldValue else { return }
            intake?.configure { $0.wanted = wanted }
        }
    }
    /// 計測のとき、届いた 1 枚の上端から描いた時刻を読む。
    var isMeasuring = false {
        didSet { intake?.configure { $0.isMeasuring = isMeasuring } }
    }
    /// 映像の一覧が変わった。
    var onStreamsChanged: ([String]) -> Void = { _ in }
    /// 走っている作品の一覧が変わった。
    var onSketchesChanged: (SketchListing) -> Void = { _ in }
    /// 作品との接続の様子。見回りのたびに呼ぶ。
    var onSketchLinks: ([String: SketchReceiver.State]) -> Void = { _ in }
    /// 映像の絵の大きさが変わった (初めて届いた・送り手が大きさを変えた・届かなくなった)。
    var onSizeChanged: (String, PixelSize?) -> Void = { _, _ in }

    private var lastStreams: [String] = []
    private var streamTimer: Timer?
    /// 描く列ごと・ペインごとの、載っている表示装置。
    private var outputScreens: [ObjectIdentifier: UInt32] = [:]
    private var paneScreens: [ObjectIdentifier: UInt32] = [:]
    /// いま見張っている表示装置と、1 秒あたりの更新の回数。
    private var watched: [UInt32: Double]? = [:]

    init(renderer: Renderer?) {
        self.renderer = renderer
        models = ModelLibrary(device: renderer?.device)
        patterns = renderer.map { TestPatternTextures(device: $0.device) }
        syphon = renderer.map { SyphonSources(device: $0.device) }
        let sizeRelay = SizeRelay()
        if let renderer, let syphon {
            let intake = FrameIntake(renderer: renderer, syphon: syphon, sketches: sketches) { changes in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        for (stream, size) in changes { sizeRelay.hub?.onSizeChanged(stream, size) }
                    }
                }
            }
            self.intake = intake
            loop = OutputLoop { intake.pull() }
        } else {
            intake = nil
            loop = OutputLoop { [:] }
        }
        sizeRelay.hub = self
    }

    /// 取り込む側から main へ、大きさの変化を渡す先。
    @MainActor
    private final class SizeRelay {
        weak var hub: FrameHub?
    }

    // MARK: - 受け手

    /// チャンネルで受け始める (既に受けていれば閉じて受け直す)。
    func startReceiver(channel: String) {
        receiver?.close()
        do {
            receiver = try LinkReceiver(channel: channel)
            receiverError = nil
        } catch {
            receiver = nil
            receiverError = "チャンネル \(channel) で受けられない (同じチャンネルの受け手が既に起きている?)"
        }
        intake?.configure { $0.receiver = receiver }
        publishStreams()
    }

    /// 映像の一覧を 1 秒ごとに見る。
    func watchStreams() {
        streamTimer?.invalidate()
        streamTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.publishStreams()
                self?.watchSketches()
            }
        }
        publishStreams()
        watchSketches()
    }

    // MARK: - 走っている作品

    /// 目録を読み直し、止まった接続を確かめる。
    private func watchSketches() {
        let found = SketchListing.read()
        if found != listing {
            listing = found
            onSketchesChanged(found)
        }
        updateSketches()
    }

    /// 作品を繋ぐ先をそろえる。
    func connectSketches(_ targets: [String: String]) {
        guard targets != sketchTargets else { return }
        sketchTargets = targets
        updateSketches()
    }

    private func updateSketches() {
        let entries = Dictionary(listing.entries.map { ($0.serviceName, $0) }) { first, _ in first }
        sketches.connect(sketchTargets.compactMapValues { entries[$0] })
        onSketchLinks(sketches.states)
    }

    // MARK: - 一覧

    /// 映せる映像。専用の受け渡しの映像と、Syphon の送り手 (`syphon:` で始まる)。
    var streams: [String] { (receiver?.streams ?? []).sorted() + (syphon?.streams ?? []) }

    private func publishStreams() {
        let streams = streams
        guard streams != lastStreams else { return }
        lastStreams = streams
        onStreamsChanged(streams)
    }

    // MARK: - 描く場所

    /// 出力の窓の描く列を、載っている表示装置の更新に合わせて描かせる。
    func attach(_ lane: OutputLane, to id: MappingConfig.OutputID, on screen: NSScreen?) {
        guard let screen = Self.displayID(screen) else { return }
        loop.attach(lane, to: id, on: screen)
        outputScreens[ObjectIdentifier(lane)] = screen
        watchScreens()
    }

    func detach(_ lane: OutputLane) {
        loop.detach(lane)
        outputScreens[ObjectIdentifier(lane)] = nil
        watchScreens()
    }

    /// ペインの載っている表示装置を知らせる。
    func placePane(_ pane: MetalCanvasView, on screen: NSScreen?) {
        guard let screen = Self.displayID(screen) else { return }
        paneScreens[ObjectIdentifier(pane)] = screen
        watchScreens()
    }

    func removePane(_ pane: MetalCanvasView) {
        paneScreens[ObjectIdentifier(pane)] = nil
        watchScreens()
    }

    /// 表示装置を繋いだ・外した・解像度や周期を変えた。
    func screensChanged() {
        watched = nil
        watchScreens()
    }

    /// まだ画面に載っていない窓は、主な表示装置に合わせておく。載れば知らせが来る。
    private static func displayID(_ screen: NSScreen?) -> UInt32? {
        (screen ?? NSScreen.main ?? NSScreen.screens.first).flatMap(DisplayMonitor.displayID)
    }

    /// 描く場所の載っている表示装置だけを見張る。
    private func watchScreens() {
        let used = Set((outputScreens.isEmpty ? paneScreens : outputScreens).values)
        var screens: [UInt32: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let id = DisplayMonitor.displayID(of: screen), used.contains(id) { screens[id] = screen }
        }
        let rates = screens.mapValues { screen in
            screen.maximumFramesPerSecond > 0 ? Double(screen.maximumFramesPerSecond) : 60
        }
        guard rates != watched else { return }
        watched = rates
        loop.setScreens(rates)
        clock.watch(screens)
    }

    // MARK: - 絵

    func updateBlending(_ config: MappingConfig) {
        blending = renderer?.blending(for: config, models: models.models)
    }

    /// テスト用の模様の絵。
    func patternFrames(for specs: [String: TestPattern.Spec]) -> [String: SourceFrame] {
        specs.isEmpty ? [:] : patterns?.frames(for: specs) ?? [:]
    }

    /// ペインが描く映像の絵。最後の更新で出力に映したものに、場面が使うテスト用の模様の絵を混ぜる。
    func framesForDrawing(patterns specs: [String: TestPattern.Spec]) -> [String: SourceFrame] {
        loop.frames.merging(patternFrames(for: specs)) { _, pattern in pattern }
    }
}
