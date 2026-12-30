// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import QuartzCore
import os

/// 表示装置の更新を、専用の thread で知らせる。main thread が止まっても知らせは続く。
final class DisplayClock: @unchecked Sendable {
    private let runLoop: CFRunLoop
    private let onRefresh: @Sendable (_ screen: UInt32, _ time: Double) -> Void
    /// 触るのは `runLoop` の thread だけ。
    private var links: [CADisplayLink] = []

    /// - Parameter onRefresh: 表示装置が更新するたびに、専用の thread で呼ぶ。
    init(onRefresh: @escaping @Sendable (_ screen: UInt32, _ time: Double) -> Void) {
        self.onRefresh = onRefresh
        let started = OSAllocatedUnfairLock<CFRunLoop?>(uncheckedState: nil)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            // 見張るものが無い間も run loop が終わらないようにする
            RunLoop.current.add(NSMachPort(), forMode: .default)
            started.withLockUnchecked { $0 = CFRunLoopGetCurrent() }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "mokumesh.display"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = started.withLockUnchecked { $0! }
    }

    deinit {
        let links = links
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            for link in links { link.invalidate() }
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(runLoop)
    }

    /// 見張る表示装置を差し替える。
    @MainActor
    func watch(_ screens: [UInt32: NSScreen]) {
        install(
            screens.map { id, screen in
                screen.displayLink(
                    target: Target(screen: id, onRefresh: onRefresh), selector: #selector(Target.refreshed(_:)))
            })
    }

    private func install(_ next: [CADisplayLink]) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            for link in links { link.invalidate() }
            links = next
            for link in next { link.add(to: .current, forMode: .default) }
        }
        CFRunLoopWakeUp(runLoop)
    }

    private final class Target: NSObject {
        let screen: UInt32
        let onRefresh: @Sendable (UInt32, Double) -> Void

        init(screen: UInt32, onRefresh: @escaping @Sendable (UInt32, Double) -> Void) {
            self.screen = screen
            self.onRefresh = onRefresh
        }

        @objc func refreshed(_ link: CADisplayLink) {
            // CFRunLoopRun は回るごとの autorelease pool を持たない
            autoreleasepool { onRefresh(screen, link.timestamp) }
        }
    }
}
