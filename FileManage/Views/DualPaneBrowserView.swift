import AppKit
import SwiftUI

/// 双栏浏览容器视图：左右并排两个独立的文件浏览器，
/// 采用原生贴边分割设计，每栏自带紧凑可编辑路径栏与极简焦点指示条。
struct DualPaneBrowserView: View {
    @Environment(AppState.self) private var app
    let tab: TabItem

    private let dividerHitWidth: CGFloat = 7
    private let minPaneWidth: CGFloat = 220

    var body: some View {
        GeometryReader { geometry in
            let totalWidth = geometry.size.width
            let usableWidth = max(minPaneWidth * 2, totalWidth - dividerHitWidth)
            let leftWidth = min(max(minPaneWidth, usableWidth * tab.splitRatio), usableWidth - minPaneWidth)
            let rightWidth = usableWidth - leftWidth

            HStack(spacing: 0) {
                PaneView(
                    browser: tab.leftBrowser,
                    tab: tab,
                    pane: .left,
                    isFocused: tab.activePane == .left
                )
                .frame(width: leftWidth)

                SplitDividerView(
                    usableWidth: usableWidth,
                    minPaneWidth: minPaneWidth,
                    splitRatio: Binding(
                        get: { tab.splitRatio },
                        set: { tab.splitRatio = $0 }
                    )
                )
                .frame(width: dividerHitWidth)

                PaneView(
                    browser: tab.rightBrowser,
                    tab: tab,
                    pane: .right,
                    isFocused: tab.activePane == .right
                )
                .frame(width: rightWidth)
            }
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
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
                    app.settings.recordRecentPath(url.standardizedFileURL.path)
                }

                if currentDirectory.path != "/" {
                    Button {
                        makeActive()
                        browser.goToParentDirectory()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("切换此栏视图")
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .opacity(isFocused ? 1.0 : 0.72)
        }
        .background(isFocused ? Color(nsColor: .windowBackgroundColor).opacity(0.65) : Color(nsColor: .windowBackgroundColor).opacity(0.35))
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
    @State private var dragStartX: CGFloat?
    @State private var dragStartRatio: CGFloat = 0.5

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())

            Rectangle()
                .fill(isHovering ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.65))
                .frame(width: isHovering ? 2 : 1)
        }
        .frame(maxHeight: .infinity)
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartX == nil {
                        dragStartX = value.startLocation.x
                        dragStartRatio = splitRatio
                    }
                    guard let startX = dragStartX, usableWidth > 0 else { return }
                    let deltaX = value.location.x - startX
                    let minRatio = minPaneWidth / usableWidth
                    let maxRatio = 1.0 - minRatio
                    let newRatio = dragStartRatio + (deltaX / usableWidth)
                    splitRatio = min(max(minRatio, newRatio), maxRatio)
                }
                .onEnded { _ in
                    dragStartX = nil
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.snappy(duration: 0.2)) {
                splitRatio = 0.5
            }
        }
    }
}
