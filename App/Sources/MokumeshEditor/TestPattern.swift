// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// プロジェクタごとのテスト用の模様 (格子・番号・枠)。
///
/// 模様は「受け持つ範囲を覆う面 1 枚」として出力の層に差し替え、映像と同じ描き方
/// (`Renderer.draw`) で描く。台形補正も同じ行列で掛かるので、出力の窓とプレビューで同じ絵になる。
/// 絵そのもの (`Spec` から作る texture) はアプリが作る。保存はしない (編集の状態)。
public enum TestPattern {
    /// 模様 1 枚の中身。絵を作り直すかどうかの鍵にもなる。
    public struct Spec: Hashable, Sendable {
        /// 絵の大きさ (受け持つ範囲の画素)。
        public var width: Int
        public var height: Int
        /// 台の番号 (全部の出力の領域を並びの順に数えた、1 始まり)。
        public var number: Int
        /// 領域の名前。
        public var name: String

        public init(width: Int, height: Int, number: Int, name: String) {
            self.width = width
            self.height = height
            self.number = number
            self.name = name
        }
    }

    /// 格子の間隔 (受け持つ範囲の画素)。
    public static let gridSpacing = 100

    /// 模様の映像の名前。届く映像と重ならないよう、送り手が名乗れない接頭辞を付ける。
    public static func stream(for region: MappingConfig.RegionID) -> String {
        "testpattern:\(region.rawValue)"
    }

    /// 模様を出す出力の、描く層と模様の中身。
    ///
    /// - Parameter firstNumber: 出力の最初の領域の、台の番号。続く領域は 1 ずつ増える。
    public static func content(for output: MappingConfig.Output, firstNumber: Int) -> (
        layers: [MappingConfig.Layer], patterns: [String: Spec]
    ) {
        var layers: [MappingConfig.Layer] = []
        var patterns: [String: Spec] = [:]
        for (index, region) in output.regions.enumerated() {
            let stream = stream(for: region.id)
            layers.append(
                .surface(
                    .init(
                        id: .init(stream), name: region.name, stream: stream, covering: region.placement)))
            patterns[stream] = Spec(
                width: max(Int(region.placement.width.rounded()), 1),
                height: max(Int(region.placement.height.rounded()), 1),
                number: firstNumber + index, name: region.name)
        }
        return (layers, patterns)
    }
}
