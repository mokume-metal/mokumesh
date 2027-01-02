// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import Metal
import MokumeshEditor

/// テスト用の模様 (格子・番号・枠) の絵を作り、中身 (`TestPattern.Spec`) ごとに覚えておく。
///
/// 絵は受け持つ範囲の画素の大きさで作る (大きすぎれば縮める)。描く場面が模様を使うたびに
/// 映像と同じ `SourceFrame` として渡すので、`Renderer` は映像と区別せずに描く。
@MainActor
final class TestPatternTextures {
    private let device: any MTLDevice
    private var frames: [TestPattern.Spec: SourceFrame] = [:]
    /// texture の一辺の上限 (画素)。
    private static let maximumSide = 8192

    init(device: any MTLDevice) {
        self.device = device
    }

    /// 描く場面が使う模様の絵 (映像の名前 → 絵)。使われなくなった絵は手放す。
    func frames(for patterns: [String: TestPattern.Spec]) -> [String: SourceFrame] {
        var result: [String: SourceFrame] = [:]
        for (stream, spec) in patterns {
            if let frame = frames[spec] ?? make(spec) {
                frames[spec] = frame
                result[stream] = frame
            }
        }
        // 大きさや名前が変わった古い絵を溜めない (描く場所は少ないので、使う数の数倍で足りる)
        if frames.count > max(patterns.count * 4, 16) {
            let used = Set(patterns.values)
            frames = frames.filter { used.contains($0.key) }
        }
        return result
    }

    private func make(_ spec: TestPattern.Spec) -> SourceFrame? {
        let shrink = min(1, Double(Self.maximumSide) / Double(max(spec.width, spec.height)))
        let width = max(Int(Double(spec.width) * shrink), 1)
        let height = max(Int(Double(spec.height) * shrink), 1)
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // 模様は受け持つ範囲の画素で描く (縮めたら座標ごと縮める)。CGContext の y は上向きで、
        // 先頭の行が上端になるので、絵はそのまま texture の上が上になる
        context.scaleBy(x: shrink, y: shrink)
        Self.draw(spec, in: context)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor), let data = context.data else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        return SourceFrame(generated: texture)
    }

    /// 模様を描く。黒地に 100 画素ごとの格子・中心の十字・台ごとの色の枠・大きな番号 (無ければ円) と名前。
    private static func draw(_ spec: TestPattern.Spec, in context: CGContext) {
        let width = CGFloat(spec.width), height = CGFloat(spec.height)
        if spec == TestPattern.highlightSpec {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return
        }
        let color = NSColor(
            hue: spec.number.map { CGFloat(($0 - 1) % 6) / 6 } ?? 0.5, saturation: 0.8, brightness: 1, alpha: 1
        ).cgColor

        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // 格子 (上端・左端から数える。y は上向きなので上端から引く)
        let spacing = CGFloat(TestPattern.gridSpacing)
        context.setStrokeColor(NSColor(white: 0.45, alpha: 1).cgColor)
        context.setLineWidth(1)
        var x = spacing
        while x < width {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: height))
            x += spacing
        }
        var y = spacing
        while y < height {
            context.move(to: CGPoint(x: 0, y: height - y))
            context.addLine(to: CGPoint(x: width, y: height - y))
            y += spacing
        }
        context.strokePath()

        // 中心の十字と対角線
        context.setStrokeColor(NSColor(white: 0.8, alpha: 1).cgColor)
        context.setLineWidth(2)
        context.move(to: CGPoint(x: width / 2, y: 0))
        context.addLine(to: CGPoint(x: width / 2, y: height))
        context.move(to: CGPoint(x: 0, y: height / 2))
        context.addLine(to: CGPoint(x: width, y: height / 2))
        context.move(to: CGPoint(x: 0, y: 0))
        context.addLine(to: CGPoint(x: width, y: height))
        context.move(to: CGPoint(x: 0, y: height))
        context.addLine(to: CGPoint(x: width, y: 0))
        context.strokePath()

        // 枠 (受け持つ範囲の縁が分かるよう、内側に 8 画素)
        context.setStrokeColor(color)
        context.setLineWidth(8)
        context.stroke(CGRect(x: 4, y: 4, width: width - 8, height: height - 8))

        // 番号と名前
        let side = min(width, height)
        if let number = spec.number {
            drawText(
                "\(number)", size: side * 0.4, color: color, centerY: height / 2 + side * 0.06, width: width, in: context)
        } else {
            // 面に貼ると縦横比が変わりうる。伸びが目で分かるよう、番号の代わりに円を描く
            let diameter = side * 0.8
            context.setStrokeColor(color)
            context.setLineWidth(4)
            context.strokeEllipse(
                in: CGRect(x: (width - diameter) / 2, y: (height - diameter) / 2, width: diameter, height: diameter))
        }
        drawText(
            "\(spec.name) · \(spec.width)×\(spec.height)", size: max(side * 0.05, 12), color: NSColor.white.cgColor,
            centerY: height / 2 - side * 0.22, width: width, in: context)
    }

    private static func drawText(
        _ text: String, size: CGFloat, color: CGColor, centerY: CGFloat, width: CGFloat, in context: CGContext
    ) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let string = NSAttributedString(
            string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
        let line = CTLineCreateWithAttributedString(string)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: (width - bounds.width) / 2 - bounds.minX, y: centerY - bounds.midY)
        CTLineDraw(line, context)
    }
}
