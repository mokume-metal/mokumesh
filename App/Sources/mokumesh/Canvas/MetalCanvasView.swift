// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import QuartzCore

/// ペインの描く場所 1 つ (ADR-0003 決定 6)。
///
/// 表示に合わせて main thread で起き (`NSView.displayLink`)、出力と同じ更新の映像 (`FrameHub`) を、`scene` が
/// 返す中身で描く。窓から外れたら起きるのをやめ、見えていないときは描かない。
@MainActor
final class MetalCanvasView: MetalLayerView {
    private let hub: FrameHub
    private let frameRate: Float?
    private var displayLink: CADisplayLink?

    /// 描く中身。描く直前に、いまの大きさ (point) で呼ぶ。
    var scene: (CGSize) -> RenderScene? = { _ in nil }

    /// - Parameter frameRate: 1 秒に描く回数の上限。`nil` なら表示装置の更新ごとに描く。
    init(hub: FrameHub, frameRate: Float? = nil) {
        self.hub = hub
        self.frameRate = frameRate
        super.init(renderer: hub.renderer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        // displayLink は target を強く持つので、窓から外れたら必ず止める
        guard let window else { return stop() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged(_:)), name: NSWindow.didChangeScreenNotification, object: window)
        hub.placePane(self, on: window.screen)
        guard displayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        if let frameRate {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: frameRate, preferred: frameRate)
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        hub.removePane(self)
    }

    @objc private func screenChanged(_ notification: Notification) {
        guard displayLink != nil else { return }
        hub.placePane(self, on: window?.screen)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let renderer = hub.renderer, isDrawable, let scene = scene(bounds.size) else { return }
        renderer.draw(
            regions: scene.regions, layers: scene.layers, frames: hub.framesForDrawing(patterns: scene.patterns),
            models: hub.models.models, blending: scene.isBlended ? hub.blending : nil, into: metalLayer)
    }
}
