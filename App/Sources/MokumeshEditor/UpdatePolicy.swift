// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// アプリの更新を、いま確かめてよいかの決まり (#85)。
///
/// 更新は、同じ `.app` から起動した全部のプロセスへ終了を送る。だから、ほかに mokumesh が
/// 動いている間 (`--config` の本番など) は、人が選んだ確認も断る。
public struct UpdatePolicy: Equatable, Sendable {
    /// 出力のどれかを全画面で映している。
    public var isProjecting: Bool
    /// このプロセスのほかに mokumesh が動いている。
    public var hasOtherInstances: Bool

    public init(isProjecting: Bool, hasOtherInstances: Bool) {
        self.isProjecting = isProjecting
        self.hasOtherInstances = hasOtherInstances
    }

    /// 確かめない訳。
    public enum Refusal: Equatable, Sendable {
        case projecting
        case otherInstances
    }

    /// 確かめてよければ `nil`。
    ///
    /// - Parameter isUserInitiated: 人がメニューから選んだ。映していることは本人が知っているので、
    ///   全画面の間でも断らない。
    public func refusal(isUserInitiated: Bool) -> Refusal? {
        if hasOtherInstances { return .otherInstances }
        return isProjecting && !isUserInitiated ? .projecting : nil
    }
}
