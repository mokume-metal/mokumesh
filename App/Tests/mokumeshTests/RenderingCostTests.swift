// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeshMapping
import Testing

@testable import mokumesh

/// 領域の数を変えて、1 枚描くのにかかる GPU の時間とメモリを測る (`make gpu-time`)。
///
/// 値は GPU に依るので、合否には使わない。
@MainActor
@Suite(
    "描くのにかかる時間", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["MOKUMESH_GPU_TIME"] != nil, "make gpu-time で測る"))
struct RenderingCostTests {
    enum Content: String, CaseIterable {
        case wall = "壁 1 枚"
        case scene = "壁 + 台ごとの箱 + マスク"
    }

    private static func quad(_ points: [(Double, Double)]) -> [Point] { points.map { Point(x: $0.0, y: $0.1) } }

    /// 1920×1080 の台を、200 画素ずつ重ねて `side` × `side` に並べる。出力 1 つをその数に等分する。
    private static func regions(side: Int) -> [MappingConfig.Region] {
        (0..<side * side).map { index in
            let column = Double(index % side), row = Double(index / side)
            return .init(
                id: .init("region-\(index)"), name: "region-\(index)",
                rect: .init(
                    x: column / Double(side), y: row / Double(side), width: 1 / Double(side), height: 1 / Double(side)),
                placement: .init(x: column * 1720, y: row * 880, width: 1920, height: 1080),
                keystone: quad([(0.02, 0.01), (0.99, 0.04), (0.97, 0.98), (0.01, 0.96)]))
        }
    }

    private static func layers(_ content: Content, regions: [MappingConfig.Region]) throws -> [MappingConfig.Layer] {
        let stage = try #require(
            MappingConfig(outputs: [.init(display: .init(name: "", id: 0), regions: regions)]).stageBounds)
        let wall = MappingConfig.Layer.surface(.init(id: .init("wall"), name: "wall", covering: stage))
        guard content == .scene else { return [wall] }
        // 箱とマスクは、隣の台と重ならない所に置く
        let boxes = regions.enumerated().map { index, region in
            MappingConfig.Layer.surface(
                .init(
                    id: .init("box-\(index)"), name: "box",
                    corners: quad([(500, 260), (1400, 330), (1350, 800), (420, 760)]).map {
                        Point(x: $0.x + region.placement.x, y: $0.y + region.placement.y)
                    }))
        }
        let door = MappingConfig.Layer.mask(
            .init(
                id: .init("door"), name: "door", inverted: true,
                points: quad([(600, 400), (900, 400), (900, 700), (600, 700)])))
        return [wall] + boxes + [door]
    }

    @Test("1920×1080 の領域を 1・4・9 個描く", arguments: Content.allCases, [1, 2, 3])
    func regions_are_drawn(content: Content, side: Int) throws {
        let renderer = try #require(Renderer())
        let picture = Picture(route: .generated, width: 1920, height: 1080)
        let frames = ["main": try picture.frame(for: renderer)]
        let regions = Self.regions(side: side)
        let layers = try Self.layers(content, regions: regions)
        func makeTarget(width: Int, height: Int) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Renderer.drawablePixelFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            return try #require(renderer.device.makeTexture(descriptor: descriptor))
        }
        let target = try makeTarget(width: 1920 * side, height: 1080 * side)

        // 映像を送るのに使ったメモリが、測る間に返らないよう、先に小さく描いて片付けさせる
        let small = try makeTarget(width: 64, height: 36)
        for _ in 0..<20 { _ = renderer.draw(regions: regions, layers: layers, frames: frames, into: small) }
        let before = renderer.device.currentAllocatedSize
        var times: [Double] = []
        var layerCount = 0
        // 初めの 20 枚は GPU の動作周波数が上がりきらないので数えない
        for index in 0..<320 {
            let cost = try #require(renderer.draw(regions: regions, layers: layers, frames: frames, into: target))
            layerCount = cost.layerCount
            if index >= 20 { times.append(cost.gpuTime * 1000) }
        }
        let memory = Double(renderer.device.currentAllocatedSize - before) / 1_000_000
        times.sort()
        print(
            "| \(content.rawValue) | \(side * side) | \(layerCount) | "
                + String(
                    format: "%.3f | %.3f | %.3f | %.1f |", times[0], times[times.count / 2],
                    times[times.count * 99 / 100], memory))
    }
}
