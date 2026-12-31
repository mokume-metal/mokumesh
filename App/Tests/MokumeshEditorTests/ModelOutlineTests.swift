// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import Testing

@testable import MokumeshEditor

@Suite("モデルの輪郭")
struct ModelOutlineTests {
    private static let box = [
        "v 0 0 0", "v 1 0 0", "v 1 1 0", "v 0 1 0", "v 0 0 1", "v 1 0 1", "v 1 1 1", "v 0 1 1", "vt 0 0",
        "f 5/1 6/1 7/1 8/1", "f 6/1 2/1 3/1 7/1", "f 8/1 7/1 3/1 4/1", "f 1/1 5/1 8/1 4/1", "f 2/1 1/1 4/1 3/1",
    ]
    private static let bottom = "f 1/1 2/1 6/1 5/1"

    private func outline(_ lines: [String]) throws -> ModelOutline {
        ModelOutline(try ModelMesh(obj: Data(lines.joined(separator: "\n").utf8)))
    }

    @Test("箱は 12 本の辺になり、面を割った対角線は出ない。面の向きがそろっていなくても同じ")
    func box_has_twelve_edges() throws {
        for bottom in [Self.bottom, "f 5/1 6/1 2/1 1/1"] {
            let box = try outline(Self.box + [bottom])
            #expect(box.vertices.count == 8 && box.triangles.count == 12)
            #expect(box.edges.count == 12 && box.corners.count == 8)
            for edge in box.edges {
                let a = box.vertices[edge.a], b = box.vertices[edge.b]
                let differs = [a.x != b.x, a.y != b.y, a.z != b.z]
                #expect(differs.count { $0 } == 1)
            }
        }
    }

    @Test("面ごとに頂点を分けて書いたファイルでも、同じ位置の頂点は 1 つになる")
    func vertices_are_merged_by_position() throws {
        let split = try outline([
            "v 0 0 0", "v 1 0 0", "v 0 1 0", "v 1 0 0", "v 1 1 0", "v 0 1 0", "vt 0 0", "f 1/1 2/1 3/1", "f 4/1 5/1 6/1",
        ])
        #expect(split.vertices.count == 4 && split.edges.count == 4)
    }

    @Test("角の無い滑らかな形では、すべての辺を見せる。多すぎれば間引く")
    func smooth_shapes_show_every_edge() throws {
        /// 縁の無い、輪の形 (ドーナツ)。
        func torus(_ side: Int) -> [String] {
            var lines = ["vt 0 0"]
            for index in 0..<side * side {
                let step = 2 * Double.pi / Double(side)
                let u = Double(index % side) * step, v = Double(index / side) * step
                let radius = 3 + cos(v)
                lines.append("v \(radius * cos(u)) \(sin(v)) \(radius * sin(u))")
            }
            for row in 0..<side {
                for column in 0..<side {
                    let right = (column + 1) % side, below = (row + 1) % side
                    let corners = [row * side + column, row * side + right, below * side + right, below * side + column]
                    lines.append("f " + corners.map { "\($0 + 1)/1" }.joined(separator: " "))
                }
            }
            return lines
        }
        // 四角形 1 つにつき、縦・横・対角線の 3 本
        #expect(try outline(torus(30)).edges.count == 30 * 30 * 3)
        let dense = try outline(torus(100))
        #expect(dense.edges.count <= ModelOutline.edgeLimit && dense.edges.count > ModelOutline.edgeLimit / 2)
        #expect(dense.vertices.count == 100 * 100)
    }

    @Test("どの向きから見ても、箱の全体が像に収まり、上が上になる")
    func orbit_frames_the_model() throws {
        let box = try outline(Self.box + [Self.bottom])
        for yaw in stride(from: -3.0, through: 3, by: 0.5) {
            for pitch in [-Double.pi / 2, -0.5, 0, 0.5, Double.pi / 2] {
                let view = ModelOrbit(yaw: yaw, pitch: pitch).view(of: box.bounds, aspect: 16.0 / 9)
                for vertex in box.vertices {
                    let image = try #require(view.project(vertex))
                    #expect((0...1).contains(image.x) && (0...1).contains(image.y))
                }
                #expect(view.depthRange(of: box.bounds) != nil)
            }
        }
        // +z の正面から見ると、右が +x、上が +y
        let view = ModelOrbit(yaw: 0, pitch: 0).view(of: box.bounds, aspect: 1)
        let origin = try #require(view.project(Point3(x: 0, y: 0, z: 1)))
        #expect(try #require(view.project(Point3(x: 1, y: 0, z: 1))).x > origin.x)
        #expect(try #require(view.project(Point3(x: 0, y: 1, z: 1))).y < origin.y)
    }

    @Test("右へドラッグすると手前が右へ、下へドラッグすると手前が下へ動く")
    func dragging_turns_the_front() throws {
        let bounds = ModelMesh.Bounds(minimum: SIMD3(-1, -1, -1), maximum: SIMD3(1, 1, 1))
        let front = Point3(x: 0, y: 0, z: 1)
        let orbit = ModelOrbit(yaw: 0, pitch: 0)
        let image = try #require(
            orbit.turned(by: Point(x: 0.1, y: 0.1)).view(of: bounds, aspect: 1).project(front))
        #expect(image.x > 0.5 && image.y > 0.5)
        #expect(orbit.turned(by: Point(x: 0, y: 9)).pitch == .pi / 2)
    }

    @Test("隠れた頂点が分かり、重なっていれば見えている方を選ぶ")
    func picking_prefers_visible_vertices() throws {
        let box = try outline(Self.box + [Self.bottom])
        let orbit = ModelOrbit(yaw: .pi / 4, pitch: 0.5)
        let eye = orbit.eye(of: box.bounds), view = orbit.view(of: box.bounds, aspect: 16.0 / 9)
        // 角の正面から見ると、反対側の下の角だけが隠れる
        #expect(box.vertices.filter { box.isHidden($0, from: eye) } == [Point3(x: 0, y: 0, z: 0)])

        let viewport = Viewport(
            model: .init(x: 0, y: 0, width: 1600, height: 900), viewWidth: 820, viewHeight: 500, inset: 10)
        func pick(_ vertex: Point3, radius: Double) throws -> Point3? {
            let image = try #require(view.project(vertex))
            return ModelPick.vertex(
                at: viewport.toView(viewport.model.point(at: image)), in: [box], view: view, eye: eye,
                viewport: viewport, within: radius)
        }
        for vertex in box.vertices { #expect(try pick(vertex, radius: 5) == vertex) }
        // 届く範囲に見えている頂点があれば、近い隠れた頂点より先に選ぶ
        #expect(try pick(Point3(x: 0, y: 0, z: 0), radius: 400) != Point3(x: 0, y: 0, z: 0))
        #expect(
            ModelPick.vertex(
                at: Point(x: 0, y: 0), in: [box], view: view, eye: eye, viewport: viewport, within: 5) == nil)
    }
}
