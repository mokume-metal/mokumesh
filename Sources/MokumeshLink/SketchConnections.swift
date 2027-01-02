// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 映像の名前ごとに、走っている作品への接続を持つ (ADR-0004 決定 2)。
///
/// 1 つの作品を複数の映像が指しても、接続は 1 本にする。どの映像をどの作品へ繋ぐかは呼ぶ側が決め、
/// `connect` で渡す。どの口も、どの thread から呼んでもよい。
public final class SketchConnections: Sendable {
    private struct Connection {
        let receiver: SketchReceiver
        /// 止まっているのに気付いた時刻。
        var stoppedAt: DispatchTime?
    }

    private struct State {
        /// 映像 → 作品の `serviceName`。
        var services: [String: String] = [:]
        /// 作品の `serviceName` → 接続。
        var connections: [String: Connection] = [:]
    }

    private let directory: URL
    private let timing: SketchReceiver.Timing
    private let retryInterval: Double
    private let state = Locked(State())

    /// - Parameter directory: 目録の置き場。
    public convenience init(directory: URL = SketchListing.defaultDirectory) {
        self.init(directory: directory, timing: .init(), retryInterval: 5)
    }

    /// - Parameter retryInterval: 止まった接続を作り直すまでの間 (秒)。
    init(directory: URL, timing: SketchReceiver.Timing, retryInterval: Double) {
        self.directory = directory
        self.timing = timing
        self.retryInterval = retryInterval
    }

    deinit { connect([:]) }

    /// 繋ぐ先をそろえる。同じ作品への接続は保ち、外れたものは閉じ、足りないものは繋ぐ。
    ///
    /// 直る見込みのある訳で止まった接続は、しばらく置いて作り直す。映しっぱなしの本番で、作品が一時
    /// 答えられなかっただけなら、人の操作なしに戻る。見回りのたびに呼ぶ。
    ///
    /// - Parameter targets: 映像の名前ごとの作品。大きさの無い作品は繋げないので、無いものとして扱う。
    public func connect(_ targets: [String: SketchEntry]) {
        let targets = targets.filter { $0.value.size != nil }
        let entries = Dictionary(targets.values.map { ($0.serviceName, $0) }) { first, _ in first }
        // 閉じる (手放す) のは錠の外で行う
        let closed = state.withLock { state -> [SketchReceiver] in
            var closed: [SketchReceiver] = []
            state.services = targets.mapValues(\.serviceName)
            for (service, connection) in state.connections {
                guard entries[service] != nil else {
                    closed.append(connection.receiver)
                    state.connections[service] = nil
                    continue
                }
                guard case .stopped(let stop) = connection.receiver.state, Self.isWorthRetrying(stop) else { continue }
                let stoppedAt = connection.stoppedAt ?? .now()
                if stoppedAt + retryInterval <= .now() {
                    closed.append(connection.receiver)
                    state.connections[service] = nil
                } else {
                    state.connections[service]?.stoppedAt = stoppedAt
                }
            }
            for (service, entry) in entries where state.connections[service] == nil {
                guard let size = entry.size else { continue }
                state.connections[service] = Connection(
                    receiver: SketchReceiver(
                        serviceName: service, size: size, name: "mokumesh", directory: directory, timing: timing))
            }
            return closed
        }
        for receiver in closed { receiver.close() }
    }

    private static func isWorthRetrying(_ stop: SketchReceiver.Stop) -> Bool {
        switch stop {
        case .gone, .noAnswer, .noResources, .refused(.receiverLimit), .refused(.surfaceSize): true
        case .refused, .unsupportedPicture, .closed: false
        }
    }

    /// 映像ごとの接続の様子。繋ぐ先の無い映像は入らない。
    public var states: [String: SketchReceiver.State] {
        let (services, connections) = state.withLock { ($0.services, $0.connections) }
        return services.compactMapValues { connections[$0]?.receiver.state }
    }

    /// 映像ごとの、まだ取っていない最新の 1 枚を取る。新しい 1 枚が来ていない映像は入らない。同じ作品を
    /// 指す映像には、同じ 1 枚を渡す。
    public func pull() -> [String: SketchFrame] {
        let (services, connections) = state.withLock { ($0.services, $0.connections) }
        let frames = connections.compactMapValues { $0.receiver.latest() }
        return services.compactMapValues { frames[$0] }
    }

    /// 映像ごとの、数えたもの。検査と計測のためにある。
    public var counters: [String: SketchReceiver.Counters] {
        let (services, connections) = state.withLock { ($0.services, $0.connections) }
        return services.compactMapValues { connections[$0]?.receiver.counters }
    }
}
