// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// プロジェクタが映す、モデルの頂点の印 1 つ。
public struct CalibrationMark: Equatable, Sendable {
    /// 1 から数えた番号 (点の並びの順)。
    public var number: Int
    /// 頂点 (モデルの空間)。
    public var model: Point3
    /// 印の位置 (領域の中で 0〜1)。
    public var image: Point
    /// いまの視点で、頂点が映る位置。視点が求まっていなければ `nil`。
    public var projected: Point?
    /// 印と、頂点が映る位置とのずれ (出力の画素)。
    public var error: Double?
    /// 設定の点に加えてあるか。頂点を選んだだけで、まだ動かしていなければ `false`。
    public var isPlaced: Bool
    /// いま動かす印か。
    public var isSelected: Bool

    /// 印の一辺 (point)。
    public static let size = 14.0
    /// 掴める距離 (point)。
    public static let reach = 24.0

    /// `point` で掴む印。届く中で一番近いものを採る。同じくらい近ければ、いま動かす印を優先する。
    ///
    /// - Parameter position: 印の位置 (領域の中で 0〜1) を、`point` と同じ座標 (point) へ写す。
    public static func hit(_ point: Point, marks: [CalibrationMark], position: (Point) -> Point) -> CalibrationMark? {
        let near = marks.compactMap { mark -> (mark: CalibrationMark, distance: Double)? in
            let at = position(mark.image)
            let dx = at.x - point.x, dy = at.y - point.y
            let distance = (dx * dx + dy * dy).squareRoot()
            return distance < reach ? (mark, distance) : nil
        }
        guard let nearest = near.min(by: { $0.distance < $1.distance }) else { return nil }
        return near.first { $0.mark.isSelected && $0.distance - nearest.distance < size }?.mark ?? nearest.mark
    }
}

/// 選んでいる頂点の印への、キーの操作。
public enum CalibrationCommand: Equatable, Sendable {
    /// 動かす向き (右と下が正)。
    case move(x: Double, y: Double)
    /// いまの位置で点に加える。
    case place
    /// 点から外す。
    case remove
}

/// モデルの頂点を実物の角へ合わせ、台ごとの視点を求める (ADR-0005 決定 2)。
///
/// 頂点を選ぶ → 印が映る → 印を実物の角へ動かす、を繰り返す。変えるのは 1 つの領域の点だけで、他の台の
/// 視点には触れない。
extension EditorSession {
    // MARK: - 入り切り

    /// 出力の窓に台形補正の 4 隅の目印を出しているか。
    public var showsKeystoneHandles: Bool {
        get { handles == .keystone }
        set { if newValue != showsKeystoneHandles { handles = newValue ? .keystone : nil } }
    }

    /// モデルに合わせている途中か。
    public var isCalibrating: Bool {
        get { handles == .calibration }
        set {
            guard newValue != isCalibrating else { return }
            handles = newValue ? .calibration : nil
            // 点の一覧と、あと何が要るかは、領域の inspector に出る
            if newValue, let region = calibrationRegion { selection.select(.region(region.id)) }
        }
    }

    /// 合わせるのをやめ、選んでいた頂点も忘れる。別の設定に替えたときに呼ぶ。
    public func finishCalibration() {
        isCalibrating = false
        selectCalibrationVertex(nil)
    }

    /// 選んでいる領域 (出力を選んでいれば、その最初の領域)。
    var selectedRegion: MappingConfig.RegionID? {
        switch selection.primary {
        case .region(let id): id
        case .output(let id): document.config.output(id)?.regions.first?.id
        default: nil
        }
    }

    /// 合わせる領域。選んでいる領域か、最後に選んだ領域。どちらも無ければ最初の領域。
    public var calibrationRegion: MappingConfig.Region? {
        let config = document.config
        return selectedRegion.flatMap(config.region) ?? lastRegion.flatMap(config.region)
            ?? config.outputs.lazy.flatMap(\.regions).first
    }

    // MARK: - 印

    /// 領域の印。加えてある点と、選んだだけの頂点。
    public func calibrationMarks(in region: MappingConfig.Region) -> [CalibrationMark] {
        let size = pixelSize(of: region)
        let points = region.view?.points ?? []
        var marks = points.enumerated().map { index, point in
            let projected = region.view?.project(point.model)
            return CalibrationMark(
                number: index + 1, model: point.model, image: point.image, projected: projected,
                error: projected.map {
                    let dx = ($0.x - point.image.x) * size.width, dy = ($0.y - point.image.y) * size.height
                    return (dx * dx + dy * dy).squareRoot()
                }, isPlaced: true, isSelected: point.model == calibrationVertex)
        }
        if let vertex = calibrationVertex, !marks.contains(where: \.isSelected) {
            let projected = region.view?.project(vertex)
            marks.append(
                CalibrationMark(
                    number: points.count + 1, model: vertex, image: Self.startingImage(projected),
                    projected: projected, error: nil, isPlaced: false, isSelected: true))
        }
        return marks
    }

    /// 選んだばかりの頂点の印を置く位置。映るはずの位置が領域の中に分かればそこ、無ければ中央。
    private nonisolated static func startingImage(_ projected: Point?) -> Point {
        guard let projected, (0...1).contains(projected.x), (0...1).contains(projected.y) else {
            return Point(x: 0.5, y: 0.5)
        }
        return projected
    }

    /// 領域が出力の中で占める画素の大きさ。
    private func pixelSize(of region: MappingConfig.Region) -> PixelSize {
        let config = document.config
        guard let output = config.outputID(containing: region.id).flatMap(config.output) else {
            return PixelSize(width: region.placement.width, height: region.placement.height)
        }
        let size = pixelSize(of: output)
        return PixelSize(width: size.width * region.rect.width, height: size.height * region.rect.height)
    }

    /// 合わせ具合と、次にすること。
    public func calibrationGuide(for region: MappingConfig.Region) -> String {
        let points = region.view?.points ?? []
        do {
            _ = try MappingConfig.View.solve(points)
            guard points.count > MappingConfig.View.minimumPointCount else {
                return "合いました。もう 1 点足すと、ずれから合い具合を確かめられます。"
            }
            let errors = calibrationMarks(in: region).compactMap(\.error)
            let largest = errors.max() ?? 0
            return "合いました。ずれは最大 \(Self.pixels(largest))です。"
        } catch {
            var lines: [String] = []
            if let shortage = MappingConfig.View.shortage(of: points) {
                lines.append("あと \(shortage.count) 点を合わせてください。")
                if shortage.offPlaneCount > 0, points.count >= 3 {
                    lines.append(
                        "うち \(shortage.offPlaneCount) 点は、合わせた点の多くが載っている平面から外れた頂点にします。")
                }
                if points.count >= 4, shortage.offPlaneCount == 2 {
                    lines.append("平らな面だけなら「4 隅」で合わせられます。")
                }
            } else if error == .inconsistent {
                lines.append("点の組が食い違っています。選んだ頂点と、印を置いた角が同じかを確かめてください。")
            } else {
                lines.append("点が偏っていて決まりません。離れた頂点を足してください。")
            }
            if region.view?.matrix != nil { lines.append("いま映っているのは、前に求めた視点のままです。") }
            return lines.joined()
        }
    }

    /// 画素のずれの書き方。
    public nonisolated static func pixels(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return "\(tenths) 画素"
    }

    // MARK: - 変える

    /// 動かす頂点を選ぶ。まだ点には加えない (`nil` で選択を外す)。
    public func selectCalibrationVertex(_ vertex: Point3?) {
        if calibrationVertex != vertex { calibrationVertex = vertex }
    }

    /// 選んでいる頂点の印を動かし、点に加える。ドラッグは `document.beginGesture` で挟む。
    ///
    /// - Parameters:
    ///   - image: 領域の中の位置 (0〜1)。
    ///   - continuing: 押し続けたキーの続きか。取り消しが 1 回にまとまる。
    @discardableResult
    public func moveCalibrationVertex(
        in region: MappingConfig.RegionID, to image: Point, continuing: Bool = false
    ) -> Bool {
        guard let vertex = calibrationVertex else { return false }
        return document.perform(Self.calibrationAction, continuing: continuing) {
            $0.updateRegion(region) {
                $0.view = ($0.view ?? MappingConfig.View(points: [])).matching(vertex, to: image)
            }
        }
    }

    /// 頂点を合わせる操作の、取り消しの名前。
    public nonisolated static let calibrationAction = "頂点を合わせる"

    /// 矢印キーで、選んでいる頂点の印を動かす (出力の画素)。
    @discardableResult
    public func nudgeCalibrationVertex(
        in id: MappingConfig.RegionID, by delta: Point, continuing: Bool = false
    ) -> Bool {
        guard let region = document.config.region(id),
            let mark = calibrationMarks(in: region).first(where: \.isSelected)
        else { return false }
        let size = pixelSize(of: region)
        return moveCalibrationVertex(
            in: id, to: Point(x: mark.image.x + delta.x / size.width, y: mark.image.y + delta.y / size.height),
            continuing: continuing)
    }

    /// 選んでいる頂点を、印のいまの位置のまま点に加える。既に加えてあれば何もしない。
    @discardableResult
    public func placeCalibrationVertex(in id: MappingConfig.RegionID) -> Bool {
        nudgeCalibrationVertex(in: id, by: Point(x: 0, y: 0))
    }

    /// 頂点の対応を外す。
    @discardableResult
    public func removeCalibrationPoint(_ vertex: Point3, in id: MappingConfig.RegionID) -> Bool {
        document.perform("合わせた頂点を消す") { $0.updateRegion(id) { $0.view = $0.view?.removing(vertex) } }
    }

    /// 合わせている領域の、選んでいる頂点の印をキーで操作する。操作の相手が無ければ `false`。
    ///
    /// - Parameters:
    ///   - isLarge: 1 画素でなく 10 画素ずつ動かすか。
    ///   - isRepeating: 押し続けて繰り返されたキーか。
    @discardableResult
    public func perform(_ command: CalibrationCommand, isLarge: Bool, isRepeating: Bool) -> Bool {
        guard isCalibrating, let vertex = calibrationVertex, let region = calibrationRegion else { return false }
        switch command {
        case .move(let x, let y):
            let step = isLarge ? 10.0 : 1.0
            nudgeCalibrationVertex(in: region.id, by: Point(x: x * step, y: y * step), continuing: isRepeating)
        case .place:
            placeCalibrationVertex(in: region.id)
        case .remove:
            // 押し続けても、選んだ 1 点のほかは消えない
            removeCalibrationPoint(vertex, in: region.id)
        }
        return true
    }

    /// 領域の点と視点をすべて消す。
    public func resetView(_ id: MappingConfig.RegionID) {
        document.perform("視点を消す") { $0.updateRegion(id) { $0.view = nil } }
    }
}
