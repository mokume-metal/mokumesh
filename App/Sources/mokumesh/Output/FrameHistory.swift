// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 映像ごとの、これまでの更新で映していた絵。遅らせる出力が、更新の番号で引く。
///
/// 元の絵は持ち続けず、写しを持つ。専用の受け渡しの面は映像 1 つにつき 3 枚しか無いので、持ち続けると送り手が
/// 次の絵を書けなくなる。Syphon の面は、送り手が次の絵で上書きする。
struct FrameHistory {
    /// 映像の名前ごとの絵を写す。写せなかったものは返さない。
    typealias Copier = ([String: SourceFrame]) -> [String: SourceFrame]

    /// `number` の更新から映していた絵。
    private struct Entry {
        let number: Int
        /// 写し。映像が届いていなかったなら `nil`。
        let copy: SourceFrame?
        weak var original: SourceFrame?
    }

    private let copier: Copier
    /// 映像ごとに、絵が替わった更新だけを番号の順に並べる。
    private var entries: [String: [Entry]] = [:]

    init(copier: @escaping Copier) {
        self.copier = copier
    }

    /// `number` の更新で映していた絵。
    ///
    /// 覚え始めたばかりで、その更新まで遡れない映像は、覚えているうちでいちばん古い絵にする。まだ 1 枚も
    /// 覚えていない映像は `latest` のまま。
    func frames(at number: Int, latest: [String: SourceFrame]) -> [String: SourceFrame] {
        var frames = latest
        for (stream, entries) in entries {
            guard let entry = entries.last(where: { $0.number <= number }) ?? entries.first else { continue }
            frames[stream] = entry.copy
        }
        return frames
    }

    /// `number` の更新で映した絵を覚える。
    ///
    /// - Parameters:
    ///   - streams: 覚える映像。ほかの映像は忘れる。
    ///   - lag: 次の更新から遡る回数の上限。これより古い絵は忘れる。
    mutating func record(_ frames: [String: SourceFrame], of streams: Set<String>, at number: Int, lag: Int) {
        entries = entries.filter { streams.contains($0.key) }
        let changed = streams.filter { stream in
            guard let last = entries[stream]?.last else { return true }
            guard let frame = frames[stream] else { return last.copy != nil }
            return last.original !== frame
        }
        let copies = copier(frames.filter { changed.contains($0.key) })
        for stream in changed {
            // 写せなかった絵は飛ばし、前の絵を映し続ける
            if frames[stream] != nil, copies[stream] == nil { continue }
            entries[stream, default: []].append(
                Entry(number: number, copy: copies[stream], original: frames[stream]))
        }
        let oldest = number + 1 - lag
        for stream in entries.keys {
            // 次の絵が `oldest` までに替わっていれば、もう映さない
            while let next = entries[stream]?.dropFirst().first, next.number <= oldest {
                entries[stream]?.removeFirst()
            }
        }
    }
}
