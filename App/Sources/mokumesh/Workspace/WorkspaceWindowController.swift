// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
import SwiftUI
import UniformTypeIdentifiers

/// 操作窓。階層・中央のペイン・inspector を `NSSplitViewController` の 3 項目に並べる
/// (ADR-0003 決定 8)。
///
/// 内容は題の帯の下まで広げ (`.fullSizeContentView`)、階層と inspector を内容の上に浮くガラスにする。
/// 足す・消すなどの操作はツールバーに集める。メニューとツールバーの項目 (面を足す・消す・
/// ペインの最大化など) は responder chain でここに届き、使えるかどうかは 1 つの判定で決める。
@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
    NSToolbarDelegate, NSToolbarItemValidation, NSMenuDelegate
{
    private unowned let context: AppContext
    private var session: EditorSession { context.session }

    init(context: AppContext) {
        self.context = context
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 960, height: 600)
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        super.init(window: window)
        // 中身より先に入れる。SwiftUI の中身は載せたときに窓の undoManager を読み、そのとき delegate が
        // 無いと、窓が自前の空の UndoManager を作って持ち続ける (後から delegate を入れても尋ねない。#36)
        window.delegate = self

        let split = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: Self.host(HierarchyView(context: context)))
        sidebar.minimumThickness = 200
        sidebar.maximumThickness = 380
        let content = NSSplitViewItem(viewController: Self.host(WorkspaceContentView(context: context)))
        content.minimumThickness = 480
        let inspector = NSSplitViewItem(inspectorWithViewController: Self.host(InspectorView(context: context)))
        inspector.minimumThickness = 240
        inspector.maximumThickness = 420
        split.splitViewItems = [sidebar, content, inspector]
        // 仕切りの位置を次の起動へ残す
        split.splitView.autosaveName = "mokumesh.workspace.split"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1440, height: 900))
        let toolbar = NSToolbar(identifier: "mokumesh.workspace.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        if !window.setFrameUsingName("mokumesh.workspace") { window.center() }
        window.setFrameAutosaveName("mokumesh.workspace")
        context.document.observeChanges { [weak self] _, _ in self?.refreshTitle() }
        refreshTitle()
        followChanges { [weak self] in self?.refreshToggles() }
        updateControlDisplay()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// SwiftUI の中身を包む。中身の大きさで窓の大きさを縛らせない。
    private static func host(_ view: some View) -> NSViewController {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        return controller
    }

    /// 窓の題にファイル名と未保存の印を出す。
    func refreshTitle() {
        guard let window else { return }
        let url = context.document.fileURL
        window.title = url?.lastPathComponent ?? "名称未設定"
        window.representedURL = url
        window.isDocumentEdited = context.document.isDirty
        window.subtitle = "チャンネル \(context.document.config.channel)"
    }

    /// 操作窓の載っている表示装置を、出し方の決まりに知らせる (そこを全画面で覆わないため)。
    private func updateControlDisplay() {
        session.policy.controlDisplayID = window?.screen.flatMap(DisplayMonitor.displayID(of:))
    }

    // MARK: - NSWindowDelegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        context.undoManager
    }

    func windowDidChangeScreen(_ notification: Notification) {
        updateControlDisplay()
    }

    /// 操作窓を閉じるのはアプリを終えること (保存していなければ尋ねる)。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    // MARK: - メニュー

    @objc func addSurface(_ sender: Any?) {
        session.addSurface()
    }

    @objc func addMask(_ sender: Any?) {
        session.addMask()
    }

    /// OBJ のファイルを選ばせて、モデルの面として足す。
    @objc func addModel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.message = "立体のモデル (OBJ) を選んでください。"
        if let type = UTType(filenameExtension: "obj") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 読めなければ、理由が下端に出る
        session.addModel(at: url)
    }

    @objc func delete(_ sender: Any?) {
        session.deleteSelection()
    }

    @objc func togglePaneMaximized(_ sender: NSMenuItem) {
        guard PaneKind.allCases.indices.contains(sender.tag) else { return }
        session.paneLayout.toggleMaximized(PaneKind.allCases[sender.tag])
    }

    @objc func toggleKeystoneHandles(_ sender: Any?) {
        session.showsKeystoneHandles.toggle()
    }

    @objc func toggleCalibration(_ sender: Any?) {
        session.isCalibrating.toggle()
    }

    @objc func toggleHighlight(_ sender: Any?) {
        session.highlightsSelection.toggle()
    }

    @objc func zoomStageIn(_ sender: Any?) {
        session.stageZoom = session.stageZoom.scaled(by: PaneZoom.step)
    }

    @objc func zoomStageOut(_ sender: Any?) {
        session.stageZoom = session.stageZoom.scaled(by: 1 / PaneZoom.step)
    }

    @objc func showWholeStage(_ sender: Any?) {
        session.stageZoom = .init()
    }

    @objc func addOutput(_ sender: NSMenuItem) {
        let display = sender.representedObject as? DisplayInfo
        session.addOutput(display: display)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(delete(_:)):
            return canPerform(menuItem.action)
        case #selector(togglePaneMaximized(_:)):
            let pane = PaneKind.allCases.indices.contains(menuItem.tag) ? PaneKind.allCases[menuItem.tag] : nil
            menuItem.state = pane != nil && session.paneLayout.maximized == pane ? .on : .off
            return pane != nil
        case #selector(toggleKeystoneHandles(_:)):
            menuItem.state = session.showsKeystoneHandles ? .on : .off
            return true
        case #selector(toggleCalibration(_:)):
            menuItem.state = session.isCalibrating ? .on : .off
            return true
        case #selector(toggleHighlight(_:)):
            menuItem.state = session.highlightsSelection ? .on : .off
            return true
        case #selector(zoomStageIn(_:)):
            return session.isStageShown && session.stageZoom.scale < PaneZoom.range.upperBound
        case #selector(zoomStageOut(_:)), #selector(showWholeStage(_:)):
            return session.isStageShown && !session.stageZoom.isWhole
        default:
            return true
        }
    }

    /// メニューとツールバーで共通の、使えるかどうかの判定。
    private func canPerform(_ action: Selector?) -> Bool {
        switch action {
        case #selector(delete(_:)): session.canDeleteSelection
        default: true
        }
    }

    // MARK: - ツールバー

    private enum ToolbarID {
        static let add = NSToolbarItem.Identifier("mokumesh.add")
        static let delete = NSToolbarItem.Identifier("mokumesh.delete")
        static let keystone = NSToolbarItem.Identifier("mokumesh.keystone")
        static let calibration = NSToolbarItem.Identifier("mokumesh.calibration")
        static let highlight = NSToolbarItem.Identifier("mokumesh.highlight")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar, .sidebarTrackingSeparator, ToolbarID.add, ToolbarID.delete, .flexibleSpace,
            ToolbarID.keystone, ToolbarID.calibration, ToolbarID.highlight, .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case ToolbarID.add:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "足す")
            item.label = "足す"
            item.toolTip = "面・マスク・出力を足す"
            item.showsIndicator = true
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            return item
        case ToolbarID.delete:
            return button(
                identifier, symbol: "trash", label: "消す", tip: "選んだ面・マスク・出力を消す", action: #selector(delete(_:)))
        case ToolbarID.keystone:
            return toggle(
                identifier, symbol: "skew", label: "4 隅",
                tip: "出力の窓に台形補正の 4 隅を出し、ドラッグと矢印キー (shift で 10 画素) で動かす",
                action: #selector(toggleKeystoneHandles(_:)))
        case ToolbarID.calibration:
            return toggle(
                identifier, symbol: "cube.transparent", label: "モデル合わせ",
                tip: "モデルの頂点の印をプロジェクタで映し、ドラッグと矢印キー (shift で 10 画素) で実物の角へ合わせる",
                action: #selector(toggleCalibration(_:)))
        case ToolbarID.highlight:
            return toggle(
                identifier, symbol: "lightbulb", label: "光らせる",
                tip: "選んだ面を、出力の窓と出力のペインで白く光らせる", action: #selector(toggleHighlight(_:)))
        default:
            return nil
        }
    }

    private func button(
        _ identifier: NSToolbarItem.Identifier, symbol: String, label: String, tip: String, action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = tip
        item.action = action
        item.target = self
        return item
    }

    /// 入り切りの状態を見せるため、押したままになるボタン。
    private func toggle(
        _ identifier: NSToolbarItem.Identifier, symbol: String, label: String, tip: String, action: Selector
    ) -> NSToolbarItem {
        let item = button(identifier, symbol: symbol, label: label, tip: tip, action: action)
        let toggle = NSButton(image: item.image!, target: self, action: action)
        toggle.setButtonType(.pushOnPushOff)
        toggle.bezelStyle = .toolbar
        toggle.toolTip = item.toolTip
        item.view = toggle
        return item
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        canPerform(item.action)
    }

    /// 入り切りのボタンの押したままの見た目を、いまの状態に合わせる。
    ///
    /// `view` を持つ項目には、AppKit が `validateToolbarItem` を自動では呼ばない。状態はメニューや
    /// inspector からも変わるので、変わったことを観測して呼ぶ。
    private func refreshToggles() {
        // 項目がまだ無くても状態を読み、観測の対象にする
        let states = [
            ToolbarID.keystone: session.showsKeystoneHandles, ToolbarID.calibration: session.isCalibrating,
            ToolbarID.highlight: session.highlightsSelection,
        ]
        for item in window?.toolbar?.items ?? [] {
            guard let isOn = states[item.itemIdentifier] else { continue }
            (item.view as? NSButton)?.state = isOn ? .on : .off
        }
    }

    /// 足すメニュー。表示装置は抜き差しで変わるので、開くたびに作り直す。
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // NSMenuToolbarItem の中身は pull-down の NSPopUpButton で、メニューの先頭の項目をボタンの題に
        // 使い、開いたメニューには出さない。題の役だけを持つ空の項目を先に積み、「面を足す」を食わせない (#37)
        menu.addItem(NSMenuItem())
        menu.addItem(withTitle: "面を足す", action: #selector(addSurface(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "マスクを足す", action: #selector(addMask(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "モデルを足す…", action: #selector(addModel(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "出力を足す"))
        for display in session.displays {
            let item = menu.addItem(
                withTitle: "\(display.name)  (\(Int(display.pixelWidth))×\(Int(display.pixelHeight)))",
                action: #selector(addOutput(_:)), keyEquivalent: "")
            item.representedObject = display
            item.target = self
        }
        menu.addItem(withTitle: "表示装置なし (窓で確かめる)", action: #selector(addOutput(_:)), keyEquivalent: "")
            .target = self
    }
}
