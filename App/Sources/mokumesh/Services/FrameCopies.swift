// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import os

/// 映像の絵を、自前の texture へ GPU で写す (`FrameHistory`)。
///
/// 写しが手放されると、その texture を次の写しに使い回す。使い回しの texture は、これを手放すと無くなる。
final class FrameCopies: @unchecked Sendable {
    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let spare = OSAllocatedUnfairLock(uncheckedState: [any MTLTexture]())
    private static let maximumSpare = 8

    /// - Parameter queue: 描画と同じ列。後から投入する描画は、写し終わった絵を読む。
    init(device: any MTLDevice, queue: any MTLCommandQueue) {
        self.device = device
        self.queue = queue
    }

    /// 絵を写す。GPU の終わりは待たない。写せなかったものは返さない。
    func copy(_ frames: [String: SourceFrame]) -> [String: SourceFrame] {
        guard !frames.isEmpty, let commands = queue.makeCommandBuffer(),
            let encoder = commands.makeBlitCommandEncoder()
        else { return [:] }
        commands.label = "mokumesh.delay.copy"
        var copies: [String: SourceFrame] = [:]
        for (stream, frame) in frames {
            guard let texture = texture(like: frame.texture) else { continue }
            encoder.copy(from: frame.texture, to: texture)
            copies[stream] = SourceFrame(copy: texture, of: frame, returningTo: self)
        }
        encoder.endEncoding()
        // 写し終わるまで、元の面を送り手へ返さず、写しの texture も使い回さない
        let holding = Array(frames.values) + Array(copies.values)
        commands.addCompletedHandler { _ in _ = holding }
        commands.commit()
        return copies
    }

    /// 写しが手放した texture を受け取る。
    func putBack(_ texture: any MTLTexture) {
        // 錠の外で手放すため、あふれた分を受け取っておく
        _ = spare.withLockUnchecked { spare -> (any MTLTexture)? in
            spare.append(texture)
            return spare.count > Self.maximumSpare ? spare.removeFirst() : nil
        }
    }

    /// 同じ大きさと形式の texture。
    private func texture(like original: any MTLTexture) -> (any MTLTexture)? {
        let (width, height, format) = (original.width, original.height, original.pixelFormat)
        let found = spare.withLockUnchecked { spare -> (any MTLTexture)? in
            spare.firstIndex { $0.width == width && $0.height == height && $0.pixelFormat == format }
                .map { spare.remove(at: $0) }
        }
        if let found { return found }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = "mokumesh.delay"
        return texture
    }
}
