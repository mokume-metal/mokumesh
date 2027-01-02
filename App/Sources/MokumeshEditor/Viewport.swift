// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// ペインが見るモデルの空間と、ペインの点の往復 (ADR-0003 決定 5)。
///
/// モデルの空間はペインごとに違う (ステージの画素・映像の 0〜1・領域の 0〜1)。どれも
/// 左上が原点で y が下向きなので、ペイン (SwiftUI の座標・左上原点) とは拡大と平行移動だけで
/// 写し合う。縦横比を保ってペインに収め (aspect-fit)、余白を残す。
///
/// Metal に描く範囲 (`modelFrame`) と、上に重ねる目印、クリックの当たり判定が、同じこの値を通る。
public struct Viewport: Equatable, Sendable {
    /// 見せるモデルの範囲。
    public var model: MappingConfig.Rect
    /// ペインの大きさ (point)。
    public var viewWidth: Double
    public var viewHeight: Double
    /// 周りに残す余白 (point)。
    public var inset: Double
    /// 全体を収めた大きさからの拡大。
    public var zoom: PaneZoom

    public init(
        model: MappingConfig.Rect, viewWidth: Double, viewHeight: Double, inset: Double = 0, zoom: PaneZoom = .init()
    ) {
        self.model = model
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
        self.inset = inset
        self.zoom = zoom
    }

    /// モデルの 1 単位が何 point か。描けない大きさなら 0。
    public var scale: Double { fittingScale * zoom.scale }

    /// 全体を収めたときの `scale`。
    private var fittingScale: Double {
        guard model.width > 0, model.height > 0 else { return 0 }
        let available = (width: viewWidth - 2 * inset, height: viewHeight - 2 * inset)
        guard available.width > 0, available.height > 0 else { return 0 }
        return min(available.width / model.width, available.height / model.height)
    }

    /// ペインの中央に見せるモデルの点。見える範囲は、全体を収めたときに見える範囲から出さない
    /// (縮めていけば必ず全体を収めた見え方に戻り、何も無い所へ迷い込まない)。
    public var center: Point {
        let middle = Point(x: model.x + model.width / 2, y: model.y + model.height / 2)
        guard !zoom.isWhole, let center = zoom.center, fittingScale > 0 else { return middle }
        let slack = 1 - 1 / zoom.scale
        let reach = (x: viewWidth / fittingScale / 2 * slack, y: viewHeight / fittingScale / 2 * slack)
        return Point(
            x: min(max(center.x, middle.x - reach.x), middle.x + reach.x),
            y: min(max(center.y, middle.y - reach.y), middle.y + reach.y))
    }

    /// モデルの範囲を写した矩形 (ペインの point)。拡大していなければペインに収まり、拡大すればはみ出す。
    public var modelFrame: MappingConfig.Rect {
        let width = model.width * scale, height = model.height * scale
        let whole = MappingConfig.Rect(
            x: (viewWidth - width) / 2, y: (viewHeight - height) / 2, width: width, height: height)
        guard !zoom.isWhole else { return whole }
        let center = center
        return .init(
            x: viewWidth / 2 - (center.x - model.x) * scale, y: viewHeight / 2 - (center.y - model.y) * scale,
            width: width, height: height)
    }

    public func toView(_ point: Point) -> Point {
        let frame = modelFrame
        return Point(x: frame.x + (point.x - model.x) * scale, y: frame.y + (point.y - model.y) * scale)
    }

    /// ペインの点をモデルへ。描けない大きさなら `nil`。
    public func toModel(_ point: Point) -> Point? {
        guard scale > 0 else { return nil }
        let frame = modelFrame
        return Point(x: model.x + (point.x - frame.x) / scale, y: model.y + (point.y - frame.y) / scale)
    }

    /// ペインの中の矩形 (`modelFrame` など) を、ペイン全体に対する 0〜1 へ。Metal の仮想の領域の
    /// `rect` に渡す形。
    public func normalized(_ rect: MappingConfig.Rect) -> MappingConfig.Rect {
        guard viewWidth > 0, viewHeight > 0 else { return .unit }
        return .init(
            x: rect.x / viewWidth, y: rect.y / viewHeight, width: rect.width / viewWidth,
            height: rect.height / viewHeight)
    }

    /// モデルの線分のうち、ペインに見える所 (ペインの point)。周りに `margin` だけ余分を取る。見えなければ `nil`。
    ///
    /// 拡大すると輪郭はペインの何十倍にもなる。見えない所まで描くと、目印の絵が大きくなりすぎる。
    public func visibleSegment(from start: Point, to end: Point, margin: Double = 16) -> (start: Point, end: Point)? {
        let a = toView(start), b = toView(end)
        let dx = b.x - a.x, dy = b.y - a.y
        var enter = 0.0, leave = 1.0
        // 縁ごとに、線分が内側にある区間を狭めていく
        for (step, distance) in [
            (-dx, a.x + margin), (dx, viewWidth + margin - a.x), (-dy, a.y + margin), (dy, viewHeight + margin - a.y),
        ] {
            if step == 0 {
                if distance < 0 { return nil }
            } else if step < 0 {
                enter = max(enter, distance / step)
            } else {
                leave = min(leave, distance / step)
            }
        }
        guard enter <= leave else { return nil }
        return (
            enter == 0 ? a : Point(x: a.x + dx * enter, y: a.y + dy * enter),
            leave == 1 ? b : Point(x: a.x + dx * leave, y: a.y + dy * leave)
        )
    }

    /// ペインの点から `radius` (point) の内で一番近い点の添字。点はモデルの空間で渡す。
    public func nearest(_ points: [Point], to viewPoint: Point, within radius: Double) -> Int? {
        var best: (index: Int, distance: Double)?
        for (index, point) in points.enumerated() {
            let view = toView(point)
            let distance = ((view.x - viewPoint.x) * (view.x - viewPoint.x) + (view.y - viewPoint.y) * (view.y - viewPoint.y))
                .squareRoot()
            if distance <= radius, distance < (best?.distance ?? .infinity) { best = (index, distance) }
        }
        return best?.index
    }
}

/// クリックの当たり判定 (ペインに依らない部分)。
public enum HitTest {
    /// 多角形の内側か (偶奇の規則)。辺の上はどちらに転んでもよい。
    public static func contains(_ polygon: [Point], _ point: Point) -> Bool {
        Polygon.contains(polygon, point)
    }

    /// ステージの点にある、一番上に見えている層。面は 4 隅の内側、マスクは多角形の内側で当てる
    /// (覆う側が外でも、掴む所は形の内側)。
    public static func topmostLayer(at point: Point, in config: MappingConfig) -> MappingConfig.LayerID? {
        for layer in config.layers.reversed() {
            switch layer {
            case .surface(let surface) where surface.visible && contains(surface.corners, point): return surface.id
            case .mask(let mask) where mask.visible && contains(mask.points, point): return mask.id
            default: continue
            }
        }
        return nil
    }

    /// 多角形の辺 (頂点 `i` から次の頂点まで) のうち、ペインの点から `radius` (point) の内で一番近いもの。
    /// 辺の上で一番近い点 (モデルの空間) も返す。
    public static func nearestEdge(
        _ polygon: [Point], to viewPoint: Point, viewport: Viewport, within radius: Double
    ) -> (index: Int, point: Point)? {
        guard polygon.count >= 2 else { return nil }
        var best: (index: Int, t: Double, distance: Double)?
        for index in polygon.indices {
            let a = viewport.toView(polygon[index]), b = viewport.toView(polygon[(index + 1) % polygon.count])
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length > 0 ? min(max(((viewPoint.x - a.x) * dx + (viewPoint.y - a.y) * dy) / length, 0), 1) : 0
            let x = a.x + t * dx - viewPoint.x, y = a.y + t * dy - viewPoint.y
            let distance = (x * x + y * y).squareRoot()
            if distance <= radius, distance < (best?.distance ?? .infinity) { best = (index, t, distance) }
        }
        guard let best else { return nil }
        let a = polygon[best.index], b = polygon[(best.index + 1) % polygon.count]
        return (best.index, Point(x: a.x + (b.x - a.x) * best.t, y: a.y + (b.y - a.y) * best.t))
    }
}

extension MappingConfig {
    /// ステージのペインで見せる範囲。領域があればその外接矩形、無ければ面の外接矩形、
    /// どちらも無ければ 1920×1080。
    public var stageExtent: Rect {
        if let stageBounds { return stageBounds }
        let points = layers.flatMap { $0.surface?.corners ?? $0.mask?.points ?? [] }
        guard let first = points.first else { return Rect(x: 0, y: 0, width: 1920, height: 1080) }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for point in points {
            minX = min(minX, point.x)
            minY = min(minY, point.y)
            maxX = max(maxX, point.x)
            maxY = max(maxY, point.y)
        }
        return Rect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
    }
}
