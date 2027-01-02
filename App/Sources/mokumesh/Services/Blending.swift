// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeshMapping
import simd

/// 重なりの重みを求める材料。設定とモデルだけから作り、`Renderer` が領域ごとの仕上げに使う (ADR-0005 決定 1)。
///
/// 画素が照らすのは、モデルのどれかの一番手前の面か、モデルの無い所ではステージの点である。その点へ光の届く
/// 台ごとに届き方を求め、自分の分を合計で割ったものを重みにする。
///
/// - ステージ: `MappingConfig.BlendRange.reach` と同じ式。台から見てモデルの後ろになる点には届かない
/// - モデル: (像の縁までの距離 × 面に当たる角度の余弦 × 隠れる境からの近さ) の 2 乗
struct Blending: Sendable {
    /// ステージの点の重みを決める台 1 つ (シェーダの `StageProjector`)。
    struct StageProjector {
        /// 自分の受け持つ範囲の左上からの位置 (ステージの画素) → この台の領域の中の位置 (0〜1)。
        var toRegion: simd_float3x3
        /// 受け持つ範囲の左・上・右・下。
        var area: SIMD4<Float>
        /// 届き方を測る縁。x・y・z は縁までの距離を求める式、w は 0 なら横、1 なら縦の距離。
        var edges: (simd_float4x4, simd_float4x4)
        var edgeCount: UInt32
        /// 奥行きの絵の番号。無ければ −1。
        var slice: Int32
    }

    /// 領域 1 つの、ステージの点の重みの材料。
    struct Stage {
        /// 領域の中の位置 → 受け持つ範囲の左上からの位置 (ステージの画素)。
        var regionToLocal: simd_float3x3
        /// 先頭が自分。
        var projectors: [StageProjector]
    }

    /// 重みを掛ける領域。無い領域は、そのままの明るさで映す。
    let stages: [MappingConfig.RegionID: Stage]
    let solids: BlendSolids

    /// - Parameter solids: 設定が使うモデルを、設定の台で照らすもの (`BlendSolids.Scene(config, models:)`)。
    init(_ config: MappingConfig, solids: BlendSolids) {
        self.solids = solids
        let regions = config.outputs.flatMap(\.regions)
        let lookup = Dictionary(regions.map { ($0.id, $0) }) { first, _ in first }
        let blendRanges = config.blendRanges
        var stages: [MappingConfig.RegionID: Stage] = [:]
        for region in regions {
            let ranges = blendRanges[region.id] ?? []
            // ほかに照らす台が無ければ、重みはどこでも 1
            let sharesSolids = solids.slices[region.id] != nil && solids.slices.count > 1
            guard ranges.count > 1 || (ranges.count == 1 && sharesSolids),
                let keystone = Homography(corners: region.keystone)
            else { continue }
            let placement = region.placement
            // ステージの原点から遠い範囲でも float で画素の細部を失わないよう、範囲の左上から測る
            let toStage = MappingConfig.Rect(x: placement.x, y: placement.y, width: 1, height: 1).fromUnit
            stages[region.id] = Stage(
                regionToLocal: Renderer.float(
                    MappingConfig.Rect(x: 0, y: 0, width: placement.width, height: placement.height).fromUnit
                        * keystone.inverse),
                projectors: ranges.compactMap { range in
                    guard let toRegion = lookup[range.region]?.stageToRegion else { return nil }
                    var edges = range.edges.map { edge in
                        SIMD4<Float>(SIMD4(toStage.transpose * edge.line, edge.isVertical ? 1 : 0))
                    }
                    edges += Array(repeating: .zero, count: max(8 - edges.count, 0))
                    let area = range.area
                    return StageProjector(
                        toRegion: Renderer.float(toRegion * toStage),
                        area: SIMD4<Float>(
                            SIMD4(
                                area.x - placement.x, area.y - placement.y, area.maxX - placement.x,
                                area.maxY - placement.y)),
                        edges: (
                            simd_float4x4(columns: (edges[0], edges[1], edges[2], edges[3])),
                            simd_float4x4(columns: (edges[4], edges[5], edges[6], edges[7]))
                        ), edgeCount: UInt32(range.edges.count),
                        slice: solids.slices[range.region].map { Int32($0) } ?? -1)
                })
        }
        self.stages = stages
    }
}

/// モデルを照らす台ごとの、奥行きの絵と、隠れる境からの近さの絵。
///
/// どちらも台の像 (領域の 0〜1) を縦横 `side` 画素で持つ。描き直すのは `Scene` が変わったときだけでよい。
final class BlendSolids: @unchecked Sendable {
    /// 照らすモデルと台。
    struct Scene: Equatable {
        struct Projector: Equatable {
            var region: MappingConfig.RegionID
            var view: MappingConfig.View
            /// 全部のモデルが入る奥行き。
            var depth: ClosedRange<Double>
        }
        var models: [RenderModel] = []
        var projectors: [Projector] = []

        static func == (a: Self, b: Self) -> Bool {
            a.projectors == b.projectors && a.models.elementsEqual(b.models) { $0 === $1 }
        }

        init() {}

        /// 見せているモデルと、それが像に入る、ブレンドする台。
        init(_ config: MappingConfig, models: [String: RenderModel]) {
            for surface in config.layers.compactMap(\.surface) where surface.visible {
                guard let model = surface.modelPath.flatMap({ models[$0] }), !self.models.contains(where: { $0 === model })
                else { continue }
                self.models.append(model)
            }
            guard let first = self.models.first else { return }
            let bounds = self.models.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
            projectors = config.outputs.flatMap(\.regions).filter(\.blend).compactMap { region in
                guard let view = region.view, let depth = view.depthRange(of: bounds) else { return nil }
                return Projector(region: region.id, view: view, depth: depth)
            }
        }
    }

    /// モデルの点を照らす台 1 つ (シェーダの `SolidProjector`)。
    struct Projector {
        /// モデルの位置 (`RenderModel` の頂点) → 像の中の位置。領域がクリップ座標の全面になる。
        var modelToClip: simd_float4x4
        /// 台の位置。w は使わない。
        var eye: SIMD4<Float>
    }

    /// モデル 1 つと、それを照らす台。
    struct Solid {
        let model: RenderModel
        /// `Projector` を、奥行きの絵の番号の順に並べたもの。
        let projectors: any MTLBuffer
    }

    static let side = 1024

    let scene: Scene
    /// 台ごとの、絵の番号。
    let slices: [MappingConfig.RegionID: Int]
    let solids: [Solid]
    /// 一番手前の面の奥行き。面の無い所は 1。
    let depths: any MTLTexture
    /// 隠れる境からの近さ。境で 0、離れると 1。
    let nearness: any MTLTexture

    /// 絵の場所を取る。中身は `Renderer` が描く。GPU のメモリに置けなければ `nil`。
    init?(_ scene: Scene, device: any MTLDevice) {
        func texture(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type2DArray
            descriptor.pixelFormat = format
            // 照らす台が無くても、シェーダに渡すものは要る
            descriptor.width = scene.projectors.isEmpty ? 1 : Self.side
            descriptor.height = descriptor.width
            descriptor.arrayLength = max(scene.projectors.count, 1)
            descriptor.usage = usage
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        guard let depths = texture(.depth32Float, [.renderTarget, .shaderRead]),
            let nearness = texture(.r8Unorm, [.shaderRead, .shaderWrite])
        else { return nil }
        depths.label = "mokumesh.blend.depth"
        nearness.label = "mokumesh.blend.nearness"
        self.scene = scene
        self.depths = depths
        self.nearness = nearness
        slices = Dictionary(uniqueKeysWithValues: scene.projectors.enumerated().map { ($1.region, $0) })
        var solids: [Solid] = []
        if !scene.projectors.isEmpty {
            for model in scene.models {
                let projectors = scene.projectors.compactMap { Projector($0, origin: model.bounds.center) }
                guard projectors.count == scene.projectors.count,
                    let buffer = device.makeBuffer(
                        bytes: projectors, length: MemoryLayout<Projector>.stride * projectors.count)
                else { return nil }
                solids.append(Solid(model: model, projectors: buffer))
            }
        }
        self.solids = solids
    }
}

extension BlendSolids.Projector {
    /// - Parameter origin: 頂点の位置を測る原点。
    fileprivate init?(_ projector: BlendSolids.Scene.Projector, origin: SIMD3<Double>) {
        guard let matrix = projector.view.matrix else { return nil }
        modelToClip = Renderer.modelToClip(
            Renderer.regionToClip(.unit) * matrix, origin: origin, depth: projector.depth)
        // 台の位置は、同次座標の 3 つともが 0 に写る点
        let (x, y, z, constant) = matrix.columns
        let eye = simd_double3x3(columns: (x, y, z)).inverse * -constant - origin
        self.eye = SIMD4<Float>(SIMD4(eye, 0))
    }
}

extension Blending {
    /// 重みのシェーダ。`Renderer` のシェーダに続けて組む。
    static let shaderSource = """
        struct StageProjector {
            float3x3 toRegion;
            float4 area;
            float4 edges[8];
            uint edgeCount;
            int slice;
        };

        struct SolidProjector {
            float4x4 modelToClip;
            float4 eye;
        };

        // 隠れる境からの近さを調べる半径 (奥行きの絵の画素)
        constant float nearnessRadius = 24;
        constant uint nearnessTaps = 48;

        static float depthAt(depth2d_array<float, access::read> depths, int2 texel, uint slice) {
            int side = depths.get_width();
            return depths.read(uint2(clamp(texel, 0, side - 1)), slice);
        }

        // 面を平らに延ばした平面より手前にあるものの割合を、まわりの円の中で数える。隠れる境がまっすぐなら、
        // 境の上で半分になる
        kernel void nearnessKernel(
            depth2d_array<float, access::read> depths [[texture(0)]],
            texture2d_array<float, access::write> nearness [[texture(1)]], uint3 id [[thread_position_in_grid]]) {
            int2 here = int2(id.xy);
            float depth = depthAt(depths, here, id.z);
            // 画面に映った平面の奥行きは、画面の上の位置の 1 次式になる。面の縁をまたがない側の差を採る
            float2 slope;
            for (uint axis = 0; axis < 2; axis++) {
                int2 step = axis == 0 ? int2(1, 0) : int2(0, 1);
                float after = depthAt(depths, here + step, id.z) - depth;
                float before = depth - depthAt(depths, here - step, id.z);
                slope[axis] = abs(after) < abs(before) ? after : before;
            }
            float tolerance = 1e-5 + abs(slope.x) + abs(slope.y);
            uint hidden = 0;
            for (uint tap = 0; tap < nearnessTaps; tap++) {
                float angle = tap * 2.3999632;
                int2 offset = int2(rint(
                    nearnessRadius * sqrt((tap + 0.5) / nearnessTaps) * float2(cos(angle), sin(angle))));
                float plane = depth + dot(slope, float2(offset));
                hidden += depthAt(depths, here + offset, id.z) < plane - tolerance;
            }
            nearness.write(float4(saturate(1 - 2 * float(hidden) / nearnessTaps)), id.xy, id.z);
        }

        // 台から見えているか。隠れていれば 0、見えていれば、隠れる境からの近さに応じた 1 までの正の値
        static float sight(
            depth2d_array<float> depths, texture2d_array<float> nearness, uint slice, float2 point, float depth,
            float tolerance) {
            int side = depths.get_width();
            float2 position = point * side - 0.5;
            int2 corner = int2(floor(position));
            float2 rest = position - float2(corner);
            float near = 0, same = 0, farther = 0;
            for (int index = 0; index < 4; index++) {
                int2 step = int2(index & 1, index >> 1);
                uint2 texel = uint2(clamp(corner + step, 0, side - 1));
                float share = (step.x ? rest.x : 1 - rest.x) * (step.y ? rest.y : 1 - rest.y);
                float front = depths.read(texel, slice);
                if (front < depth - tolerance) continue;
                if (front > depth + tolerance) {
                    farther += share;
                } else {
                    same += share;
                    near += share * nearness.read(texel, slice).r;
                }
            }
            // 境の際でも、ほかに照らす台が無ければこの台だけで照らせるよう、0 にはしない
            return same > 0 ? max(near / same, 0.001) : farther > 0 ? 1 : 0;
        }

        // ステージの点への届き方。MappingConfig.BlendRange.reach (MokumeshMapping) と同じ
        static float stageReach(
            float2 point, constant StageProjector &projector, depth2d_array<float> depths,
            texture2d_array<float> nearness) {
            if (any(point < projector.area.xy) || any(point >= projector.area.zw)) return 0;
            float2 distance = INFINITY;
            for (uint index = 0; index < projector.edgeCount; index++) {
                float4 edge = projector.edges[index];
                uint axis = edge.w > 0 ? 1 : 0;
                distance[axis] = min(distance[axis], dot(edge.xyz, float3(point, 1)));
            }
            if (any(distance <= 0)) return 0;
            float reach = distance.x * distance.y;
            if (projector.slice >= 0) {
                float3 region = projector.toRegion * float3(point, 1);
                reach *= sight(depths, nearness, projector.slice, region.xy / region.z, 1, 0);
            }
            return reach * reach;
        }

        // 重みは、層を重ね終えた絵の alpha に置く。書くのは alpha だけ
        fragment Layered stageWeightFragment(
            WholeVaryings in [[stage_in]], constant RegionFrame &frame [[buffer(0)]],
            constant uint &count [[buffer(1)]], constant StageProjector *projectors [[buffer(2)]],
            constant float3x3 &regionToLocal [[buffer(3)]], depth2d_array<float> depths [[texture(0)]],
            texture2d_array<float> nearness [[texture(1)]]) {
            float3 local = regionToLocal * float3(regionPoint(in.position, frame), 1);
            float2 point = local.xy / local.z;
            float own = stageReach(point, projectors[0], depths, nearness);
            float sum = own;
            for (uint index = 1; index < count; index++) sum += stageReach(point, projectors[index], depths, nearness);
            return { float4(0, 0, 0, sum > 0 ? own / sum : 1) };
        }

        struct SolidVaryings {
            float4 position [[position, invariant]];
            float3 model;
            float3 normal;
        };

        vertex SolidVaryings solidWeightVertex(
            uint id [[vertex_id]], device const ModelVertex *vertices [[buffer(0)]],
            constant ModelUniforms &u [[buffer(1)]]) {
            SolidVaryings out;
            out.position = u.modelToClip * float4(float3(vertices[id].position), 1);
            out.model = float3(vertices[id].position);
            out.normal = float3(vertices[id].normal);
            return out;
        }

        // モデルの点への届き方。right と down は、同じ面の上の、となりの画素が照らす点までの差
        static float solidReach(
            float3 point, float3 right, float3 down, float3 normal, constant SolidProjector &projector, uint slice,
            depth2d_array<float> depths, texture2d_array<float> nearness) {
            float4 clip = projector.modelToClip * float4(point, 1);
            if (clip.w <= 0) return 0;
            float3 image = clip.xyz / clip.w;
            float2 distance = 1 - abs(image.xy);
            if (any(distance <= 0) || image.z < 0) return 0;
            float facing = dot(normal, normalize(projector.eye.xyz - point));
            if (facing <= 0) return 0;

            // 台の像の上での、面の奥行きの傾き。奥行きの絵の 1 画素の中の差までは、同じ面とみなす
            float4 a = clip + projector.modelToClip * float4(right, 0), b = clip + projector.modelToClip * float4(down, 0);
            float3 u = a.xyz / a.w - image, v = b.xyz / b.w - image;
            float area = u.x * v.y - u.y * v.x;
            float2 slope = float2(u.z * v.y - v.z * u.y, v.z * u.x - u.z * v.x) / area;
            float tolerance = 1e-5 + 1.5 * (abs(slope.x) + abs(slope.y)) * 2 / depths.get_width();

            float2 position = float2(image.x + 1, 1 - image.y) / 2;
            float reach =
                distance.x * distance.y * facing * sight(depths, nearness, slice, position, image.z, tolerance);
            return reach * reach;
        }

        fragment Layered solidWeightFragment(
            SolidVaryings in [[stage_in]], constant uint2 &order [[buffer(1)]],
            constant SolidProjector *projectors [[buffer(2)]], depth2d_array<float> depths [[texture(0)]],
            texture2d_array<float> nearness [[texture(1)]]) {
            // order は、自分の番号と台の数
            uint own = order.x, count = order.y;
            float3 right = dfdx(in.model), down = dfdy(in.model);
            // 面の表を、自分の台に見えている側にそろえる
            float3 face = cross(right, down);
            if (dot(face, projectors[own].eye.xyz - in.model) < 0) face = -face;
            float3 normal = normalize(in.normal);
            if (dot(normal, face) < 0) normal = -normal;
            float mine = 0, sum = 0;
            for (uint index = 0; index < count; index++) {
                float reach =
                    solidReach(in.model, right, down, normal, projectors[index], index, depths, nearness);
                sum += reach;
                if (index == own) mine = reach;
            }
            return { float4(0, 0, 0, sum > 0 ? mine / sum : 1) };
        }

        // 重ね終えた絵に重みを掛けて drawable へ書き、次の領域のために絵を空に戻す。作品の絵は 1 を超えうる。
        // 重みの後で切ると、重なりだけが合わせて 1 を超えて明るい帯になるので、先に切る
        fragment Finished blendFragment(float4 picture [[color(1)]]) {
            return { float4(saturate(picture.rgb) * picture.a, 1), float4(0) };
        }
        """
}
