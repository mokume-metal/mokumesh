// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

extension MappingConfig {
    /// ファイルから読む。モデルと作品のフォルダの場所は、設定ファイルのフォルダから引いた絶対の場所にする。
    ///
    /// 読んだ後は設定ファイルの場所に依らずに引けるので、別の場所へ保存しても、取り消しで前の設定へ
    /// 戻しても、同じモデルと同じ作品を指す。
    public static func load(from url: URL) throws -> MappingConfig {
        let folder = url.absoluteURL.deletingLastPathComponent()
        // 作品のフォルダは、目録と比べられるようシンボリックリンクを解いた形で持つ
        let resolvedFolder = URL(fileURLWithPath: Place.resolved(folder.path), isDirectory: true)
        return try decode(Data(contentsOf: url)).mappingModelPaths {
            URL(fileURLWithPath: $0, relativeTo: folder).standardizedFileURL.path
        }.mappingWorkFolders {
            Place.resolved(URL(fileURLWithPath: $0, relativeTo: resolvedFolder).path)
        }
    }

    /// ファイルに書く。モデルと作品のフォルダの場所は、設定ファイルのフォルダからの相対で書く。
    public func save(to url: URL) throws {
        let folder = url.absoluteURL.standardizedFileURL.deletingLastPathComponent().path
        let resolvedFolder = Place.resolved(folder)
        try mappingModelPaths { Self.relativePath(to: $0, from: folder) }
            .mappingWorkFolders {
                // 設定と同じフォルダの作品は、空にせず「.」と書く
                let path = Self.relativePath(to: $0, from: resolvedFolder)
                return path.isEmpty ? "." : path
            }
            .encode().write(to: url, options: .atomic)
    }

    /// モデルの場所を書き換えた設定。
    private func mappingModelPaths(_ body: (String) -> String) -> MappingConfig {
        var config = self
        for index in config.layers.indices {
            guard case .surface(var surface) = config.layers[index], let path = surface.modelPath else { continue }
            surface.shape = .model(path: body(path))
            config.layers[index] = .surface(surface)
        }
        return config
    }

    /// `folder` から見た、絶対の場所 `path` の相対の場所。根まで戻らないと届かないなら、絶対のまま返す。
    static func relativePath(to path: String, from folder: String) -> String {
        guard path.hasPrefix("/") else { return path }
        let target = components(path), base = components(folder)
        let shared = zip(target, base).prefix { $0 == $1 }.count
        guard shared > 0 else { return path }
        return (Array(repeating: "..", count: base.count - shared) + target.dropFirst(shared)).joined(separator: "/")
    }

    /// 絶対の場所を、根からのフォルダの名前に分ける。
    ///
    /// macOS の `/tmp`・`/var`・`/etc` は `/private` の下を指す。`standardizedFileURL` が `/private` を外すのは
    /// ファイルがあるときだけなので、まだ無い保存先とあるモデルを比べられるように、ここで必ず外す。
    private static func components(_ path: String) -> ArraySlice<Substring> {
        let all = path.split(separator: "/")
        guard all.count > 1, all[0] == "private", ["tmp", "var", "etc"].contains(all[1]) else { return all[...] }
        return all[1...]
    }
}
