// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 1 つの出力を等分する列と行の数。画面を分ける装置 (分配器) の割り方に合わせる。
public struct SplitGrid: Hashable, Sendable {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }

    /// 割った領域の数 (= プロジェクタの台数)。
    public var count: Int { columns * rows }

    /// `width`×`height` の画素を等分した矩形 (画素)。左上から右へ、行ごとに並べる。
    ///
    /// 縁は画素の境に置き、隣り合う矩形は同じ縁を使うので、割り切れない大きさでも隙間も重なりも
    /// できない。大きさの差は 1 画素に収まる。1 画素も残らない矩形ができる割り方なら `nil`。
    public func cells(width: Double, height: Double) -> [MappingConfig.Rect]? {
        func edges(_ side: Double, _ parts: Int) -> [Double]? {
            let side = side.rounded()
            guard side.isFinite, parts >= 1, Double(parts) <= side else { return nil }
            return (0...parts).map { (Double($0) * side / Double(parts)).rounded() }
        }
        guard let x = edges(width, columns), let y = edges(height, rows) else { return nil }
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in
                MappingConfig.Rect(
                    x: x[column], y: y[row], width: x[column + 1] - x[column], height: y[row + 1] - y[row])
            }
        }
    }
}

/// 出力を割り直すと失われる、手で決めたもの。
public struct SplitLoss: Equatable, Sendable {
    /// 台形補正を掛けた領域の名前。
    public var keystones: [String] = []
    /// 反転した領域の名前。
    public var flipped: [String] = []
    /// モデルに合わせた視点を持つ領域の名前。
    public var views: [String] = []
    /// ブレンドを切った領域の名前。
    public var unblended: [String] = []
    /// ステージの上の並べ方 (のりしろを含む) を、出力の中の並びから変えたか。
    public var arrangement = false
    /// 手で付けた領域の名前。
    public var names: [String] = []

    public init(
        keystones: [String] = [], flipped: [String] = [], views: [String] = [], unblended: [String] = [],
        arrangement: Bool = false, names: [String] = []
    ) {
        self.keystones = keystones
        self.flipped = flipped
        self.views = views
        self.unblended = unblended
        self.arrangement = arrangement
        self.names = names
    }

    public var isEmpty: Bool {
        keystones.isEmpty && flipped.isEmpty && views.isEmpty && unblended.isEmpty && !arrangement && names.isEmpty
    }
}

extension MappingConfig.Output {
    /// 出力の全面をステージの画素で測った大きさ。領域の受け持つ範囲と、出力の中の大きさの比から求める。
    /// 領域を動かしても変わらない。領域によって比が違えば `nil`。
    public var stageSize: (width: Double, height: Double)? {
        let rects = regions.map(\.rect), placements = regions.map(\.placement)
        func side(_ length: (MappingConfig.Rect) -> Double) -> Double? {
            let inOutput = rects.reduce(0) { $0 + length($1) }
            guard inOutput > 0 else { return nil }
            let side = Self.snapped(placements.reduce(0) { $0 + length($1) } / inOutput)
            return zip(rects, placements).allSatisfy { Self.isSame(length($0) * side, length($1)) } ? side : nil
        }
        guard let width = side({ $0.width }), let height = side({ $0.height }) else { return nil }
        return (width, height)
    }

    /// 出力の全面が受け持つステージの範囲。領域が、出力の中の並びのままステージに置かれているとき
    /// だけ決まる。領域を動かした・重ねたなら `nil`。
    public var stageArea: MappingConfig.Rect? {
        guard let first = regions.first, let size = stageSize else { return nil }
        let x = Self.snapped(first.placement.x - first.rect.x * size.width)
        let y = Self.snapped(first.placement.y - first.rect.y * size.height)
        let isInPlace = regions.allSatisfy {
            Self.isSame(x + $0.rect.x * size.width, $0.placement.x)
                && Self.isSame(y + $0.rect.y * size.height, $0.placement.y)
        }
        return isInPlace ? .init(x: x, y: y, width: size.width, height: size.height) : nil
    }

    /// 割り算の誤差で、画素の境からわずかに外れた値を戻す。
    private static func snapped(_ value: Double) -> Double {
        abs(value - value.rounded()) < 1e-6 ? value.rounded() : value
    }

    /// 計算の誤差を除いて同じ位置か (画素)。
    private static func isSame(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-3 }

    /// いまの割り方。領域が `width`×`height` の画素を等分した並びでなければ `nil`。
    public func splitGrid(width: Double, height: Double) -> SplitGrid? {
        guard let first = regions.first else { return nil }
        let columns = regions.filter { abs($0.rect.y - first.rect.y) * height <= 1 }.count
        let grid = SplitGrid(columns: columns, rows: regions.count / columns)
        guard let cells = grid.cells(width: width, height: height), cells.count == regions.count else { return nil }
        let matches = zip(regions, cells).allSatisfy { region, cell in
            abs(region.rect.x * width - cell.x) <= 1 && abs(region.rect.maxX * width - cell.maxX) <= 1
                && abs(region.rect.y * height - cell.y) <= 1 && abs(region.rect.maxY * height - cell.maxY) <= 1
        }
        return matches ? grid : nil
    }

    /// 割り直すと失われるもの。
    public var splitLoss: SplitLoss {
        SplitLoss(
            keystones: regions.filter { $0.keystone != MappingConfig.Quad.unit }.map(\.name),
            flipped: regions.filter { $0.flip != MappingConfig.Flip() }.map(\.name),
            views: regions.filter { $0.view != nil }.map(\.name),
            unblended: regions.filter { !$0.blend }.map(\.name),
            arrangement: stageArea == nil,
            names: numberedNameBase == nil ? regions.map(\.name) : [])
    }

    /// 割った領域の名前から番号を除いたもの。1 台ならその名前。番号の並びになっていなければ `nil`。
    fileprivate var numberedNameBase: String? {
        guard regions.count > 1 else { return regions.first?.name }
        guard regions[0].name.hasSuffix(" 1") else { return nil }
        let base = String(regions[0].name.dropLast(2))
        let isNumbered = regions.enumerated().allSatisfy { $1.name == "\(base) \($0 + 1)" }
        return isNumbered && !base.isEmpty ? base : nil
    }
}

extension MappingConfig {
    /// 出力を `grid` に等分し、領域を作り直す。1 つの領域が 1 台のプロジェクタになる。
    ///
    /// 出力の全面が受け持っていたステージの範囲を、領域で分け合う。割る前に台形補正も反転も
    /// 無ければ、割っても映る絵は変わらない。領域を動かしてあって全面の範囲が決まらなければ、領域の左上に、
    /// 出力の画素の大きさで並べ直す。台形補正・反転・視点などは引き継がない (失うものは `Output.splitLoss`)。
    ///
    /// - Parameter size: 出力の画素の大きさ。
    /// - Returns: 割ったか。見つからない出力・割れない数なら何もせず `false`。
    @discardableResult
    public mutating func splitOutput(
        _ id: OutputID, into grid: SplitGrid, size: (width: Double, height: Double)
    ) -> Bool {
        guard let output = output(id), let cells = grid.cells(width: size.width, height: size.height) else {
            return false
        }
        let width = size.width.rounded(), height = size.height.rounded()
        let area =
            output.stageArea
            ?? Rect(
                x: output.regions.map(\.placement.x).min() ?? 0, y: output.regions.map(\.placement.y).min() ?? 0,
                width: width, height: height)
        let scale = (x: area.width / width, y: area.height / height)
        let base = output.numberedNameBase ?? output.display.name
        let regions = cells.enumerated().map { index, cell in
            // 右と下の縁は、隣の領域の左と上の縁と同じ割り算で求める
            let x = cell.x / width, y = cell.y / height
            return Region(
                name: cells.count == 1 ? base : "\(base) \(index + 1)",
                rect: Rect(x: x, y: y, width: cell.maxX / width - x, height: cell.maxY / height - y),
                placement: Rect(
                    x: area.x + cell.x * scale.x, y: area.y + cell.y * scale.y, width: cell.width * scale.x,
                    height: cell.height * scale.y))
        }
        return updateOutput(id) { $0.regions = regions }
    }
}
