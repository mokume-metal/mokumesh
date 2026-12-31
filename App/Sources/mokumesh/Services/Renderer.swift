// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import IOSurface
import Metal
import MokumeshLink
import MokumeshMapping
import QuartzCore
import os
import simd

/// ステージの層を、領域ごとに半精度の絵へ描き、仕上げて drawable へ書く (ADR-0005 決定 4)。
///
/// 1. 層を並びの順に、線形の半精度の絵 (`pictureFormat`) へ重ねる (乗算済みの over)。面は頂点と UV の
///    三角形で描く (`MappingConfig.Surface.triangles`)。マスクは、覆うところ (多角形の外、反転なら内) を
///    不透明の黒で塗る。over なので下に描いたものだけが隠れ、上の層はその上に重なる
///    (`MappingConfig.layerShown(atRegion:in:)` と同じ結果)。領域に映らない層は描かない
/// 2. `bgra8Unorm_srgb` の drawable へ線形の値で書く (層の色空間は Display P3)。8 bit に丸めるのは
///    ここの 1 回だけ
///
/// ステージの層 (4 隅の面とマスク) は、受け持つ範囲と台形補正で映り、範囲の外には出ない。モデルの面は、
/// 領域の視点 (`MappingConfig.View`) で映り、領域の全体に出る。モデルは先に奥行きだけを描き、手前の面に
/// 隠れない所だけに色を付ける。奥行きは層ごとに消すので、層どうしは奥行きに依らず並びの順に重なる。
///
/// 半精度の絵は、drawable と同じパスの 2 つ目の添付である。仕上げは同じ画素の値を添付から直接読むので、
/// 絵と奥行きはタイルメモリにだけあればよく、メモリへは書き出さない。
///
/// | 来た道 | 読み方 | alpha | 1 行目 |
/// | --- | --- | --- | --- |
/// | 専用の受け渡し | 面を `rgba8Unorm_srgb` で読む (線形で補間される) | straight なので黒の上へ `rgb × a` | 絵の上端 |
/// | Syphon | そのまま読み、断片で sRGB の曲線を外す | 乗算済み (Syphon の慣習) なので `rgb` をそのまま | 絵の下端 (Syphon の規約) なので、読むときに上下を返す |
///
/// どの thread から描いてもよい。出力ごとの列 (`OutputLane`) と、ペインの main thread が同時に描く。
final class Renderer: @unchecked Sendable {
    static let drawablePixelFormat = MTLPixelFormat.bgra8Unorm_srgb
    /// 層を重ねる絵の形式。線形で持つ。
    private static let pictureFormat = MTLPixelFormat.rgba16Float
    private static let depthFormat = MTLPixelFormat.depth32Float

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let surfacePipeline: any MTLRenderPipelineState
    private let finishPipeline: any MTLRenderPipelineState
    private let maskPipeline: any MTLRenderPipelineState
    /// モデルの奥行きだけを描く。
    private let modelDepthPipeline: any MTLRenderPipelineState
    private let modelPipeline: any MTLRenderPipelineState
    /// 奥行きを一番奥に戻す。
    private let depthResetPipeline: any MTLRenderPipelineState
    private let depthUse: DepthUse
    private let sampler: any MTLSamplerState

    /// パスの間だけ使う添付の種類。
    private struct Scratch: Hashable {
        var width: Int
        var height: Int
        var format: MTLPixelFormat
        /// タイルメモリだけに置かず、メモリにも場所を取るか。
        var isBacked: Bool
    }

    /// 奥行きの比べ方と書き方。
    private struct DepthUse {
        /// 比べずに通し、書かない。
        let ignored: any MTLDepthStencilState
        /// 比べずに書く。
        let reset: any MTLDepthStencilState
        /// 一番手前を残す。
        let nearest: any MTLDepthStencilState
        /// 残した一番手前だけを通し、書かない。
        let visible: any MTLDepthStencilState

        init?(device: any MTLDevice) {
            func make(_ compare: MTLCompareFunction, writes: Bool) -> (any MTLDepthStencilState)? {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = compare
                descriptor.isDepthWriteEnabled = writes
                return device.makeDepthStencilState(descriptor: descriptor)
            }
            guard let ignored = make(.always, writes: false), let reset = make(.always, writes: true),
                let nearest = make(.less, writes: true), let visible = make(.lessEqual, writes: false)
            else { return nil }
            self.ignored = ignored
            self.reset = reset
            self.nearest = nearest
            self.visible = visible
        }
    }

    /// 使い回す texture。
    private struct Reused {
        /// 面を包んだ texture。面の識別子で引く。面の組が替わると古いものは使われなくなるので、
        /// 溜まりすぎたら捨てる。
        var textures: [IOSurfaceID: any MTLTexture] = [:]
        /// パスの間だけ使う添付。中身は次に描くときへ残らず、メモリにも場所を取るものは Metal が投入の順に
        /// 使わせるので、同じ大きさの出力を同時に描いても混ざらない。
        var scratches: [Scratch: any MTLTexture] = [:]
    }
    private let reused = OSAllocatedUnfairLock(uncheckedState: Reused())

    /// 領域が drawable の中で占める範囲 (画素)。
    struct RegionFrame {
        var origin: SIMD2<Float>
        var size: SIMD2<Float>
    }

    /// 面の頂点 (`ShapeVertex`)。
    struct SurfaceVertex {
        var stage: SIMD3<Float>
        var input: SIMD3<Float>
    }

    /// 面の頂点に掛ける行列。
    struct SurfaceUniforms {
        var stageToClip: simd_float3x3
        var inputToTexture: simd_float3x3
    }

    /// モデルの頂点に掛ける行列。
    struct ModelUniforms {
        var modelToClip: simd_float4x4
        var coordinateToTexture: simd_float3x3
    }

    /// マスクの断片。頂点 (ステージの画素) は buffer(2) に並べる。
    struct MaskUniforms {
        var regionToStage: simd_float3x3
        var pointCount: UInt32
        /// 1: 内側を覆う
        var inverted: UInt32
    }

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return nil
        }
        self.device = device
        self.queue = queue
        queue.label = "mokumesh.present"
        guard let depthUse = DepthUse(device: device) else { return nil }
        self.depthUse = depthUse
        do {
            let options = MTLCompileOptions()
            // モデルの奥行きと色を別のパイプラインで描くので、頂点の位置を 1 bit も違えない
            options.preserveInvariance = true
            let library = try device.makeLibrary(source: Self.shaderSource, options: options)
            /// - Parameters:
            ///   - fragment: `nil` なら奥行きだけを描く。
            ///   - blended: 断片の出す乗算済みの色を over で重ねる添付。
            ///   - written: 書く添付。残りの添付はそのまま残す。
            func makePipeline(
                vertex: String, fragment: String?, blended: Int, written: Set<Int>
            ) throws -> any MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = fragment.flatMap { library.makeFunction(name: $0) }
                descriptor.depthAttachmentPixelFormat = Self.depthFormat
                for (index, format) in [Self.drawablePixelFormat, Self.pictureFormat].enumerated() {
                    let attachment = descriptor.colorAttachments[index]!
                    attachment.pixelFormat = format
                    attachment.writeMask = written.contains(index) ? .all : []
                    attachment.isBlendingEnabled = index == blended
                    // 乗算済みの色の over は (1, 1 − α)
                    attachment.sourceRGBBlendFactor = .one
                    attachment.sourceAlphaBlendFactor = .one
                    attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            surfacePipeline = try makePipeline(
                vertex: "surfaceVertex", fragment: "surfaceFragment", blended: 1, written: [1])
            maskPipeline = try makePipeline(vertex: "wholeVertex", fragment: "maskFragment", blended: 1, written: [1])
            finishPipeline = try makePipeline(
                vertex: "wholeVertex", fragment: "finishFragment", blended: 0, written: [0, 1])
            modelDepthPipeline = try makePipeline(vertex: "modelVertex", fragment: nil, blended: 1, written: [])
            modelPipeline = try makePipeline(
                vertex: "modelVertex", fragment: "modelFragment", blended: 1, written: [1])
            depthResetPipeline = try makePipeline(vertex: "farVertex", fragment: nil, blended: 1, written: [])
        } catch {
            return nil
        }
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }
        self.sampler = sampler
    }

    /// `layer` の次の drawable に描く。空くまで呼んだ側を待たせる。
    func draw(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        models: [String: RenderModel] = [:], into layer: CAMetalLayer
    ) {
        guard let drawable = layer.nextDrawable() else { return }
        draw(regions: regions, layers: layers, frames: frames, models: models, into: drawable)
    }

    /// 1 枚の drawable に、領域を全部描く。`frames` は映像の名前で、`models` は面に書かれたモデルの場所で引く。
    ///
    /// 描いた絵 (`SourceFrame`) は投入が終わるまで持ち続ける — 持っている間は受け手が面を
    /// 送り手へ返さないので、GPU が読んでいる途中に上書きされない。
    func draw(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        models: [String: RenderModel] = [:], into drawable: any CAMetalDrawable,
        presented: (@Sendable (_ presentedTime: Double, _ frames: [SourceFrame]) -> Void)? = nil
    ) {
        guard let commands = queue.makeCommandBuffer(),
            let used = encode(regions: regions, layers: layers, frames: frames, models: models, into: drawable.texture,
                on: commands)
        else { return }
        let holding = used.frames
        if let presented {
            drawable.addPresentedHandler { drawable in
                presented(drawable.presentedTime, holding)
            }
        }
        commands.present(drawable)
        // 投入が終わるまで絵を持つ。終わったら手放し、最後の持ち手が居なくなった面が送り手へ返る
        commands.addCompletedHandler { _ in _ = holding }
        commands.commit()
    }

    /// 1 枚描くのにかかったもの。
    struct Cost {
        /// 描いた層の数。領域ごとに数える。
        let layerCount: Int
        /// GPU の時間 (秒)。
        let gpuTime: Double
    }

    /// 窓も表示装置も使わずに、画面と同じ処理 (`encode`) で `texture` へ 1 枚描く。描けなければ `nil`。
    ///
    /// GPU が描き終わるまで呼んだ側を待たせるので、画面に出し続ける道では使わない。
    ///
    /// - Parameter texture: 描く先。形式は `drawablePixelFormat`。
    func draw(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        models: [String: RenderModel] = [:], into texture: any MTLTexture
    ) -> Cost? {
        guard let commands = queue.makeCommandBuffer(),
            let used = encode(regions: regions, layers: layers, frames: frames, models: models, into: texture, on: commands)
        else { return nil }
        commands.commit()
        withExtendedLifetime(used.frames) { commands.waitUntilCompleted() }
        guard commands.status == .completed else { return nil }
        return Cost(layerCount: used.layerCount, gpuTime: commands.gpuEndTime - commands.gpuStartTime)
    }

    /// 窓も表示装置も使わずに 1 枚描き、画素を読み戻す。描けなければ `nil`。
    func image(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        models: [String: RenderModel] = [:], width: Int, height: Int
    ) -> ProjectionImage? {
        guard ProjectionImage.sides.contains(width), ProjectionImage.sides.contains(height) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.drawablePixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
            draw(regions: regions, layers: layers, frames: frames, models: models, into: texture) != nil
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return ProjectionImage(width: width, height: height, bytes: bytes)
    }

    /// `target` に領域を全部描く投入を積む。描いた絵 (`frames`) は、投入が終わるまで持ち続ける。
    private func encode(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        models: [String: RenderModel], into target: any MTLTexture, on commands: any MTLCommandBuffer
    ) -> (frames: [SourceFrame], layerCount: Int)? {
        // 頂点が多くてパスを分けて描くことになると、途中の絵を書き出す場所が要る。タイルメモリだけに置くと
        // 投入が失敗する (MTLCommandBufferError.memoryless)。4 隅の面とマスクだけなら、そこまで増えない
        let isBacked = regions.contains { $0.view?.matrix != nil } && layers.contains { $0.surface?.modelPath != nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[1].texture = scratch(
            .init(width: target.width, height: target.height, format: Self.pictureFormat, isBacked: isBacked))
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[1].storeAction = .dontCare
        pass.depthAttachment.texture = scratch(
            .init(width: target.width, height: target.height, format: Self.depthFormat, isBacked: isBacked))
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard pass.colorAttachments[1].texture != nil, pass.depthAttachment.texture != nil,
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        var used: [SourceFrame] = []
        var layerCount = 0

        encoder.setFragmentSamplerState(sampler, index: 0)
        for region in regions {
            guard let scissor = Self.scissor(region.rect, width: target.width, height: target.height),
                let stageToRegion = region.stageToRegion, let regionToStage = region.regionToStage
            else { continue }
            encoder.setScissorRect(scissor)
            let targetSize = SIMD2(Double(target.width), Double(target.height))
            var frame = RegionFrame(
                origin: SIMD2<Float>(SIMD2(region.rect.x, region.rect.y) * targetSize),
                size: SIMD2<Float>(SIMD2(region.rect.width, region.rect.height) * targetSize))
            encoder.setFragmentBytes(&frame, length: MemoryLayout<RegionFrame>.stride, index: 0)
            var regionToPlacement = Self.float(region.placement.fromUnit.inverse * regionToStage)
            encoder.setFragmentBytes(&regionToPlacement, length: MemoryLayout<simd_float3x3>.stride, index: 3)
            encoder.setDepthStencilState(depthUse.ignored)

            for layer in layers {
                if let surface = layer.surface, let path = surface.modelPath {
                    guard surface.visible, let source = frames[surface.stream], let model = models[path],
                        drawModel(model, of: surface, in: region, source: source, on: encoder)
                    else { continue }
                    if !used.contains(where: { $0 === source }) { used.append(source) }
                    layerCount += 1
                    continue
                }
                guard layer.isShown(in: region.placement) else { continue }
                switch layer {
                case .surface(let surface):
                    guard let source = frames[surface.stream], let triangles = surface.triangles,
                        setVertices(
                            triangles.map { SurfaceVertex(stage: SIMD3<Float>($0.stage), input: SIMD3<Float>($0.input)) },
                            on: encoder)
                    else { continue }
                    if !used.contains(where: { $0 === source }) { used.append(source) }
                    var uniforms = SurfaceUniforms(
                        stageToClip: Self.float(Self.regionToClip(region.rect) * stageToRegion),
                        inputToTexture: Self.float(ShapeVertex.inputToTexture(bottomRowFirst: source.bottomRowFirst)))
                    var flags = Self.flags(source)
                    encoder.setRenderPipelineState(surfacePipeline)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<SurfaceUniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&flags, length: MemoryLayout<UInt32>.stride, index: 1)
                    encoder.setFragmentTexture(source.texture, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: triangles.count)
                case .mask(let mask):
                    // ステージの画素は float でも 1 画素の内に収まる (16M 画素まで)
                    let points = mask.points.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
                    guard points.count >= MappingConfig.Mask.minimumPointCount, setPoints(points, on: encoder)
                    else { continue }
                    var uniforms = MaskUniforms(
                        regionToStage: Self.float(regionToStage), pointCount: UInt32(points.count),
                        inverted: mask.inverted ? 1 : 0)
                    encoder.setRenderPipelineState(maskPipeline)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MaskUniforms>.stride, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                layerCount += 1
            }

            encoder.setRenderPipelineState(finishPipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        return (used, layerCount)
    }

    /// モデルの面を 1 つ描く。領域に映らなければ何もせず `false`。
    private func drawModel(
        _ model: RenderModel, of surface: MappingConfig.Surface, in region: MappingConfig.Region, source: SourceFrame,
        on encoder: any MTLRenderCommandEncoder
    ) -> Bool {
        guard let view = region.view, let matrix = view.matrix, let depth = view.depthRange(of: model.bounds),
            let cropped = Homography(corners: surface.input)
        else { return false }
        var uniforms = ModelUniforms(
            modelToClip: Self.modelToClip(
                Self.regionToClip(region.rect) * matrix, origin: model.bounds.center, depth: depth),
            coordinateToTexture: Self.float(
                ShapeVertex.inputToTexture(bottomRowFirst: source.bottomRowFirst) * cropped.matrix))
        var flags = Self.flags(source)

        encoder.setRenderPipelineState(depthResetPipeline)
        encoder.setDepthStencilState(depthUse.reset)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        encoder.setVertexBuffer(model.vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ModelUniforms>.stride, index: 1)
        encoder.setRenderPipelineState(modelDepthPipeline)
        encoder.setDepthStencilState(depthUse.nearest)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: model.vertexCount)

        encoder.setRenderPipelineState(modelPipeline)
        encoder.setDepthStencilState(depthUse.visible)
        encoder.setFragmentBytes(&flags, length: MemoryLayout<UInt32>.stride, index: 1)
        encoder.setFragmentTexture(source.texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: model.vertexCount)
        encoder.setDepthStencilState(depthUse.ignored)
        return true
    }

    /// 映像の読み方。1: 断片で sRGB の曲線を外す / 2: 乗算済み。
    private static func flags(_ source: SourceFrame) -> UInt32 {
        (source.decodesInShader ? 1 : 0) | (source.premultiplied ? 2 : 0)
    }

    /// パスの間だけ使う添付。描く先と同じ大きさで、使い回す。
    private func scratch(_ kind: Scratch) -> (any MTLTexture)? {
        if let texture = reused.withLockUnchecked({ $0.scratches[kind] }) { return texture }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: kind.format, width: kind.width, height: kind.height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = kind.isBacked ? .private : .memoryless
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        reused.withLockUnchecked { reused in
            if reused.scratches.count > 24 { reused.scratches = [:] }
            reused.scratches[kind] = texture
        }
        return texture
    }

    /// 面の頂点を頂点シェーダの buffer(0) に置く。置けなければ `false`。
    private func setVertices(_ vertices: [SurfaceVertex], on encoder: any MTLRenderCommandEncoder) -> Bool {
        let length = MemoryLayout<SurfaceVertex>.stride * vertices.count
        // setVertexBytes は 4 KB まで
        if length <= 4096 {
            encoder.setVertexBytes(vertices, length: length, index: 0)
            return true
        }
        guard let buffer = device.makeBuffer(bytes: vertices, length: length) else { return false }
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        return true
    }

    /// マスクの頂点を断片シェーダの buffer(2) に置く。置けなければ `false`。
    private func setPoints(_ points: [SIMD2<Float>], on encoder: any MTLRenderCommandEncoder) -> Bool {
        let length = MemoryLayout<SIMD2<Float>>.stride * points.count
        // setFragmentBytes は 4 KB まで
        if length <= 4096 {
            encoder.setFragmentBytes(points, length: length, index: 2)
            return true
        }
        guard let buffer = device.makeBuffer(bytes: points, length: length) else { return false }
        encoder.setFragmentBuffer(buffer, offset: 0, index: 2)
        return true
    }

    /// 領域が受け持つ画素。中心が領域に入る画素で、隣り合う領域の間に隙間も重なりも作らない。
    /// 描く先からはみ出した所は除き、1 画素も残らなければ `nil`。
    static func scissor(_ rect: MappingConfig.Rect, width: Int, height: Int) -> MTLScissorRect? {
        func pixels(from low: Double, to high: Double, side: Int) -> Range<Int>? {
            func first(_ edge: Double) -> Int {
                // 隣の領域と同じはずの縁が、計算の誤差で画素の中心の両側に分かれないようにそろえる
                let snapped = (edge * Double(side) * 256).rounded() / 256
                return Int(min(max((snapped - 0.5).rounded(.up), 0), Double(side)))
            }
            let range = first(low)..<max(first(low), first(high))
            return range.isEmpty ? nil : range
        }
        guard let columns = pixels(from: rect.x, to: rect.maxX, side: width),
            let rows = pixels(from: rect.y, to: rect.maxY, side: height)
        else { return nil }
        return MTLScissorRect(x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count)
    }

    /// 領域の中の位置 (0〜1、左上が原点) を、`rect` に置いたときのクリップ座標へ写す行列 (同次座標)。
    private static func regionToClip(_ rect: MappingConfig.Rect) -> simd_double3x3 {
        simd_double3x3(
            columns: (
                SIMD3(rect.width * 2, 0, 0), SIMD3(0, -rect.height * 2, 0), SIMD3(rect.x * 2 - 1, 1 - rect.y * 2, 1)
            ))
    }

    /// モデルの位置 (`origin` からの差) をクリップ座標へ写す行列。
    ///
    /// - Parameters:
    ///   - toClip: モデルの位置 (x, y, z, 1) を、クリップ座標の x・y・w へ写す行列。w は台からの奥行き。
    ///   - depth: 描くものの奥行きの範囲。この範囲を、クリップ座標の z の 0〜1 に割り当てる。
    static func modelToClip(
        _ toClip: simd_double4x3, origin: SIMD3<Double>, depth: ClosedRange<Double>
    ) -> simd_float4x4 {
        // 縁に乗る面が丸めの誤差で切り落とされないよう、範囲を少し広げる
        let near = depth.lowerBound * 0.999, far = depth.upperBound * 1.001
        // z / w = scale + offset / w が、near で 0、far で 1 になる
        let scale = far / (far - near), offset = -near * scale
        func column(_ c: SIMD3<Double>, constant: Double) -> SIMD4<Float> {
            SIMD4<Float>(SIMD4(c.x, c.y, scale * c.z + constant, c.z))
        }
        let columns = toClip.columns
        return simd_float4x4(
            columns: (
                column(columns.0, constant: 0), column(columns.1, constant: 0), column(columns.2, constant: 0),
                column(toClip * SIMD4(origin.x, origin.y, origin.z, 1), constant: offset)
            ))
    }

    private static func float(_ matrix: simd_double3x3) -> simd_float3x3 {
        simd_float3x3(
            columns: (SIMD3<Float>(matrix.columns.0), SIMD3<Float>(matrix.columns.1), SIMD3<Float>(matrix.columns.2)))
    }

    /// 専用の受け渡しの面を、`rgba8Unorm_srgb` の texture に包む。面の識別子で覚えておく。
    func texture(for frame: LinkFrame) -> (any MTLTexture)? {
        let id = IOSurfaceGetID(frame.surface)
        if let texture = reused.withLockUnchecked({ $0.textures[id] }), texture.width == frame.width, texture.height == frame.height {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: frame.width, height: frame.height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: frame.surface, plane: 0)
        else { return nil }
        reused.withLockUnchecked { reused in
            if reused.textures.count > 12 { reused.textures = [:] }
            reused.textures[id] = texture
        }
        return texture
    }

    private static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct RegionFrame {
            float2 origin;
            float2 size;
        };

        struct SurfaceVertex {
            float3 stage;
            float3 input;
        };

        struct SurfaceUniforms {
            float3x3 stageToClip;
            float3x3 inputToTexture;
        };

        struct ModelVertex {
            packed_float3 position;
            float2 coordinate;
        };

        struct ModelUniforms {
            float4x4 modelToClip;
            float3x3 coordinateToTexture;
        };

        struct MaskUniforms {
            float3x3 regionToStage;
            uint pointCount;
            uint inverted;
        };

        // 添付は 0 が drawable、1 が層を重ねる絵
        struct Layered {
            float4 picture [[color(1)]];
        };

        struct Finished {
            float4 drawable [[color(0)]];
            float4 picture [[color(1)]];
        };

        static float3 decodeSRGB(float3 c) {
            return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
        }

        // 画素の、領域の中の位置 (0〜1)
        static float2 regionPoint(float4 position, constant RegionFrame &frame) {
            return saturate((position.xy - frame.origin) / frame.size);
        }

        // 受け持つ範囲の中か。ステージの層は、この外には映らない
        static bool isInPlacement(
            float4 position, constant RegionFrame &frame, constant float3x3 &regionToPlacement) {
            float3 placement = regionToPlacement * float3(regionPoint(position, frame), 1);
            return placement.z > 0 && all(placement.xy >= 0) && all(placement.xy <= placement.z);
        }

        // 映像を読み、線形で乗算済みの色にする
        static float4 readSource(texture2d<float> source, sampler linear, float3 texel, uint flags) {
            float4 color = source.sample(linear, texel.xy / texel.z);
            if (flags & 1) color.rgb = decodeSRGB(color.rgb);
            return float4((flags & 2) ? color.rgb : color.rgb * color.a, color.a);
        }

        struct SurfaceVaryings {
            float4 position [[position]];
            float3 texel;
        };

        vertex SurfaceVaryings surfaceVertex(
            uint id [[vertex_id]], constant SurfaceVertex *vertices [[buffer(0)]],
            constant SurfaceUniforms &u [[buffer(1)]]) {
            // 遠近は w に残す。UV の補間がこれに合わせて補正され、投影の後ろへ回る所は切り落とされる
            float3 clip = u.stageToClip * vertices[id].stage;
            SurfaceVaryings out;
            out.position = float4(clip.xy, 0, clip.z);
            out.texel = u.inputToTexture * vertices[id].input;
            return out;
        }

        fragment Layered surfaceFragment(
            SurfaceVaryings in [[stage_in]], constant RegionFrame &frame [[buffer(0)]],
            constant uint &flags [[buffer(1)]], constant float3x3 &regionToPlacement [[buffer(3)]],
            texture2d<float> source [[texture(0)]], sampler linear [[sampler(0)]]) {
            float4 over = readSource(source, linear, in.texel, flags);
            return { isInPlacement(in.position, frame, regionToPlacement) ? over : float4(0) };
        }

        struct ModelVaryings {
            float4 position [[position, invariant]];
            float3 texel;
        };

        vertex ModelVaryings modelVertex(
            uint id [[vertex_id]], device const ModelVertex *vertices [[buffer(0)]],
            constant ModelUniforms &u [[buffer(1)]]) {
            ModelVaryings out;
            out.position = u.modelToClip * float4(float3(vertices[id].position), 1);
            out.texel = u.coordinateToTexture * float3(vertices[id].coordinate, 1);
            return out;
        }

        fragment Layered modelFragment(
            ModelVaryings in [[stage_in]], constant uint &flags [[buffer(1)]],
            texture2d<float> source [[texture(0)]], sampler linear [[sampler(0)]]) {
            return { readSource(source, linear, in.texel, flags) };
        }

        struct WholeVaryings {
            float4 position [[position]];
        };

        // 描く先の全面。領域の画素だけに絞るのは scissor
        vertex WholeVaryings wholeVertex(uint id [[vertex_id]]) {
            return { float4(float2(id & 1, id >> 1) * 2 - 1, 0, 1) };
        }

        // 描く先の全面で、奥行きは一番奥
        vertex WholeVaryings farVertex(uint id [[vertex_id]]) {
            return { float4(float2(id & 1, id >> 1) * 2 - 1, 1, 1) };
        }

        // 多角形の内側か (偶奇の規則)。Polygon.contains (MokumeshMapping) と同じ
        static bool insidePolygon(constant float2 *points, uint count, float2 p) {
            bool inside = false;
            float2 previous = points[count - 1];
            for (uint i = 0; i < count; i++) {
                float2 current = points[i];
                if ((current.y > p.y) != (previous.y > p.y)) {
                    float x = (previous.x - current.x) * (p.y - current.y) / (previous.y - current.y) + current.x;
                    if (p.x < x) inside = !inside;
                }
                previous = current;
            }
            return inside;
        }

        // 覆うところを不透明の黒で塗る。over なので下に描いたものだけが隠れる
        fragment Layered maskFragment(
            WholeVaryings in [[stage_in]], constant RegionFrame &frame [[buffer(0)]],
            constant MaskUniforms &u [[buffer(1)]], constant float2 *points [[buffer(2)]],
            constant float3x3 &regionToPlacement [[buffer(3)]]) {
            float3 stage = u.regionToStage * float3(regionPoint(in.position, frame), 1);
            bool inside = insidePolygon(points, u.pointCount, stage.xy / stage.z);
            if (inside != (u.inverted != 0) || !isInPlacement(in.position, frame, regionToPlacement)) {
                discard_fragment();
            }
            return { float4(0, 0, 0, 1) };
        }

        // 重ね終えた絵を drawable へ書き、次の領域のために絵を空に戻す
        fragment Finished finishFragment(float4 picture [[color(1)]]) {
            return { picture, float4(0) };
        }
        """
}
