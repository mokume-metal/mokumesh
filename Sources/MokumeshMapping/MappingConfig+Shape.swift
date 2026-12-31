// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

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

extension MappingConfig.Surface {
    /// 4 隅の面を開いた三角形。頂点を 3 つずつ並べる。4 隅が四角形を成さないか、ほかの形なら `nil`。
    public var triangles: [ShapeVertex]? {
        guard let placed = Homography(corners: corners), let cropped = Homography(corners: input) else { return nil }
        let vertices = MappingConfig.Quad.unit.map { corner in
            let position = SIMD3(corner.x, corner.y, 1)
            return ShapeVertex(stage: placed.matrix * position, input: cropped.matrix * position)
        }
        return [0, 1, 2, 0, 2, 3].map { vertices[$0] }
    }
}

extension MappingConfig.Region {
    /// ステージの画素を、領域の中の位置 (0〜1) へ写す行列 (同次座標)。`regionToStage` の逆。
    public var stageToRegion: simd_double3x3? {
        guard let keystone = Homography(corners: keystone) else { return nil }
        return keystone.matrix * flip.matrix * placement.fromUnit.inverse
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
            let corners = surface.corners
            return surface.visible && !corners.isEmpty && Polygon.convex(corners, overlaps: placement)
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
    /// 凸な多角形 (または線分) が、矩形の内側と重なるか。縁が触れるだけなら重ならない。
    ///
    /// 両者を分ける直線があれば重ならない (分離軸の定理)。直線の向きは、両者の辺の向きだけを調べれば足りる。
    static func convex(_ polygon: [Point], overlaps rect: MappingConfig.Rect) -> Bool {
        let corners = MappingConfig.Quad.corners(of: rect)
        func isSeparated(along axis: SIMD2<Double>) -> Bool {
            let a = polygon.map { $0.x * axis.x + $0.y * axis.y }
            let b = corners.map { $0.x * axis.x + $0.y * axis.y }
            guard let aLow = a.min(), let aHigh = a.max(), let bLow = b.min(), let bHigh = b.max() else { return true }
            return aHigh <= bLow || bHigh <= aLow
        }
        var normals: [SIMD2<Double>] = [SIMD2(1, 0), SIMD2(0, 1)]
        for (index, a) in polygon.enumerated() {
            let b = polygon[(index + 1) % polygon.count]
            normals.append(SIMD2(a.y - b.y, b.x - a.x))
        }
        return !normals.contains(where: isSeparated)
    }
}
