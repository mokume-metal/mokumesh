// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import IOSurface
import MokumeshLinkC

/// 作品から届いた 1 枚。持っている間、作品はこの面に次の絵を書かない。手放すと返る。
///
/// GPU で読むなら、その投入が終わるまで持つ。
public final class SketchFrame: Sendable {
    /// 絵が載っている面。半精度の RGBA・線形の Extended Linear Display P3・乗算済みで、1 行目が上端。
    // IOSurface はスレッドをまたいで渡してよい (中身の読み書きは受け渡しの約束が順序を決める)
    nonisolated(unsafe) public let surface: IOSurfaceRef
    public let size: SketchEntry.Size
    /// 面の組の番号。作り直すたびに変わり、接続が違っても重ならない。
    public let surfaceSet: UInt64
    /// 組の中の、面の番号。
    public let index: Int
    /// 作品のフレーム番号。
    public let frame: Int
    /// 作品が描いた瞬間の host time。
    public let drawnHostTime: UInt64
    /// 受け手がこの通を受けた瞬間の host time。
    public let arrivedHostTime: UInt64
    private let giveBack: @Sendable () -> Void

    fileprivate init(
        surface: IOSurfaceRef, size: SketchEntry.Size, surfaceSet: UInt64, arrival: SketchLine.Arrival,
        giveBack: @escaping @Sendable () -> Void
    ) {
        self.surface = surface
        self.size = size
        self.surfaceSet = surfaceSet
        index = Int(arrival.index)
        frame = arrival.frame
        drawnHostTime = arrival.drawnHostTime
        arrivedHostTime = arrival.arrivedHostTime
        self.giveBack = giveBack
    }

    deinit { giveBack() }
}

/// 走っている mokume の作品 1 つへ繋ぎ、絵を受ける (mokume の `Schemas/frame-link.md`)。
///
/// 受け口・面・答えの期限・受けるスレッドを作品ごとに持つので、1 つの作品が止まっても固まっても、ほかの
/// 作品には影響しない (ADR-0004 決定 2)。止まった受け手は繋ぎ直さない。繋ぎ直すのは `SketchConnections`。
public final class SketchReceiver: Sendable {
    /// 面の枚数。作品が書いている 1 枚・届いて待っている 1 枚・映している 1 枚と、GPU が読み終えるのを
    /// 待っている前の 1 枚。
    public static let surfaceCount = 4

    public enum State: Equatable, Sendable {
        /// 作品の答えを待っている (大きさが変わって面を渡し直している間も)。
        case connecting
        case connected
        case stopped(Stop)
    }

    /// 受けるのをやめた訳。
    public enum Stop: Error, Equatable, Sendable {
        /// 作品が終わった。
        case gone
        /// 作品が答えない。
        case noAnswer
        /// 作品が断った。
        case refused(SketchRefusal)
        /// 色空間か不透明度の扱いが、知っているものと違う。
        case unsupportedPicture
        /// 面か受け口を用意できない。
        case noResources
        /// こちらから閉じた。
        case closed
    }

    /// 数えたもの。検査と計測のためにある。
    public struct Counters: Sendable, Equatable {
        public var framesArrived = 0
        /// 取られる前に次の 1 枚に追い越された数。
        public var framesSuperseded = 0
        /// 送った connect の数。
        public var connects = 0
    }

    /// 答えの待ち方。
    struct Timing: Sendable {
        /// 最初の期限 (秒)。続けて過ぎるたびに倍にし、3 度目で諦める。
        var answer = 1.0
        /// 送れなかった connect を送り直す間 (秒)。
        var resend = 0.05
    }

    private let line: SketchLine

    /// 作品へ繋ぎ始める。答えは待たない。
    ///
    /// - Parameters:
    ///   - size: 作る面の大きさ (目録の大きさ)。
    ///   - name: 作品の側に見せる、受け手の名前。
    ///   - directory: 目録の置き場。大きさで断られたときに読み直す。
    public convenience init(
        serviceName: String, size: SketchEntry.Size, name: String = "mokumesh",
        directory: URL = SketchListing.defaultDirectory
    ) {
        self.init(serviceName: serviceName, size: size, name: name, directory: directory, timing: Timing())
    }

    init(serviceName: String, size: SketchEntry.Size, name: String, directory: URL, timing: Timing) {
        line = SketchLine(serviceName: serviceName, size: size, name: name, directory: directory, timing: timing)
        let thread = Thread { [line] in line.run() }
        thread.name = "mokumesh.sketch.receive"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit { close() }

    /// 受けるのをやめる。作品は、この受け手のために書くのをやめる。
    public func close() { line.close() }

    public var state: State { line.shared.withLock { $0.state } }
    public var counters: Counters { line.shared.withLock { $0.counters } }

    /// まだ取っていない最新の 1 枚を取る。新しい 1 枚が無ければ `nil`。
    public func latest() -> SketchFrame? { line.latest() }
}

/// 作品が断った理由 (約束の番号)。
public enum SketchRefusal: Equatable, Sendable {
    case version, surfaceCount, surfaceFormat, surfaceSize, receiverLimit, malformed
    case unknown(UInt32)

    init(code: UInt32) {
        let known: [Self] = [.version, .surfaceCount, .surfaceFormat, .surfaceSize, .receiverLimit, .malformed]
        self = (1...6).contains(code) ? known[Int(code) - 1] : .unknown(code)
    }
}

// MARK: - 通

/// 約束の `msgh_id` と、面の条件。
enum SketchProtocol {
    static let version: UInt32 = 1
    static let connect: Int32 = 1
    static let accepted: Int32 = 2
    static let refused: Int32 = 3
    static let frame: Int32 = 4
    static let release: Int32 = 5
    static let resized: Int32 = 6
    static let disconnect: Int32 = 7
    /// 自分の受け口へ送る、待ちを解くための 1 通。約束には無い番号。
    static let wake: Int32 = 0
    /// `'RGhA'`
    static let pixelFormat: OSType = 0x5247_6841
    static let bytesPerPixel = 8
    /// 受け手の名前の上限 (UTF-8 のバイト数)。
    static let nameLimit = 128
    static let colorSpace = "kCGColorSpaceExtendedLinearDisplayP3"
    static let alpha = "premultiplied"
}

/// little-endian の数の並び。
struct SketchData {
    private(set) var bytes: [UInt8] = []

    init(_ numbers: UInt32...) { for number in numbers { append(number) } }

    mutating func append(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.littleEndian) { bytes += $0 }
    }

    /// 長さと UTF-8 の並び。
    mutating func append(_ text: String) {
        append(UInt32(text.utf8.count))
        bytes += text.utf8
    }
}

/// 受けた 1 通の中身を、先頭から読む。
struct SketchDataReader {
    let bytes: [UInt8]
    private var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func next<Number: FixedWidthInteger>(_ type: Number.Type = Number.self) -> Number? {
        let size = MemoryLayout<Number>.size
        guard offset + size <= bytes.count else { return nil }
        defer { offset += size }
        return bytes.withUnsafeBytes {
            Number(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Number.self))
        }
    }
}

// MARK: - 受けるスレッド

/// 作品 1 つとの繋がり。`run` は専用のスレッドで回り、`shared` の外の変数にはそのスレッドだけが触る。
private final class SketchLine: @unchecked Sendable {
    /// 届いてまだ取られていない 1 枚。
    struct Arrival {
        var index: UInt32
        var frame: Int
        var drawnHostTime: UInt64
        var arrivedHostTime: UInt64
    }

    struct SurfaceSet {
        let id: UInt64
        let size: SketchEntry.Size
        let surfaces: [IOSurfaceRef]
    }

    struct Shared {
        var state = SketchReceiver.State.connecting
        var counters = SketchReceiver.Counters()
        var closed = false
        /// 受け口。`close` が待ちを解くのに使う。
        var port = mach_port_t(MACH_PORT_NULL)
        /// 作品が受け入れた面の組。これ以外の組の面は、作品がもう持っていないので返さない。
        var current: SurfaceSet?
        var receiverID: UInt32 = 0
        var pending: Arrival?
        /// 返そうとして送れなかった面。
        var unsent: [UInt32] = []
    }

    let shared = Locked(Shared())
    private let serviceName: String
    private let name: String
    private let directory: URL
    private let timing: SketchReceiver.Timing

    /// 作品の受け口。`run` の始めに引き、終わりに手放す。その間だけ `shared.current` がある。
    private var service = mach_port_t(MACH_PORT_NULL)
    private var port = mach_port_t(MACH_PORT_NULL)
    private var size: SketchEntry.Size
    /// connect に載せた、まだ受け入れられていない面の組。
    private var offered: SurfaceSet?
    /// 答えを見切る時刻。答えを待っていなければ `nil`。1 つの受け口から、答えを待つ connect は 1 通だけ。
    private var deadline: DispatchTime?
    /// 送れなかった connect を送り直す時刻。
    private var resendAt: DispatchTime?
    /// 続けて見切った回数。
    private var missedAnswers = 0
    /// 続けて大きさで断られた回数。
    private var sizeRefusals = 0
    /// 答えを待つ間に大きさが変わった。答えが来たら繋ぎ直す。
    private var owesConnect = false

    init(
        serviceName: String, size: SketchEntry.Size, name: String, directory: URL, timing: SketchReceiver.Timing
    ) {
        self.serviceName = serviceName
        self.size = size
        self.name = name.utf8.count <= SketchProtocol.nameLimit ? name : ""
        self.directory = directory
        self.timing = timing
    }

    func run() {
        do throws(SketchReceiver.Stop) {
            guard mokumesh_look_up(serviceName, &service) == KERN_SUCCESS else { throw .gone }
            try openPort()
            try connect()
            while true {
                try checkTime()
                if let message = receive(until: [deadline, resendAt].compactMap { $0 }.min()) {
                    try handle(message)
                }
                if shared.withLock({ $0.closed }) { throw .closed }
            }
        } catch {
            finish(error)
        }
    }

    private func finish(_ stop: SketchReceiver.Stop) {
        let receiverID = shared.withLock { shared -> UInt32 in
            shared.state = .stopped(stop)
            shared.port = mach_port_t(MACH_PORT_NULL)
            shared.current = nil
            shared.pending = nil
            shared.unsent = []
            return shared.receiverID
        }
        offered = nil
        if stop != .gone, receiverID != 0 { _ = send(SketchProtocol.disconnect, SketchData(receiverID)) }
        // 受け口が消えると、作品は dead-name で知り、渡した面を手放す
        mokumesh_destroy_receive(port)
        mokumesh_release_send(service)
    }

    func close() {
        shared.withLock { shared in
            guard !shared.closed else { return }
            shared.closed = true
            guard shared.port != mach_port_t(MACH_PORT_NULL) else { return }
            _ = mokumesh_sketch_send(shared.port, SketchProtocol.wake, nil, 0, nil, nil, 0)
        }
    }

    // MARK: 受け口

    /// 受け口を作り、作品が終わったら知らせてもらう。
    private func openPort() throws(SketchReceiver.Stop) {
        guard mokumesh_allocate_port(&port) == KERN_SUCCESS else { throw .noResources }
        _ = mokumesh_enlarge_queue(port)
        // 断られるのは、作品の受け口がもう死んでいるとき
        guard mokumesh_request_dead_name(service, port) == KERN_SUCCESS else { throw .gone }
        let closed = shared.withLock { shared in
            shared.port = port
            return shared.closed
        }
        if closed { throw .closed }
    }

    /// 答えを見切ったので、受け口を替える。見切った答えが後から来ても、次の connect の答えと取り違えない。
    private func replacePort() throws(SketchReceiver.Stop) {
        try readEmpty()
        shared.withLock {
            $0.port = mach_port_t(MACH_PORT_NULL)
            $0.receiverID = 0
        }
        mokumesh_destroy_receive(port)
        port = mach_port_t(MACH_PORT_NULL)
        try openPort()
    }

    private enum Message {
        case gone(mach_port_t)
        case accepted(id: UInt32)
        case refused(SketchRefusal)
        case frame(id: UInt32, Arrival)
        case resized(SketchEntry.Size)
        case other
    }

    /// 1 通を受ける。`time` までに来なければ `nil`。省けば届くまで待つ。
    private func receive(until time: DispatchTime?) -> Message? {
        var kind: Int32 = 0
        var length: UInt32 = 0
        var deadName = mach_port_t(MACH_PORT_NULL)
        var bytes = [UInt8](repeating: 0, count: Int(MOKUMESH_SKETCH_DATA_LENGTH))
        // 切り上げる。切り捨てると、時刻の直前を待ち時間 0 で回り続ける
        let now = DispatchTime.now().uptimeNanoseconds
        let wait = time.map { $0.uptimeNanoseconds > now ? ($0.uptimeNanoseconds - now + 999_999) / 1_000_000 : 0 }
        let result = mokumesh_sketch_receive(
            port, &kind, &bytes, &length, &deadName, wait == nil ? 1 : 0, UInt32(clamping: wait ?? 0))
        if result == MACH_RCV_TIMED_OUT { return nil }
        guard result == KERN_SUCCESS else { return .other }
        if deadName != mach_port_t(MACH_PORT_NULL) { return .gone(deadName) }
        var reader = SketchDataReader(Array(bytes.prefix(Int(length))))
        switch kind {
        case SketchProtocol.accepted:
            return reader.next(UInt32.self).map { .accepted(id: $0) } ?? .other
        case SketchProtocol.refused:
            return reader.next(UInt32.self).map { .refused(SketchRefusal(code: $0)) } ?? .other
        case SketchProtocol.frame:
            guard let id = reader.next(UInt32.self), let index = reader.next(UInt32.self),
                let frame = reader.next(Int64.self), reader.next(Int64.self) != nil,
                let drawn = reader.next(UInt64.self)
            else { return .other }
            return .frame(
                id: id,
                Arrival(index: index, frame: Int(frame), drawnHostTime: drawn, arrivedHostTime: HostTime.now()))
        case SketchProtocol.resized:
            guard let width = reader.next(UInt32.self), let height = reader.next(UInt32.self), width > 0, height > 0
            else { return .other }
            return .resized(.init(width: Int(width), height: Int(height)))
        default:
            return .other
        }
    }

    /// 受け口を読み切る。溜まったままだと、作品の答えが入らずに落ちる。終わった知らせと大きさの変更だけを
    /// 捌き、ほかは捨てる (繋ぎ直す前の面についての通なので、返すものも無い)。
    private func readEmpty() throws(SketchReceiver.Stop) {
        while let message = receive(until: .now()) {
            switch message {
            case .gone(let name):
                mokumesh_release_send(name)
                throw .gone
            case .resized(let size): self.size = size
            case .accepted, .refused, .frame, .other: break
            }
            if shared.withLock({ $0.closed }) { throw .closed }
        }
    }

    // MARK: 繋ぐ

    /// いまの大きさの面を作って繋ぐ。前の組の面は、作品がもう書かないか、受け入れたときに手放す。
    private func connect() throws(SketchReceiver.Stop) {
        try readEmpty()
        owesConnect = false
        shared.withLock { shared in
            shared.state = .connecting
            shared.current = nil
            shared.pending = nil
            shared.unsent = []
        }
        let surfaces = (0..<SketchReceiver.surfaceCount).compactMap { _ in Self.makeSurface(size) }
        guard surfaces.count == SketchReceiver.surfaceCount else { throw .noResources }
        offered = SurfaceSet(id: Self.nextSetID(), size: size, surfaces: surfaces)
        deadline = nil
        try sendConnect()
    }

    private func sendConnect() throws(SketchReceiver.Stop) {
        guard let offered else { return }
        var data = SketchData(SketchProtocol.version)
        data.append(name)
        let ports = [port] + offered.surfaces.map { IOSurfaceCreateMachPort($0) }
        let dispositions =
            [mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)]
            + offered.surfaces.map { _ in mach_msg_type_name_t(MACH_MSG_TYPE_MOVE_SEND) }
        switch mokumesh_sketch_send(
            service, SketchProtocol.connect, data.bytes, UInt32(data.bytes.count), ports, dispositions,
            UInt32(ports.count))
        {
        case KERN_SUCCESS:
            resendAt = nil
            deadline = .now() + answerWait
            shared.withLock { $0.counters.connects += 1 }
        case MACH_SEND_TIMED_OUT:
            // 作品の待ち行列が埋まっている。答えは来ないので、少し置いて送り直す
            resendAt = .now() + timing.resend
            if deadline == nil { deadline = .now() + answerWait }
        default:
            throw .gone
        }
    }

    private var answerWait: Double { timing.answer * Double(1 << missedAnswers) }

    private func checkTime() throws(SketchReceiver.Stop) {
        if let resendAt, resendAt <= .now() { try sendConnect() }
        guard let due = deadline, due <= .now() else { return }
        missedAnswers += 1
        guard missedAnswers < 3 else { throw .noAnswer }
        guard resendAt == nil else {
            // まだ送れていないので、答えを取り違える心配は無い。期限だけを延ばして送り直しを続ける
            deadline = .now() + answerWait
            return
        }
        try replacePort()
        try connect()
    }

    // MARK: 捌く

    private func handle(_ message: Message) throws(SketchReceiver.Stop) {
        switch message {
        case .gone(let name):
            // 知らせが持ってきた参照
            mokumesh_release_send(name)
            throw .gone
        case .accepted(let id):
            guard deadline != nil, resendAt == nil, let offered else { return }
            deadline = nil
            missedAnswers = 0
            sizeRefusals = 0
            shared.withLock { $0.receiverID = id }
            if owesConnect { return try connect() }
            self.offered = nil
            shared.withLock { shared in
                shared.state = .connected
                shared.current = offered
            }
        case .refused(let reason):
            guard deadline != nil, resendAt == nil else { return }
            deadline = nil
            missedAnswers = 0
            if owesConnect { return try connect() }
            // 断る前に、作品は目録の大きさを書き換えている
            sizeRefusals += 1
            guard reason == .surfaceSize, sizeRefusals <= 5,
                let listed = SketchListing.entry(serviceName, in: directory)?.size, listed != size
            else { throw .refused(reason) }
            size = listed
            try connect()
        case .resized(let size):
            self.size = size
            if deadline != nil { owesConnect = true } else { try connect() }
        case .frame(let id, let arrival):
            try take(arrival, from: id)
        case .other:
            break
        }
    }

    private func take(_ arrival: Arrival, from id: UInt32) throws(SketchReceiver.Stop) {
        let isReadable = shared.withLock { shared -> Bool in
            // 答えを待つ間の 1 枚は前の組の面についてのもので、`current` が無いのでここで落ちる
            guard let current = shared.current, id == shared.receiverID, Int(arrival.index) < current.surfaces.count
            else { return true }
            guard Self.isReadable(current.surfaces[Int(arrival.index)]) else { return false }
            shared.counters.framesArrived += 1
            if let previous = shared.pending {
                shared.counters.framesSuperseded += 1
                shared.unsent.append(previous.index)
            }
            shared.pending = arrival
            giveBackUnsent(&shared)
            return true
        }
        guard isReadable else { throw .unsupportedPicture }
    }

    /// 色空間と不透明度の扱いが、知っているものか。
    private static func isReadable(_ surface: IOSurfaceRef) -> Bool {
        IOSurfaceCopyValue(surface, "mokume.colorSpace" as CFString) as? String == SketchProtocol.colorSpace
            && IOSurfaceCopyValue(surface, "mokume.alpha" as CFString) as? String == SketchProtocol.alpha
    }

    // MARK: 渡す・返す (どのスレッドからでも)

    func latest() -> SketchFrame? {
        shared.withLock { shared in
            giveBackUnsent(&shared)
            guard let current = shared.current, let arrival = shared.pending else { return nil }
            shared.pending = nil
            let set = current.id, index = arrival.index
            return SketchFrame(
                surface: current.surfaces[Int(index)], size: current.size, surfaceSet: set, arrival: arrival
            ) { [weak self] in self?.giveBack(index, of: set) }
        }
    }

    private func giveBack(_ index: UInt32, of set: UInt64) {
        shared.withLock { shared in
            guard shared.current?.id == set else { return }
            shared.unsent.append(index)
            giveBackUnsent(&shared)
        }
    }

    /// 返していない面を返す。送れなければ残し、次の機会に送る (返さないと、作品はその面へ 2 度と書かない)。
    private func giveBackUnsent(_ shared: inout Shared) {
        while let index = shared.unsent.first {
            guard send(SketchProtocol.release, SketchData(shared.receiverID, index)) != MACH_SEND_TIMED_OUT
            else { return }
            shared.unsent.removeFirst()
        }
    }

    private func send(_ kind: Int32, _ data: SketchData) -> kern_return_t {
        mokumesh_sketch_send(service, kind, data.bytes, UInt32(data.bytes.count), nil, nil, 0)
    }

    // MARK: 面

    private static let setIDs = Locked<UInt64>(0)

    private static func nextSetID() -> UInt64 {
        setIDs.withLock { id in
            id += 1
            return id
        }
    }

    private static func makeSurface(_ size: SketchEntry.Size) -> IOSurfaceRef? {
        let bytesPerPixel = SketchProtocol.bytesPerPixel
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: size.width,
            kIOSurfaceHeight: size.height,
            kIOSurfaceBytesPerElement: bytesPerPixel,
            kIOSurfaceBytesPerRow: IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, size.width * bytesPerPixel),
            kIOSurfacePixelFormat: SketchProtocol.pixelFormat,
        ]
        return IOSurfaceCreate(properties as CFDictionary)
    }
}
