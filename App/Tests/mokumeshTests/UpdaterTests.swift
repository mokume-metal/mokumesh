// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import Testing

@testable import mokumesh

@MainActor
@Suite("更新の起こし方 (#85)")
struct UpdaterTests {
    @Test("Sparkle の任意の口に、綴りどおりに応える")
    func answers_optional_requirements() {
        // 任意の口は、名前が食い違ってもコンパイルが通り、ただ呼ばれなくなる
        for name in [
            "updater:mayPerformUpdateCheck:error:",
            "supportsGentleScheduledUpdateReminders",
            "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
            "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
            "standardUserDriverDidReceiveUserAttentionForUpdate:",
            "standardUserDriverWillFinishUpdateSession",
        ] {
            #expect(Updater.instancesRespond(to: NSSelectorFromString(name)), "\(name)")
        }
    }

    @Test("公開鍵の無い組み方では、更新を起こさない")
    func needs_feed_and_key() {
        #expect(!Updater.isConfigured([:]))
        #expect(!Updater.isConfigured(["SUFeedURL": "https://example.com/appcast.xml"]))
        #expect(!Updater.isConfigured(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": ""]))
        #expect(Updater.isConfigured(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "a"]))
    }

    @Test("本番と計測は、人が操作していない起動とみなす")
    func production_and_measurement_are_unattended() {
        #expect(!Arguments(["mokumesh"]).isUnattended)
        #expect(!Arguments(["mokumesh", "--window"]).isUnattended)
        #expect(Arguments(["mokumesh", "--config", "mapping.json"]).isUnattended)
        #expect(Arguments(["mokumesh", "--config", "mapping.json", "--window"]).isUnattended)
        #expect(Arguments(["mokumesh", "--measure", "60"]).isUnattended)
    }

    @Test("メニューに「更新を確認…」があり、更新を起こしていなければ使えない")
    func menu_item_is_disabled_without_updater() throws {
        _ = NSApplication.shared
        let menu = try #require(MainMenu.make().items.first?.submenu)
        let item = try #require(menu.items.first { $0.action == #selector(AppDelegate.checkForUpdates(_:)) })
        #expect(!AppDelegate(arguments: Arguments(["mokumesh"])).validateMenuItem(item))
    }
}
