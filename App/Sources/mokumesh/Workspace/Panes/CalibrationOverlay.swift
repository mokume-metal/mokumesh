// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// 出力のペインに重ねる、モデルの輪郭と頂点の印。プロジェクタが映すものと同じ所に出る。
struct CalibrationOverlay: View {
    let outlines: [ModelOutline]
    let region: MappingConfig.Region
    let marks: [CalibrationMark]
    /// 領域が占める枠 (ペインの point)。
    let frame: MappingConfig.Rect

    var body: some View {
        ZStack(alignment: .topLeading) {
            outline.stroke(.white.opacity(0.8), lineWidth: 1).clipShape(PaneDrawing.viewRect(frame))
            ForEach(marks, id: \.number) { mark in
                let at = place(mark.image)
                let color = PaneDrawing.calibration(selected: mark.isSelected)
                if mark.isPlaced, let projected = mark.projected {
                    // 印と、頂点がいま映る位置とのずれ
                    Path { path in
                        path.move(to: at)
                        path.addLine(to: place(projected))
                    }
                    .stroke(.orange, lineWidth: 2)
                }
                crosshair(at).stroke(
                    color, style: StrokeStyle(lineWidth: mark.isSelected ? 2 : 1, dash: mark.isPlaced ? [] : [3, 2]))
                // 右と上の端に近い印では、札を左と下に置いて、ペインの端で切れないようにする
                let isRight = mark.image.x > 0.6, isTop = mark.image.y < 0.1
                PaneDrawing.calibrationTag(label(mark), selected: mark.isSelected)
                    .frame(width: 0, alignment: isRight ? .trailing : .leading)
                    .offset(x: at.x + (isRight ? -8 : 8), y: at.y + (isTop ? 7 : -21))
            }
        }
    }

    private func label(_ mark: CalibrationMark) -> String {
        guard mark.isSelected, let error = mark.error else { return "\(mark.number)" }
        return "\(mark.number) · \(EditorSession.pixels(error))"
    }

    private func place(_ image: Point) -> CGPoint {
        let point = frame.point(at: image)
        return CGPoint(x: point.x, y: point.y)
    }

    /// いまの視点で映る、モデルの輪郭。
    private var outline: Path {
        Path { path in
            guard let view = region.view else { return }
            for segment in outlines.flatMap({ $0.segments(from: view) }) {
                path.move(to: place(segment.from))
                path.addLine(to: place(segment.to))
            }
        }
    }

    private func crosshair(_ center: CGPoint) -> Path {
        Path { path in
            path.addEllipse(in: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10))
            for (dx, dy) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] {
                path.move(to: CGPoint(x: center.x + dx * 2, y: center.y + dy * 2))
                path.addLine(to: CGPoint(x: center.x + dx * 10, y: center.y + dy * 10))
            }
        }
    }
}

extension View {
    /// 選んだ頂点の印を動かすキーを受ける。モデルに合わせている間だけ効く。
    func calibrationKeys(_ session: EditorSession, focused: FocusState<Bool>.Binding) -> some View {
        self
            .focusable(session.isCalibrating)
            .focusEffectDisabled()
            .focused(focused)
            .onKeyPress(phases: [.down, .repeat]) { press in
                let command: CalibrationCommand
                switch press.key {
                case .leftArrow: command = .move(x: -1, y: 0)
                case .rightArrow: command = .move(x: 1, y: 0)
                case .upArrow: command = .move(x: 0, y: -1)
                case .downArrow: command = .move(x: 0, y: 1)
                case .return: command = .place
                // ⌫ のキーが送る文字は U+007F で、`.delete` (U+0008) とは別になる
                case .delete, .deleteForward, KeyEquivalent("\u{7F}"):
                    // ⌘⌫ (選んだものを消す) は通す
                    if press.modifiers.contains(.command) { return .ignored }
                    command = .remove
                default: return .ignored
                }
                return session.perform(
                    command, isLarge: press.modifiers.contains(.shift), isRepeating: press.phase == .repeat)
                    ? .handled : .ignored
            }
    }
}
