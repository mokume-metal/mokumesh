// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping
import simd

/// モデルの、編集で見せて掴むための形。位置の重なりを除いた頂点と、輪郭になる辺を持つ。
public struct ModelOutline: Equatable, Sendable {
    /// 辺。`vertices` の添字の組。
    public struct Edge: Hashable, Sendable {
        public var a: Int
        public var b: Int
    }

    /// 三角形に使われている頂点。同じ位置のものは 1 つにまとめる。
    public let vertices: [Point3]
    /// 見せる辺。面の向きが変わる角と、面の縁。角の無い滑らかな形では、すべての辺から選ぶ。
    public let edges: [Edge]
    /// 三角形。`vertices` の添字を 3 つずつ持つ。
    public let triangles: [[Int]]
    public let bounds: ModelMesh.Bounds

    /// 面の向きの違いがこれより小さい辺は、角とみなさない (cos 20°)。
    private static let flatness = 0.94
    /// 見せる辺の数の上限。越えたら間引く。
    static let edgeLimit = 20_000

    public init(_ mesh: ModelMesh) {
        bounds = mesh.bounds
        var numbers: [SIMD3<Double>: Int] = [:]
        var vertices: [Point3] = []
        var triangles: [[Int]] = []
        triangles.reserveCapacity(mesh.corners.count / 3)
        for start in stride(from: 0, to: mesh.corners.count, by: 3) {
            let triangle = (start..<start + 3).map { corner -> Int in
                let position = mesh.positions[mesh.corners[corner].position]
                if let number = numbers[position] { return number }
                numbers[position] = vertices.count
                vertices.append(Point3(position))
                return vertices.count - 1
            }
            triangles.append(triangle)
        }
        self.vertices = vertices
        self.triangles = triangles

        /// 辺を初めに通った三角形の向きと、通った方向。
        struct Side {
            var normal: SIMD3<Double>
            var isForward: Bool
            var isShared = false
            var isCrease = false
        }
        var sides: [Edge: Side] = [:]
        var order: [Edge] = []
        for triangle in triangles {
            let corners = triangle.map { vertices[$0].position }
            let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            let length = simd_length(cross)
            guard length > 0 else { continue }
            let normal = cross / length
            for index in 0..<3 {
                let from = triangle[index], to = triangle[(index + 1) % 3]
                let edge = Edge(a: min(from, to), b: max(from, to))
                guard var side = sides[edge] else {
                    sides[edge] = Side(normal: normal, isForward: from < to)
                    order.append(edge)
                    continue
                }
                // 表裏のそろった 2 枚は、同じ辺を逆の方向に通る。そろっていなければ、片方の向きを返して比べる
                let turned = side.isForward == (from < to) ? -normal : normal
                side.isCrease = side.isCrease || simd_dot(side.normal, turned) < Self.flatness
                side.isShared = true
                sides[edge] = side
            }
        }
        var shown = order.filter { edge in sides[edge].map { $0.isCrease || !$0.isShared } ?? false }
        if shown.isEmpty { shown = order }
        let step = (shown.count + Self.edgeLimit - 1) / Self.edgeLimit
        edges = step > 1 ? stride(from: 0, to: shown.count, by: step).map { shown[$0] } : shown
    }

    /// 見せる辺の端にある頂点の添字。
    public var corners: [Int] {
        Set(edges.flatMap { [$0.a, $0.b] }).sorted()
    }

    /// 辺を視点から見た、領域の中の線分 (0〜1)。端が台の後ろにある辺は除く。
    public func segments(from view: MappingConfig.View) -> [(edge: Edge, from: Point, to: Point)] {
        let points = vertices.map(view.project)
        return edges.compactMap { edge in
            guard let a = points[edge.a], let b = points[edge.b] else { return nil }
            return (edge, a, b)
        }
    }

    /// `eye` から頂点を見たとき、手前の三角形に隠れるか。
    public func isHidden(_ vertex: Point3, from eye: Point3) -> Bool {
        let origin = eye.position
        let ray = vertex.position - origin
        return triangles.contains { triangle in
            // 光線と三角形の交わり (Möller と Trumbore の方法)
            let a = vertices[triangle[0]].position
            let u = vertices[triangle[1]].position - a, v = vertices[triangle[2]].position - a
            let p = simd_cross(ray, v)
            let volume = simd_dot(u, p)
            guard volume != 0 else { return false }
            let s = origin - a
            let x = simd_dot(s, p) / volume
            guard x >= 0, x <= 1 else { return false }
            let q = simd_cross(s, u)
            let y = simd_dot(ray, q) / volume
            guard y >= 0, x + y <= 1 else { return false }
            // 頂点に着く前に当たるか。頂点を含む三角形には、着いた所で当たる
            let t = simd_dot(v, q) / volume
            return t > 0 && t < 1 - 1e-6
        }
    }
}

extension Point3 {
    init(_ position: SIMD3<Double>) {
        self.init(x: position.x, y: position.y, z: position.z)
    }

    var position: SIMD3<Double> { SIMD3(x, y, z) }
}
