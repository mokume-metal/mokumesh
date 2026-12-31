// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshLink
import os

/// 欲しい映像の、最新の 1 枚を取り込む。
///
/// 取り込む (`pull`) のは 1 つの thread からだけで、更新ごとに 1 度だけ呼ぶ (`OutputLoop`)。取り込み方を
/// 変える口は、どの thread から呼んでもよい。欲しい映像はここで 1 つに決める — 出力ごとに違う集合で
/// 取り込むと、Syphon は欲しい映像から外れた送り手を切るので、毎回繋ぎ直すことになる。
final class FrameIntake: @unchecked Sendable {
    struct Settings {
        var receiver: LinkReceiver?
        /// 取り込む映像。
        var wanted: Set<String> = []
        /// 計測のとき、届いた 1 枚の上端から描いた時刻を読む。
        var isMeasuring = false
    }

    private let renderer: Renderer
    private let syphon: SyphonSources
    private let onSizesChanged: @Sendable ([String: PixelSize?]) -> Void
    private let settings = OSAllocatedUnfairLock(uncheckedState: Settings())

    // 触るのは取り込む thread だけ
    private var frames: [String: SourceFrame] = [:]
    private var sizes: [String: PixelSize] = [:]

    /// - Parameter onSizesChanged: 映像の絵の大きさが変わった (初めて届いた・送り手が大きさを変えた・
    ///   届かなくなった)。取り込む thread で呼ぶ。
    init(
        renderer: Renderer, syphon: SyphonSources, onSizesChanged: @escaping @Sendable ([String: PixelSize?]) -> Void
    ) {
        self.renderer = renderer
        self.syphon = syphon
        self.onSizesChanged = onSizesChanged
    }

    func configure(_ body: (inout Settings) -> Void) {
        settings.withLockUnchecked { body(&$0) }
    }

    /// 欲しい映像それぞれの最新の 1 枚を取る。新しい 1 枚が来ていない映像は、前の 1 枚のまま。新しい
    /// 1 枚が来たら、前の 1 枚は手放す (描いている途中のものは、描く側が持ち続けている)。
    func pull() -> [String: SourceFrame] {
        let settings = settings.withLockUnchecked { $0 }
        if let receiver = settings.receiver {
            for stream in settings.wanted where !SyphonSources.isSyphon(stream) {
                guard let frame = receiver.latest(stream: stream), let texture = renderer.texture(for: frame)
                else { continue }
                let source = SourceFrame(link: frame, texture: texture)
                if settings.isMeasuring { source.drawnHostTime = TimeCode.read(frame.surface) }
                frames[stream] = source
            }
            let alive = Set(receiver.streams)
            for stream in frames.keys where !SyphonSources.isSyphon(stream) && !alive.contains(stream) {
                frames[stream] = nil
            }
        }
        for (stream, frame) in syphon.pull(settings.wanted) {
            if settings.isMeasuring, let surface = frame.texture.iosurface {
                frame.drawnHostTime = TimeCode.read(surface, bottomRowFirst: frame.bottomRowFirst)
            }
            frames[stream] = frame
        }
        if frames.keys.contains(where: SyphonSources.isSyphon) {
            let alive = Set(syphon.streams)
            for stream in frames.keys where SyphonSources.isSyphon(stream) && !alive.contains(stream) {
                frames[stream] = nil
            }
        }
        publishSizes()
        return frames
    }

    /// 取り込んだ絵の大きさを比べ、変わったものだけを知らせる。
    private func publishSizes() {
        let next = frames.mapValues { PixelSize(width: Double($0.texture.width), height: Double($0.texture.height)) }
        guard next != sizes else { return }
        var changes: [String: PixelSize?] = [:]
        for stream in Set(next.keys).union(sizes.keys) where next[stream] != sizes[stream] {
            changes.updateValue(next[stream], forKey: stream)
        }
        sizes = next
        onSizesChanged(changes)
    }
}
