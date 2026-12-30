// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import IOSurface
import Testing

@testable import MokumeshLink

@Suite("絵の上端の時刻の符号")
struct TimeCodeTests {
    /// 絵の上端に符号を描いた面。`bottomRowFirst` なら、行を逆順に置く。
    private func makeSurface(_ value: UInt64, bottomRowFirst: Bool) throws -> IOSurfaceRef {
        let width = TimeCode.bits * TimeCode.cellWidth, height = 48
        let surface = try #require(
            IOSurfaceCreate(
                [
                    kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: 4,
                    kIOSurfacePixelFormat: 0x4247_5241,  // 'BGRA'
                ] as CFDictionary))
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        for y in 0..<height {
            let row = base + (bottomRowFirst ? height - 1 - y : y) * bytesPerRow
            for x in 0..<width {
                let on = y < TimeCode.cellHeight && (value >> UInt64(x / TimeCode.cellWidth)) & 1 == 1
                for byte in 0..<4 { row[x * 4 + byte] = on ? 255 : 0 }
            }
        }
        return surface
    }

    @Test("1 行目が上端の面 (専用の受け渡し) でも、下端の面 (Syphon) でも読める", arguments: [false, true])
    func reads_code_in_either_row_order(bottomRowFirst: Bool) throws {
        let value: UInt64 = 0x8123_4567_89AB_CDEF
        let surface = try makeSurface(value, bottomRowFirst: bottomRowFirst)
        #expect(TimeCode.read(surface, bottomRowFirst: bottomRowFirst) == value)
        // 向きを取り違えると、符号の無い側を読む
        #expect(TimeCode.read(surface, bottomRowFirst: !bottomRowFirst) == 0)
    }
}
