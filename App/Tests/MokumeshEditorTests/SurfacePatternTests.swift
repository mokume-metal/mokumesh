// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("面に貼るテスト用の模様")
struct SurfacePatternTests {
    private let pattern = TestPattern.surfaceStream

    private func streams(_ document: EditorDocument) -> [String] {
        document.config.layers.compactMap { $0.surface?.stream }
    }

    @Test("新規の設定には、表示装置の無い 1920×1080 の出力 1 つと、それを覆う模様の面 1 枚がある")
    func new_document_shows_a_pattern() throws {
        let config = MappingConfig.newDocument(channel: "stage")
        #expect(config.channel == "stage")
        #expect(MappingConfig.newDocument().channel == MappingConfig().channel)
        let output = try #require(config.outputs.first)
        #expect(config.outputs.count == 1)
        #expect(output.display.id == 0)
        let extent = MappingConfig.Rect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(output.regions.map(\.placement) == [extent])
        let surface = try #require(config.layers.first?.surface)
        #expect(config.layers.count == 1)
        #expect(surface.stream == pattern)
        #expect(surface.corners == MappingConfig.Quad.corners(of: extent))
        #expect(throws: Never.self) { try config.validate() }
    }

    @Test("新規の設定は、表示装置が繋がっていても全画面で覆わず、未保存にもならない")
    func new_document_does_not_cover_a_display() {
        let document = EditorDocument(config: .newDocument())
        let session = EditorSession(
            document: document, displays: [.init(id: 7, name: "PJ", pixelWidth: 1920, pixelHeight: 1080)])
        #expect(session.windowPlan.isEmpty)
        #expect(!document.isDirty)
    }

    @Test("模様は入力の節の最後にいつも並び、面が使っていても未着とは数えない")
    func pattern_is_always_listed() {
        let session = EditorSession(document: EditorDocument(config: .newDocument()))
        #expect(session.inputItems == [.init(name: pattern, isAvailable: true, isUsed: true)])
        #expect(session.inputItems.first?.title == "テスト用の模様")
        session.setAvailableStreams(["main", pattern])
        #expect(
            session.inputItems == [
                .init(name: "main", isAvailable: true, isUsed: false),
                .init(name: pattern, isAvailable: true, isUsed: true),
            ])
        #expect(session.inputItems.first?.title == "main")
        #expect(session.streamSizes[pattern] == PixelSize(width: 1920, height: 1080))
    }

    @Test("足した面に貼るのは届いている映像で、届いていなければ模様")
    func new_surface_takes_an_arriving_stream_first() {
        let (document, _) = testDocument([])
        let session = EditorSession(document: document)
        session.addSurface()
        #expect(streams(document) == [pattern])
        // 模様の面を選んだままでも、映像が届いていればそちらを貼る
        session.setAvailableStreams(["main", "syphon:App/x"])
        session.addSurface()
        #expect(streams(document) == [pattern, "main"])
        // 入力の節で選んだものは、模様でも届いた映像でもそのまま貼る
        session.selection.select(.input("syphon:App/x"))
        session.addSurface()
        session.selection.select(.input(pattern))
        session.addSurface()
        #expect(streams(document) == [pattern, "main", "syphon:App/x", pattern])
        // 届かなくなった映像の面を選んでいても、黒い面は足さない
        session.setAvailableStreams([])
        session.selection.select(.layer(document.config.layers[1].id))
        #expect(session.inputStream == "main")
        session.addSurface()
        #expect(streams(document).filter { $0 == pattern }.count == 3)
    }

    @Test("模様を貼った面は、どの描く場所にも模様の絵が混ざり、送り手からは取り込まない")
    func pattern_reaches_every_scene() throws {
        let session = EditorSession(document: EditorDocument(config: .newDocument()))
        let config = session.document.config
        let output = try #require(config.outputs.first)
        let expected = [pattern: TestPattern.surfaceSpec]
        let viewport = Viewport(model: config.stageExtent, viewWidth: 192, viewHeight: 108)
        #expect(session.content(for: output).patterns == expected)
        #expect(session.content(for: output).isBlended)
        #expect(PaneScenes.stage(config, viewport: viewport).patterns == expected)
        #expect(PaneScenes.input(stream: pattern, viewport: viewport).patterns == expected)
        #expect(PaneScenes.input(stream: "main", viewport: viewport).patterns.isEmpty)
        #expect(session.wantedStreams.isEmpty)
    }

    @Test("ID が grid の領域があっても、プロジェクタごとの模様と混ざらない")
    func region_pattern_never_collides() {
        #expect(TestPattern.stream(for: .init("grid")) != pattern)
    }

    @Test("模様を貼った面は、保存して読み直しても模様のまま")
    func pattern_survives_saving() throws {
        let config = MappingConfig.newDocument()
        #expect(try MappingConfig.decode(config.encode()) == config)
    }
}
