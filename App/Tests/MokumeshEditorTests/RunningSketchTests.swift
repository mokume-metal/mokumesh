// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshMapping
import Testing

/// 走っている mokume の作品を、設定の映像と照らす (ADR-0004 決定 4)。
@MainActor
@Suite("走っている作品")
struct RunningSketchTests {
    private static let size = PixelSize(width: 1280, height: 720)
    private let bricks = "mokume:Bricks/main"

    private func sketch(
        _ name: String, at place: MappingConfig.Place, id: String, title: String = "mokume", size: PixelSize? = size
    ) -> RunningSketch {
        .init(
            id: id, work: .init(sketch: name, window: "main", place: place), title: title, pid: Int32(id.hashValue % 1000),
            size: size)
    }

    private func session(
        streams: [String] = [], sources: [MappingConfig.Source] = []
    ) -> (EditorSession, EditorDocument, UndoManager) {
        let (document, undo) = testDocument([])
        let layers = streams.enumerated().map { index, stream -> MappingConfig.Layer in
            guard case .surface(var surface) = testSurface("s\(index)") else { fatalError() }
            surface.stream = stream
            return .surface(surface)
        }
        document.replace(with: MappingConfig(layers: layers, sources: sources), fileURL: nil)
        return (EditorSession(document: document), document, undo)
    }

    private func streams(_ document: EditorDocument) -> [String] { document.config.layers.compactMap { $0.surface?.stream } }

    @Test("走っている作品が題で並び、面に貼ると、どの作品かが設定に残る。取り消しは 1 回")
    func placing_a_sketch_records_the_work() throws {
        let (session, document, undo) = session()
        let found = sketch("Bricks", at: .folder("/a/Bricks"), id: "1", title: "れんが")
        session.setSketches([found])
        let item = try #require(session.inputItems.first)
        #expect(item == .init(name: bricks, isAvailable: true, isUsed: false, title: "れんが"))
        #expect(item.route == .sketch)
        #expect(session.streamSizes[bricks] == Self.size)
        #expect(session.detail(ofStream: bricks) == nil)
        #expect(document.config.sources.isEmpty)

        session.addSurface(showing: bricks)
        #expect(document.config.sources == [.init(stream: bricks, work: found.work)])
        #expect(session.sketchTargets == [bricks: "1"])
        undo.undo()
        #expect(document.config.sources.isEmpty)
    }

    @Test("題が既定のままなら作品名を出し、同じ名前の別の作品には、別の映像の名前と場所を付ける")
    func same_name_works_are_told_apart() {
        let (session, document, _) = session()
        session.setSketches([
            sketch("Bricks", at: .folder("/a/Bricks"), id: "1"), sketch("Bricks", at: .folder("/b/Bricks"), id: "2"),
        ])
        #expect(session.inputItems.prefix(2).map(\.title) == ["Bricks", "Bricks"])
        #expect(session.detail(ofStream: bricks)?.hasPrefix("/a/Bricks") == true)
        #expect(session.detail(ofStream: "\(bricks) 2")?.hasPrefix("/b/Bricks") == true)
        session.addSurface(showing: "\(bricks) 2")
        session.addSurface(showing: bricks)
        #expect(session.sketchTargets == [bricks: "1", "\(bricks) 2": "2"])
        // 片方が終わっても、もう片方の名前は変わらない
        session.setSketches([sketch("Bricks", at: .folder("/b/Bricks"), id: "2")])
        #expect(session.sketchTargets == ["\(bricks) 2": "2"])
        #expect(session.problem(ofStream: bricks) != nil)
        #expect(document.config.sources.count == 2)
    }

    @Test("同じ作品を走らせ直すと、選び直さずに新しいほうへ繋ぐ")
    func restarted_sketch_is_followed() {
        let work = MappingConfig.Work(sketch: "Bricks", window: "main", place: .folder("/a/Bricks"))
        let (session, _, _) = session(streams: [bricks], sources: [.init(stream: bricks, work: work)])
        #expect(session.sketchTargets.isEmpty)
        session.setSketches([sketch("Bricks", at: .folder("/a/Bricks"), id: "1")])
        #expect(session.sketchTargets == [bricks: "1"])
        session.setSketches([])
        #expect(session.sketchMatches[bricks] == .missing)
        session.setSketches([sketch("Bricks", at: .folder("/a/Bricks"), id: "2")])
        #expect(session.sketchTargets == [bricks: "2"])
    }

    @Test("同じ作品が 2 つ走っていれば、繋いでいるほうを保つ。初めから 2 つなら、人が選ぶまで繋がない")
    func copies_keep_the_connected_one() {
        let first = sketch("Bricks", at: .folder("/a/Bricks"), id: "1"), second = sketch("Bricks", at: .folder("/a/Bricks"), id: "2")
        let sources = [MappingConfig.Source(stream: bricks, work: first.work)]
        let (kept, _, _) = session(streams: [bricks], sources: sources)
        kept.setSketches([second])
        kept.setSketches([first, second])
        #expect(kept.sketchTargets == [bricks: "2"])

        let (asked, document, _) = session(streams: [bricks], sources: sources)
        asked.setSketches([first, second])
        #expect(asked.sketchMatches[bricks] == .copies([first, second]))
        #expect(asked.sketchTargets.isEmpty)
        asked.chooseSketch("2", for: bricks)
        #expect(asked.sketchTargets == [bricks: "2"])
        #expect(!document.isDirty, "起動し直せば意味を失う選択を、設定に残した")
    }

    @Test("一覧に出ていただけの作品がもう 1 つ起きたら、どちらとも決めず、2 つあることを一覧に出す")
    func copies_of_a_listed_sketch_are_counted() {
        let first = sketch("Bricks", at: .folder("/a/Bricks"), id: "1"), second = sketch("Bricks", at: .folder("/a/Bricks"), id: "2")
        // 何も選んでいなければ、入力のペインは先頭の作品を見せる
        let shown = sketch("Alpha", at: .folder("/a/Alpha"), id: "0")
        let (session, _, _) = session()
        session.setSketches([shown, first])
        session.setSketches([shown, first, second])
        #expect(session.sketchMatches[bricks] == .copies([first, second]))
        #expect(session.copyCount(ofStream: bricks) == 2)
        session.addSurface(showing: bricks)
        #expect(session.sketchTargets[bricks] == nil)
        session.chooseSketch("2", for: bricks)
        #expect(session.sketchTargets[bricks] == "2")
        #expect(session.copyCount(ofStream: bricks) == 2)
        #expect(session.copyCount(ofStream: "mokume:Alpha/main") == 1)
    }

    @Test("場所だけが違う作品には繋がず、候補に出す。選ぶと、その映像を使う面がすべて替わる")
    func moved_work_is_offered() {
        let old = MappingConfig.Work(sketch: "Bricks", window: "main", place: .folder("/old/Bricks"))
        let moved = sketch("Bricks", at: .bundle("com.example.bricks"), id: "9")
        let (session, document, undo) = session(
            streams: [bricks, "main", bricks], sources: [.init(stream: bricks, work: old)])
        session.setSketches([moved, sketch("Waves", at: .folder("/a/Waves"), id: "3")])
        #expect(session.sketchMatches[bricks] == .candidates([moved]))
        #expect(session.sketchTargets[bricks] == nil)
        #expect(session.sketchProblems.count == 1)
        #expect(session.sketchProblems.first?.contains("com.example.bricks") == true)

        session.chooseSketch("9", for: bricks)
        #expect(document.config.work(of: bricks) == moved.work)
        #expect(streams(document) == [bricks, "main", bricks])
        #expect(session.sketchTargets[bricks] == "9")
        #expect(session.sketchProblems.isEmpty)
        undo.undo()
        #expect(document.config.work(of: bricks) == old)
    }

    @Test("作品の情報が書かれていない映像は、名前が合っても繋がず、候補に出す")
    func stream_without_source_is_not_connected() {
        let found = sketch("Bricks", at: .folder("/a/Bricks"), id: "1")
        let (session, document, _) = session(streams: [bricks])
        session.setSketches([found])
        #expect(session.sketchMatches[bricks] == .candidates([found]))
        #expect(session.sketchTargets[bricks] == nil)
        // 関係の無い編集で、勝手に決まらない
        document.perform("出力を足す") { $0.channel = "other" }
        #expect(document.config.sources.isEmpty)
        session.chooseSketch("1", for: bricks)
        #expect(document.config.sources == [.init(stream: bricks, work: found.work)])
    }

    @Test("ほかの面が使っている作品は、候補に出さない")
    func taken_work_is_not_offered() {
        let old = MappingConfig.Work(sketch: "Bricks", window: "main", place: .folder("/old/Bricks"))
        let other = sketch("Bricks", at: .folder("/b/Bricks"), id: "2")
        let (session, _, _) = session(
            streams: [bricks, "\(bricks) 2"],
            sources: [.init(stream: bricks, work: old), .init(stream: "\(bricks) 2", work: other.work)])
        session.setSketches([other])
        #expect(session.sketchMatches[bricks] == .missing)
        #expect(session.sketchTargets == ["\(bricks) 2": "2"])
    }

    @Test("大きさの分からない古い作品は、一覧に出すが繋がない。受けられない訳も出す")
    func outdated_and_failed_sketches_are_explained() {
        let old = sketch("Bricks", at: .folder("/a/Bricks"), id: "1", size: nil)
        let (session, _, _) = session()
        session.setSketches([old], unsupported: 2)
        #expect(session.unsupportedSketchCount == 2)
        #expect(session.inputItems.first?.isAvailable == false)
        session.addSurface(showing: bricks)
        #expect(session.sketchTargets.isEmpty)
        #expect(session.sketchProblems.first?.contains("v0.47.0") == true)

        session.setSketches([sketch("Bricks", at: .folder("/a/Bricks"), id: "1")])
        #expect(session.problem(ofStream: bricks) == nil)
        session.setSketchLinks([bricks: .failed("断られた")])
        #expect(session.problem(ofStream: bricks) == "断られた")
    }

    @Test("繋ぐのは、面が使う作品 (隠した面も) と、入力のペインで見ている作品だけ")
    func listing_alone_does_not_connect() throws {
        let (session, document, _) = session()
        session.previewsInputs = true
        session.setSketches([
            sketch("Bricks", at: .folder("/a/Bricks"), id: "1"), sketch("Waves", at: .folder("/a/Waves"), id: "2"),
            sketch("Zebra", at: .folder("/a/Zebra"), id: "3"),
        ])
        let id = try #require(session.addSurface(showing: bricks))
        session.setVisible(false, for: id)
        session.selection.select(.input("mokume:Waves/main"))
        #expect(session.sketchTargets == [bricks: "1", "mokume:Waves/main": "2"])
        #expect(session.wantedStreams.isEmpty)
        _ = document
    }
}
