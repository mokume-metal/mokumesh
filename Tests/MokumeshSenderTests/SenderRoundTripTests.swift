// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import IOSurface
import MokumeHost
import MokumeshLink
import Testing
import mokume

@testable import MokumeshSender

/// 送り手の部品が、mokume の出口の絵をそのまま受け手へ渡すことを見る。
///
/// 受け手のアプリを立ち上げずに済ませるため、同じプロセスの中に受け手を立てる。
@Suite(
    "mokume からの送り出し",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする"),
    .serialized
)
struct SenderRoundTripTests {

    /// 一面を 1 色で塗り、円を 1 つ描くスケッチ。**受けた絵と突き合わせる相手**になる。
    final class FlatSketch: Sketch {
        static var settings: SketchSettings {
            SketchSettings(width: 64, height: 48, title: "mokumesh round trip")
        }
        var plugins: [any Plugin] { Self.declared }
        nonisolated(unsafe) static var declared: [any Plugin] = []

        func draw() {
            background(.display(red: 0.2, green: 0.6, blue: 0.9))
            fill(.display(red: 1, green: 0.3, blue: 0.1))
            circle(width / 2, height / 2, 20)
        }
    }

    /// 受け手に 1 枚届くまでフレームを進める。**回数ではなく、届いたことで待つ**
    /// (出口へ絵が渡るのは描いてから 1〜2 フレーム後で、その数は mokume の都合で動く)。
    private func advanceUntilArrived(
        _ runtime: HeadlessRun, _ receiver: LinkReceiver, upTo limit: Int = 120
    ) throws -> LinkFrame? {
        for _ in 0..<limit {
            try runtime.advance()
            // 送り手は blit の完了の知らせで送る。GPU が終わるのを少し待つ
            let deadline = Date().addingTimeInterval(0.05)
            while Date() < deadline {
                if let frame = receiver.latest() { return frame }
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        return nil
    }

    private func bytes(of surface: IOSurfaceRef) -> [UInt8] {
        IOSurfaceLock(surface, .readOnly, nil)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        let rowBytes = IOSurfaceGetBytesPerRow(surface)
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        var result: [UInt8] = []
        result.reserveCapacity(width * height * 4)
        for row in 0..<height {
            result.append(contentsOf: UnsafeBufferPointer(start: base + row * rowBytes, count: width * 4))
        }
        return result
    }

    @Test("受け手に届いた絵が、組み込みの出口が出す絵と一致する")
    func received_frame_matches_builtin_outlet() throws {
        let channel = "test-\(UUID().uuidString)"
        let receiver = try LinkReceiver(channel: channel)
        defer { receiver.close() }
        FlatSketch.declared = [MokumeshPlugin(sending: "main", channel: channel)]
        defer { FlatSketch.declared = [] }

        // 抜けるときに差込口を閉じる
        let (frame, expected) = try HeadlessRun.with(FlatSketch()) { runtime in
            let frame = try #require(try advanceUntilArrived(runtime, receiver), "120 フレーム進めても届かない")
            return (frame, try runtime.displayImage())
        }
        defer { frame.release() }

        #expect(frame.width == expected.width)
        #expect(frame.height == expected.height)
        #expect(frame.format == .rgba8DisplayP3)
        let arrived = bytes(of: frame.surface)
        let differing = zip(arrived, expected.bytes).filter { $0 != $1 }.count
        // バイト列そのものを #expect に渡さない (食い違うと数万個の数字が流れる)
        #expect(
            arrived.count == expected.bytes.count && differing == 0,
            "受けた絵が組み込みの出口の絵と違う: \(differing) バイトが不一致")
    }

    /// 全面をフレームごとに白と黒で塗り替えるスケッチ。別のフレームの画素が混じれば必ず見分けが付く。
    final class FlickerSketch: Sketch {
        static var settings: SketchSettings {
            SketchSettings(width: 1920, height: 1080, title: "mokumesh flicker")
        }
        var plugins: [any Plugin] { Self.declared }
        nonisolated(unsafe) static var declared: [any Plugin] = []

        func draw() {
            let level: Float = frameCount % 2 == 0 ? 1 : 0
            background(.display(red: level, green: level, blue: level))
        }
    }

    /// 間引いて拾った画素のうち、期待する明るさでないものの数。
    private func strayPixels(in surface: IOSurfaceRef, expecting level: UInt8) -> Int {
        IOSurfaceLock(surface, .readOnly, nil)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let rowBytes = IOSurfaceGetBytesPerRow(surface)
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        var stray = 0
        for y in stride(from: 0, to: IOSurfaceGetHeight(surface), by: 8) {
            for x in stride(from: 0, to: IOSurfaceGetWidth(surface), by: 8)
            where base[y * rowBytes + x * 4] != level {
                stray += 1
            }
        }
        return stray
    }

    @Test("動く絵を送っても、届いた 1 枚に別のフレームの画素が混じらない (#35)")
    func moving_picture_is_not_mixed_with_next_frame() throws {
        let channel = "test-\(UUID().uuidString)"
        let receiver = try LinkReceiver(channel: channel)
        defer { receiver.close() }
        FlickerSketch.declared = [MokumeshPlugin(sending: "main", channel: channel)]
        defer { FlickerSketch.declared = [] }

        var checked = 0
        var mixed: [Int] = []
        try HeadlessRun.with(FlickerSketch()) { runtime in
            for _ in 0..<120 {
                guard let frame = try advanceUntilArrived(runtime, receiver) else { break }
                let stray = strayPixels(in: frame.surface, expecting: frame.frame % 2 == 0 ? 255 : 0)
                if stray > 0 { mixed.append(frame.frame) }
                checked += 1
                frame.release()
            }
        }
        #expect(checked == 120, "120 枚のうち \(checked) 枚しか届いていない")
        #expect(mixed.isEmpty, "\(checked) 枚のうち \(mixed.count) 枚に別のフレームの画素が混じった: \(mixed)")
    }

    @Test("長く回しても、発行口と面の texture を作り直さず、番号が順に進む")
    func long_run_reuses_resources() throws {
        let channel = "test-\(UUID().uuidString)"
        let receiver = try LinkReceiver(channel: channel)
        defer { receiver.close() }
        let plugin = MokumeshPlugin(sending: "main", channel: channel)
        FlatSketch.declared = [plugin]
        defer { FlatSketch.declared = [] }

        let runtime = try HeadlessRun(FlatSketch())
        var numbers: [Int] = []
        for _ in 0..<300 {
            try runtime.advance()
            if let frame = receiver.latest() {
                numbers.append(frame.frame)
                frame.release()
            }
        }
        // 最後の知らせを待つ
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline, receiver.counters.framesArrived < 250 {
            Thread.sleep(forTimeInterval: 0.005)
        }

        let outlet = try #require(plugin.outlet)
        #expect(outlet.queuesMade == 1, "フレームごとに発行口を作り直している")
        // 使う面の枚数は、返るのが間に合うかで 1〜3 枚と動く。包むのは面ごとに 1 回まで
        #expect(
            (1...LinkReceiver.surfaceCount).contains(outlet.texturesMade),
            "面を包み直している: \(outlet.texturesMade) 回")
        #expect(outlet.failure == nil, "転んだ: \(outlet.failure ?? "")")
        #expect(numbers == numbers.sorted(), "番号が逆に進んだ")
        #expect(Set(numbers).count == numbers.count, "同じ番号を 2 度受けた")
        #expect(numbers.count > 200, "300 フレームのうち \(numbers.count) 枚しか受けていない")
    }

    @Test("送り手を動かしたまま受け手を立て直しても、届いた絵が組み込みの出口の絵と一致する (#55)")
    func frame_matches_after_receiver_restarts() throws {
        let channel = "test-\(UUID().uuidString)"
        FlatSketch.declared = [MokumeshPlugin(sending: "main", channel: channel)]
        defer { FlatSketch.declared = [] }

        try HeadlessRun.with(FlatSketch()) { runtime in
            for launch in 1...3 {
                let receiver = try LinkReceiver(channel: channel)
                defer { receiver.close() }
                let frame = try #require(
                    try advanceUntilArrived(runtime, receiver), "\(launch) 回目の受け手に届かない")
                defer { frame.release() }
                let expected = try runtime.displayImage()
                let arrived = bytes(of: frame.surface)
                let differing = zip(arrived, expected.bytes).filter { $0 != $1 }.count
                #expect(
                    arrived.count == expected.bytes.count && differing == 0,
                    "\(launch) 回目の受け手に届いた絵が違う: \(differing) バイトが不一致")
            }
        }
    }
}
