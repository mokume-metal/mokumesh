// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import simd

@testable import mokumesh

/// 検査に使う台。位置と向きから、像の位置と光線を計算する。
///
/// 視点を求める側 (`MappingConfig.View`) と同じ式を使わない。
struct TestProjector {
    var eye: SIMD3<Double>
    var target: SIMD3<Double>
    /// 像の高さを 1 としたときの焦点距離。
    var focal: Double
    /// 像の縦横比。
    var aspect = 16.0 / 9

    /// 右・下・前の向き。
    var axes: (right: SIMD3<Double>, down: SIMD3<Double>, forward: SIMD3<Double>) {
        let forward = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        return (right, simd_cross(forward, right), forward)
    }

    /// モデルの点が映る、像の中の位置 (0〜1)。
    func image(_ point: Point3) -> Point {
        let (right, down, forward) = axes
        let ray = SIMD3(point.x, point.y, point.z) - eye
        let depth = simd_dot(ray, forward)
        return Point(
            x: 0.5 + focal / aspect * simd_dot(ray, right) / depth, y: 0.5 + focal * simd_dot(ray, down) / depth)
    }

    /// 像の中の位置へ向かう光線。
    func ray(_ point: Point) -> SIMD3<Double> {
        let (right, down, forward) = axes
        return forward + right * ((point.x - 0.5) * aspect / focal) + down * ((point.y - 0.5) / focal)
    }
}

/// 検査に使う立体。三角形の並びで持つ。
struct TestSolid {
    struct Corner {
        var position: SIMD3<Double>
        /// 面の中の位置 (0〜1、左上が原点)。
        var coordinate: Point
    }

    var triangles: [[Corner]]

    /// 箱。6 つの面に、映像を 3 列 2 行に分けて割り当てる。
    static func box(_ low: SIMD3<Double>, _ high: SIMD3<Double>) -> TestSolid {
        var triangles: [[Corner]] = []
        for face in 0..<6 {
            let axis = face / 2
            let corners = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)].map { u, v -> Corner in
                var unit = SIMD3<Double>.zero
                unit[axis] = Double(face % 2)
                unit[(axis + 1) % 3] = u
                unit[(axis + 2) % 3] = v
                return Corner(
                    position: low + (high - low) * unit,
                    coordinate: Point(x: (Double(face % 3) + u) / 3, y: (Double(face / 3) + v) / 2))
            }
            triangles += [[corners[0], corners[1], corners[2]], [corners[0], corners[2], corners[3]]]
        }
        return TestSolid(triangles: triangles)
    }

    /// 波打った板。`side` × `side` の升目を 2 つずつの三角形に割る。
    static func wave(side: Int) -> TestSolid {
        func corner(_ column: Int, _ row: Int) -> Corner {
            let x = Double(column) / Double(side), z = Double(row) / Double(side)
            return Corner(position: SIMD3(x, 0.5 + 0.2 * sin(x * 20) * cos(z * 20), z), coordinate: Point(x: x, y: z))
        }
        let triangles = (0..<side * side).flatMap { index -> [[Corner]] in
            let (x, z) = (index % side, index / side)
            let (a, b, c, d) = (corner(x, z), corner(x + 1, z), corner(x + 1, z + 1), corner(x, z + 1))
            return [[a, b, c], [a, c, d]]
        }
        return TestSolid(triangles: triangles)
    }

    /// 重なりを除いた頂点。
    var vertices: [Point3] {
        var seen = Set<SIMD3<Double>>()
        return triangles.joined().map(\.position).filter { seen.insert($0).inserted }
            .map { Point3(x: $0.x, y: $0.y, z: $0.z) }
    }

    /// OBJ のファイルの中身。
    var obj: String {
        var lines: [String] = []
        for corner in triangles.joined() {
            lines.append("v \(corner.position.x) \(corner.position.y) \(corner.position.z)")
            lines.append("vt \(corner.coordinate.x) \(1 - corner.coordinate.y)")
        }
        for index in triangles.indices {
            lines.append("f " + (1...3).map { "\(index * 3 + $0)/\(index * 3 + $0)" }.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    /// OBJ に書いて読み戻し、GPU に置く。
    @MainActor
    func model(for renderer: Renderer) throws -> RenderModel {
        struct NoMemory: Error {}
        guard let model = RenderModel(try ModelMesh(obj: Data(obj.utf8)), device: renderer.device) else {
            throw NoMemory()
        }
        return model
    }

    /// 像の中の位置へ向かう光線が、最初に当たる三角形と、その中の位置。
    func hit(from projector: TestProjector, at point: Point) -> (part: Int, coordinate: Point)? {
        let ray = projector.ray(point)
        var nearest: (distance: Double, part: Int, coordinate: Point)?
        for (part, corners) in triangles.enumerated() {
            // 光線を、台から 3 つの頂点への向きの和に分ける。どの重みも負でなければ三角形の中を通る
            let (a, b, c) = (
                corners[0].position - projector.eye, corners[1].position - projector.eye,
                corners[2].position - projector.eye
            )
            let volume = simd_dot(a, simd_cross(b, c))
            guard volume != 0 else { continue }
            let weights = SIMD3(
                simd_dot(ray, simd_cross(b, c)), simd_dot(ray, simd_cross(c, a)), simd_dot(ray, simd_cross(a, b)))
                / volume
            let sum = weights.x + weights.y + weights.z
            guard weights.x >= 0, weights.y >= 0, weights.z >= 0, sum > 0, 1 / sum < nearest?.distance ?? .infinity
            else { continue }
            func mix(_ value: (Corner) -> Double) -> Double {
                (value(corners[0]) * weights.x + value(corners[1]) * weights.y + value(corners[2]) * weights.z) / sum
            }
            nearest = (1 / sum, part, Point(x: mix(\.coordinate.x), y: mix(\.coordinate.y)))
        }
        return nearest.map { ($0.part, $0.coordinate) }
    }
}
