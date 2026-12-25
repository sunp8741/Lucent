import SwiftUI

/// 紧凑的 Finder 风格标签栏：
/// 仅在多标签页（或用户在设置中开启「始终显示标签栏」）时展示，避免单标签浪费垂直空间。
struct TabBarView: View {
    @Environment(AppState.self) private var app
    @State private var tabsContentWidth: CGFloat = 0
    @State private var barWidth: CGFloat = 0

    private var isVisible: Bool {
        app.tabManager.tabs.count > 1 || app.settings.alwaysShowTabBar
    }

    private var isLastTabActive: Bool {
        app.tabManager.tabs.last?.id == app.tabManager.activeTabID
    }

    /// 右侧「+」按钮槽位占用的保留宽度：按钮(24) + 尾边距(8)，末位非激活时另含细分隔线(1 + 4)。
    private var trailingSlotWidth: CGFloat {
        isLastTabActive ? 32 : 37
    }

    private var isOverflowing: Bool {
        barWidth > 0 && tabsContentWidth > (barWidth - trailingSlotWidth)
    }

    private var showsAddButtonSeparator: Bool {
        isOverflowing || !isLastTabActive
    }

    var body: some View {
        if isVisible {
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(app.tabManager.tabs) { tab in
                                TabButton(tab: tab, isActive: tab.id == app.tabManager.activeTabID)
                                    .id(tab.id)
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                        .padding(.vertical, 3)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                            tabsContentWidth = width
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .mask {
                        if isOverflowing {
                            HStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(
                                    colors: [.black, .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 14)
                            }
                        } else {
                            Rectangle()
                        }
                    }
                    .frame(maxWidth: tabsContentWidth > 0 ? tabsContentWidth : nil)
                    .layoutPriority(1)
                    .onChange(of: app.tabManager.activeTabID) { _, newID in
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }

                HStack(spacing: 0) {
                    if showsAddButtonSeparator {
                        Divider()
                            .frame(height: isOverflowing ? 14 : 13)
                            .opacity(isOverflowing ? 1 : 0.65)
                            .padding(.trailing, 4)
                    }

                    AddTabButton {
                        app.createNewTab()
                    }
                    .padding(.trailing, 8)
                }
                .layoutPriority(2)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 30)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                barWidth = width
            }
            .background(.bar)
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }
}

private struct AddTabButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 24, height: 23)
        }
        .buttonStyle(AddTabButtonStyle(isHovering: isHovering))
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .accessibilityLabel("新建标签页")
        .help("新建标签页 (⌘T)")
    }
}

private struct AddTabButtonStyle: ButtonStyle {
    let isHovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isPressed {
            return Color.primary.opacity(0.12)
        } else if isHovering {
            return Color.primary.opacity(0.07)
        } else {
            return Color.clear
        }
    }
}

private struct TabButton: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme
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
                .font(.system(size: 11.5, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary.opacity(0.8))

            Text(tab.title)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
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
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.26 : 0.15))
                    )
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.06) : Color.clear)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isActive ? 1 : 0.75)
        )
        .shadow(
            color: isActive ? Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10) : .clear,
            radius: 2,
            y: 0.5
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

    private var borderColor: Color {
        if isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.58 : 0.45)
        } else {
            return Color.clear
        }
    }
}
