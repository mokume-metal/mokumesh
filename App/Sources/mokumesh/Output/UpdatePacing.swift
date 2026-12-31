// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 表示装置の更新のうち、どれで映像を取り込み、どの表示装置に映すかを決める (ADR-0005 決定 4)。
///
/// 1 回の更新は、いちばん速い表示装置が更新するたびに起こす。遅い表示装置へは、周期の比だけ間を空けて
/// 映す。間の空け方は更新の番号だけで決めるので、同じ速さの表示装置どうしは同じ更新を映す。
///
/// 公称の周期が同じでも、実際の周期はわずかに違う。表示装置が更新した回数より多くは映さないので、
/// 出し切れない絵が溜まって遅れ続けることはない。
struct UpdatePacing {
    private struct Screen {
        var rate: Double
        var lastRefresh = -Double.infinity
        /// 映してよい残りの回数。更新で 1 増え、映すと 1 減る。
        ///
        /// 上限を 2 にするのは、ほぼ同時に更新する 2 台で、知らせの来る順が入れ替わっても飛ばさないため。
        var credit = Screen.maximumCredit
        static let maximumCredit = 2
    }

    /// 更新の知らせがこの秒数来ない表示装置は、止まったと見なす。
    private static let silence = 0.25

    private var screens: [UInt32: Screen] = [:]
    private var number = 0

    /// 見張る表示装置と、1 秒あたりの更新の回数。
    mutating func setScreens(_ rates: [UInt32: Double]) {
        screens = rates.reduce(into: [:]) { result, item in
            if let screen = screens[item.key], screen.rate == item.value {
                result[item.key] = screen
            } else {
                result[item.key] = Screen(rate: max(item.value, 1))
            }
        }
    }

    /// 表示装置が更新した。
    ///
    /// - Returns: 取り込んで映すなら、更新の番号と、映す表示装置と、表示装置ごとの間隔 (何回の更新に 1 回
    ///   映すか)。取り込まないなら `nil`。
    mutating func refreshed(
        _ id: UInt32, at time: Double
    ) -> (number: Int, screens: Set<UInt32>, intervals: [UInt32: Int])? {
        guard var refreshed = screens[id] else { return nil }
        refreshed.lastRefresh = time
        refreshed.credit = min(refreshed.credit + 1, Screen.maximumCredit)
        screens[id] = refreshed

        // 動いているうちでいちばん速いもの。同じ速さなら識別子の小さいもの
        let leads = !screens.contains { other, screen in
            time - screen.lastRefresh < Self.silence
                && (screen.rate > refreshed.rate || (screen.rate == refreshed.rate && other < id))
        }
        guard leads else { return nil }

        number += 1
        var due: Set<UInt32> = []
        // 59.94 と 60 のような公称の端数は、整数の比と見なす
        let intervals = screens.mapValues { max(Int(refreshed.rate / $0.rate + 0.1), 1) }
        for (other, screen) in screens where screen.credit > 0 {
            guard let interval = intervals[other], number % interval == 0 else { continue }
            screens[other]?.credit -= 1
            due.insert(other)
        }
        return (number, due, intervals)
    }
}
