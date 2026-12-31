// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// 四角形 (並びは左上・右上・右下・左下) のどこを掴んだか。三角形の 3 点にも使う。
public enum QuadHandle: Equatable, Sendable {
    /// 隅 `i`。
    case corner(Int)
    /// 辺 `i` (隅 `i` から隅 `i+1`。0 が上・1 が右・2 が下・3 が左)。
    case edge(Int)
    case inside

    /// ペインの点で掴んだところ。隅・辺・内側の順に当てる (隅と辺は `radius` point の内)。
    ///
    /// - Parameters:
    ///   - outline: 内側を当てる輪郭。省くと `quad`。
    ///   - edges: 辺を掴ませるか。掴ませないなら、辺の近くは内側か外になる。
    public static func hit(
        _ quad: [Point], outline: [Point]? = nil, at viewPoint: Point, viewport: Viewport, radius: Double,
        edges: Bool = true
    ) -> QuadHandle? {
        if let corner = viewport.nearest(quad, to: viewPoint, within: radius) { return .corner(corner) }
        if edges {
            var best: (index: Int, distance: Double)?
            for index in quad.indices {
                let a = viewport.toView(quad[index]), b = viewport.toView(quad[(index + 1) % quad.count])
                let distance = Self.distance(from: viewPoint, toSegment: a, b)
                if distance <= radius, distance < (best?.distance ?? .infinity) { best = (index, distance) }
            }
            if let best { return .edge(best.index) }
        }
        if let model = viewport.toModel(viewPoint), HitTest.contains(outline ?? quad, model) { return .inside }
        return nil
    }

    private static func distance(from point: Point, toSegment a: Point, _ b: Point) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        let t = length > 0 ? min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / length, 0), 1) : 0
        let x = a.x + t * dx - point.x, y = a.y + t * dy - point.y
        return (x * x + y * y).squareRoot()
    }
}

/// 四角形のドラッグ。どれもドラッグの始まりの形 (`start`) と、始まりからの差分 (`delta`、
/// モデルの空間) から形を作り直す。動きを積み重ねないので、端で止まっても誤差が溜まらない。
///
/// 四角形が裏返る・凹む動きは採らない (`nil` か、裏返らないところで止める)。
public enum QuadDrag {
    /// 矩形として動かす。外接矩形を基準に、隅は対角を止めて伸び縮み、辺はその軸だけ、内側は平行移動。
    /// 4 点は外接矩形に対する位置を保って写すので、歪めた形も崩れずに伸び縮みする。
    ///
    /// - Parameters:
    ///   - bounds: 収める範囲 (入力の切り取りなら映像の 0〜1)。
    ///   - minimumSize: 幅と高さの下限。反対側の辺を越える動きはここで止める。
    public static func rectangle(
        _ start: [Point], handle: QuadHandle, delta: Point, bounds: MappingConfig.Rect? = nil,
        minimumSize: Double = 1e-3
    ) -> [Point]? {
        guard start.count == 4, let box = boundingBox(start), box.width > 0, box.height > 0 else { return nil }
        var minX = box.x, minY = box.y, maxX = box.maxX, maxY = box.maxY
        let lower = (x: bounds?.x ?? -.infinity, y: bounds?.y ?? -.infinity)
        let upper = (x: bounds?.maxX ?? .infinity, y: bounds?.maxY ?? .infinity)

        // 動かす辺 (上・右・下・左)
        let sides: (top: Bool, right: Bool, bottom: Bool, left: Bool)
        switch handle {
        case .inside:
            var dx = delta.x, dy = delta.y
            dx = min(max(dx, lower.x - minX), upper.x - maxX)
            dy = min(max(dy, lower.y - minY), upper.y - maxY)
            // 範囲より大きい形は、範囲の左上に寄せる
            if bounds != nil, box.width > upper.x - lower.x { dx = lower.x - minX }
            if bounds != nil, box.height > upper.y - lower.y { dy = lower.y - minY }
            return start.map { Point(x: $0.x + dx, y: $0.y + dy) }
        case .corner(0): sides = (true, false, false, true)
        case .corner(1): sides = (true, true, false, false)
        case .corner(2): sides = (false, true, true, false)
        case .corner(3): sides = (false, false, true, true)
        case .edge(0): sides = (true, false, false, false)
        case .edge(1): sides = (false, true, false, false)
        case .edge(2): sides = (false, false, true, false)
        case .edge(3): sides = (false, false, false, true)
        default: return nil
        }
        if sides.left { minX = min(max(minX + delta.x, lower.x), maxX - minimumSize) }
        if sides.right { maxX = max(min(maxX + delta.x, upper.x), minX + minimumSize) }
        if sides.top { minY = min(max(minY + delta.y, lower.y), maxY - minimumSize) }
        if sides.bottom { maxY = max(min(maxY + delta.y, upper.y), minY + minimumSize) }

        let width = maxX - minX, height = maxY - minY
        let moved = start.map {
            Point(
                x: minX + ($0.x - box.x) / box.width * width,
                y: minY + ($0.y - box.y) / box.height * height)
        }
        return Homography.isConvex(moved) ? moved : nil
    }

    /// 隅を 1 つだけ動かす。凹む・裏返るなら `nil`。
    public static func corner(
        _ start: [Point], _ index: Int, delta: Point, bounds: MappingConfig.Rect? = nil
    ) -> [Point]? {
        guard start.indices.contains(index) else { return nil }
        var point = Point(x: start[index].x + delta.x, y: start[index].y + delta.y)
        if let bounds {
            point.x = min(max(point.x, bounds.x), bounds.maxX)
            point.y = min(max(point.y, bounds.y), bounds.maxY)
        }
        return MappingConfig.Quad.moving(start, index, to: point)
    }

    /// 平行移動。
    public static func translated(_ start: [Point], by delta: Point) -> [Point] {
        start.map { Point(x: $0.x + delta.x, y: $0.y + delta.y) }
    }

    /// 点の外接矩形。
    public static func boundingBox(_ points: [Point]) -> MappingConfig.Rect? {
        guard let first = points.first else { return nil }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for point in points {
            minX = min(minX, point.x)
            minY = min(minY, point.y)
            maxX = max(maxX, point.x)
            maxY = max(maxY, point.y)
        }
        return .init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
