// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// 出力の窓に出す、台形補正の 4 隅の目印。座標は窓の中の point で、左上が原点。
public enum KeystoneHandles {
    /// 掴んだ隅。
    public struct Hit: Equatable, Sendable {
        public var region: MappingConfig.RegionID
        public var corner: Int

        public init(region: MappingConfig.RegionID, corner: Int) {
            self.region = region
            self.corner = corner
        }
    }

    /// 目印の一辺 (point)。
    public static let size = 14.0
    /// 掴める距離 (point)。
    public static let reach = 32.0

    /// 隅の位置。
    public static func position(
        _ corner: Point, in region: MappingConfig.Region, width: Double, height: Double
    ) -> Point {
        Point(
            x: (region.rect.x + corner.x * region.rect.width) * width,
            y: (region.rect.y + corner.y * region.rect.height) * height)
    }

    /// `point` で掴む隅。届く中で一番近いものを採る。
    ///
    /// 出力を割ると、隣り合う領域の隅が同じ所に来る。一番近いものとの距離の差が目印 1 つに満たない
    /// 隅は見分けられないので、選んでいる領域、`point` のある領域の順に優先する。
    public static func hit(
        _ point: Point, regions: [MappingConfig.Region], width: Double, height: Double,
        isSelected: (MappingConfig.RegionID) -> Bool
    ) -> Hit? {
        var near: [(region: MappingConfig.Region, corner: Int, distance: Double)] = []
        for region in regions {
            for (corner, value) in region.keystone.enumerated() {
                let handle = position(value, in: region, width: width, height: height)
                let dx = handle.x - point.x, dy = handle.y - point.y
                let distance = (dx * dx + dy * dy).squareRoot()
                if distance < reach { near.append((region, corner, distance)) }
            }
        }
        guard let nearest = near.min(by: { $0.distance < $1.distance }) else { return nil }
        near.removeAll { $0.distance - nearest.distance >= size }
        func isUnderPointer(_ region: MappingConfig.Region) -> Bool {
            let x = point.x / width, y = point.y / height
            return region.rect.x <= x && x < region.rect.maxX && region.rect.y <= y && y < region.rect.maxY
        }
        let picked = near.first { isSelected($0.region.id) } ?? near.first { isUnderPointer($0.region) } ?? nearest
        return Hit(region: picked.region.id, corner: picked.corner)
    }
}
