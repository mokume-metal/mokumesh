// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import MokumeshEditor
@preconcurrency import Sparkle

/// アプリの更新 (#85)。Sparkle を知るのはこの型だけ。
///
/// 起こすのは編集の起動だけで、本番 (`--config`) と計測では作らない。1 日 1 回確かめ、見つけた版は
/// 操作窓の下端に出す。Sparkle の窓は、人がそこかメニューを選んだときだけ開く。
@MainActor
final class Updater: NSObject {
    private unowned let context: AppContext
    private var controller: SPUStandardUpdaterController?

    /// 更新に要る値が `Info.plist` に無ければ `nil`。公開鍵を入れるのは Release の組み立てだけなので、
    /// `swift run` や手元の `make dmg` では起きない (`scripts/build-app.sh`)。
    init?(context: AppContext, info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        guard Self.isConfigured(info) else { return nil }
        self.context = context
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    static func isConfigured(_ info: [String: Any]) -> Bool {
        ["SUFeedURL", "SUPublicEDKey"].allSatisfy { (info[$0] as? String)?.isEmpty == false }
    }

    var canCheck: Bool { controller?.updater.canCheckForUpdates ?? false }

    /// 人が選んだ確認。見つけてある版があれば、その窓を前に出す。
    func check() {
        // 見つけてある版の窓を出すだけのときは、Sparkle は `mayPerform` を尋ねない
        if let refusal = policy.refusal(isUserInitiated: true) {
            context.status.message = Self.reason(refusal)
            return
        }
        controller?.checkForUpdates(nil)
    }

    private var policy: UpdatePolicy {
        UpdatePolicy(isProjecting: context.session.isProjecting, hasOtherInstances: Self.hasOtherInstances)
    }

    private static func reason(_ refusal: UpdatePolicy.Refusal) -> String {
        switch refusal {
        case .projecting: "全画面で映している間は、更新を確かめない"
        case .otherInstances: "ほかの mokumesh が動いているので、更新できない (更新すると、その映像も止まる)"
        }
    }

    private static var hasOtherInstances: Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    // MARK: - 更新する側からの終了

    /// Sparkle の、入れ替えと開き直しを受け持つ補助のアプリ。
    static let installerIdentifier = "org.sparkle-project.Sparkle.Updater"

    /// いま処理している終了の要求が、更新のためのものか。
    ///
    /// 補助のアプリは、同じ `.app` から起動した全部のプロセスへ終了を送る。`UpdatePolicy` が見るのは
    /// 確かめるときだけなので、その後に起動した本番は、受ける側でも断らないと止まる。
    static var isQuitRequestedByInstaller: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventID == AEEventID(kAEQuitApplication),
            let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
        else { return false }
        return NSRunningApplication(processIdentifier: sender.int32Value)?.bundleIdentifier == installerIdentifier
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard let refusal = policy.refusal(isUserInitiated: updateCheck == .updates) else { return }
        throw NSError(
            domain: "mokumesh.update", code: 1, userInfo: [NSLocalizedDescriptionKey: Self.reason(refusal)])
    }
}

extension Updater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// 自動の確認で見つけた版は、いつでも自分で知らせる (Sparkle の窓を勝手に開かせない)。
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        context.status.availableUpdate = .init(version: update.displayVersionString) { [weak self] in self?.check() }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        context.status.availableUpdate = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        context.status.availableUpdate = nil
    }
}
