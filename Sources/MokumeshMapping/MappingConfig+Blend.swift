// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

extension MappingConfig {
    /// プロジェクタ 1 台が照らすステージの範囲。重なりの重みを求めるのに使う (ADR-0005 決定 1)。
    ///
    /// 範囲は、受け持つ範囲 (`Region.placement`) のうち、台形補正で領域の外へはみ出さない所。
    public struct BlendRange: Equatable, Sendable {
        /// 範囲の縁 1 本。
        public struct Edge: Equatable, Sendable {
            /// ステージの点 (x, y, 1) との内積が、縁までの距離 (ステージの画素) になる。範囲の内側で正。
            public var line: SIMD3<Double>
            /// 距離を縦に測るか。横に測るなら `false`。
            public var isVertical: Bool

            /// 係数を、距離がステージの画素になる大きさにそろえる。測る向きは、縁を横切る方を選ぶ。
            fileprivate init?(_ line: SIMD3<Double>) {
                let size = max(abs(line.x), abs(line.y))
                guard size > 0 else { return nil }
                self.line = line / size
                isVertical = abs(line.y) > abs(line.x)
            }

            func distance(to point: Point) -> Double { simd_dot(line, SIMD3(point.x, point.y, 1)) }
        }

        public let region: RegionID
        /// 範囲を囲む縁。4 本以上、8 本以下。
        public let edges: [Edge]

        /// 台形補正が四角形を成さなければ `nil`。
        public init?(_ region: Region) {
            guard let toRegion = region.stageToRegion else { return nil }
            let placement = region.placement
            let sides = [
                SIMD3(1, 0, -placement.x), SIMD3(-1, 0, placement.maxX),
                SIMD3(0, 1, -placement.y), SIMD3(0, -1, placement.maxY),
            ]
            // 領域の中の位置 (x / z, y / z) が 0〜1 に入ることを、x ≧ 0・z − x ≧ 0 などの形で書く
            let rows = toRegion.transpose.columns
            let frame = [rows.0, rows.2 - rows.0, rows.1, rows.2 - rows.1].compactMap(Edge.init)
            let corners = Quad.corners(of: placement)
            let clipping = frame.filter { edge in corners.contains { edge.distance(to: $0) < -1e-6 } }
            self.region = region.id
            edges = sides.compactMap(Edge.init) + clipping
        }

        /// ステージの点への届き方。範囲の縁で 0 になる。重みは、この値を、点を照らす台の合計で割ったもの。
        ///
        /// 左右と上下の、近い方の縁までの距離の積を 2 乗する。積なので、上下の縁がそろった隣どうしでは
        /// 上下の分が打ち消し合い、重みは横の位置だけで決まる。2 乗なので、重なりの両端で重みの傾きが 0 になり、
        /// 明るさの変わり目に筋が見えない。
        public func reach(at point: Point) -> Double {
            var horizontal = Double.infinity, vertical = Double.infinity
            for edge in edges {
                let distance = edge.distance(to: point)
                if edge.isVertical { vertical = min(vertical, distance) } else { horizontal = min(horizontal, distance) }
            }
            guard horizontal > 0, vertical > 0 else { return 0 }
            return (horizontal * vertical) * (horizontal * vertical)
        }
    }

    /// ステージの点で、映す明るさに掛ける重み。点を照らす台ごとに返し、合計は 1 になる。
    ///
    /// ブレンドを切った台 (`Region.blend`) は含めない。立体のモデルに隠れる所は、ここでは分からないので見ない。
    /// 描画の約束を GPU なしで確かめるための参照。
    public func blendWeights(at point: Point) -> [RegionID: Double] {
        let reaches = outputs.flatMap(\.regions).filter(\.blend).compactMap(BlendRange.init)
            .map { ($0.region, $0.reach(at: point)) }.filter { $0.1 > 0 }
        let sum = reaches.reduce(0) { $0 + $1.1 }
        return Dictionary(uniqueKeysWithValues: reaches.map { ($0.0, $0.1 / sum) })
    }

    /// 領域の重みを決める台の範囲。先頭が自分で、続けて、受け持つ範囲が重なるほかの台を並べる。
    /// ブレンドを切った領域なら空。
    public func blendRanges(for id: RegionID) -> [BlendRange] {
        guard let region = region(id), region.blend, let own = BlendRange(region) else { return [] }
        let others = outputs.flatMap(\.regions).filter {
            $0.id != id && $0.blend && $0.placement.overlaps(region.placement)
        }
        return [own] + others.compactMap(BlendRange.init)
    }
}

extension MappingConfig.Rect {
    /// 内側が重なるか。縁が触れるだけなら重ならない。
    func overlaps(_ other: Self) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}
