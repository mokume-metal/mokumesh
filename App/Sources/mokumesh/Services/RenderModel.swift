// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeshMapping
import simd

/// GPU に置いたモデル 1 つ。作った後は頂点を書き換えないので、どの thread からも描ける。
final class RenderModel: @unchecked Sendable {
    /// 頂点 1 つ (シェーダの `ModelVertex`)。
    struct Vertex {
        /// 外接箱の中心からの位置。原点から遠いモデルでも、float で細部を失わない。
        var position: MTLPackedFloat3
        /// 面の向き。表裏は決まっていない。
        var normal: MTLPackedFloat3
        /// 面の中の位置 (0〜1、左上が原点)。
        var coordinate: SIMD2<Float>
    }

    /// 三角形の頂点を 3 つずつ並べたもの。
    let vertices: any MTLBuffer
    let vertexCount: Int
    let bounds: ModelMesh.Bounds

    /// GPU に置けなければ `nil`。
    init?(_ mesh: ModelMesh, device: any MTLDevice) {
        bounds = mesh.bounds
        vertexCount = mesh.corners.count
        let length = MemoryLayout<Vertex>.stride * vertexCount
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
        let center = mesh.bounds.center
        let vertices = buffer.contents().bindMemory(to: Vertex.self, capacity: vertexCount)
        for (index, corner) in mesh.corners.enumerated() {
            let position = SIMD3<Float>(mesh.positions[corner.position] - center)
            let normal = SIMD3<Float>(mesh.normals[index])
            let coordinate = mesh.coordinates[corner.coordinate]
            vertices[index] = Vertex(
                position: MTLPackedFloat3Make(position.x, position.y, position.z),
                normal: MTLPackedFloat3Make(normal.x, normal.y, normal.z),
                coordinate: SIMD2(Float(coordinate.x), Float(coordinate.y)))
        }
        buffer.label = "mokumesh.model"
        self.vertices = buffer
    }
}
