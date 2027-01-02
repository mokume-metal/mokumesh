// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 走っている mokume の作品を指す映像 (ADR-0004 決定 4)。
///
/// 面が映像を指すのは `stream` の名前だけで、どの作品のことかは設定の最上位の `sources` に 1 度だけ書く。
extension MappingConfig {
    /// 映像 1 本が、どの作品のどのウィンドウかを見分ける情報。
    public struct Source: Equatable, Sendable {
        /// 映像の名前。面の `stream` と同じ文字列。
        public var stream: String
        public var work: Work

        public init(stream: String, work: Work) {
            self.stream = stream
            self.work = work
        }
    }

    /// 作品の見分け。3 つとも同じなら、起動し直しても同じ作品とみなす。
    public struct Work: Hashable, Sendable {
        /// 作品名 (SwiftPM の product の名前)。
        public var sketch: String
        public var window: String
        public var place: Place

        public init(sketch: String, window: String, place: Place) {
            self.sketch = sketch
            self.window = window
            self.place = place
        }
    }

    /// 作品の居場所。作品名が同じ別の作品を見分ける。
    public enum Place: Hashable, Sendable {
        /// パッケージのフォルダ。絶対の場所で、シンボリックリンクを解いた形。
        case folder(String)
        /// 配った `.app` の bundle identifier。
        case bundle(String)

        /// mokume の目録の `identity` から作る。
        public init(identity: String) {
            self = identity.hasPrefix("/") ? .folder(Self.resolved(identity)) : .bundle(identity)
        }

        /// シンボリックリンクを解いた形にそろえる。無い場所は、整えた形のまま返す。
        ///
        /// Foundation の `resolvingSymlinksInPath()` は `/private` を外すので、目録の形と揃わない。
        static func resolved(_ path: String) -> String {
            let path = URL(fileURLWithPath: path).standardizedFileURL.path
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    /// 作品を指す映像の名前の頭。
    public static let workStreamPrefix = "mokume:"

    /// 映像の名前が、作品を指す形か。
    public static func isWorkStream(_ stream: String) -> Bool { stream.hasPrefix(workStreamPrefix) }

    /// 作品を指す映像の名前。`taken` にある名前とは重ならないよう、末尾に番号を付ける。
    public static func workStream(sketch: String, window: String, avoiding taken: Set<String> = []) -> String {
        let base = "\(workStreamPrefix)\(sketch)/\(window)"
        var name = base
        var number = 2
        while taken.contains(name) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    /// 映像の名前に書かれた作品名とウィンドウ。作品を指す形でなければ `nil`。`workStream` が付けた末尾の
    /// 番号は外す。
    public static func nameParts(ofWorkStream stream: String) -> (sketch: String, window: String)? {
        guard isWorkStream(stream) else { return nil }
        let name = stream.dropFirst(workStreamPrefix.count)
        guard let slash = name.lastIndex(of: "/"), slash != name.startIndex else { return nil }
        var window = name[name.index(after: slash)...]
        if let space = window.lastIndex(of: " "), Int(window[window.index(after: space)...]) != nil {
            window = window[..<space]
        }
        return window.isEmpty ? nil : (String(name[..<slash]), String(window))
    }

    // MARK: - 引く・変える

    /// 映像が指す作品。
    public func work(of stream: String) -> Work? {
        sources.first { $0.stream == stream }?.work
    }

    /// 作品を指す映像の名前。まだ設定に無ければ `nil`。
    public func stream(of work: Work) -> String? {
        sources.first { $0.work == work }?.stream
    }

    /// 映像が指す作品を決める。もう決まっていれば差し替える。
    public mutating func setWork(_ work: Work, of stream: String) {
        if let index = sources.firstIndex(where: { $0.stream == stream }) {
            sources[index].work = work
        } else {
            sources.append(Source(stream: stream, work: work))
        }
    }

    /// 映像 `stream` を使う面を、すべて作品 `work` に替える。別の映像がもうその作品を指していれば、そちらへ
    /// まとめる (1 つの作品へ 2 本繋がないため)。替えた後の映像の名前を返す。
    @discardableResult
    public mutating func redirect(_ stream: String, to work: Work) -> String {
        guard let existing = self.stream(of: work), existing != stream else {
            setWork(work, of: stream)
            return stream
        }
        for index in layers.indices {
            guard case .surface(var surface) = layers[index], surface.stream == stream else { continue }
            surface.stream = existing
            layers[index] = .surface(surface)
        }
        sources.removeAll { $0.stream == stream }
        return existing
    }

    /// 場所の欄 (フォルダ) を書き換えた設定。
    func mappingWorkFolders(_ body: (String) -> String) -> MappingConfig {
        var config = self
        for index in config.sources.indices {
            guard case .folder(let path) = config.sources[index].work.place else { continue }
            config.sources[index].work.place = .folder(body(path))
        }
        return config
    }
}

// MARK: - JSON の形

extension MappingConfig.Source: Codable {
    private enum CodingKeys: String, CodingKey { case stream, sketch, window, folder, bundleIdentifier }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let folder = try container.decodeIfPresent(String.self, forKey: .folder)
        let bundle = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        let place: MappingConfig.Place
        switch (folder, bundle) {
        case (let folder?, nil): place = .folder(folder)
        case (nil, let bundle?): place = .bundle(bundle)
        default:
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "folder と bundleIdentifier のどちらか一方だけを書く"))
        }
        self.init(
            stream: try container.decode(String.self, forKey: .stream),
            work: .init(
                sketch: try container.decode(String.self, forKey: .sketch),
                window: try container.decode(String.self, forKey: .window), place: place))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stream, forKey: .stream)
        try container.encode(work.sketch, forKey: .sketch)
        try container.encode(work.window, forKey: .window)
        switch work.place {
        case .folder(let path): try container.encode(path, forKey: .folder)
        case .bundle(let identifier): try container.encode(identifier, forKey: .bundleIdentifier)
        }
    }
}
