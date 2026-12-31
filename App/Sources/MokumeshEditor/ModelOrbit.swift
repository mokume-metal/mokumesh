// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping
import simd

/// モデルのペインの見る向き。モデルの中心の周りを回る。y が上。
public struct ModelOrbit: Equatable, Sendable {
    /// 上から見て左回りの角度 (ラジアン)。0 で +z の側から見る。
    public var yaw: Double
    /// 見下ろす角度 (ラジアン)。
    public var pitch: Double

    public init(yaw: Double = 0.6, pitch: Double = 0.45) {
        self.yaw = yaw
        self.pitch = pitch
    }

    /// 像の高さを 1 としたときの焦点距離。
    private static let focal = 2.2

    /// ドラッグで回した向き。差分は像の高さを 1 とし、像の高さだけ動かすと半回転する。真上と真下で止める。
    public func turned(by delta: Point) -> ModelOrbit {
        ModelOrbit(
            yaw: yaw - delta.x * .pi, pitch: min(max(pitch + delta.y * .pi, -.pi / 2), .pi / 2))
    }

    /// 右・下・前の向き。
    private var axes: (right: SIMD3<Double>, down: SIMD3<Double>, forward: SIMD3<Double>) {
        let forward = -SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        let right = SIMD3(cos(yaw), 0, -sin(yaw))
        return (right, simd_cross(forward, right), forward)
    }

    /// 見る位置。箱の全体が、少しの余白を残して像に収まる所。
    public func eye(of bounds: ModelMesh.Bounds) -> Point3 {
        let radius = simd_length(bounds.maximum - bounds.minimum) / 2
        let distance = max(radius, .leastNormalMagnitude) * (1 + 4 * Self.focal * Self.focal).squareRoot() * 1.1
        return Point3(bounds.center - axes.forward * distance)
    }

    /// 箱を見る視点。`aspect` は像の縦横比 (幅 / 高さ)。
    public func view(of bounds: ModelMesh.Bounds, aspect: Double) -> MappingConfig.View {
        let (right, down, forward) = axes
        let eye = eye(of: bounds).position
        let rows = [right * (Self.focal / aspect) + forward / 2, down * Self.focal + forward / 2, forward]
        return MappingConfig.View(
            points: [], matrix: simd_double4x3(rows: rows.map { SIMD4($0.x, $0.y, $0.z, -simd_dot($0, eye)) }))
    }
}

/// モデルのペインの当たり判定。
public enum ModelPick {
    /// ペインの点で選ぶ頂点。`radius` (point) の内で一番近いものを採り、見えている頂点を、手前の面に
    /// 隠れた頂点より先に選ぶ。
    ///
    /// - Parameter viewport: 見せる範囲 (`Viewport.model`) に `view` の像の全体を載せた写し。
    public static func vertex(
        at viewPoint: Point, in outlines: [ModelOutline], view: MappingConfig.View, eye: Point3, viewport: Viewport,
        within radius: Double
    ) -> Point3? {
        var near: [(vertex: Point3, distance: Double)] = []
        for vertex in outlines.lazy.flatMap(\.vertices) {
            guard let image = view.project(vertex) else { continue }
            let point = viewport.toView(viewport.model.point(at: image))
            let dx = point.x - viewPoint.x, dy = point.y - viewPoint.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance <= radius { near.append((vertex, distance)) }
        }
        near.sort { $0.distance < $1.distance }
        // 細かいモデルでは近くに多くの頂点が集まる。隠れているかを調べるのは、近い方の数点で足りる
        let visible = near.prefix(16).first { candidate in
            !outlines.contains { $0.isHidden(candidate.vertex, from: eye) }
        }
        return (visible ?? near.first)?.vertex
    }
}

extension MappingConfig.Rect {
    /// 矩形の中の位置 (0〜1) にある点。
    public func point(at unit: Point) -> Point {
        Point(x: x + unit.x * width, y: y + unit.y * height)
    }
}
