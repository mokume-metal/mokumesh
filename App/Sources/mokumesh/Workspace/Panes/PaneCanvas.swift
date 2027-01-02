// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// ペインの描く場所。Metal の絵・上に重ねる目印・クリックの当たり判定が、同じ `Viewport`
/// を通る (ADR-0003 決定 5)。
///
/// - `model`: 見せるモデルの範囲。Metal は表示の更新ごとに、目印は SwiftUI の再評価ごとに呼ぶ
/// - `scene`: Metal に描くもの
/// - `overlay`: 目印 (選んだものの輪郭など)
/// - `onTap`: クリックした点 (モデルの空間)
/// - `drag` (`dragging(_:)` で渡す): ドラッグで形を変える口
/// - `tapInView` (`tapping(_:)` で渡す): クリックしたペインの点と写し。取っ手の当たりを point で測るとき
struct PaneCanvas<Overlay: View>: View {
    let hub: FrameHub
    var inset: Double = 16
    let model: () -> MappingConfig.Rect
    let scene: (Viewport) -> RenderScene?
    @ViewBuilder let overlay: (Viewport) -> Overlay
    var onTap: ((Point) -> Void)?
    private var drag: PaneDrag?
    private var onHover: ((Point?) -> Void)?
    /// ドラッグの間はモデルの範囲を始まりのまま保つか。
    private var freezesModel = false
    private var tapInView: ((_ viewPoint: Point, _ viewport: Viewport) -> Void)?
    private var zoom: (() -> PaneZoom)?
    private var onZoom: ((PaneZoom) -> Void)?
    private var dropStream: ((_ stream: String, _ point: Point) -> Bool)?
    /// 「入力」の節の映像が、ペインの上に引かれて来ているか。
    @State private var isDropTarget = false
    /// ドラッグの途中か (`nil` は始まる前、`false` は何も掴めなかったドラッグ)。
    @State private var grabbed: Bool?
    /// ドラッグの間に保っているモデルの範囲。
    @State private var frozen = FrozenModel()

    init(
        hub: FrameHub, inset: Double = 16, model: @escaping () -> MappingConfig.Rect,
        scene: @escaping (Viewport) -> RenderScene?, @ViewBuilder overlay: @escaping (Viewport) -> Overlay,
        onTap: ((Point) -> Void)? = nil
    ) {
        self.hub = hub
        self.inset = inset
        self.model = model
        self.scene = scene
        self.overlay = overlay
        self.onTap = onTap
    }

    /// ドラッグで形を変える口を渡す。`nil` ならドラッグを受けない。
    func dragging(_ drag: PaneDrag?) -> Self {
        var copy = self
        copy.drag = drag
        return copy
    }

    /// ポインタの下のモデルの点 (ペインから出たら `nil`) を知らせる。右クリックの対象を決めるのに使う。
    func hovering(_ onHover: @escaping (Point?) -> Void) -> Self {
        var copy = self
        copy.onHover = onHover
        return copy
    }

    /// ドラッグの間、見せるモデルの範囲を始まりのまま保つ。編集で `model` が変わるペイン
    /// (プロジェクタ配置: 矩形を動かすとステージの外形が変わる) で、差分と目印の写しが
    /// ドラッグの途中で伸び縮みしないようにする。
    func freezingModelWhileDragging() -> Self {
        var copy = self
        copy.freezesModel = true
        return copy
    }

    /// クリックをペインの点と写しで受ける (`onTap` の代わり)。
    func tapping(_ handler: @escaping (_ viewPoint: Point, _ viewport: Viewport) -> Void) -> Self {
        var copy = self
        copy.tapInView = handler
        return copy
    }

    /// スクロールとピンチで拡大・移動できるようにする。
    ///
    /// - Parameters:
    ///   - zoom: いまの拡大。`model` と同じく、描くたびに呼ぶ
    ///   - onChange: 操作で変わった拡大
    func zooming(_ zoom: @escaping () -> PaneZoom, onChange: @escaping (PaneZoom) -> Void) -> Self {
        var copy = self
        copy.zoom = zoom
        copy.onZoom = onChange
        return copy
    }

    /// 「入力」の節の映像が落とされたのを、落ちた点 (モデルの空間) と受ける。使わなければ `false` を返す。
    func droppingStream(_ handler: @escaping (_ stream: String, _ point: Point) -> Bool) -> Self {
        var copy = self
        copy.dropStream = handler
        return copy
    }

    var body: some View {
        GeometryReader { geometry in
            let viewport = viewport(geometry.size)
            ZStack(alignment: .topLeading) {
                MetalCanvas(hub: hub, onZoom: onZoom == nil ? nil : { change($0, geometry.size) }) { size in
                    scene(self.viewport(size))
                }
                overlay(viewport).allowsHitTesting(false)
            }
            // 拡大した目印を、隣のペインへはみ出させない
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        guard let drag else { return }
                        if grabbed == nil {
                            if freezesModel {
                                frozen.model = model()
                                frozen.zoom = zoom?()
                            }
                            let start = Point(x: value.startLocation.x, y: value.startLocation.y)
                            grabbed = drag.began(start, viewport, NSEvent.modifierFlags.contains(.option))
                        }
                        guard grabbed == true, viewport.scale > 0 else { return }
                        drag.changed(
                            Point(x: value.translation.width / viewport.scale, y: value.translation.height / viewport.scale))
                    }
                    .onEnded { _ in
                        if grabbed == true { drag?.ended() }
                        grabbed = nil
                        frozen.model = nil
                        frozen.zoom = nil
                    },
                isEnabled: drag != nil
            )
            .onContinuousHover { phase in
                guard let onHover else { return }
                switch phase {
                case .active(let location): onHover(viewport.toModel(Point(x: location.x, y: location.y)))
                case .ended: onHover(nil)
                }
            }
            .onTapGesture { location in
                if let tapInView {
                    tapInView(Point(x: location.x, y: location.y), viewport)
                    return
                }
                guard let onTap, let point = viewport.toModel(Point(x: location.x, y: location.y)) else { return }
                onTap(point)
            }
            .overlay {
                if isDropTarget {
                    Rectangle().strokeBorder(PaneDrawing.selected, lineWidth: 3).allowsHitTesting(false)
                }
            }
            .dropDestination(for: String.self) { streams, location in
                guard let dropStream, let stream = streams.first,
                    let point = viewport.toModel(Point(x: location.x, y: location.y))
                else { return false }
                return dropStream(stream, point)
            } isTargeted: {
                isDropTarget = $0 && dropStream != nil
            }
        }
    }

    private func viewport(_ size: CGSize) -> Viewport {
        Viewport(
            model: frozen.model ?? model(), viewWidth: size.width, viewHeight: size.height, inset: inset,
            zoom: frozen.zoom ?? zoom?() ?? .init())
    }

    /// スクロールとピンチを、いまの写しに当てる。形を動かしている途中では受けない (差分の写しが変わるため)。
    private func change(_ gesture: PaneZoomGesture, _ size: CGSize) {
        guard let onZoom, grabbed != true else { return }
        let viewport = viewport(size)
        switch gesture {
        case .zoom(let factor, let point): onZoom(viewport.zoomed(by: factor, at: point))
        case .pan(let delta): onZoom(viewport.panned(by: delta))
        }
    }
}

/// ドラッグの間に保つモデルの範囲と拡大。描き直しをまたぎ、Metal の描く閉包からも同じ値を読む。
@Observable
final class FrozenModel {
    var model: MappingConfig.Rect?
    var zoom: PaneZoom?
}

/// ペインのドラッグの口。
struct PaneDrag {
    /// 始まり (ペインの点・写し・option を押しているか)。何かを掴んだら `true` を返す。
    /// 掴んだなら、ここで `document.beginGesture` を呼ぶ。
    var began: (_ viewPoint: Point, _ viewport: Viewport, _ option: Bool) -> Bool
    /// 始まりからの差分 (モデルの空間)。
    var changed: (_ delta: Point) -> Void
    /// 終わり。ここで `document.endGesture` を呼ぶ。
    var ended: () -> Void
}

/// 四角形のドラッグで掴んでいるもの。ペインが `@State` で持ち、描き直しをまたいで覚える。
final class QuadGrab {
    var surface: MappingConfig.LayerID?
    /// 掴んでいるのがマスクか (`start` は頂点の並び、`handle` は `.corner(頂点)` か `.inside`)。
    var isMask = false
    /// 始まりの形。
    var start: [Point] = []
    var handle: QuadHandle = .inside
    /// 隅を 1 つずつ動かすか (option)。
    var free = false
    /// 始まりのモデルの範囲。
    var model = MappingConfig.Rect.unit
}

/// 目印を描く道具。
enum PaneDrawing {
    /// モデルの点を結んだ閉じた線。拡大してペインからはみ出す所は描かない。
    static func polygon(_ points: [Point], _ viewport: Viewport) -> Path {
        Path { path in
            guard viewport.zoom.isWhole else {
                for index in points.indices {
                    let next = points[(index + 1) % points.count]
                    guard let segment = viewport.visibleSegment(from: points[index], to: next) else { continue }
                    let start = CGPoint(x: segment.start.x, y: segment.start.y)
                    if path.currentPoint != start { path.move(to: start) }
                    path.addLine(to: CGPoint(x: segment.end.x, y: segment.end.y))
                }
                return
            }
            let view = points.map { viewport.toView($0) }
            guard let first = view.first else { return }
            path.move(to: CGPoint(x: first.x, y: first.y))
            for point in view.dropFirst() { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
            path.closeSubpath()
        }
    }

    static func rect(_ rect: MappingConfig.Rect, _ viewport: Viewport) -> Path {
        polygon(MappingConfig.Quad.corners(of: rect), viewport)
    }

    /// ペインの中の矩形 (point) をそのまま。
    static func viewRect(_ rect: MappingConfig.Rect) -> Path {
        Path(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
    }

    static let selected = Color.accentColor
    static let unselected = Color.white.opacity(0.55)
    static let projector = Color.cyan.opacity(0.6)
    static let keystone = Color.yellow
    /// モデルに合わせる頂点の印。プロジェクタが映す印と同じ色にする。
    static func calibration(selected: Bool) -> Color { selected ? .red : .yellow }
    /// マスクの輪郭の破線。
    static let maskDash = StrokeStyle(lineWidth: 1, dash: [6, 4])

    /// 目印に添える名前の札。
    static func tag(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(selected ? AnyShapeStyle(Self.selected) : AnyShapeStyle(.black.opacity(0.55)), in: .capsule)
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
    }

    /// 頂点の印に添える札。映像の色に埋もれないよう、黒い地に載せる。
    static func calibrationTag(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(calibration(selected: selected))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.black.opacity(0.7), in: .capsule)
            .fixedSize()
    }

    /// 隅や辺を掴む取っ手 (ペインの点の中心に置く小さな四角)。
    static func handle(at point: Point, _ viewport: Viewport, filled: Bool) -> some View {
        let view = viewport.toView(point)
        return Rectangle()
            .fill(filled ? AnyShapeStyle(Self.selected) : AnyShapeStyle(.black.opacity(0.6)))
            .stroke(Self.selected, lineWidth: 1.5)
            .frame(width: 8, height: 8)
            .position(x: view.x, y: view.y)
    }

    /// 取っ手を掴める距離 (point)。
    static let handleRadius = 8.0

    /// 札を置く位置 (モデルの点を、ペインの中の左上寄せの位置へ)。
    static func at(_ point: Point, _ viewport: Viewport) -> CGPoint {
        let view = viewport.toView(point)
        return CGPoint(x: view.x + 3, y: view.y + 3)
    }
}

/// ペインに何も描くものが無いときの案内。
struct PanePlaceholder: View {
    let title: String
    let systemImage: String
    var description: String?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if let description { Text(description) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
