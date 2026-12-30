// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import MokumeshMapping
import Testing

@testable import mokumesh

@MainActor
@Suite("操作窓の取り消し", .serialized)
struct WorkspaceUndoTests {
    /// run loop を少し回す。SwiftUI の中身を載せ終え、イベントごとの取り消しの group を閉じる。
    private func pump() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }

    /// メニューの項目が操作窓で使えるか。target の無い項目と同じく、first responder から
    /// responder chain を上り、最初に action を受けるものに尋ねる。
    private func isEnabled(_ item: NSMenuItem, in window: NSWindow) throws -> Bool {
        let action = try #require(item.action)
        var responder: NSResponder? = window.firstResponder ?? window
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        let receiver = try #require(responder)
        return (receiver as AnyObject).validateMenuItem?(item) ?? true
    }

    private func send(_ item: NSMenuItem, in window: NSWindow) throws {
        let action = try #require(item.action)
        let sent = (window.firstResponder ?? window).tryToPerform(action, with: item)
        #expect(sent)
        pump()
    }

    @Test("操作窓での編集は、メニューの「取り消す」で 1 回に 1 つずつ戻る (#36)")
    func menu_undo_reaches_the_document() throws {
        // メニューと窓は NSApplication が起きていないと作れない
        _ = NSApplication.shared
        let edit = try #require(MainMenu.make().items.first { $0.submenu?.title == "編集" }?.submenu)
        let undo = try #require(edit.items.first { $0.action == Selector(("undo:")) })
        let redo = try #require(edit.items.first { $0.action == Selector(("redo:")) })

        let document = EditorDocument()
        let displays = DisplayMonitor()
        defer { displays.stop() }
        let session = EditorSession(
            document: document, policy: PresentationPolicy(windowedOnly: true), displays: displays.displays)
        // GPU の無いランナーでも走るよう、描かずに窓だけを組む
        let context = AppContext(
            document: document, session: session, hub: FrameHub(renderer: nil), displays: displays, isProduction: false)
        let controller = WorkspaceWindowController(context: context)
        let window = try #require(controller.window)
        controller.showWindow(nil)
        defer { window.close() }
        pump()

        #expect(window.undoManager === context.undoManager)
        #expect(try isEnabled(undo, in: window) == false)

        let empty = document.config
        let output = try #require(session.addOutput(display: nil))
        pump()
        let withOutput = document.config
        session.addSurface()
        pump()
        let withSurface = document.config
        // プロジェクタ配置のペインのドラッグと同じ口
        let region = try #require(document.config.output(output)?.regions.first?.id)
        document.beginGesture("プロジェクタを動かす")
        session.moveRegion(region, to: Point(x: 100, y: 40))
        session.moveRegion(region, to: Point(x: 300, y: 80))
        document.endGesture()
        pump()
        let moved = document.config
        try #require(moved != withSurface)

        for expected in [withSurface, withOutput, empty] {
            #expect(try isEnabled(undo, in: window))
            try send(undo, in: window)
            #expect(document.config == expected)
        }
        #expect(try isEnabled(undo, in: window) == false)

        #expect(try isEnabled(redo, in: window))
        try send(redo, in: window)
        #expect(document.config == withOutput)
    }
}
