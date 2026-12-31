// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Metal
import MokumeshEditor
import MokumeshMapping
import Testing
import os

@testable import mokumesh

/// 取り込むたびに新しい 1 枚を返す映像。1 から数えた、取り込んだ回数を絵の番号とする。写しの番号は、元の絵と同じ。
private final class CountingSource: @unchecked Sendable {
    private let lock = NSLock()
    private let texture: any MTLTexture
    private var pulled: [SourceFrame] = []
    private var copied: [(copy: SourceFrame, number: Int)] = []
    private var isSending = true

    init() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        texture = try #require(device.makeTexture(descriptor: descriptor))
    }

    var count: Int { lock.withLock { pulled.count } }
    var copyCount: Int { lock.withLock { copied.count } }

    func pull() -> [String: SourceFrame] {
        let frame = SourceFrame(generated: texture)
        return lock.withLock {
            pulled.append(frame)
            return isSending ? ["main": frame] : [:]
        }
    }

    /// 映像が届かなくなる。取り込んだ回数は数え続ける。
    func stopSending() { lock.withLock { isSending = false } }

    /// 本物の `FrameCopies` の代わり。絵は写さず、番号だけを引き継ぐ。
    func copy(_ frames: [String: SourceFrame]) -> [String: SourceFrame] {
        frames.mapValues { original in
            let number = number(of: original) ?? 0
            let copy = SourceFrame(generated: texture)
            lock.withLock { copied.append((copy, number)) }
            return copy
        }
    }

    func makeLoop() -> OutputLoop {
        OutputLoop(makeCopier: { return { self.copy($0) } }, pull: { self.pull() })
    }

    func number(of frame: SourceFrame?) -> Int? {
        lock.withLock {
            pulled.firstIndex { $0 === frame }.map { $0 + 1 } ?? copied.first { $0.copy === frame }?.number
        }
    }
}

/// 出力 1 つの代わり。描いた絵の番号を順に覚える。
private final class Recorder: @unchecked Sendable {
    private let condition = NSCondition()
    private let source: CountingSource
    private var numbers: [Int] = []

    init(_ source: CountingSource) { self.source = source }

    var drawn: [Int] { condition.withLock { numbers } }

    func draw(_ update: OutputUpdate) {
        let number = source.number(of: update.frames["main"]) ?? 0
        condition.withLock {
            numbers.append(number)
            condition.broadcast()
        }
    }

    /// 描いた数が `count` に届くまで、呼んだ thread を止めて待つ。`seconds` を越えたら `false`。
    func waits(for count: Int, seconds: Double = 10) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        return condition.withLock {
            while numbers.count < count {
                guard condition.wait(until: deadline) else { return numbers.count >= count }
            }
            return true
        }
    }

    func lane(_ label: String) -> OutputLane {
        let lane = OutputLane(label: label) { return { self.draw($0) } }
        lane.setActive(true)
        return lane
    }
}

private let scene = OutputScene(regions: [], layers: [])

private let hasDisplay: Bool = {
    var count: UInt32 = 0
    return CGGetActiveDisplayList(0, nil, &count) == .success && count > 0
}()

@Suite(
    "すべての出力の更新", .serialized,
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "GPU の無い実行環境ではスキップする"))
struct OutputLoopTests {
    private static func id(_ index: Int) -> MappingConfig.OutputID { .init("output-\(index)") }

    @Test("1 回の更新で 1 度だけ取り込み、すべての出力が同じ番号の絵を描く", arguments: [1, 2, 4, 9])
    func outputs_draw_the_same_frame(count: Int) throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let recorders = (0..<count).map { _ in Recorder(source) }
        // 表示装置は出力ごとに別で、更新する瞬間も違う
        loop.setScreens(Dictionary(uniqueKeysWithValues: (0..<count).map { (UInt32($0), 60) }))
        loop.setScenes(Dictionary(uniqueKeysWithValues: (0..<count).map { (Self.id($0), scene) }))
        for (index, recorder) in recorders.enumerated() {
            loop.attach(recorder.lane("same-\(index)"), to: Self.id(index), on: UInt32(index))
        }

        let updates = 50
        for update in 0..<updates {
            for index in 0..<count {
                loop.refreshed(UInt32(index), at: (Double(update) + Double(index) / Double(count)) / 60)
            }
            for recorder in recorders { try #require(recorder.waits(for: update + 1)) }
        }
        #expect(source.count == updates)
        for recorder in recorders { #expect(recorder.drawn == Array(1...updates)) }
    }

    @Test("描く先が空かない出力があっても、残りの出力は描き続け、空いたら最新の絵だけを描く")
    func a_blocked_output_does_not_stop_the_others() throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let blocked = Recorder(source), running = Recorder(source)
        let gate = DispatchSemaphore(value: 0)
        let lane = OutputLane(label: "blocked") {
            // 描く先が空くのを待つ。検査が途中で止まっても終わるように期限を置く
            _ = gate.wait(timeout: .now() + 60)
            return { blocked.draw($0) }
        }
        lane.setActive(true)
        loop.setScreens([1: 120, 2: 60])
        loop.setScenes([Self.id(1): scene, Self.id(2): scene])
        loop.attach(running.lane("running"), to: Self.id(1), on: 1)
        loop.attach(lane, to: Self.id(2), on: 2)

        let updates = 40
        for update in 0..<updates {
            loop.refreshed(1, at: Double(update) / 120)
            if update % 2 == 0 { loop.refreshed(2, at: Double(update) / 120 + 0.001) }
            try #require(running.waits(for: update + 1))
        }
        #expect(blocked.drawn.isEmpty)
        gate.signal()
        try #require(blocked.waits(for: 1))
        // 60 Hz の側には偶数番の更新を配る。最後の更新も偶数番
        #expect(blocked.drawn == [updates])
    }

    @Test("描かせない出力と、外した出力には配らない")
    func inactive_outputs_are_skipped() throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let hidden = Recorder(source), detached = Recorder(source), shown = Recorder(source)
        let hiddenLane = hidden.lane("hidden"), detachedLane = detached.lane("detached")
        hiddenLane.setActive(false)
        loop.setScreens([1: 60])
        loop.setScenes([Self.id(1): scene, Self.id(2): scene, Self.id(3): scene])
        loop.attach(hiddenLane, to: Self.id(1), on: 1)
        loop.attach(detachedLane, to: Self.id(2), on: 1)
        loop.attach(shown.lane("shown"), to: Self.id(3), on: 1)
        loop.detach(detachedLane)

        loop.refreshed(1, at: 0)
        try #require(shown.waits(for: 1))
        hiddenLane.setActive(true)
        loop.refreshed(1, at: 1)
        try #require(shown.waits(for: 2))
        try #require(hidden.waits(for: 1))
        #expect(hidden.drawn == [2])
        #expect(detached.drawn.isEmpty)
    }

    private static func delayed(_ delay: Int) -> OutputScene {
        let surface = MappingConfig.Surface(name: "面", stream: "main", covering: .init(x: 0, y: 0, width: 1, height: 1))
        return OutputScene(regions: [], layers: [.surface(surface)], delay: delay)
    }

    @Test("遅らせた出力は、決めたフレームの数だけ前の番号の絵を描く。遅らせない出力は最新の番号のまま")
    func delayed_outputs_draw_older_frames() throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let delays = [0, 1, 2, 8]
        let recorders = delays.map { _ in Recorder(source) }
        loop.setScreens([1: 60])
        loop.setScenes(Dictionary(uniqueKeysWithValues: delays.map { (Self.id($0), Self.delayed($0)) }))
        for (delay, recorder) in zip(delays, recorders) {
            loop.attach(recorder.lane("delay-\(delay)"), to: Self.id(delay), on: 1)
        }
        let updates = 40
        for update in 1...updates {
            loop.refreshed(1, at: Double(update) / 60)
            for recorder in recorders { try #require(recorder.waits(for: update)) }
        }
        for (delay, recorder) in zip(delays, recorders) {
            // 初めは、遡れるいちばん古い絵を映して待つ
            let expected: [Int] = (1...updates).map { max($0 - delay, 1) }
            #expect(recorder.drawn == expected, "遅延 \(delay)")
        }
    }

    @Test("遅延の 1 フレームは、出力の載っている表示装置の更新 1 回になる")
    func a_frame_is_one_refresh_of_the_display() throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let fast = Recorder(source), slow = Recorder(source), slowDelayed = Recorder(source)
        loop.setScreens([1: 120, 2: 60])
        loop.setScenes([Self.id(1): Self.delayed(3), Self.id(2): Self.delayed(0), Self.id(3): Self.delayed(3)])
        loop.attach(fast.lane("fast"), to: Self.id(1), on: 1)
        loop.attach(slow.lane("slow"), to: Self.id(2), on: 2)
        loop.attach(slowDelayed.lane("slow-delayed"), to: Self.id(3), on: 2)

        let updates = 40
        for update in 1...updates {
            loop.refreshed(1, at: Double(update) / 120)
            if update % 2 == 0 { loop.refreshed(2, at: Double(update) / 120 + 0.001) }
            try #require(fast.waits(for: update))
            for recorder in [slow, slowDelayed] { try #require(recorder.waits(for: update / 2)) }
        }
        let everyUpdate: [Int] = (1...updates).map { max($0 - 3, 1) }
        #expect(fast.drawn == everyUpdate)
        let even: [Int] = (1...updates / 2).map { $0 * 2 }
        #expect(slow.drawn == even)
        // 60 Hz の 3 フレームは、120 Hz に合わせた更新の 6 回分
        let sixBefore: [Int] = even.map { max($0 - 6, 1) }
        #expect(slowDelayed.drawn == sixBefore)
    }

    @Test("遅延を変えても絵は途切れず、遅らせる出力が無くなれば写すのをやめる")
    func delay_changes_while_running() throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let recorder = Recorder(source)
        loop.setScreens([1: 60])
        loop.attach(recorder.lane("changing"), to: Self.id(1), on: 1)
        var update = 0
        func run(delay: Int) throws -> [Int] {
            loop.setScenes([Self.id(1): Self.delayed(delay)])
            for _ in 0..<6 {
                update += 1
                loop.refreshed(1, at: Double(update) / 60)
                try #require(recorder.waits(for: update))
            }
            return Array(recorder.drawn.suffix(6))
        }
        #expect(try run(delay: 0) == [1, 2, 3, 4, 5, 6])
        #expect(source.copyCount == 0)
        #expect(try run(delay: 3) == [7, 7, 7, 7, 8, 9])
        #expect(try run(delay: 1) == [12, 13, 14, 15, 16, 17])
        // 遅延を増やすと、覚えている一番古い絵で止まって待つ
        #expect(try run(delay: 4) == [18, 18, 18, 18, 19, 20])
        let copies = source.copyCount
        #expect(try run(delay: 0) == [25, 26, 27, 28, 29, 30])
        #expect(source.copyCount == copies)
    }

    @Test("映像が届かなくなると、遅らせた出力からは、その分だけ遅れて消える")
    func a_lost_stream_disappears_late() throws {
        let source = try CountingSource()
        let loop = source.makeLoop()
        let current = Recorder(source), late = Recorder(source)
        loop.setScreens([1: 60])
        loop.setScenes([Self.id(1): Self.delayed(0), Self.id(2): Self.delayed(2)])
        loop.attach(current.lane("current"), to: Self.id(1), on: 1)
        loop.attach(late.lane("late"), to: Self.id(2), on: 1)
        for update in 1...8 {
            if update == 5 { source.stopSending() }
            loop.refreshed(1, at: Double(update) / 60)
            for recorder in [current, late] { try #require(recorder.waits(for: update)) }
        }
        #expect(current.drawn == [1, 2, 3, 4, 0, 0, 0, 0])
        #expect(late.drawn == [1, 1, 1, 2, 3, 4, 0, 0])
    }

    @Test("遅らせる出力のために絵を写すのは、すべての出力へ配った後になる")
    func copies_do_not_hold_up_the_outputs() throws {
        let source = try CountingSource()
        let current = Recorder(source)
        // 写し始めたとき、遅らせない出力がその更新を描き終えられるか
        let waited = OSAllocatedUnfairLock(initialState: [Bool]())
        let loop = OutputLoop(
            makeCopier: {
                return { frames in
                    let isDrawn = current.waits(for: source.count)
                    waited.withLock { $0.append(isDrawn) }
                    return source.copy(frames)
                }
            }, pull: { source.pull() })
        loop.setScreens([1: 60])
        loop.setScenes([Self.id(1): Self.delayed(0), Self.id(2): Self.delayed(2)])
        loop.attach(current.lane("first"), to: Self.id(1), on: 1)
        loop.attach(Recorder(source).lane("second"), to: Self.id(2), on: 1)
        for update in 1...3 { loop.refreshed(1, at: Double(update) / 60) }
        #expect(waited.withLock { $0 } == [true, true, true])
    }

    @MainActor
    @Test("設定が使うモデルを読んだら、出力に渡す場面にも入る")
    func loaded_models_reach_the_outputs() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "mokumesh-\(UUID().uuidString).obj")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(TestSolid.box(.zero, SIMD3(1, 1, 1)).obj.utf8).write(to: file)
        let surface = MappingConfig.Surface(name: "box", stream: "main", shape: .model(path: file.path))
        let output = MappingConfig.Output(id: Self.id(1), display: .init(name: "PJ", id: 1), regions: [])
        let config = MappingConfig(layers: [.surface(surface)], outputs: [output])
        let renderer = try #require(Renderer())
        let hub = FrameHub(renderer: renderer)
        let feed = OutputFeed(session: EditorSession(document: EditorDocument(config: config)), hub: hub)

        // 描く列が受け取った、最後の場面が使うモデル
        let loaded = OSAllocatedUnfairLock(initialState: Set<String>())
        let lane = OutputLane(label: "models") {
            return { update in loaded.withLock { $0 = Set(update.scene.models.keys) } }
        }
        lane.setActive(true)
        hub.loop.setScreens([1: 60])
        hub.loop.attach(lane, to: Self.id(1), on: 1)
        hub.models.update(config)
        try #require(hub.models.problems.isEmpty)

        // 観測の知らせは main actor の次の番に届く
        for update in 0..<1000 where loaded.withLock({ $0.isEmpty }) {
            hub.loop.refreshed(1, at: Double(update) / 60)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(loaded.withLock { $0 } == [file.path])
        withExtendedLifetime(feed) {}
    }

    @MainActor
    @Test("main thread が止まっていても、出力は描き続ける", .enabled(if: hasDisplay, "表示装置が要る"))
    func outputs_draw_while_the_main_thread_is_blocked() throws {
        _ = NSApplication.shared
        let source = try CountingSource()
        let recorder = Recorder(source)
        let loop = source.makeLoop()
        let clock = DisplayClock { loop.refreshed($0, at: $1) }
        let screen = try #require(NSScreen.screens.first)
        loop.setScreens([1: Double(max(screen.maximumFramesPerSecond, 1))])
        loop.setScenes([Self.id(1): scene])
        loop.attach(recorder.lane("blocked-main"), to: Self.id(1), on: 1)
        clock.watch([1: screen])

        // この検査は main thread で走る。待つ間は main thread が止まり、run loop も回らない。
        // 120 Hz の表示装置で 100 ms に当たる 12 枚を待つ
        #expect(Thread.isMainThread)
        // 仮想の表示装置しか無い CI では知らせがまばらに来るので、期限を長く取る
        try #require(recorder.waits(for: 1, seconds: 60), "表示装置の知らせが来ない")
        #expect(recorder.waits(for: recorder.drawn.count + 12, seconds: 60))
        withExtendedLifetime(clock) {}
    }
}

@Suite("更新の配り方")
struct UpdatePacingTests {
    /// 表示装置を実際の周期で動かし、更新ごとに映した表示装置を返す。
    ///
    /// - Parameters:
    ///   - rates: 公称の 1 秒あたりの更新の回数。
    ///   - actual: 実際の回数。無ければ公称と同じ。
    ///   - jitter: 知らせの時刻の揺れ (秒)。1 回おきに前後へずらす。
    private func run(
        _ rates: [UInt32: Double], actual: [UInt32: Double] = [:], seconds: Double, jitter: Double = 0,
        stopping: (id: UInt32, at: Double)? = nil
    ) -> [(time: Double, screens: Set<UInt32>)] {
        var pacing = UpdatePacing()
        pacing.setScreens(rates)
        var refreshes: [(time: Double, id: UInt32)] = []
        for (id, rate) in rates {
            let rate = actual[id] ?? rate
            for index in 0..<Int(seconds * rate) {
                let time = Double(index) / rate
                if let stopping, stopping.id == id, time >= stopping.at { break }
                refreshes.append((time + (index % 2 == 0 ? jitter : -jitter) * Double(id), id))
            }
        }
        refreshes.sort { ($0.time, $0.id) < ($1.time, $1.id) }
        return refreshes.compactMap { refresh in
            pacing.refreshed(refresh.id, at: refresh.time).map { (refresh.time, $0.screens) }
        }
    }

    @Test("120 Hz に合わせて更新し、60 Hz の 2 台は同じ更新を 1 つおきに映す")
    func slower_screens_share_every_other_update() {
        let updates = run([1: 60, 2: 120, 3: 60], seconds: 10)
        #expect((1199...1201).contains(updates.count))
        #expect(updates.dropFirst(4).allSatisfy { $0.screens.contains(2) })
        #expect(updates.allSatisfy { $0.screens.contains(1) == $0.screens.contains(3) })
        #expect((598...602).contains(updates.count(where: { $0.screens.contains(1) })))
    }

    @Test("同じ速さの表示装置は、知らせの順が揺れても、どの更新も映す")
    func equal_screens_never_skip() {
        let updates = run([1: 60, 2: 60, 3: 60], seconds: 10, jitter: 0.0005)
        #expect(updates.count == 600)
        #expect(updates.allSatisfy { $0.screens == [1, 2, 3] })
    }

    @Test("公称が同じでも遅い表示装置には、更新した回数までしか映さない")
    func drift_does_not_pile_up() {
        let updates = run([1: 60, 2: 60], actual: [2: 59.94], seconds: 100)
        #expect(updates.count == 6000)
        // 59.94 Hz は 100 秒で 5994 回更新する。初めの余りの 2 回を足した数が上限
        #expect((5990...5996).contains(updates.count(where: { $0.screens.contains(2) })))
    }

    @Test("いちばん速い表示装置が止まったら、次に速い表示装置に合わせて更新を続ける")
    func the_next_screen_takes_over() {
        let updates = run([1: 60, 2: 120], seconds: 4, stopping: (id: 2, at: 2))
        let later = updates.filter { $0.time > 2.3 }
        #expect((100...104).contains(later.count))
        #expect(later.allSatisfy { $0.screens == [1] })
    }

    @Test("見張っていない表示装置の知らせでは更新しない")
    func unknown_screens_are_ignored() {
        var pacing = UpdatePacing()
        #expect(pacing.refreshed(1, at: 0) == nil)
        pacing.setScreens([1: 60])
        #expect(pacing.refreshed(2, at: 0) == nil)
        #expect(pacing.refreshed(1, at: 0)?.number == 1)
    }
}
