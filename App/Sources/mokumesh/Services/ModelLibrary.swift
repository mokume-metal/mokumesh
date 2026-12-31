// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeshMapping
import Observation

/// 設定が使うモデルのファイルを読み、描ける形で持つ。
///
/// 設定が変わるたびに `update` を呼ぶ。読むのは、初めて使うファイルと、前に読んでから書き換えられた
/// ファイルだけ。`models` を読んで描く側 (`OutputFeed`) は、変わったことを観測で知る。
@MainActor
@Observable
final class ModelLibrary {
    /// 読めたモデル。面に書かれた場所 (`Surface.modelPath`) で引く。
    private(set) var models: [String: RenderModel] = [:]
    /// 読めなかったモデルと、その訳。
    private var failures: [String: String] = [:]
    /// 読んだときの、ファイルの更新日時。
    private var dates: [String: Date?] = [:]
    private let device: (any MTLDevice)?

    init(device: (any MTLDevice)?) {
        self.device = device
    }

    /// 読めなかったモデルごとの知らせ。
    var problems: [String] {
        failures.sorted { $0.key < $1.key }.map { path, failure in
            "モデルを読めない: \(URL(fileURLWithPath: path).lastPathComponent): \(failure)"
        }
    }

    /// 設定が使うモデルをそろえ、使わなくなったものを手放す。
    func update(_ config: MappingConfig) {
        let paths = Set(config.layers.compactMap { $0.surface?.modelPath })
        for path in dates.keys where !paths.contains(path) {
            (dates[path], models[path], failures[path]) = (nil, nil, nil)
        }
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let date = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            if let known = dates[path], known == date { continue }
            dates[path] = .some(date)
            (models[path], failures[path]) = (nil, nil)
            do {
                let mesh = try ModelMesh(contentsOf: url)
                guard let device else { continue }
                models[path] = RenderModel(mesh, device: device)
                if models[path] == nil { failures[path] = "GPU のメモリに置けない" }
            } catch let error as ModelError {
                failures[path] = error.description
            } catch {
                failures[path] = error.localizedDescription
            }
        }
    }
}

extension MappingConfig {
    /// 点を対応させたのに、視点が求まっていない領域ごとの知らせ。モデルを使わない設定では空。
    var viewProblems: [String] {
        guard layers.contains(where: { $0.surface?.modelPath != nil }) else { return [] }
        return outputs.flatMap(\.regions).compactMap { region in
            guard let view = region.view, view.matrix == nil else { return nil }
            do {
                _ = try View.solve(view.points)
                return nil
            } catch {
                return "視点が決まらない: \(region.name): \(error)"
            }
        }
    }
}
