// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// dmg を開いたウィンドウの背景を描く。
//
//   swift scripts/dmg/background.swift <出力先のフォルダ>
//
// 位置は settings.py のアイコンと揃える。座標は左上が原点で、単位はポイント。
import AppKit

let size = NSSize(width: 640, height: 440)
let ink = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1)
let accent = NSColor(srgbRed: 0.36, green: 0.36, blue: 0.42, alpha: 1)

func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, y: CGFloat, width: CGFloat) {
    let string = NSAttributedString(
        string: text,
        attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: ink])
    string.draw(at: NSPoint(x: (width - string.size().width) / 2, y: y))
}

func drawBackground() {
    NSGradient(
        starting: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1),
        ending: NSColor(srgbRed: 0.84, green: 0.84, blue: 0.87, alpha: 1))!
        .draw(in: NSRect(origin: .zero, size: size), angle: 90)

    draw("mokumesh を右のフォルダへドラッグしてください", size: 22, weight: .bold, y: 44, width: size.width)
    draw("移し終えたら「アプリケーション」から開きます", size: 14, weight: .regular, y: 340, width: size.width)

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 272, y: 210))
    arrow.line(to: NSPoint(x: 364, y: 210))
    arrow.move(to: NSPoint(x: 336, y: 182))
    arrow.line(to: NSPoint(x: 364, y: 210))
    arrow.line(to: NSPoint(x: 336, y: 238))
    arrow.lineWidth = 11
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    accent.setStroke()
    arrow.stroke()
}

let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
// dmgbuild は、@2x の付いた画像が隣にあれば、Retina 用として一緒に入れる
for (scale, name) in [(1, "background.png"), (2, "background@2x.png")] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    context.cgContext.translateBy(x: 0, y: size.height)
    context.cgContext.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
    drawBackground()
    NSGraphicsContext.current?.flushGraphics()
    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
}
