// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("出力を割る操作")
struct OutputSplitTests {
    private let display = DisplayInfo(id: 7, name: "分配器", pixelWidth: 3840, pixelHeight: 2160)

    private func session() throws -> (EditorSession, UndoManager, MappingConfig.OutputID) {
        let (document, undo) = testDocument([])
        let session = EditorSession(document: document, displays: [display])
        return (session, undo, try #require(session.addOutput(display: display)))
    }

    @Test("割ると出力を選んだままになり、台形補正を掛けた後の割り直しも、取り消し 1 回で元に戻る")
    func split_and_undo() throws {
        let (session, undo, id) = try session()
        let document = session.document
        let whole = document.config
        #expect(session.splitOutput(id, into: .init(columns: 2, rows: 2)))
        #expect(undo.undoActionName == "出力を割る")
        #expect(document.config.output(id)?.regions.count == 4)

        let region = try #require(document.config.output(id)?.regions.last)
        session.moveKeystoneCorner(region.id, corner: 0, to: Point(x: 0.2, y: 0.1))
        session.moveRegion(region.id, to: Point(x: 1800, y: 1000))
        session.renameRegion(region.id, to: "柱")
        let calibrated = document.config
        session.selection.select(.region(region.id))
        #expect(session.splitOutput(id, into: .init(columns: 3, rows: 1)))
        #expect(session.selection.single == .output(id))
        #expect(document.config.output(id)?.regions.count == 3)
        undo.undo()
        #expect(document.config == calibrated)
        undo.redo()
        #expect(document.config.output(id)?.regions.count == 3)
        for _ in 0..<5 { undo.undo() }
        #expect(document.config == whole)
    }

    @Test("割った領域ごとに番号の違う模様を出し、番号は出力をまたいで続く")
    func patterns_are_numbered_by_projector() throws {
        let (session, _, first) = try session()
        let second = try #require(session.addOutput(display: nil))
        session.splitOutput(first, into: .init(columns: 2, rows: 2))
        session.splitOutput(second, into: .init(columns: 2, rows: 1))
        func numbers(_ id: MappingConfig.OutputID) throws -> [Int?] {
            session.setTestPattern(true, for: id)
            let output = try #require(session.document.config.output(id))
            let content = session.content(for: output)
            return output.regions.map { content.patterns[TestPattern.stream(for: $0.id)]?.number }
        }
        #expect(try numbers(first) == [1, 2, 3, 4])
        #expect(try numbers(second) == [5, 6])
    }

    @Test("表示装置が外れても、出力の大きさは割った領域から分かり、同じ大きさで割り直せる")
    func size_survives_disconnect() throws {
        let (session, _, id) = try session()
        session.splitOutput(id, into: .init(columns: 2, rows: 2))
        session.setDisplays([])
        let output = try #require(session.document.config.output(id))
        #expect(session.pixelSize(of: output) == PixelSize(width: 3840, height: 2160))
        #expect(session.splitGrid(of: output) == .init(columns: 2, rows: 2))
        // 並べ替えた後でも分かる
        session.moveRegion(output.regions[3].id, to: Point(x: 5000, y: 300))
        let moved = try #require(session.document.config.output(id))
        #expect(session.pixelSize(of: moved) == PixelSize(width: 3840, height: 2160))
        session.splitOutput(id, into: .init(columns: 3, rows: 1))
        #expect(session.document.config.output(id)?.regions.map(\.placement.width) == [1280, 1280, 1280])
    }

    @Test("割れない数は採らず、取り消しも積まない")
    func impossible_split_is_rejected() throws {
        let (session, undo, id) = try session()
        let before = session.document.config
        #expect(!session.splitOutput(id, into: .init(columns: 0, rows: 2)))
        #expect(!session.splitOutput(.init("zz"), into: .init(columns: 2, rows: 2)))
        #expect(session.document.config == before)
        #expect(undo.undoActionName == "出力を足す")
    }
}
