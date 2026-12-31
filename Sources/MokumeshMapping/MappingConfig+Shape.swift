// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// 面の形を開いた三角形の頂点。
///
/// 位置も UV も同次座標で持つ。頂点の間を `stage` の遠近に合わせて補間すると、三角形の中のどこでも
/// 面の射影変換と同じ位置になる。
public struct ShapeVertex: Equatable, Sendable {
    /// ステージの画素。同次座標で、z は正。
    public var stage: SIMD3<Double>
    /// 映像の中の位置 (0〜1、左上が原点)。同次座標で、z は正。
    public var input: SIMD3<Double>

    public init(stage: SIMD3<Double>, input: SIMD3<Double>) {
        self.stage = stage
        self.input = input
    }

    /// 映像の中の位置 → texture の座標 (0〜1。1 行目が 0)。
    ///
    /// 映像の中の位置は左上が原点なので、1 行目が絵の上端の texture ではそのまま読める。
    /// 1 行目が絵の下端の texture (Syphon) では、上下を返す。
    ///
    /// - Parameter bottomRowFirst: texture の 1 行目が絵の下端か。
    public static func inputToTexture(bottomRowFirst: Bool) -> simd_double3x3 {
        guard bottomRowFirst else { return matrix_identity_double3x3 }
        // 同次座標で (x, y, w) → (x, w − y, w)
        return simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, -1, 0), SIMD3(0, 1, 1)))
    }
}

extension MappingConfig.Shape {
    /// ステージに置く先を決める隅。四角形と、円に外接する四角形では 4 つ、三角形では 3 つ。モデルでは空で、
    /// 変えても効かない。
    public var corners: [Point] {
        get {
            switch self {
            case .quad(let corners), .triangle(let corners), .circle(let corners): corners
            case .model: []
            }
        }
        set {
            switch self {
            case .quad: self = .quad(newValue)
            case .triangle: self = .triangle(newValue)
            case .circle: self = .circle(newValue)
            case .model: break
            }
        }
    }

    /// 切り取りの中の位置 (0〜1) での輪郭。右回りの凸な多角形。モデルでは空。
    public var cropOutline: [Point] {
        switch self {
        case .quad: MappingConfig.Quad.unit
        case .triangle: Self.unitTriangle
        case .circle: Self.unitCircle
        case .model: []
        }
    }

    /// 映るのが切り取りの全部ではなく、切り取りに内接する形か。
    public var isInscribed: Bool {
        switch self {
        case .triangle, .circle: true
        case .quad, .model: false
        }
    }

    /// 切り取りの中の位置 (0〜1) を、ステージの画素へ写す行列 (同次座標)。隅が形を成さないか、モデルなら `nil`。
    public var cropToStage: simd_double3x3? {
        switch self {
        case .quad(let corners), .circle(let corners):
            return Homography(corners: corners)?.matrix
        case .triangle(let corners):
            guard corners.count == 3, Homography.isConvex(corners) else { return nil }
            let (top, right, left) = (corners[0], corners[1], corners[2])
            let across = SIMD3(right.x - left.x, right.y - left.y, 0)
            let down = SIMD3((left.x + right.x) / 2 - top.x, (left.y + right.y) / 2 - top.y, 0)
            return simd_double3x3(columns: (across, down, SIMD3(top.x, top.y, 1) - across / 2))
        case .model:
            return nil
        }
    }

    /// ステージの上の輪郭 (ステージの画素)。右回りの凸な多角形。隅が形を成さない円と、モデルでは空。
    public var outline: [Point] {
        guard case .circle = self else { return corners }
        guard let cropToStage else { return [] }
        return cropOutline.map { Self.project(cropToStage, $0) }
    }

    /// 上の辺の真ん中と、下の 2 隅。
    private static let unitTriangle = [Point(x: 0.5, y: 0), Point(x: 1, y: 1), Point(x: 0, y: 1)]

    /// 単位正方形に内接する円の代わりの多角形。半径 1000 画素の円とのずれは 0.1 画素に満たない。
    private static let unitCircle = (0..<256).map { index in
        let angle = Double(index) / 256 * 2 * .pi
        return Point(x: 0.5 + 0.5 * sin(angle), y: 0.5 - 0.5 * cos(angle))
    }

    private static func project(_ matrix: simd_double3x3, _ point: Point) -> Point {
        let projected = matrix * SIMD3(point.x, point.y, 1)
        return Point(x: projected.x / projected.z, y: projected.y / projected.z)
    }
}

extension MappingConfig.Surface {
    /// ステージに置く形を開いた三角形。頂点を 3 つずつ並べる。切り取りか置く先が形を成さないか、モデルなら `nil`。
    public var triangles: [ShapeVertex]? {
        guard let cropToStage = shape.cropToStage, let cropped = Homography(corners: input) else { return nil }
        let vertices = shape.cropOutline.map { point in
            let position = SIMD3(point.x, point.y, 1)
            return ShapeVertex(stage: cropToStage * position, input: cropped.matrix * position)
        }
        return Polygon.convexTriangles(count: vertices.count).map { vertices[$0] }
    }

    /// 切り取りのうち、面に映る所の輪郭 (映像の中で 0〜1)。モデルでは空。
    public var inputOutline: [Point] {
        guard let cropped = Homography(corners: input) else { return [] }
        return shape.cropOutline.map { cropped.apply($0.x, $0.y) }
    }
}

extension MappingConfig.Region {
    /// ステージの画素を、領域の中の位置 (0〜1) へ写す行列 (同次座標)。`regionToStage` の逆。
    public var stageToRegion: simd_double3x3? {
        guard let keystone = Homography(corners: keystone) else { return nil }
        return keystone.matrix * placement.fromUnit.inverse
    }
}

extension MappingConfig.Layer {
    /// 受け持つ範囲 `placement` の中に、この層が描くものがあるか。隠した層には無い。モデルの面は
    /// ステージに無いので、ここでは無いとする (`MappingConfig.View.depthRange(of:)` で決める)。
    ///
    /// 面は範囲と重なるか、マスクは範囲のどこかを覆うかで決める。縁が触れるだけなら無いとする。
    public func isShown(in placement: MappingConfig.Rect) -> Bool {
        switch self {
        case .surface(let surface):
            let outline = surface.shape.outline
            return surface.visible && !outline.isEmpty && Polygon.convex(outline, overlaps: placement)
        case .mask(let mask):
            guard mask.visible, let last = mask.points.last else { return false }
            let edges = zip([last] + mask.points, mask.points)
            if edges.contains(where: { Polygon.convex([$0, $1], overlaps: placement) }) { return true }
            // 縁が通らない範囲は、全部が内側か、全部が外側にある
            return mask.covers(
                Point(x: placement.x + placement.width / 2, y: placement.y + placement.height / 2))
        }
    }
}

extension Polygon {
    /// 凸な多角形を分ける三角形。`count` 個の頂点の添字を 3 つずつ並べる。
    ///
    /// 1 つの頂点から広げず、半分ずつに分ける。円のように頂点の多い形でも、細長い三角形が増えない。
    static func convexTriangles(count: Int) -> [Int] {
        var indices: [Int] = []
        /// `low` から `high` までの頂点と、両端を結ぶ線が囲む所。
        func fill(_ low: Int, _ high: Int) {
            guard high - low > 1 else { return }
            let middle = (low + high + 1) / 2
            fill(low, middle)
            indices += [low, middle, high]
            fill(middle, high)
        }
        fill(0, count - 1)
        return indices
    }

    /// 右回りの凸な多角形の中に点があるか。辺から `tolerance` までの外側も中とみなす。
    static func convex(_ polygon: [Point], contains point: Point, tolerance: Double) -> Bool {
        polygon.indices.allSatisfy { index in
            let a = polygon[index], b = polygon[(index + 1) % polygon.count]
            let dx = b.x - a.x, dy = b.y - a.y
            return dx * (point.y - a.y) - dy * (point.x - a.x) >= -tolerance * (dx * dx + dy * dy).squareRoot()
        }
    }

    /// 右回りの凸な多角形 (または線分) が、矩形の内側と重なるか。縁が触れるだけなら重ならない。
    ///
    /// 両者を分ける直線があれば重ならない (分離軸の定理)。直線の向きは、両者の辺の向きだけを調べれば足りる。
    static func convex(_ polygon: [Point], overlaps rect: MappingConfig.Rect) -> Bool {
        // 矩形の辺の向き
        guard polygon.contains(where: { $0.x > rect.x }), polygon.contains(where: { $0.x < rect.maxX }),
            polygon.contains(where: { $0.y > rect.y }), polygon.contains(where: { $0.y < rect.maxY })
        else { return false }
        // 多角形の辺の向き。多角形はどの辺でも右側にあるので、矩形の全部が左側なら分かれている
        let corners = MappingConfig.Quad.corners(of: rect)
        return polygon.indices.allSatisfy { index in
            let a = polygon[index], b = polygon[(index + 1) % polygon.count]
            return corners.contains { (b.x - a.x) * ($0.y - a.y) > (b.y - a.y) * ($0.x - a.x) }
        }
    }
}
