// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// プロジェクタ配置のペインの、純粋な編集の論理 (吸着・当たり判定・keystone の写し)。
///
/// ペインはステージの画素を見る。領域の受け持つ範囲 (`placement`) を矩形として並べ、選んだ領域の
/// 台形補正 (`keystone`、領域の中で 0〜1) は placement の中へ写して見せる。
public enum PlacementEditing {
    /// 吸着した結果。
    public struct Snap: Equatable, Sendable {
        /// 吸着させた後の矩形。
        public var rect: MappingConfig.Rect
        /// 吸着した縦の辺の位置 (ステージの x)。吸着していなければ `nil`。
        public var guideX: Double?
        /// 吸着した横の辺の位置 (ステージの y)。
        public var guideY: Double?

        public init(rect: MappingConfig.Rect, guideX: Double? = nil, guideY: Double? = nil) {
            self.rect = rect
            self.guideX = guideX
            self.guideY = guideY
        }
    }

    /// 動かしている矩形の辺を、他の矩形の辺へ吸着させる。
    ///
    /// x と y を別々に見て、それぞれ「動かしている矩形の左右 (上下) の辺」と「他の矩形の左右
    /// (上下) の辺」の組のうち、最も近い 1 組が `threshold` 以内 (ちょうども含む) なら合わせる。
    public static func snap(
        _ rect: MappingConfig.Rect, to others: [MappingConfig.Rect], threshold: Double
    ) -> Snap {
        func nearest(_ edges: [Double], _ targets: [Double]) -> (shift: Double, at: Double)? {
            var best: (shift: Double, at: Double)?
            for edge in edges {
                for target in targets {
                    let shift = target - edge
                    if abs(shift) <= threshold, abs(shift) < abs(best?.shift ?? .infinity) { best = (shift, target) }
                }
            }
            return best
        }
        var snapped = Snap(rect: rect)
        if let x = nearest([rect.x, rect.maxX], others.flatMap { [$0.x, $0.maxX] }) {
            snapped.rect.x += x.shift
            snapped.guideX = x.at
        }
        if let y = nearest([rect.y, rect.maxY], others.flatMap { [$0.y, $0.maxY] }) {
            snapped.rect.y += y.shift
            snapped.guideY = y.at
        }
        return snapped
    }

    /// 全領域 (出力の並び、その中の並びの順)。後のものほど上に描く。
    public static func regions(in config: MappingConfig) -> [MappingConfig.Region] {
        config.outputs.flatMap(\.regions)
    }

    /// ステージの点にある、一番上の領域。`excluding` は当てない (掴んでいる領域)。
    public static func region(
        at point: Point, in config: MappingConfig, excluding: MappingConfig.RegionID? = nil
    ) -> MappingConfig.RegionID? {
        regions(in: config).last {
            $0.id != excluding && HitTest.contains(MappingConfig.Quad.corners(of: $0.placement), point)
        }?.id
    }

    /// 領域の keystone の 4 隅を、ステージの画素 (placement の中) へ写す。反転した領域では、映った幕の上の
    /// 並びに合わせて返す。左にある隅が、いつも絵の左を動かす。
    public static func keystoneOnStage(_ region: MappingConfig.Region) -> [Point] {
        let placement = region.placement
        return region.keystone.map {
            let x = region.flip.horizontal ? 1 - $0.x : $0.x
            let y = region.flip.vertical ? 1 - $0.y : $0.y
            return Point(x: placement.x + x * placement.width, y: placement.y + y * placement.height)
        }
    }

    /// ステージの画素の差分を、領域の中の 0〜1 の差分へ。`keystoneOnStage` と同じく、反転した向きは返す。
    public static func keystoneDelta(_ delta: Point, in region: MappingConfig.Region) -> Point {
        let placement = region.placement
        guard placement.width > 0, placement.height > 0 else { return Point(x: 0, y: 0) }
        let x = delta.x / placement.width, y = delta.y / placement.height
        return Point(x: region.flip.horizontal ? -x : x, y: region.flip.vertical ? -y : y)
    }

    /// ペインで掴んだもの。
    public enum Target: Equatable, Sendable {
        /// 選んだ領域の keystone の隅。
        case keystoneCorner(MappingConfig.RegionID, Int)
        /// 領域の矩形 (動かす)。
        case region(MappingConfig.RegionID)
    }

    /// ペインの点で掴んだもの。選んだ領域の keystone の隅 (`radius` point の内) を先に当て、
    /// 無ければ一番上の領域の矩形を当てる。
    public static func hit(
        _ viewPoint: Point, in config: MappingConfig, selected: MappingConfig.RegionID?, viewport: Viewport,
        radius: Double
    ) -> Target? {
        if let selected, let region = config.region(selected),
            let corner = viewport.nearest(keystoneOnStage(region), to: viewPoint, within: radius)
        {
            return .keystoneCorner(selected, corner)
        }
        guard let point = viewport.toModel(viewPoint), let id = self.region(at: point, in: config) else { return nil }
        return .region(id)
    }
}
