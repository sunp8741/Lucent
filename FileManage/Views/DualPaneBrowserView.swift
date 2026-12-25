import AppKit
import SwiftUI

/// 双栏浏览容器视图：左右并排两个独立的文件浏览器，
/// 采用原生贴边分割设计，每栏自带紧凑可编辑路径栏与极简焦点指示条。
struct DualPaneBrowserView: View {
    @Environment(AppState.self) private var app
    let tab: TabItem

    private let dividerVisualWidth: CGFloat = 1
    private let dividerHitWidth: CGFloat = 9
    private let preferredMinPaneWidth: CGFloat = 220

    var body: some View {
        GeometryReader { geometry in
            let layout = DualPaneSplitLayout.compute(
                totalWidth: geometry.size.width,
                splitRatio: tab.splitRatio,
                dividerWidth: dividerVisualWidth,
                preferredMinPaneWidth: preferredMinPaneWidth
            )
            let usableWidth = layout.leftWidth + layout.rightWidth

            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    PaneView(
                        browser: tab.leftBrowser,
                        tab: tab,
                        pane: .left,
                        isFocused: tab.activePane == .left
                    )
                    .frame(width: layout.leftWidth, height: geometry.size.height)
                    .clipped()

                    Color.clear
                        .frame(width: layout.dividerWidth, height: geometry.size.height)

                    PaneView(
                        browser: tab.rightBrowser,
                        tab: tab,
                        pane: .right,
                        isFocused: tab.activePane == .right
                    )
                    .frame(width: layout.rightWidth, height: geometry.size.height)
                    .clipped()
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)

                SplitDividerView(
                    usableWidth: usableWidth,
                    minPaneWidth: layout.effectiveMinPaneWidth,
                    splitRatio: Binding(
                        get: { tab.splitRatio },
                        set: { tab.splitRatio = $0 }
                    )
                )
                .frame(width: dividerHitWidth, height: geometry.size.height)
                .padding(.leading, max(0, layout.leftWidth + (layout.dividerWidth - dividerHitWidth) / 2))
                .zIndex(10)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
    }
}

// MARK: - PaneView

private struct PaneView: View {
    @Environment(AppState.self) private var app

    let browser: BrowserModel
    let tab: TabItem
    let pane: TabItem.Pane
    let isFocused: Bool

    @State private var isHoveringParent = false
    @State private var isHoveringViewMode = false

    private var currentDirectory: URL {
        browser.activeDirectory
            ?? browser.rootURL
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var body: some View {
        VStack(spacing: 0) {
            paneHeader
            Divider()

            if browser.columns.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DirectoryContentView(browser: browser, tab: tab, pane: pane)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay {
            if !isFocused {
                Color.primary.opacity(0.018)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                makeActive()
            }
        )
    }

    private var paneHeader: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(isFocused ? Color.accentColor : Color.clear)
                .frame(height: 2)

            HStack(spacing: 4) {
                PathBar(
                    url: currentDirectory,
                    editRequestToken: isFocused ? app.pathBarEditRequestToken : 0,
                    compact: true
                ) { url in
                    makeActive()
                    browser.navigate(to: url)
                }
                .frame(minWidth: 0, maxWidth: .infinity)

                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(0.65))
                    .frame(width: 1, height: 12)
                    .padding(.horizontal, 2)

                HStack(spacing: 2) {
                    if currentDirectory.path != "/" {
                        Button {
                            makeActive()
                            browser.goToParentDirectory()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(isFocused ? Color.primary.opacity(0.78) : Color.secondary)
                                .frame(width: 22, height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(isHoveringParent ? Color.primary.opacity(0.08) : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isHoveringParent = $0 }
                        .help("返回上级目录 (⌘↑)")
                    }

                    Menu {
                        ForEach(availableViewModes(isDualPane: true), id: \.self) { mode in
                            Button {
                                makeActive()
                                browser.setViewMode(mode)
                            } label: {
                                Label(mode.title, systemImage: mode.symbolName)
                            }
                        }
                    } label: {
                        Image(systemName: browser.viewMode.symbolName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isFocused ? Color.primary.opacity(0.78) : Color.secondary)
                            .frame(width: 22, height: 20)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(isHoveringViewMode ? Color.primary.opacity(0.08) : Color.clear)
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .onHover { isHoveringViewMode = $0 }
                    .help("切换此栏视图")
                }
                .fixedSize()
                .layoutPriority(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .opacity(isFocused ? 1.0 : 0.68)
        }
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor).opacity(isFocused ? 0.85 : 0.45)
                if isFocused {
                    Color.accentColor.opacity(0.045)
                }
            }
        }
    }

    private func makeActive() {
        if tab.activePane != pane {
            tab.activePane = pane
        }
        if let first = browser.columns.first {
            browser.activeColumnID = browser.activeColumnID ?? first.id
            browser.requestFocusForActiveColumn()
        }
    }
}

// MARK: - SplitDividerView

private struct SplitDividerView: View {
    let usableWidth: CGFloat
    let minPaneWidth: CGFloat
    @Binding var splitRatio: CGFloat

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragStartX: CGFloat?
    @State private var dragStartRatio: CGFloat = 0.5
    @State private var cursorPushed = false

    private var isActive: Bool {
        isHovering || isDragging
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())

            Rectangle()
                .fill(isActive ? Color.accentColor : Color.primary.opacity(0.15))
                .frame(width: isActive ? 2 : 1)

            Capsule(style: .continuous)
                .fill(isActive ? Color.accentColor : Color.primary.opacity(0.22))
                .frame(width: isActive ? 4 : 3, height: isActive ? 34 : 24)
        }
        .frame(maxHeight: .infinity)
        .animation(.easeOut(duration: 0.12), value: isActive)
        .onHover { hovering in
            isHovering = hovering
            updateCursor()
        }
        .onDisappear {
            if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartX == nil {
                        dragStartX = value.startLocation.x
                        dragStartRatio = splitRatio
                        isDragging = true
                        updateCursor()
                    }
                    guard let startX = dragStartX, usableWidth > 0 else { return }
                    let deltaX = value.location.x - startX
                    let minRatio = min(0.5, minPaneWidth / usableWidth)
                    let maxRatio = 1.0 - minRatio
                    let newRatio = dragStartRatio + (deltaX / usableWidth)
                    splitRatio = min(max(minRatio, newRatio), maxRatio)
                }
                .onEnded { _ in
                    dragStartX = nil
                    isDragging = false
                    updateCursor()
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.snappy(duration: 0.2)) {
                splitRatio = 0.5
            }
        }
        .help("拖动调整双栏宽度，双击还原均分")
    }

    private func updateCursor() {
        if isActive && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !isActive && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
