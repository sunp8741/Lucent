import SwiftUI

/// macOS Finder 风格的紧凑分段标签栏。
/// 常驻在右侧浏览区域顶部，提供标签切换、关闭（末位保护）以及「+」新建操作。
struct TabBarView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(app.tabManager.tabs) { tab in
                        TabButton(tab: tab, isActive: tab.id == app.tabManager.activeTabID)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }

            // 新建标签按钮
            Button {
                app.createNewTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("新建标签页 (⌘T)")
            .padding(.trailing, 8)

            Spacer()

            // 针对当前标签页开启或关闭双栏
            let currentTab = app.tabManager.activeTab
            Button {
                currentTab.toggleDualPane()
            } label: {
                Image(systemName: currentTab.isDualPane ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(currentTab.isDualPane ? Color.accentColor : Color.secondary)
                    .frame(width: 26, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(currentTab.isDualPane ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(currentTab.isDualPane ? "关闭双栏模式 (⌥⌘D)" : "开启双栏模式 (⌥⌘D)")
            .padding(.trailing, 8)
        }
        .frame(height: 34)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) {
            Divider()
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
        HStack(spacing: 6) {
            Image(systemName: tab.iconName)
                .font(.system(size: 11))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)

            Text(tab.title)
                .font(.system(size: 12, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? Color.appText : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            if canClose {
                Button {
                    app.tabManager.closeTab(id: tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isCloseHovering ? Color.appText : Color.secondary.opacity(0.8))
                        .frame(width: 14, height: 14)
                        .background(
                            Circle()
                                .fill(isCloseHovering ? Color.secondary.opacity(0.2) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .opacity(isActive || isHovering ? 1 : 0)
                .allowsHitTesting(isActive || isHovering)
                .accessibilityLabel("关闭标签页")
                .onHover { isCloseHovering = $0 }
                .help("关闭标签页 (⌘W)")
            } else {
                // 单标签占位保持对齐
                Spacer().frame(width: 14)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(minWidth: 100, idealWidth: 140, maxWidth: 200)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(backgroundColor)
                .shadow(color: isActive ? Color.black.opacity(0.08) : .clear, radius: 1, y: 0.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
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
            return Color(nsColor: .controlBackgroundColor).opacity(0.4)
        } else {
            return Color(nsColor: .controlBackgroundColor).opacity(0.15)
        }
    }

    private var borderColor: Color {
        if isActive {
            return Color(nsColor: .separatorColor).opacity(0.8)
        } else if isHovering {
            return Color(nsColor: .separatorColor).opacity(0.4)
        } else {
            return Color.clear
        }
    }
}
