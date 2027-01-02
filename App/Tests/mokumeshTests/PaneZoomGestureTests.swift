// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshMapping
import Testing

@testable import mokumesh

@MainActor
@Suite("ペインのスクロールとピンチ")
struct PaneZoomGestureTests {
    /// トラックパッドのピンチ。作る公開の口が無いので、読む所だけを差し替える。
    private final class Pinch: NSEvent {
        var amount = 0.0
        override var magnification: CGFloat { amount }
        override var locationInWindow: NSPoint { NSPoint(x: 30, y: 80) }
    }

    /// 高さ 100 のペインに 1 つ送り、受けた操作を返す。
    private func received(_ send: (MetalCanvasView) -> Void) -> [PaneZoomGesture] {
        let view = MetalCanvasView(hub: FrameHub(renderer: nil))
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        var gestures: [PaneZoomGesture] = []
        view.onZoom = { gestures.append($0) }
        send(view)
        return gestures
    }

    private func scroll(_ units: CGScrollEventUnit, _ y: Int32, x: Int32 = 0, command: Bool = false) throws -> NSEvent {
        let event = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        event.flags = command ? .maskCommand : []
        return try #require(NSEvent(cgEvent: event))
    }

    private func factor(_ gestures: [PaneZoomGesture]) -> Double? {
        guard gestures.count == 1, case .zoom(let factor, _) = gestures[0] else { return nil }
        return factor
    }

    @Test("トラックパッドのスクロールは、その分だけの移動")
    func trackpad_pans() throws {
        let event = try scroll(.pixel, 12, x: -7)
        let gestures = received { $0.scrollWheel(with: event) }
        guard gestures.count == 1, case .pan(let delta) = gestures[0] else {
            Issue.record("移動にならない: \(gestures)")
            return
        }
        #expect(delta == Point(x: -7, y: 12))
    }

    @Test("マウスのホイールと、⌘ を押しながらのスクロールは拡大。逆へ回せば縮む")
    func wheel_and_command_scroll_zoom() throws {
        for (units, command) in [(CGScrollEventUnit.line, false), (.line, true), (.pixel, true)] {
            let up = try scroll(units, 2, command: command), down = try scroll(units, -2, command: command)
            let grown = try #require(factor(received { $0.scrollWheel(with: up) }))
            let shrunk = try #require(factor(received { $0.scrollWheel(with: down) }))
            #expect(grown > 1 && shrunk < 1)
            #expect(abs(grown * shrunk - 1) < 1e-9)
        }
        // 横だけのスクロールでは拡大しない
        let sideways = try scroll(.line, 0, x: 3)
        #expect(received { $0.scrollWheel(with: sideways) }.isEmpty)
    }

    @Test("ピンチは、指の位置 (左上が原点) を中心にした拡大。閉じきっても裏返らない")
    func pinch_zooms_at_the_pointer() throws {
        let pinch = Pinch()
        pinch.amount = 0.25
        let gestures = received { $0.magnify(with: pinch) }
        guard gestures.count == 1, case .zoom(let factor, let point) = gestures[0] else {
            Issue.record("拡大にならない: \(gestures)")
            return
        }
        #expect(factor == 1.25)
        #expect(point == Point(x: 30, y: 20))
        pinch.amount = -3
        #expect(try #require(self.factor(received { $0.magnify(with: pinch) })) > 0)
    }
}
