// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeshMapping
import Testing

@testable import mokumesh

/// 領域と出力の数を変えて、描くのにかかる時間とメモリを測る (`make gpu-time`)。
///
/// 領域の数を変えるほうは 1 行に、内容・領域の数・描いた層の数・GPU の時間 (ms) の最小と中央値と 99 パーセンタイル・確保した
/// メモリの変化 (MB) を出す。値は GPU に依るので、合否には使わない。
///
/// メモリの変化には、どの描き方でも同じだけの負のずれ (1920×1080 の映像 1 枚分ほど) が載る。
/// 値そのものではなく、描き方を変えたときの差を読む。
@MainActor
@Suite(
    "描くのにかかる時間", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["MOKUMESH_GPU_TIME"] != nil, "make gpu-time で測る"))
struct RenderingCostTests {
    enum Content: String, CaseIterable {
        case wall = "壁 1 枚"
        case scene = "壁 + 台ごとの箱 + マスク"
    }

    /// 全部の台で囲んで照らす立体。
    private static let cube = TestSolid.box(.zero, SIMD3(1, 1, 1))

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
        let regions = Self.regions(side: side)
        let layers = try Self.layers(content, regions: regions)
        try measure(content.rawValue, regions: regions, layers: layers, side: side, renderer: renderer)
        let config = MappingConfig(layers: layers, outputs: [.init(display: .init(name: "", id: 0), regions: regions)])
        let blending: Blending = try #require(renderer.blending(for: config, models: [:]))
        try measure(
            "\(content.rawValue) (ブレンド)", regions: regions, layers: layers, side: side, renderer: renderer,
            blending: blending)
    }

    /// 箱のまわりに台を等しい間隔で並べ、どの面も数台で照らす。
    @Test("立体のモデルを、1920×1080 の領域 1・4・9 個で照らす", arguments: [1, 2, 3])
    func solids_are_drawn(side: Int) throws {
        let renderer = try #require(Renderer())
        var regions = Self.regions(side: side)
        for index in regions.indices {
            let angle = Double(index) / Double(regions.count) * 2 * .pi
            let projector = TestProjector(
                eye: SIMD3(0.5 + 2.5 * cos(angle), 1.6, 0.5 + 2.5 * sin(angle)), target: SIMD3(0.5, 0.5, 0.5), focal: 1.4)
            regions[index].view = .init(
                points: Self.cube.vertices.map { .init(model: $0, image: projector.image($0)) })
        }
        let layers = try Self.layers(.wall, regions: regions) + [
            .surface(.init(id: .init("cube"), name: "cube", shape: .model(path: "cube")))
        ]
        let models = ["cube": try Self.cube.model(for: renderer)]
        try measure(
            "壁 1 枚 + 立体", regions: regions, layers: layers, side: side, renderer: renderer, models: models)
        let config = MappingConfig(layers: layers, outputs: [.init(display: .init(name: "", id: 0), regions: regions)])
        let blending: Blending = try #require(renderer.blending(for: config, models: models))
        try measure(
            "壁 1 枚 + 立体 (ブレンド)", regions: regions, layers: layers, side: side, renderer: renderer, models: models,
            blending: blending)
    }

    private func measure(
        _ title: String, regions: [MappingConfig.Region], layers: [MappingConfig.Layer], side: Int, renderer: Renderer,
        models: [String: RenderModel] = [:], blending: Blending? = nil
    ) throws {
        let picture = Picture(route: .generated, width: 1920, height: 1080)
        let frames = ["main": try picture.frame(for: renderer)]
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Renderer.drawablePixelFormat, width: 1920 * side, height: 1080 * side, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))

        let before = renderer.device.currentAllocatedSize
        var times: [Double] = []
        var layerCount = 0
        // 初めの 20 枚は GPU の動作周波数が上がりきらないので数えない
        for index in 0..<320 {
            let cost = try #require(
                renderer.draw(
                    regions: regions, layers: layers, frames: frames, models: models, blending: blending, into: target))
            layerCount = cost.layerCount
            if index >= 20 { times.append(cost.gpuTime * 1000) }
        }
        let memory = Double(renderer.device.currentAllocatedSize - before) / 1_000_000
        times.sort()
        print(
            "| \(title) | \(side * side) | \(layerCount) | "
                + String(
                    format: "%.3f | %.3f | %.3f | %.1f |", times[0], times[times.count / 2],
                    times[times.count * 99 / 100], memory))
    }

    /// 1 回の更新で 1920×1080 の出力を `count` 個描き終えるまでの時間を測る。
    ///
    /// 出力ごとに隣と 200 画素重なる範囲を受け持ち、層は全部の出力で同じものを使う。1 行に、内容・出力の数・
    /// 更新を配る時間 (ms) の中央値・すべての出力の GPU の処理が終わるまでの時間 (ms) の最小と中央値と
    /// 99 パーセンタイルを出す。映像の受け取りと、画面に出るまでの待ちは含まない。
    @Test("1920×1080 の出力を 1・2・4・9 個、1 回の更新で描く", arguments: Content.allCases, [1, 2, 4, 9])
    func outputs_are_updated(content: Content, count: Int) throws {
        let renderer = try #require(Renderer())
        let frame = try Picture(route: .generated, width: 1920, height: 1080).frame(for: renderer)
        let regions = (0..<count).map { index in
            MappingConfig.Region(
                id: .init("region-\(index)"), name: "region-\(index)",
                placement: .init(x: Double(index) * 1720, y: 0, width: 1920, height: 1080),
                keystone: Self.quad([(0.02, 0.01), (0.99, 0.04), (0.97, 0.98), (0.01, 0.96)]))
        }
        let layers = try Self.layers(content, regions: regions)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Renderer.drawablePixelFormat, width: 1920, height: 1080, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private

        let loop = OutputLoop(makeCopier: { renderer.makeFrameCopies().copy }, pull: { ["main": frame] })
        let finished = DispatchSemaphore(value: 0)
        var scenes: [MappingConfig.OutputID: OutputScene] = [:]
        for region in regions {
            let id = MappingConfig.OutputID(region.name)
            nonisolated(unsafe) let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
            let lane = OutputLane(label: region.name) {
                return { update in
                    _ = renderer.draw(
                        regions: update.scene.regions, layers: update.scene.layers, frames: update.frames, into: target)
                    finished.signal()
                }
            }
            lane.setActive(true)
            loop.attach(lane, to: id, on: 1)
            scenes[id] = OutputScene(regions: [region], layers: layers)
        }
        loop.setScreens([1: 60])
        loop.setScenes(scenes)

        var handing: [Double] = [], whole: [Double] = []
        for index in 0..<320 {
            let start = DispatchTime.now().uptimeNanoseconds
            loop.refreshed(1, at: Double(index) / 60)
            let handed = DispatchTime.now().uptimeNanoseconds
            for _ in regions { try #require(finished.wait(timeout: .now() + 10) == .success) }
            let end = DispatchTime.now().uptimeNanoseconds
            // 初めの 20 回は GPU の動作周波数が上がりきらないので数えない
            guard index >= 20 else { continue }
            handing.append(Double(handed - start) / 1_000_000)
            whole.append(Double(end - start) / 1_000_000)
        }
        handing.sort()
        whole.sort()
        print(
            "| 更新 | \(content.rawValue) | \(count) | "
                + String(
                    format: "%.3f | %.3f | %.3f | %.3f |", handing[handing.count / 2], whole[0],
                    whole[whole.count / 2], whole[whole.count * 99 / 100]))
    }
}
