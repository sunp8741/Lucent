import SwiftUI

/// 多选批量快捷操作条：
/// 单选时不出现（避免遮挡列表与信息冗余）；仅在多选 2 项及以上时轻量化浮现，提供高频批量动作。
struct QuickActionBar: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let entries = app.browser.activeSelectionEntries
        if entries.count > 1, let primary = entries.first {
            Group {
                if #available(macOS 26, *) {
                    glassBar(primary: primary, entries: entries)
                } else {
                    fallbackBar(primary: primary, entries: entries)
                }
            }
            .padding(.bottom, 12)
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @available(macOS 26, *)
    private func glassBar(primary: FileEntry, entries: [FileEntry]) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                summaryBadge(count: entries.count, totalBytes: totalFileSize(entries))
                    .glassEffect(.regular, in: .capsule)

                glassActionButton("pencil", help: "批量重命名") {
                    app.beginRenaming(primary, in: app.browser)
                }
                glassActionButton("archivebox", help: "压缩为 ZIP") {
                    app.actions.compress(entries.map(\.url), in: app.browser)
                }
                glassActionButton("doc.on.doc", help: "拷贝路径（\(entries.count) 项）") {
                    app.actions.copyPaths(entries)
                }
                glassActionButton("trash", help: "移到废纸篓（\(entries.count) 项）", destructive: true) {
                    app.actions.moveToTrash(entries, in: app.browser)
                }
            }
        }
    }

    private func fallbackBar(primary: FileEntry, entries: [FileEntry]) -> some View {
        HStack(spacing: 6) {
            summaryBadge(count: entries.count, totalBytes: totalFileSize(entries))

            Divider()
                .frame(height: 14)

            fallbackActionButton("pencil", help: "批量重命名") {
                app.beginRenaming(primary, in: app.browser)
            }
            fallbackActionButton("archivebox", help: "压缩为 ZIP") {
                app.actions.compress(entries.map(\.url), in: app.browser)
            }
            fallbackActionButton("doc.on.doc", help: "拷贝路径（\(entries.count) 项）") {
                app.actions.copyPaths(entries)
            }
            fallbackActionButton("trash", help: "移到废纸篓（\(entries.count) 项）", destructive: true) {
                app.actions.moveToTrash(entries, in: app.browser)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }

    private func summaryBadge(count: Int, totalBytes: Int64) -> some View {
        HStack(spacing: 5) {
            Text("已选 \(count) 项")
                .font(.callout.weight(.medium))
                .monospacedDigit()

            if totalBytes > 0 {
                Text(verbatim: "·")
                    .foregroundStyle(.tertiary)
                Text(formatByteCount(totalBytes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func totalFileSize(_ entries: [FileEntry]) -> Int64 {
        entries.reduce(into: Int64(0)) { sum, entry in
            if !entry.isBrowsableDirectory, let size = entry.fileSize {
                sum += size
            }
        }
    }

    @available(macOS 26, *)
    private func glassActionButton(
        _ symbolName: String,
        help: LocalizedStringKey,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.glass)
        .help(help)
    }

    private func fallbackActionButton(
        _ symbolName: String,
        help: LocalizedStringKey,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
