// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshMapping

extension MappingConfig {
    /// 操作窓で新しく始める設定。送り手を起こさなくても絵が映るよう、出力 1 つと、テスト用の模様を貼った
    /// 面 1 枚を置く。起動しただけで画面を覆わないよう、出力には表示装置を割り当てない。
    public static func newDocument(channel: String? = nil) -> MappingConfig {
        var config = MappingConfig()
        if let channel { config.channel = channel }
        let display = DisplayReference(name: "出力 1", id: 0)
        config.appendOutput(
            display: display, regionName: display.name, size: (1920, 1080), stream: TestPattern.surfaceStream,
            surfaceName: config.unusedLayerName("面"))
        return config
    }
}
