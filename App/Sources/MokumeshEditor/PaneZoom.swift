// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// ペインの拡大。`Viewport` に渡すと、絵も目印も当たり判定も同じだけ拡大される。保存しない (編集の状態)。
public struct PaneZoom: Equatable, Sendable {
    /// 倍率の範囲。1 は、モデルの全体をペインに収めた大きさ。
    public static let range = 1.0...32.0
    /// メニューで 1 度に変える倍率。
    public static let step = 1.5

    /// 倍率。`range` に収める。
    public let scale: Double
    /// ペインの中央に見せるモデルの点。`nil` ならモデルの中央。
    public let center: Point?

    public init(scale: Double = 1, center: Point? = nil) {
        self.scale = scale.isFinite ? min(max(scale, Self.range.lowerBound), Self.range.upperBound) : 1
        self.center = center
    }

    /// ペインの中央を動かさずに倍率を変える。
    public func scaled(by factor: Double) -> PaneZoom {
        PaneZoom(scale: scale * factor, center: center)
    }

    /// 全体を収めた大きさか。
    public var isWhole: Bool { scale == Self.range.lowerBound }
}

extension Viewport {
    /// ペインの点 `viewPoint` の下にあるモデルの点を動かさずに、倍率を変えた拡大。
    public func zoomed(by factor: Double, at viewPoint: Point) -> PaneZoom {
        guard let anchor = toModel(viewPoint) else { return zoom }
        var next = self
        next.zoom = zoom.scaled(by: factor)
        guard next.scale > 0 else { return zoom }
        return next.centered(
            at: Point(
                x: anchor.x - (viewPoint.x - viewWidth / 2) / next.scale,
                y: anchor.y - (viewPoint.y - viewHeight / 2) / next.scale))
    }

    /// 中身をペインの中で `delta` (point) だけ動かした拡大。
    public func panned(by delta: Point) -> PaneZoom {
        guard scale > 0 else { return zoom }
        let center = center
        return centered(at: Point(x: center.x - delta.x / scale, y: center.y - delta.y / scale))
    }

    /// いまの倍率のまま、中央を `point` へ寄せた拡大。見える範囲に収めて返すので、行き過ぎた分は溜まらない。
    private func centered(at point: Point) -> PaneZoom {
        var next = self
        next.zoom = PaneZoom(scale: zoom.scale, center: point)
        return PaneZoom(scale: zoom.scale, center: next.center)
    }
}
