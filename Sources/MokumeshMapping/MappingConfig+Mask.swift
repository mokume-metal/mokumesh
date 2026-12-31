// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

/// 多角形の扱い。
public enum Polygon {
    /// 点が多角形の内側か (偶奇の規則)。凹んだ形・自己交差もそのまま扱う。辺の上はどちらに転んでもよい。
    ///
    /// 描画の断片 (`Renderer` の `maskFragment`) も同じ規則で書く。
    public static func contains(_ polygon: [Point], _ point: Point) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var previous = polygon[polygon.count - 1]
        for current in polygon {
            if (current.y > point.y) != (previous.y > point.y) {
                let x = (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x
                if point.x < x { inside.toggle() }
            }
            previous = current
        }
        return inside
    }
}

extension MappingConfig.Mask {
    /// 頂点の下限。これより少ない多角形は面積を持たない。
    public static let minimumPointCount = 3

    /// ステージの点を覆うか (外側か、反転なら内側か)。
    public func covers(_ stagePoint: Point) -> Bool {
        Polygon.contains(points, stagePoint) == inverted
    }

    /// 頂点を 1 つ動かしたマスク。添字が無ければ `nil`。
    public func movingPoint(_ index: Int, to point: Point) -> Self? {
        guard points.indices.contains(index) else { return nil }
        var mask = self
        mask.points[index] = point
        return mask
    }

    /// 辺 `edge` (頂点 `edge` から次の頂点まで) の途中に頂点を足したマスク。足した頂点は
    /// `edge + 1` 番目になる。辺が無ければ `nil`。
    public func insertingPoint(onEdge edge: Int, at point: Point) -> Self? {
        guard points.indices.contains(edge) else { return nil }
        var mask = self
        mask.points.insert(point, at: edge + 1)
        return mask
    }

    /// 頂点を 1 つ消したマスク。添字が無い・3 点を下回るなら `nil`。
    public func removingPoint(_ index: Int) -> Self? {
        guard points.indices.contains(index), points.count > Self.minimumPointCount else { return nil }
        var mask = self
        mask.points.remove(at: index)
        return mask
    }
}

extension MappingConfig {
    /// 領域にマスクを描くための行列。
    public struct MaskMapping: Equatable, Sendable {
        /// 領域の中の位置 → 台形補正と反転を外した、受け持つ範囲の中の位置 (0〜1)。外なら描かない。
        public var regionToPlacement: simd_double3x3
        /// 領域の中の位置 → ステージの画素。
        public var regionToStage: simd_double3x3

        /// 領域の中の位置 (0〜1) を写した先の、ステージの点。受け持つ範囲の外なら `nil`。
        public func stagePoint(atRegion point: Point) -> Point? {
            guard let placement = Self.project(regionToPlacement, point),
                (-1e-9...1 + 1e-9).contains(placement.x), (-1e-9...1 + 1e-9).contains(placement.y)
            else { return nil }
            return Self.project(regionToStage, point)
        }

        private static func project(_ matrix: simd_double3x3, _ point: Point) -> Point? {
            let projected = matrix * SIMD3(point.x, point.y, 1)
            guard projected.z > 0 else { return nil }
            return Point(x: projected.x / projected.z, y: projected.y / projected.z)
        }
    }

    /// 領域にマスクを描くための行列。台形補正が四角形を成さなければ `nil`。
    public static func mapping(mask: Mask, region: Region) -> MaskMapping? {
        guard let regionToPlacement = region.regionToPlacement, let regionToStage = region.regionToStage else {
            return nil
        }
        return MaskMapping(regionToPlacement: regionToPlacement, regionToStage: regionToStage)
    }

    /// 領域の中の位置 (0〜1) に見える層。`nil` は黒 (何も無いか、マスクが覆っている)。
    ///
    /// 描画 (`Renderer`) は層を並びの順に重ね、マスクは覆うところを不透明の黒で塗る。上から見て
    /// 最初に当たるものが見えるので、これと同じになる。描画の約束を GPU なしで確かめるための参照。
    /// モデルの面は、形がファイルにあってここでは分からないので、無いものとして数えない。
    public func layerShown(atRegion point: Point, in region: Region) -> LayerID? {
        for layer in layers.reversed() {
            switch layer {
            case .surface(let surface):
                guard surface.visible, let mapping = Self.mapping(surface: surface, region: region),
                    mapping.inputPoint(atRegion: point) != nil
                else { continue }
                return surface.id
            case .mask(let mask):
                guard mask.visible, let mapping = Self.mapping(mask: mask, region: region),
                    let stage = mapping.stagePoint(atRegion: point), mask.covers(stage)
                else { continue }
                return nil
            }
        }
        return nil
    }
}
