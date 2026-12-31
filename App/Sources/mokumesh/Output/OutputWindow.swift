// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import QuartzCore

/// 出力 1 つを映す窓。表示装置を覆う縁の無い窓か、普通の窓 (表示装置の代わり)。
///
/// 窓は出力の ID に結ぶ (ADR-0003 決定 3)。出力を並べ替えたり消したりしても、別の出力を
/// 指さない。
@MainActor
final class OutputWindow: NSWindow {
    let outputID: MappingConfig.OutputID
    let target: OutputWindowTarget
    private let content: OutputContentView

    /// - Parameters:
    ///   - screen: 全画面ならその表示装置、窓なら置く表示装置。
    ///   - presented: 提示の時刻を受け取る先 (計測)。
    init(
        outputID: MappingConfig.OutputID, target: OutputWindowTarget, screen: NSScreen, index: Int, context: AppContext,
        presented: (@Sendable (Double, [SourceFrame]) -> Void)?, onEscape: @escaping () -> Void
    ) {
        self.outputID = outputID
        self.target = target
        content = OutputContentView(outputID: outputID, context: context, presented: presented, onEscape: onEscape)
        switch target {
        case .window:
            let size = NSSize(width: 960, height: 540)
            super.init(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            setFrameOrigin(
                NSPoint(
                    x: screen.visibleFrame.midX - size.width / 2 + CGFloat(index) * 40,
                    y: screen.visibleFrame.midY - size.height / 2 - CGFloat(index) * 40))
        case .fullscreen:
            super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            setFrame(screen.frame, display: false)
            // メニューバーより上に置く。プロジェクタの画面にメニューバーが出ていても隠れる
            level = .mainMenu + 1
            collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .stationary]
        }
        backgroundColor = .black
        isReleasedWhenClosed = false
        hasShadow = false
        contentView = content
        // Esc と矢印キーを中身で受ける
        makeFirstResponder(content)
        refreshTitle(context.document.config)
    }

    override var canBecomeKey: Bool { true }

    func refreshTitle(_ config: MappingConfig) {
        guard case .window = target, let output = config.output(outputID) else { return }
        title = "mokumesh 出力: \(output.display.name)"
    }

    func stop() { content.canvas.stop() }
}

/// 出力の窓の中身。Metal の層に描き、台形補正の 4 隅か、モデルに合わせる頂点の印を別の層に重ねる。
@MainActor
private final class OutputContentView: NSView {
    let canvas: OutputCanvasView
    private let outputID: MappingConfig.OutputID
    private unowned let context: AppContext
    private let onEscape: () -> Void
    private let overlay = CALayer()
    /// ドラッグ中・矢印で動かす隅。
    private var selected: (region: MappingConfig.RegionID, corner: Int)?
    /// 掴んでいる頂点の印の、ポインタからのずれ (point)。掴んでいなければ `nil`。
    private var markOffset: CGVector?

    /// 目印を決めるもの。
    private struct OverlayState: Equatable {
        var revision: Int
        var handles: OutputHandles?
        var size: CGSize
        var corner: KeystoneHandles.Hit?
        var calibrationRegion: MappingConfig.RegionID?
        var calibrationVertex: Point3?
    }
    /// 目印を描いたときの状態。変わったときだけ描き直す。
    private var drawnState: OverlayState?

    private var session: EditorSession { context.session }
    private var regions: [MappingConfig.Region] { context.document.config.output(outputID)?.regions ?? [] }

    init(
        outputID: MappingConfig.OutputID, context: AppContext,
        presented: (@Sendable (Double, [SourceFrame]) -> Void)?, onEscape: @escaping () -> Void
    ) {
        self.outputID = outputID
        self.context = context
        self.onEscape = onEscape
        canvas = OutputCanvasView(outputID: outputID, hub: context.hub, presented: presented)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(canvas)
        layer?.addSublayer(overlay)
        // 絵は `OutputFeed` が渡す。ここでは目印だけを、設定か表示の入り切りが変わるたびに描き直す
        followChanges { [weak self] in self?.refreshOverlayIfNeeded() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func layout() {
        super.layout()
        canvas.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.frame = bounds
        overlay.zPosition = 1
        CATransaction.commit()
        refreshOverlayIfNeeded()
    }

    // MARK: - 目印

    /// 領域の正規化した位置を、窓の座標 (左下原点の point) へ。
    private func viewPoint(_ point: Point, in region: MappingConfig.Region) -> CGPoint {
        let position = KeystoneHandles.position(point, in: region, width: bounds.width, height: bounds.height)
        return CGPoint(x: position.x, y: bounds.height - position.y)
    }

    /// 窓の座標を、領域の中の正規化した位置へ。
    private func regionPoint(_ point: CGPoint, in region: MappingConfig.Region) -> Point {
        let xInDisplay = point.x / bounds.width
        let yInDisplay = (bounds.height - point.y) / bounds.height
        return Point(
            x: (xInDisplay - region.rect.x) / region.rect.width, y: (yInDisplay - region.rect.y) / region.rect.height)
    }

    private func refreshOverlayIfNeeded() {
        let state = OverlayState(
            revision: context.document.revision, handles: session.handles, size: bounds.size,
            corner: selected.map { .init(region: $0.region, corner: $0.corner) },
            calibrationRegion: calibrationRegion?.id, calibrationVertex: session.calibrationVertex)
        if drawnState == state { return }
        drawnState = state
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        overlay.sublayers = nil
        switch state.handles {
        case .keystone: drawKeystone()
        case .calibration: if let region = calibrationRegion { drawCalibration(region) }
        case nil: break
        }
    }

    private func drawKeystone() {
        for region in regions {
            let points = region.keystone.map { viewPoint($0, in: region) }
            let outline = CAShapeLayer()
            let path = CGMutablePath()
            path.addLines(between: points + [points[0]])
            outline.path = path
            outline.strokeColor = NSColor.systemYellow.cgColor
            outline.fillColor = nil
            outline.lineWidth = 1
            overlay.addSublayer(outline)
            for (cornerIndex, point) in points.enumerated() {
                let handle = CAShapeLayer()
                let size = CGFloat(KeystoneHandles.size)
                handle.path = CGPath(
                    rect: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size), transform: nil)
                let isSelected = selected.map { $0.region == region.id && $0.corner == cornerIndex } ?? false
                handle.fillColor = (isSelected ? NSColor.systemRed : NSColor.systemYellow).withAlphaComponent(0.6).cgColor
                handle.strokeColor = NSColor.white.cgColor
                overlay.addSublayer(handle)
            }
        }
    }

    // MARK: - モデルに合わせる頂点

    /// モデルに合わせている領域。この出力の領域でなければ `nil`。
    private var calibrationRegion: MappingConfig.Region? {
        guard session.isCalibrating, let region = session.calibrationRegion else { return nil }
        return regions.first { $0.id == region.id }
    }

    /// モデルの輪郭と、頂点の印を描く。割った出力で隣のプロジェクタへはみ出さないよう、領域で切る。
    private func drawCalibration(_ region: MappingConfig.Region) {
        let group = CALayer()
        group.frame = overlay.bounds
        let clip = CALayer()
        let low = viewPoint(Point(x: 0, y: 1), in: region), high = viewPoint(Point(x: 1, y: 0), in: region)
        clip.frame = CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        clip.backgroundColor = NSColor.black.cgColor
        group.mask = clip
        overlay.addSublayer(group)

        if let view = region.view {
            let path = CGMutablePath()
            for outline in context.hub.models.outlines(in: context.document.config) {
                for segment in outline.segments(from: view) {
                    path.move(to: viewPoint(segment.from, in: region))
                    path.addLine(to: viewPoint(segment.to, in: region))
                }
            }
            let lines = CAShapeLayer()
            lines.path = path
            lines.strokeColor = NSColor.white.withAlphaComponent(0.8).cgColor
            lines.fillColor = nil
            lines.lineWidth = 1
            group.addSublayer(lines)
        }
        for mark in session.calibrationMarks(in: region) {
            let layer = CAShapeLayer()
            layer.path = Self.crosshair(at: viewPoint(mark.image, in: region))
            layer.strokeColor = (mark.isSelected ? NSColor.systemRed : NSColor.systemYellow).cgColor
            layer.fillColor = nil
            layer.lineWidth = mark.isSelected ? 2 : 1
            // 選んだだけで、まだ点に加えていない印は破線にする
            if !mark.isPlaced { layer.lineDashPattern = [4, 3] }
            group.addSublayer(layer)
        }
    }

    /// 十字と円。実物の角と見比べられるよう、中心は空ける。
    private static func crosshair(at center: CGPoint) -> CGPath {
        let path = CGMutablePath()
        let radius = CalibrationMark.size / 2, gap = 2.0, arm = CalibrationMark.reach
        path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
        for (dx, dy) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] {
            path.move(to: CGPoint(x: center.x + dx * gap, y: center.y + dy * gap))
            path.addLine(to: CGPoint(x: center.x + dx * arm, y: center.y + dy * arm))
        }
        return path
    }

    /// 印を掴む。印が無ければ、そこにある領域を合わせる相手にする。
    private func grabMark(at location: CGPoint) {
        if let region = calibrationRegion,
            let mark = CalibrationMark.hit(
                Point(x: location.x, y: location.y), marks: session.calibrationMarks(in: region),
                position: {
                    let point = viewPoint($0, in: region)
                    return Point(x: point.x, y: point.y)
                })
        {
            let at = viewPoint(mark.image, in: region)
            markOffset = CGVector(dx: at.x - location.x, dy: at.y - location.y)
            session.selectCalibrationVertex(mark.model)
            context.document.beginGesture(EditorSession.calibrationAction)
            return
        }
        let under = regions.first { region in
            let point = regionPoint(location, in: region)
            return (0..<1).contains(point.x) && (0..<1).contains(point.y)
        }
        if let under { session.selection.select(.region(under.id)) }
    }

    private func dragMark(to location: CGPoint) {
        guard let markOffset, let region = calibrationRegion else { return }
        session.moveCalibrationVertex(
            in: region.id,
            to: regionPoint(CGPoint(x: location.x + markOffset.dx, y: location.y + markOffset.dy), in: region))
    }

    /// 印を動かすキー。受けなければ `false`。
    private func calibrationKey(_ event: NSEvent) -> Bool {
        let command: CalibrationCommand
        switch event.keyCode {
        case 123: command = .move(x: -1, y: 0)
        case 124: command = .move(x: 1, y: 0)
        case 125: command = .move(x: 0, y: 1)
        case 126: command = .move(x: 0, y: -1)
        case 36, 76: command = .place
        case 51, 117: command = .remove
        default: return false
        }
        return session.perform(
            command, isLarge: event.modifierFlags.contains(.shift), isRepeating: event.isARepeat)
    }

    // MARK: - 操作

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if session.isCalibrating { return grabMark(at: location) }
        guard session.showsKeystoneHandles else { return }
        let hit = KeystoneHandles.hit(
            Point(x: location.x, y: bounds.height - location.y), regions: regions, width: bounds.width,
            height: bounds.height, isSelected: { session.selection.contains(.region($0)) })
        selected = hit.map { ($0.region, $0.corner) }
        if let selected {
            session.selection.select(.region(selected.region))
            context.document.beginGesture("台形補正を動かす")
        }
        refreshOverlayIfNeeded()
    }

    override func mouseDragged(with event: NSEvent) {
        if session.isCalibrating { return dragMark(to: convert(event.locationInWindow, from: nil)) }
        guard session.showsKeystoneHandles, let selected,
            let region = context.document.config.region(selected.region)
        else { return }
        let location = convert(event.locationInWindow, from: nil)
        session.moveKeystoneCorner(selected.region, corner: selected.corner, to: regionPoint(location, in: region))
    }

    override func mouseUp(with event: NSEvent) {
        markOffset = nil
        context.document.endGesture()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {  // Esc
            onEscape()
            return
        }
        if session.isCalibrating, calibrationRegion != nil, calibrationKey(event) { return }
        guard session.showsKeystoneHandles, let selected, let region = context.document.config.region(selected.region)
        else { return super.keyDown(with: event) }
        // 1 回で 1 画素 (shift で 10 画素) 動かす
        let scale = window?.backingScaleFactor ?? 2
        let step = (event.modifierFlags.contains(.shift) ? 10 : 1) / scale
        let dx = step / (bounds.width * region.rect.width)
        let dy = step / (bounds.height * region.rect.height)
        var corner = region.keystone[selected.corner]
        switch event.keyCode {
        case 123: corner.x -= dx
        case 124: corner.x += dx
        case 125: corner.y += dy
        case 126: corner.y -= dy
        default: return super.keyDown(with: event)
        }
        session.moveKeystoneCorner(selected.region, corner: selected.corner, to: corner)
    }
}
