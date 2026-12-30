// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import SwiftUI
import Testing

@testable import mokumesh

private final class Delegate: NSObject, NSWindowDelegate {
    let manager = UndoManager()
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { manager }
}

private final class OverridingView<V: View>: NSHostingView<V> {
    var shared: UndoManager?
    override var undoManager: UndoManager? { shared }
}

private final class OverridingController<V: View>: NSHostingController<V> {
    var shared: UndoManager?
    override var undoManager: UndoManager? { shared }
}

@MainActor private func hostingViews(_ view: NSView) -> [NSView] {
    (String(describing: type(of: view)).contains("Hosting") ? [view] : []) + view.subviews.flatMap(hostingViews)
}

@MainActor private func report(_ label: String, from start: NSResponder, expected: UndoManager) {
    let item = NSMenuItem(title: "undo", action: Selector(("undo:")), keyEquivalent: "")
    var lines: [String] = []
    var current: NSResponder? = start
    var handled = false
    while let responder = current {
        let handles = responder.responds(to: Selector(("undo:")))
        var line = "  \(type(of: responder)) undo:=\(handles) manager=\(responder.undoManager.map { $0 === expected ? "shared" : "OTHER" } ?? "nil")"
        if handles, !handled {
            handled = true
            let valid = (responder as AnyObject).validateMenuItem?(item)
            line += " <- 受け手 valid=\(String(describing: valid)) title=\(item.title)"
        }
        lines.append(line)
        current = responder.nextResponder
    }
    print("PROBE \(label)\n" + lines.joined(separator: "\n"))
}

@MainActor private func pump() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5)) }

@MainActor @Suite("調査: 取り消しの届き先", .serialized) struct UndoProbe {
    @Test func small_windows() {
        for variant in ["delegate-before", "delegate-after", "view-override", "controller-override"] {
            let delegate = Delegate()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            if variant != "delegate-after" { window.delegate = delegate }
            let root = List { Text("a"); Text("b") }
            switch variant {
            case "view-override":
                let view = OverridingView(rootView: root)
                view.shared = delegate.manager
                window.contentView = view
            case "controller-override":
                let controller = OverridingController(rootView: root)
                controller.shared = delegate.manager
                window.contentViewController = controller
            default: window.contentViewController = NSHostingController(rootView: root)
            }
            window.setContentSize(NSSize(width: 300, height: 200))
            window.delegate = delegate
            window.makeKeyAndOrderFront(nil)
            pump()
            delegate.manager.registerUndo(withTarget: delegate) { _ in }
            delegate.manager.setActionName("X")
            pump()
            print("PROBE \(variant) key=\(window.isKeyWindow) windowShared=\(window.undoManager === delegate.manager)")
            for view in hostingViews(window.contentView!).prefix(3) {
                report("\(variant) \(type(of: view))", from: view, expected: delegate.manager)
            }
            if let first = window.firstResponder { report("\(variant) firstResponder", from: first, expected: delegate.manager) }
            window.close()
        }
    }

    @Test func workspace() throws {
        let document = EditorDocument()
        let displays = DisplayMonitor()
        let session = EditorSession(
            document: document, policy: PresentationPolicy(windowedOnly: true), displays: displays.displays)
        let context = AppContext(
            document: document, session: session, hub: FrameHub(renderer: nil), displays: displays, isProduction: false)
        let controller = WorkspaceWindowController(context: context)
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        pump()
        session.addSurface()
        pump()
        print("PROBE workspace key=\(window.isKeyWindow) windowShared=\(window.undoManager === context.undoManager) canUndo=\(context.undoManager.canUndo)")
        if let first = window.firstResponder { report("workspace firstResponder", from: first, expected: context.undoManager) }
        for item in try #require(window.contentViewController as? NSSplitViewController).splitViewItems {
            report("workspace \(type(of: item.viewController))", from: item.viewController.view, expected: context.undoManager)
        }
        window.close()
    }
}
