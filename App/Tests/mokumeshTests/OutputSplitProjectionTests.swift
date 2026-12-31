// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeshEditor
import MokumeshMapping
import Testing

@testable import mokumesh

@MainActor
@Suite("割った出力の絵", .serialized)
struct OutputSplitProjectionTests {
    /// 256 も 144 も割り切れない割り方を含む。
    @Test(
        "割っても、映る絵は割る前と同じで、領域の境に隙間も重なりも出ない",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "GPU の無い実行環境ではスキップする"),
        arguments: [SplitGrid(columns: 2, rows: 2), SplitGrid(columns: 3, rows: 1), SplitGrid(columns: 5, rows: 7)])
    func split_keeps_the_projection(grid: SplitGrid) throws {
        let renderer = try #require(Renderer())
        let size = (width: 256, height: 144)
        var config = MappingConfig()
        let id = config.appendOutput(
            display: .init(name: "分配器", id: 0), regionName: "PJ", size: (Double(size.width), Double(size.height)),
            stream: "main", surfaceName: "面 1")
        // 2 枚目は半透明なので、領域が重なればその画素だけ濃くなる
        config.insertLayer(
            .surface(
                .init(
                    name: "面 2", stream: "veil",
                    covering: .init(x: 0, y: 0, width: Double(size.width), height: Double(size.height)))))
        let frames = [
            "main": try Picture(route: .generated, width: size.width, height: size.height).frame(for: renderer),
            "veil": try Picture(route: .generated, width: size.width, height: size.height, swapped: true, alpha: 120)
                .frame(for: renderer),
        ]
        func image() throws -> [UInt8] {
            let output = try #require(config.output(id))
            return try #require(
                renderer.image(
                    regions: output.regions, layers: config.layers, frames: frames, width: size.width,
                    height: size.height)
            ).bytes
        }
        let whole = try image()
        let done = config.splitOutput(id, into: grid, size: (Double(size.width), Double(size.height)))
        #expect(done)
        let split = try image()
        let wrong = zip(whole, split).filter { abs(Int($0) - Int($1)) > 1 }.count
        #expect(wrong == 0)
    }

    @Test("確かめる文は、失うものだけを並べる")
    func explanation_lists_losses() {
        let all = SplitLoss(
            keystones: ["左", "右"], flipped: ["右"], views: ["左"], unblended: ["右"], arrangement: true, names: ["左", "右"]
        ).explanation
        #expect(all.contains("台形補正: 左、右"))
        #expect(all.contains("反転: 右"))
        #expect(all.contains("視点: 左"))
        #expect(all.contains("ブレンドを切った設定: 右"))
        #expect(all.contains("のりしろ"))
        #expect(all.contains("名前: 左、右"))
        let one = SplitLoss(keystones: ["左"]).explanation
        #expect(one.contains("台形補正: 左"))
        #expect(!one.contains("のりしろ") && !one.contains("名前"))
    }
}
