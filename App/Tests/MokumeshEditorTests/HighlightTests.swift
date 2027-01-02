// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import Testing

@MainActor
@Suite("選んだ面を光らせる")
struct HighlightTests {
    private func streams(_ session: EditorSession) throws -> [String?] {
        let output = try #require(session.document.config.outputs.first)
        return session.content(for: output).layers.map { $0.surface?.stream }
    }

    @Test("光らせるのは選んだ面だけで、選び直すと移り、切ると戻る。設定は変わらない")
    func highlight_follows_selection() throws {
        let session = EditorSession(document: EditorDocument(config: .newDocument()))
        let first = try #require(session.document.config.layers.first?.id)
        let second = try #require(session.addSurface(showing: TestPattern.surfaceStream))
        let before = session.document.config
        let pattern = TestPattern.surfaceStream
        #expect(!session.highlightsSelection)
        #expect(try streams(session) == [pattern, pattern])

        session.highlightsSelection = true
        let lit = try #require(try streams(session).last ?? nil)
        #expect(lit != pattern)
        #expect(try streams(session) == [pattern, lit])
        let output = try #require(before.outputs.first)
        #expect(session.content(for: output).patterns == [pattern: TestPattern.surfaceSpec, lit: TestPattern.highlightSpec])
        #expect(session.content(for: output).isBlended)

        session.selection.select(.layer(first))
        #expect(try streams(session) == [lit, pattern])
        session.selection.set([.layer(first), .layer(second)])
        #expect(try streams(session) == [lit, lit])
        session.selection.clear()
        #expect(try streams(session) == [pattern, pattern])
        session.selection.select(.layer(second))
        session.highlightsSelection = false
        #expect(try streams(session) == [pattern, pattern])
        #expect(session.document.config == before)
    }

    @Test("形と順と見せるかは変えず、選んだマスクはそのまま残す")
    func highlight_keeps_shape_and_masks() throws {
        let session = EditorSession(document: EditorDocument(config: .newDocument()))
        let surface = try #require(session.document.config.layers.first?.id)
        let mask = try #require(session.addMask())
        session.setVisible(false, for: surface)
        session.highlightsSelection = true
        session.selection.set([.layer(surface), .layer(mask)])
        let config = session.document.config
        let output = try #require(config.outputs.first)
        var layers = session.content(for: output).layers
        #expect(layers.last == config.layers.last)
        #expect(layers.first?.surface?.visible == false)
        var restored = try #require(layers[0].surface)
        restored.stream = TestPattern.surfaceStream
        layers[0] = .surface(restored)
        #expect(layers == config.layers)
    }

    @Test("テスト用の模様を出している出力では、模様を優先する")
    func test_pattern_wins() throws {
        let session = EditorSession(document: EditorDocument(config: .newDocument()))
        let output = try #require(session.document.config.outputs.first)
        session.selection.select(.layer(try #require(session.document.config.layers.first?.id)))
        session.setTestPattern(true, for: output.id)
        let plain = session.content(for: output)
        session.highlightsSelection = true
        #expect(session.content(for: output).layers == plain.layers)
        #expect(session.content(for: output).patterns == plain.patterns)
    }
}
