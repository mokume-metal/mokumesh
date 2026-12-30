// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import IOSurface
import Metal
import MokumeshLink
import MokumeshMapping
import QuartzCore
import simd

/// ステージの面を、領域ごとに drawable へ描く (ADR-0002)。
///
/// 面ごとに領域の矩形をそのまま覆う四角形を描き、断片ごとに「領域 → 受け持つ範囲 → 面 →
/// 切り取り」の射影変換で絵の座標を求めて取る (`MappingConfig.mapping`)。受け持つ範囲の外と
/// 面の外は描かず、下の層を残す。層は並びの順に重ねる (乗算済みの over)。
/// マスクは、覆うところ (多角形の外、反転なら内) を不透明の黒で塗る。over なので下に描いたものだけが
/// 隠れ、上の層はその上に重なる (`MappingConfig.layerShown(atRegion:in:)` と同じ結果)。`bgra8Unorm_srgb` の drawable へ線形の値で書く
/// (層の色空間は Display P3)。
///
/// | 来た道 | 読み方 | alpha | 1 行目 |
/// | --- | --- | --- | --- |
/// | 専用の受け渡し | 面を `rgba8Unorm_srgb` で読む (線形で補間される) | straight なので黒の上へ `rgb × a` | 絵の上端 |
/// | Syphon | そのまま読み、断片で sRGB の曲線を外す | 乗算済み (Syphon の慣習) なので `rgb` をそのまま | 絵の下端 (Syphon の規約) なので、切り取った後の位置の上下を返す |
@MainActor
final class Renderer {
    static let drawablePixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let maskPipeline: any MTLRenderPipelineState
    private let sampler: any MTLSamplerState
    /// 面を包んだ texture。面の識別子で引く。面の組が替わると古いものは使われなくなるので、
    /// 溜まりすぎたら捨てる。
    private var textures: [IOSurfaceID: any MTLTexture] = [:]

    /// 頂点: 領域を drawable のどこに置くか。
    struct RegionFrame {
        var regionOrigin: SIMD2<Float>
        var regionSize: SIMD2<Float>
        var drawableSize: SIMD2<Float>
    }

    /// 面の断片。
    struct SurfaceUniforms {
        var regionToPlacement: simd_float3x3
        var regionToSurface: simd_float3x3
        var surfaceToTexture: simd_float3x3
        /// 1: 断片で sRGB の曲線を外す / 2: 乗算済み
        var flags: UInt32
    }

    /// マスクの断片。頂点 (ステージの画素) は buffer(1) に並べる。
    struct MaskUniforms {
        var regionToPlacement: simd_float3x3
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
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            func makePipeline(fragment: String) throws -> any MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "mapVertex")
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                descriptor.colorAttachments[0].pixelFormat = Self.drawablePixelFormat
                // 断片は乗算済みの色を返すので、over は (1, 1 − α)
                let blend = descriptor.colorAttachments[0]!
                blend.isBlendingEnabled = true
                blend.sourceRGBBlendFactor = .one
                blend.sourceAlphaBlendFactor = .one
                blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
                blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            pipeline = try makePipeline(fragment: "mapFragment")
            maskPipeline = try makePipeline(fragment: "maskFragment")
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

    /// 1 枚の drawable に、領域を全部描く。`frames` は映像の名前で引く。
    ///
    /// 描いた絵 (`SourceFrame`) は投入が終わるまで持ち続ける — 持っている間は受け手が面を
    /// 送り手へ返さないので、GPU が読んでいる途中に上書きされない。
    func draw(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        into layer: CAMetalLayer,
        presented: (@Sendable (_ presentedTime: Double, _ frames: [SourceFrame]) -> Void)? = nil
    ) {
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer(),
            let used = encode(regions: regions, layers: layers, frames: frames, into: drawable.texture, on: commands)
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
        into texture: any MTLTexture
    ) -> Cost? {
        guard let commands = queue.makeCommandBuffer(),
            let used = encode(regions: regions, layers: layers, frames: frames, into: texture, on: commands)
        else { return nil }
        commands.commit()
        withExtendedLifetime(used.frames) { commands.waitUntilCompleted() }
        guard commands.status == .completed else { return nil }
        return Cost(layerCount: used.layerCount, gpuTime: commands.gpuEndTime - commands.gpuStartTime)
    }

    /// 窓も表示装置も使わずに 1 枚描き、画素を読み戻す。描けなければ `nil`。
    func image(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        width: Int, height: Int
    ) -> ProjectionImage? {
        guard ProjectionImage.sides.contains(width), ProjectionImage.sides.contains(height) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.drawablePixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
            draw(regions: regions, layers: layers, frames: frames, into: texture) != nil
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return ProjectionImage(width: width, height: height, bytes: bytes)
    }

    /// `target` に領域を全部描く投入を積む。描いた絵 (`frames`) は、投入が終わるまで持ち続ける。
    private func encode(
        regions: [MappingConfig.Region], layers: [MappingConfig.Layer], frames: [String: SourceFrame],
        into target: any MTLTexture, on commands: any MTLCommandBuffer
    ) -> (frames: [SourceFrame], layerCount: Int)? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let drawableSize = SIMD2(Float(target.width), Float(target.height))
        var used: [SourceFrame] = []
        var layerCount = 0

        encoder.setFragmentSamplerState(sampler, index: 0)
        for region in regions {
            var placement = RegionFrame(
                regionOrigin: SIMD2(Float(region.rect.x), Float(region.rect.y)) * drawableSize,
                regionSize: SIMD2(Float(region.rect.width), Float(region.rect.height)) * drawableSize,
                drawableSize: drawableSize)
            encoder.setVertexBytes(&placement, length: MemoryLayout<RegionFrame>.stride, index: 0)
            for layer in layers {
                switch layer {
                case .surface(let surface):
                    guard surface.visible, let frame = frames[surface.stream],
                        let mapping = MappingConfig.mapping(surface: surface, region: region)
                    else { continue }
                    if !used.contains(where: { $0 === frame }) { used.append(frame) }
                    var uniforms = SurfaceUniforms(
                        regionToPlacement: Self.float(mapping.regionToPlacement),
                        regionToSurface: Self.float(mapping.regionToSurface),
                        surfaceToTexture: Self.float(mapping.surfaceToTexture(bottomRowFirst: frame.bottomRowFirst)),
                        flags: (frame.decodesInShader ? 1 : 0) | (frame.premultiplied ? 2 : 0))
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SurfaceUniforms>.stride, index: 0)
                    encoder.setFragmentTexture(frame.texture, index: 0)
                case .mask(let mask):
                    guard mask.visible, mask.points.count >= MappingConfig.Mask.minimumPointCount,
                        let mapping = MappingConfig.mapping(mask: mask, region: region)
                    else { continue }
                    var uniforms = MaskUniforms(
                        regionToPlacement: Self.float(mapping.regionToPlacement),
                        regionToStage: Self.float(mapping.regionToStage),
                        pointCount: UInt32(mask.points.count), inverted: mask.inverted ? 1 : 0)
                    encoder.setRenderPipelineState(maskPipeline)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MaskUniforms>.stride, index: 0)
                    // ステージの画素は float でも 1 画素の内に収まる (16M 画素まで)
                    var points = mask.points.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
                    let length = MemoryLayout<SIMD2<Float>>.stride * points.count
                    // setFragmentBytes は 4 KB まで
                    if length <= 4096 {
                        encoder.setFragmentBytes(&points, length: length, index: 1)
                    } else if let buffer = device.makeBuffer(bytes: &points, length: length) {
                        encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
                    } else {
                        continue
                    }
                }
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                layerCount += 1
            }
        }
        encoder.endEncoding()
        return (used, layerCount)
    }

    private static func float(_ matrix: simd_double3x3) -> simd_float3x3 {
        simd_float3x3(
            columns: (SIMD3<Float>(matrix.columns.0), SIMD3<Float>(matrix.columns.1), SIMD3<Float>(matrix.columns.2)))
    }

    /// 専用の受け渡しの面を、`rgba8Unorm_srgb` の texture に包む。面の識別子で覚えておく。
    func texture(for frame: LinkFrame) -> (any MTLTexture)? {
        let id = IOSurfaceGetID(frame.surface)
        if let texture = textures[id], texture.width == frame.width, texture.height == frame.height {
            return texture
        }
        if textures.count > 12 { textures = [:] }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: frame.width, height: frame.height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: frame.surface, plane: 0)
        else { return nil }
        textures[id] = texture
        return texture
    }

    private static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct RegionFrame {
            float2 regionOrigin;
            float2 regionSize;
            float2 drawableSize;
        };

        struct SurfaceUniforms {
            float3x3 regionToPlacement;
            float3x3 regionToSurface;
            float3x3 surfaceToTexture;
            uint flags;
        };

        struct MaskUniforms {
            float3x3 regionToPlacement;
            float3x3 regionToStage;
            uint pointCount;
            uint inverted;
        };

        static float3 decodeSRGB(float3 c) {
            return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
        }

        struct Varyings {
            float4 position [[position]];
            float2 region;
        };

        vertex Varyings mapVertex(uint id [[vertex_id]], constant RegionFrame &u [[buffer(0)]]) {
            const float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
            float2 corner = corners[id];
            float2 pixel = u.regionOrigin + corner * u.regionSize;
            Varyings out;
            out.position = float4(
                pixel.x / u.drawableSize.x * 2 - 1, 1 - pixel.y / u.drawableSize.y * 2, 0, 1);
            out.region = corner;
            return out;
        }

        static bool project(float3x3 m, float2 p, thread float2 &out) {
            float3 projected = m * float3(p, 1);
            if (projected.z <= 0) return false;
            out = projected.xy / projected.z;
            return all(out >= 0) && all(out <= 1);
        }

        fragment float4 mapFragment(
            Varyings in [[stage_in]], constant SurfaceUniforms &u [[buffer(0)]],
            texture2d<float> picture [[texture(0)]], sampler linear [[sampler(0)]]) {
            float2 placement, surface;
            // 受け持つ範囲の外と、面の外は描かない (下の層を残す)
            if (!project(u.regionToPlacement, in.region, placement)) discard_fragment();
            if (!project(u.regionToSurface, in.region, surface)) discard_fragment();
            float3 texel = u.surfaceToTexture * float3(surface, 1);
            float4 color = picture.sample(linear, texel.xy / texel.z);
            if (u.flags & 1) color.rgb = decodeSRGB(color.rgb);
            float3 over = (u.flags & 2) ? color.rgb : color.rgb * color.a;
            return float4(over, color.a);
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
        fragment float4 maskFragment(
            Varyings in [[stage_in]], constant MaskUniforms &u [[buffer(0)]],
            constant float2 *points [[buffer(1)]]) {
            float2 placement;
            if (!project(u.regionToPlacement, in.region, placement)) discard_fragment();
            float3 stage = u.regionToStage * float3(in.region, 1);
            bool inside = insidePolygon(points, u.pointCount, stage.xy / stage.z);
            if (inside != (u.inverted != 0)) discard_fragment();
            return float4(0, 0, 0, 1);
        }
        """
}
