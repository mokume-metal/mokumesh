// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import IOSurface
import MokumeshLinkC

@testable import MokumeshLink

/// mokume の約束 (`Schemas/frame-listing.schema.json`・`Schemas/frame-link.md`) のとおりに名乗り、絵を渡す
/// 最小の送り手。mokume には依存しない。
///
/// 通の並びは、受け手の C の層を通さずに、約束の文書からバイトの位置で読み書きする。受け手と同じ書き間違いを
/// して検査が通るのを避けるためである。
///
/// 通を捌くのは `serve` を呼んだときだけで、検査がどの順で何が起きるかを決められる。
final class FakeSketch {
    enum Answer {
        case normal
        /// connect を読み捨てる (答えが落ちたのと同じ)。
        case silent
    }

    let serviceName: String
    let directory: URL
    private let sketch: String
    private let identity: String
    private(set) var size: SketchEntry.Size
    private var port = mach_port_t(MACH_PORT_NULL)

    /// 繋いでいる受け手。
    private struct Receiver {
        var port: mach_port_t
        var id: UInt32
        var surfaces: [IOSurfaceRef]
        /// 書いてよい面。
        var free: [Int]
        var writes: Int64 = 0
    }
    private var receiver: Receiver?
    private var nextID: UInt32 = 1

    var answer = Answer.normal
    var colorSpace = "kCGColorSpaceExtendedLinearDisplayP3"
    /// 読んだ connect の数。
    private(set) var connects = 0
    /// 最後の connect に載っていた受け手の名前。
    private(set) var receiverName: String?
    /// 空いているのに返ってきた・番号の違う release の数。
    private(set) var strayReleases = 0
    private(set) var disconnects = 0
    private(set) var frameCount: Int64 = 0

    var isConnected: Bool { receiver != nil }

    /// - Parameter extra: 目録の項目に足す・差し替える欄。`NSNull` を渡すと欄ごと除く。
    init(
        _ sketch: String = "Bricks", identity: String = "/works/Bricks", size: SketchEntry.Size = .init(width: 8, height: 4),
        in directory: URL, extra: [String: Any] = [:]
    ) throws {
        self.sketch = sketch
        self.identity = identity
        self.size = size
        self.directory = directory
        serviceName = "org.mokume.frames.\(getpid()).\(String(UInt64.random(in: 0...UInt64.max), radix: 16)).main"
        guard mokumesh_check_in(serviceName, &port) == KERN_SUCCESS else {
            throw LinkError.checkInFailed(channel: serviceName, code: 0)
        }
        try list(extra: extra)
    }

    deinit { stop() }

    private func list(extra: [String: Any] = [:]) throws {
        var entry: [String: Any] = [
            "schemaVersion": 1, "sketch": sketch, "window": "main", "identity": identity, "title": "mokume",
            "pid": Int(getpid()), "startedAt": 1_000_000, "serviceName": serviceName, "width": size.width,
            "height": size.height,
        ]
        for (key, value) in extra { entry[key] = value is NSNull ? nil : value }
        try JSONSerialization.data(withJSONObject: entry).write(to: file, options: .atomic)
    }

    private var file: URL { directory.appendingPathComponent("\(serviceName).json") }

    /// 終わる。目録の項目を消し、受け口を壊す。
    func stop() {
        try? FileManager.default.removeItem(at: file)
        crash()
    }

    /// 目録の項目を残したまま居なくなる。
    func crash() {
        guard port != mach_port_t(MACH_PORT_NULL) else { return }
        mokumesh_destroy_receive(port)
        port = mach_port_t(MACH_PORT_NULL)
        dropReceiver()
    }

    private func dropReceiver() {
        if let receiver { mokumesh_release_send(receiver.port) }
        receiver = nil
    }

    /// 描く大きさを変える。
    ///
    /// - Parameter tells: 繋いでいる受け手に知らせるか。知らせなければ、目録だけを書き換える。
    func resize(_ size: SketchEntry.Size, tells: Bool = true) throws {
        self.size = size
        try list()
        guard tells, let receiver else { return }
        self.receiver?.surfaces = []
        self.receiver?.free = []
        send(6, to: receiver.port, SketchData(UInt32(size.width), UInt32(size.height)))
    }

    // MARK: - 描く

    /// 1 枚描く。空いている面が無ければ `false` (約束のとおり、待たずに飛ばす)。
    @discardableResult
    func draw(_ value: Float16) -> Bool {
        serve()
        frameCount += 1
        guard var receiver, !receiver.free.isEmpty else { return false }
        let index = receiver.free.removeFirst()
        receiver.writes += 1
        self.receiver = receiver
        let surface = receiver.surfaces[index]
        Self.fill(surface, with: value)
        let time = mach_absolute_time()
        IOSurfaceSetValue(surface, "mokume.frameCount" as CFString, frameCount as CFNumber)
        IOSurfaceSetValue(surface, "mokume.frame" as CFString, receiver.writes as CFNumber)
        IOSurfaceSetValue(surface, "mokume.hostTime" as CFString, time as CFNumber)
        IOSurfaceSetValue(surface, "mokume.colorSpace" as CFString, colorSpace as CFString)
        IOSurfaceSetValue(surface, "mokume.alpha" as CFString, "premultiplied" as CFString)
        var data = SketchData(receiver.id, UInt32(index))
        data.append(frameCount)
        data.append(receiver.writes)
        data.append(time)
        send(4, to: receiver.port, data)
        return true
    }

    private static func fill(_ surface: IOSurfaceRef, with value: Float16) {
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        let base = IOSurfaceGetBaseAddress(surface)
        for row in 0..<IOSurfaceGetHeight(surface) {
            let pixels = (base + row * IOSurfaceGetBytesPerRow(surface)).assumingMemoryBound(to: Float16.self)
            for component in 0..<IOSurfaceGetWidth(surface) * 4 { pixels[component] = value }
        }
    }

    // MARK: - 通

    /// 溜まっている通を捌く。
    func serve() {
        guard port != mach_port_t(MACH_PORT_NULL) else { return }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 8)
        defer { buffer.deallocate() }
        let header = buffer.assumingMemoryBound(to: mach_msg_header_t.self)
        while mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, 4096, port, 0, mach_port_t(MACH_PORT_NULL))
            == KERN_SUCCESS
        {
            read(buffer, length: Int(header.pointee.msgh_size), kind: header.pointee.msgh_id)
        }
    }

    /// 約束の並び: 24 バイトの頭の後に、connect だけは記述子の数 (4 バイト) と 12 バイトずつの記述子、その後に数。
    private func read(_ buffer: UnsafeMutableRawPointer, length: Int, kind: Int32) {
        func number(at offset: Int) -> UInt32 { buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        switch kind {
        case 1:
            let count = Int(number(at: 24))
            let ports = (0..<count).map { number(at: 28 + $0 * 12) }
            let data = 28 + count * 12
            guard length >= data + 8 else { return }
            let nameLength = Int(number(at: data + 4))
            receiverName = String(
                decoding: UnsafeRawBufferPointer(start: buffer + data + 8, count: nameLength), as: UTF8.self)
            connect(version: number(at: data), reply: ports[0], surfaces: Array(ports.dropFirst()))
        case 5:
            guard let receiver, number(at: 24) == receiver.id, Int(number(at: 28)) < receiver.surfaces.count,
                !receiver.free.contains(Int(number(at: 28)))
            else {
                strayReleases += 1
                return
            }
            self.receiver?.free.append(Int(number(at: 28)))
        case 7:
            disconnects += 1
            if number(at: 24) == receiver?.id { dropReceiver() }
        default:
            break
        }
    }

    private func connect(version: UInt32, reply: mach_port_t, surfaces ports: [mach_port_t]) {
        connects += 1
        let surfaces = ports.compactMap { IOSurfaceLookupFromMachPort($0) }
        for port in ports { mokumesh_release_send(port) }
        guard answer == .normal else { return mokumesh_release_send(reply) }
        func refuse(_ reason: UInt32) {
            send(3, to: reply, SketchData(reason))
            mokumesh_release_send(reply)
        }
        guard version == 1 else { return refuse(1) }
        guard (2...8).contains(surfaces.count) else { return refuse(2) }
        guard surfaces.allSatisfy({ IOSurfaceGetPixelFormat($0) == 0x5247_6841 }) else { return refuse(3) }
        guard surfaces.allSatisfy({ IOSurfaceGetWidth($0) == size.width && IOSurfaceGetHeight($0) == size.height })
        else { return refuse(4) }
        // 同じ受け口からの繋ぎ直しなら、番号を保つ
        let id = receiver?.port == reply ? receiver!.id : nextID
        if id == nextID { nextID += 1 }
        dropReceiver()
        receiver = Receiver(port: reply, id: id, surfaces: surfaces, free: Array(surfaces.indices))
        send(2, to: reply, SketchData(id, UInt32(size.width), UInt32(size.height)))
    }

    /// 24 バイトの頭と数だけの通を、待たずに送る。
    private func send(_ kind: Int32, to port: mach_port_t, _ data: SketchData) {
        let length = 24 + data.bytes.count
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 8)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: length)
        (buffer + 24).copyMemory(from: data.bytes, byteCount: data.bytes.count)
        let header = buffer.assumingMemoryBound(to: mach_msg_header_t.self)
        header.pointee.msgh_bits = UInt32(MACH_MSG_TYPE_COPY_SEND)
        header.pointee.msgh_size = mach_msg_size_t(length)
        header.pointee.msgh_remote_port = port
        header.pointee.msgh_id = kind
        _ = mach_msg(header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, mach_msg_size_t(length), 0, mach_port_t(MACH_PORT_NULL), 0, mach_port_t(MACH_PORT_NULL))
    }
}
