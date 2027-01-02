// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeshLinkC

/// 走っている mokume の作品 1 つ。作品が自分で目録に載せた項目である。
public struct SketchEntry: Hashable, Sendable {
    /// 絵の大きさ (画素)。
    public struct Size: Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// 作品名 (実行ファイルの名前)。
    public var sketch: String
    public var window: String
    /// 作品を見分ける値。パッケージのフォルダ (`/` で始まる) か、`.app` の bundle identifier。
    public var identity: String
    /// 作者が付けた題。作品の見分けには使わない。
    public var title: String
    public var pid: Int32
    /// 起動の時刻 (1970 年からのマイクロ秒)。
    public var startedAt: Int64
    /// 繋ぐときに引く名前。起動のたびに変わる。
    public var serviceName: String
    /// 作品が受け付ける面の大きさ。v0.47.0 より前の mokume は載せない。
    public var size: Size?

    public init(
        sketch: String, window: String, identity: String, title: String, pid: Int32, startedAt: Int64,
        serviceName: String, size: Size?
    ) {
        self.sketch = sketch
        self.window = window
        self.identity = identity
        self.title = title
        self.pid = pid
        self.startedAt = startedAt
        self.serviceName = serviceName
        self.size = size
    }
}

/// 走っている mokume の作品の一覧 (mokume の `Schemas/frame-listing.schema.json`)。
///
/// 読むだけで、書かない。繋がらない項目の片付けは、次に名乗る作品がする。
public struct SketchListing: Equatable, Sendable {
    /// 生きている作品。起動した順。
    public var entries: [SketchEntry]
    /// 生きているが、知らない版の形式で載っている作品の数。中身は読まない。
    public var unsupportedCount: Int

    public init(entries: [SketchEntry] = [], unsupportedCount: Int = 0) {
        self.entries = entries
        self.unsupportedCount = unsupportedCount
    }

    /// 読める目録の版。
    static let version = 1

    /// 目録の置き場。作品を 1 度も走らせていない Mac には無い。
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/mokume/frames", isDirectory: true)
    }

    /// 目録を読む。置き場が無い・読めない項目は、無いものとして扱う。
    public static func read(in directory: URL = defaultDirectory) -> SketchListing {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var listing = SketchListing()
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let serviceName = String(name.dropLast(".json".count))
            switch item(serviceName, in: directory) {
            case .entry(let entry) where isAlive(entry.serviceName): listing.entries.append(entry)
            case .unsupported where isAlive(serviceName): listing.unsupportedCount += 1
            default: break
            }
        }
        listing.entries.sort { ($0.startedAt, $0.serviceName) < ($1.startedAt, $1.serviceName) }
        return listing
    }

    /// 項目 1 つを読み直す。生きているかは見ない。
    static func entry(_ serviceName: String, in directory: URL) -> SketchEntry? {
        if case .entry(let entry) = item(serviceName, in: directory) { entry } else { nil }
    }

    private enum Item {
        case entry(SketchEntry)
        case unsupported
        case unreadable
    }

    private static func item(_ serviceName: String, in directory: URL) -> Item {
        struct Version: Decodable { var schemaVersion: Int }
        let decoder = JSONDecoder()
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(serviceName).json")),
            let found = try? decoder.decode(Version.self, from: data).schemaVersion
        else { return .unreadable }
        guard found == version else { return .unsupported }
        return (try? decoder.decode(SketchEntry.self, from: data)).map(Item.entry) ?? .unreadable
    }

    /// 名前を引けるか。引けるのは、受け口を持つプロセスが生きている間だけ。
    private static func isAlive(_ serviceName: String) -> Bool {
        var port = mach_port_t(MACH_PORT_NULL)
        guard mokumesh_look_up(serviceName, &port) == KERN_SUCCESS else { return false }
        mokumesh_release_send(port)
        return true
    }
}

extension SketchEntry: Decodable {
    private enum CodingKeys: String, CodingKey {
        case sketch, window, identity, title, pid, startedAt, serviceName, width, height
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sketch = try container.decode(String.self, forKey: .sketch)
        window = try container.decode(String.self, forKey: .window)
        identity = try container.decode(String.self, forKey: .identity)
        title = try container.decode(String.self, forKey: .title)
        pid = try container.decode(Int32.self, forKey: .pid)
        startedAt = try container.decode(Int64.self, forKey: .startedAt)
        serviceName = try container.decode(String.self, forKey: .serviceName)
        // 幅と高さが揃って 1 以上の整数でなければ、大きさの無い項目として読む (約束の文書のとおり)
        if let width = try? container.decode(Int.self, forKey: .width),
            let height = try? container.decode(Int.self, forKey: .height), width >= 1, height >= 1
        {
            size = Size(width: width, height: height)
        }
    }
}
