// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshMapping

/// ビューが送る意図。文書の変更 (`EditorDocument.perform`) と選択の更新を組み合わせる。
///
/// 階層・inspector・メニュー・各ペインは同じ意図をここから呼ぶので、同じ操作がどこから来ても
/// 同じ結果になる。新しい操作はここに足す。
extension EditorSession {
    // MARK: - 面

    /// 面を 1 枚足す。選んでいる層の真上 (無ければ一番上) に、ステージの外形を覆う形で置き、選ぶ。
    @discardableResult
    public func addSurface() -> MappingConfig.LayerID? {
        let config = document.config
        let surface = MappingConfig.Surface(
            name: config.unusedLayerName("面"), stream: streamForNewSurface, covering: config.stageExtent)
        let index = HierarchyOrder.insertionIndex(in: config, above: selection.layers)
        guard document.perform("面を足す", { $0.insertLayer(.surface(surface), at: index) }) else { return nil }
        selection.select(.layer(surface.id))
        return surface.id
    }

    /// 「入力」の節の映像を、ステージの点 `center` を中心に置いた面として一番上に足し、選ぶ。
    ///
    /// 面は映像の縦横比にする。大きさは映像の画素数で、ステージの外形の半分を超えるなら、収まるまで縮める。
    /// 「入力」の節に無い映像なら何もしない。
    ///
    /// - Parameter center: 省くとステージの中央。
    @discardableResult
    public func addSurface(showing stream: String, at center: Point? = nil) -> MappingConfig.LayerID? {
        guard inputItems.contains(where: { $0.name == stream }) else { return nil }
        let config = document.config
        let extent = config.stageExtent
        let size = PaneScenes.inputModel(pixelSize: streamSizes[stream])
        let shrink = min(1, extent.width / 2 / size.width, extent.height / 2 / size.height)
        let width = size.width * shrink, height = size.height * shrink
        let center = center ?? Point(x: extent.x + extent.width / 2, y: extent.y + extent.height / 2)
        let surface = MappingConfig.Surface(
            name: config.unusedLayerName("面"), stream: stream,
            covering: .init(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height))
        guard document.perform("面を足す", { $0.insertLayer(.surface(surface)) }) else { return nil }
        selection.select(.layer(surface.id))
        return surface.id
    }

    /// 選んでいる層のうちの面。
    public var selectedSurfaces: Set<MappingConfig.LayerID> {
        selection.layers.filter { document.config.layer($0)?.surface != nil }
    }

    /// 選んでいる面のすべてに、同じ映像を映す。
    public func showOnSelectedSurfaces(_ stream: String) {
        let surfaces = selectedSurfaces
        guard !surfaces.isEmpty else { return }
        document.perform("映像を変える") { config in
            for id in surfaces { config.updateSurface(id) { $0.stream = stream } }
        }
    }

    /// マスクを 1 つ足す。選んでいる層の真上 (無ければ一番上) に、ステージの外形の中央を半分の大きさで
    /// 残す矩形として置き、選ぶ。
    @discardableResult
    public func addMask() -> MappingConfig.LayerID? {
        let config = document.config
        let extent = config.stageExtent
        let window = MappingConfig.Rect(
            x: extent.x + extent.width / 4, y: extent.y + extent.height / 4, width: extent.width / 2,
            height: extent.height / 2)
        let mask = MappingConfig.Mask(
            name: config.unusedLayerName("マスク"), points: MappingConfig.Quad.corners(of: window))
        let index = HierarchyOrder.insertionIndex(in: config, above: selection.layers)
        guard document.perform("マスクを足す", { $0.insertLayer(.mask(mask), at: index) }) else { return nil }
        selection.select(.layer(mask.id))
        return mask.id
    }

    /// 立体のモデル (OBJ) を面として足し、選ぶ。置く場所は選んでいる層の真上 (無ければ一番上)。
    @discardableResult
    public func addModel(at url: URL) -> MappingConfig.LayerID? {
        let config = document.config
        let surface = MappingConfig.Surface(
            name: url.deletingPathExtension().lastPathComponent, stream: streamForNewSurface,
            shape: .model(path: url.path))
        let index = HierarchyOrder.insertionIndex(in: config, above: selection.layers)
        guard document.perform("モデルを足す", { $0.insertLayer(.surface(surface), at: index) }) else { return nil }
        selection.select(.layer(surface.id))
        return surface.id
    }

    /// 消せるものを選んでいるか (層・出力)。
    public var canDeleteSelection: Bool {
        selection.items.contains {
            switch $0 {
            case .layer, .output: true
            case .region, .input: false
            }
        }
    }

    /// 選んでいる層と出力を消す。
    public func deleteSelection() {
        let layers = selection.layers
        let outputs = Set(selection.items.compactMap { if case .output(let id) = $0 { id } else { nil } })
        guard !layers.isEmpty || !outputs.isEmpty else { return }
        let name = outputs.isEmpty ? "層を消す" : (layers.isEmpty ? "出力を消す" : "消す")
        document.perform(name) {
            $0.removeLayers(layers)
            $0.removeOutputs(outputs)
        }
    }

    public func renameLayer(_ id: MappingConfig.LayerID, to name: String) {
        document.perform("名前を変える") { $0.renameLayer(id, to: name) }
    }

    /// 階層の並び (上の層が先) での並べ替え。
    public func moveLayers(displayOffsets: IndexSet, toDisplayOffset destination: Int) {
        document.perform("並べ替える") {
            HierarchyOrder.move(&$0, displayOffsets: displayOffsets, toDisplayOffset: destination)
        }
    }

    public func setStream(_ stream: String, for layer: MappingConfig.LayerID) {
        document.perform("映像を変える") { $0.updateSurface(layer) { $0.stream = stream } }
    }

    public func setVisible(_ visible: Bool, for layer: MappingConfig.LayerID) {
        document.perform(visible ? "見せる" : "隠す") {
            $0.updateLayer(layer) { layer in
                switch layer {
                case .surface(var surface):
                    surface.visible = visible
                    layer = .surface(surface)
                case .mask(var mask):
                    mask.visible = visible
                    layer = .mask(mask)
                }
            }
        }
    }

    // MARK: - 面の形

    /// 面の切り取り (映像の中で 0〜1 の 4 隅) を変える。ドラッグは `document.beginGesture` で挟む。
    /// 映せない形 (裏返る・凹む) は採らない。
    @discardableResult
    public func setSurfaceInput(_ id: MappingConfig.LayerID, _ input: [Point]) -> Bool {
        document.perform("切り取りを変える") { $0.updateSurface(id) { $0.input = input } }
    }

    /// 面のステージの 4 隅を変える。ドラッグは `document.beginGesture` で挟む。
    /// 映せない形 (裏返る・凹む) は採らない。
    @discardableResult
    public func setSurfaceCorners(_ id: MappingConfig.LayerID, _ corners: [Point]) -> Bool {
        document.perform("面を動かす") { $0.updateSurface(id) { $0.corners = corners } }
    }

    /// 矢印キーで面を動かす。`corner` を渡せばその隅だけ、渡さなければ面全体 (ステージの画素)。
    @discardableResult
    public func nudgeSurface(_ id: MappingConfig.LayerID, corner: Int?, by delta: Point) -> Bool {
        guard let surface = document.config.layer(id)?.surface else { return false }
        let moved: [Point]?
        if let corner {
            moved = QuadDrag.corner(surface.corners, corner, delta: delta)
        } else {
            moved = QuadDrag.translated(surface.corners, by: delta)
        }
        guard let moved else { return false }
        return setSurfaceCorners(id, moved)
    }

    // MARK: - マスクの形

    /// マスクの頂点 (ステージの画素) を変える。ドラッグは `document.beginGesture` で挟む。
    /// 3 点に満たない形は採らない。
    @discardableResult
    public func setMaskPoints(_ id: MappingConfig.LayerID, _ points: [Point]) -> Bool {
        guard points.count >= MappingConfig.Mask.minimumPointCount else { return false }
        return document.perform("マスクを動かす") { $0.updateMask(id) { $0.points = points } }
    }

    public func setMaskInverted(_ id: MappingConfig.LayerID, _ inverted: Bool) {
        document.perform(inverted ? "内側を覆う" : "外側を覆う") { $0.updateMask(id) { $0.inverted = inverted } }
    }

    /// マスクの辺 `edge` の途中に頂点を足す。足した頂点の添字を返す。
    @discardableResult
    public func insertMaskPoint(_ id: MappingConfig.LayerID, onEdge edge: Int, at point: Point) -> Int? {
        guard let inserted = document.config.layer(id)?.mask?.insertingPoint(onEdge: edge, at: point),
            setMaskPoints(id, inserted.points)
        else { return nil }
        return edge + 1
    }

    /// マスクの頂点を消す。3 点を下回るなら消さない。
    @discardableResult
    public func removeMaskPoint(_ id: MappingConfig.LayerID, _ index: Int) -> Bool {
        guard let removed = document.config.layer(id)?.mask?.removingPoint(index) else { return false }
        return document.perform("頂点を消す") { $0.updateMask(id) { $0.points = removed.points } }
    }

    /// 矢印キーでマスクを動かす。`point` を渡せばその頂点だけ、渡さなければ全体 (ステージの画素)。
    @discardableResult
    public func nudgeMask(_ id: MappingConfig.LayerID, point: Int?, by delta: Point) -> Bool {
        guard let mask = document.config.layer(id)?.mask else { return false }
        var points = mask.points
        if let point {
            guard points.indices.contains(point) else { return false }
            points[point] = Point(x: points[point].x + delta.x, y: points[point].y + delta.y)
        } else {
            points = QuadDrag.translated(points, by: delta)
        }
        return setMaskPoints(id, points)
    }

    // MARK: - 出力と領域

    /// 出力を足して選ぶ。表示装置を渡せばその全体を 1 台のプロジェクタにし、渡さなければ
    /// 表示装置の無い 1920×1080 の出力にする (窓で確かめる)。
    @discardableResult
    public func addOutput(display: DisplayInfo?) -> MappingConfig.OutputID? {
        let config = document.config
        let reference: MappingConfig.DisplayReference
        let size: (width: Double, height: Double)
        if let display {
            reference = display.reference
            size = (display.pixelWidth, display.pixelHeight)
        } else {
            let names = Set(config.outputs.map(\.display.name))
            var number = config.outputs.count + 1
            while names.contains("出力 \(number)") { number += 1 }
            // 識別子 0 はどの表示装置にも当たらない
            reference = .init(name: "出力 \(number)", id: 0)
            size = (1920, 1080)
        }
        var added: MappingConfig.OutputID?
        let surfaceName = config.unusedLayerName("面")
        let stream = streamForNewSurface
        document.perform("出力を足す") {
            added = $0.appendOutput(
                display: reference, regionName: reference.name, size: size, stream: stream, surfaceName: surfaceName)
        }
        if let added { selection.select(.output(added)) }
        return added
    }

    /// 全画面に出す先の表示装置を選び直す (設定の参照を変える)。
    public func setDisplay(_ display: DisplayInfo, for output: MappingConfig.OutputID) {
        document.perform("表示装置を変える") { $0.updateOutput(output) { $0.display = display.reference } }
    }

    /// 出力の画素の大きさ。割るときの基準で、出力のプレビューと同じ大きさになる。
    public func pixelSize(of output: MappingConfig.Output) -> PixelSize {
        let model = PaneScenes.outputModel(output, displays: displays)
        return PixelSize(width: model.width, height: model.height)
    }

    /// 出力のいまの割り方。等分した並びでなければ `nil`。
    public func splitGrid(of output: MappingConfig.Output) -> SplitGrid? {
        let size = pixelSize(of: output)
        return output.splitGrid(width: size.width, height: size.height)
    }

    /// 出力を行と列で等分し、領域ごとに 1 台のプロジェクタにする。台形補正と並べ方は引き継がないので、
    /// 失うもの (`Output.splitLoss`) があれば、呼ぶ前に示して確かめる。
    @discardableResult
    public func splitOutput(_ id: MappingConfig.OutputID, into grid: SplitGrid) -> Bool {
        guard let output = document.config.output(id) else { return false }
        let size = pixelSize(of: output)
        guard document.perform("出力を割る", { $0.splitOutput(id, into: grid, size: (size.width, size.height)) })
        else { return false }
        // 前の領域は無くなるので、選んでいたのが領域でも出力を選び直す
        selection.select(.output(id))
        return true
    }

    public func renameRegion(_ id: MappingConfig.RegionID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        document.perform("名前を変える") { $0.updateRegion(id) { $0.name = trimmed } }
    }

    /// 領域を動かす (受け持つ範囲の左上をステージの画素で)。ドラッグは `document.beginGesture` で挟む。
    @discardableResult
    public func moveRegion(_ id: MappingConfig.RegionID, to origin: Point) -> Bool {
        document.perform("プロジェクタを動かす") { $0.moveRegion(id, to: origin) }
    }

    /// 2 つの領域の位置を入れ替える。ドラッグの終わりに呼ぶときは、ドラッグと同じ取り消しにまとまる。
    @discardableResult
    public func swapRegions(_ a: MappingConfig.RegionID, _ b: MappingConfig.RegionID) -> Bool {
        var swapped = false
        document.perform("プロジェクタを入れ替える") { swapped = $0.swapPlacements(a, b) }
        return swapped
    }

    /// 矢印キーで領域を動かす (ステージの画素)。
    @discardableResult
    public func nudgeRegion(_ id: MappingConfig.RegionID, by delta: Point) -> Bool {
        guard let placement = document.config.region(id)?.placement else { return false }
        return moveRegion(id, to: Point(x: placement.x + delta.x, y: placement.y + delta.y))
    }

    /// 隣どうしののりしろ (重なりの画素数) を決める。決められない値なら `false`。
    @discardableResult
    public func setOverlap(
        _ overlap: Double, between id: MappingConfig.RegionID, and neighbor: MappingConfig.RegionID
    ) -> Bool {
        var set = false
        document.perform("のりしろを変える") { set = $0.setOverlap(overlap, between: id, and: neighbor) }
        return set
    }

    /// 出力に表示装置を割り当てる。別の出力が使っていれば、2 つの出力で入れ替える。
    public func assignDisplay(_ display: DisplayInfo, to output: MappingConfig.OutputID) {
        document.perform("表示装置を付け替える") { $0.assignDisplay(display.reference, to: output) }
    }

    /// ペインの上で、台形補正の隅をステージの画素の差分で動かす (始まりの 4 隅から)。
    /// 隅は領域の中 (0〜1) に収め、裏返る・凹む動きは採らない。
    @discardableResult
    public func dragKeystoneCorner(
        _ id: MappingConfig.RegionID, corner: Int, from start: [Point], by delta: Point
    ) -> Bool {
        guard let placement = document.config.region(id)?.placement,
            let moved = QuadDrag.corner(
                start, corner, delta: PlacementEditing.keystoneDelta(delta, in: placement), bounds: .unit)
        else { return false }
        return document.perform("台形補正を動かす") { $0.updateRegion(id) { $0.keystone = moved } }
    }

    /// ほかのプロジェクタと重なる所をブレンドするかを決める。
    public func setBlend(_ blend: Bool, for id: MappingConfig.RegionID) {
        document.perform(blend ? "ブレンドを入れる" : "ブレンドを切る") { $0.updateRegion(id) { $0.blend = blend } }
    }

    /// 領域の台形補正を外す。
    public func resetKeystone(_ id: MappingConfig.RegionID) {
        document.perform("台形補正を戻す") { $0.updateRegion(id) { $0.keystone = MappingConfig.Quad.unit } }
    }

    /// 出力の窓の上で、台形補正の隅を動かす。続けて動かすときは `document.beginGesture` で挟む。
    public func moveKeystoneCorner(_ id: MappingConfig.RegionID, corner: Int, to point: Point) {
        document.perform("台形補正を動かす") { config in
            config.updateRegion(id) { region in
                if let moved = region.movingCorner(corner, to: point) { region = moved }
            }
        }
    }
}
