// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeshEditor
import MokumeshMapping
import SwiftUI

/// 操作窓の中央。2×2 のペインと、知らせることがあるときだけ下端に浮く状態のカプセル。
struct WorkspaceContentView: View {
    let context: AppContext

    var body: some View {
        PaneGrid(context: context)
            .padding(PaneGrid.gap)
            .overlay(alignment: .bottom) {
                StatusCapsule(context: context).padding(.bottom, PaneGrid.gap * 2)
            }
    }
}

/// 2×2 のペイン。枠は `PaneLayout` が求め、ここは置くだけ (仕切りのドラッグ・最大化・畳み)。
struct PaneGrid: View {
    let context: AppContext
    /// ペインの間と外周の隙間。仕切りの線の代わりに、角丸のカードを隙間で分ける。
    static let gap: Double = 8
    /// ペインの角の丸み。窓の角 (macOS 26 で約 16) から隙間を引いて同心に揃える。
    static let cornerRadius: Double = 10
    private let metrics = PaneLayout.Metrics(header: PaneChrome<EmptyView>.headerHeight, divider: gap, minimum: 140)

    private var session: EditorSession { context.session }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let layout = session.paneLayout
            let frames = layout.frames(width: size.width, height: size.height, metrics: metrics)
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(PaneKind.allCases) { kind in
                    if let frame = frames[kind] {
                        PaneChrome(context: context, kind: kind) { pane(kind) }
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.x, y: frame.y)
                    }
                }
                if layout.maximized == nil {
                    dividers(size: size, layout: layout)
                }
            }
            .coordinateSpace(name: Self.space)
        }
    }

    private static let space = "pane-grid"

    @ViewBuilder
    private func pane(_ kind: PaneKind) -> some View {
        switch kind {
        case .input: InputPane(context: context)
        case .stage:
            // 合わせている間は、頂点を選ぶ所に替わる。モデルはステージに出ない
            if session.isCalibrating { ModelPane(context: context) } else { StagePane(context: context) }
        case .projectors: ProjectorLayoutPane(context: context)
        case .output: OutputPane(context: context)
        }
    }

    /// 仕切りのつかみ。見た目の線 (1 point) より広く掴めるようにする。
    @ViewBuilder
    private func dividers(size: CGSize, layout: PaneLayout) -> some View {
        let grip: Double = 8
        let left = layout.columnWidth(width: size.width, metrics: metrics)
        handle(cursor: .resizeLeftRight)
            .frame(width: grip, height: size.height)
            .offset(x: left + metrics.divider / 2 - grip / 2)
            .gesture(
                DragGesture(coordinateSpace: .named(Self.space)).onChanged { value in
                    session.paneLayout.dragColumnDivider(to: value.location.x, width: size.width, metrics: metrics)
                })
        ForEach(0..<PaneLayout.columns.count, id: \.self) { column in
            let x = column == 0 ? 0 : left + metrics.divider
            let width = column == 0 ? left : size.width - left - metrics.divider
            let top = layout.topHeight(column: column, height: size.height, metrics: metrics)
            handle(cursor: .resizeUpDown)
                .frame(width: width, height: grip)
                .offset(x: x, y: top + metrics.divider / 2 - grip / 2)
                .gesture(
                    DragGesture(coordinateSpace: .named(Self.space)).onChanged { value in
                        session.paneLayout.dragRowDivider(
                            column: column, to: value.location.y, height: size.height, metrics: metrics)
                    })
        }
    }

    private func handle(cursor: NSCursor) -> some View {
        Color.clear.contentShape(Rectangle()).onHover { inside in
            if inside { cursor.push() } else { NSCursor.pop() }
        }
    }
}

/// ペイン 1 つ。角丸のカードに、題と、畳む・最大化のボタンを載せる。
/// 見出しのダブルクリックで最大化する。
struct PaneChrome<Content: View>: View {
    let context: AppContext
    let kind: PaneKind
    @ViewBuilder let content: () -> Content

    /// 見出しの高さ。畳んだペインはこの高さだけ残る。
    static var headerHeight: Double { 30 }

    private var session: EditorSession { context.session }

    var body: some View {
        let collapsed = session.paneLayout.collapsed.contains(kind)
        let maximized = session.paneLayout.maximized == kind
        let shape = RoundedRectangle(cornerRadius: PaneGrid.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                PaneButton(
                    symbol: collapsed ? "chevron.right" : "chevron.down", help: collapsed ? "開く" : "畳む"
                ) {
                    session.paneLayout.toggleCollapsed(kind)
                }
                .disabled(maximized)
                Text(kind == .stage && session.isCalibrating ? "モデル" : kind.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                PaneButton(
                    symbol: maximized
                        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: maximized ? "元に戻す" : "最大化"
                ) {
                    session.paneLayout.toggleMaximized(kind)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: Self.headerHeight)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { session.paneLayout.toggleMaximized(kind) }
            if !collapsed {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                    // 中身は常に黒地のキャンバスなので、その上の文字と操作は暗い外観で描く
                    .environment(\.colorScheme, .dark)
                    .clipShape(.rect(cornerRadius: PaneGrid.cornerRadius - 4, style: .continuous))
                    .padding([.horizontal, .bottom], 4)
            }
        }
        .background(.background.secondary, in: shape)
        .overlay(shape.strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
}

/// ペインの見出しの小さな丸いボタン。
private struct PaneButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 18)
                .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .buttonBorderShape(.circle)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 操作窓の下端に浮く状態のカプセル。受け手の不具合・見つからない表示装置・モデルが映らない訳・新しい版・
/// 最後の知らせを、出すものがあるときだけ出す (チャンネルは窓の subtitle にある)。
struct StatusCapsule: View {
    let context: AppContext

    var body: some View {
        let error = context.status.receiverError
        let missing = context.session.missingDisplays.map(\.display.name)
        // 合わせている間は、あと何が要るかをモデルのペインが伝える
        let problems =
            context.hub.models.problems
            + (context.session.isCalibrating ? [] : context.session.document.config.viewProblems)
        let message = context.status.message
        // 全画面で映し始めたら引っ込め、やめたらまた出す
        let update = context.session.isProjecting ? nil : context.status.availableUpdate
        if error != nil || !missing.isEmpty || !problems.isEmpty || update != nil || message != nil {
            HStack(spacing: 12) {
                if let error {
                    notice(error, symbol: "antenna.radiowaves.left.and.right.slash", color: .red)
                }
                if !missing.isEmpty {
                    notice(
                        "見つからない表示装置: \(missing.joined(separator: ", "))",
                        symbol: "exclamationmark.triangle.fill", color: .yellow)
                }
                if !problems.isEmpty {
                    notice(problems.joined(separator: " / "), symbol: "exclamationmark.triangle.fill", color: .yellow)
                }
                if let update {
                    Button("新しい版 \(update.version) を入れる…", systemImage: "arrow.down.circle", action: update.show)
                        .buttonStyle(.borderless)
                }
                if let message {
                    Text(message)
                }
            }
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: .capsule)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// 不具合の知らせ。ガラスの上で文が沈まないよう、色は絵だけに付ける。
    private func notice(_ text: String, symbol: String, color: Color) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }
}
