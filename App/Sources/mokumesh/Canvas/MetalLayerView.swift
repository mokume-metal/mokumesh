// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import QuartzCore

/// Metal の層を 1 枚載せ、大きさと画面の倍率に合わせるビュー。
@MainActor
class MetalLayerView: NSView {
    let metalLayer = CAMetalLayer()

    init(renderer: Renderer?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        if let renderer { metalLayer.device = renderer.device }
        metalLayer.pixelFormat = Renderer.drawablePixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.allowsNextDrawableTimeout = true
        layer?.addSublayer(metalLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 描いて画面に出るか。隠れた窓と大きさ 0 の層では、drawable が返って来ない。
    var isDrawable: Bool {
        bounds.width > 0 && bounds.height > 0 && window?.occlusionState.contains(.visible) == true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}
