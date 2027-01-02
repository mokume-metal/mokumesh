// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import MokumeshEditor
import MokumeshMapping
import UniformTypeIdentifiers

/// 投影の絵 1 枚。`Renderer.image` が読み戻した画素。
struct ProjectionImage {
    /// 一辺に取れる画素数 (Apple Silicon の texture の上限)。
    static let sides = 1...16384

    let width: Int
    let height: Int
    /// 上の行から、1 画素を B・G・R・A の順に 4 バイト。画面と同じく sRGB の曲線が掛かった値。
    let bytes: [UInt8]

    /// 画面の層と同じ Display P3 の絵。
    var cgImage: CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
            let provider = CGDataProvider(data: Data(bytes) as CFData)
        else { return nil }
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: layout), provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent)
    }
}

/// 設定から、出力ごとの投影の絵を PNG に書き出す (`--render`)。窓・表示装置・受け手を使わない。
@MainActor
enum ProjectionExport {
    enum Failure: Error, Equatable {
        case noDevice
        /// 重なりの重みの材料を、GPU のメモリに置けない。
        case noMemory
        case notDrawn(MappingConfig.OutputID)
        case notWritten(String)
        /// 読めないモデルか、決まらない視点がある。
        case notReady([String])
    }

    /// 出力を並びの順に `output-1.png` から書き、書いた場所を返す。フォルダは無ければ作る。
    ///
    /// 映像には、映像ごとに番号と名前の付いたテスト用の模様を使う。面に貼った模様は、そのまま映す。
    ///
    /// - Parameter size: 絵の大きさ。`nil` なら、表示装置の無いときの出力のプレビューと同じ大きさ。
    static func write(_ config: MappingConfig, to folder: URL, size: PixelSize?) throws -> [URL] {
        guard let renderer = Renderer() else { throw Failure.noDevice }
        var patterns = TestPattern.used(by: config.layers)
        let streams = Set(config.layers.compactMap { $0.surface?.stream }).subtracting(patterns.keys).sorted()
        for (index, stream) in streams.enumerated() {
            patterns[stream] = TestPattern.Spec(width: 1920, height: 1080, number: index + 1, name: stream)
        }
        let frames = TestPatternTextures(device: renderer.device).frames(for: patterns)
        let library = ModelLibrary(device: renderer.device)
        library.update(config)
        let problems = library.problems + config.viewProblems
        guard problems.isEmpty else { throw Failure.notReady(problems) }
        guard let blending = renderer.blending(for: config, models: library.models) else { throw Failure.noMemory }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try config.outputs.enumerated().map { index, output in
            let model = PaneScenes.outputModel(output, displays: [])
            let picked = size ?? PixelSize(width: model.width, height: model.height)
            guard let width = Int(exactly: picked.width.rounded()), let height = Int(exactly: picked.height.rounded()),
                let image = renderer.image(
                    regions: output.regions, layers: config.layers, frames: frames, models: library.models,
                    blending: blending, width: width, height: height)
            else { throw Failure.notDrawn(output.id) }
            let url = folder.appendingPathComponent("output-\(index + 1).png")
            guard let picture = image.cgImage,
                let destination = CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure.notWritten(url.path) }
            CGImageDestinationAddImage(destination, picture, nil)
            guard CGImageDestinationFinalize(destination) else { throw Failure.notWritten(url.path) }
            return url
        }
    }

    /// `--render` の本体。書いた場所を 1 行ずつ出し、終了コードを返す。
    static func run(config path: String, folder: String, size: PixelSize?) -> Int32 {
        do {
            let config = try MappingConfig.load(from: URL(fileURLWithPath: path))
            for url in try write(config, to: URL(fileURLWithPath: folder), size: size) { print(url.path) }
            return 0
        } catch Failure.notReady(let problems) {
            FileHandle.standardError.write(Data(problems.map { "\($0)\n" }.joined().utf8))
            return 1
        } catch {
            FileHandle.standardError.write(Data("投影の絵を書き出せない: \(path): \(error)\n".utf8))
            return 1
        }
    }

    /// `1920x1080` の形を読む。描けない大きさなら `nil`。
    nonisolated static func size(_ text: String) -> PixelSize? {
        let sides = text.split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
        guard sides.count == 2, let width = sides[0], let height = sides[1],
            ProjectionImage.sides.contains(width), ProjectionImage.sides.contains(height)
        else { return nil }
        return PixelSize(width: Double(width), height: Double(height))
    }
}
