import AppKit
import SwiftUI

/// 双栏浏览容器视图：左右并排两个独立的文件浏览器，
/// 支持拖拽分割线调宽、点击切换焦点与高亮、以及跨栏拖拽/复制。
struct DualPaneBrowserView: View {
    @Environment(AppState.self) private var app
    let tab: TabItem

    private let dividerHitWidth: CGFloat = 10
    private let minPaneWidth: CGFloat = 200

    var body: some View {
        GeometryReader { geometry in
            let totalWidth = geometry.size.width
            let usableWidth = max(minPaneWidth * 2, totalWidth - dividerHitWidth)
            let leftWidth = min(max(minPaneWidth, usableWidth * tab.splitRatio), usableWidth - minPaneWidth)
            let rightWidth = usableWidth - leftWidth

            HStack(spacing: 0) {
                // 左栏
                PaneView(
                    browser: tab.leftBrowser,
                    tab: tab,
                    pane: .left,
                    isFocused: tab.activePane == .left
                )
                .frame(width: leftWidth)

                // 中间可拖拽分割线
                SplitDividerView(
                    usableWidth: usableWidth,
                    minPaneWidth: minPaneWidth,
                    splitRatio: Binding(
                        get: { tab.splitRatio },
                        set: { tab.splitRatio = $0 }
                    )
                )
                .frame(width: dividerHitWidth)

                // 右栏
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
    let browser: BrowserModel
    let tab: TabItem
    let pane: TabItem.Pane
    let isFocused: Bool

    @FocusState private var focusedColumnID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            paneBanner
            Divider()

            if let column = browser.columns.first {
                BrowserColumnView(
                    column: column,
                    width: nil,
                    browser: browser,
                    tab: tab,
                    pane: pane,
                    focusedColumnID: $focusedColumnID,
                    onFocusMove: { _ in }
                )
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.35),
                    lineWidth: isFocused ? 1.5 : 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(3)
        .contentShape(Rectangle())
        .onTapGesture {
            makeActive()
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                if let first = browser.columns.first {
                    focusedColumnID = browser.activeColumnID ?? first.id
                }
            }
        }
    }

    private var paneBanner: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isFocused ? Color.accentColor : Color.secondary.opacity(0.4))
                .frame(width: 7, height: 7)

            Text(pane == .left ? "左栏" : "右栏")
                .font(.caption.weight(isFocused ? .bold : .medium))
                .foregroundStyle(isFocused ? Color.primary : Color.secondary)

            if let dir = browser.activeDirectory ?? browser.rootURL {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(FileManager.default.displayName(atPath: dir.path))
                    .font(.caption)
                    .foregroundStyle(isFocused ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if let dir = browser.activeDirectory ?? browser.rootURL, dir.path != "/" {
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

            if isFocused {
                Text("活动")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(isFocused ? Color.accentColor.opacity(0.06) : Color(nsColor: .windowBackgroundColor).opacity(0.6))
        .contentShape(Rectangle())
        .onTapGesture {
            makeActive()
        }
    }

    private func makeActive() {
        if tab.activePane != pane {
            tab.activePane = pane
        }
        if let first = browser.columns.first {
            let target = browser.activeColumnID ?? first.id
            focusedColumnID = target
            browser.activeColumnID = target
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
                .fill(Color.white.opacity(0.001))
                .contentShape(Rectangle())

            Rectangle()
                .fill(isHovering ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.7))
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
