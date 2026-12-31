// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

extension MappingConfig {
    /// プロジェクタ 1 台が照らすステージの範囲。重なりの重みを求めるのに使う (ADR-0005 決定 1)。
    ///
    /// 範囲は、受け持つ範囲 (`Region.placement`) のうち、台形補正で領域の外へはみ出さない所。重ねずに隙間なく
    /// 並べた台は、合わせて 1 台とみなして縁までの距離を測る。1 台を割っても、重みは割る前と変わらない。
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
        /// 受け持つ範囲。左と上の縁は含み、右と下の縁は含まない。
        public let area: Rect
        /// 届き方を測る縁。4 本以上、8 本以下。隙間なく並ぶ台とのつなぎ目は、縁に数えない。
        public let edges: [Edge]

        /// - Parameter whole: 受け持つ範囲と、隙間なく並ぶ台の範囲を合わせた長方形。
        fileprivate init(_ region: RegionID, area: Rect, whole: Rect, clipping: [Edge]) {
            self.region = region
            self.area = area
            let sides = [
                SIMD3(1, 0, -whole.x), SIMD3(-1, 0, whole.maxX), SIMD3(0, 1, -whole.y), SIMD3(0, -1, whole.maxY),
            ]
            edges = sides.compactMap(Edge.init) + clipping
        }

        /// 受け持つ範囲の中を通る、台形補正で領域の外へはみ出す縁。台形補正が四角形を成さなければ `nil`。
        fileprivate static func clipping(_ region: Region) -> [Edge]? {
            guard let toRegion = region.stageToRegion else { return nil }
            // 領域の中の位置 (x / z, y / z) が 0〜1 に入ることを、x ≧ 0・z − x ≧ 0 などの形で書く
            let rows = toRegion.transpose.columns
            let frame = [rows.0, rows.2 - rows.0, rows.1, rows.2 - rows.1].compactMap(Edge.init)
            let corners = Quad.corners(of: region.placement)
            return frame.filter { edge in corners.contains { edge.distance(to: $0) < -1e-6 } }
        }

        /// ステージの点への届き方。範囲の縁で 0 になる。重みは、この値を、点を照らす台の合計で割ったもの。
        ///
        /// 左右と上下の、近い方の縁までの距離の積を 2 乗する。積なので、上下の縁がそろった隣どうしでは
        /// 上下の分が打ち消し合い、重みは横の位置だけで決まる。2 乗なので、重なりの両端で重みの傾きが 0 になり、
        /// 明るさの変わり目に筋が見えない。
        public func reach(at point: Point) -> Double {
            guard point.x >= area.x, point.x < area.maxX, point.y >= area.y, point.y < area.maxY else { return 0 }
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
        let reaches = allRanges.map { ($0.region, $0.reach(at: point)) }.filter { $0.1 > 0 }
        let sum = reaches.reduce(0) { $0 + $1.1 }
        return Dictionary(uniqueKeysWithValues: reaches.map { ($0.0, $0.1 / sum) })
    }

    /// 領域ごとの、重みを決める台の範囲。先頭が自分で、続けて、受け持つ範囲が重なるほかの台を並べる。
    /// ブレンドを切った領域は含めない。
    public var blendRanges: [RegionID: [BlendRange]] {
        let ranges = allRanges
        let lists = ranges.map { own in
            (own.region, [own] + ranges.filter { $0.region != own.region && $0.area.overlaps(own.area) })
        }
        return Dictionary(lists) { first, _ in first }
    }

    /// ブレンドするすべての台の範囲。
    private var allRanges: [BlendRange] {
        let lit = outputs.flatMap(\.regions).filter(\.blend).compactMap { region in
            BlendRange.clipping(region).map { (region: region, clipping: $0) }
        }
        // はみ出しのある台は、つなぎ目の際まで照らすとは限らないので、つなげない
        let wholes = Rect.joined(lit.map { $0.clipping.isEmpty ? $0.region.placement : nil })
        return zip(lit, wholes).map { item, whole in
            BlendRange(
                item.region.id, area: item.region.placement, whole: whole ?? item.region.placement,
                clipping: item.clipping)
        }
    }
}

extension MappingConfig.Rect {
    /// 内側が重なるか。縁が触れるだけなら重ならない。
    func overlaps(_ other: Self) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }

    /// 隙間なく並んで 1 つの長方形になる矩形を、つなげられるだけつなげる。元の矩形ごとに、つないだ長方形を返す。
    fileprivate static func joined(_ rects: [Self?]) -> [Self?] {
        var wholes = rects
        var groups = rects.indices.filter { rects[$0] != nil }.map { [$0] }
        var index = 0
        while index < groups.count {
            guard let own = wholes[groups[index][0]],
                let (other, whole) = groups.indices.lazy.filter({ $0 != index }).compactMap({ other in
                    wholes[groups[other][0]].flatMap(own.joined).map { (other, $0) }
                }).first
            else {
                index += 1
                continue
            }
            groups[index] += groups[other]
            for member in groups[index] { wholes[member] = whole }
            groups.remove(at: other)
            // つないだ長方形は、前に見た組ともつながることがある
            index = 0
        }
        return wholes
    }

    /// 辺 1 本をそっくり分け合う矩形とつないだ長方形。分け合わなければ `nil`。
    private func joined(_ other: Self) -> Self? {
        // 同じ縁を別々の割り算で求めた誤差 (ステージの画素) は、同じ位置とみなす
        func isSame(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-3 }
        let isBeside =
            isSame(y, other.y) && isSame(maxY, other.maxY) && (isSame(maxX, other.x) || isSame(other.maxX, x))
        let isStacked =
            isSame(x, other.x) && isSame(maxX, other.maxX) && (isSame(maxY, other.y) || isSame(other.maxY, y))
        guard isBeside || isStacked else { return nil }
        let left = min(x, other.x), top = min(y, other.y)
        return Self(x: left, y: top, width: max(maxX, other.maxX) - left, height: max(maxY, other.maxY) - top)
    }
}
