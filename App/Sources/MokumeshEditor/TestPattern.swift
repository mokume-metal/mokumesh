// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

/// テスト用の模様 (格子・番号・枠)。プロジェクタごとに出すものと、面に貼るものの 2 つがある。
///
/// プロジェクタごとの模様は「受け持つ範囲を覆う面 1 枚」として出力の層に差し替え、映像と同じ描き方
/// (`Renderer.draw`) で描く。台形補正も同じ行列で掛かるので、出力の窓とプレビューで同じ絵になる。
/// 保存はしない (編集の状態)。
///
/// 面に貼る模様は、届く映像と同じく名前 (`surfaceStream`) で指す。送り手が要らず、設定にも残る。
///
/// 絵そのもの (`Spec` から作る texture) はアプリが作る。
public enum TestPattern {
    /// 模様 1 枚の中身。絵を作り直すかどうかの鍵にもなる。
    public struct Spec: Hashable, Sendable {
        /// 絵の大きさ (受け持つ範囲の画素)。
        public var width: Int
        public var height: Int
        /// 台の番号 (全部の出力の領域を並びの順に数えた、1 始まり)。面に貼る模様には無い。
        public var number: Int?
        /// 領域の名前。面に貼る模様では、その題。
        public var name: String

        public init(width: Int, height: Int, number: Int?, name: String) {
            self.width = width
            self.height = height
            self.number = number
            self.name = name
        }
    }

    /// 格子の間隔 (受け持つ範囲の画素)。
    public static let gridSpacing = 100

    /// mokumesh が作る映像の名前の頭。この名前で届いた映像は使わない。
    static let prefix = "testpattern:"

    /// プロジェクタごとの模様の映像の名前。
    public static func stream(for region: MappingConfig.RegionID) -> String {
        "\(prefix)region:\(region.rawValue)"
    }

    // MARK: - 面に貼る模様

    /// 面に貼る模様の映像の名前。設定に書かれるので変えない。
    public static let surfaceStream = "\(prefix)grid"

    /// 面に貼る模様の中身。
    public static let surfaceSpec = Spec(width: 1920, height: 1080, number: nil, name: "テスト用の模様")

    // MARK: - 選んだ面を光らせる

    /// 選んだ面を光らせるときに、映像の代わりに貼る白一色の絵の名前。設定には書かれない。
    static let highlightStream = "\(prefix)highlight"

    /// 白一色の絵の中身。一色なので 1 画素で足りる。
    public static let highlightSpec = Spec(width: 1, height: 1, number: nil, name: "")

    /// `surfaces` の面の映像を、白一色に差し替えた層。順と形は変えないので、映る所も変わらない。
    static func highlighting(_ surfaces: Set<MappingConfig.LayerID>, in layers: [MappingConfig.Layer])
        -> [MappingConfig.Layer]
    {
        layers.map { layer in
            guard surfaces.contains(layer.id), var surface = layer.surface else { return layer }
            surface.stream = highlightStream
            return .surface(surface)
        }
    }

    /// 層が使う、面に貼る模様と、光らせる白。どの層も使っていなければ空。
    public static func used(by layers: [MappingConfig.Layer]) -> [String: Spec] {
        let streams = Set(layers.compactMap { $0.surface?.stream })
        return [surfaceStream: surfaceSpec, highlightStream: highlightSpec].filter { streams.contains($0.key) }
    }

    /// 画面に出す映像の名前。
    public static func title(ofStream stream: String) -> String {
        stream == surfaceStream ? surfaceSpec.name : stream
    }

    // MARK: - プロジェクタごとの模様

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
