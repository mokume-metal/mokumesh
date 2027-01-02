// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshLink
import MokumeshMapping

// 受け渡しの側の型を、編集の側の型へ写す。MokumeshEditor は受け渡しを知らない。

extension EditorSession {
    func setSketches(_ listing: SketchListing) {
        setSketches(listing.entries.map(RunningSketch.init), unsupported: listing.unsupportedCount)
    }
}

extension RunningSketch {
    init(_ entry: SketchEntry) {
        self.init(
            id: entry.serviceName,
            work: .init(sketch: entry.sketch, window: entry.window, place: .init(identity: entry.identity)),
            title: entry.title, pid: entry.pid,
            size: entry.size.map { PixelSize(width: Double($0.width), height: Double($0.height)) })
    }
}

extension SketchLinkState {
    init(_ state: SketchReceiver.State) {
        switch state {
        case .connecting: self = .connecting
        case .connected: self = .connected
        case .stopped(let stop): self = .failed(stop.reason)
        }
    }
}

extension SketchReceiver.Stop {
    /// 人に見せる訳。
    var reason: String {
        switch self {
        case .gone: "作品との接続が切れました"
        case .noAnswer: "作品が答えません。しばらくして繋ぎ直します"
        case .refused(.receiverLimit): "作品の受け手が、上限の 4 つに達しています。ほかの受け手を閉じると繋がります"
        case .refused(.surfaceSize): "作品の絵の大きさが変わり続けています。しばらくして繋ぎ直します"
        case .refused(.version): "作品の mokume の受け渡しの版が、この mokumesh と合いません"
        case .refused(let refusal): "作品に断られました (\(refusal))"
        case .unsupportedPicture: "作品の絵の色空間か不透明度の扱いに、この mokumesh は対応していません"
        case .noResources: "絵を受ける面を用意できません"
        case .closed: "接続を閉じました"
        }
    }
}
