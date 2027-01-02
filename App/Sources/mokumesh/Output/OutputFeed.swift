// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import Observation

/// `update` を呼び、その中で読んだ編集の状態が変わるたびに、もう一度呼ぶ。
///
/// 続けて変わったものは 1 回にまとまる。何も読まずに戻れば、そこで終わる。
@MainActor
func followChanges(_ update: @escaping @MainActor () -> Void) {
    withObservationTracking {
        update()
    } onChange: {
        // 変わる直前に呼ばれるので、変わった後に読み直す
        Task { @MainActor in followChanges(update) }
    }
}

/// 編集の状態から、出力ごとに映すものと、取り込む映像を求めて描く側へ渡す。
///
/// 描く側は main thread を待たずに、最後に渡されたものを映し続ける。
@MainActor
final class OutputFeed {
    private let session: EditorSession
    private let hub: FrameHub

    init(session: EditorSession, hub: FrameHub) {
        self.session = session
        self.hub = hub
        followChanges { [weak self] in self?.publish() }
    }

    private func publish() {
        var scenes: [MappingConfig.OutputID: OutputScene] = [:]
        let config = session.document.config
        hub.updateBlending(config)
        for output in config.outputs {
            let content = session.content(for: output)
            scenes[output.id] = OutputScene(
                regions: output.regions, layers: content.layers, patterns: hub.patternFrames(for: content.patterns),
                models: hub.models.models, blending: content.isBlended ? hub.blending : nil)
        }
        hub.wanted = session.wantedStreams
        hub.connectSketches(session.sketchTargets)
        hub.loop.setScenes(scenes)
    }
}
