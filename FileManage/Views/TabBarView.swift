import SwiftUI

/// 紧凑的 Finder 风格标签栏：
/// 仅在多标签页（或用户在设置中开启「始终显示标签栏」）时展示，避免单标签浪费垂直空间。
struct TabBarView: View {
    @Environment(AppState.self) private var app

    private var isVisible: Bool {
        app.tabManager.tabs.count > 1 || app.settings.alwaysShowTabBar
    }

    var body: some View {
        if isVisible {
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(app.tabManager.tabs) { tab in
                            TabButton(tab: tab, isActive: tab.id == app.tabManager.activeTabID)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                }

                Divider()
                    .frame(height: 16)

                Button {
                    app.createNewTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("新建标签页 (⌘T)")
                .padding(.horizontal, 4)
            }
            .frame(height: 30)
            .background(.bar)
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }
}

private struct TabButton: View {
    @Environment(AppState.self) private var app
    let tab: TabItem
    let isActive: Bool

    @State private var isHovering = false
    @State private var isCloseHovering = false

    private var canClose: Bool {
        app.tabManager.tabs.count > 1
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: tab.iconName)
                .font(.system(size: 11))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)

            Text(tab.title)
                .font(.system(size: 12, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            if canClose {
                Button {
                    app.tabManager.closeTab(id: tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(isCloseHovering ? .primary : .secondary)
                        .frame(width: 14, height: 14)
                        .background(
                            Circle()
                                .fill(isCloseHovering ? Color.primary.opacity(0.12) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .opacity(isActive || isHovering ? 1 : 0)
                .allowsHitTesting(isActive || isHovering)
                .accessibilityLabel("关闭标签页")
                .onHover { isCloseHovering = $0 }
                .help("关闭标签页 (⌘W)")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, canClose ? 6 : 8)
        .frame(minWidth: 96, idealWidth: 148, maxWidth: 210)
        .frame(height: 23)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            app.tabManager.selectTab(id: tab.id)
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            if canClose {
                Button("关闭标签页") {
                    app.tabManager.closeTab(id: tab.id)
                }
            }

            if app.tabManager.tabs.count > 1 {
                Button("关闭其他标签页") {
                    for other in app.tabManager.tabs where other.id != tab.id {
                        app.tabManager.closeTab(id: other.id)
                    }
                }
            }

            Button("新建标签页") {
                app.createNewTab()
            }

            if let root = tab.browser.rootURL {
                Divider()
                Button("在访达中显示") {
                    FinderReveal.reveal(root)
                }
            }
        }
    }

    private var backgroundColor: Color {
        if isActive {
            return Color(nsColor: .controlBackgroundColor)
        } else if isHovering {
            return Color.primary.opacity(0.05)
        } else {
            return Color.clear
        }
    }

    private var borderColor: Color {
        if isActive {
            return Color(nsColor: .separatorColor).opacity(0.55)
        } else {
            return Color.clear
        }
    }
}
