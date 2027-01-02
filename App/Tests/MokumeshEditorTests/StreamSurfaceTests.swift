// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("映像から面を作る")
struct StreamSurfaceTests {
    /// ステージが 1920×1080 の、面が 1 枚ある設定。
    private func session(_ sizes: [String: PixelSize]) -> (EditorSession, UndoManager) {
        let (document, undo) = testDocument([])
        document.replace(with: .newDocument(), fileURL: nil)
        let session = EditorSession(document: document)
        session.setAvailableStreams(sizes.keys.sorted())
        for (stream, size) in sizes { session.setStreamSize(size, for: stream) }
        return (session, undo)
    }

    private func corners(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> [Point] {
        MappingConfig.Quad.corners(of: .init(x: x, y: y, width: width, height: height))
    }

    @Test("落とした点を中心に、映像の大きさの面が一番上にでき、選ばれる。取り消し 1 回で消える")
    func dropped_stream_becomes_a_surface() throws {
        let (session, undo) = session(["front": .init(width: 640, height: 360)])
        let before = session.document.config
        let id = try #require(session.addSurface(showing: "front", at: Point(x: 500, y: 800)))
        let surface = try #require(session.document.config.layers.last?.surface)
        #expect(surface.id == id)
        #expect(surface.stream == "front")
        #expect(surface.corners == corners(180, 620, 640, 360))
        #expect(surface.input == MappingConfig.Quad.unit)
        #expect(session.selection.single == .layer(id))
        undo.undo()
        #expect(session.document.config == before)
    }

    @Test(
        "ステージの半分を超える映像は、縦横比のまま半分に収める",
        arguments: [
            (PixelSize(width: 3840, height: 2160), 960.0, 540.0), (PixelSize(width: 1080, height: 1920), 303.75, 540.0),
            (PixelSize(width: 3840, height: 400), 960.0, 100.0), (PixelSize(width: 960, height: 540), 960.0, 540.0),
        ])
    func large_stream_is_shrunk(size: PixelSize, width: Double, height: Double) throws {
        let (session, _) = session(["big": size])
        try #require(session.addSurface(showing: "big") != nil)
        #expect(session.document.config.layers.last?.surface?.corners == corners(960 - width / 2, 540 - height / 2, width, height))
    }

    @Test("大きさのまだ分からない映像は、16:9 とみなして置く")
    func unknown_size_is_wide() throws {
        let (session, _) = session([:])
        session.setAvailableStreams(["mokume:work/main"])
        try #require(session.addSurface(showing: "mokume:work/main") != nil)
        #expect(session.document.config.layers.last?.surface?.corners == corners(480, 270, 960, 540))
    }

    @Test("入力の節に無い文字列からは、面を作らない")
    func unknown_text_is_ignored() {
        let (session, _) = session(["front": .init(width: 640, height: 360)])
        let before = session.document.config
        #expect(session.addSurface(showing: "ただの文字") == nil)
        #expect(session.addSurface(showing: "") == nil)
        #expect(session.document.config == before)
        #expect(!session.document.isDirty)
    }

    @Test("選んだ面のすべてに映し、マスクは変えない。取り消し 1 回で戻る")
    func stream_is_shown_on_selected_surfaces() throws {
        let (session, undo) = session(["front": .init(width: 640, height: 360)])
        let first = try #require(session.document.config.layers.first?.id)
        let second = try #require(session.addSurface(showing: TestPattern.surfaceStream))
        let mask = try #require(session.addMask())
        session.selection.set([.layer(first), .layer(second), .layer(mask)])
        #expect(session.selectedSurfaces == [first, second])
        session.showOnSelectedSurfaces("front")
        #expect(session.document.config.streamsInUse == ["front"])
        undo.undo()
        #expect(session.document.config.streamsInUse == [TestPattern.surfaceStream])
        session.selection.select(.layer(mask))
        #expect(session.selectedSurfaces.isEmpty)
    }

    @Test("操作窓を出している間だけ、面が使わない映像も取り込む")
    func unused_streams_are_pulled_only_while_previewed() {
        let (session, _) = session(["a": .init(width: 1, height: 1), "syphon:App/b": .init(width: 1, height: 1)])
        session.selection.select(.input("a"))
        #expect(session.wantedStreams == ["a"])
        session.previewsInputs = true
        #expect(session.wantedStreams == ["a", "syphon:App/b"])
    }
}
