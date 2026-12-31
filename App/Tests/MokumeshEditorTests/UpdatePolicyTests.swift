// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("更新を確かめてよいか (#85)")
struct UpdatePolicyTests {
    @Test("全画面で映している間は、自動の確認だけを断る")
    func projecting_refuses_only_scheduled_checks() {
        let policy = UpdatePolicy(isProjecting: true, hasOtherInstances: false)
        #expect(policy.refusal(isUserInitiated: false) == .projecting)
        #expect(policy.refusal(isUserInitiated: true) == nil)
    }

    @Test("ほかに mokumesh が動いている間は、人が選んだ確認も断る")
    func other_instances_refuse_every_check() {
        for isProjecting in [false, true] {
            let policy = UpdatePolicy(isProjecting: isProjecting, hasOtherInstances: true)
            #expect(policy.refusal(isUserInitiated: false) == .otherInstances)
            #expect(policy.refusal(isUserInitiated: true) == .otherInstances)
        }
    }

    @Test("映してもいなければ、ほかに動いてもいなければ、確かめる")
    func idle_allows_checks() {
        let policy = UpdatePolicy(isProjecting: false, hasOtherInstances: false)
        #expect(policy.refusal(isUserInitiated: false) == nil)
        #expect(policy.refusal(isUserInitiated: true) == nil)
    }

    @Test("映しているとみなすのは、繋がっている表示装置への全画面だけ")
    func projecting_means_an_open_fullscreen_window() throws {
        let projector = DisplayInfo(id: 7, name: "PJ", pixelWidth: 1920, pixelHeight: 1080)
        let session = EditorSession(document: EditorDocument(), displays: [projector])
        #expect(!session.isProjecting)
        let output = try #require(session.addOutput(display: projector))
        session.setMode(.fullscreen, for: output)
        #expect(session.isProjecting)
        session.setDisplays([])
        #expect(!session.isProjecting)
        session.setDisplays([projector])
        session.setMode(.window, for: output)
        #expect(!session.isProjecting)
    }
}
