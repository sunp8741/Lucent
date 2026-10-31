import SwiftUI

/// 选中文件后浮在内容区底部的 Liquid Glass 快捷操作条。
struct QuickActionBar: View {
    @Environment(AppState.self) private var app

    var body: some View {
        if let entry = app.browser.activeSelection {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(nsImage: IconProvider.icon(for: entry.url))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 18, height: 18)

                        Text(entry.displayName(includingExtension: app.settings.showFileExtensions))
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 200, alignment: .leading)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: .capsule)

                    actionButton("eye", help: "快速查看") {
                        app.actions.preview(entry)
                    }
                    actionButton("folder", help: "在访达中显示") {
                        app.actions.revealInFinder(entry)
                    }
                    actionButton("doc.on.doc", help: "拷贝路径") {
                        app.actions.copyPath(entry)
                    }
                }
            }
            .padding(.bottom, 14)
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func actionButton(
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
}
