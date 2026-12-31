// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeshMapping

@Suite("モデルの読み込み")
struct ModelTests {
    private func read(_ text: String) throws -> ModelMesh { try ModelMesh(obj: Data(text.utf8)) }

    /// 三角形ごとの、頂点の位置と面の中の位置。
    private func triangles(_ mesh: ModelMesh) -> [[(position: SIMD3<Double>, point: Point)]] {
        stride(from: 0, to: mesh.corners.count, by: 3).map { start in
            mesh.corners[start..<start + 3].map { (mesh.positions[$0.position], mesh.coordinates[$0.coordinate]) }
        }
    }

    private func area(_ mesh: ModelMesh) -> Double {
        triangles(mesh).reduce(0) { total, corners in
            let (a, b, c) = (corners[0].position, corners[1].position, corners[2].position)
            return total + simd_length(simd_cross(b - a, c - a)) / 2
        }
    }

    @Test("例の箱を読むと、6 つの面が 12 個の三角形になり、UV は左上が原点になる")
    func box_is_read() throws {
        let mesh = try ModelMesh(contentsOf: Self.box)
        #expect(mesh.positions.count == 8)
        #expect(mesh.corners.count == 36)
        #expect(abs(area(mesh) - 6) < 1e-9)
        #expect(mesh.bounds == .init(minimum: .zero, maximum: SIMD3(1, 1, 1)))
        // 前の面の左上 (0, 1, 1) に、映像の左上が載る
        let front = triangles(mesh)[0..<2].flatMap { $0 }
        #expect(front.contains { $0.position == SIMD3(0, 1, 1) && $0.point == Point(x: 0, y: 0) })
        #expect(front.contains { $0.position == SIMD3(0, 0, 1) && $0.point == Point(x: 0, y: 0.5) })
    }

    @Test("面の向きは、箱の角では面ごとに分かれ、円柱の側面ではなめらかに続く")
    func normals_are_smoothed_except_at_creases() throws {
        let box = try ModelMesh(contentsOf: Self.box)
        for (index, normal) in box.normals.enumerated() {
            let first = index / 3 * 3
            let corners = (first..<first + 3).map { box.positions[box.corners[$0].position] }
            let face = simd_normalize(simd_cross(corners[1] - corners[0], corners[2] - corners[0]))
            #expect(abs(abs(simd_dot(normal, face)) - 1) < 1e-12)
        }

        // 24 角柱の側面と上のふた。頂点の回る向きは、1 つおきに逆にする
        let count = 24
        var text = "vt 0 0\nvt 1 0\nvt 0 1\n"
        for index in 0..<count {
            let angle = Double(index) / Double(count) * 2 * .pi
            text += "v \(cos(angle)) 0 \(sin(angle))\nv \(cos(angle)) 1 \(sin(angle))\n"
        }
        for index in 0..<count {
            let a = index * 2 + 1, b = (index + 1) % count * 2 + 1
            let side = [a, b, b + 1, a + 1]
            text += "f " + (index % 2 == 0 ? side : side.reversed()).map { "\($0)/1" }.joined(separator: " ") + "\n"
        }
        text += "f " + (0..<count).map { "\($0 * 2 + 2)/1" }.joined(separator: " ") + "\n"
        let column = try read(text)
        for (index, normal) in column.normals.enumerated() {
            let position = column.positions[column.corners[index].position]
            let isLid = index >= count * 6
            let expected = isLid ? SIMD3(0, 1, 0) : simd_normalize(SIMD3(position.x, 0, position.z))
            #expect(abs(simd_dot(normal, expected)) > 0.997, "\(index)")
        }
    }

    private static let box = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../Schemas/examples/box.obj").standardizedFileURL

    @Test(
        "番号の書き方・行の区切り・使わない行が違っても、同じ三角形になる",
        arguments: [
            "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nf 1/1 2/2 3/3\n",
            "v 0 0 0\r\nv 1 0 0\r\nv 0 1 0\r\nvt 0 0\r\nvt 1 0\r\nvt 0 1\r\nvn 0 0 1\r\nf 1/1/1 2/2/1 3/3/1",
            "v 0 0 0\rv 1 0 0\rv 0 1 0\rvt 0 0\rvt 1 0\rvt 0 1\rf 1/1 2/2 3/3",
            "v 0 0 0 1\nv 1 0 0 0.5 0.5 0.5\nv 0 1 0\nvt 0 0 0\nvt 1 0 0\nvt 0 1 0\nf -3/-3 -2/-2 -1/-1",
            "mtllib a.mtl\no 箱\nv 0 0 0 # 角\n  v\t1 0 0\nv 0 1 \\\n 0\nvt 0 0\nvt 1 0\nvt 0 1\nusemtl x\ns off\nf 1/1 2/2 \\\n3/3",
        ])
    func notations_are_read(text: String) throws {
        let mesh = try read(text)
        #expect(mesh.positions == [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)])
        #expect(mesh.coordinates == [Point(x: 0, y: 1), Point(x: 1, y: 1), Point(x: 0, y: 0)])
        #expect(mesh.corners.map(\.position) == [0, 1, 2])
        #expect(mesh.corners.map(\.coordinate) == [0, 1, 2])
    }

    @Test("UTF-8 でない名前やコメントがあっても読む")
    func other_encodings_are_skipped() throws {
        // 「箱」の Shift_JIS
        var data = Data("o ".utf8) + Data([0x94, 0xA0]) + Data("\n# ".utf8) + Data([0x94, 0xA0])
        data += Data("\nv 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nf 1/1 2/1 3/1\n".utf8)
        #expect(try ModelMesh(obj: data).corners.count == 3)
    }

    private static let points = "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\n"

    private static let broken: [(text: String, error: ModelError)] = [
        ("v 0 0 zero\n", ModelError(.notNumber("zero"), line: 1)),
        ("v 0 0 nan\n", ModelError(.notNumber("nan"), line: 1)),
        ("v 0 0\n", ModelError(.missingValue, line: 1)),
        ("v 0 0 0\nvt 1\n", ModelError(.missingValue, line: 2)),
        (points + "f 1/1 2/1 4/1\n", ModelError(.unknownVertex(4), line: 5)),
        (points + "f 0/1 2/1 3/1\n", ModelError(.unknownVertex(0), line: 5)),
        (points + "f -4/1 2/1 3/1\n", ModelError(.unknownVertex(-4), line: 5)),
        (points + "f 1/2 2/1 3/1\n", ModelError(.unknownCoordinate(2), line: 5)),
        (points + "f 1/1 2/1\n", ModelError(.tooFewCorners(2), line: 5)),
        (points + "f 1 2 3\n", ModelError(.noCoordinate, line: 5)),
        (points + "f 1//1 2//1 3//1\n", ModelError(.noCoordinate, line: 5)),
        (points + "f 1/1 \\\n2/1 \\\n x/1\n", ModelError(.notNumber("x"), line: 5)),
        (points, ModelError(.noFaces)),
        ("", ModelError(.noFaces)),
        ("PK\u{3}\u{4}", ModelError(.noFaces)),
    ]

    @Test("壊れたファイルは、行と理由を付けて断る", arguments: broken)
    func broken_files_are_rejected(text: String, error: ModelError) {
        #expect(throws: error) { try read(text) }
    }

    /// 頂点の並びを、面ごとの OBJ にする。
    private func polygon(_ points: [SIMD3<Double>]) throws -> ModelMesh {
        let lines = points.map { "v \($0.x) \($0.y) \($0.z)" } + ["vt 0 0"]
        return try read((lines + ["f " + (1...points.count).map { "\($0)/1" }.joined(separator: " ")]).joined(separator: "\n"))
    }

    /// 面積の合計が元の多角形と等しければ、三角形は重なりも、形の外へのはみ出しもない。
    @Test("凹んだ多角形も、形の外へはみ出さずに割る", arguments: 0..<6)
    func concave_polygons_are_triangulated(axis: Int) throws {
        // コの字 (面積 7) を、始まりの頂点を変えながら、6 つの向きに立てる
        let shape: [(Double, Double)] = [(0, 0), (3, 0), (3, 3), (2, 3), (2, 1), (1, 1), (1, 3), (0, 3)]
        for shift in shape.indices {
            let points = shape.indices.map { index -> SIMD3<Double> in
                let (x, y) = shape[(index + shift) % shape.count]
                return [
                    SIMD3(x, y, 5), SIMD3(y, x, 5), SIMD3(5, x, y), SIMD3(5, y, x), SIMD3(x, 5, y), SIMD3(y, 5, x),
                ][axis]
            }
            let mesh = try polygon(points)
            #expect(mesh.corners.count == 18)
            #expect(abs(area(mesh) - 7) < 1e-9, "始まり \(shift)")
        }
    }

    @Test("交わる多角形や潰れた多角形でも、読み終える")
    func degenerate_polygons_finish() throws {
        let bow = [SIMD3(0.0, 0, 0), SIMD3(1, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0.5, 2, 0)]
        #expect(try polygon(bow).corners.count == 9)
        #expect(try polygon([SIMD3](repeating: SIMD3(1, 2, 3), count: 6)).corners.count == 12)
    }
}
