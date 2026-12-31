// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

/// 空間の点。座標の単位はモデルのファイルのもの。
public struct Point3: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    var vector: SIMD3<Double> { SIMD3(x, y, z) }
}

extension MappingConfig {
    /// プロジェクタの視点。モデルの空間から、領域の中の位置への投影 (ADR-0005 決定 2)。
    ///
    /// モデルの頂点と、それが映るべき像の上の位置の対応 (`points`) から、投影の行列 (`matrix`) を求める。
    /// 点から求まるときは、必ず点の方を採る。点が足りないなどで求まらないときは、渡した行列を残す。
    public struct View: Equatable, Sendable {
        /// モデルの点と、像の上の位置の対応。
        public struct Match: Codable, Equatable, Sendable {
            /// モデルの空間の位置。
            public var model: Point3
            /// 領域の中の位置 (0〜1、左上が原点)。領域の外でもよい。
            public var image: Point

            public init(model: Point3, image: Point) {
                self.model = model
                self.image = image
            }
        }

        /// 対応させた点。
        public let points: [Match]
        /// 3 行 4 列の投影。モデルの位置 (x, y, z, 1) を、領域の中の位置 (0〜1) の同次座標へ写す。
        /// 台の前にある点では、写した先の 3 つ目が正になる。求まっていなければ `nil`。
        public let matrix: simd_double4x3?

        public init(points: [Match], matrix: simd_double4x3? = nil) {
            self.points = points
            self.matrix = (try? Self.solve(points)) ?? matrix
        }
    }
}

// MARK: - 視点を求める

extension MappingConfig.View {
    /// 対応させた点から視点を求められない理由。
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        /// 点が足りない。
        case tooFewPoints(Int)
        /// 点が同じ平面に集まっている。
        case coplanar
        /// 同じ平面ではないが、散らばりが足りずに 1 つに決まらない。
        case ambiguous
        /// どこから見ても合わない点が混じっている。
        case inconsistent

        public var description: String {
            switch self {
            case .tooFewPoints(let count):
                "点が \(count) つしかない。\(minimumPointCount) つ以上を対応させる"
            case .coplanar:
                "点が同じ平面に集まっている。奥行きの違う点を足す (平らな面だけなら placement と keystone で合わせる)"
            case .ambiguous:
                "点の散らばりが足りず、視点が 1 つに決まらない。離れた点を足す"
            case .inconsistent:
                "点の対応が食い違っている。頂点と像の位置の組を確かめる"
            }
        }
    }

    /// 視点を求めるのに要る点の数。行列の 11 個の値を、1 点につき 2 つの式で決める。
    public static let minimumPointCount = 6

    /// 対応させた点から投影の行列を求める。点が余れば、ずれが小さくなるように決める。
    ///
    /// 正規化した DLT (Hartley と Zisserman の Algorithm 7.1)。行列の大きさは、写した先の 3 つ目が、
    /// 台からの奥行き (モデルの単位) になるように決める。
    public static func solve(_ points: [Match]) throws(Failure) -> simd_double4x3 {
        guard points.count >= minimumPointCount else { throw .tooFewPoints(points.count) }
        let count = Double(points.count)

        // 重心を原点に、散らばりを 1 にそろえる。座標の単位に結果が左右されない
        let center = points.reduce(SIMD3<Double>.zero) { $0 + $1.model.vector } / count
        let centered = points.map { $0.model.vector - center }
        let spread = (centered.reduce(0) { $0 + simd_dot($1, $1) } / (3 * count)).squareRoot()
        let imageCenter = points.reduce(SIMD2<Double>.zero) { $0 + SIMD2($1.image.x, $1.image.y) } / count
        let imageCentered = points.map { SIMD2($0.image.x, $0.image.y) - imageCenter }
        let imageSpread = (imageCentered.reduce(0) { $0 + ($1 * $1).sum() } / (2 * count)).squareRoot()
        guard spread > 0, spread.isFinite, imageSpread > 0, imageSpread.isFinite else { throw .ambiguous }

        // 厚みが広がりの 1/200 に満たなければ、平らとみなす
        let shape = SymmetricMatrix.eigen(Self.products(of: centered.map { [$0.x, $0.y, $0.z] }))
        guard shape[0].value > shape[2].value / 40_000 else { throw .coplanar }

        // 1 点につき 2 つの式を並べ、二乗和を一番小さくする 12 個の値を求める
        var equations: [[Double]] = []
        for (model, image) in zip(centered, imageCentered) {
            let p = [model.x / spread, model.y / spread, model.z / spread, 1]
            let (x, y) = (image.x / imageSpread, image.y / imageSpread)
            equations.append(p + [0, 0, 0, 0] + p.map { -x * $0 })
            equations.append([0, 0, 0, 0] + p + p.map { -y * $0 })
        }
        let solutions = SymmetricMatrix.eigen(Self.products(of: equations))
        // 2 番目に小さい値も 0 に近ければ、同じくらい合う答えがほかにもある。境は、数画素ずつずれた
        // 点でも、平面から 1 点だけ外れた組 (決まらない) と、広がりの 1/200 の凹凸 (決まる) を分ける値
        guard (solutions[1].value / count).squareRoot() > 0.008 else { throw .ambiguous }

        let v = solutions[0].vector
        // 正規化を戻す: 像の側は (x, y) = (x', y') × 広がり + 重心、モデルの側は p' = (p − 重心) / 広がり
        let rows = (0..<3).map { SIMD3(v[$0 * 4], v[$0 * 4 + 1], v[$0 * 4 + 2]) / spread }
        let constants = (0..<3).map { v[$0 * 4 + 3] - simd_dot(rows[$0], center) }
        let restored = [
            (rows[0] * imageSpread + rows[2] * imageCenter.x, constants[0] * imageSpread + constants[2] * imageCenter.x),
            (rows[1] * imageSpread + rows[2] * imageCenter.y, constants[1] * imageSpread + constants[2] * imageCenter.y),
            (rows[2], constants[2]),
        ]
        let depths = points.map { simd_dot(rows[2], $0.model.vector) + constants[2] }
        let isBehind = depths[0] < 0
        let length = simd_length(rows[2])
        guard length > 0, depths.allSatisfy({ $0 != 0 && ($0 < 0) == isBehind }) else { throw .inconsistent }
        let scale = (isBehind ? -1 : 1) / length
        return simd_double4x3(rows: restored.map { SIMD4($0.0.x, $0.0.y, $0.0.z, $0.1) * scale })
    }

    // MARK: - 足りない点

    /// 視点を求めるのに、あと要る点。
    public struct Shortage: Equatable, Sendable {
        /// あと要る点の数。
        public var count: Int
        /// そのうち、いまの点の多くが載っている平面から外れていなければならない点の数。
        public var offPlaneCount: Int

        public init(count: Int, offPlaneCount: Int) {
            self.count = count
            self.offPlaneCount = offPlaneCount
        }
    }

    /// あと何点を足せば視点が求まるか。点の数と散らばりが足りているなら `nil`。
    ///
    /// 数が 6 つあっても、1 つの平面から外れた点が 2 つに満たないと、行列は 1 つに決まらない。
    public static func shortage(of points: [Match]) -> Shortage? {
        let offPlane = max(2 - (points.count - largestCoplanarCount(points.map(\.model.vector))), 0)
        let count = max(minimumPointCount - points.count, offPlane)
        return count > 0 ? Shortage(count: count, offPlaneCount: offPlane) : nil
    }

    /// 1 つの平面に載っている点の数の、いちばん多いもの。平面とみなす厚みは `solve` と同じ。
    private static func largestCoplanarCount(_ all: [SIMD3<Double>]) -> Int {
        // 3 点の組をすべて試すので、点が多いときは初めの方だけで見積もる
        let points = Array(all.prefix(24))
        let rest = all.count - points.count
        guard points.count > 3 else { return all.count }
        let center = points.reduce(.zero, +) / Double(points.count)
        let spread = (points.reduce(0) { $0 + simd_dot($1 - center, $1 - center) } / Double(points.count)).squareRoot()
        var largest = 0
        for i in points.indices {
            for j in points.indices.dropFirst(i + 1) {
                for k in points.indices.dropFirst(j + 1) {
                    let normal = simd_cross(points[j] - points[i], points[k] - points[i])
                    let length = simd_length(normal)
                    // 1 本の線に並ぶ 3 点は、平面を決めない
                    guard length > spread * spread * 1e-3 else { continue }
                    let count = points.count { abs(simd_dot($0 - points[i], normal)) / length < spread / 200 }
                    largest = max(largest, count)
                }
            }
        }
        return largest == 0 ? all.count : largest + rest
    }

    /// 行ごとの積の和 (Aᵀ A)。
    private static func products(of rows: [[Double]]) -> [[Double]] {
        let size = rows[0].count
        return (0..<size).map { i in (0..<size).map { j in rows.reduce(0) { $0 + $1[i] * $1[j] } } }
    }

    // MARK: - 写す

    /// モデルの位置が映る、領域の中の位置 (0〜1)。台の後ろにあるか、視点が求まっていなければ `nil`。
    public func project(_ model: Point3) -> Point? {
        guard let matrix else { return nil }
        let p = matrix * SIMD4(model.x, model.y, model.z, 1)
        return p.z > 0 ? Point(x: p.x / p.z, y: p.y / p.z) : nil
    }

    /// 箱の中のものが領域に映りうるときの、台からの奥行きの範囲。映らないと決まるなら `nil`。
    public func depthRange(of bounds: ModelMesh.Bounds) -> ClosedRange<Double>? {
        guard let matrix else { return nil }
        let corners = bounds.corners.map { matrix * SIMD4($0.x, $0.y, $0.z, 1) }
        // 8 つの頂点が全部、領域の 1 つの縁の外 (か台の後ろ) にあれば映らない
        let isOutside: [(SIMD3<Double>) -> Bool] = [
            { $0.z <= 0 }, { $0.x <= 0 }, { $0.x >= $0.z }, { $0.y <= 0 }, { $0.y >= $0.z },
        ]
        guard !isOutside.contains(where: { corners.allSatisfy($0) }) else { return nil }
        let depths = corners.map(\.z)
        guard let near = depths.min(), let far = depths.max() else { return nil }
        // 箱が台の後ろまで続くなら、台のすぐ前から描く
        return max(near, far * 1e-4)...far
    }
}

// MARK: - 点を変える

extension MappingConfig.View {
    /// モデルの点 `model` を、像の位置 `image` に対応させた視点。既に対応させてあれば位置を変える。
    ///
    /// 変えた点から求まらないときは、いまの行列を残す。
    public func matching(_ model: Point3, to image: Point) -> Self {
        var points = points
        if let index = points.firstIndex(where: { $0.model == model }) {
            points[index].image = image
        } else {
            points.append(Match(model: model, image: image))
        }
        return Self(points: points, matrix: matrix)
    }

    /// モデルの点 `model` の対応を外した視点。残りの点から求まらないときは、いまの行列を残す。
    /// 点も行列も無くなるなら `nil`。
    public func removing(_ model: Point3) -> Self? {
        let points = points.filter { $0.model != model }
        return points.isEmpty && matrix == nil ? nil : Self(points: points, matrix: matrix)
    }
}

// MARK: - 読み書き

extension MappingConfig.View: Codable {
    private enum CodingKeys: String, CodingKey { case kind, points, matrix }
    private enum Kind: String, Codable { case perspective }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _ = try container.decode(Kind.self, forKey: .kind)
        let rows = try container.decodeIfPresent([[Double]].self, forKey: .matrix)
        if let rows, rows.count != 3 || rows.contains(where: { $0.count != 4 }) {
            throw DecodingError.dataCorruptedError(
                forKey: .matrix, in: container, debugDescription: "視点の行列は 3 行 4 列で書く")
        }
        self.init(
            points: try container.decode([Match].self, forKey: .points),
            matrix: rows.map { simd_double4x3(rows: $0.map { SIMD4($0[0], $0[1], $0[2], $0[3]) }) })
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Kind.perspective, forKey: .kind)
        try container.encode(points, forKey: .points)
        if let columns = matrix?.columns {
            let rows = (0..<3).map { [columns.0[$0], columns.1[$0], columns.2[$0], columns.3[$0]] }
            try container.encode(rows, forKey: .matrix)
        }
    }
}

/// 対称行列の計算。
enum SymmetricMatrix {
    /// 固有値と、長さ 1 の固有ベクトルを、固有値の小さい順に返す。
    ///
    /// 対角でない値を回転で 1 つずつ消していく (巡回 Jacobi 法)。
    static func eigen(_ matrix: [[Double]]) -> [(value: Double, vector: [Double])] {
        var a = matrix
        let size = a.count
        var vectors = (0..<size).map { i in (0..<size).map { $0 == i ? 1.0 : 0.0 } }
        let total = a.joined().reduce(0) { $0 + $1 * $1 }
        // 2 次で収束するので、数回で足りる
        for _ in 0..<50 {
            var rest = 0.0
            for i in 0..<size { for j in 0..<i { rest += a[i][j] * a[i][j] } }
            guard rest > total * 1e-32 else { break }
            for p in 0..<size {
                for q in (p + 1)..<size where a[p][q] != 0 {
                    let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                    let t = (theta < 0 ? -1 : 1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot(), s = t * c
                    for k in 0..<size { (a[k][p], a[k][q]) = (c * a[k][p] - s * a[k][q], s * a[k][p] + c * a[k][q]) }
                    for k in 0..<size { (a[p][k], a[q][k]) = (c * a[p][k] - s * a[q][k], s * a[p][k] + c * a[q][k]) }
                    for k in 0..<size {
                        (vectors[p][k], vectors[q][k]) = (
                            c * vectors[p][k] - s * vectors[q][k], s * vectors[p][k] + c * vectors[q][k]
                        )
                    }
                }
            }
        }
        return (0..<size).map { (a[$0][$0], vectors[$0]) }.sorted { $0.0 < $1.0 }
    }
}
