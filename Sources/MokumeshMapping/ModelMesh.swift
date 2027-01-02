// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// 立体のモデル。頂点・UV と、それを 3 つずつ結ぶ三角形を持つ。
///
/// 読めるのは OBJ (Wavefront) の多角形の面。法線・材質・グループは使わないので読み飛ばす。
public struct ModelMesh: Equatable, Sendable {
    /// 三角形の頂点 1 つ。
    public struct Corner: Equatable, Sendable {
        /// `positions` の添字。
        public var position: Int
        /// `coordinates` の添字。
        public var coordinate: Int
    }

    /// 軸に沿った外接箱。
    public struct Bounds: Equatable, Sendable {
        public var minimum: SIMD3<Double>
        public var maximum: SIMD3<Double>

        public init(minimum: SIMD3<Double>, maximum: SIMD3<Double>) {
            self.minimum = minimum
            self.maximum = maximum
        }

        public var center: SIMD3<Double> { (minimum + maximum) / 2 }

        /// 2 つを覆う最小の箱。
        public func union(_ other: Self) -> Self {
            .init(minimum: simd_min(minimum, other.minimum), maximum: simd_max(maximum, other.maximum))
        }

        /// 箱の 8 つの頂点。
        public var corners: [SIMD3<Double>] {
            (0..<8).map { index in
                SIMD3(
                    index & 1 == 0 ? minimum.x : maximum.x, index & 2 == 0 ? minimum.y : maximum.y,
                    index & 4 == 0 ? minimum.z : maximum.z)
            }
        }
    }

    /// 頂点の位置。ファイルの並びのまま。
    public let positions: [SIMD3<Double>]
    /// 面の中の位置 (0〜1、左上が原点)。OBJ の UV は左下が原点なので、上下を返して持つ。
    public let coordinates: [Point]
    /// 三角形。頂点を 3 つずつ並べる。1 つ以上ある。
    public let corners: [Corner]
    /// `corners` の頂点ごとの、面の向き (長さ 1)。表裏は決まっていない。
    ///
    /// 折れ目では面ごとに分け、なめらかに続く所では隣の面とならす。
    public let normals: [SIMD3<Double>]
    /// 三角形の外接箱。面に使わない頂点は含めない。
    public let bounds: Bounds

    /// ファイルから読む。
    public init(contentsOf url: URL) throws {
        try self.init(obj: Data(contentsOf: url))
    }

    /// OBJ の中身を読む。
    ///
    /// 文字コードを決めずにバイトのまま読む。使わない行 (コメント・材質の名前など) は、どの文字コードでもよい。
    public init(obj data: Data) throws(ModelError) {
        var reader = OBJReader()
        try reader.read(data)
        guard let first = reader.corners.first else { throw ModelError(.noFaces) }
        var bounds = Bounds(minimum: reader.positions[first.position], maximum: reader.positions[first.position])
        for corner in reader.corners {
            bounds.minimum = simd_min(bounds.minimum, reader.positions[corner.position])
            bounds.maximum = simd_max(bounds.maximum, reader.positions[corner.position])
        }
        positions = reader.positions
        coordinates = reader.coordinates
        corners = reader.corners
        normals = Self.normals(of: reader.corners, positions: reader.positions)
        self.bounds = bounds
    }

    private static func normals(of corners: [Corner], positions: [SIMD3<Double>]) -> [SIMD3<Double>] {
        // 長さが面積に比例する向き。大きい三角形ほど、ならしたときに効く
        let faces = stride(from: 0, to: corners.count, by: 3).map { first in
            let (a, b, c) = (
                positions[corners[first].position], positions[corners[first + 1].position],
                positions[corners[first + 2].position]
            )
            return simd_cross(b - a, c - a)
        }
        // 同じ位置の頂点は、番号が違っても 1 つと見る
        var sharing: [SIMD3<Double>: [Int]] = [:]
        for (index, corner) in corners.enumerated() { sharing[positions[corner.position], default: []].append(index / 3) }
        return corners.enumerated().map { index, corner in
            let own = faces[index / 3]
            let size = simd_length(own)
            // 面積の無い三角形は描かれない
            guard size > 0 else { return SIMD3(0, 0, 1) }
            let sum = sharing[positions[corner.position], default: []].reduce(into: SIMD3<Double>.zero) { sum, face in
                let other = faces[face]
                let along = simd_dot(own, other)
                // 40 度を越えて折れる所を折れ目とみなす。頂点の回る向きがそろっていなくても、表をそろえて足す
                if abs(along) >= size * simd_length(other) * 0.766 { sum += along < 0 ? -other : other }
            }
            return simd_normalize(sum)
        }
    }
}

/// モデルのファイルを断る理由。
public struct ModelError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Reason: Equatable, Sendable {
        /// 数のはずの所が数でない。
        case notNumber(String)
        /// 頂点か UV の数が足りない。
        case missingValue
        /// 面が指す頂点が無い。
        case unknownVertex(Int)
        /// 面が指す UV が無い。
        case unknownCoordinate(Int)
        /// 面に UV が付いていない。
        case noCoordinate
        /// 面の頂点が 3 つに満たない。
        case tooFewCorners(Int)
        /// 面が 1 つも無い。
        case noFaces
    }

    public var reason: Reason
    /// 1 から数えた行。ファイル全体の理由なら `nil`。
    public var line: Int?

    public init(_ reason: Reason, line: Int? = nil) {
        self.reason = reason
        self.line = line
    }

    public var description: String {
        let text =
            switch reason {
            case .notNumber(let word): "「\(word)」は数でない"
            case .missingValue: "座標の数が足りない"
            case .unknownVertex(let index): "頂点 \(index) が無い"
            case .unknownCoordinate(let index): "UV \(index) が無い"
            case .noCoordinate: "面に UV が無い (UV を付けて書き出す)"
            case .tooFewCorners(let count): "面の頂点が \(count) つしかない"
            case .noFaces: "面が 1 つも無い"
            }
        return line.map { "\($0) 行目: \(text)" } ?? text
    }
}

/// OBJ を 1 行ずつ読む。
private struct OBJReader {
    var positions: [SIMD3<Double>] = []
    var coordinates: [Point] = []
    var corners: [ModelMesh.Corner] = []

    private typealias Word = ArraySlice<UInt8>

    mutating func read(_ data: Data) throws(ModelError) {
        let bytes = [UInt8](data)
        var words: [Word] = []
        var line = 1
        /// いま読んでいる文の始まりの行。
        var statement = 1
        var start = 0
        var isComment = false
        for index in 0...bytes.count {
            let byte = index < bytes.count ? bytes[index] : UInt8(ascii: "\n")
            switch byte {
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "#"):
                if !isComment, start < index { words.append(bytes[start..<index]) }
                start = index + 1
                if byte == UInt8(ascii: "#") { isComment = true }
            default:
                continue
            }
            // 改行は LF・CR・CRLF のどれでもよい。CRLF は LF の方で数える
            let isEnd =
                byte == UInt8(ascii: "\n")
                || (byte == UInt8(ascii: "\r") && !(index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "\n")))
            guard isEnd else { continue }
            line += 1
            // 行末の \ は、文が次の行へ続くことを表す
            if !isComment, words.last == [UInt8(ascii: "\\")] {
                words.removeLast()
                continue
            }
            try parse(words, line: statement)
            words.removeAll(keepingCapacity: true)
            isComment = false
            statement = line
        }
    }

    private mutating func parse(_ words: [Word], line: Int) throws(ModelError) {
        guard let keyword = words.first else { return }
        let values = words.dropFirst()
        switch keyword {
        case [UInt8(ascii: "v")]:
            // 4 つ目からの重みや色は使わない
            guard values.count >= 3 else { throw ModelError(.missingValue, line: line) }
            positions.append(
                SIMD3(
                    try Self.number(values[1], line: line), try Self.number(values[2], line: line),
                    try Self.number(values[3], line: line)))
        case [UInt8(ascii: "v"), UInt8(ascii: "t")]:
            guard values.count >= 2 else { throw ModelError(.missingValue, line: line) }
            coordinates.append(
                Point(x: try Self.number(values[1], line: line), y: 1 - (try Self.number(values[2], line: line))))
        case [UInt8(ascii: "f")]:
            guard values.count >= 3 else { throw ModelError(.tooFewCorners(values.count), line: line) }
            var polygon: [ModelMesh.Corner] = []
            for value in values { polygon.append(try corner(value, line: line)) }
            corners += Triangulation.triangles(polygon.map { positions[$0.position] }).map { polygon[$0] }
        default:
            break
        }
    }

    /// 面の頂点 1 つ (`頂点/UV` か `頂点/UV/法線`)。
    private func corner(_ word: Word, line: Int) throws(ModelError) -> ModelMesh.Corner {
        let parts = word.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        let (position, positionNumber) = try Self.index(parts[0], count: positions.count, line: line)
        guard let position else { throw ModelError(.unknownVertex(positionNumber), line: line) }
        guard parts.count >= 2, !parts[1].isEmpty else { throw ModelError(.noCoordinate, line: line) }
        let (coordinate, coordinateNumber) = try Self.index(parts[1], count: coordinates.count, line: line)
        guard let coordinate else { throw ModelError(.unknownCoordinate(coordinateNumber), line: line) }
        return .init(position: position, coordinate: coordinate)
    }

    /// 1 から数えた番号を添字にする。負の番号は、それまでに出た最後のものから数える。
    private static func index(
        _ word: Word, count: Int, line: Int
    ) throws(ModelError) -> (index: Int?, number: Int) {
        let text = String(decoding: word, as: UTF8.self)
        guard let number = Int(text) else { throw ModelError(.notNumber(text), line: line) }
        let index = number < 0 ? count + number : number - 1
        return ((0..<count).contains(index) ? index : nil, number)
    }

    private static func number(_ word: Word, line: Int) throws(ModelError) -> Double {
        let text = String(decoding: word, as: UTF8.self)
        guard let value = Double(text), value.isFinite else { throw ModelError(.notNumber(text), line: line) }
        return value
    }
}

/// 多角形を三角形に割る。
enum Triangulation {
    /// 空間の多角形 (ほぼ平ら) を割り、頂点の添字を 3 つずつ並べて返す。凹んだ多角形も、形の外へはみ出さない。
    static func triangles(_ polygon: [SIMD3<Double>]) -> [Int] {
        let fan = (1..<polygon.count - 1).flatMap { [0, $0, $0 + 1] }
        guard polygon.count > 3 else { return fan }
        // 面の向きは、辺ごとの寄与の和 (Newell の方法) で求める。凹んでいても、少しねじれていても決まる
        var normal = SIMD3<Double>.zero
        for (index, a) in polygon.enumerated() {
            normal += simd_cross(a - polygon[0], polygon[(index + 1) % polygon.count] - polygon[0])
        }
        // 一番効く軸を落として平面にする。左回りにそろえる
        let size = SIMD3(abs(normal.x), abs(normal.y), abs(normal.z))
        let points: [Point] = polygon.map { p in
            if size.z >= size.x, size.z >= size.y { return Point(x: p.x, y: normal.z < 0 ? -p.y : p.y) }
            if size.y >= size.x { return Point(x: p.z, y: normal.y < 0 ? -p.x : p.x) }
            return Point(x: p.y, y: normal.x < 0 ? -p.z : p.z)
        }
        /// a → b → c が左へ曲がるなら正。
        func turn(_ a: Int, _ b: Int, _ c: Int) -> Double {
            let (a, b, c) = (points[a], points[b], points[c])
            return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
        }
        let count = polygon.count
        let dents = (0..<count).filter { turn(($0 + count - 1) % count, $0, ($0 + 1) % count) < 0 }
        guard !dents.isEmpty else { return fan }

        // 凸な角のうち、切り取る三角形の中に凹んだ角が入らないもの (耳) を 1 つずつ切り取る
        var rest = Array(0..<count)
        var result: [Int] = []
        while rest.count > 3 {
            let ear = rest.indices.first { index in
                let a = rest[(index + rest.count - 1) % rest.count], b = rest[index], c = rest[(index + 1) % rest.count]
                guard turn(a, b, c) > 0 else { return false }
                return !dents.contains { p in
                    p != a && p != b && p != c && turn(a, b, p) > 0 && turn(b, c, p) > 0 && turn(c, a, p) > 0
                }
            }
            // 辺が交わる多角形などで耳が無ければ、残りの順に切り取って必ず終える
            let index = ear ?? 0
            result += [
                rest[(index + rest.count - 1) % rest.count], rest[index], rest[(index + 1) % rest.count],
            ]
            rest.remove(at: index)
        }
        return result + rest
    }
}
