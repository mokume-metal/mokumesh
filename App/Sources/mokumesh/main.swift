// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import MokumeshEditor

// mokumesh — 届いた絵を、表示装置ごとに 4 点合わせで歪めて映す。
//
//   mokumesh                       操作窓を出して較正する
//   mokumesh --config <file>       操作窓を出さずに、設定のとおりに映す (本番)
//   mokumesh --channel <name>      受け手のチャンネルを選ぶ (既定は default)
//   mokumesh --window              出力を表示装置ではなく普通の窓に出す (プロジェクタの無い手元で確かめる)
//   mokumesh --config <file> --render <folder> [--size <幅>x<高さ>]
//                                  窓を開かずに、出力ごとの投影の絵を PNG に書き出して終わる (映像はテスト用の模様)
//   mokumesh --measure <枚数>      LatencyBench の絵を映し、描いてから提示されるまでを道ごとに測って終わる

struct Arguments {
    var configPath: String?
    var channel: String?
    var windowed = false
    var measure: Int?
    var renderPath: String?
    var renderSize: PixelSize?

    /// 人が操作していない起動 (本番と計測)。更新を起こさず、更新のための終了も断る。
    var isUnattended: Bool { configPath != nil || measure != nil }

    init(_ arguments: [String]) {
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--config": configPath = iterator.next()
            case "--channel": channel = iterator.next()
            case "--window": windowed = true
            case "--measure": measure = iterator.next().flatMap(Int.init)
            case "--render":
                // 書く先が無いまま進むと、--config の本番として表示装置へ映してしまう
                guard let folder = iterator.next() else {
                    FileHandle.standardError.write(Data("--render には書き出すフォルダが要る\n".utf8))
                    exit(2)
                }
                renderPath = folder
            case "--size":
                let text = iterator.next() ?? ""
                guard let size = ProjectionExport.size(text) else {
                    FileHandle.standardError.write(Data("大きさは 1920x1080 の形で書く: \(text)\n".utf8))
                    exit(2)
                }
                renderSize = size
            case "--help", "-h":
                print(
                    """
                    使い方: mokumesh [--config <file>] [--channel <name>] [--window] [--measure <枚数>]
                            mokumesh --config <file> --render <folder> [--size <幅>x<高さ>]
                    """)
                exit(0)
            default:
                FileHandle.standardError.write(Data("知らない引数: \(argument)\n".utf8))
                exit(2)
            }
        }
    }
}

// 端末でなくても 1 行ずつ出す (計測の途中経過を、パイプやファイルへ落とさず届ける)
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Arguments(CommandLine.arguments)
if let folder = arguments.renderPath {
    guard let config = arguments.configPath else {
        FileHandle.standardError.write(Data("--render には --config が要る\n".utf8))
        exit(2)
    }
    exit(ProjectionExport.run(config: config, folder: folder, size: arguments.renderSize))
}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = AppDelegate(arguments: arguments)
application.delegate = delegate
application.mainMenu = MainMenu.make()
application.run()
