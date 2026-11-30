// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 設定への編集の操作。GUI はこれらを組み合わせて設定を変える (ADR-0003 決定 4)。
///
/// どれも ID で指し、添字は外に出さない。並べ替えや削除の後でも、同じ ID は同じものを指す。
/// 見つからない ID は何もしない (`false` を返す)。
extension MappingConfig {
    // MARK: - 引く

    public func layerIndex(_ id: LayerID) -> Int? {
        layers.firstIndex { $0.id == id }
    }

    public func layer(_ id: LayerID) -> Layer? {
        layerIndex(id).map { layers[$0] }
    }

    public func outputIndex(_ id: OutputID) -> Int? {
        outputs.firstIndex { $0.id == id }
    }

    public func output(_ id: OutputID) -> Output? {
        outputIndex(id).map { outputs[$0] }
    }

    /// 領域の居場所 (出力の添字と、その中の添字)。
    public func regionLocation(_ id: RegionID) -> (output: Int, region: Int)? {
        for (outputIndex, output) in outputs.enumerated() {
            if let regionIndex = output.regions.firstIndex(where: { $0.id == id }) {
                return (outputIndex, regionIndex)
            }
        }
        return nil
    }

    public func region(_ id: RegionID) -> Region? {
        regionLocation(id).map { outputs[$0.output].regions[$0.region] }
    }

    /// 領域を持つ出力。
    public func outputID(containing region: RegionID) -> OutputID? {
        regionLocation(region).map { outputs[$0.output].id }
    }

    /// 面が使う映像 (見せていない面も含め、重ならないよう並びの順で)。
    public var streamsInUse: [String] {
        var seen = Set<String>()
        return layers.compactMap { $0.surface?.stream }.filter { seen.insert($0).inserted }
    }

    // MARK: - 層

    /// 層を差し込む。`index` を省くと一番上 (並びの末尾) に置く。
    public mutating func insertLayer(_ layer: Layer, at index: Int? = nil) {
        let index = min(max(index ?? layers.count, 0), layers.count)
        layers.insert(layer, at: index)
    }

    /// 層を消す。消したものの数を返す。
    @discardableResult
    public mutating func removeLayers(_ ids: Set<LayerID>) -> Int {
        let before = layers.count
        layers.removeAll { ids.contains($0.id) }
        return before - layers.count
    }

    /// 層を並べ替える。`source` の層を、元の並びで `destination` の前の位置へ動かす
    /// (`destination` が `layers.count` なら一番上)。動かした層どうしの順は保つ。
    public mutating func moveLayers(_ source: Set<LayerID>, before destination: Int) {
        let destination = min(max(destination, 0), layers.count)
        let moving = layers.filter { source.contains($0.id) }
        guard !moving.isEmpty else { return }
        // 差し込む先は、動かさない層のうち destination より前にあったものの数
        let insertion = layers[..<destination].filter { !source.contains($0.id) }.count
        var remaining = layers.filter { !source.contains($0.id) }
        remaining.insert(contentsOf: moving, at: insertion)
        layers = remaining
    }

    /// 層を 1 つ書き換える。見つからなければ `false`。
    @discardableResult
    public mutating func updateLayer(_ id: LayerID, _ body: (inout Layer) -> Void) -> Bool {
        guard let index = layerIndex(id) else { return false }
        body(&layers[index])
        return true
    }

    /// 面を 1 つ書き換える。見つからない・面でなければ `false`。
    @discardableResult
    public mutating func updateSurface(_ id: LayerID, _ body: (inout Surface) -> Void) -> Bool {
        guard let index = layerIndex(id), case .surface(var surface) = layers[index] else { return false }
        body(&surface)
        layers[index] = .surface(surface)
        return true
    }

    /// マスクを 1 つ書き換える。見つからない・マスクでなければ `false`。
    @discardableResult
    public mutating func updateMask(_ id: LayerID, _ body: (inout Mask) -> Void) -> Bool {
        guard let index = layerIndex(id), case .mask(var mask) = layers[index] else { return false }
        body(&mask)
        layers[index] = .mask(mask)
        return true
    }

    /// 層の名前を変える。前後の空白を落とし、空になる名前は採らない。
    @discardableResult
    public mutating func renameLayer(_ id: LayerID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return updateLayer(id) { $0.name = trimmed }
    }

    /// `base` に番号を付けた、まだ層に無い名前 (`面 1`・`面 2`…)。
    public func unusedLayerName(_ base: String) -> String {
        let names = Set(layers.map(\.name))
        var number = 1
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    // MARK: - 出力と領域

    /// 出力を書き換える。見つからなければ `false`。
    @discardableResult
    public mutating func updateOutput(_ id: OutputID, _ body: (inout Output) -> Void) -> Bool {
        guard let index = outputIndex(id) else { return false }
        body(&outputs[index])
        return true
    }

    /// 領域を書き換える。見つからなければ `false`。
    @discardableResult
    public mutating func updateRegion(_ id: RegionID, _ body: (inout Region) -> Void) -> Bool {
        guard let location = regionLocation(id) else { return false }
        body(&outputs[location.output].regions[location.region])
        return true
    }

    /// 出力を消す。消したものの数を返す。
    @discardableResult
    public mutating func removeOutputs(_ ids: Set<OutputID>) -> Int {
        let before = outputs.count
        outputs.removeAll { ids.contains($0.id) }
        return before - outputs.count
    }

    /// ステージの右端に、`size` の画素の範囲を受け持つ領域 1 つの出力を足す。
    /// 面が 1 枚も無ければ、その範囲を覆う面も置く (足してすぐ何かが映るように)。
    ///
    /// - Returns: 足した出力の ID。
    @discardableResult
    public mutating func appendOutput(
        display: DisplayReference, regionName: String, size: (width: Double, height: Double),
        stream: String, surfaceName: String
    ) -> OutputID {
        let placement = Rect(x: stageBounds?.maxX ?? 0, y: 0, width: size.width, height: size.height)
        let output = Output(display: display, regions: [Region(name: regionName, placement: placement)])
        outputs.append(output)
        if !layers.contains(where: { $0.surface != nil }) {
            insertLayer(.surface(Surface(name: surfaceName, stream: stream, covering: placement)))
        }
        return output.id
    }
}

// MARK: - プロジェクタの配置

extension MappingConfig {
    /// 隣の領域が、ある領域のどちら側にあるか。
    public enum Side: Sendable, Equatable, CaseIterable {
        case left, right, top, bottom

        /// 横に並ぶか (左右)。
        public var isHorizontal: Bool { self == .left || self == .right }
    }

    /// 隣の領域と、重なりの画素数 (のりしろ)。
    public struct Neighbor: Sendable, Equatable {
        public var region: RegionID
        public var side: Side
        /// 重なりの画素数。辺どうしが接していれば 0。
        public var overlap: Double

        public init(region: RegionID, side: Side, overlap: Double) {
            self.region = region
            self.side = side
            self.overlap = overlap
        }
    }

    /// 辺が「接している」とみなす画素の誤差。
    static let touchTolerance = 0.5

    /// 領域を動かす。受け持つ範囲の大きさは保ち、左上を `origin` (ステージの画素) にする。
    @discardableResult
    public mutating func moveRegion(_ id: RegionID, to origin: Point) -> Bool {
        updateRegion(id) {
            $0.placement.x = origin.x
            $0.placement.y = origin.y
        }
    }

    /// 2 つの領域の位置 (受け持つ範囲の左上) を入れ替える。大きさはそれぞれ保つ。
    @discardableResult
    public mutating func swapPlacements(_ a: RegionID, _ b: RegionID) -> Bool {
        guard a != b, let first = region(a)?.placement, let second = region(b)?.placement else { return false }
        moveRegion(a, to: Point(x: second.x, y: second.y))
        moveRegion(b, to: Point(x: first.x, y: first.y))
        return true
    }

    /// 領域の隣 (左右・上下)。隣とは、片方の軸で範囲が交わり、もう片方の軸で辺どうしが接するか
    /// 重なっている領域である。相手を丸ごと含む・含まれる領域は隣にしない。1 つの相手は 1 度だけ
    /// 返す (斜めに重なれば、重なりの浅い方の向き)。
    public func neighbors(of id: RegionID) -> [Neighbor] {
        guard let a = region(id)?.placement else { return [] }
        let tolerance = Self.touchTolerance
        var found: [Neighbor] = []
        for output in outputs {
            for other in output.regions where other.id != id {
                let b = other.placement
                var candidates: [Neighbor] = []
                if a.y < b.maxY, b.y < a.maxY {
                    if b.x > a.x, b.maxX > a.maxX, b.x <= a.maxX + tolerance {
                        candidates.append(.init(region: other.id, side: .right, overlap: max(a.maxX - b.x, 0)))
                    } else if b.x < a.x, b.maxX < a.maxX, b.maxX >= a.x - tolerance {
                        candidates.append(.init(region: other.id, side: .left, overlap: max(b.maxX - a.x, 0)))
                    }
                }
                if a.x < b.maxX, b.x < a.maxX {
                    if b.y > a.y, b.maxY > a.maxY, b.y <= a.maxY + tolerance {
                        candidates.append(.init(region: other.id, side: .bottom, overlap: max(a.maxY - b.y, 0)))
                    } else if b.y < a.y, b.maxY < a.maxY, b.maxY >= a.y - tolerance {
                        candidates.append(.init(region: other.id, side: .top, overlap: max(b.maxY - a.y, 0)))
                    }
                }
                // 斜めに重なると左右と上下の両方に当たる。のりしろは継ぎ目 1 本の重なりなので、
                // 重なりの浅い方 (継ぎ目の向き) を採り、1 組を 1 度だけ数える (同じなら左右)
                if let nearest = candidates.min(by: { $0.overlap < $1.overlap }) { found.append(nearest) }
            }
        }
        return found
    }

    /// 隣どうしののりしろ (重なりの画素数) を決める。
    ///
    /// 動かすのは右 (または下) にある方で、それより先 (右・下) に始まる領域もまとめて同じだけ
    /// ずらす。列の残りの間隔が崩れない。のりしろが負・どちらかの幅 (高さ) 以上・隣でないなら
    /// 何もしない (`false`)。
    @discardableResult
    public mutating func setOverlap(_ overlap: Double, between id: RegionID, and neighbor: RegionID) -> Bool {
        guard overlap >= 0, overlap.isFinite,
            let relation = neighbors(of: id).first(where: { $0.region == neighbor }),
            let a = region(id)?.placement, let b = region(neighbor)?.placement
        else { return false }
        let horizontal = relation.side.isHorizontal
        // 並びの手前 (左・上) と奥 (右・下)
        let (near, far) = (relation.side == .right || relation.side == .bottom) ? (a, b) : (b, a)
        let limit = horizontal ? min(near.width, far.width) : min(near.height, far.height)
        guard overlap < limit else { return false }
        let start = horizontal ? far.x : far.y
        let delta = (horizontal ? near.maxX : near.maxY) - overlap - start
        for outputIndex in outputs.indices {
            for regionIndex in outputs[outputIndex].regions.indices {
                var placement = outputs[outputIndex].regions[regionIndex].placement
                if horizontal, placement.x >= start - Self.touchTolerance {
                    placement.x += delta
                } else if !horizontal, placement.y >= start - Self.touchTolerance {
                    placement.y += delta
                }
                outputs[outputIndex].regions[regionIndex].placement = placement
            }
        }
        return true
    }

    /// 出力に表示装置を割り当てる。その表示装置が別の出力に割り当て済みなら、2 つの出力の
    /// 表示装置を入れ替える (1 台の表示装置に 2 つの出力が重ならないように)。
    @discardableResult
    public mutating func assignDisplay(_ display: DisplayReference, to id: OutputID) -> Bool {
        guard let index = outputIndex(id) else { return false }
        let previous = outputs[index].display
        if let other = outputs.firstIndex(where: { $0.id != id && $0.display.id == display.id && display.id != 0 }) {
            outputs[other].display = previous
        }
        outputs[index].display = display
        return true
    }
}
