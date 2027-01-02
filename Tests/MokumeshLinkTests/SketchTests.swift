// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import IOSurface
import Testing

@testable import MokumeshLink

/// 走っている mokume の作品を一覧から見つけ、繋いで受ける (ADR-0004)。送り手は `FakeSketch`。
@Suite("走っている作品を受ける", .serialized)
final class SketchTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-frames-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    // MARK: - 助け

    /// 条件が満ちるまで待つ。**待つ側が期限を持つ** — 越えたら false を返す。
    private func waitUntil(seconds: Double = 5, _ condition: () -> Bool) -> Bool {
        let deadline = DispatchTime.now() + seconds
        while DispatchTime.now() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return condition()
    }

    /// - Parameter answer: 答えを見切るまでの最初の期限 (秒)。
    private func receiver(_ sketch: FakeSketch, size: SketchEntry.Size? = nil, answer: Double = 5) -> SketchReceiver {
        SketchReceiver(
            serviceName: sketch.serviceName, size: size ?? sketch.size, name: "検査", directory: directory,
            timing: .init(answer: answer, resend: 0.01))
    }

    private func connect(_ receiver: SketchReceiver, _ sketch: FakeSketch) -> Bool {
        waitUntil {
            sketch.serve()
            return receiver.state == .connected
        }
    }

    /// 1 枚描き、届いたものを取る。
    private func next(_ receiver: SketchReceiver, _ sketch: FakeSketch, _ value: Float16) -> SketchFrame? {
        guard waitUntil({ sketch.draw(value) }) else { return nil }
        var frame: SketchFrame?
        _ = waitUntil {
            frame = receiver.latest()
            return frame != nil
        }
        return frame
    }

    private func firstPixel(_ surface: IOSurfaceRef) -> Float16 {
        IOSurfaceLock(surface, .readOnly, nil)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        return IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: Float16.self).pointee
    }

    // MARK: - 一覧

    @Test("目録を読むと、生きている作品だけが並ぶ。知らない版は数だけ、大きさの欠けたものは大きさ無しで出る")
    func listing_shows_living_sketches() throws {
        #expect(SketchListing.read(in: directory.appendingPathComponent("none")) == SketchListing())
        let bricks = try FakeSketch("Bricks", in: directory, extra: ["title": "れんが", "startedAt": 2])
        let waves = try FakeSketch("Waves", in: directory, extra: ["startedAt": 1, "height": NSNull()])
        let future = try FakeSketch("Future", in: directory, extra: ["schemaVersion": 2])
        let dead = try FakeSketch("Dead", in: directory)
        let deadFuture = try FakeSketch("DeadFuture", in: directory, extra: ["schemaVersion": 2])
        dead.crash()
        deadFuture.crash()
        try Data("{".utf8).write(to: directory.appendingPathComponent("broken.json"))

        let listing = SketchListing.read(in: directory)
        #expect(listing.entries.map(\.sketch) == ["Waves", "Bricks"])
        #expect(listing.entries.map(\.size) == [nil, .init(width: 8, height: 4)])
        #expect(listing.entries.last?.title == "れんが")
        #expect(listing.entries.last?.identity == "/works/Bricks")
        #expect(listing.unsupportedCount == 1)

        bricks.stop()
        #expect(SketchListing.read(in: directory).entries.map(\.sketch) == ["Waves"])
        // 受け手は、生きていない項目も消さない
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 5)
        withExtendedLifetime((waves, future)) {}
    }

    // MARK: - 繋ぐ・受ける

    @Test("繋ぐと、描いた絵と番号が半精度のまま届く。1.0 を超える明るさも残る")
    func frame_arrives_in_half_float() throws {
        let sketch = try FakeSketch(in: directory)
        let receiver = receiver(sketch)
        #expect(receiver.state == .connecting)
        #expect(connect(receiver, sketch), "繋がらない")
        #expect(sketch.receiverName == "検査")
        let frame = try #require(next(receiver, sketch, 2.5))
        #expect(frame.frame == Int(sketch.frameCount))
        #expect(frame.size == .init(width: 8, height: 4))
        #expect(firstPixel(frame.surface) == 2.5)
        #expect(frame.drawnHostTime <= frame.arrivedHostTime)
        #expect(receiver.latest() == nil, "同じ 1 枚を 2 度渡した")
    }

    @Test("持っている面には書かれず、手放した面はまた使われる")
    func held_surface_is_not_overwritten() throws {
        let sketch = try FakeSketch(in: directory)
        let receiver = receiver(sketch)
        #expect(connect(receiver, sketch))
        let held = try #require(next(receiver, sketch, 1))
        // 面の枚数より多く回す。手放した面が返らなければ、途中で描けなくなる
        for value in 2...20 {
            let frame = try #require(next(receiver, sketch, Float16(value)), "\(value) 枚目が届かない")
            #expect(firstPixel(frame.surface) == Float16(value))
        }
        #expect(firstPixel(held.surface) == 1)
        #expect(sketch.strayReleases == 0)
    }

    @Test("取られないうちに追い越された 1 枚は、作品へ返る")
    func superseded_frames_are_returned() throws {
        let sketch = try FakeSketch(in: directory)
        let receiver = receiver(sketch)
        #expect(connect(receiver, sketch))
        for value in 1...20 { #expect(waitUntil { sketch.draw(Float16(value)) }, "\(value) 枚目を描けない") }
        #expect(waitUntil { receiver.counters.framesArrived == 20 })
        #expect(receiver.counters.framesSuperseded == 19)
        #expect(receiver.latest().map { firstPixel($0.surface) } == 20)
    }

    // MARK: - 変わる・断られる・答えない

    @Test("大きさが変わると面を作り直して繋ぎ直す。前の 1 枚は読め、後から手放しても作品へは返さない")
    func resize_reconnects_with_new_surfaces() throws {
        let sketch = try FakeSketch(in: directory)
        let receiver = receiver(sketch)
        #expect(connect(receiver, sketch))
        var old = next(receiver, sketch, 1)
        #expect(old != nil)
        try sketch.resize(.init(width: 16, height: 8))
        let new = try #require(next(receiver, sketch, 2))
        #expect(new.size == .init(width: 16, height: 8))
        #expect(new.surfaceSet != old?.surfaceSet)
        #expect(old.map { firstPixel($0.surface) } == 1)
        old = nil
        sketch.serve()
        #expect(sketch.strayReleases == 0, "作品がもう持っていない面を返した")
        #expect(sketch.connects == 2)
    }

    @Test("目録を読んだ後に大きさが変わっていても、読み直して繋ぐ")
    func size_refusal_rereads_the_listing() throws {
        let sketch = try FakeSketch(in: directory)
        let receiver = receiver(sketch, size: .init(width: 4, height: 4))
        #expect(connect(receiver, sketch))
        #expect(next(receiver, sketch, 1)?.size == sketch.size)
        #expect(sketch.connects == 2)
    }

    @Test("目録の大きさでも断られるなら、断られたと伝えて止まる")
    func persistent_refusal_stops() throws {
        let sketch = try FakeSketch(in: directory, extra: ["width": 4, "height": 4])
        let receiver = receiver(sketch, size: .init(width: 4, height: 4))
        #expect(
            waitUntil {
                sketch.serve()
                return receiver.state == .stopped(.refused(.surfaceSize))
            }, "\(receiver.state)")
    }

    @Test("答えが来なければ受け口を替えて繋ぎ直し、答えるようになれば繋がる")
    func lost_answer_is_retried() throws {
        let sketch = try FakeSketch(in: directory)
        sketch.answer = .silent
        let receiver = receiver(sketch, answer: 0.2)
        #expect(
            waitUntil {
                sketch.serve()
                return sketch.connects == 1
            })
        sketch.answer = .normal
        #expect(connect(receiver, sketch), "\(receiver.state)")
        #expect(receiver.counters.connects >= 2)
        #expect(next(receiver, sketch, 3).map { firstPixel($0.surface) } == 3)
    }

    @Test("続けて 3 度答えなければ、答えないと伝えて止まる")
    func silent_sketch_is_given_up() throws {
        let sketch = try FakeSketch(in: directory)
        sketch.answer = .silent
        let receiver = receiver(sketch, answer: 0.02)
        #expect(
            waitUntil {
                sketch.serve()
                return receiver.state == .stopped(.noAnswer)
            }, "\(receiver.state)")
        sketch.serve()
        #expect(receiver.counters.connects == 3)
    }

    @Test("知らない色空間の絵は、推して映さずに止まる")
    func unknown_color_space_stops() throws {
        let sketch = try FakeSketch(in: directory)
        sketch.colorSpace = "kCGColorSpaceSRGB"
        let receiver = receiver(sketch)
        #expect(connect(receiver, sketch))
        #expect(sketch.draw(1))
        #expect(waitUntil { receiver.state == .stopped(.unsupportedPicture) })
        #expect(receiver.latest() == nil)
    }

    @Test("作品が居なくなると止まり、こちらから閉じると作品へ伝わる")
    func both_ends_notice_the_other_leaving() throws {
        let crashing = try FakeSketch(in: directory)
        let left = receiver(crashing)
        #expect(connect(left, crashing))
        let last = try #require(next(left, crashing, 1))
        crashing.crash()
        #expect(waitUntil { left.state == .stopped(.gone) })
        #expect(firstPixel(last.surface) == 1)

        let staying = try FakeSketch(in: directory)
        let leaving = receiver(staying)
        #expect(connect(leaving, staying))
        leaving.close()
        #expect(
            waitUntil {
                staying.serve()
                return staying.disconnects == 1
            })
        #expect(leaving.state == .stopped(.closed))
        #expect(!staying.isConnected)
    }

    // MARK: - 複数の作品

    private func connections(retryInterval: Double = 0) -> SketchConnections {
        SketchConnections(directory: directory, timing: .init(answer: 5, resend: 0.01), retryInterval: retryInterval)
    }

    private func entry(_ sketch: FakeSketch) throws -> SketchEntry {
        try #require(SketchListing.entry(sketch.serviceName, in: directory))
    }

    /// `sketch` が 1 枚描き、`stream` に届いた値。ほかの映像に届いたものは捨てる。
    private func value(_ connections: SketchConnections, _ stream: String, _ sketch: FakeSketch, _ value: Float16) -> Float16? {
        guard waitUntil({ sketch.draw(value) }) else { return nil }
        var found: Float16?
        _ = waitUntil {
            found = connections.pull()[stream].map { firstPixel($0.surface) }
            return found != nil
        }
        return found
    }

    @Test("2 つの作品を同時に受け、片方を止める・走らせ直す間も、もう片方は 1 枚も途切れない")
    func sketches_do_not_disturb_each_other() throws {
        let connections = connections()
        // 作品名は同じで、場所が違う
        let left = try FakeSketch("Bricks", identity: "/a/Bricks", in: directory)
        var right: FakeSketch? = try FakeSketch("Bricks", identity: "/b/Bricks", in: directory)
        let leftEntry = try entry(left)
        connections.connect(["left": leftEntry, "right": try entry(right!)])
        for value in 1...5 {
            #expect(self.value(connections, "left", left, Float16(value)) == Float16(value))
            #expect(self.value(connections, "right", right!, Float16(value * 10)) == Float16(value * 10))
        }

        right?.stop()
        right = nil
        #expect(waitUntil { connections.states["right"] == .stopped(.gone) })
        for value in 6...15 { #expect(self.value(connections, "left", left, Float16(value)) == Float16(value)) }

        let restarted = try FakeSketch("Bricks", identity: "/b/Bricks", in: directory)
        connections.connect(["left": leftEntry, "right": try entry(restarted)])
        #expect(value(connections, "left", left, 16) == 16)
        #expect(value(connections, "right", restarted, 99) == 99)
        #expect(connections.counters["left"]?.framesArrived == 16)
        #expect(left.connects == 1, "関係の無い作品へ繋ぎ直した")
    }

    @Test("同じ作品を 2 つの映像が指しても、接続は 1 本で、同じ 1 枚が届く")
    func one_connection_per_sketch() throws {
        let connections = connections()
        let sketch = try FakeSketch(in: directory)
        let entry = try entry(sketch)
        connections.connect(["a": entry, "b": entry])
        #expect(waitUntil { sketch.draw(7) })
        var frames: [String: SketchFrame] = [:]
        #expect(
            waitUntil {
                frames = connections.pull()
                return !frames.isEmpty
            })
        #expect(frames["a"] != nil && frames["a"] === frames["b"])
        #expect(sketch.connects == 1)

        connections.connect(["a": entry])
        #expect(value(connections, "a", sketch, 8) == 8)
        #expect(sketch.connects == 1)
        connections.connect([:])
        #expect(
            waitUntil {
                sketch.serve()
                return !sketch.isConnected
            }, "使わなくなった接続が残っている")
    }

    @Test("答えなくなって止まった接続は、見回りのたびに確かめて作り直す")
    func stopped_connection_is_remade() throws {
        let connections = SketchConnections(
            directory: directory, timing: .init(answer: 0.02, resend: 0.01), retryInterval: 0.05)
        let sketch = try FakeSketch(in: directory)
        sketch.answer = .silent
        let entry = try entry(sketch)
        connections.connect(["a": entry])
        #expect(
            waitUntil {
                sketch.serve()
                return connections.states["a"] == .stopped(.noAnswer)
            })
        sketch.answer = .normal
        #expect(
            waitUntil {
                connections.connect(["a": entry])
                sketch.serve()
                return connections.states["a"] == .connected
            })
    }
}
