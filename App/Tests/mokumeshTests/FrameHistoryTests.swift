// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeshMapping
import Testing

@testable import mokumesh

@MainActor
@Suite(
    "遅らせる映像の写し", .serialized,
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "GPU の無い実行環境ではスキップする"))
struct FrameHistoryTests {
    private static let placement = MappingConfig.Rect(x: 0, y: 0, width: 128, height: 72)

    private static func image(_ frame: SourceFrame, _ renderer: Renderer) throws -> [UInt8] {
        let surface = MappingConfig.Surface(name: "面", covering: placement)
        return try #require(
            renderer.image(
                regions: [.init(name: "PJ", placement: placement)], layers: [.surface(surface)],
                frames: ["main": frame], width: 128, height: 72)
        ).bytes
    }

    @Test("写しは、来た道ごとの読み方も含めて元と同じ絵になり、元の面が上書きされても変わらない", arguments: Picture.Route.allCases)
    func copy_outlives_the_original(route: Picture.Route) throws {
        let renderer = try #require(Renderer())
        let original = try Picture(route: route, width: 128, height: 72, alpha: 180).frame(for: renderer)
        let expected = try Self.image(original, renderer)
        let copies = renderer.makeFrameCopies()
        let copy = try #require(copies.copy(["main": original])["main"])
        // 描き終わるのを待つので、ここから先は写し終わっている
        #expect(try Self.image(copy, renderer) == expected)

        original.texture.replace(
            region: MTLRegionMake2D(0, 0, 128, 72), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 128 * 72 * 4),
            bytesPerRow: 128 * 4)
        #expect(try Self.image(original, renderer) != expected)
        #expect(try Self.image(copy, renderer) == expected)
    }

    @Test("映像の名前ごとに、元の絵を手放して写しだけを持ち、同じ絵は 1 度だけ写す")
    func originals_are_released() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        var copied: [[String]] = []
        var history = FrameHistory { frames in
            copied.append(frames.keys.sorted())
            return frames.mapValues { _ in SourceFrame(generated: texture) }
        }
        weak var released: SourceFrame?
        do {
            let a = SourceFrame(generated: texture), b = SourceFrame(generated: texture)
            released = a
            history.record(["a": a, "b": b, "unused": b], of: ["a", "b"], at: 1, lag: 2)
            let next = SourceFrame(generated: texture)
            // b は同じ絵のまま
            history.record(["a": next, "b": b, "unused": b], of: ["a", "b"], at: 2, lag: 2)
        }
        #expect(copied == [["a", "b"], ["a"]])
        #expect(released == nil)
        weak var forgotten: SourceFrame?
        do {
            let first = history.frames(at: 1, latest: [:]), second = history.frames(at: 2, latest: [:])
            #expect(first["a"] != nil && second["a"] != nil && first["a"] !== second["a"])
            #expect(first["b"] != nil && first["b"] === second["b"])
            #expect(first["unused"] == nil)
            forgotten = first["a"]
        }
        // もう遡らない絵と、使わなくなった映像は忘れる
        history.record([:], of: ["a"], at: 3, lag: 1)
        #expect(forgotten == nil)
        #expect(history.frames(at: 3, latest: [:]).isEmpty)
    }
}
