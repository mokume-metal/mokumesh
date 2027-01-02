// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import IOSurface
import Metal
import MokumeshLink
import MokumeshMapping
import Testing
import simd

@testable import mokumesh

/// 検査に使う映像 1 枚。画素の値は式で決まる。
///
/// 赤と緑は 32 画素で 0 から 255 まで上がって下がる波で、隣の画素と 8 段違う。位置が 1 画素の
/// 数分の 1 ずれるだけで、許す差 (1 段) を越える。青は斜めにゆっくり上がり、波のどの周期かを分ける。
struct Picture {
    /// 映像が来た道。道ごとに `Renderer` の読み方が違う (`Renderer` の冒頭の表)。
    enum Route: CaseIterable {
        case generated, link, syphon, sketch
    }

    let route: Route
    let width: Int
    let height: Int
    /// 色を入れ替えて、別の映像と見分けられるようにする。
    var swapped = false
    /// 不透明度 (0〜255)。
    var alpha = 255

    /// 絵の左上から数えた画素の、sRGB の曲線が掛かった straight な値 (0〜255)。
    private func color(_ x: Int, _ y: Int) -> SIMD3<Int> {
        func wave(_ position: Int) -> Int {
            let phase = position % 64
            return min((phase < 32 ? phase : 64 - phase) * 8, 255)
        }
        let slow = (x + y) * 255 / (width + height)
        return swapped ? SIMD3(slow, wave(y + 16), wave(x)) : SIMD3(wave(x), wave(y), slow)
    }

    /// texture に置く 4 バイト。専用の受け渡しだけが straight で、ほかは乗算済み。
    private func stored(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let straight = color(x, y)
        let value = route == .link ? straight : (straight &* alpha) / 255
        return SIMD4(UInt8(value.x), UInt8(value.y), UInt8(value.z), UInt8(alpha))
    }

    // MARK: - 計算で読む

    /// 絵の中の位置 (0〜1、左上が原点) の色。線形で、乗算済み。
    ///
    /// 4 つの画素を線形に補間し、縁の外は縁の画素を延ばす。Syphon だけは、曲線が掛かったまま
    /// 補間してから外す。
    func sample(_ point: Point) -> SIMD4<Double> {
        let x = point.x * Double(width) - 0.5
        let y = point.y * Double(height) - 0.5
        let left = Int(x.rounded(.down)), top = Int(y.rounded(.down))
        func texel(_ dx: Int, _ dy: Int) -> SIMD4<Double> {
            let value = stored(min(max(left + dx, 0), width - 1), min(max(top + dy, 0), height - 1))
            let unit = SIMD4(Double(value.x), Double(value.y), Double(value.z), Double(value.w)) / 255
            return route == .syphon ? unit : Self.decoded(unit)
        }
        func mix(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ t: Double) -> SIMD4<Double> { a + (b - a) * t }
        let fx = x - Double(left), fy = y - Double(top)
        var color = mix(mix(texel(0, 0), texel(1, 0), fx), mix(texel(0, 1), texel(1, 1), fx), fy)
        if route == .syphon { color = Self.decoded(color) }
        if route == .link { color = SIMD4(color.x * color.w, color.y * color.w, color.z * color.w, color.w) }
        return color
    }

    /// 色から sRGB の曲線を外す。不透明度はそのまま。
    private static func decoded(_ color: SIMD4<Double>) -> SIMD4<Double> {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return SIMD4(linear(color.x), linear(color.y), linear(color.z), color.w)
    }

    /// 線形の値に sRGB の曲線を掛けた、0〜255 の値。
    static func encoded(_ c: Double) -> Int {
        let value = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        return Int((min(max(value, 0), 1) * 255).rounded())
    }

    // MARK: - Renderer に渡す

    /// 本物と同じ形の 1 枚にする。
    @MainActor
    func frame(for renderer: Renderer) throws -> SourceFrame {
        if route == .link { return try linkFrame(for: renderer) }
        if route == .sketch { return try sketchFrame(for: renderer) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: route == .syphon ? .rgba8Unorm : .rgba8Unorm_srgb, width: width, height: height,
            mipmapped: false)
        descriptor.usage = .shaderRead
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        // Syphon の面は 1 行目が絵の下端
        var pixels: [SIMD4<UInt8>] = []
        for row in 0..<height {
            let y = route == .syphon ? height - 1 - row : row
            for x in 0..<width { pixels.append(stored(x, y)) }
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return route == .syphon
            ? SourceFrame(syphon: texture, arrivedHostTime: 0) : SourceFrame(generated: texture)
    }

    /// 作品の絵と同じ形 (線形の半精度・乗算済み) の 1 枚。繋ぎ方は `SketchTests` が確かめる。
    @MainActor
    private func sketchFrame(for renderer: Renderer) throws -> SourceFrame {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        var pixels: [SIMD4<Float16>] = []
        for y in 0..<height {
            for x in 0..<width {
                let value = stored(x, y)
                let color = Self.decoded(
                    SIMD4(Double(value.x), Double(value.y), Double(value.z), Double(value.w)) / 255)
                pixels.append(SIMD4(Float16(color.x), Float16(color.y), Float16(color.z), Float16(color.w)))
            }
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 8)
        // 読み方 (乗算済み・1 行目が上端・曲線なし) は、アプリが作った絵と同じ
        return SourceFrame(generated: texture)
    }

    /// 専用の受け渡しを、同じプロセスの送り手と受け手の間で 1 枚通す。
    @MainActor
    private func linkFrame(for renderer: Renderer) throws -> SourceFrame {
        let channel = "test-\(UUID().uuidString)"
        let receiver = try LinkReceiver(channel: channel)
        defer { receiver.close() }
        let sender = try LinkSender(channel: channel, stream: "main")
        defer { sender.close() }
        let ready = Self.waitUntil {
            sender.prepare(width: width, height: height, format: .rgba8DisplayP3, now: .distantFuture)
            return sender.isReady
        }
        try #require(ready, "受け手から面が届かない")
        let slot = try #require(sender.acquire())
        IOSurfaceLock(slot.surface, [], nil)
        let base = IOSurfaceGetBaseAddress(slot.surface)
        let rowBytes = IOSurfaceGetBytesPerRow(slot.surface)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: SIMD4<UInt8>.self)
            for x in 0..<width { row[x] = stored(x, y) }
        }
        IOSurfaceUnlock(slot.surface, [], nil)
        sender.publish(slot, frame: 1, time: 0, handedHostTime: HostTime.now())
        var arrived: LinkFrame?
        _ = Self.waitUntil {
            arrived = receiver.latest(stream: "main")
            return arrived != nil
        }
        let link = try #require(arrived, "絵が届かない")
        return SourceFrame(link: link, texture: try #require(renderer.texture(for: link)))
    }

    /// 条件が満ちるまで待つ。待つ側が期限を持ち、越えたら false を返す。
    private static func waitUntil(seconds: Double = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return condition()
    }
}

/// 投影の絵を、設定から倍精度で計算する。`Renderer` の絵の正しさを決める物差し。
///
/// 同じ間違いを両方がして通らないよう、`Renderer` が使う行列 (`MappingConfig.mapping`) も `Homography` も
/// 使わない。4 点どうしの射影変換を直接求め、内外は `CGPath` で見る。モデルは、台 (`TestProjector`) から
/// 画素へ向かう光線が最初に当たる三角形を探す。領域は重ならない前提で、マスクは不透明の黒として重ねる
/// (ADR-0002)。
struct ProjectionReference {
    /// 位置に重なるもの 1 つ。
    struct Piece: Equatable {
        /// 層の添字。
        var layer: Int
        /// モデルの中の三角形。ほかの層では 0。
        var part = 0
    }

    private struct PlacedRegion {
        /// 絵の中の範囲と、受け持つ範囲が映る四角形 (どちらも絵の画素)。
        var frame: CGPath
        var lit: CGPath
        var toStage: simd_double3x3
        var layers: [PlacedLayer]
        var projector: TestProjector?
        var toUnit: simd_double3x3
        /// ステージの点で、映す明るさに掛ける重み。
        var weight: (Point) -> Double
    }

    private enum PlacedLayer {
        case surface(index: Int, outline: CGPath, toPicture: simd_double3x3, picture: Picture)
        case mask(index: Int, outline: CGPath, inverted: Bool)
        case model(index: Int, solid: TestSolid, toPicture: simd_double3x3, picture: Picture)
    }

    private let regions: [PlacedRegion]

    init(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], pictures: [String: Picture], width: Int,
        height: Int, projectors: [MappingConfig.RegionID: TestProjector] = [:], solids: [String: TestSolid] = [:],
        blended: Bool = false
    ) {
        /// 近い方の縁までの距離の、縦と横の積の 2 乗。台形補正が領域の中に収まり、モデルの無い設定だけで使う。
        func reach(_ rect: MappingConfig.Rect, _ point: Point) -> Double {
            let x = min(point.x - rect.x, rect.x + rect.width - point.x)
            let y = min(point.y - rect.y, rect.y + rect.height - point.y)
            return x > 0 && y > 0 ? pow(x * y, 2) : 0
        }

        let placed: [PlacedLayer] = layers.enumerated().compactMap { index, layer in
            switch layer {
            case .surface(let surface):
                guard surface.visible, let picture = pictures[surface.stream] else { return nil }
                if let path = surface.modelPath {
                    return solids[path].map {
                        .model(
                            index: index, solid: $0,
                            toPicture: Self.projection(from: MappingConfig.Quad.unit, to: surface.input),
                            picture: picture)
                    }
                }
                return .surface(
                    index: index, outline: Self.path(surface.corners),
                    toPicture: Self.projection(from: surface.corners, to: surface.input), picture: picture)
            case .mask(let mask):
                guard mask.visible else { return nil }
                return .mask(index: index, outline: Self.path(mask.points), inverted: mask.inverted)
            }
        }
        self.regions = regions.map { region in
            func onImage(_ point: Point) -> Point {
                Point(
                    x: (region.rect.x + point.x * region.rect.width) * Double(width),
                    y: (region.rect.y + point.y * region.rect.height) * Double(height))
            }
            let lit = region.keystone.map(onImage)
            let frame = MappingConfig.Quad.unit.map(onImage)
            return PlacedRegion(
                frame: Self.path(frame), lit: Self.path(lit),
                toStage: Self.projection(from: lit, to: MappingConfig.Quad.corners(of: region.placement)),
                layers: placed, projector: projectors[region.id],
                toUnit: Self.projection(from: frame, to: MappingConfig.Quad.unit),
                weight: { point in
                    let sum = regions.reduce(0) { $0 + reach($1.placement, point) }
                    return blended && sum > 0 ? reach(region.placement, point) / sum : 1
                })
        }
    }

    /// 絵の中の位置に重なるもの (下から順)。
    func covering(_ x: Double, _ y: Double) -> [Piece] {
        trace(x, y).map(\.piece)
    }

    /// 絵の中の位置の、赤・緑・青 (sRGB の曲線が掛かった 0〜255)。
    func color(_ x: Double, _ y: Double) -> SIMD3<Int> {
        var color = SIMD3<Double>.zero
        for (_, over) in trace(x, y) {
            color = SIMD3(over.x, over.y, over.z) + color * (1 - over.w)
        }
        if let region = regions.first(where: { $0.frame.contains(CGPoint(x: x, y: y)) }) {
            color *= region.weight(Self.apply(region.toStage, Point(x: x, y: y)))
        }
        return SIMD3(Picture.encoded(color.x), Picture.encoded(color.y), Picture.encoded(color.z))
    }

    private func trace(_ x: Double, _ y: Double) -> [(piece: Piece, over: SIMD4<Double>)] {
        let position = CGPoint(x: x, y: y)
        guard let region = regions.first(where: { $0.frame.contains(position) }) else { return [] }
        // ステージの層は、受け持つ範囲の外には映らない
        let isLit = region.lit.contains(position)
        let stage = Self.apply(region.toStage, Point(x: x, y: y))
        let onStage = CGPoint(x: stage.x, y: stage.y)
        return region.layers.compactMap { layer in
            switch layer {
            case .surface(let index, let outline, let toPicture, let picture):
                guard isLit, outline.contains(onStage) else { return nil }
                return (Piece(layer: index), picture.sample(Self.apply(toPicture, stage)))
            case .mask(let index, let outline, let inverted):
                guard isLit, outline.contains(onStage, using: .evenOdd) == inverted else { return nil }
                return (Piece(layer: index), SIMD4(0, 0, 0, 1))
            case .model(let index, let solid, let toPicture, let picture):
                guard let projector = region.projector,
                    let hit = solid.hit(from: projector, at: Self.apply(region.toUnit, Point(x: x, y: y)))
                else { return nil }
                return (Piece(layer: index, part: hit.part), picture.sample(Self.apply(toPicture, hit.coordinate)))
            }
        }
    }

    // MARK: - 図形

    private static func path(_ points: [Point]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
        path.closeSubpath()
        return path
    }

    private static func apply(_ matrix: simd_double3x3, _ point: Point) -> Point {
        let projected = matrix * SIMD3(point.x, point.y, 1)
        return Point(x: projected.x / projected.z, y: projected.y / projected.z)
    }

    /// 4 点を、同じ順の 4 点へ写す射影変換。射影平面の基底の取り替えで求める。
    private static func projection(from: [Point], to: [Point]) -> simd_double3x3 {
        /// 3 つの基底と (1, 1, 1) を、4 点へ写す行列。
        func basis(_ points: [Point]) -> simd_double3x3 {
            let p = points.map { SIMD3($0.x, $0.y, 1) }
            let columns = simd_double3x3(columns: (p[0], p[1], p[2]))
            let scale = columns.inverse * p[3]
            return simd_double3x3(columns: (p[0] * scale.x, p[1] * scale.y, p[2] * scale.z))
        }
        return basis(to) * basis(from).inverse
    }
}
