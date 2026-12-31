// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import QuartzCore
import os

/// 出力 1 つに映すもの。main thread が作り、描く側は読むだけ。
struct OutputScene: Sendable {
    var regions: [MappingConfig.Region]
    var layers: [MappingConfig.Layer]
    /// 層が使うテスト用の模様の絵。届いた映像に混ぜる。
    var patterns: [String: SourceFrame] = [:]
    /// 面が使うモデル。面に書かれた場所で引く。
    var models: [String: RenderModel] = [:]
    /// ほかの台と重なる所の重み。無ければ、そのままの明るさで映す。
    var blending: Blending?
    /// 映像を遅らせるフレームの数。1 フレームは、出力の載っている表示装置の更新 1 回。
    var delay = 0

    /// 層が使う、届いた映像の名前。
    var streams: Set<String> { Set(layers.compactMap { $0.surface?.stream }).subtracting(patterns.keys) }
}

/// 1 回の更新のうち、出力 1 つに渡す分。
struct OutputUpdate: Sendable {
    /// 更新の番号。同じ番号なら、遅らせていない出力の `frames` はどれも同じ組である。
    let number: Int
    let scene: OutputScene
    /// 映像の名前ごとの、この更新で映す 1 枚。遅らせる出力では、その分だけ前の更新で映していたもの。
    let frames: [String: SourceFrame]
}

/// 出力 1 つを描く列。描く先が空くのを待つので、出力ごとに分ける。待っている出力があっても、
/// 他の出力と、更新を配る側は止まらない。
///
/// 待っている間に来た更新は、最新の 1 つだけを残す。描く先が空いてから更新を取り出すので、待ちが
/// 長引いても古い絵を持ち続けない (専用の受け渡しの面は、映像 1 つにつき 3 枚しか無い)。
final class OutputLane: @unchecked Sendable {
    /// 描く先を 1 枚用意し、そこへ描く処理を返す。用意できるまで待ってよい。用意できなければ `nil`。
    typealias Prepare = @Sendable () -> ((OutputUpdate) -> Void)?

    private struct State {
        var isActive = false
        var isRunning = false
        var waiting: OutputUpdate?
    }

    private let queue: DispatchQueue
    private let prepare: Prepare
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(label: String, prepare: @escaping Prepare) {
        queue = DispatchQueue(label: "mokumesh.output.\(label)", qos: .userInteractive)
        self.prepare = prepare
    }

    /// `layer` に描く列。
    convenience init(
        label: String, layer: CAMetalLayer, renderer: Renderer,
        presented: (@Sendable (_ presentedTime: Double, _ frames: [SourceFrame]) -> Void)?
    ) {
        // CAMetalLayer の nextDrawable は main thread の外から呼んでよい
        nonisolated(unsafe) let layer = layer
        self.init(label: label) {
            guard let drawable = layer.nextDrawable() else { return nil }
            return { update in
                renderer.draw(
                    regions: update.scene.regions, layers: update.scene.layers,
                    frames: update.frames.merging(update.scene.patterns) { _, pattern in pattern },
                    models: update.scene.models, blending: update.scene.blending, into: drawable,
                    presented: presented)
            }
        }
    }

    /// 描くか。見えていない窓では drawable が返って来ないので、描かせない。
    func setActive(_ isActive: Bool) {
        // 絵の手放し (送り手への返事を伴う) を錠の外で行うため、外したものを受け取っておく
        _ = state.withLockUnchecked { state -> OutputUpdate? in
            state.isActive = isActive
            guard !isActive else { return nil }
            defer { state.waiting = nil }
            return state.waiting
        }
    }

    /// 更新を渡す。描くのを待たない。
    func submit(_ update: OutputUpdate) {
        let (starts, _) = state.withLockUnchecked { state -> (Bool, OutputUpdate?) in
            guard state.isActive else { return (false, nil) }
            let replaced = state.waiting
            state.waiting = update
            defer { state.isRunning = true }
            return (!state.isRunning, replaced)
        }
        if starts { queue.async { self.run() } }
    }

    private func run() {
        while goesOn() {
            autoreleasepool {
                let draw = prepare()
                let update = state.withLockUnchecked { state in
                    defer { state.waiting = nil }
                    return state.waiting
                }
                if let draw, let update { draw(update) }
            }
        }
    }

    private func goesOn() -> Bool {
        state.withLockUnchecked { state in
            state.isRunning = state.waiting != nil
            return state.isRunning
        }
    }
}

/// 1 回の更新で映像を 1 度だけ取り込み、すべての出力へ同じ組を配る (ADR-0005 決定 4)。遅らせる出力には、
/// その分だけ前の更新の組を配る。
///
/// 表示装置の更新の知らせ (`refreshed`) は 1 つの thread から呼ぶ。映すもの・出力・表示装置を変える
/// 口は、どの thread から呼んでもよい。
final class OutputLoop: @unchecked Sendable {
    private struct Output {
        let lane: OutputLane
        var screen: UInt32
    }

    private struct State {
        var pacing = UpdatePacing()
        var scenes: [MappingConfig.OutputID: OutputScene] = [:]
        var outputs: [MappingConfig.OutputID: Output] = [:]
        var frames: [String: SourceFrame] = [:]
    }

    private let pull: @Sendable () -> [String: SourceFrame]
    private let makeCopier: @Sendable () -> FrameHistory.Copier
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// 遅らせる出力が使う映像の、これまでの絵。遅らせる出力が無い間は持たない。触るのは更新の知らせの thread だけ。
    private var history: FrameHistory?

    /// - Parameters:
    ///   - makeCopier: 遅らせる出力のために、絵を写すものを作る。遅らせる出力が無くなれば手放す。
    ///   - pull: 映像ごとの、いま映す 1 枚を取り込む。更新ごとに 1 度だけ呼ぶ。
    init(
        makeCopier: @escaping @Sendable () -> FrameHistory.Copier,
        pull: @escaping @Sendable () -> [String: SourceFrame]
    ) {
        self.makeCopier = makeCopier
        self.pull = pull
    }

    /// 最後の更新で映した映像。
    var frames: [String: SourceFrame] { state.withLockUnchecked { $0.frames } }

    func setScreens(_ rates: [UInt32: Double]) {
        state.withLockUnchecked { $0.pacing.setScreens(rates) }
    }

    /// 出力ごとに映すものを、まとめて差し替える。1 回の更新では、すべての出力が同じ版を使う。
    func setScenes(_ scenes: [MappingConfig.OutputID: OutputScene]) {
        state.withLockUnchecked { $0.scenes = scenes }
    }

    /// 出力を足す。もうある出力なら、描く列と表示装置を差し替える。
    func attach(_ lane: OutputLane, to id: MappingConfig.OutputID, on screen: UInt32) {
        state.withLockUnchecked { $0.outputs[id] = Output(lane: lane, screen: screen) }
    }

    func detach(_ lane: OutputLane) {
        state.withLockUnchecked { state in
            state.outputs = state.outputs.filter { $0.value.lane !== lane }
        }
    }

    /// 表示装置が更新した。
    func refreshed(_ screen: UInt32, at time: Double) {
        guard let (number, screens, intervals) = state.withLockUnchecked({ $0.pacing.refreshed(screen, at: time) })
        else { return }
        let frames = pull()
        let (due, delayed, _) = state.withLockUnchecked { state -> ([Due], Delayed, [String: SourceFrame]) in
            // 前の組は錠の外で手放す
            let previous = state.frames
            state.frames = frames
            var due: [Due] = []
            var delayed = Delayed()
            for (id, output) in state.outputs {
                guard let scene = state.scenes[id] else { continue }
                let lag = scene.delay * (intervals[output.screen] ?? 1)
                if lag > 0 {
                    delayed.streams.formUnion(scene.streams)
                    delayed.lag = max(delayed.lag, lag)
                }
                if screens.contains(output.screen) { due.append(Due(lane: output.lane, scene: scene, lag: lag)) }
            }
            return (due, delayed, previous)
        }
        for output in due {
            var shown = frames
            if output.lag > 0, let history { shown = history.frames(at: number - output.lag, latest: frames) }
            output.lane.submit(OutputUpdate(number: number, scene: output.scene, frames: shown))
        }

        // 写すのは配った後にする。どの出力も、この更新の写しは使わない
        guard delayed.lag > 0 else {
            history = nil
            return
        }
        if history == nil { history = FrameHistory(copier: makeCopier()) }
        history?.record(frames, of: delayed.streams, at: number, lag: delayed.lag)
    }

    /// この更新で描く出力。
    private struct Due {
        let lane: OutputLane
        let scene: OutputScene
        /// 何回前の更新の映像を映すか。
        let lag: Int
    }

    /// 遅らせる出力の全部が使う映像と、いちばん長い遅れ (更新の回数)。
    private struct Delayed {
        var streams: Set<String> = []
        var lag = 0
    }
}
