import SwiftUI

enum MoveDirection {
    case left
    case right
}

struct ColumnBrowserView: View {
    @Environment(AppState.self) private var app
    var browser: BrowserModel? = nil
    @FocusState private var focusedColumnID: UUID?

    private let columnWidth: CGFloat = 258

    private var effectiveBrowser: BrowserModel {
        browser ?? app.browser
    }

    var body: some View {
        let browser = effectiveBrowser

        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(browser.columns.enumerated()), id: \.element.id) { index, column in
                        BrowserColumnView(
                            column: column,
                            width: columnWidth,
                            browser: browser,
                            focusedColumnID: $focusedColumnID,
                            onFocusMove: { direction in
                                moveFocus(from: index, direction: direction, proxy: proxy)
                            }
                        )
                        .id(column.id)

                        if index < browser.columns.count - 1 {
                            Divider()
                        }
                    }
                }
            }
            .scrollIndicators(.visible)
            .onChange(of: browser.columns.count) { oldCount, newCount in
                guard newCount > oldCount, let last = browser.columns.last else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(last.id, anchor: .trailing)
                }
            }
            .onChange(of: focusedColumnID) { _, newValue in
                guard let newValue else { return }
                browser.setActiveColumn(newValue)
            }
            .onChange(of: browser.focusRequest) { _, request in
                guard let request else { return }
                focusedColumnID = request
                browser.focusRequest = nil
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(request, anchor: .center)
                }
            }
            .onChange(of: app.tabManager.activeTabID) { _, _ in
                let targetID = browser.activeColumnID ?? browser.columns.first?.id
                if let targetID {
                    focusedColumnID = targetID
                    withAnimation(.snappy(duration: 0.15)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
            .task(id: browser.rootURL) {
                // 等新列进入视图层级后再落焦点。
                try? await Task.sleep(for: .milliseconds(40))
                guard let first = browser.columns.first else { return }
                if focusedColumnID == nil || !browser.columns.contains(where: { $0.id == focusedColumnID }) {
                    let targetID = browser.activeColumnID ?? first.id
                    focusedColumnID = targetID
                    proxy.scrollTo(targetID, anchor: .leading)
                }
            }
        }
    }

    private func moveFocus(from index: Int, direction: MoveDirection, proxy: ScrollViewProxy) {
        let browser = effectiveBrowser

        switch direction {
        case .left:
            guard index > 0 else { return }
            let target = browser.columns[index - 1]
            focusedColumnID = target.id
            browser.setActiveColumn(target.id)
            withAnimation(.snappy(duration: 0.2)) {
                proxy.scrollTo(target.id, anchor: .leading)
            }

        case .right:
            guard index + 1 < browser.columns.count else { return }
            let target = browser.columns[index + 1]

            if target.selection.isEmpty {
                let entries = app.settings.showHiddenFiles
                    ? target.entries
                    : target.entries.filter { !$0.isHidden }
                if let first = entries.first {
                    browser.updateSelection([first.url], in: target.id)
                }
            }

            focusedColumnID = target.id
            browser.setActiveColumn(target.id)
            withAnimation(.snappy(duration: 0.2)) {
                proxy.scrollTo(target.id, anchor: .trailing)
            }
        }
    }
}
