import SwiftUI

/// 选中文件后浮在内容区底部的快捷操作条（macOS 26+ 使用 Liquid Glass，macOS 15 回退到材质样式）。
struct QuickActionBar: View {
    @Environment(AppState.self) private var app

    var body: some View {
        if let entry = app.browser.activeSelection {
            let entries = app.browser.activeSelectionEntries
            Group {
                if #available(macOS 26, *) {
                    glassBar(entry: entry, entries: entries)
                } else {
                    fallbackBar(entry: entry, entries: entries)
                }
            }
            .padding(.bottom, 14)
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @available(macOS 26, *)
    private func glassBar(entry: FileEntry, entries: [FileEntry]) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                titleBadge(entry: entry, count: entries.count)
                    .glassEffect(.regular, in: .capsule)

                glassActionButton("eye", help: "快速查看") {
                    app.actions.preview(entry)
                }
                glassActionButton("folder", help: "在访达中显示") {
                    app.actions.revealInFinder(entry)
                }
                glassActionButton("doc.on.doc", help: "拷贝路径") {
                    app.actions.copyPaths(entries)
                }
            }
        }
    }

    private func fallbackBar(entry: FileEntry, entries: [FileEntry]) -> some View {
        HStack(spacing: 8) {
            titleBadge(entry: entry, count: entries.count)
                .background(.regularMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)

            fallbackActionButton("eye", help: "快速查看") {
                app.actions.preview(entry)
            }
            fallbackActionButton("folder", help: "在访达中显示") {
                app.actions.revealInFinder(entry)
            }
            fallbackActionButton("doc.on.doc", help: "拷贝路径") {
                app.actions.copyPaths(entries)
            }
        }
    }

    private func titleBadge(entry: FileEntry, count: Int) -> some View {
        HStack(spacing: 7) {
            Image(nsImage: IconProvider.icon(for: entry.url))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)

            Text(badgeTitle(entry: entry, count: count))
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func badgeTitle(entry: FileEntry, count: Int) -> String {
        let base = entry.displayName(includingExtension: app.settings.showFileExtensions)
        return count > 1 ? "已选择 \(count) 项（\(base)…）" : base
    }

    @available(macOS 26, *)
    private func glassActionButton(
        _ symbolName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.glass)
        .help(help)
    }

    private func fallbackActionButton(
        _ symbolName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .background(.regularMaterial, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.1), radius: 5, y: 1.5)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
