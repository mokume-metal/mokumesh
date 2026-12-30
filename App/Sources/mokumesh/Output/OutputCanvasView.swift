// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshMapping
import QuartzCore

/// 出力の窓の描く場所。描くのは `OutputLane` で、ここは層の大きさと、描いてよいかと、載っている
/// 表示装置を知らせるだけである。
@MainActor
final class OutputCanvasView: MetalLayerView {
    private let hub: FrameHub
    private let outputID: MappingConfig.OutputID
    private var lane: OutputLane?

    /// - Parameter presented: 提示の時刻を受け取る先 (計測)。
    init(
        outputID: MappingConfig.OutputID, hub: FrameHub,
        presented: (@Sendable (Double, [SourceFrame]) -> Void)?
    ) {
        self.hub = hub
        self.outputID = outputID
        super.init(renderer: hub.renderer)
        if let renderer = hub.renderer {
            lane = OutputLane(label: outputID.rawValue, layer: metalLayer, renderer: renderer, presented: presented)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return stop() }
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    /// 描くのをやめる。もう一度始めることはない。
    func stop() {
        guard let lane else { return }
        self.lane = nil
        lane.setActive(false)
        hub.detach(lane)
    }

    @objc private func windowChanged(_ notification: Notification) { place() }

    private func place() {
        guard let lane, let window else { return }
        lane.setActive(isDrawable)
        hub.attach(lane, to: outputID, on: window.screen)
    }
}
