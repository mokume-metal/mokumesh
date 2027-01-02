// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeshLink

/// 映す 1 枚。作品・専用の受け渡し・Syphon のどれから来たものも、この形にそろえて描く。
///
/// 描いている投入が終わるまで、描く側がこれを持ち続ける。専用の受け渡しの 1 枚は、
/// 最後の持ち手が手放したときに面が送り手へ返る (`LinkFrame` の `deinit`)。
final class SourceFrame: @unchecked Sendable {
    enum Origin: Sendable {
        case link
        case syphon
        /// 走っている mokume の作品 (本体の名乗り)。
        case sketch
        /// アプリが作った絵 (テスト用の模様)。
        case generated
    }

    let origin: Origin
    let texture: any MTLTexture
    /// 値に sRGB の曲線が掛かったまま読めるので、断片で外す (Syphon)。
    /// 専用の受け渡しは `_srgb` の形式で読むので、取るときに外れている。作品の絵は初めから線形。
    let decodesInShader: Bool
    /// 色が不透明度で乗算済みか (Syphon の慣習と、作品の絵)。専用の受け渡しは straight。
    let premultiplied: Bool
    /// texture の 1 行目が絵の下端か (Syphon の規約。OpenGL の向き)。
    /// 専用の受け渡しとアプリが作った絵は、1 行目が上端。
    let bottomRowFirst: Bool
    /// 受け手が受け取った瞬間の host time。
    let arrivedHostTime: UInt64
    /// 送り手が名乗ったフレーム番号 (作品と専用の受け渡し)。
    let frame: Int?
    /// 送り手が絵を受け取った瞬間の host time (専用の受け渡しだけ)。
    let handedHostTime: UInt64?
    /// 絵の上端に描かれていた、送り手が描いた瞬間の host time (計測のときだけ読む)。
    var drawnHostTime: UInt64?
    /// 受け取った 1 枚 (`LinkFrame`・`SketchFrame`)。持っている間、面は送り手へ返らない。
    private let held: AnyObject?

    init(link: LinkFrame, texture: any MTLTexture) {
        origin = .link
        self.texture = texture
        decodesInShader = false
        premultiplied = false
        bottomRowFirst = false
        arrivedHostTime = link.arrivedHostTime
        frame = link.frame
        handedHostTime = link.handedHostTime
        held = link
    }

    /// 作品から届いた絵。半精度のまま読む。
    init(sketch: SketchFrame, texture: any MTLTexture) {
        origin = .sketch
        self.texture = texture
        decodesInShader = false
        premultiplied = true
        bottomRowFirst = false
        arrivedHostTime = sketch.arrivedHostTime
        frame = sketch.frame
        handedHostTime = nil
        drawnHostTime = sketch.drawnHostTime
        held = sketch
    }

    /// アプリが作った絵。`rgba8Unorm_srgb` で、乗算済み。
    init(generated texture: any MTLTexture) {
        origin = .generated
        self.texture = texture
        decodesInShader = false
        premultiplied = true
        bottomRowFirst = false
        arrivedHostTime = 0
        frame = nil
        handedHostTime = nil
        held = nil
    }

    init(syphon texture: any MTLTexture, arrivedHostTime: UInt64) {
        origin = .syphon
        self.texture = texture
        decodesInShader = true
        premultiplied = true
        bottomRowFirst = true
        self.arrivedHostTime = arrivedHostTime
        frame = nil
        handedHostTime = nil
        held = nil
    }
}
