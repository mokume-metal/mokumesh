// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeshMapping

/// 走っている mokume の作品を指す映像の、設定での持ち方 (ADR-0004 決定 4)。
@Suite("作品を指す映像")
struct SourceTests {
    private typealias Work = MappingConfig.Work

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func work(_ sketch: String, _ place: MappingConfig.Place) -> Work {
        Work(sketch: sketch, window: "main", place: place)
    }

    private static func surface(_ name: String, stream: String) -> MappingConfig.Layer {
        .surface(
            .init(
                id: .init(name), name: name, stream: stream, covering: .init(x: 0, y: 0, width: 100, height: 100)))
    }

    /// 使い捨てのフォルダ。シンボリックリンクを解いた形。
    private static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mokumesh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: MappingConfig.Place.resolved(url.path), isDirectory: true)
    }

    private static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @Test("代表例を読むと、フォルダは設定の場所から引いた絶対の場所になり、書き戻すと元の形になる")
    func example_round_trips() throws {
        let url = Self.root.appending(path: "Schemas/examples/works.json")
        let config = try MappingConfig.load(from: url)
        let folder = MappingConfig.Place.resolved(Self.root.path) + "/Schemas/sketches/Bricks"
        #expect(config.work(of: "mokume:Bricks/main") == Self.work("Bricks", .folder(folder)))
        #expect(config.work(of: "mokume:Waves/main") == Self.work("Waves", .bundle("com.example.waves")))
        #expect(try MappingConfig.decode(config.encode()) == config)
        #expect(MappingConfig.relativePath(to: folder, from: Self.root.path + "/Schemas/examples") == "../sketches/Bricks")
    }

    @Test("sources の無い設定はそのまま読め、書いても欄が増えない")
    func files_without_sources_are_unchanged() throws {
        let data = try Data(contentsOf: Self.root.appending(path: "Schemas/examples/mapping.json"))
        let config = try MappingConfig.decode(data)
        #expect(config.sources.isEmpty)
        #expect(!String(decoding: try config.encode(), as: UTF8.self).contains("sources"))
    }

    @Test("設定と作品を一緒に複製すると、複製した先の作品を指す")
    func copied_folder_points_to_copied_work() throws {
        let base = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        for copy in ["a", "b"] {
            try Self.makeFolder(base.appending(path: "\(copy)/show"))
            try Self.makeFolder(base.appending(path: "\(copy)/sketches/Bricks"))
        }
        var config = MappingConfig()
        config.setWork(
            Self.work("Bricks", .init(identity: base.path + "/a/sketches/Bricks")), of: "mokume:Bricks/main")
        let original = base.appending(path: "a/show/mapping.json")
        try config.save(to: original)
        #expect(String(decoding: try Data(contentsOf: original), as: UTF8.self).contains("\"../sketches/Bricks\""))
        #expect(try MappingConfig.load(from: original) == config)

        let copied = base.appending(path: "b/show/mapping.json")
        try FileManager.default.copyItem(at: original, to: copied)
        #expect(
            try MappingConfig.load(from: copied).work(of: "mokume:Bricks/main")
                == Self.work("Bricks", .folder(base.path + "/b/sketches/Bricks")))
    }

    @Test("シンボリックリンクを通した設定の場所でも、目録と同じ解いた形のフォルダになる")
    func symbolic_links_are_resolved() throws {
        let base = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        try Self.makeFolder(base.appending(path: "deep/real/show"))
        try Self.makeFolder(base.appending(path: "deep/real/Bricks"))
        try FileManager.default.createSymbolicLink(
            at: base.appending(path: "link"), withDestinationURL: base.appending(path: "deep/real/show"))
        let work = Self.work("Bricks", .init(identity: base.path + "/deep/real/Bricks"))
        var config = MappingConfig()
        config.setWork(work, of: "mokume:Bricks/main")
        let url = base.appending(path: "link/mapping.json")
        try config.save(to: url)
        #expect(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("\"../Bricks\""))
        #expect(try MappingConfig.load(from: url).work(of: "mokume:Bricks/main") == work)
    }

    @Test("設定と同じフォルダの作品も、保存して読み戻せる")
    func work_next_to_config_round_trips() throws {
        let base = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        var config = MappingConfig()
        config.setWork(Self.work("Bricks", .folder(base.path)), of: "mokume:Bricks/main")
        let url = base.appending(path: "mapping.json")
        try config.save(to: url)
        #expect(try MappingConfig.load(from: url) == config)
    }

    @Test(
        "壊れた項目と、重なる名前は断る",
        arguments: [
            (#"[{"stream":"mokume:A/main","sketch":"A","window":"main"}]"#, nil),
            (#"[{"stream":"mokume:A/main","sketch":"A","window":"main","folder":"a","bundleIdentifier":"b"}]"#, nil),
            (
                #"[{"stream":"mokume:A/main","sketch":"A","window":"main","folder":""}]"#,
                MappingConfig.LoadError.invalidSource(stream: "mokume:A/main")
            ),
            (
                #"[{"stream":"mokume:A/main","sketch":"A","window":"main","folder":"a"},"#
                    + #"{"stream":"mokume:A/main","sketch":"A","window":"main","folder":"b"}]"#,
                MappingConfig.LoadError.duplicateSource(stream: "mokume:A/main")
            ),
        ] as [(String, MappingConfig.LoadError?)])
    func broken_sources_are_rejected(sources: String, error: MappingConfig.LoadError?) {
        let json = #"{"schemaVersion":3,"channel":"default","layers":[],"outputs":[],"sources":"# + sources + "}"
        if let error {
            #expect(throws: error) { try MappingConfig.decode(Data(json.utf8)) }
        } else {
            #expect(throws: DecodingError.self) { try MappingConfig.decode(Data(json.utf8)) }
        }
    }

    @Test("同じ名前の別の作品には番号を付け、名前から作品名とウィンドウを読み戻せる")
    func stream_names_do_not_collide() throws {
        let first = MappingConfig.workStream(sketch: "Bricks", window: "main")
        let second = MappingConfig.workStream(sketch: "Bricks", window: "main", avoiding: [first])
        #expect(first == "mokume:Bricks/main")
        #expect(second == "mokume:Bricks/main 2")
        for stream in [first, second] {
            let parts = try #require(MappingConfig.nameParts(ofWorkStream: stream))
            #expect(parts.sketch == "Bricks" && parts.window == "main")
        }
        #expect(MappingConfig.nameParts(ofWorkStream: "syphon:Bricks/main") == nil)
        #expect(MappingConfig.nameParts(ofWorkStream: "mokume:Bricks") == nil)
    }

    @Test("映像の指す作品を替えると、使う面が全部替わる。もう別の映像が指していれば、そちらへまとまる")
    func redirect_moves_every_surface() {
        let old = Self.work("Bricks", .folder("/old/Bricks")), new = Self.work("Bricks", .bundle("com.example.bricks"))
        let stream = "mokume:Bricks/main"
        var config = MappingConfig(
            layers: [Self.surface("a", stream: stream), Self.surface("b", stream: "main"), Self.surface("c", stream: stream)],
            sources: [.init(stream: stream, work: old)])
        var merged = config
        #expect(config.redirect(stream, to: new) == stream)
        #expect(config.sources == [.init(stream: stream, work: new)])
        #expect(config.layers.compactMap { $0.surface?.stream } == [stream, "main", stream])

        merged.setWork(new, of: "\(stream) 2")
        #expect(merged.redirect(stream, to: new) == "\(stream) 2")
        #expect(merged.sources == [.init(stream: "\(stream) 2", work: new)])
        #expect(merged.layers.compactMap { $0.surface?.stream } == ["\(stream) 2", "main", "\(stream) 2"])
    }
}
